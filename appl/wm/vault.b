implement WmVault;

#
# wm/vault — Inferno Tk Obsidian Memory Palace Browser.
#
# Browses /usr/inferno/obsidian.db (topics, note_topics, notes, notes_fts, wikilinks):
#   - Topic sidebar from v_topic_summary + Root Notes & Wikilinked filters
#   - Live SQLite FTS5 search (bm25-ranked)
#   - Clickable outgoing [[wikilinks]] and incoming backlinks with Back history
#   - One-click "Open in Brutus" (renders/edits full markdown in wm/brutus)
#   - One-click "Ask Claw" (opens wm/claw)
#
# Usage:
#   wm/vault [dbpath]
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
include "string.m";
	str: String;
include "sqlite.m";
	sqlite: Sqlite;
include "sh.m";

WmVault: module {
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

TopicRow: adt {
	slug:  string;		# special: "__all__", "__root__", "__links__", or topic slug
	label: string;
};

NoteRow: adt {
	id:       int;
	title:    string;
	subtopic: string;
	folder:   string;
};

LinkRow: adt {
	dir:   string;		# "->" or "<-"
	id:    int;		# target note id (0 if unresolved)
	title: string;
};

FONT_UI:   con "/fonts/charon/plain.normal.font";
FONT_BOLD: con "/fonts/charon/bold.normal.font";
FONT_MONO: con "/fonts/vera/veramono/veramono.12.font";

MAX_NOTES_SHOWN: con 300;

dbpath:    string = "/usr/inferno/obsidian.db";
db:        ref Sqlite->Conn;

topics:    array of ref TopicRow;
ntopics:   int = 0;
cur_topic: string = "__all__";

notes:     array of ref NoteRow;
nnotes:    int = 0;
cur_nid:   int = 0;
cur_title: string = "";
cur_path:  string = "";
cur_body:  string = "";

links:     array of ref LinkRow;
nlinks:    int = 0;

hist:      list of int = nil;

tkcfg := array[] of {
	# Top search & action bar
	"frame .bar -bd 1 -relief raised -bg #e6ecf0",
	"button .bar.back -text {< Back} -font " + FONT_UI + " -command {send cmd back}",
	"label .bar.ql -text {Search:} -bg #e6ecf0 -fg #112233 -font " + FONT_BOLD,
	"entry .bar.q -width 220 -bg #ffffff -fg #111111 -font " + FONT_UI,
	"button .bar.go -text {Find} -font " + FONT_BOLD + " -command {send cmd search}",
	"button .bar.clr -text {Clear} -font " + FONT_UI + " -command {send cmd clear}",
	"button .bar.brut -text {Open in Brutus} -font " + FONT_BOLD + " -command {send cmd brutus}",
	"button .bar.claw -text {Ask Claw} -font " + FONT_UI + " -command {send cmd claw}",
	"label .bar.st -text {} -bg #e6ecf0 -fg #224466 -font " + FONT_UI,
	"pack .bar.back .bar.ql .bar.q .bar.go .bar.clr -side left -padx 2 -pady 2",
	"pack .bar.brut .bar.claw -side left -padx 4 -pady 2",
	"pack .bar.st -side right -padx 6",

	# Main 3-pane body
	"frame .main",

	# Left: Topics
	"frame .main.left -width 185 -bd 1 -relief sunken -bg #f2f5f8",
	"label .main.left.lbl -text {Topics} -anchor w -bg #dce4ec -fg #112233 -font " + FONT_BOLD,
	"frame .main.left.f",
	"scrollbar .main.left.f.sb -command {.main.left.f.lb yview}",
	"listbox .main.left.f.lb -width 170 -height 460 -bg #ffffff -fg #111111 -selectbackground #3366aa -selectforeground #ffffff -font " + FONT_UI + " -yscrollcommand {.main.left.f.sb set}",
	"pack .main.left.f.sb -side right -fill y",
	"pack .main.left.f.lb -side left -fill both -expand 1",
	"pack .main.left.lbl -fill x",
	"pack .main.left.f -fill both -expand 1",

	# Middle: Notes list
	"frame .main.mid -width 240 -bd 1 -relief sunken -bg #f2f5f8",
	"label .main.mid.lbl -text {Notes} -anchor w -bg #dce4ec -fg #112233 -font " + FONT_BOLD,
	"frame .main.mid.f",
	"scrollbar .main.mid.f.sb -command {.main.mid.f.lb yview}",
	"listbox .main.mid.f.lb -width 225 -height 460 -bg #ffffff -fg #111111 -selectbackground #3366aa -selectforeground #ffffff -font " + FONT_UI + " -yscrollcommand {.main.mid.f.sb set}",
	"pack .main.mid.f.sb -side right -fill y",
	"pack .main.mid.f.lb -side left -fill both -expand 1",
	"pack .main.mid.lbl -fill x",
	"pack .main.mid.f -fill both -expand 1",

	# Right: Header + Body + Wikilinks/Backlinks
	"frame .main.right",

	"frame .main.right.hf -bd 1 -relief sunken -bg #f4f7fa",
	"text .main.right.hf.txt -height 54 -wrap word -bg #f4f7fa -fg #122840 -font " + FONT_UI,
	".main.right.hf.txt tag configure title -fg #0a3366 -font " + FONT_BOLD,
	".main.right.hf.txt tag configure topic -fg #0a6633",
	".main.right.hf.txt tag configure meta -fg #556677",
	"pack .main.right.hf.txt -fill x -padx 3 -pady 2",

	"frame .main.right.bf -bd 1 -relief sunken",
	"scrollbar .main.right.bf.sb -command {.main.right.bf.txt yview}",
	"text .main.right.bf.txt -width 430 -height 310 -wrap word -bg #ffffff -fg #111111 -font " + FONT_MONO + " -yscrollcommand {.main.right.bf.sb set}",
	"pack .main.right.bf.sb -side right -fill y",
	"pack .main.right.bf.txt -side left -fill both -expand 1",

	"frame .main.right.lf -bd 1 -relief sunken -bg #f4f7fa",
	"label .main.right.lf.lbl -text {Wikilinks & Backlinks (click to jump)} -anchor w -bg #dce4ec -fg #112233 -font " + FONT_BOLD,
	"frame .main.right.lf.f",
	"scrollbar .main.right.lf.f.sb -command {.main.right.lf.f.lb yview}",
	"listbox .main.right.lf.f.lb -height 78 -bg #fafcfe -fg #1a3366 -selectbackground #3366aa -selectforeground #ffffff -font " + FONT_UI + " -yscrollcommand {.main.right.lf.f.sb set}",
	"pack .main.right.lf.f.sb -side right -fill y",
	"pack .main.right.lf.f.lb -side left -fill both -expand 1",
	"pack .main.right.lf.lbl -fill x",
	"pack .main.right.lf.f -fill both -expand 1",

	"pack .main.right.hf -fill x -pady 1",
	"pack .main.right.bf -fill both -expand 1 -pady 1",
	"pack .main.right.lf -fill x -pady 1",

	"pack .main.left -side left -fill y -padx 2 -pady 2",
	"pack .main.mid -side left -fill y -padx 2 -pady 2",
	"pack .main.right -side left -fill both -expand 1 -padx 2 -pady 2",

	"pack .Wm_t -fill x",
	"pack .bar -fill x",
	"pack .main -fill both -expand 1",
	"pack propagate . 0",

	# Bindings
	"bind .bar.q {<Key-\n>} {send cmd search}",
	"bind .main.left.f.lb <ButtonRelease-1> +{send cmd seltopic}",
	"bind .main.left.f.lb {<Key-\n>} +{send cmd seltopic}",
	"bind .main.mid.f.lb <ButtonRelease-1> +{send cmd selnote}",
	"bind .main.mid.f.lb {<Key-\n>} +{send cmd selnote}",
	"bind .main.right.lf.f.lb <ButtonRelease-1> +{send cmd sellink}",
	"bind .main.right.lf.f.lb {<Key-\n>} +{send cmd sellink}",
};

init(ctxt: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	tk = load Tk Tk->PATH;
	tkclient = load Tkclient Tkclient->PATH;
	str = load String String->PATH;
	sqlite = load Sqlite Sqlite->PATH;
	if (tk == nil || tkclient == nil || sqlite == nil || str == nil) {
		sys->fprint(sys->fildes(2), "wm/vault: cannot load required modules: %r\n");
		raise "fail:load";
	}

	sys->pctl(Sys->NEWPGRP, nil);
	tkclient->init();

	if (len argv >= 2)
		dbpath = hd tl argv;

	if (ctxt == nil)
		ctxt = tkclient->makedrawcontext();
	if (ctxt == nil) {
		sys->fprint(sys->fildes(2), "wm/vault: no Draw->Context\n");
		raise "fail:nodraw";
	}

	(conn, rc) := sqlite->open(dbpath);
	if (rc != Sqlite->OK || conn == nil) {
		sys->fprint(sys->fildes(2), "wm/vault: cannot open %s (rc=%d)\n", dbpath, rc);
		raise "fail:open";
	}
	db = conn;

	(top, wmchan) := tkclient->toplevel(ctxt, "", "Vault — Obsidian Memory Palace", Tkclient->Appl);
	if (top == nil)
		raise "fail:window";

	cmdch := chan of string;
	tk->namechan(top, cmdch, "cmd");

	for (i := 0; i < len tkcfg; i++) {
		e := tk->cmd(top, tkcfg[i]);
		if (e != "" && e[0] == '!')
			sys->fprint(sys->fildes(2), "wm/vault: tk '%s': %s\n", tkcfg[i], e);
	}

	w := 920;
	h := 600;
	if (top.screenr.dx() > 0 && w > top.screenr.dx() - 20)
		w = top.screenr.dx() - 20;
	if (top.screenr.dy() > 0 && h > top.screenr.dy() - 40)
		h = top.screenr.dy() - 40;
	tk->cmd(top, sprint(". configure -width %d -height %d", w, h));

	tkclient->onscreen(top, nil);
	tkclient->startinput(top, "kbd" :: "ptr" :: nil);

	load_topics(top);
	load_notes_for_topic(top, "__root__");
	tk->cmd(top, "update");

	main: for (;;) alt {
	s := <-top.ctxt.kbd =>
		tk->keyboard(top, s);
	s := <-top.ctxt.ptr =>
		tk->pointer(top, *s);
	s := <-top.ctxt.ctl or
	s = <-top.wreq or
	s = <-wmchan =>
		if (s == "exit")
			break main;
		tkclient->wmctl(top, s);

	c := <-cmdch =>
		case c {
		"search" =>
			q := trimws(tk->cmd(top, ".bar.q get"));
			if (q == "")
				load_notes_for_topic(top, cur_topic);
			else
				run_fts_search(top, q);
		"clear" =>
			tk->cmd(top, ".bar.q delete 0 end");
			load_notes_for_topic(top, cur_topic);
		"seltopic" =>
			sel := trimws(tk->cmd(top, ".main.left.f.lb curselection"));
			if (sel != "") {
				idx := int sel;
				if (idx >= 0 && idx < ntopics) {
					cur_topic = topics[idx].slug;
					load_notes_for_topic(top, cur_topic);
				}
			}
		"selnote" =>
			sel := trimws(tk->cmd(top, ".main.mid.f.lb curselection"));
			if (sel != "") {
				idx := int sel;
				if (idx >= 0 && idx < nnotes) {
					if (cur_nid > 0 && cur_nid != notes[idx].id)
						hist = cur_nid :: hist;
					open_note(top, notes[idx].id);
				}
			}
		"sellink" =>
			sel := trimws(tk->cmd(top, ".main.right.lf.f.lb curselection"));
			if (sel != "") {
				idx := int sel;
				if (idx >= 0 && idx < nlinks && links[idx].id > 0) {
					if (cur_nid > 0 && cur_nid != links[idx].id)
						hist = cur_nid :: hist;
					open_note(top, links[idx].id);
				}
			}
		"back" =>
			if (hist != nil) {
				prev := hd hist;
				hist = tl hist;
				open_note(top, prev);
			}
		"brutus" =>
			if (cur_nid > 0)
				spawn launch_brutus(ctxt, cur_nid, cur_title, cur_path, cur_body);
		"claw" =>
			spawn launch_claw(ctxt);
		}
		tk->cmd(top, "update");
	}

	sqlite->close(db);
	killgrp(sys->pctl(0, nil));
}

# --- Queries ---

query_int(sql: string): int
{
	(st, rc) := sqlite->prepare(db, sql);
	if (rc != Sqlite->OK || st == nil)
		return 0;
	v := 0;
	if (sqlite->step(st) == Sqlite->ROW)
		v = sqlite->column_int(st, 0);
	sqlite->finalize(st);
	return v;
}

load_topics(top: ref Tk->Toplevel)
{
	topics = array[32] of ref TopicRow;
	ntopics = 0;
	tk->cmd(top, ".main.left.f.lb delete 0 end");

	tot := query_int("SELECT count(*) FROM notes");
	nroot := query_int("SELECT count(*) FROM notes WHERE folder = ''");
	nwl := query_int("SELECT count(DISTINCT src_id) FROM wikilinks");
	npr := query_int("SELECT count(DISTINCT note_id) FROM note_props");

	add_topic(top, "__root__", sprint("Root Notes (%d)", nroot));
	add_topic(top, "__all__", sprint("All Notes (%d)", tot));
	add_topic(top, "__links__", sprint("Wikilinked (%d)", nwl));
	if (npr > 0)
		add_topic(top, "__props__", sprint("YAML Props (%d)", npr));

	(st, rc) := sqlite->prepare(db, "SELECT slug, primary_notes FROM v_topic_summary ORDER BY primary_notes DESC, slug");
	if (rc == Sqlite->OK && st != nil) {
		for (;;) {
			if (sqlite->step(st) != Sqlite->ROW)
				break;
			slug := sqlite->column_text(st, 0);
			cnt := sqlite->column_int(st, 1);
			if (slug != nil && slug != "")
				add_topic(top, slug, sprint("%s (%d)", slug, cnt));
		}
		sqlite->finalize(st);
	}
	tk->cmd(top, ".main.left.f.lb selection set 0");
	cur_topic = "__root__";
}

add_topic(top: ref Tk->Toplevel, slug, label: string)
{
	if (ntopics >= len topics) {
		nt := array[len topics * 2] of ref TopicRow;
		nt[0:] = topics;
		topics = nt;
	}
	topics[ntopics++] = ref TopicRow(slug, label);
	tk->cmd(top, ".main.left.f.lb insert end " + tk->quote(label));
}

load_notes_for_topic(top: ref Tk->Toplevel, slug: string)
{
	q: string;
	if (slug == "__root__") {
		q = sprint("SELECT n.id, n.title, COALESCE(nt.subtopic,''), n.folder FROM notes n " +
			"LEFT JOIN note_topics nt ON nt.note_id=n.id AND nt.is_primary=1 " +
			"WHERE n.folder = '' ORDER BY n.title LIMIT %d", MAX_NOTES_SHOWN);
	} else if (slug == "__all__") {
		q = sprint("SELECT n.id, n.title, COALESCE(nt.subtopic,''), n.folder FROM notes n " +
			"LEFT JOIN note_topics nt ON nt.note_id=n.id AND nt.is_primary=1 " +
			"ORDER BY n.folder, n.title LIMIT %d", MAX_NOTES_SHOWN);
	} else if (slug == "__links__") {
		q = sprint("SELECT DISTINCT n.id, n.title, COALESCE(nt.subtopic,''), n.folder FROM notes n " +
			"JOIN wikilinks w ON w.src_id=n.id " +
			"LEFT JOIN note_topics nt ON nt.note_id=n.id AND nt.is_primary=1 " +
			"ORDER BY n.title LIMIT %d", MAX_NOTES_SHOWN);
	} else if (slug == "__props__") {
		q = sprint("SELECT DISTINCT n.id, n.title, COALESCE(nt.subtopic,''), n.folder FROM notes n " +
			"JOIN note_props p ON p.note_id=n.id " +
			"LEFT JOIN note_topics nt ON nt.note_id=n.id AND nt.is_primary=1 " +
			"ORDER BY n.title LIMIT %d", MAX_NOTES_SHOWN);
	} else {
		q = sprint("SELECT n.id, n.title, COALESCE(nt.subtopic,''), n.folder FROM notes n " +
			"JOIN note_topics nt ON nt.note_id=n.id " +
			"WHERE nt.topic_slug = %s ORDER BY nt.is_primary DESC, n.title LIMIT %d",
			quote_sql(slug), MAX_NOTES_SHOWN);
	}
	fill_notes_list(top, q, slug);
}

run_fts_search(top: ref Tk->Toplevel, query: string)
{
	# Support Obsidian Dataview property queries: key=val or key~substr
	opidx := -1;
	op := 0;
	for (i := 0; i < len query; i++) {
		if (query[i] == '=' || query[i] == '~') {
			opidx = i;
			op = query[i];
			break;
		}
		if (query[i] == ' ' || query[i] == '\t')
			break;
	}
	if (opidx > 0 && opidx + 1 < len query) {
		pk := query[:opidx];
		pv := query[opidx+1:];
		q: string;
		if (op == '~')
			q = sprint("SELECT DISTINCT n.id, n.title, COALESCE(nt.subtopic,''), n.folder " +
				"FROM note_props p JOIN notes n ON n.id = p.note_id " +
				"LEFT JOIN note_topics nt ON nt.note_id = n.id AND nt.is_primary = 1 " +
				"WHERE p.key = %s AND lower(p.val) LIKE lower(%s) ORDER BY n.title LIMIT %d",
				quote_sql(pk), quote_sql("%" + pv + "%"), MAX_NOTES_SHOWN);
		else
			q = sprint("SELECT DISTINCT n.id, n.title, COALESCE(nt.subtopic,''), n.folder " +
				"FROM note_props p JOIN notes n ON n.id = p.note_id " +
				"LEFT JOIN note_topics nt ON nt.note_id = n.id AND nt.is_primary = 1 " +
				"WHERE p.key = %s AND lower(p.val) = lower(%s) ORDER BY n.title LIMIT %d",
				quote_sql(pk), quote_sql(pv), MAX_NOTES_SHOWN);
		fill_notes_list(top, q, "prop: " + query);
		return;
	}
	q := sprint("SELECT n.id, n.title, COALESCE(nt.subtopic,''), n.folder " +
		"FROM notes_fts f JOIN notes n ON n.id = f.rowid " +
		"LEFT JOIN note_topics nt ON nt.note_id = n.id AND nt.is_primary = 1 " +
		"WHERE notes_fts MATCH %s ORDER BY bm25(notes_fts) LIMIT %d",
		quote_sql(query), MAX_NOTES_SHOWN);
	fill_notes_list(top, q, "search: " + query);
}

fill_notes_list(top: ref Tk->Toplevel, sql, desc: string)
{
	notes = array[64] of ref NoteRow;
	nnotes = 0;
	tk->cmd(top, ".main.mid.f.lb delete 0 end");

	(st, rc) := sqlite->prepare(db, sql);
	if (rc != Sqlite->OK || st == nil) {
		set_status(top, sprint("Query error (rc=%d)", rc));
		return;
	}
	for (;;) {
		if (sqlite->step(st) != Sqlite->ROW)
			break;
		id := sqlite->column_int(st, 0);
		title := sqlite->column_text(st, 1);
		sub := sqlite->column_text(st, 2);
		fld := sqlite->column_text(st, 3);
		if (title == nil) title = sprint("#%d", id);
		if (sub == nil) sub = "";
		if (fld == nil) fld = "";
		if (nnotes >= len notes) {
			nn := array[len notes * 2] of ref NoteRow;
			nn[0:] = notes;
			notes = nn;
		}
		notes[nnotes++] = ref NoteRow(id, title, sub, fld);
		disp := title;
		if (sub != "")
			disp += " — " + sub;
		tk->cmd(top, ".main.mid.f.lb insert end " + tk->quote(disp));
	}
	sqlite->finalize(st);

	set_status(top, sprint("%d notes (%s)", nnotes, desc));
	if (nnotes > 0) {
		tk->cmd(top, ".main.mid.f.lb selection set 0");
		open_note(top, notes[0].id);
	}
}

open_note(top: ref Tk->Toplevel, nid: int)
{
	(st, rc) := sqlite->prepare(db, "SELECT folder, title, path, tags, body FROM notes WHERE id = ?1");
	if (rc != Sqlite->OK || st == nil)
		return;
	sqlite->bind_int(st, 1, nid);
	if (sqlite->step(st) != Sqlite->ROW) {
		sqlite->finalize(st);
		return;
	}
	folder := sqlite->column_text(st, 0);
	title := sqlite->column_text(st, 1);
	path := sqlite->column_text(st, 2);
	tags := sqlite->column_text(st, 3);
	body := sqlite->column_text(st, 4);
	sqlite->finalize(st);

	if (folder == nil) folder = "";
	if (title == nil) title = "";
	if (path == nil) path = "";
	if (tags == nil) tags = "";
	if (body == nil) body = "";

	cur_nid = nid;
	cur_title = title;
	cur_path = path;
	cur_body = body;

	# Fetch topic badges
	tbadges := "";
	subt := "";
	(tst, trc) := sqlite->prepare(db,
		"SELECT topic_slug, is_primary, subtopic FROM note_topics WHERE note_id = ?1 ORDER BY is_primary DESC");
	if (trc == Sqlite->OK && tst != nil) {
		sqlite->bind_int(tst, 1, nid);
		for (;;) {
			if (sqlite->step(tst) != Sqlite->ROW)
				break;
			sl := sqlite->column_text(tst, 0);
			isp := sqlite->column_int(tst, 1);
			sb := sqlite->column_text(tst, 2);
			if (tbadges != "")
				tbadges += "  ";
			if (isp)
				tbadges += "[" + sl + "]";
			else
				tbadges += "(" + sl + ")";
			if (subt == "" && sb != nil && sb != "")
				subt = sb;
		}
		sqlite->finalize(tst);
	}

	# Render header
	tk->cmd(top, ".main.right.hf.txt delete 1.0 end");
	tk->cmd(top, ".main.right.hf.txt insert end " + tk->quote(title + "\n") + " title");
	if (tbadges != "") {
		line2 := tbadges;
		if (subt != "")
			line2 += "  —  " + subt;
		tk->cmd(top, ".main.right.hf.txt insert end " + tk->quote(line2 + "\n") + " topic");
	}
	meta := sprint("#%d", nid);
	if (folder != "")
		meta += "  folder=" + folder;
	if (tags != "")
		meta += "  tags=" + tags;
	tk->cmd(top, ".main.right.hf.txt insert end " + tk->quote(meta) + " meta");

	# Render body (strip frontmatter for cleaner reading; Brutus gets raw body)
	tk->cmd(top, ".main.right.bf.txt delete 1.0 end");
	clean := strip_frontmatter(body);
	if (clean == "")
		clean = "(empty note)";
	tk->cmd(top, ".main.right.bf.txt insert end " + tk->quote(clean));

	load_links(top, nid, title);
}

load_links(top: ref Tk->Toplevel, nid: int, title: string)
{
	links = array[32] of ref LinkRow;
	nlinks = 0;
	tk->cmd(top, ".main.right.lf.f.lb delete 0 end");

	# Outgoing wikilinks
	(st, rc) := sqlite->prepare(db,
		"SELECT w.dst_title, COALESCE((SELECT id FROM notes WHERE lower(title) = lower(w.dst_title) LIMIT 1), 0) " +
		"FROM wikilinks w WHERE w.src_id = ?1 ORDER BY w.dst_title");
	if (rc == Sqlite->OK && st != nil) {
		sqlite->bind_int(st, 1, nid);
		for (;;) {
			if (sqlite->step(st) != Sqlite->ROW)
				break;
			dt := sqlite->column_text(st, 0);
			did := sqlite->column_int(st, 1);
			if (dt != nil && dt != "")
				add_link(top, "->", did, dt);
		}
		sqlite->finalize(st);
	}

	# Incoming backlinks
	(bst, brc) := sqlite->prepare(db,
		"SELECT n.id, n.title FROM wikilinks w JOIN notes n ON n.id = w.src_id " +
		"WHERE lower(w.dst_title) = lower(?1) ORDER BY n.title");
	if (brc == Sqlite->OK && bst != nil) {
		sqlite->bind_text(bst, 1, title);
		for (;;) {
			if (sqlite->step(bst) != Sqlite->ROW)
				break;
			sid := sqlite->column_int(bst, 0);
			stitle := sqlite->column_text(bst, 1);
			if (stitle != nil && stitle != "")
				add_link(top, "<-", sid, stitle);
		}
		sqlite->finalize(bst);
	}

	if (nlinks == 0)
		tk->cmd(top, ".main.right.lf.f.lb insert end {(no wikilinks or backlinks)}");
}

add_link(top: ref Tk->Toplevel, dir: string, id: int, title: string)
{
	if (nlinks >= len links) {
		nl := array[len links * 2] of ref LinkRow;
		nl[0:] = links;
		links = nl;
	}
	links[nlinks++] = ref LinkRow(dir, id, title);
	disp := sprint("%s [[%s]]", dir, title);
	if (id == 0)
		disp += " (unresolved)";
	tk->cmd(top, ".main.right.lf.f.lb insert end " + tk->quote(disp));
}

# --- External App Launches ---

launch_brutus(ctxt: ref Draw->Context, nid: int, title, path, body: string)
{
	sys->pctl(Sys->NEWPGRP, nil);
	target := "";
	if (path != "" && sys->stat(path).t0 >= 0) {
		target = path;
	} else {
		# Export clean temp markdown file for Brutus markdown rendering
		if (sys->stat("/tmp/vault").t0 < 0)
			sys->create("/tmp/vault", Sys->OREAD, Sys->DMDIR | 8r755);
		target = sprint("/tmp/vault/%s.md", safefilename(title, nid));
		fd := sys->create(target, Sys->OWRITE, 8r644);
		if (fd != nil) {
			b := array of byte body;
			sys->write(fd, b, len b);
		}
	}
	brutus := load Command "/dis/wm/brutus.dis";
	if (brutus != nil)
		brutus->init(ctxt, "wm/brutus" :: target :: nil);
}

launch_claw(ctxt: ref Draw->Context)
{
	sys->pctl(Sys->NEWPGRP, nil);
	wmclaw := load Command "/dis/wm/claw.dis";
	if (wmclaw != nil)
		wmclaw->init(ctxt, "wm/claw" :: nil);
}

# --- Helpers ---

set_status(top: ref Tk->Toplevel, s: string)
{
	tk->cmd(top, ".bar.st configure -text " + tk->quote(s));
}

strip_frontmatter(s: string): string
{
	t := trimws(s);
	if (len t < 4 || t[0:3] != "---")
		return t;
	# Find closing --- on its own line
	i := 3;
	while (i < len t && t[i] != '\n')
		i++;
	if (i >= len t)
		return t;
	i++;
	while (i < len t) {
		ls := i;
		while (i < len t && t[i] != '\n')
			i++;
		ln := trimws(t[ls:i]);
		if (i < len t)
			i++;
		if (ln == "---" || ln == "...")
			return trimws(t[i:]);
	}
	return t;
}

safefilename(title: string, nid: int): string
{
	out := "";
	for (i := 0; i < len title && len out < 48; i++) {
		c := title[i];
		if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
		    (c >= '0' && c <= '9') || c == '-' || c == '_' || c == ' ')
			out[len out] = c;
		else
			out[len out] = '_';
	}
	out = trimws(out);
	if (out == "")
		return sprint("note_%d", nid);
	return out;
}

quote_sql(s: string): string
{
	out := "'";
	for (i := 0; i < len s; i++) {
		if (s[i] == '\'')
			out += "''";
		else
			out[len out] = s[i];
	}
	out += "'";
	return out;
}

trimws(s: string): string
{
	if (s == nil)
		return "";
	i := 0;
	while (i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r'))
		i++;
	j := len s;
	while (j > i && (s[j-1] == ' ' || s[j-1] == '\t' || s[j-1] == '\n' || s[j-1] == '\r'))
		j--;
	return s[i:j];
}

killgrp(pid: int)
{
	fd := sys->open(sprint("/prog/%d/ctl", pid), Sys->OWRITE);
	if (fd != nil)
		sys->fprint(fd, "killgrp");
}
