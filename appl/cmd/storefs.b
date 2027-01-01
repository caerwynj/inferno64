implement Storefs;

#
# storefs — Styx/9P App & Card Catalog server for Inferno (!Store).
#
# Scans /Apps/!* bundles and serves a structured catalog over Styx:
#   /catalog         R: tab-separated catalog (name, category, status, target, description)
#   /installed       R: list of installed !App bundle names
#   /ctl             R: summary; W: refresh
#   /pkg/<name>/meta R: key=value metadata for bundle <name>
#   /pkg/<name>/run  R: contents of /Apps/<name>/!Run
#
# Usage:
#   storefs [-D] [-m mntpt] [-a appsdir]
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
include "readdir.m";
	readdir: Readdir;
include "string.m";
	str: String;
include "arg.m";

Storefs: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

Qroot, Qcatalog, Qinstalled, Qctl, Qpkgs, Qpdir, Qpmeta, Qprun: con iota;
TYPEMASK: con 16r1F;
SLOTSHIFT: con 5;

Pkg: adt {
	name:   string;
	cat:    string;
	desc:   string;
	target: string;
	run:    string;
	ready:  int;
};

user := "storefs";
appsdir := "/Apps";
pkgs: array of ref Pkg;
npkgs := 0;

mkpath(qt, slot: int): big
{
	return (big slot << SLOTSHIFT) | big (qt & TYPEMASK);
}

qtype(p: big): int
{
	return int (p & big TYPEMASK);
}

qslot(p: big): int
{
	return int (p >> SLOTSHIFT);
}

read_small(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return "";
	buf := array[4096] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return "";
	return string buf[0:n];
}

classify_pkg(name: string): (string, string)
{
	case name {
	"!Claw" =>      return ("AI & Agents", "Persistent Claw AI assistant Tk client");
	"!Lobby" =>     return ("AI & Agents", "Spree multi-agent lobby live observer");
	"!Vault" =>     return ("AI & Agents", "Obsidian Memory Palace browser with FTS5, topics & wikilinks");
	"!OwenMon" =>   return ("Compute & Science", "Owen distributed compute grid Job Monitor");
	"!OwenSched" => return ("Compute & Science", "Owen distributed compute grid Node Monitor");
	"!Sqlite" =>    return ("Compute & Science", "Graphical SQLite3 + FTS5 database browser and SQL runner");
	"!Calc" =>      return ("Compute & Science", "Scientific calculator");
	"!Treemap" =>   return ("Compute & Science", "Interactive filesystem treemap visualizer");
	"!Registry" =>  return ("System", "Inferno /mnt/registry network service browser & action launcher");
	"!Namespace" => return ("System", "Interactive /prog/<pid>/ns 9P namespace browser");
	"!Store" =>     return ("System", "Styx-backed Inferno !Apps & cards catalog browser");
	"!Shell" =>     return ("System", "Inferno graphical shell terminal");
	"!VT100" =>     return ("System", "VT100 terminal emulator (novt)");
	"!SSH" =>       return ("Network", "SSH remote terminal client");
	"!Telnet" =>    return ("Network", "Telnet remote client");
	"!IRC" =>       return ("Network", "IRC client backed by ircfs");
	"!Torrent" =>   return ("Network", "BitTorrent client");
	"!Charon" =>    return ("Network", "Inferno web & Gemini browser");
	"!Brutus" =>    return ("Productivity", "Rich text and Markdown editor/renderer");
	"!Vixen" =>     return ("Productivity", "Vi-style modal text editor");
	"!Edit" =>      return ("Productivity", "Lightweight Tk text editor");
	"!Acme" =>      return ("Productivity", "Plan 9 Acme programming environment");
	"!Paint" =>     return ("Media & Fun", "Tk bitmap drawing & paint editor");
	"!MidiPlay" =>  return ("Media & Fun", "MIDI music player");
	"!Cards" =>     return ("Media & Fun", "Spree card games");
	}
	return ("Apps", "Inferno desktop !App bundle");
}

extract_target(run_txt: string): string
{
	(nil, lines) := sys->tokenize(run_txt, "\n\r");
	last := "";
	for(; lines != nil; lines = tl lines) {
		ln := hd lines;
		if(len ln == 0 || ln[0] == '#')
			continue;
		(nt, toks) := sys->tokenize(ln, " \t");
		if(nt < 1) continue;
		c := hd toks;
		if(c == "load" || c == "or" || c == "if" || c == "mkdir" || c == "mount")
			continue;
		last = c;
	}
	return last;
}

target_exists(t: string): int
{
	if(t == "")
		return 0;
	(ok1, nil) := sys->stat("/dis/" + t + ".dis");
	if(ok1 >= 0) return 1;
	(ok2, nil) := sys->stat("/dis/" + t);
	if(ok2 >= 0) return 1;
	(ok3, nil) := sys->stat(t);
	return ok3 >= 0;
}

scan_apps()
{
	(dirs, n) := readdir->init(appsdir, Readdir->NAME | Readdir->COMPACT);
	if(n <= 0) {
		pkgs = array[0] of ref Pkg;
		npkgs = 0;
		return;
	}
	plist: list of ref Pkg;
	cnt := 0;
	for(i := 0; i < n; i++) {
		nm := dirs[i].name;
		if(len nm < 2 || nm[0] != '!')
			continue;
		runpath := appsdir + "/" + nm + "/!Run";
		(ok, nil) := sys->stat(runpath);
		if(ok < 0)
			continue;
		rtxt := read_small(runpath);
		tgt := extract_target(rtxt);
		(cat, desc) := classify_pkg(nm);
		rdy := target_exists(tgt);
		plist = ref Pkg(nm, cat, desc, tgt, rtxt, rdy) :: plist;
		cnt++;
	}
	pkgs = array[cnt] of ref Pkg;
	for(i = cnt - 1; i >= 0; i--) {
		pkgs[i] = hd plist;
		plist = tl plist;
	}
	npkgs = cnt;
}

format_catalog(): string
{
	out := "";
	for(i := 0; i < npkgs; i++) {
		p := pkgs[i];
		st := "installed";
		if(!p.ready) st = "missing-bin";
		out += sprint("%s\t%s\t%s\t%s\t%s\n", p.name, p.cat, st, p.target, p.desc);
	}
	return out;
}

format_installed(): string
{
	out := "";
	for(i := 0; i < npkgs; i++)
		out += pkgs[i].name + "\n";
	return out;
}

find_pkg_idx(name: string): int
{
	for(i := 0; i < npkgs; i++)
		if(pkgs[i].name == name)
			return i;
	return -1;
}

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
	(Qcatalog,   "catalog",   8r444, Sys->QTFILE),
	(Qinstalled, "installed", 8r444, Sys->QTFILE),
	(Qctl,       "ctl",       8r666, Sys->QTFILE),
	(Qpkgs,      "pkg",       8r555, Sys->QTDIR),
};

dirgen(p: big): (ref Sys->Dir, string)
{
	t := qtype(p);
	s := qslot(p);
	case t {
	Qroot =>      return (mkdir(Sys->Qid(p, 0, Sys->QTDIR), ".", 8r555), nil);
	Qcatalog =>   return (mkdir(Sys->Qid(p, 0, Sys->QTFILE), "catalog", 8r444), nil);
	Qinstalled => return (mkdir(Sys->Qid(p, 0, Sys->QTFILE), "installed", 8r444), nil);
	Qctl =>       return (mkdir(Sys->Qid(p, 0, Sys->QTFILE), "ctl", 8r666), nil);
	Qpkgs =>      return (mkdir(Sys->Qid(p, 0, Sys->QTDIR), "pkg", 8r555), nil);
	Qpdir =>
		if(s < 0 || s >= npkgs)
			return (nil, Enotfound);
		return (mkdir(Sys->Qid(p, 0, Sys->QTDIR), pkgs[s].name, 8r555), nil);
	Qpmeta =>     return (mkdir(Sys->Qid(p, 0, Sys->QTFILE), "meta", 8r444), nil);
	Qprun =>      return (mkdir(Sys->Qid(p, 0, Sys->QTFILE), "run", 8r444), nil);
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
			t := qtype(n.path);
			s := qslot(n.path);
			case t {
			Qroot =>
				if(n.name == "..") {
					n.reply <-= dirgen(mkpath(Qroot, 0));
					break;
				}
				for(i := 0; i < len rootfiles; i++) {
					(qt, nm, nil, nil) := rootfiles[i];
					if(n.name == nm) {
						n.reply <-= dirgen(mkpath(qt, 0));
						break Pick;
					}
				}
				n.reply <-= (nil, Enotfound);
			Qpkgs =>
				if(n.name == "..") {
					n.reply <-= dirgen(mkpath(Qroot, 0));
					break;
				}
				idx := find_pkg_idx(n.name);
				if(idx >= 0) {
					n.reply <-= dirgen(mkpath(Qpdir, idx));
					break;
				}
				n.reply <-= (nil, Enotfound);
			Qpdir =>
				if(n.name == "..") {
					n.reply <-= dirgen(mkpath(Qpkgs, 0));
					break;
				}
				if(n.name == "meta") {
					n.reply <-= dirgen(mkpath(Qpmeta, s));
					break;
				}
				if(n.name == "run") {
					n.reply <-= dirgen(mkpath(Qprun, s));
					break;
				}
				n.reply <-= (nil, Enotfound);
			* =>
				n.reply <-= (nil, Enotfound);
			}
		Readdir =>
			t := qtype(n.path);
			s := qslot(n.path);
			case t {
			Qroot =>
				cnt := n.count;
				for(i := n.offset; cnt > 0 && i < len rootfiles; i++) {
					(qt, nil, nil, nil) := rootfiles[i];
					n.reply <-= dirgen(mkpath(qt, 0));
					cnt--;
				}
				n.reply <-= (nil, nil);
			Qpkgs =>
				cnt := n.count;
				for(i := n.offset; cnt > 0 && i < npkgs; i++) {
					n.reply <-= dirgen(mkpath(Qpdir, i));
					cnt--;
				}
				n.reply <-= (nil, nil);
			Qpdir =>
				cnt := n.count;
				if(n.offset == 0 && cnt > 0) { n.reply <-= dirgen(mkpath(Qpmeta, s)); cnt--; }
				if(n.offset <= 1 && cnt > 0) { n.reply <-= dirgen(mkpath(Qprun, s)); cnt--; }
				n.reply <-= (nil, nil);
			* =>
				n.reply <-= (nil, nil);
			}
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
			t := qtype(c.path);
			s := qslot(c.path);
			case t {
			Qcatalog =>   srv.reply(styxservers->readstr(m, format_catalog()));
			Qinstalled => srv.reply(styxservers->readstr(m, format_installed()));
			Qctl =>       srv.reply(styxservers->readstr(m, sprint("appsdir %s\npackages %d\n", appsdir, npkgs)));
			Qpmeta =>
				if(s < 0 || s >= npkgs) { srv.reply(ref Rmsg.Error(m.tag, Enotfound)); break; }
				p := pkgs[s];
				srv.reply(styxservers->readstr(m, sprint(
					"name %s\ncategory %s\ntarget %s\nready %d\ndescription %s\n",
					p.name, p.cat, p.target, p.ready, p.desc)));
			Qprun =>
				if(s < 0 || s >= npkgs) { srv.reply(ref Rmsg.Error(m.tag, Enotfound)); break; }
				srv.reply(styxservers->readstr(m, pkgs[s].run));
			* =>
				srv.reply(ref Rmsg.Error(m.tag, Eperm));
			}
		Write =>
			(c, err) := srv.canwrite(m);
			if(c == nil) {
				srv.reply(ref Rmsg.Error(m.tag, err));
				break;
			}
			if(qtype(c.path) != Qctl) {
				srv.reply(ref Rmsg.Error(m.tag, Eperm));
				break;
			}
			(nt, toks) := sys->tokenize(string m.data, " \t\n\r");
			if(nt >= 1 && hd toks == "refresh")
				scan_apps();
			srv.reply(ref Rmsg.Write(m.tag, len m.data));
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
	readdir = load Readdir Readdir->PATH;
	str = load String String->PATH;
	arg := load Arg Arg->PATH;

	styx->init();
	styxservers->init(styx);

	mntpt := "";
	arg->init(args);
	arg->setusage("storefs [-D] [-m mntpt] [-a appsdir]");
	while((o := arg->opt()) != 0)
		case o {
		'D' =>	styxservers->traceset(1);
		'm' =>	mntpt = arg->earg();
		'a' =>	appsdir = arg->earg();
		* =>	arg->usage();
		}

	scan_apps();

	navops := chan of ref Navop;
	spawn navigator(navops);

	if(mntpt != "") {
		fds := array[2] of ref Sys->FD;
		if(sys->pipe(fds) < 0)
			raise "fail:pipe";
		(tchan, srv) := Styxserver.new(fds[0], Navigator.new(navops), mkpath(Qroot, 0));
		fds[0] = nil;
		pidc := chan of int;
		spawn serveloop(tchan, srv, pidc, navops);
		<-pidc;
		if(sys->mount(fds[1], nil, mntpt, Sys->MREPL|Sys->MCREATE, nil) < 0)
			raise "fail:mount";
	} else {
		(tchan, srv) := Styxserver.new(sys->fildes(0), Navigator.new(navops), mkpath(Qroot, 0));
		serveloop(tchan, srv, nil, navops);
	}
}
