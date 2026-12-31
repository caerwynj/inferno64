implement WmSqlite;

#
# wm/sqlite — Inferno Tk graphical SQLite3 browser.
#
# Features:
#   - Open one or more SQLite3 databases via the Selectfile path selector
#     (or on the command line: wm/sqlite [dbfile ...])
#   - Switch between open databases and close individual databases
#   - Browse tables & views; selecting a table displays its column schema
#     (name, type, PK, NOT NULL) and paginated rows in an aligned grid
#   - Enter and execute arbitrary SQL statements (SELECT, PRAGMA, DML, DDL,
#     FTS5 queries, multi-statement scripts) against the active database
#
# Usage:
#   wm/sqlite [dbfile ...]
#

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "draw.m";
	draw: Draw;
	Rect: import draw;
include "tk.m";
	tk: Tk;
include "tkclient.m";
	tkclient: Tkclient;
include "selectfile.m";
	selectfile: Selectfile;
include "string.m";
	str: String;
include "workdir.m";
	workdir: Workdir;
include "sqlite.m";
	sqlite: Sqlite;

WmSqlite: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

PAGE_SIZE: con 100;
MAX_CELL_LEN: con 64;
MAX_QUERY_ROWS: con 500;

DbEntry: adt {
	path:	string;
	label:	string;
	conn:	ref Sqlite->Conn;
};

TableEntry: adt {
	name:	string;
	ttype:	string;	# "table" or "view"
};

ColInfo: adt {
	name:		string;
	ctype:		string;
	notnull:	int;
	pk:		int;
};

dbs: array of ref DbEntry;
ndbs := 0;
curdb := -1;

tables: array of ref TableEntry;
ntables := 0;
curtable := "";
curpage := 0;
curtotal := 0;
lastdir := "/usr/inferno";

FONT_UI:   con "/fonts/charon/plain.normal.font";
FONT_BOLD: con "/fonts/charon/bold.normal.font";
FONT_MONO: con "/fonts/vera/veramono/veramono.12.font";

tkcfg := array[] of {
	# Top toolbar
	"frame .bar -bd 1 -relief raised -bg #e6ecf0",
	"button .bar.open -text {Open DB...} -font " + FONT_BOLD + " -command {send cmd open}",
	"button .bar.close -text {Close DB} -font " + FONT_UI + " -command {send cmd close}",
	"button .bar.ref -text {Refresh} -font " + FONT_UI + " -command {send cmd refresh}",
	"button .bar.schema -text {Schema} -font " + FONT_UI + " -command {send cmd schema}",
	"button .bar.prev -text {< Prev} -font " + FONT_UI + " -command {send cmd prev}",
	"button .bar.next -text {Next >} -font " + FONT_UI + " -command {send cmd next}",
	"label .bar.pg -text {} -bg #e6ecf0 -fg #334455 -font " + FONT_UI,
	"label .bar.st -text {No database open} -bg #e6ecf0 -fg #224466 -font " + FONT_UI,
	"pack .bar.open .bar.close .bar.ref .bar.schema .bar.prev .bar.next .bar.pg -side left -padx 2 -pady 2",
	"pack .bar.st -side right -padx 6",

	# Main split area: left sidebar (databases + tables), right pane (columns + rows)
	"frame .main",

	# Left sidebar
	"frame .main.left -width 210 -bd 1 -relief sunken -bg #f2f5f8",

	"label .main.left.dlbl -text {Databases} -anchor w -bg #dce4ec -fg #112233 -font " + FONT_BOLD,
	"frame .main.left.df",
	"scrollbar .main.left.df.sb -command {.main.left.df.lb yview}",
	"listbox .main.left.df.lb -width 190 -height 100 -bg #ffffff -fg #111111 -selectbackground #3366aa -selectforeground #ffffff -font " + FONT_UI + " -yscrollcommand {.main.left.df.sb set}",
	"pack .main.left.df.sb -side right -fill y",
	"pack .main.left.df.lb -side left -fill both -expand 1",

	"label .main.left.tlbl -text {Tables & Views} -anchor w -bg #dce4ec -fg #112233 -font " + FONT_BOLD,
	"frame .main.left.tf",
	"scrollbar .main.left.tf.sb -command {.main.left.tf.lb yview}",
	"listbox .main.left.tf.lb -width 190 -height 260 -bg #ffffff -fg #111111 -selectbackground #3366aa -selectforeground #ffffff -font " + FONT_UI + " -yscrollcommand {.main.left.tf.sb set}",
	"pack .main.left.tf.sb -side right -fill y",
	"pack .main.left.tf.lb -side left -fill both -expand 1",

	"pack .main.left.dlbl -fill x",
	"pack .main.left.df -fill x -padx 2 -pady 2",
	"pack .main.left.tlbl -fill x -pady 2",
	"pack .main.left.tf -fill both -expand 1 -padx 2 -pady 2",

	# Right results pane
	"frame .main.right",

	# Columns / schema bar
	"frame .main.right.cf -bd 1 -relief sunken -bg #f4f7fa",
	"label .main.right.cf.lbl -text {Columns} -anchor w -bg #dce4ec -fg #112233 -font " + FONT_BOLD,
	"text .main.right.cf.txt -height 42 -wrap word -bg #f7f9fb -fg #223344 -font " + FONT_MONO,
	"pack .main.right.cf.lbl -fill x",
	"pack .main.right.cf.txt -fill x -padx 2 -pady 1",

	# Rows / query output grid (monospace, both X and Y scrollbars)
	"frame .main.right.rf -bd 1 -relief sunken",
	"scrollbar .main.right.rf.ysb -command {.main.right.rf.txt yview}",
	"scrollbar .main.right.rf.xsb -orient horizontal -command {.main.right.rf.txt xview}",
	"text .main.right.rf.txt -width 620 -height 310 -wrap none -bg #ffffff -fg #111111 -font " + FONT_MONO + " -yscrollcommand {.main.right.rf.ysb set} -xscrollcommand {.main.right.rf.xsb set}",
	".main.right.rf.txt tag configure hdr -bg #dde8f4 -fg #0e2a47",
	".main.right.rf.txt tag configure sep -fg #8899aa",
	".main.right.rf.txt tag configure rowalt -bg #f6f9fc",
	".main.right.rf.txt tag configure null -fg #888899",
	".main.right.rf.txt tag configure err -fg #bb1111",
	".main.right.rf.txt tag configure ok -fg #0a6633",
	".main.right.rf.txt tag configure meta -fg #445566",
	"grid .main.right.rf.txt -row 0 -column 0 -sticky nsew",
	"grid .main.right.rf.ysb -row 0 -column 1 -sticky ns",
	"grid .main.right.rf.xsb -row 1 -column 0 -sticky ew",
	"grid rowconfigure .main.right.rf 0 -weight 1",
	"grid columnconfigure .main.right.rf 0 -weight 1",

	"pack .main.right.cf -fill x -pady 1",
	"pack .main.right.rf -fill both -expand 1",

	"pack .main.left -side left -fill y -padx 2 -pady 2",
	"pack .main.right -side left -fill both -expand 1 -padx 2 -pady 2",

	# Bottom SQL editor panel
	"frame .sql -bd 1 -relief raised -bg #e6ecf0",
	"frame .sql.hdr -bg #e6ecf0",
	"label .sql.hdr.l -text {SQL Query} -bg #e6ecf0 -fg #112233 -font " + FONT_BOLD,
	"button .sql.hdr.run -text {Run SQL} -font " + FONT_BOLD + " -command {send cmd runsql}",
	"button .sql.hdr.clr -text {Clear} -font " + FONT_UI + " -command {send cmd clearsql}",
	"pack .sql.hdr.l -side left -padx 4",
	"pack .sql.hdr.clr .sql.hdr.run -side right -padx 3 -pady 2",

	"frame .sql.ef",
	"scrollbar .sql.ef.sb -command {.sql.ef.txt yview}",
	"text .sql.ef.txt -height 72 -wrap word -bg #ffffff -fg #111111 -font " + FONT_MONO + " -yscrollcommand {.sql.ef.sb set}",
	"pack .sql.ef.sb -side right -fill y",
	"pack .sql.ef.txt -side left -fill both -expand 1",

	"pack .sql.hdr -fill x",
	"pack .sql.ef -fill x -padx 3 -pady 2",

	# Top-level packing
	"pack .Wm_t -fill x",
	"pack .bar -fill x",
	"pack .main -fill both -expand 1",
	"pack .sql -fill x",
	"pack propagate . 0",

	# Bindings (use + so default listbox button/key handlers still run)
	"bind .main.left.df.lb <ButtonRelease-1> +{send cmd seldb}",
	"bind .main.left.df.lb {<Key-\n>} +{send cmd seldb}",
	"bind .main.left.tf.lb <ButtonRelease-1> +{send cmd seltbl}",
	"bind .main.left.tf.lb {<Key-\n>} +{send cmd seltbl}",
	"bind .sql.ef.txt {<Key-\r>} {send cmd runsql}",
};

nomod(p: string)
{
	sys->fprint(sys->fildes(2), "wm/sqlite: cannot load %s: %r\n", p);
	raise "fail:load";
}

init(ctxt: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	tk = load Tk Tk->PATH;
	if(tk == nil) nomod(Tk->PATH);
	tkclient = load Tkclient Tkclient->PATH;
	if(tkclient == nil) nomod(Tkclient->PATH);
	selectfile = load Selectfile Selectfile->PATH;
	if(selectfile == nil) nomod(Selectfile->PATH);
	str = load String String->PATH;
	if(str == nil) nomod(String->PATH);
	workdir = load Workdir Workdir->PATH;
	sqlite = load Sqlite Sqlite->PATH;
	if(sqlite == nil) nomod(Sqlite->PATH);

	sys->pctl(Sys->NEWPGRP, nil);
	tkclient->init();
	selectfile->init();

	if(workdir != nil) {
		wd := workdir->init();
		if(wd != nil && wd != "")
			lastdir = wd;
	}
	if(sys->stat("/usr/inferno").t0 >= 0 && lastdir == "/")
		lastdir = "/usr/inferno";

	if(ctxt == nil)
		ctxt = tkclient->makedrawcontext();
	if(ctxt == nil) {
		sys->fprint(sys->fildes(2), "wm/sqlite: no Draw->Context (run inside wm/wm)\n");
		raise "fail:nodraw";
	}

	dbs = array[8] of ref DbEntry;
	tables = array[16] of ref TableEntry;

	(top, wmchan) := tkclient->toplevel(ctxt, "", "SQLite3 Browser", Tkclient->Appl);
	if(top == nil) {
		sys->fprint(sys->fildes(2), "wm/sqlite: cannot create window\n");
		raise "fail:window";
	}

	cmdch := chan of string;
	opench := chan of string;
	tk->namechan(top, cmdch, "cmd");

	for(i := 0; i < len tkcfg; i++) {
		e := tk->cmd(top, tkcfg[i]);
		if(e != "" && e[0] == '!')
			sys->fprint(sys->fildes(2), "wm/sqlite: tk '%s': %s\n", tkcfg[i], e);
	}

	w := 860;
	h := 580;
	if(top.screenr.dx() > 0 && w > top.screenr.dx() - 20)
		w = top.screenr.dx() - 20;
	if(top.screenr.dy() > 0 && h > top.screenr.dy() - 40)
		h = top.screenr.dy() - 40;
	tk->cmd(top, sprint(". configure -width %d -height %d", w, h));

	tkclient->onscreen(top, nil);
	tkclient->startinput(top, "kbd" :: "ptr" :: nil);

	# Open any databases passed on the command line
	if(args != nil)
		args = tl args;
	opened_any := 0;
	for(; args != nil; args = tl args) {
		if(open_db(top, hd args))
			opened_any = 1;
	}
	if(!opened_any) {
		set_cols_text(top, "Click 'Open DB...' to select one or more SQLite3 database files.");
		clear_res(top);
		append_res(top, "SQLite3 Browser ready.\n\n", "ok");
		append_res(top, "• Click 'Open DB...' to open one or more .db / .sqlite files.\n", "meta");
		append_res(top, "• Select a database on the left to list its tables and views.\n", "meta");
		append_res(top, "• Select a table to inspect its columns and browse rows.\n", "meta");
		append_res(top, "• Enter SQL below and click 'Run SQL' to query or modify the active database.\n", "meta");
	}
	tk->cmd(top, "update");

	picking := 0;

	main: for(;;) alt {
	s := <-top.ctxt.kbd =>
		tk->keyboard(top, s);
	s := <-top.ctxt.ptr =>
		tk->pointer(top, *s);
	s := <-top.ctxt.ctl or
	s = <-top.wreq or
	s = <-wmchan =>
		if(s == "exit")
			break main;
		tkclient->wmctl(top, s);

	path := <-opench =>
		picking = 0;
		if(path != nil && path != "") {
			lastdir = dirname(path);
			open_db(top, path);
			tk->cmd(top, "update");
		}

	c := <-cmdch =>
		case c {
		"open" =>
			if(!picking) {
				picking = 1;
				spawn pick_db(ctxt, top.image, lastdir, opench);
			}
		"close" =>
			close_cur_db(top);
		"refresh" =>
			if(curdb >= 0) {
				load_tables(top);
				if(curtable != "")
					browse_table(top, curtable, curpage);
			}
		"schema" =>
			show_schema(top);
		"prev" =>
			if(curdb >= 0 && curtable != "" && curpage > 0) {
				curpage--;
				browse_table(top, curtable, curpage);
			}
		"next" =>
			if(curdb >= 0 && curtable != "" && (curpage + 1) * PAGE_SIZE < curtotal) {
				curpage++;
				browse_table(top, curtable, curpage);
			}
		"seldb" =>
			sel := trimws(tk->cmd(top, ".main.left.df.lb curselection"));
			if(sel != "") {
				idx := int sel;
				if(idx >= 0 && idx < ndbs)
					select_db(top, idx);
			}
		"seltbl" =>
			sel := trimws(tk->cmd(top, ".main.left.tf.lb curselection"));
			if(sel != "") {
				idx := int sel;
				if(idx >= 0 && idx < ntables) {
					curtable = tables[idx].name;
					curpage = 0;
					browse_table(top, curtable, 0);
				}
			}
		"runsql" =>
			sql := trimws(tk->cmd(top, ".sql.ef.txt get 1.0 end"));
			if(sql != "")
				run_user_sql(top, sql);
		"clearsql" =>
			tk->cmd(top, ".sql.ef.txt delete 1.0 end");
			tk->cmd(top, "focus .sql.ef.txt");
		}
		tk->cmd(top, "update");
	}

	# Cleanly close all open SQLite handles
	for(i = 0; i < ndbs; i++)
		if(dbs[i] != nil && dbs[i].conn != nil)
			sqlite->close(dbs[i].conn);
	killgrp(sys->pctl(0, nil));
}

pick_db(ctxt: ref Draw->Context, parent: ref Draw->Image, dir: string, ch: chan of string)
{
	pats: list of string = nil;
	pats = "*.sqlite3 (SQLite3 databases)" :: pats;
	pats = "*.sqlite (SQLite databases)" :: pats;
	pats = "*.db (SQLite databases)" :: pats;
	p := selectfile->filename(ctxt, parent, "Open SQLite3 Database", pats, dir);
	ch <-= p;
}

# --- Database Management ---

open_db(top: ref Tk->Toplevel, path: string): int
{
	# If already open, just select it
	for(i := 0; i < ndbs; i++) {
		if(dbs[i] != nil && dbs[i].path == path) {
			select_db(top, i);
			return 1;
		}
	}

	(conn, rc) := sqlite->open(path);
	if(rc != Sqlite->OK || conn == nil) {
		clear_res(top);
		append_res(top, sprint("Failed to open %s: %s (rc=%d)\n", path, sqlrc_name(rc), rc), "err");
		set_status(top, "Open failed");
		return 0;
	}

	if(ndbs >= len dbs) {
		nd := array[len dbs * 2] of ref DbEntry;
		nd[0:] = dbs;
		dbs = nd;
	}
	idx := ndbs++;
	dbs[idx] = ref DbEntry(path, basename(path), conn);
	refresh_db_listbox(top);
	select_db(top, idx);
	return 1;
}

close_cur_db(top: ref Tk->Toplevel)
{
	if(curdb < 0 || curdb >= ndbs)
		return;
	if(dbs[curdb] != nil && dbs[curdb].conn != nil)
		sqlite->close(dbs[curdb].conn);
	for(i := curdb; i < ndbs - 1; i++)
		dbs[i] = dbs[i + 1];
	dbs[ndbs - 1] = nil;
	ndbs--;

	refresh_db_listbox(top);
	if(ndbs == 0) {
		curdb = -1;
		curtable = "";
		curpage = 0;
		curtotal = 0;
		ntables = 0;
		tk->cmd(top, ".main.left.tf.lb delete 0 end");
		tkclient->settitle(top, "SQLite3 Browser");
		set_page_label(top, "");
		set_status(top, "No database open");
		set_cols_text(top, "No database open.");
		clear_res(top);
		return;
	}
	if(curdb >= ndbs)
		curdb = ndbs - 1;
	select_db(top, curdb);
}

refresh_db_listbox(top: ref Tk->Toplevel)
{
	tk->cmd(top, ".main.left.df.lb delete 0 end");
	for(i := 0; i < ndbs; i++)
		tk->cmd(top, ".main.left.df.lb insert end " + tk->quote(dbs[i].label));
}

select_db(top: ref Tk->Toplevel, idx: int)
{
	if(idx < 0 || idx >= ndbs)
		return;
	curdb = idx;
	curtable = "";
	curpage = 0;
	curtotal = 0;

	tk->cmd(top, ".main.left.df.lb selection clear 0 end");
	tk->cmd(top, sprint(".main.left.df.lb selection set %d", idx));
	tk->cmd(top, sprint(".main.left.df.lb see %d", idx));
	tkclient->settitle(top, "SQLite3 — " + dbs[idx].path);

	load_tables(top);
	if(ntables > 0) {
		tk->cmd(top, ".main.left.tf.lb selection set 0");
		curtable = tables[0].name;
		browse_table(top, curtable, 0);
	} else {
		set_page_label(top, "");
		set_cols_text(top, "Database has no tables yet. Use SQL below to CREATE TABLE.");
		clear_res(top);
		append_res(top, sprint("Opened %s (0 tables)\n", dbs[idx].path), "meta");
		set_status(top, sprint("%s (0 tables)", dbs[idx].label));
	}
}

load_tables(top: ref Tk->Toplevel)
{
	tk->cmd(top, ".main.left.tf.lb delete 0 end");
	ntables = 0;
	if(curdb < 0)
		return;
	conn := dbs[curdb].conn;
	(stmt, rc) := sqlite->prepare(conn,
		"SELECT name, type FROM sqlite_master " +
		"WHERE type IN ('table', 'view') AND name NOT LIKE 'sqlite_%' " +
		"ORDER BY type, name");
	if(rc != Sqlite->OK || stmt == nil) {
		set_status(top, sprint("table list error (%s)", sqlrc_name(rc)));
		return;
	}
	for(;;) {
		src := sqlite->step(stmt);
		if(src != Sqlite->ROW)
			break;
		nm := sqlite->column_text(stmt, 0);
		tp := sqlite->column_text(stmt, 1);
		if(nm == nil) continue;
		if(tp == nil) tp = "table";
		if(ntables >= len tables) {
			nt := array[len tables * 2] of ref TableEntry;
			nt[0:] = tables;
			tables = nt;
		}
		tables[ntables++] = ref TableEntry(nm, tp);
		disp := nm;
		if(tp == "view")
			disp += " [view]";
		tk->cmd(top, ".main.left.tf.lb insert end " + tk->quote(disp));
	}
	sqlite->finalize(stmt);
}

# --- Table Schema & Row Browsing ---

get_table_cols(conn: ref Sqlite->Conn, tbl: string): array of ref ColInfo
{
	q := sprint("PRAGMA table_info(%s)", quote_ident(tbl));
	(stmt, rc) := sqlite->prepare(conn, q);
	if(rc != Sqlite->OK || stmt == nil)
		return nil;
	cols := array[16] of ref ColInfo;
	n := 0;
	for(;;) {
		src := sqlite->step(stmt);
		if(src != Sqlite->ROW)
			break;
		cname := sqlite->column_text(stmt, 1);
		ctype := sqlite->column_text(stmt, 2);
		nn := sqlite->column_int(stmt, 3);
		pk := sqlite->column_int(stmt, 5);
		if(cname == nil) cname = sprint("col%d", n);
		if(ctype == nil) ctype = "";
		if(n >= len cols) {
			nc := array[len cols * 2] of ref ColInfo;
			nc[0:] = cols;
			cols = nc;
		}
		cols[n++] = ref ColInfo(cname, ctype, nn, pk);
	}
	sqlite->finalize(stmt);
	return cols[0:n];
}

get_row_count(conn: ref Sqlite->Conn, tbl: string): int
{
	(stmt, rc) := sqlite->prepare(conn, sprint("SELECT count(*) FROM %s", quote_ident(tbl)));
	if(rc != Sqlite->OK || stmt == nil)
		return -1;
	cnt := -1;
	if(sqlite->step(stmt) == Sqlite->ROW)
		cnt = sqlite->column_int(stmt, 0);
	sqlite->finalize(stmt);
	return cnt;
}

browse_table(top: ref Tk->Toplevel, tbl: string, page: int)
{
	if(curdb < 0)
		return;
	conn := dbs[curdb].conn;
	t0 := sys->millisec();

	cols := get_table_cols(conn, tbl);
	colhdr := sprint("%s (%d cols): ", tbl, len cols);
	hdrnames := array[len cols] of string;
	for(i := 0; i < len cols; i++) {
		hdrnames[i] = cols[i].name;
		if(i > 0)
			colhdr += " | ";
		colhdr += cols[i].name;
		if(cols[i].ctype != "")
			colhdr += " " + cols[i].ctype;
		if(cols[i].pk)
			colhdr += " PK";
		if(cols[i].notnull)
			colhdr += " NN";
	}
	set_cols_text(top, colhdr);

	curtotal = get_row_count(conn, tbl);
	off := page * PAGE_SIZE;
	q := sprint("SELECT * FROM %s LIMIT %d OFFSET %d", quote_ident(tbl), PAGE_SIZE, off);

	# Put the active table SELECT into the SQL editor for easy tweaking
	tk->cmd(top, ".sql.ef.txt delete 1.0 end");
	tk->cmd(top, ".sql.ef.txt insert end " + tk->quote(q + ";"));

	(rows, nrows, ncols, err) := exec_query(conn, q, PAGE_SIZE);
	dt := sys->millisec() - t0;

	if(err != nil) {
		clear_res(top);
		append_res(top, "Query error: " + err + "\n", "err");
		set_page_label(top, "");
		set_status(top, "Error");
		return;
	}

	if(len hdrnames != ncols) {
		hdrnames = array[ncols] of string;
		for(i = 0; i < ncols; i++)
			hdrnames[i] = sprint("col%d", i);
	}

	render_table(top, hdrnames, rows[0:nrows], MAX_CELL_LEN);

	if(curtotal >= 0) {
		lo := off + 1;
		hi := off + nrows;
		if(nrows == 0)
			lo = 0;
		set_page_label(top, sprint("rows %d..%d / %d", lo, hi, curtotal));
		set_status(top, sprint("%s.%s  (%d rows, %d ms)", dbs[curdb].label, tbl, curtotal, dt));
	} else {
		set_page_label(top, sprint("%d rows", nrows));
		set_status(top, sprint("%s.%s  (%d rows, %d ms)", dbs[curdb].label, tbl, nrows, dt));
	}
}

show_schema(top: ref Tk->Toplevel)
{
	if(curdb < 0)
		return;
	conn := dbs[curdb].conn;
	q := "SELECT type, name, tbl_name, sql FROM sqlite_master WHERE sql IS NOT NULL ORDER BY type, name";
	if(curtable != "")
		q = sprint("SELECT type, name, tbl_name, sql FROM sqlite_master WHERE tbl_name = %s AND sql IS NOT NULL ORDER BY type, name",
			quote_str(curtable));
	(stmt, rc) := sqlite->prepare(conn, q);
	if(rc != Sqlite->OK || stmt == nil) {
		clear_res(top);
		append_res(top, sprint("Schema query failed: %s (rc=%d)\n", sqlrc_name(rc), rc), "err");
		return;
	}
	clear_res(top);
	if(curtable != "")
		set_cols_text(top, sprint("Schema DDL for %s.%s", dbs[curdb].label, curtable));
	else
		set_cols_text(top, sprint("Full Schema DDL for %s", dbs[curdb].label));
	cnt := 0;
	for(;;) {
		src := sqlite->step(stmt);
		if(src != Sqlite->ROW)
			break;
		tp := sqlite->column_text(stmt, 0);
		nm := sqlite->column_text(stmt, 1);
		ddl := sqlite->column_text(stmt, 3);
		if(tp == nil) tp = "";
		if(nm == nil) nm = "";
		if(ddl == nil) ddl = "";
		append_res(top, sprint("-- %s %s\n", tp, nm), "hdr");
		append_res(top, ddl + ";\n\n", nil);
		cnt++;
	}
	sqlite->finalize(stmt);
	if(cnt == 0)
		append_res(top, "(no schema objects found)\n", "meta");
	set_status(top, sprint("Schema: %d objects", cnt));
}

# --- User SQL Execution ---

run_user_sql(top: ref Tk->Toplevel, sql: string)
{
	if(curdb < 0) {
		clear_res(top);
		append_res(top, "No database open. Click 'Open DB...' first.\n", "err");
		return;
	}
	conn := dbs[curdb].conn;
	stmts := split_sql(sql);
	if(stmts == nil)
		return;

	t0 := sys->millisec();
	clear_res(top);
	set_page_label(top, "");
	schema_dirty := 0;
	nexec := 0;

	for(sl := stmts; sl != nil; sl = tl sl) {
		s := trimws(hd sl);
		if(s == "")
			continue;
		nexec++;
		if(is_schema_stmt(s))
			schema_dirty = 1;

		(rows, nrows, ncols, err) := exec_query(conn, s, MAX_QUERY_ROWS);
		if(err != nil) {
			append_res(top, sprint("SQL error: %s\n  %s\n", err, s), "err");
			set_status(top, "SQL error");
			return;
		}
		if(ncols > 0) {
			hdrs := guess_headers(conn, s, ncols);
			set_cols_text(top, sprint("SQL result: %d col(s), %d row(s)", ncols, nrows));
			if(nexec > 1)
				append_res(top, sprint("\n-- Statement %d --\n", nexec), "meta");
			render_table_append(top, hdrs, rows[0:nrows], 0);
			if(nrows >= MAX_QUERY_ROWS)
				append_res(top, sprint("\n(display capped at %d rows; add LIMIT/OFFSET to paginate)\n", MAX_QUERY_ROWS), "meta");
		} else {
			append_res(top, sprint("OK: %s\n", firstline(s)), "ok");
			set_cols_text(top, "Statement executed successfully.");
		}
	}

	dt := sys->millisec() - t0;
	if(schema_dirty)
		load_tables(top);
	set_status(top, sprint("%d stmt(s) OK (%d ms)", nexec, dt));
}

exec_query(conn: ref Sqlite->Conn, sql: string, maxrows: int): (array of array of string, int, int, string)
{
	(stmt, rc) := sqlite->prepare(conn, sql);
	if(rc != Sqlite->OK || stmt == nil)
		return (nil, 0, 0, sprint("prepare failed: %s (rc=%d)", sqlrc_name(rc), rc));

	ncols := sqlite->column_count(stmt);
	cap := 32;
	if(maxrows > 0 && maxrows < cap)
		cap = maxrows;
	rows := array[cap] of array of string;
	nrows := 0;

	for(;;) {
		src := sqlite->step(stmt);
		if(src == Sqlite->ROW) {
			if(maxrows > 0 && nrows >= maxrows)
				break;
			if(nrows >= len rows) {
				nr := array[len rows * 2] of array of string;
				nr[0:] = rows;
				rows = nr;
			}
			row := array[ncols] of string;
			for(i := 0; i < ncols; i++)
				row[i] = sqlite->column_text(stmt, i);	# nil represents SQL NULL
			rows[nrows++] = row;
		} else if(src == Sqlite->DONE) {
			break;
		} else {
			sqlite->finalize(stmt);
			return (nil, 0, 0, sprint("step failed: %s (rc=%d)", sqlrc_name(src), src));
		}
	}
	sqlite->finalize(stmt);
	return (rows, nrows, ncols, nil);
}

# --- Table Rendering ---

render_table(top: ref Tk->Toplevel, hdrs: array of string, rows: array of array of string, maxcell: int)
{
	clear_res(top);
	render_table_append(top, hdrs, rows, maxcell);
}

render_table_append(top: ref Tk->Toplevel, hdrs: array of string, rows: array of array of string, maxcell: int)
{
	ncols := len hdrs;
	if(ncols <= 0) {
		append_res(top, "(0 columns)\n", "meta");
		return;
	}

	widths := array[ncols] of int;
	for(c := 0; c < ncols; c++) {
		widths[c] = len hdrs[c];
		if(widths[c] < 4)
			widths[c] = 4;
	}

	# Sanitize and measure cells
	cells := array[len rows] of array of string;
	isnull := array[len rows] of array of int;
	for(r := 0; r < len rows; r++) {
		cells[r] = array[ncols] of string;
		isnull[r] = array[ncols] of { * => 0 };
		for(c = 0; c < ncols; c++) {
			v := rows[r][c];
			if(v == nil) {
				isnull[r][c] = 1;
				cells[r][c] = "NULL";
			} else {
				cells[r][c] = clean_cell(v, maxcell);
			}
			if(len cells[r][c] > widths[c])
				widths[c] = len cells[r][c];
		}
	}

	# Cap column display width for tidy horizontal layout
	wcap := 72;
	if(maxcell > 0 && maxcell < wcap)
		wcap = maxcell;
	for(c = 0; c < ncols; c++)
		if(widths[c] > wcap)
			widths[c] = wcap;

	# Header line
	hline := " ";
	sline := "-";
	for(c = 0; c < ncols; c++) {
		if(c > 0) {
			hline += " | ";
			sline += "-+-";
		}
		hline += pad_right(hdrs[c], widths[c]);
		sline += repeat_char('-', widths[c]);
	}
	hline += " \n";
	sline += "-\n";
	append_res(top, hline, "hdr");
	append_res(top, sline, "sep");

	if(len rows == 0) {
		append_res(top, " (0 rows)\n", "meta");
		return;
	}

	for(r = 0; r < len rows; r++) {
		rtag := "";
		if((r & 1) == 1)
			rtag = "rowalt";
		line := " ";
		hasnull := 0;
		for(c = 0; c < ncols; c++)
			if(isnull[r][c])
				hasnull = 1;
		if(!hasnull) {
			for(c = 0; c < ncols; c++) {
				if(c > 0)
					line += " | ";
				line += pad_right(cells[r][c], widths[c]);
			}
			line += " \n";
			append_res(top, line, rtag);
		} else {
			append_res(top, " ", rtag);
			for(c = 0; c < ncols; c++) {
				if(c > 0)
					append_res(top, " | ", rtag);
				if(isnull[r][c])
					append_res(top, pad_right("NULL", widths[c]), "null");
				else
					append_res(top, pad_right(cells[r][c], widths[c]), rtag);
			}
			append_res(top, " \n", rtag);
		}
	}
}

# --- Header Inference for Arbitrary SQL ---

guess_headers(conn: ref Sqlite->Conn, sql: string, ncols: int): array of string
{
	hdrs := array[ncols] of string;
	for(i := 0; i < ncols; i++)
		hdrs[i] = sprint("col%d", i);

	low := str->tolower(trimws(sql));

	# Known PRAGMA headers
	if(startswith(low, "pragma ")) {
		if(contains(low, "table_info") && ncols == 6)
			return array[] of { "cid", "name", "type", "notnull", "dflt_value", "pk" };
		if(contains(low, "index_list") && ncols == 5)
			return array[] of { "seq", "name", "unique", "origin", "partial" };
		if(contains(low, "database_list") && ncols == 3)
			return array[] of { "seq", "name", "file" };
		return hdrs;
	}

	if(!startswith(low, "select "))
		return hdrs;

	# Extract text between SELECT [DISTINCT] and top-level FROM
	s := trimws(sql)[6:];
	s = trimws(s);
	if(startswith(str->tolower(s), "distinct "))
		s = trimws(s[8:]);

	frompos := find_top_keyword(s, "from");
	selpart := s;
	frompart := "";
	if(frompos >= 0) {
		selpart = trimws(s[0:frompos]);
		frompart = trimws(s[frompos + 4:]);
	}

	# SELECT * FROM <tbl> ... -> lookup real column names via PRAGMA table_info
	if(selpart == "*" && frompart != "") {
		tbl := first_ident(frompart);
		if(tbl != "") {
			cols := get_table_cols(conn, tbl);
			if(len cols == ncols) {
				for(i = 0; i < ncols; i++)
					hdrs[i] = cols[i].name;
				return hdrs;
			}
		}
		return hdrs;
	}

	# Split top-level comma-separated select expressions
	exprs := split_top_commas(selpart);
	if(len exprs == ncols) {
		i = 0;
		for(; exprs != nil; exprs = tl exprs) {
			hdrs[i++] = expr_alias(hd exprs);
		}
	}
	return hdrs;
}

find_top_keyword(s, kw: string): int
{
	low := str->tolower(s);
	klen := len kw;
	depth := 0;
	inq := 0;
	qch := 0;
	for(i := 0; i + klen <= len low; i++) {
		c := low[i];
		if(inq) {
			if(c == qch) inq = 0;
			continue;
		}
		if(c == '\'' || c == '"') {
			inq = 1; qch = c;
			continue;
		}
		if(c == '(') { depth++; continue; }
		if(c == ')' && depth > 0) { depth--; continue; }
		if(depth == 0 && low[i:i+klen] == kw) {
			prevok := (i == 0 || isws(low[i-1]) || low[i-1] == ')');
			nextok := (i + klen == len low || isws(low[i+klen]) || low[i+klen] == '(');
			if(prevok && nextok)
				return i;
		}
	}
	return -1;
}

split_top_commas(s: string): list of string
{
	out: list of string = nil;
	depth := 0;
	inq := 0;
	qch := 0;
	start := 0;
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(inq) {
			if(c == qch) inq = 0;
			continue;
		}
		if(c == '\'' || c == '"') {
			inq = 1; qch = c;
			continue;
		}
		if(c == '(') depth++;
		else if(c == ')' && depth > 0) depth--;
		else if(c == ',' && depth == 0) {
			out = trimws(s[start:i]) :: out;
			start = i + 1;
		}
	}
	if(start <= len s)
		out = trimws(s[start:]) :: out;
	# Reverse
	rev: list of string = nil;
	for(; out != nil; out = tl out)
		rev = hd out :: rev;
	return rev;
}

expr_alias(expr: string): string
{
	e := trimws(expr);
	# Look for " AS alias" at top level
	p := find_top_keyword(e, "as");
	if(p >= 0) {
		al := trimws(e[p+2:]);
		return strip_quotes(al);
	}
	# Strip leading table qualifier (e.g. t.col -> col) if simple
	if(len e > 0 && !contains(e, "(") && !contains(e, " ")) {
		dot := -1;
		for(i := len e - 1; i >= 0; i--)
			if(e[i] == '.') { dot = i; break; }
		if(dot >= 0 && dot + 1 < len e)
			e = e[dot+1:];
	}
	return strip_quotes(e);
}

first_ident(s: string): string
{
	s = trimws(s);
	if(len s == 0)
		return "";
	if(s[0] == '"' || s[0] == '\'' || s[0] == '`') {
		q := s[0];
		for(i := 1; i < len s; i++)
			if(s[i] == q)
				return s[1:i];
		return s[1:];
	}
	i := 0;
	while(i < len s && !isws(s[i]) && s[i] != ',' && s[i] != ';' && s[i] != '(')
		i++;
	return s[0:i];
}

split_sql(s: string): list of string
{
	out: list of string = nil;
	inq := 0;
	qch := 0;
	start := 0;
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(inq) {
			if(c == qch) inq = 0;
			continue;
		}
		if(c == '-' && i + 1 < len s && s[i+1] == '-') {
			while(i < len s && s[i] != '\n')
				i++;
			continue;
		}
		if(c == '\'' || c == '"') {
			inq = 1; qch = c;
			continue;
		}
		if(c == ';') {
			part := trimws(s[start:i]);
			if(part != "")
				out = part :: out;
			start = i + 1;
		}
	}
	tail := trimws(s[start:]);
	if(tail != "")
		out = tail :: out;
	rev: list of string = nil;
	for(; out != nil; out = tl out)
		rev = hd out :: rev;
	return rev;
}

is_schema_stmt(s: string): int
{
	low := str->tolower(trimws(s));
	return startswith(low, "create ") || startswith(low, "drop ") || startswith(low, "alter ");
}

# --- UI Helpers ---

clear_res(top: ref Tk->Toplevel)
{
	tk->cmd(top, ".main.right.rf.txt delete 1.0 end");
}

append_res(top: ref Tk->Toplevel, text, tag: string)
{
	if(text == nil || text == "")
		return;
	if(tag != nil && tag != "")
		tk->cmd(top, ".main.right.rf.txt insert end " + tk->quote(text) + " " + tag);
	else
		tk->cmd(top, ".main.right.rf.txt insert end " + tk->quote(text));
}

set_cols_text(top: ref Tk->Toplevel, text: string)
{
	tk->cmd(top, ".main.right.cf.txt delete 1.0 end");
	tk->cmd(top, ".main.right.cf.txt insert end " + tk->quote(text));
}

set_status(top: ref Tk->Toplevel, text: string)
{
	tk->cmd(top, ".bar.st configure -text " + tk->quote(text));
}

set_page_label(top: ref Tk->Toplevel, text: string)
{
	tk->cmd(top, ".bar.pg configure -text " + tk->quote(text));
}

# --- String & Formatting Helpers ---

clean_cell(s: string, maxcell: int): string
{
	out := "";
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c == '\n' || c == '\r' || c == '\t')
			c = ' ';
		out[len out] = c;
		if(maxcell > 3 && len out >= maxcell - 3 && i + 1 < len s) {
			out += "...";
			break;
		}
	}
	return out;
}

pad_right(s: string, w: int): string
{
	if(len s > w) {
		if(w > 3)
			return s[0:w-3] + "...";
		return s[0:w];
	}
	out := s;
	while(len out < w)
		out[len out] = ' ';
	return out;
}

repeat_char(ch, n: int): string
{
	out := "";
	for(i := 0; i < n; i++)
		out[len out] = ch;
	return out;
}

quote_ident(s: string): string
{
	out := "\"";
	for(i := 0; i < len s; i++) {
		if(s[i] == '"')
			out += "\"\"";
		else
			out[len out] = s[i];
	}
	out += "\"";
	return out;
}

quote_str(s: string): string
{
	out := "'";
	for(i := 0; i < len s; i++) {
		if(s[i] == '\'')
			out += "''";
		else
			out[len out] = s[i];
	}
	out += "'";
	return out;
}

strip_quotes(s: string): string
{
	if(len s >= 2) {
		a := s[0];
		b := s[len s - 1];
		if((a == '"' && b == '"') || (a == '\'' && b == '\'') || (a == '`' && b == '`'))
			return s[1:len s - 1];
	}
	return s;
}

isws(c: int): int
{
	return c == ' ' || c == '\t' || c == '\n' || c == '\r';
}

trimws(s: string): string
{
	if(s == nil)
		return "";
	i := 0;
	while(i < len s && isws(s[i]))
		i++;
	j := len s;
	while(j > i && isws(s[j-1]))
		j--;
	return s[i:j];
}

startswith(s, p: string): int
{
	return len s >= len p && s[0:len p] == p;
}

contains(s, sub: string): int
{
	if(len sub == 0) return 1;
	for(i := 0; i + len sub <= len s; i++)
		if(s[i:i+len sub] == sub)
			return 1;
	return 0;
}

firstline(s: string): string
{
	for(i := 0; i < len s; i++)
		if(s[i] == '\n' || s[i] == '\r')
			return s[0:i];
	if(len s > 60)
		return s[0:57] + "...";
	return s;
}

basename(p: string): string
{
	for(i := len p - 1; i >= 0; i--)
		if(p[i] == '/')
			return p[i+1:];
	return p;
}

dirname(p: string): string
{
	for(i := len p - 1; i >= 0; i--)
		if(p[i] == '/') {
			if(i == 0) return "/";
			return p[0:i];
		}
	return ".";
}

sqlrc_name(rc: int): string
{
	case rc {
	Sqlite->OK =>		return "OK";
	Sqlite->ERROR =>	return "SQL error";
	Sqlite->PERM =>		return "access denied";
	Sqlite->BUSY =>		return "database busy";
	Sqlite->LOCKED =>	return "table locked";
	Sqlite->READONLY =>	return "read-only database";
	Sqlite->IOERR =>	return "disk I/O error";
	Sqlite->CORRUPT =>	return "database corrupt";
	Sqlite->CANTOPEN =>	return "cannot open database";
	Sqlite->CONSTRAINT =>	return "constraint violation";
	Sqlite->MISMATCH =>	return "datatype mismatch";
	Sqlite->MISUSE =>	return "library misuse";
	Sqlite->NOTADB =>	return "not a SQLite3 database";
	* =>			return "error";
	}
}

killgrp(pid: int)
{
	fd := sys->open(sprint("/prog/%d/ctl", pid), Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "killgrp");
}
