implement CALab;

#
# wm/calab — Cellular Automata, Artificial Life & Rulial Explorer.
#
# Modes:
#   - 1D Elementary CA (all 256 Wolfram rules: 30, 90, 110, 184, 54, etc.)
#   - 2D Conway's Game of Life (Random, Glider Gun, R-pentomino, Acorn)
#   - 2D Brian's Brain (3-state firing/refractory/off)
#   - 2D Langton's Ant (RL / RLLR emergent highway)
#   - Rulial Multiway TM Graph export (writes edge list readable by wm/graphview)
#

include "sys.m";
	sys: Sys;
	sprint, create, write, OWRITE: import sys;
include "draw.m";
	draw: Draw;
	Display, Image, Rect, Point: import draw;
include "tk.m";
	tk: Tk;
	Toplevel: import tk;
include "tkclient.m";
	tkclient: Tkclient;
include "rand.m";
	rand: Rand;

CALab: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

CW: con 480;
CH: con 360;
CELL2D: con 4;
GW: con 120;	# CW / CELL2D
GH: con 90;		# CH / CELL2D

M1D, MLIFE, MBRAIN, MANT: con iota;

mode := M1D;
rule1d := 110;
running := 0;
gen := 0;

# 1D state
row1d: array of int;
y1d := 0;

# 2D state
grid, nextgrid: array of int;
antx, anty, antdir: int;

display: ref Display;
img: ref Image;
cbg, cfg, cfire, crefr, cant: ref Image;

tkcfg := array[] of {
	"frame .top -bd 1 -relief raised",
	"menubutton .top.mode -text {1D Wolfram CA} -menu .top.mode.m -relief raised",
	"menu .top.mode.m",
	".top.mode.m add command -label {1D Wolfram CA} -command {send cmd mode 0}",
	".top.mode.m add command -label {2D Game of Life} -command {send cmd mode 1}",
	".top.mode.m add command -label {2D Brian's Brain} -command {send cmd mode 2}",
	".top.mode.m add command -label {2D Langton's Ant} -command {send cmd mode 3}",
	"label .top.rl -text {Rule:}",
	"entry .top.re -width 4w",
	".top.re insert 0 110",
	"bind .top.re <Key-\n> {send cmd setrule}",
	"button .top.r30 -text {R30} -command {send cmd preset 30}",
	"button .top.r90 -text {R90} -command {send cmd preset 90}",
	"button .top.r110 -text {R110} -command {send cmd preset 110}",
	"button .top.r184 -text {R184} -command {send cmd preset 184}",
	"pack .top.mode .top.rl .top.re .top.r30 .top.r90 .top.r110 .top.r184 -side left -padx 2 -pady 2",

	"frame .bar -bd 1 -relief groove",
	"button .bar.run -text {Run} -command {send cmd toggle}",
	"button .bar.step -text {Step} -command {send cmd step}",
	"button .bar.rand -text {Random} -command {send cmd rand}",
	"button .bar.seed -text {Seed/Gun} -command {send cmd seed}",
	"button .bar.clr -text {Clear} -command {send cmd clear}",
	"button .bar.rul -text {Export Rulial} -command {send cmd rulial}",
	"pack .bar.run .bar.step .bar.rand .bar.seed .bar.clr .bar.rul -side left -padx 2 -pady 2",

	"panel .p -width 480 -height 360 -bd 1 -relief sunken",
	"label .st -text {Ready — Rule 110} -anchor w -bd 1 -relief sunken",

	"pack .top -fill x",
	"pack .bar -fill x",
	"pack .p -padx 4 -pady 4",
	"pack .st -fill x",
};

init(ctxt: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	tk = load Tk Tk->PATH;
	tkclient = load Tkclient Tkclient->PATH;
	rand = load Rand Rand->PATH;
	rand->init(sys->millisec());

	sys->pctl(Sys->NEWPGRP, nil);
	tkclient->init();

	(top, wmchan) := tkclient->toplevel(ctxt, "", "Computer Lab: Cellular Automata", Tkclient->Appl);
	display = top.display;
	cmdch := chan of string;
	tk->namechan(top, cmdch, "cmd");
	for(i := 0; i < len tkcfg; i++)
		tk->cmd(top, tkcfg[i]);

	img = display.newimage(Rect((0, 0), (CW, CH)), Draw->RGB24, 0, Draw->White);
	cbg = display.rgb(16r10, 16r14, 16r1a);
	cfg = display.rgb(16r66, 16re0, 16ra0);
	cfire = display.rgb(16r44, 16raa, 16rff);
	crefr = display.rgb(16rff, 16r88, 16r44);
	cant = display.rgb(16rff, 16r33, 16r55);

	row1d = array[CW] of int;
	grid = array[GW * GH] of int;
	nextgrid = array[GW * GH] of int;

	tk->putimage(top, ".p", img, nil);
	tkclient->onscreen(top, nil);
	tkclient->startinput(top, "kbd" :: "ptr" :: nil);

	reset_seed(top, 0);

	tickch := chan of int;
	spawn ticker(tickch);

	for(;;) alt {
	s := <-top.ctxt.kbd =>
		tk->keyboard(top, s);
	p := <-top.ctxt.ptr =>
		tk->pointer(top, *p);
	w := <-top.ctxt.ctl or
	w = <-top.wreq or
	w = <-wmchan =>
		if(w == "exit") {
			tkclient->wmctl(top, w);
			return;
		}
		tkclient->wmctl(top, w);
	<-tickch =>
		if(running) {
			do_step(top);
		}
	c := <-cmdch =>
		(nil, flds) := sys->tokenize(c, " \t");
		if(flds == nil) break;
		case hd flds {
		"mode" =>
			if(tl flds != nil) {
				mode = int hd tl flds;
				running = 0;
				tk->cmd(top, ".bar.run configure -text Run");
				names := array[] of { "1D Wolfram CA", "2D Game of Life", "2D Brian's Brain", "2D Langton's Ant" };
				if(mode >= 0 && mode < len names)
					tk->cmd(top, ".top.mode configure -text " + tk->quote(names[mode]));
				reset_seed(top, 0);
			}
		"setrule" =>
			rule1d = int tk->cmd(top, ".top.re get") & 255;
			mode = M1D;
			tk->cmd(top, ".top.mode configure -text {1D Wolfram CA}");
			reset_seed(top, 0);
		"preset" =>
			if(tl flds != nil) {
				rule1d = int hd tl flds & 255;
				tk->cmd(top, ".top.re delete 0 end; .top.re insert 0 " + string rule1d);
				mode = M1D;
				tk->cmd(top, ".top.mode configure -text {1D Wolfram CA}");
				reset_seed(top, 0);
			}
		"toggle" =>
			running = !running;
			if(running) tk->cmd(top, ".bar.run configure -text Pause; update");
			else tk->cmd(top, ".bar.run configure -text Run; update");
		"step" =>
			do_step(top);
		"rand" =>
			reset_seed(top, 1);
		"seed" =>
			reset_seed(top, 0);
		"clear" =>
			running = 0;
			tk->cmd(top, ".bar.run configure -text Run");
			clear_all(top);
		"rulial" =>
			out := export_rulial("/tmp/rulial_tm.edges");
			tk->cmd(top, ".st configure -text " + tk->quote(out) + "; update");
		}
	}
}

ticker(ch: chan of int)
{
	for(;;) {
		sys->sleep(35);
		alt {
		ch <-= 1 => ;
		* => ;
		}
	}
}

clear_all(top: ref Toplevel)
{
	gen = 0;
	y1d = 0;
	for(i := 0; i < CW; i++) row1d[i] = 0;
	for(i = 0; i < GW * GH; i++) grid[i] = 0;
	img.draw(img.r, cbg, nil, (0, 0));
	tk->cmd(top, ".p dirty; .st configure -text {Cleared}; update");
}

reset_seed(top: ref Toplevel, randomize: int)
{
	gen = 0;
	y1d = 0;
	img.draw(img.r, cbg, nil, (0, 0));
	case mode {
	M1D =>
		for(i := 0; i < CW; i++) {
			if(randomize) row1d[i] = rand->rand(2);
			else row1d[i] = 0;
		}
		if(!randomize) row1d[CW/2] = 1;
		# Render first 240 rows immediately for instant Wolfram spacetime view!
		for(r := 0; r < CH; r++)
			step_1d();
		tk->cmd(top, sprint(".p dirty; .st configure -text {1D Elementary CA — Rule %d (gen %d)}; update", rule1d, gen));
	MLIFE =>
		for(i := 0; i < GW * GH; i++) grid[i] = 0;
		if(randomize) {
			for(i = 0; i < GW * GH; i++)
				if(rand->rand(100) < 28) grid[i] = 1;
		} else {
			seed_gosper_gun(10, 10);
		}
		draw_2d();
		tk->cmd(top, ".p dirty; .st configure -text {Game of Life — Gosper Gun / Random}; update");
	MBRAIN =>
		for(i := 0; i < GW * GH; i++) grid[i] = 0;
		if(randomize) {
			for(i = 0; i < GW * GH; i++)
				if(rand->rand(100) < 20) grid[i] = 1;
		} else {
			cx := GW/2; cy := GH/2;
			for(dy := -4; dy <= 4; dy++)
				for(dx := -4; dx <= 4; dx++)
					if(((dx+dy)&1) == 0)
						grid[(cy+dy)*GW + (cx+dx)] = 1;
		}
		draw_2d();
		tk->cmd(top, ".p dirty; .st configure -text {Brian's Brain — 3-state CA}; update");
	MANT =>
		for(i := 0; i < GW * GH; i++) grid[i] = 0;
		antx = GW / 2;
		anty = GH / 2;
		antdir = 0;
		draw_2d();
		tk->cmd(top, ".p dirty; .st configure -text {Langton's Ant — press Run}; update");
	}
}

do_step(top: ref Toplevel)
{
	case mode {
	M1D =>
		for(k := 0; k < 4; k++)
			step_1d();
		tk->cmd(top, sprint(".p dirty; .st configure -text {Rule %d — row %d}; update", rule1d, gen));
	MLIFE =>
		step_life();
		draw_2d();
		tk->cmd(top, sprint(".p dirty; .st configure -text {Game of Life — gen %d}; update", gen));
	MBRAIN =>
		step_brain();
		draw_2d();
		tk->cmd(top, sprint(".p dirty; .st configure -text {Brian's Brain — gen %d}; update", gen));
	MANT =>
		for(k := 0; k < 25; k++)
			step_ant();
		draw_2d();
		tk->cmd(top, sprint(".p dirty; .st configure -text {Langton's Ant — step %d (%d,%d)}; update", gen, antx, anty));
	}
}

step_1d()
{
	if(y1d >= CH) {
		# Scroll up 1 pixel
		img.draw(Rect((0, 0), (CW, CH-1)), img, nil, (0, 1));
		img.draw(Rect((0, CH-1), (CW, CH)), cbg, nil, (0, 0));
		y1d = CH - 1;
	}
	for(x := 0; x < CW; x++) {
		if(row1d[x])
			img.draw(Rect((x, y1d), (x+1, y1d+1)), cfg, nil, (0, 0));
	}
	nxt := array[CW] of int;
	for(x = 0; x < CW; x++) {
		l := row1d[(x - 1 + CW) % CW];
		c := row1d[x];
		r := row1d[(x + 1) % CW];
		pat := (l << 2) | (c << 1) | r;
		nxt[x] = (rule1d >> pat) & 1;
	}
	row1d = nxt;
	y1d++;
	gen++;
}

step_life()
{
	for(y := 0; y < GH; y++) {
		ym := (y - 1 + GH) % GH;
		yp := (y + 1) % GH;
		for(x := 0; x < GW; x++) {
			xm := (x - 1 + GW) % GW;
			xp := (x + 1) % GW;
			n := grid[ym*GW+xm] + grid[ym*GW+x] + grid[ym*GW+xp] +
			     grid[y*GW+xm]  +                 grid[y*GW+xp] +
			     grid[yp*GW+xm] + grid[yp*GW+x] + grid[yp*GW+xp];
			cur := grid[y*GW+x];
			if(cur == 1)
				nextgrid[y*GW+x] = (n == 2 || n == 3);
			else
				nextgrid[y*GW+x] = (n == 3);
		}
	}
	t := grid; grid = nextgrid; nextgrid = t;
	gen++;
}

step_brain()
{
	for(y := 0; y < GH; y++) {
		ym := (y - 1 + GH) % GH;
		yp := (y + 1) % GH;
		for(x := 0; x < GW; x++) {
			cur := grid[y*GW+x];
			if(cur == 1) {
				nextgrid[y*GW+x] = 2;	# firing -> refractory
			} else if(cur == 2) {
				nextgrid[y*GW+x] = 0;	# refractory -> off
			} else {
				xm := (x - 1 + GW) % GW;
				xp := (x + 1) % GW;
				n := (grid[ym*GW+xm]==1) + (grid[ym*GW+x]==1) + (grid[ym*GW+xp]==1) +
				     (grid[y*GW+xm]==1)  +                      (grid[y*GW+xp]==1) +
				     (grid[yp*GW+xm]==1) + (grid[yp*GW+x]==1) + (grid[yp*GW+xp]==1);
				if(n == 2) nextgrid[y*GW+x] = 1;
				else nextgrid[y*GW+x] = 0;
			}
		}
	}
	t := grid; grid = nextgrid; nextgrid = t;
	gen++;
}

step_ant()
{
	idx := anty * GW + antx;
	if(grid[idx] == 0) {
		antdir = (antdir + 1) & 3;
		grid[idx] = 1;
	} else {
		antdir = (antdir + 3) & 3;
		grid[idx] = 0;
	}
	case antdir {
	0 => anty = (anty - 1 + GH) % GH;
	1 => antx = (antx + 1) % GW;
	2 => anty = (anty + 1) % GH;
	3 => antx = (antx - 1 + GW) % GW;
	}
	gen++;
}

draw_2d()
{
	img.draw(img.r, cbg, nil, (0, 0));
	for(y := 0; y < GH; y++) {
		py := y * CELL2D;
		for(x := 0; x < GW; x++) {
			v := grid[y*GW + x];
			if(v == 0) continue;
			px := x * CELL2D;
			col := cfg;
			if(mode == MBRAIN) {
				if(v == 1) col = cfire;
				else col = crefr;
			}
			img.draw(Rect((px, py), (px+CELL2D-1, py+CELL2D-1)), col, nil, (0, 0));
		}
	}
	if(mode == MANT) {
		px := antx * CELL2D;
		py := anty * CELL2D;
		img.draw(Rect((px, py), (px+CELL2D, py+CELL2D)), cant, nil, (0, 0));
	}
}

seed_gosper_gun(ox, oy: int)
{
	pts := array[] of {
		(1,5),(1,6),(2,5),(2,6),
		(11,5),(11,6),(11,7),(12,4),(12,8),(13,3),(13,9),(14,3),(14,9),
		(15,6),(16,4),(16,8),(17,5),(17,6),(17,7),(18,6),
		(21,3),(21,4),(21,5),(22,3),(22,4),(22,5),(23,2),(23,6),
		(25,1),(25,2),(25,6),(25,7),
		(35,3),(35,4),(36,3),(36,4),
	};
	for(i := 0; i < len pts; i++) {
		(dx, dy) := pts[i];
		x := (ox + dx) % GW;
		y := (oy + dy) % GH;
		grid[y*GW + x] = 1;
	}
}

# Export a 2-state nondeterministic multiway Turing Machine Rulial branch graph
# (6 steps from blank tape) in simple `src dst` edge-list format for wm/graphview.
export_rulial(path: string): string
{
	# State encoded as (tm_state, head_pos 0..5, 6-bit tape)
	# Multiway rule: from (s, sym) branches to 2 deterministic transitions
	frontier := array[] of { (0, 3, 0) };
	edges := "# Rulial Multiway 2-state TM Graph (6 steps)\n";
	nedges := 0;
	for(step := 0; step < 5; step++) {
		nxt: list of (int, int, int);
		for(i := 0; i < len frontier; i++) {
			(st, hdpos, tape) := frontier[i];
			sym := (tape >> hdpos) & 1;
			src := sprint("S%d_H%d_T%02x", st, hdpos, tape);
			for(branch := 0; branch < 2; branch++) {
				nst := (st ^ sym ^ branch) & 1;
				nsym := (sym ^ 1 ^ (st & branch)) & 1;
				ntape := (tape & ~(1 << hdpos)) | (nsym << hdpos);
				dir := -1;
				if(((st + branch) & 1) == 0) dir = 1;
				nhd := (hdpos + dir + 6) % 6;
				dst := sprint("S%d_H%d_T%02x", nst, nhd, ntape);
				edges += src + " " + dst + "\n";
				nedges++;
				nxt = (nst, nhd, ntape) :: nxt;
			}
		}
		# Deduplicate frontier
		uniq: list of (int, int, int);
		for(l := nxt; l != nil; l = tl l) {
			(a, b, c) := hd l;
			seen := 0;
			for(u := uniq; u != nil; u = tl u) {
				(ua, ub, uc) := hd u;
				if(ua == a && ub == b && uc == c) { seen = 1; break; }
			}
			if(!seen) uniq = (a, b, c) :: uniq;
		}
		frontier = array[len uniq] of (int, int, int);
		j := 0;
		for(l = uniq; l != nil; l = tl l)
			frontier[j++] = hd l;
	}
	fd := create(path, OWRITE, 8r664);
	if(fd == nil)
		return sprint("Failed to write %s: %r", path);
	b := array of byte edges;
	write(fd, b, len b);
	return sprint("Exported %d Rulial edges (%d frontier states) -> %s", nedges, len frontier, path);
}
