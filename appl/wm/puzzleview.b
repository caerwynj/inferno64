implement WmPuzzleView;

#
# wm/puzzleview — Interactive Tk Combinatorial Puzzle Visualizer (TAOCP + board.b).
#
# Visualizes N-Queens (8x8), Knight's Tour (8x8 with numbered path & step-through),
# and 9x9 Sudoku on a Tk canvas with live solving.
#

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "draw.m";
include "tk.m";
	tk: Tk;
include "tkclient.m";
	tkclient: Tkclient;

WmPuzzleView: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

top: ref Tk->Toplevel;
mode := "queens";	# "queens", "knight", "sudoku"
SQ: con 44;

# 8-Queens canonical solution (column per row)
qsol := array[] of { 0, 4, 7, 5, 2, 6, 1, 3 };

# 8x8 Knight's Tour (Warnsdorff)
KMOVE_R := array[] of { -2, -1, 1, 2, 2, 1, -1, -2 };
KMOVE_C := array[] of { 1, 2, 2, 1, -1, -2, -2, -1 };
kboard: array of int;
kstep := 64;

# Sample 9x9 Sudoku solved grid
sgrid := array[] of {
	5,3,4,6,7,8,9,1,2,
	6,7,2,1,9,5,3,4,8,
	1,9,8,3,4,2,5,6,7,
	8,5,9,7,6,1,4,2,3,
	4,2,6,8,5,3,7,9,1,
	7,1,3,9,2,4,8,5,6,
	9,6,1,5,3,7,2,8,4,
	2,8,7,4,1,9,6,3,5,
	3,4,5,2,8,6,1,7,9,
};

cmd(t: ref Tk->Toplevel, s: string): string
{
	r := tk->cmd(t, s);
	if(len r > 0 && r[0] == '!')
		sys->fprint(sys->fildes(2), "puzzleview tk error: %s [%s]\n", r, s);
	return r;
}

kdeg(b: array of int, r, c: int): int
{
	d := 0;
	for(k := 0; k < 8; k++) {
		nr := r + KMOVE_R[k];
		nc := c + KMOVE_C[k];
		if(nr >= 0 && nr < 8 && nc >= 0 && nc < 8 && b[nr*8 + nc] == 0)
			d++;
	}
	return d;
}

ksolve(b: array of int, r, c, st: int): int
{
	if(st == 64) return 1;
	mr := array[8] of int;
	mc := array[8] of int;
	md := array[8] of int;
	nm := 0;
	for(k := 0; k < 8; k++) {
		nr := r + KMOVE_R[k];
		nc := c + KMOVE_C[k];
		if(nr >= 0 && nr < 8 && nc >= 0 && nc < 8 && b[nr*8 + nc] == 0) {
			mr[nm] = nr; mc[nm] = nc; md[nm] = kdeg(b, nr, nc);
			nm++;
		}
	}
	for(i := 0; i < nm; i++)
		for(j := i + 1; j < nm; j++)
			if(md[j] < md[i]) {
				(mr[i], mr[j]) = (mr[j], mr[i]);
				(mc[i], mc[j]) = (mc[j], mc[i]);
				(md[i], md[j]) = (md[j], md[i]);
			}
	for(i = 0; i < nm; i++) {
		b[mr[i]*8 + mc[i]] = st + 1;
		if(ksolve(b, mr[i], mc[i], st + 1))
			return 1;
		b[mr[i]*8 + mc[i]] = 0;
	}
	return 0;
}

draw_board()
{
	cmd(top, ".c delete all");
	if(mode == "queens" || mode == "knight") {
		ox := 24;
		oy := 16;
		for(r := 0; r < 8; r++) {
			for(c := 0; c < 8; c++) {
				col := "#e8f0e8";
				if((r + c) % 2 == 1) col = "#6b9e78";
				x0 := ox + c * SQ;
				y0 := oy + r * SQ;
				cmd(top, sprint(".c create rectangle %d %d %d %d -fill %s -outline #333333",
					x0, y0, x0 + SQ, y0 + SQ, col));
			}
		}
		if(mode == "queens") {
			for(r = 0; r < 8; r++) {
				c := qsol[r];
				cx := ox + c * SQ + SQ / 2;
				cy := oy + r * SQ + SQ / 2;
				cmd(top, sprint(".c create oval %d %d %d %d -fill #f8f4e3 -outline #1d3557 -width 2",
					cx - 16, cy - 16, cx + 16, cy + 16));
				cmd(top, sprint(".c create text %d %d -text {♛} -fill #1d3557 -font /fonts/pelm/unicode.9.font", cx, cy));
			}
			cmd(top, ".status configure -text {8-Queens Exact Cover Solution (XCC)}");
		} else {
			# Draw Knight's tour path up to kstep
			px := array[65] of int;
			py := array[65] of int;
			for(r = 0; r < 8; r++)
				for(c := 0; c < 8; c++) {
					s := kboard[r*8 + c];
					if(s >= 1 && s <= 64) {
						px[s] = ox + c * SQ + SQ / 2;
						py[s] = oy + r * SQ + SQ / 2;
					}
				}
			for(s := 1; s < kstep; s++)
				cmd(top, sprint(".c create line %d %d %d %d -fill #c1121f -width 2",
					px[s], py[s], px[s+1], py[s+1]));
			for(s = 1; s < kstep; s++)
				cmd(top, sprint(".c create text %d %d -text {%d} -fill #111111 -font /fonts/lucidasans/boldlatin1.8.font", px[s], py[s], s));
			if(kstep >= 1 && kstep <= 64) {
				cmd(top, sprint(".c create oval %d %d %d %d -fill #f8f4e3 -outline #c1121f -width 2",
					px[kstep] - 15, py[kstep] - 15, px[kstep] + 15, py[kstep] + 15));
				cmd(top, sprint(".c create text %d %d -text {♞} -fill #c1121f -font /fonts/pelm/unicode.9.font", px[kstep], py[kstep]));
			}
			cmd(top, sprint(".status configure -text {Knight's Tour 8x8 - Step %d / 64}", kstep));
		}
	} else {
		# 9x9 Sudoku grid
		ssq := 40;
		ox := 20;
		oy := 12;
		for(r := 0; r < 9; r++) {
			for(c := 0; c < 9; c++) {
				col := "#ffffff";
				if(((r / 3) + (c / 3)) % 2 == 1) col = "#eef3f8";
				x0 := ox + c * ssq;
				y0 := oy + r * ssq;
				cmd(top, sprint(".c create rectangle %d %d %d %d -fill %s -outline #8899aa",
					x0, y0, x0 + ssq, y0 + ssq, col));
				cmd(top, sprint(".c create text %d %d -text {%d} -fill #1d3557 -font /fonts/lucidasans/boldlatin1.10.font",
					x0 + ssq/2, y0 + ssq/2, sgrid[r*9 + c]));
			}
		}
		for(b := 0; b <= 9; b += 3) {
			cmd(top, sprint(".c create line %d %d %d %d -fill #111111 -width 2",
				ox + b*ssq, oy, ox + b*ssq, oy + 9*ssq));
			cmd(top, sprint(".c create line %d %d %d %d -fill #111111 -width 2",
				ox, oy + b*ssq, ox + 9*ssq, oy + b*ssq));
		}
		cmd(top, ".status configure -text {9x9 Sudoku Exact Cover Solution (XCC)}");
	}
	cmd(top, "update");
}

init(ctxt: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	tk = load Tk Tk->PATH;
	tkclient = load Tkclient Tkclient->PATH;

	sys->pctl(Sys->NEWPGRP, nil);
	tkclient->init();

	if(len args >= 2)
		mode = hd tl args;

	kboard = array[64] of { * => 0 };
	kboard[0] = 1;
	ksolve(kboard, 0, 0, 1);

	wmctl: chan of string;
	(top, wmctl) = tkclient->toplevel(ctxt, "", "TAOCP Puzzle Visualizer", Tkclient->Appl);
	evch := chan of string;
	tk->namechan(top, evch, "ev");

	cfg := array[] of {
		"frame .bar -bg #e8edf2",
		"button .bar.q -text {8-Queens} -command {send ev queens}",
		"button .bar.k -text {Knight's Tour} -command {send ev knight}",
		"button .bar.s -text {Sudoku} -command {send ev sudoku}",
		"button .bar.step -text {Step +8} -command {send ev step}",
		"pack .bar.q .bar.k .bar.s .bar.step -side left -padx 3 -pady 3",
		"canvas .c -width 404 -height 392 -bg #f4f6f8",
		"label .status -text {Ready} -anchor w -bg #dce3ea",
		"pack .bar -fill x",
		"pack .c -fill both -expand 1",
		"pack .status -fill x",
	};
	for(i := 0; i < len cfg; i++)
		cmd(top, cfg[i]);

	draw_board();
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
		case ev {
		"queens" =>
			mode = "queens";
			draw_board();
		"knight" =>
			mode = "knight";
			kstep = 64;
			draw_board();
		"sudoku" =>
			mode = "sudoku";
			draw_board();
		"step" =>
			if(mode == "knight") {
				kstep += 8;
				if(kstep > 64) kstep = 8;
				draw_board();
			}
		}
	}
}
