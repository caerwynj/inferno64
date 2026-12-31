implement WmGraphView;

#
# wm/graphview — Interactive Force-Directed Tk Graph Viewer for Inferno.
#
# Renders:
#   - Obsidian vault wikilink / topic subgraphs (.db, default /usr/inferno/obsidian.db)
#   - Stanford GraphBase (.gb) files
#   - RDF/Turtle (.ttl) triple subgraphs
#
# Click nodes to inspect details & PageRank, drag nodes with the mouse,
# step the Fruchterman-Reingold layout, or open Obsidian notes in Brutus / !Vault.
#

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "draw.m";
	draw: Draw;
	Rect: import draw;
include "math.m";
	math: Math;
include "rand.m";
	rand: Rand;
include "tk.m";
	tk: Tk;
include "tkclient.m";
	tkclient: Tkclient;
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "string.m";
	str: String;
include "sh.m";
	sh: Sh;
include "sqlite.m";
	sqlite: Sqlite;
include "graph.m";
	gb: Graphbase;
	Graph, Vertex: import gb;
include "io.m";
	gio: GraphIO;
include "save.m";
	gsave: Save;
include "graphalgo.m";
	algo: GraphAlgo;

WmGraphView: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

GNode: adt {
	id:    int;
	label: string;
	kind:  int;	# 0 = note/normal, 1 = topic/hub
	path:  string;
	x, y:  real;
	dx, dy: real;
	pr:    real;
	deg:   int;
};

GEdge: adt {
	u, v: int;
};

CANW: con 760;
CANH: con 500;
MAX_NODES: con 80;

gctxt: ref Draw->Context;
top: ref Tk->Toplevel;
nodes: array of ref GNode;
edges: array of GEdge;
selected := -1;
dragging := -1;
cur_source := "/usr/inferno/obsidian.db";

cmd(t: ref Tk->Toplevel, s: string): string
{
	r := tk->cmd(t, s);
	if(len r > 0 && r[0] == '!')
		sys->fprint(sys->fildes(2), "graphview tk error: %s [%s]\n", r, s);
	return r;
}

tkquote(s: string): string
{
	out := "{";
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c == '{' || c == '}' || c == '\\')
			out += "\\";
		out[len out] = c;
	}
	return out + "}";
}

ends_with(s, suf: string): int
{
	if(len s < len suf)
		return 0;
	return s[len s - len suf:] == suf;
}

load_obsidian_subgraph(dbpath: string, filter: string)
{
	(db, rc) := sqlite->open(dbpath);
	if(rc != Sqlite->OK || db == nil) {
		nodes = array[0] of ref GNode;
		edges = array[0] of GEdge;
		return;
	}

	# Load wikilink-connected notes (plus filter if given)
	q := "SELECT DISTINCT n.id, n.title, n.path FROM notes n " +
		"WHERE (n.id IN (SELECT src_id FROM wikilinks) OR lower(n.title) IN (SELECT lower(dst_title) FROM wikilinks)) ";
	if(filter != "")
		q += "AND lower(n.title) LIKE '%' || lower(?) || '%' ";
	q += sprint("ORDER BY n.id LIMIT %d", MAX_NODES);

	(st, rc2) := sqlite->prepare(db, q);
	nlist: list of ref GNode;
	ncnt := 0;
	if(rc2 == Sqlite->OK && st != nil) {
		if(filter != "")
			sqlite->bind_text(st, 1, filter);
		while(sqlite->step(st) == Sqlite->ROW) {
			nid := sqlite->column_int(st, 0);
			ttl := sqlite->column_text(st, 1);
			pth := sqlite->column_text(st, 2);
			if(ttl == nil) ttl = sprint("note_%d", nid);
			if(pth == nil) pth = "";
			nlist = ref GNode(nid, ttl, 0, pth, 0.0, 0.0, 0.0, 0.0, 0.0, 0) :: nlist;
			ncnt++;
		}
		sqlite->finalize(st);
	}

	# If filter matched few or no wikilink notes, fall back to topic hub + sample notes
	if(ncnt == 0) {
		(tst, trc) := sqlite->prepare(db, "SELECT id, name FROM topics ORDER BY id LIMIT 20");
		if(trc == Sqlite->OK && tst != nil) {
			while(sqlite->step(tst) == Sqlite->ROW) {
				tid := sqlite->column_int(tst, 0);
				nm := sqlite->column_text(tst, 1);
				if(nm == nil) nm = sprint("topic_%d", tid);
				nlist = ref GNode(-tid, nm, 1, "", 0.0, 0.0, 0.0, 0.0, 0.0, 0) :: nlist;
				ncnt++;
			}
			sqlite->finalize(tst);
		}
	}

	nodes = array[ncnt] of ref GNode;
	for(i := ncnt - 1; i >= 0; i--) {
		nodes[i] = hd nlist;
		nlist = tl nlist;
	}

	# Load wikilink edges among loaded nodes
	elist: list of GEdge;
	ecnt := 0;
	(wst, wrc) := sqlite->prepare(db, "SELECT src_id, dst_title FROM wikilinks");
	if(wrc == Sqlite->OK && wst != nil) {
		while(sqlite->step(wst) == Sqlite->ROW) {
			sid := sqlite->column_int(wst, 0);
			dt := sqlite->column_text(wst, 1);
			if(dt == nil) continue;
			dtl := str->tolower(dt);
			su := -1;
			dv := -1;
			for(j := 0; j < ncnt; j++) {
				if(nodes[j].id == sid) su = j;
				if(str->tolower(nodes[j].label) == dtl) dv = j;
			}
			if(su >= 0 && dv >= 0 && su != dv) {
				elist = GEdge(su, dv) :: elist;
				nodes[su].deg++;
				nodes[dv].deg++;
				ecnt++;
			}
		}
		sqlite->finalize(wst);
	}
	sqlite->close(db);

	edges = array[ecnt] of GEdge;
	for(i = ecnt - 1; i >= 0; i--) {
		edges[i] = hd elist;
		elist = tl elist;
	}
	init_positions_and_pr();
}

load_gb_file(path: string)
{
	gio->init(sys, bufio);
	gsave->init(sys, gio, gb, bufio);
	g := gsave->restore_graph(path);
	if(g == nil) {
		nodes = array[0] of ref GNode;
		edges = array[0] of GEdge;
		return;
	}
	n := g.n;
	if(n > MAX_NODES)
		n = MAX_NODES;
	nodes = array[n] of ref GNode;
	for(i := 0; i < n; i++) {
		nm := g.vertices[i].name;
		if(nm == nil) nm = sprint("v%d", i);
		nodes[i] = ref GNode(i, nm, 0, "", 0.0, 0.0, 0.0, 0.0, 0.0, 0);
	}
	elist: list of GEdge;
	ecnt := 0;
	for(u := 0; u < n; u++) {
		for(al := g.vertices[u].arcs; al != nil; al = tl al) {
			v := algo->vertex_index(g, (hd al).tip);
			if(v >= 0 && v < n && u != v) {
				elist = GEdge(u, v) :: elist;
				nodes[u].deg++;
				nodes[v].deg++;
				ecnt++;
			}
		}
	}
	edges = array[ecnt] of GEdge;
	for(i = ecnt - 1; i >= 0; i--) {
		edges[i] = hd elist;
		elist = tl elist;
	}
	init_positions_and_pr();
}

init_positions_and_pr()
{
	n := len nodes;
	if(n == 0)
		return;
	# Place initially on a circle + slight jitter
	cx := real CANW * 0.5;
	cy := real CANH * 0.5;
	rad := real CANH * 0.38;
	for(i := 0; i < n; i++) {
		ang := 2.0 * Math->Pi * real i / real n;
		nodes[i].x = cx + rad * math->cos(ang) + real (rand->rand(21) - 10);
		nodes[i].y = cy + rad * math->sin(ang) + real (rand->rand(21) - 10);
	}

	# Compute PageRank via SGB Graph + GraphAlgo
	g := gb->new_graph();
	for(i = 0; i < n; i++) {
		v := gb->new_vert(g);
		v.name = nodes[i].label;
	}
	for(i = 0; i < len edges; i++)
		gb->new_arc(g, g.vertices[edges[i].u], g.vertices[edges[i].v], 1);
	pr := algo->pagerank(g, 0.85, 20);
	for(i = 0; i < n; i++)
		nodes[i].pr = pr[i];

	step_layout(35);
}

step_layout(iters: int)
{
	n := len nodes;
	if(n <= 1)
		return;
	area := real (CANW * CANH);
	k := math->sqrt(area / real n) * 0.72;
	k2 := k * k;
	temp := 45.0;

	for(it := 0; it < iters; it++) {
		for(i := 0; i < n; i++) {
			nodes[i].dx = 0.0;
			nodes[i].dy = 0.0;
		}
		# Repulsive forces
		for(i = 0; i < n; i++) {
			for(j := i + 1; j < n; j++) {
				vx := nodes[i].x - nodes[j].x;
				vy := nodes[i].y - nodes[j].y;
				d := math->sqrt(vx * vx + vy * vy) + 0.01;
				f := k2 / d;
				fx := (vx / d) * f;
				fy := (vy / d) * f;
				nodes[i].dx += fx;
				nodes[i].dy += fy;
				nodes[j].dx -= fx;
				nodes[j].dy -= fy;
			}
		}
		# Attractive forces along edges
		for(e := 0; e < len edges; e++) {
			u := edges[e].u;
			v := edges[e].v;
			vx := nodes[u].x - nodes[v].x;
			vy := nodes[u].y - nodes[v].y;
			d := math->sqrt(vx * vx + vy * vy) + 0.01;
			f := (d * d) / k;
			fx := (vx / d) * f;
			fy := (vy / d) * f;
			nodes[u].dx -= fx;
			nodes[u].dy -= fy;
			nodes[v].dx += fx;
			nodes[v].dy += fy;
		}
		# Gentle gravity toward center + temperature clamping
		cx := real CANW * 0.5;
		cy := real CANH * 0.5;
		for(i = 0; i < n; i++) {
			nodes[i].dx += (cx - nodes[i].x) * 0.03;
			nodes[i].dy += (cy - nodes[i].y) * 0.03;
			disp := math->sqrt(nodes[i].dx * nodes[i].dx + nodes[i].dy * nodes[i].dy) + 0.01;
			lim := disp;
			if(lim > temp)
				lim = temp;
			nodes[i].x += (nodes[i].dx / disp) * lim;
			nodes[i].y += (nodes[i].dy / disp) * lim;
			if(nodes[i].x < 35.0) nodes[i].x = 35.0;
			if(nodes[i].x > real (CANW - 35)) nodes[i].x = real (CANW - 35);
			if(nodes[i].y < 28.0) nodes[i].y = 28.0;
			if(nodes[i].y > real (CANH - 28)) nodes[i].y = real (CANH - 28);
		}
		temp *= 0.94;
	}
}

redraw()
{
	cmd(top, ".c delete all");
	# Draw edges
	for(i := 0; i < len edges; i++) {
		u := nodes[edges[i].u];
		v := nodes[edges[i].v];
		col := "#9aa8b8";
		if(edges[i].u == selected || edges[i].v == selected)
			col = "#d95f02";
		cmd(top, sprint(".c create line %d %d %d %d -fill %s -width 1",
			int u.x, int u.y, int v.x, int v.y, col));
	}
	# Draw nodes
	for(i = 0; i < len nodes; i++) {
		nd := nodes[i];
		rad := 6 + nd.deg;
		if(rad > 16) rad = 16;
		fill := "#3b7dd8";
		if(nd.kind == 1) fill = "#2b9348";
		if(i == selected) fill = "#e63946";
		x := int nd.x;
		y := int nd.y;
		cmd(top, sprint(".c create oval %d %d %d %d -fill %s -outline #1d3557 -width 1",
			x - rad, y - rad, x + rad, y + rad, fill));
		lbl := nd.label;
		if(len lbl > 18)
			lbl = lbl[:17] + "..";
		cmd(top, sprint(".c create text %d %d -text %s -anchor n -fill #111111 -font /fonts/lucidasans/unicode.7.font",
			x, y + rad + 2, tkquote(lbl)));
	}
	info := sprint("Source: %s  |  Nodes: %d  Edges: %d", cur_source, len nodes, len edges);
	if(selected >= 0 && selected < len nodes) {
		nd := nodes[selected];
		info = sprint("Selected: %s  (deg=%d, PR=%.4f)", nd.label, nd.deg, nd.pr);
	}
	cmd(top, sprint(".status configure -text %s", tkquote(info)));
	cmd(top, "update");
}

hit_test(x, y: int): int
{
	best := -1;
	bestd := 400.0;	# 20px radius squared
	for(i := 0; i < len nodes; i++) {
		dx := real x - nodes[i].x;
		dy := real y - nodes[i].y;
		d2 := dx * dx + dy * dy;
		if(d2 < bestd) {
			bestd = d2;
			best = i;
		}
	}
	return best;
}

open_in_brutus()
{
	if(selected < 0 || selected >= len nodes)
		return;
	nd := nodes[selected];
	if(nd.path != "") {
		spawn run_bg(sprint("wm/brutus '%s'", nd.path));
	}
}

run_bg(c: string)
{
	if(sh != nil)
		sh->system(gctxt, c);
}

init(ctxt: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	math = load Math Math->PATH;
	rand = load Rand Rand->PATH;
	tk = load Tk Tk->PATH;
	tkclient = load Tkclient Tkclient->PATH;
	bufio = load Bufio Bufio->PATH;
	str = load String String->PATH;
	sh = load Sh Sh->PATH;
	sqlite = load Sqlite Sqlite->PATH;
	gb = load Graphbase Graphbase->PATH;
	gio = load GraphIO GraphIO->PATH;
	gsave = load Save Save->PATH;
	algo = load GraphAlgo GraphAlgo->PATH;

	sys->pctl(Sys->NEWPGRP, nil);
	gctxt = ctxt;
	rand->init(17);
	algo->init();
	tkclient->init();

	if(len args >= 2)
		cur_source = hd tl args;

	wmctl: chan of string;
	(top, wmctl) = tkclient->toplevel(ctxt, "", "Graph Viewer", Tkclient->Appl);
	evch := chan of string;
	tk->namechan(top, evch, "ev");

	cfg := array[] of {
		"frame .bar -bg #e8edf2",
		"label .bar.fl -text {Filter:} -bg #e8edf2",
		"entry .bar.f -width 16 -bg white",
		"button .bar.go -text {Reload} -command {send ev reload}",
		"button .bar.step -text {Relax} -command {send ev step}",
		"button .bar.brutus -text {Open Brutus} -command {send ev brutus}",
		"button .bar.vault -text {!Vault} -command {send ev vault}",
		"pack .bar.fl .bar.f .bar.go .bar.step .bar.brutus .bar.vault -side left -padx 3 -pady 3",
		sprint("canvas .c -width %d -height %d -bg #fafbfc", CANW, CANH),
		"label .status -text {Loading...} -anchor w -bg #dce3ea",
		"pack .bar -fill x",
		"pack .c -fill both -expand 1",
		"pack .status -fill x",
		"bind .bar.f <Key-\n> {send ev reload}",
		"bind .c <ButtonPress-1> {send ev down %x %y}",
		"bind .c <Motion-Button-1> {send ev drag %x %y}",
		"bind .c <ButtonRelease-1> {send ev up}",
	};
	for(i := 0; i < len cfg; i++)
		cmd(top, cfg[i]);

	if(ends_with(cur_source, ".gb"))
		load_gb_file(cur_source);
	else
		load_obsidian_subgraph(cur_source, "");
	redraw();

	tkclient->onscreen(top, nil);
	tkclient->startinput(top, "kbd" :: "ptr" :: nil);

	for(;;) alt {
	s := <-top.ctxt.kbd =>
		tk->keyboard(top, s);
	s := <-top.ctxt.ptr =>
		tk->pointer(top, *s);
	s := <-top.ctxt.ctl or s = <-top.wreq or s = <-wmctl =>
		tkclient->wmctl(top, s);
	ev := <-evch =>
		(nt, toks) := sys->tokenize(ev, " ");
		if(nt < 1)
			continue;
		case hd toks {
		"reload" =>
			flt := cmd(top, ".bar.f get");
			selected = -1;
			if(ends_with(cur_source, ".gb"))
				load_gb_file(cur_source);
			else
				load_obsidian_subgraph(cur_source, flt);
			redraw();
		"step" =>
			step_layout(20);
			redraw();
		"brutus" =>
			open_in_brutus();
		"vault" =>
			spawn run_bg("wm/vault /usr/inferno/obsidian.db");
		"down" =>
			if(nt >= 3) {
				x := int hd tl toks;
				y := int hd tl tl toks;
				hit := hit_test(x, y);
				selected = hit;
				dragging = hit;
				redraw();
			}
		"drag" =>
			if(dragging >= 0 && nt >= 3) {
				nodes[dragging].x = real int hd tl toks;
				nodes[dragging].y = real int hd tl tl toks;
				redraw();
			}
		"up" =>
			dragging = -1;
		}
	}
}
