implement Kgfs;

#
# kgfs — 9P/Styx Knowledge Graph File Server backed by SQLite3 + SPARQL 1.1 + RDFS/Datalog Reasoner.
#
# Hierarchy (typically mounted at /n/kg, registered in /mnt/registry as `resource kg`):
#   /stats   R: triple count, distinct subjects/predicates, last reasoning summary
#   /query   W: SPARQL 1.1 query (SELECT / INSERT DATA); R: tab-separated results
#   /load    W: "file <path.ttl>" | "obsidian <obsidian.db>" | raw Turtle text; R: load summary
#   /reason  W: "rdfs" | custom Datalog rule text; R: reasoning entailment summary
#
# Usage:
#   kgfs [-D] [-m mntpt] [-d kg.db] [-o obsidian.db] [-t file.ttl]
#

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "draw.m";
include "styx.m";
	styx: Styx;
	Tmsg, Rmsg: import styx;
include "styxservers.m";
	styxservers: Styxservers;
	Styxserver, Navigator, Navop: import styxservers;
	Enotfound, Eperm: import styxservers;
include "string.m";
	str: String;
include "arg.m";
include "sqlite.m";
	sqlite: Sqlite;
include "turtle.m";
	turtle: Turtle;
include "sparql11.m";
	sp: Sparql11;
include "reasoner.m";
	rsn: Reasoner;

Kgfs: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

Qroot, Qstats, Qquery, Qload, Qreason: con iota;

VAULT_NS: con "http://inferno.local/vault#";
RDF_TYPE: con "http://www.w3.org/1999/02/22-rdf-syntax-ns#type";
RDFS_SUBCLASS: con "http://www.w3.org/2000/01/rdf-schema#subClassOf";
RDFS_LABEL: con "http://www.w3.org/2000/01/rdf-schema#label";

user := "kgfs";
dbpath := "/tmp/kg.db";
dbconn: ref Sqlite->Conn;

query_buf := "";
query_res := "";
load_buf := "";
load_res := "ready\n";
reason_buf := "";
reason_res := "not run yet\n";
last_derived := 0;
last_rounds := 0;

trimws(s: string): string
{
	while(len s > 0 && (s[0] == ' ' || s[0] == '\t' || s[0] == '\n' || s[0] == '\r'))
		s = s[1:];
	while(len s > 0 && (s[len s - 1] == ' ' || s[len s - 1] == '\t' || s[len s - 1] == '\n' || s[len s - 1] == '\r'))
		s = s[:len s - 1];
	return s;
}

exec_sql(db: ref Sqlite->Conn, q: string)
{
	(st, rc) := sqlite->prepare(db, q);
	if(rc == Sqlite->OK && st != nil) {
		sqlite->step(st);
		sqlite->finalize(st);
	}
}

query_count(db: ref Sqlite->Conn, q: string): int
{
	(st, rc) := sqlite->prepare(db, q);
	if(rc != Sqlite->OK || st == nil)
		return 0;
	v := 0;
	if(sqlite->step(st) == Sqlite->ROW)
		v = sqlite->column_int(st, 0);
	sqlite->finalize(st);
	return v;
}

load_turtle_file(path: string): string
{
	triples := turtle->read(path);
	if(triples == nil)
		return sprint("loaded 0 triples from %s\n", path);
	exec_sql(dbconn, "BEGIN");
	cnt := 0;
	for(; triples != nil; triples = tl triples) {
		t := hd triples;
		cnt += sp->add_triple(dbconn, t.s, t.p, t.o);
	}
	exec_sql(dbconn, "COMMIT");
	return sprint("loaded %d new triples from %s\n", cnt, path);
}

load_obsidian_db(opath: string): string
{
	(odb, rc) := sqlite->open(opath);
	if(rc != Sqlite->OK || odb == nil)
		return sprint("error: cannot open obsidian db %s (rc=%d)\n", opath, rc);

	exec_sql(dbconn, "BEGIN");
	added := 0;

	# Ontology schema triples for RDFS reasoning
	added += sp->add_triple(dbconn, VAULT_NS + "Note", RDFS_SUBCLASS, VAULT_NS + "Document");
	added += sp->add_triple(dbconn, VAULT_NS + "Document", RDFS_SUBCLASS, VAULT_NS + "KnowledgeItem");
	added += sp->add_triple(dbconn, VAULT_NS + "Topic", RDFS_SUBCLASS, VAULT_NS + "Concept");

	# Topics
	(tst, trc) := sqlite->prepare(odb, "SELECT id, name FROM topics ORDER BY id");
	if(trc == Sqlite->OK && tst != nil) {
		while(sqlite->step(tst) == Sqlite->ROW) {
			tid := sqlite->column_int(tst, 0);
			tname := sqlite->column_text(tst, 1);
			if(tname == nil) tname = sprint("topic_%d", tid);
			turi := sprint("%stopic_%d", VAULT_NS, tid);
			added += sp->add_triple(dbconn, turi, RDF_TYPE, VAULT_NS + "Topic");
			added += sp->add_triple(dbconn, turi, RDFS_LABEL, tname);
		}
		sqlite->finalize(tst);
	}

	# Notes (title + type)
	title_uri: list of (string, string);
	(nst, nrc) := sqlite->prepare(odb, "SELECT id, title, folder FROM notes ORDER BY id");
	if(nrc == Sqlite->OK && nst != nil) {
		while(sqlite->step(nst) == Sqlite->ROW) {
			nid := sqlite->column_int(nst, 0);
			title := sqlite->column_text(nst, 1);
			folder := sqlite->column_text(nst, 2);
			if(title == nil) title = sprint("note_%d", nid);
			nuri := sprint("%snote_%d", VAULT_NS, nid);
			added += sp->add_triple(dbconn, nuri, RDF_TYPE, VAULT_NS + "Note");
			added += sp->add_triple(dbconn, nuri, VAULT_NS + "title", title);
			if(folder != nil && folder != "")
				added += sp->add_triple(dbconn, nuri, VAULT_NS + "folder", folder);
			title_uri = (str->tolower(title), nuri) :: title_uri;
		}
		sqlite->finalize(nst);
	}

	# Note -> Topic assignments (primary)
	(ntst, ntrc) := sqlite->prepare(odb, "SELECT note_id, topic_id FROM note_topics WHERE is_primary = 1");
	if(ntrc == Sqlite->OK && ntst != nil) {
		while(sqlite->step(ntst) == Sqlite->ROW) {
			nid := sqlite->column_int(ntst, 0);
			tid := sqlite->column_int(ntst, 1);
			added += sp->add_triple(dbconn,
				sprint("%snote_%d", VAULT_NS, nid),
				VAULT_NS + "hasTopic",
				sprint("%stopic_%d", VAULT_NS, tid));
		}
		sqlite->finalize(ntst);
	}

	# Wikilinks: note -> linksTo -> target title (and target note URI if matched)
	(wst, wrc) := sqlite->prepare(odb, "SELECT src_id, dst_title FROM wikilinks");
	if(wrc == Sqlite->OK && wst != nil) {
		while(sqlite->step(wst) == Sqlite->ROW) {
			sid := sqlite->column_int(wst, 0);
			dt := sqlite->column_text(wst, 1);
			if(dt == nil) continue;
			suri := sprint("%snote_%d", VAULT_NS, sid);
			added += sp->add_triple(dbconn, suri, VAULT_NS + "linksToTitle", dt);
			dtl := str->tolower(dt);
			for(tl1 := title_uri; tl1 != nil; tl1 = tl tl1) {
				(k, u) := hd tl1;
				if(k == dtl) {
					added += sp->add_triple(dbconn, suri, VAULT_NS + "linksTo", u);
					break;
				}
			}
		}
		sqlite->finalize(wst);
	}

	exec_sql(dbconn, "COMMIT");
	sqlite->close(odb);
	return sprint("ingested %d new triples from obsidian %s\n", added, opath);
}

format_stats(): string
{
	nt := query_count(dbconn, "SELECT COUNT(*) FROM triple");
	ns := query_count(dbconn, "SELECT COUNT(DISTINCT s) FROM triple");
	np := query_count(dbconn, "SELECT COUNT(DISTINCT p) FROM triple");
	return sprint("db %s\ntriples %d\nsubjects %d\npredicates %d\nlast_derived %d\nlast_rounds %d\n",
		dbpath, nt, ns, np, last_derived, last_rounds);
}

# --- Styx Navigator -----------------------------------------------------

mkdir(qid: Sys->Qid, name: string, perm: int): ref Sys->Dir
{
	d := ref sys->zerodir;
	d.qid = qid;
	if(qid.qtype & Sys->QTDIR)
		perm |= Sys->DMDIR;
	d.mode = perm;
	d.name = name;
	d.uid = user;
	d.gid = user;
	return d;
}

rootfiles := array[] of {
	(Qstats,  "stats",  8r444),
	(Qquery,  "query",  8r666),
	(Qload,   "load",   8r666),
	(Qreason, "reason", 8r666),
};

dirgen(p: big): (ref Sys->Dir, string)
{
	case int p {
	Qroot =>   return (mkdir(Sys->Qid(p, 0, Sys->QTDIR), ".", 8r555), nil);
	Qstats =>  return (mkdir(Sys->Qid(p, 0, Sys->QTFILE), "stats", 8r444), nil);
	Qquery =>  return (mkdir(Sys->Qid(p, 0, Sys->QTFILE), "query", 8r666), nil);
	Qload =>   return (mkdir(Sys->Qid(p, 0, Sys->QTFILE), "load", 8r666), nil);
	Qreason => return (mkdir(Sys->Qid(p, 0, Sys->QTFILE), "reason", 8r666), nil);
	}
	return (nil, Enotfound);
}

navigator(navops: chan of ref Navop)
{
	while((m := <-navops) != nil) {
	Pick:
		pick n := m {
		Stat =>
			n.reply <-= dirgen(n.path);
		Walk =>
			if(int n.path == Qroot) {
				if(n.name == "..") {
					n.reply <-= dirgen(big Qroot);
					break;
				}
				for(i := 0; i < len rootfiles; i++) {
					(qt, nm, nil) := rootfiles[i];
					if(n.name == nm) {
						n.reply <-= dirgen(big qt);
						break Pick;
					}
				}
			}
			n.reply <-= (nil, Enotfound);
		Readdir =>
			if(int n.path == Qroot) {
				cnt := n.count;
				for(i := n.offset; cnt > 0 && i < len rootfiles; i++) {
					(qt, nil, nil) := rootfiles[i];
					n.reply <-= dirgen(big qt);
					cnt--;
				}
			}
			n.reply <-= (nil, nil);
		}
	}
}

serveloop(tchan: chan of ref Tmsg, srv: ref Styxserver, pidc: chan of int, navops: chan of ref Navop)
{
	if(pidc != nil)
		pidc <-= sys->pctl(0, nil);

	for(;;) {
		gm := <-tchan;
		if(gm == nil) {
			navops <-= nil;
			if(dbconn != nil)
				sqlite->close(dbconn);
			return;
		}
		pick m := gm {
		Read =>
			(c, err) := srv.canread(m);
			if(c == nil) {
				srv.reply(ref Rmsg.Error(m.tag, err));
				break;
			}
			if(c.qtype & Sys->QTDIR) {
				srv.read(m);
				break;
			}
			case int c.path {
			Qstats =>	srv.reply(styxservers->readstr(m, format_stats()));
			Qquery =>	srv.reply(styxservers->readstr(m, query_res));
			Qload =>	srv.reply(styxservers->readstr(m, load_res));
			Qreason =>	srv.reply(styxservers->readstr(m, reason_res));
			* =>		srv.reply(ref Rmsg.Error(m.tag, Eperm));
			}
		Write =>
			(c, err) := srv.canwrite(m);
			if(c == nil) {
				srv.reply(ref Rmsg.Error(m.tag, err));
				break;
			}
			txt := string m.data;
			case int c.path {
			Qquery =>
				if(m.offset == big 0) query_buf = "";
				query_buf += txt;
				srv.reply(ref Rmsg.Write(m.tag, len m.data));
			Qload =>
				if(m.offset == big 0) load_buf = "";
				load_buf += txt;
				srv.reply(ref Rmsg.Write(m.tag, len m.data));
			Qreason =>
				if(m.offset == big 0) reason_buf = "";
				reason_buf += txt;
				srv.reply(ref Rmsg.Write(m.tag, len m.data));
			* =>
				srv.reply(ref Rmsg.Error(m.tag, Eperm));
			}
		Clunk =>
			c := srv.clunk(m);
			if(c == nil)
				break;
			if(c.isopen && (c.mode & 3) != Styx->OREAD) {
				case int c.path {
				Qquery =>
					q := trimws(query_buf);
					if(q != "") {
						(res, qerr) := sp->exec(dbconn, q);
						if(qerr != nil)
							query_res = "error: " + qerr + "\n";
						else
							query_res = res;
					}
				Qload =>
					req := trimws(load_buf);
					if(req != "") {
						(nt, toks) := sys->tokenize(req, " \t\n\r");
						if(nt >= 2 && hd toks == "file")
							load_res = load_turtle_file(hd tl toks);
						else if(nt >= 2 && hd toks == "obsidian")
							load_res = load_obsidian_db(hd tl toks);
						else {
							# Write temp .ttl and parse
							tmp := sprint("/tmp/kgfs_load_%d.ttl", sys->pctl(0, nil));
							fd := sys->create(tmp, Sys->OWRITE, 8r666);
							if(fd != nil) {
								b := array of byte req;
								sys->write(fd, b, len b);
								fd = nil;
								load_res = load_turtle_file(tmp);
								sys->remove(tmp);
							} else {
								load_res = "error: cannot create temp ttl\n";
							}
						}
					}
				Qreason =>
					req := trimws(reason_buf);
					d := 0;
					r := 0;
					if(req == "" || req == "rdfs")
						(d, r) = rsn->run_rdfs(dbconn);
					else
						(d, r) = rsn->run_rules(dbconn, req);
					last_derived = d;
					last_rounds = r;
					reason_res = sprint("derived %d new triples in %d rounds\n", d, r);
				}
			}
		* =>
			srv.default(gm);
		}
	}
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	sys->pctl(Sys->NEWPGRP, nil);
	styx = load Styx Styx->PATH;
	styxservers = load Styxservers Styxservers->PATH;
	str = load String String->PATH;
	arg := load Arg Arg->PATH;
	sqlite = load Sqlite Sqlite->PATH;
	turtle = load Turtle Turtle->PATH;
	sp = load Sparql11 Sparql11->PATH;
	rsn = load Reasoner Reasoner->PATH;

	styx->init();
	styxservers->init(styx);
	turtle->init();
	sp->init();
	rsn->init();

	mntpt := "";
	obsidian_pre := "";
	ttl_pre := "";

	arg->init(args);
	arg->setusage("kgfs [-D] [-m mntpt] [-d kg.db] [-o obsidian.db] [-t file.ttl]");
	while((o := arg->opt()) != 0)
		case o {
		'D' =>	styxservers->traceset(1);
		'm' =>	mntpt = arg->earg();
		'd' =>	dbpath = arg->earg();
		'o' =>	obsidian_pre = arg->earg();
		't' =>	ttl_pre = arg->earg();
		* =>	arg->usage();
		}

	rc: int;
	(dbconn, rc) = sqlite->open(dbpath);
	if(rc != Sqlite->OK || dbconn == nil) {
		sys->fprint(sys->fildes(2), "kgfs: cannot open %s (rc=%d)\n", dbpath, rc);
		raise "fail:open";
	}
	sp->ensure_db(dbconn);

	if(ttl_pre != "")
		load_res = load_turtle_file(ttl_pre);
	if(obsidian_pre != "")
		load_res = load_obsidian_db(obsidian_pre);

	navops := chan of ref Navop;
	spawn navigator(navops);

	if(mntpt != "") {
		fds := array[2] of ref Sys->FD;
		if(sys->pipe(fds) < 0)
			raise "fail:pipe";
		(tchan, srv) := Styxserver.new(fds[0], Navigator.new(navops), big Qroot);
		fds[0] = nil;
		pidc := chan of int;
		spawn serveloop(tchan, srv, pidc, navops);
		<-pidc;
		if(sys->mount(fds[1], nil, mntpt, Sys->MREPL|Sys->MCREATE, nil) < 0) {
			sys->fprint(sys->fildes(2), "kgfs: mount on %s: %r\n", mntpt);
			raise "fail:mount";
		}
	} else {
		(tchan, srv) := Styxserver.new(sys->fildes(0), Navigator.new(navops), big Qroot);
		serveloop(tchan, srv, nil, navops);
	}
}
