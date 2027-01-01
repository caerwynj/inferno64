implement Tiles;

#
# wm/tiles — Penrose Tilings, Strange Attractors & Magic Squares.
#
# Modes:
#   - Penrose P3 Rhomb Tiling (Robinson triangle deflation levels 1..6)
#   - Lorenz Strange Attractor (interactive 3D projection & rotation)
#   - Rossler Strange Attractor
#   - Odd-Order Magic Square (Siamese method: 3x3, 5x5, 7x7, 9x9)
#

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "draw.m";
	draw: Draw;
	Display, Image, Rect, Point, Font: import draw;
include "math.m";
	math: Math;
	cos, sin, sqrt: import math;
include "tk.m";
	tk: Tk;
	Toplevel: import tk;
include "tkclient.m";
	tkclient: Tkclient;

Tiles: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

CW: con 480;
CH: con 420;
PHI: con 1.6180339887498948;

Tri: adt {
	kind: int;		# 0 = thin/acute (red), 1 = fat/obtuse (blue)
	ax, ay: real;
	bx, by: real;
	cx, cy: real;
};

MPENROSE, MLORENZ, MROSSLER, MMAGIC: con iota;

mode := MPENROSE;
penlevel := 4;
rotdeg := 25.0;
magorder := 5;

display: ref Display;
img: ref Image;
cbg, cred, cblue, cedge, cyel, ccyan, cwhite: ref Image;
font: ref Font;

tkcfg := array[] of {
	"frame .top -bd 1 -relief raised",
	"button .top.pen -text {Penrose P3} -command {send cmd mode 0}",
	"button .top.lor -text {Lorenz} -command {send cmd mode 1}",
	"button .top.ros -text {Rossler} -command {send cmd mode 2}",
	"button .top.mag -text {Magic Sq} -command {send cmd mode 3}",
	"button .top.minus -text { - } -command {send cmd dec}",
	"button .top.plus -text { + } -command {send cmd inc}",
	"pack .top.pen .top.lor .top.ros .top.mag .top.minus .top.plus -side left -padx 2 -pady 2",

	"panel .p -width 480 -height 420 -bd 1 -relief sunken",
	"label .st -text {Penrose P3 Tiling} -anchor w -bd 1 -relief sunken",

	"pack .top -fill x",
	"pack .p -padx 4 -pady 4",
	"pack .st -fill x",
};

init(ctxt: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	math = load Math Math->PATH;
	tk = load Tk Tk->PATH;
	tkclient = load Tkclient Tkclient->PATH;

	sys->pctl(Sys->NEWPGRP, nil);
	tkclient->init();

	(top, wmchan) := tkclient->toplevel(ctxt, "", "Computer Lab: Penrose, Attractors & Magic Squares", Tkclient->Appl);
	display = top.display;
	font = Font.open(display, "/fonts/pelm/unicode.8.font");
	if(font == nil) font = Font.open(display, "*default*");

	cmdch := chan of string;
	tk->namechan(top, cmdch, "cmd");
	for(i := 0; i < len tkcfg; i++)
		tk->cmd(top, tkcfg[i]);

	img = display.newimage(Rect((0, 0), (CW, CH)), Draw->RGB24, 0, Draw->White);
	cbg = display.rgb(16r12, 16r16, 16r1e);
	cred = display.rgb(16re0, 16r5a, 16r47);
	cblue = display.rgb(16r3b, 16r82, 16rb8);
	cedge = display.rgb(16r0b, 16r0e, 16r14);
	cyel = display.rgb(16rf4, 16rc5, 16r42);
	ccyan = display.rgb(16r50, 16re3, 16rc2);
	cwhite = display.rgb(16rf0, 16rf4, 16rf8);

	tk->putimage(top, ".p", img, nil);
	tkclient->onscreen(top, nil);
	tkclient->startinput(top, "kbd" :: "ptr" :: nil);

	render(top);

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
	c := <-cmdch =>
		(nil, flds) := sys->tokenize(c, " \t");
		if(flds == nil) break;
		case hd flds {
		"mode" =>
			if(tl flds != nil) {
				mode = int hd tl flds;
				render(top);
			}
		"inc" =>
			case mode {
			MPENROSE => if(penlevel < 6) penlevel++;
			MLORENZ or MROSSLER => rotdeg += 15.0;
			MMAGIC => if(magorder < 9) magorder += 2;
			}
			render(top);
		"dec" =>
			case mode {
			MPENROSE => if(penlevel > 1) penlevel--;
			MLORENZ or MROSSLER => rotdeg -= 15.0;
			MMAGIC => if(magorder > 3) magorder -= 2;
			}
			render(top);
		}
	}
}

render(top: ref Toplevel)
{
	img.draw(img.r, cbg, nil, (0, 0));
	status := "";
	case mode {
	MPENROSE => status = draw_penrose(penlevel);
	MLORENZ => status = draw_lorenz(rotdeg);
	MROSSLER => status = draw_rossler(rotdeg);
	MMAGIC => status = draw_magic(magorder);
	}
	tk->cmd(top, ".p dirty; .st configure -text " + tk->quote(status) + "; update");
}

draw_penrose(levels: int): string
{
	cx := real CW / 2.0;
	cy := real CH / 2.0;
	rad := real CH * 0.48;
	tris := array[10] of ref Tri;
	pi := 3.141592653589793;
	for(i := 0; i < 10; i++) {
		a1 := real (2 * i - 1) * pi / 10.0;
		a2 := real (2 * i + 1) * pi / 10.0;
		bx := cx + rad * cos(a1);
		by := cy + rad * sin(a1);
		dx := cx + rad * cos(a2);
		dy := cy + rad * sin(a2);
		if((i & 1) == 0)
			tris[i] = ref Tri(0, cx, cy, bx, by, dx, dy);
		else
			tris[i] = ref Tri(0, cx, cy, dx, dy, bx, by);
	}
	for(lv := 0; lv < levels; lv++) {
		cnt := 0;
		for(i = 0; i < len tris; i++) {
			if(tris[i].kind == 0) cnt += 2;
			else cnt += 3;
		}
		nxt := array[cnt] of ref Tri;
		k := 0;
		for(i = 0; i < len tris; i++) {
			t := tris[i];
			if(t.kind == 0) {
				px := t.ax + (t.bx - t.ax) / PHI;
				py := t.ay + (t.by - t.ay) / PHI;
				nxt[k++] = ref Tri(0, t.cx, t.cy, px, py, t.bx, t.by);
				nxt[k++] = ref Tri(1, px, py, t.cx, t.cy, t.ax, t.ay);
			} else {
				qx := t.bx + (t.ax - t.bx) / PHI;
				qy := t.by + (t.ay - t.by) / PHI;
				rx := t.bx + (t.cx - t.bx) / PHI;
				ry := t.by + (t.cy - t.by) / PHI;
				nxt[k++] = ref Tri(1, rx, ry, t.cx, t.cy, t.ax, t.ay);
				nxt[k++] = ref Tri(1, qx, qy, rx, ry, t.bx, t.by);
				nxt[k++] = ref Tri(0, rx, ry, qx, qy, t.ax, t.ay);
			}
		}
		tris = nxt;
	}
	for(i = 0; i < len tris; i++) {
		t := tris[i];
		pts := array[] of {
			Point(int t.ax, int t.ay),
			Point(int t.bx, int t.by),
			Point(int t.cx, int t.cy),
		};
		col := cred;
		if(t.kind == 1) col = cblue;
		img.fillpoly(pts, ~0, col, (0, 0));
		# Draw only outer rhomb edges (b-c and a-c) for clean P3 rhomb appearance
		img.line(pts[1], pts[2], Draw->Endsquare, Draw->Endsquare, 0, cedge, (0, 0));
		img.line(pts[2], pts[0], Draw->Endsquare, Draw->Endsquare, 0, cedge, (0, 0));
	}
	return sprint("Penrose P3 Rhomb Tiling — deflation level %d (%d Robinson triangles)", levels, len tris);
}

draw_lorenz(deg: real): string
{
	rad := deg * 3.141592653589793 / 180.0;
	ca := cos(rad);
	sa := sin(rad);
	x := 0.1; y := 0.0; z := 0.0;
	dt := 0.006;
	sigma := 10.0; rho := 28.0; beta := 8.0 / 3.0;
	prev := Point(-1, -1);
	for(i := 0; i < 6500; i++) {
		dx := sigma * (y - x);
		dy := x * (rho - z) - y;
		dz := x * y - beta * z;
		x += dx * dt;
		y += dy * dt;
		z += dz * dt;
		if(i < 100) continue;
		rx := x * ca - y * sa;
		sx := CW/2 + int (rx * 8.5);
		sy := CH - 30 - int (z * 7.2);
		cur := Point(sx, sy);
		if(prev.x >= 0) {
			col := ccyan;
			if(x > 0.0) col = cyel;
			img.line(prev, cur, Draw->Endsquare, Draw->Endsquare, 0, col, (0, 0));
		}
		prev = cur;
	}
	return sprint("Lorenz Strange Attractor (sigma=10, rho=28, beta=8/3, rot=%.0f deg)", deg);
}

draw_rossler(deg: real): string
{
	rad := deg * 3.141592653589793 / 180.0;
	ca := cos(rad);
	sa := sin(rad);
	x := 0.1; y := 0.0; z := 0.0;
	dt := 0.015;
	a := 0.2; b := 0.2; c := 5.7;
	prev := Point(-1, -1);
	for(i := 0; i < 9000; i++) {
		dx := -y - z;
		dy := x + a * y;
		dz := b + z * (x - c);
		x += dx * dt;
		y += dy * dt;
		z += dz * dt;
		if(i < 300) continue;
		rx := x * ca - y * sa;
		ry := (x * sa + y * ca) * 0.45 - z * 0.85;
		sx := CW/2 + int (rx * 13.0);
		sy := CH/2 + 40 + int (ry * 13.0);
		cur := Point(sx, sy);
		if(prev.x >= 0) {
			col := cblue;
			if(z > 2.5) col = cred;
			img.line(prev, cur, Draw->Endsquare, Draw->Endsquare, 0, col, (0, 0));
		}
		prev = cur;
	}
	return sprint("Rossler Strange Attractor (a=0.2, b=0.2, c=5.7, rot=%.0f deg)", deg);
}

draw_magic(n: int): string
{
	sq := array[n * n] of { * => 0 };
	r := 0;
	c := n / 2;
	for(v := 1; v <= n * n; v++) {
		sq[r*n + c] = v;
		nr := (r - 1 + n) % n;
		nc := (c + 1) % n;
		if(sq[nr*n + nc] != 0)
			r = (r + 1) % n;
		else {
			r = nr;
			c = nc;
		}
	}
	magic := n * (n*n + 1) / 2;
	cell := (CH - 60) / n;
	ox := (CW - cell * n) / 2;
	oy := (CH - cell * n) / 2;
	for(i := 0; i < n; i++) {
		for(j := 0; j < n; j++) {
			v = sq[i*n + j];
			rc := Rect((ox + j*cell + 2, oy + i*cell + 2), (ox + (j+1)*cell - 2, oy + (i+1)*cell - 2));
			col := cblue;
			if(((i + j) & 1) == 0) col = cred;
			img.draw(rc, col, nil, (0, 0));
			s := string v;
			tw := font.width(s);
			tx := rc.min.x + (rc.dx() - tw) / 2;
			ty := rc.min.y + (rc.dy() - font.height) / 2;
			img.text(Point(tx, ty), cwhite, (0, 0), font, s);
		}
	}
	return sprint("Siamese Magic Square %dx%d — magic constant = %d (every row, col & diag)", n, n, magic);
}
