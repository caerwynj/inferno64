implement Sensecollect;

#
# sensecollect — Home Sense Fabric ("100 Picos") SQLite3 collector (home.db).
#
# Discovers `resource sensor` Styx nodes in /mnt/registry (and/or polls local
# mounted sensor paths via -p), reads temp/door/motion/button/sensorevent, and
# stores structured time-series readings in SQLite3 (/usr/inferno/home.db).
#
# Usage:
#   sensecollect [-1] [-i secs] [-d home.db] [-p name=mntpt] ...
#   sensecollect query [-d home.db] [-n limit]
#

include "sys.m";
	sys: Sys;
	print, sprint: import sys;
include "draw.m";
include "daytime.m";
	daytime: Daytime;
include "dial.m";
	dial: Dial;
include "string.m";
	str: String;
include "arg.m";
	arg: Arg;
include "sqlite.m";
	sqlite: Sqlite;

Sensecollect: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

DEFAULT_DB: con "/usr/inferno/home.db";

LocalNode: adt {
	name: string;
	path: string;
};

trimws(s: string): string
{
	while(len s > 0 && (s[0] == ' ' || s[0] == '\t' || s[0] == '\n' || s[0] == '\r'))
		s = s[1:];
	while(len s > 0 && (s[len s - 1] == ' ' || s[len s - 1] == '\t' || s[len s - 1] == '\n' || s[len s - 1] == '\r'))
		s = s[:len s - 1];
	return s;
}

read_small(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return nil;
	out := "";
	buf := array[4096] of byte;
	for(;;) {
		n := sys->read(fd, buf, len buf);
		if(n <= 0)
			break;
		out += string buf[0:n];
		if(len out >= 65536)
			break;
	}
	if(len out == 0)
		return nil;
	return trimws(out);
}

exec_sql(db: ref Sqlite->Conn, q: string)
{
	(st, rc) := sqlite->prepare(db, q);
	if(rc == Sqlite->OK && st != nil) {
		sqlite->step(st);
		sqlite->finalize(st);
	}
}

init_db(db: ref Sqlite->Conn)
{
	exec_sql(db,
		"CREATE TABLE IF NOT EXISTS nodes (" +
		"  name TEXT PRIMARY KEY," +
		"  addr TEXT," +
		"  last_seen INTEGER," +
		"  status TEXT" +
		")");
	exec_sql(db,
		"CREATE TABLE IF NOT EXISTS readings (" +
		"  id INTEGER PRIMARY KEY AUTOINCREMENT," +
		"  ts INTEGER NOT NULL," +
		"  node TEXT NOT NULL," +
		"  sensor TEXT NOT NULL," +
		"  val REAL," +
		"  raw TEXT" +
		")");
	exec_sql(db, "CREATE INDEX IF NOT EXISTS idx_readings_node_ts ON readings(node, ts)");
	exec_sql(db,
		"CREATE TABLE IF NOT EXISTS alerts (" +
		"  id INTEGER PRIMARY KEY AUTOINCREMENT," +
		"  ts INTEGER NOT NULL," +
		"  node TEXT NOT NULL," +
		"  kind TEXT NOT NULL," +
		"  message TEXT" +
		")");
}

log_reading(db: ref Sqlite->Conn, ts: int, node, sensor: string, val: real, raw: string)
{
	(st, rc) := sqlite->prepare(db,
		"INSERT INTO readings (ts, node, sensor, val, raw) VALUES (?, ?, ?, ?, ?)");
	if(rc != Sqlite->OK || st == nil)
		return;
	sqlite->bind_int(st, 1, ts);
	sqlite->bind_text(st, 2, node);
	sqlite->bind_text(st, 3, sensor);
	sqlite->bind_real(st, 4, val);
	sqlite->bind_text(st, 5, raw);
	sqlite->step(st);
	sqlite->finalize(st);
}

log_node(db: ref Sqlite->Conn, ts: int, name, addr, status: string)
{
	(st, rc) := sqlite->prepare(db,
		"INSERT OR REPLACE INTO nodes (name, addr, last_seen, status) VALUES (?, ?, ?, ?)");
	if(rc != Sqlite->OK || st == nil)
		return;
	sqlite->bind_text(st, 1, name);
	sqlite->bind_text(st, 2, addr);
	sqlite->bind_int(st, 3, ts);
	sqlite->bind_text(st, 4, status);
	sqlite->step(st);
	sqlite->finalize(st);
}

poll_dir(db: ref Sqlite->Conn, name, addr, dir: string): int
{
	ts := daytime->now();
	ev := read_small(dir + "/sensorevent");
	cnt := 0;
	if(ev != nil && ev != "") {
		log_node(db, ts, name, addr, "online");
		(nil, toks) := sys->tokenize(ev, " \t");
		for(; toks != nil; toks = tl toks) {
			(k, v) := str->splitstrl(hd toks, "=");
			if(len v < 2)
				continue;
			v = v[1:];
			if(k == "node")
				continue;
			num := 0.0;
			if(v == "open" || v == "pressed")
				num = 1.0;
			else if(v == "closed" || v == "released")
				num = 0.0;
			else
				num = real v;
			log_reading(db, ts, name, k, num, v);
			cnt++;
		}
		return cnt;
	}

	# Fallback: poll individual files (temp, door, motion, button)
	t := read_small(dir + "/temp");
	d := read_small(dir + "/door");
	m := read_small(dir + "/motion");
	b := read_small(dir + "/button");
	if(t == nil && d == nil && m == nil && b == nil) {
		log_node(db, ts, name, addr, "unreachable");
		return 0;
	}
	log_node(db, ts, name, addr, "online");
	if(t != nil) { log_reading(db, ts, name, "temp", real t, t); cnt++; }
	if(d != nil) {
		dv := 0.0;
		if(d == "open") dv = 1.0;
		log_reading(db, ts, name, "door", dv, d);
		cnt++;
	}
	if(m != nil) { log_reading(db, ts, name, "motion", real m, m); cnt++; }
	if(b != nil) {
		bv := 0.0;
		if(len b >= 7 && b[:7] == "pressed") bv = 1.0;
		log_reading(db, ts, name, "button", bv, b);
		cnt++;
	}
	return cnt;
}

# Discover `resource sensor` entries from /mnt/registry/index
poll_registry(db: ref Sqlite->Conn): int
{
	idx := read_small("/mnt/registry/index");
	if(idx == nil || idx == "")
		return 0;
	total := 0;
	(nil, lines) := sys->tokenize(idx, "\n");
	for(; lines != nil; lines = tl lines) {
		ln := hd lines;
		(l, r) := str->splitstrl(ln, "resource sensor");
		if(len r == 0 && l == ln)
			continue;
		(nt, toks) := sys->tokenize(ln, " \t");
		if(nt < 1)
			continue;
		addr := hd toks;
		# Extract sysname if present
		name := addr;
		for(tl1 := tl toks; tl1 != nil && tl tl1 != nil; tl1 = tl tl1) {
			if(hd tl1 == "sysname") {
				name = hd tl tl1;
				break;
			}
		}
		c := dial->dial(addr, nil);
		if(c == nil) {
			log_node(db, daytime->now(), name, addr, "dial-failed");
			continue;
		}
		mnt := sprint("/tmp/sense_%d", sys->pctl(0, nil));
		sys->create(mnt, Sys->OREAD, Sys->DMDIR | 8r755);
		if(sys->mount(c.dfd, nil, mnt, Sys->MREPL, nil) >= 0) {
			total += poll_dir(db, name, addr, mnt);
			sys->unmount(nil, mnt);
		} else {
			log_node(db, daytime->now(), name, addr, "mount-failed");
		}
		sys->remove(mnt);
	}
	return total;
}

cmd_query(db: ref Sqlite->Conn, lim: int)
{
	print("=== Nodes ===\n");
	(st, rc) := sqlite->prepare(db, "SELECT name, addr, status, last_seen FROM nodes ORDER BY name");
	if(rc == Sqlite->OK && st != nil) {
		while(sqlite->step(st) == Sqlite->ROW)
			print("  %-16s %-24s %-10s ts=%d\n",
				sqlite->column_text(st, 0), sqlite->column_text(st, 1),
				sqlite->column_text(st, 2), sqlite->column_int(st, 3));
		sqlite->finalize(st);
	}
	print("=== Recent Readings (limit %d) ===\n", lim);
	(st2, rc2) := sqlite->prepare(db,
		sprint("SELECT ts, node, sensor, val, raw FROM readings ORDER BY id DESC LIMIT %d", lim));
	if(rc2 == Sqlite->OK && st2 != nil) {
		while(sqlite->step(st2) == Sqlite->ROW)
			print("  ts=%d  %-12s %-14s val=%.2f  raw=%s\n",
				sqlite->column_int(st2, 0), sqlite->column_text(st2, 1),
				sqlite->column_text(st2, 2), sqlite->column_real(st2, 3),
				sqlite->column_text(st2, 4));
		sqlite->finalize(st2);
	}
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	daytime = load Daytime Daytime->PATH;
	dial = load Dial Dial->PATH;
	str = load String String->PATH;
	arg = load Arg Arg->PATH;
	sqlite = load Sqlite Sqlite->PATH;

	dbpath := DEFAULT_DB;
	oneshot := 0;
	interval := 30;
	lim := 20;
	qmode := 0;
	locals: list of ref LocalNode;

	if(len args >= 2 && hd tl args == "query") {
		qmode = 1;
		args = hd args :: tl tl args;
	}

	arg->init(args);
	arg->setusage("sensecollect [-1] [-i secs] [-d home.db] [-p name=mntpt] | sensecollect query [-d home.db] [-n limit]");
	while((o := arg->opt()) != 0)
		case o {
		'1' =>	oneshot = 1;
		'i' =>	interval = int arg->earg();
		'd' =>	dbpath = arg->earg();
		'n' =>	lim = int arg->earg();
		'p' =>
			spec := arg->earg();
			(nm, pt) := str->splitstrl(spec, "=");
			if(len pt >= 2)
				locals = ref LocalNode(nm, pt[1:]) :: locals;
			else
				locals = ref LocalNode(spec, spec) :: locals;
		* =>	arg->usage();
		}

	(db, rc) := sqlite->open(dbpath);
	if(rc != Sqlite->OK || db == nil) {
		sys->fprint(sys->fildes(2), "sensecollect: cannot open %s (rc=%d)\n", dbpath, rc);
		raise "fail:open";
	}
	init_db(db);

	if(qmode) {
		cmd_query(db, lim);
		sqlite->close(db);
		return;
	}

	for(;;) {
		exec_sql(db, "BEGIN");
		n := poll_registry(db);
		for(ll := locals; ll != nil; ll = tl ll) {
			ln := hd ll;
			n += poll_dir(db, ln.name, "local:" + ln.path, ln.path);
		}
		exec_sql(db, "COMMIT");
		print("sensecollect: recorded %d sensor readings into %s\n", n, dbpath);
		if(oneshot)
			break;
		sys->sleep(interval * 1000);
	}
	sqlite->close(db);
}
