implement Dataview;

#
# dataview — Obsidian YAML Frontmatter Property Query CLI over obsidian.db.
#
# Usage:
#   dataview [-d dbpath] -l                  # list all property keys & counts
#   dataview [-d dbpath] -k key              # list values for a property key
#   dataview [-d dbpath] key=val [key2=val2] # exact match (AND across filters)
#   dataview [-d dbpath] key~substr          # substring match (LIKE)
#

include "sys.m";
	sys: Sys;
	print, sprint, fprint, fildes: import sys;
include "draw.m";
include "sqlite.m";
	sqlite: Sqlite;
include "arg.m";
	arg: Arg;

Dataview: module {
	init: fn(nil: ref Draw->Context, args: list of string);
};

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	sqlite = load Sqlite Sqlite->PATH;
	arg = load Arg Arg->PATH;

	dbpath := "/usr/inferno/obsidian.db";
	listkeys := 0;
	keyvals := "";

	arg->init(args);
	arg->setusage("dataview [-d dbpath] [-l | -k key | key=val | key~substr ...]");
	while((c := arg->opt()) != 0)
		case c {
		'd' => dbpath = arg->earg();
		'l' => listkeys = 1;
		'k' => keyvals = arg->earg();
		* => arg->usage();
		}
	filters := arg->argv();

	(db, rc) := sqlite->open(dbpath);
	if(rc != Sqlite->OK || db == nil) {
		fprint(fildes(2), "dataview: cannot open %s (rc=%d)\n", dbpath, rc);
		raise "fail:open";
	}

	if(listkeys || (keyvals == "" && filters == nil)) {
		(st, prc) := sqlite->prepare(db,
			"SELECT key, count(*), count(DISTINCT note_id) FROM note_props GROUP BY key ORDER BY count(*) DESC, key;");
		if(prc != Sqlite->OK || st == nil) {
			fprint(fildes(2), "dataview: note_props table missing? Run `mdindex -w` first.\n");
			sqlite->close(db);
			raise "fail:query";
		}
		print("%-20s %7s %7s\n", "KEY", "VALUES", "NOTES");
		while(sqlite->step(st) == Sqlite->ROW)
			print("%-20s %7d %7d\n", sqlite->column_text(st, 0), sqlite->column_int(st, 1), sqlite->column_int(st, 2));
		sqlite->finalize(st);
		sqlite->close(db);
		return;
	}

	if(keyvals != "") {
		(st, prc) := sqlite->prepare(db,
			"SELECT val, count(DISTINCT note_id) FROM note_props WHERE key = ?1 GROUP BY val ORDER BY count(*) DESC, val LIMIT 80;");
		if(prc != Sqlite->OK || st == nil) {
			sqlite->close(db);
			raise "fail:query";
		}
		sqlite->bind_text(st, 1, keyvals);
		print("Values for '%s':\n", keyvals);
		while(sqlite->step(st) == Sqlite->ROW)
			print("  %4d  %s\n", sqlite->column_int(st, 1), sqlite->column_text(st, 0));
		sqlite->finalize(st);
		sqlite->close(db);
		return;
	}

	# Build AND-composed EXISTS query across filters
	sql := "SELECT n.id, n.title, n.folder FROM notes n WHERE 1=1";
	klist: list of string;
	vlist: list of string;
	op_like: list of int;
	pidx := 1;
	for(l := filters; l != nil; l = tl l) {
		f := hd l;
		(k, op, v) := splitfilter(f);
		if(k == "") {
			fprint(fildes(2), "dataview: invalid filter '%s' (expected key=val or key~substr)\n", f);
			sqlite->close(db);
			raise "fail:filter";
		}
		if(op == '~') {
			sql += sprint(" AND EXISTS (SELECT 1 FROM note_props p WHERE p.note_id = n.id AND p.key = ?%d AND lower(p.val) LIKE lower(?%d))", pidx, pidx+1);
			v = "%" + v + "%";
		} else {
			sql += sprint(" AND EXISTS (SELECT 1 FROM note_props p WHERE p.note_id = n.id AND p.key = ?%d AND lower(p.val) = lower(?%d))", pidx, pidx+1);
		}
		pidx += 2;
		klist = appendstr(klist, k);
		vlist = appendstr(vlist, v);
		op_like = (op == '~') :: op_like;
	}
	sql += " ORDER BY n.id LIMIT 200;";

	(st, prc) := sqlite->prepare(db, sql);
	if(prc != Sqlite->OK || st == nil) {
		fprint(fildes(2), "dataview: query prepare failed (%d)\n", prc);
		sqlite->close(db);
		raise "fail:query";
	}
	bidx := 1;
	kl := klist;
	vl := vlist;
	while(kl != nil && vl != nil) {
		sqlite->bind_text(st, bidx++, hd kl);
		sqlite->bind_text(st, bidx++, hd vl);
		kl = tl kl;
		vl = tl vl;
	}

	cnt := 0;
	while(sqlite->step(st) == Sqlite->ROW) {
		id := sqlite->column_int(st, 0);
		title := sqlite->column_text(st, 1);
		folder := sqlite->column_text(st, 2);
		if(folder == "") folder = ".";
		print("[%d] %s  (%s)\n", id, title, folder);
		cnt++;
	}
	sqlite->finalize(st);
	sqlite->close(db);
	print("--- %d matching notes ---\n", cnt);
}

splitfilter(s: string): (string, int, string)
{
	for(i := 0; i < len s; i++) {
		if(s[i] == '=' || s[i] == '~')
			return (s[:i], s[i], s[i+1:]);
	}
	return ("", 0, "");
}

appendstr(l: list of string, s: string): list of string
{
	if(l == nil) return s :: nil;
	return hd l :: appendstr(tl l, s);
}
