implement Puzzles;

#
# puzzles — Combinatorial Problem Encoders generating TAOCP XCC (.dlx) files
# and solving Knight's Tour directly.
#
# Usage:
#   puzzles nqueens <N> [out.dlx]
#   puzzles sudoku [81-char-grid] [out.dlx]
#   puzzles pentomino [out.dlx]
#   puzzles repair [out.dlx]        # Repair Matching XCC (part distress -> repair options w/ colors)
#   puzzles knight [N]              # Warnsdorff + backtracking Knight's Tour on NxN board
#

include "sys.m";
	sys: Sys;
	print, sprint: import sys;
include "draw.m";
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;

Puzzles: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

open_out(path: string): ref Iobuf
{
	if(path == "" || path == "-")
		return bufio->fopen(sys->fildes(1), Bufio->OWRITE);
	b := bufio->create(path, Bufio->OWRITE, 8r666);
	if(b == nil) {
		sys->fprint(sys->fildes(2), "puzzles: cannot create %s: %r\n", path);
		raise "fail:create";
	}
	return b;
}

# 1. N-Queens XCC encoding: primary r0..r(N-1), c0..c(N-1); secondary diagonals a*, b*
encode_nqueens(n: int, outpath: string)
{
	bio := open_out(outpath);
	hdr := "";
	for(i := 0; i < n; i++) hdr += sprint("r%d ", i);
	for(i = 0; i < n; i++) hdr += sprint("c%d ", i);
	hdr += "|";
	for(i = 0; i < 2*n - 1; i++) hdr += sprint(" a%d", i);
	for(i = 0; i < 2*n - 1; i++) hdr += sprint(" b%d", i);
	bio.puts(hdr + "\n");

	for(r := 0; r < n; r++)
		for(c := 0; c < n; c++)
			bio.puts(sprint("r%d c%d a%d b%d\n", r, c, r + c, r - c + n - 1));
	bio.flush();
	if(outpath != "" && outpath != "-")
		bio.close();
}

# 2. 9x9 Sudoku exact cover encoding (324 items: pRC, rRD, cCD, bBD)
DEFAULT_SUDOKU: con
	"530070000600195000098000060800060003400803001700020006060000280000419005000080079";

encode_sudoku(grid: string, outpath: string)
{
	if(len grid < 81)
		grid = DEFAULT_SUDOKU;
	bio := open_out(outpath);
	hdr := "";
	for(r := 0; r < 9; r++)
		for(c := 0; c < 9; c++)
			hdr += sprint("p%d%d ", r, c);
	for(r = 0; r < 9; r++)
		for(d := 1; d <= 9; d++)
			hdr += sprint("r%d%d ", r, d);
	for(c = 0; c < 9; c++)
		for(d = 1; d <= 9; d++)
			hdr += sprint("c%d%d ", c, d);
	for(b := 0; b < 9; b++)
		for(d = 1; d <= 9; d++)
			hdr += sprint("b%d%d ", b, d);
	bio.puts(hdr + "\n");

	for(r = 0; r < 9; r++) {
		for(c := 0; c < 9; c++) {
			ch := grid[r*9 + c];
			b := (r / 3) * 3 + (c / 3);
			if(ch >= '1' && ch <= '9') {
				d := ch - '0';
				bio.puts(sprint("p%d%d r%d%d c%d%d b%d%d\n", r, c, r, d, c, d, b, d));
			} else {
				for(d := 1; d <= 9; d++)
					bio.puts(sprint("p%d%d r%d%d c%d%d b%d%d\n", r, c, r, d, c, d, b, d));
			}
		}
	}
	bio.flush();
	if(outpath != "" && outpath != "-")
		bio.close();
}

# 3. 6x10 Pentomino tiling exact cover encoding (12 pieces + 60 cells = 72 items)
encode_pentomino(outpath: string)
{
	# 12 free pentominoes as 5 (r, c) offsets
	names := array[] of { "F", "I", "L", "N", "P", "T", "U", "V", "W", "X", "Y", "Z" };
	shapes := array[] of {
		array[] of { (0,1),(0,2),(1,0),(1,1),(2,1) }, # F
		array[] of { (0,0),(0,1),(0,2),(0,3),(0,4) }, # I
		array[] of { (0,0),(1,0),(2,0),(3,0),(3,1) }, # L
		array[] of { (0,0),(1,0),(1,1),(2,1),(3,1) }, # N
		array[] of { (0,0),(0,1),(1,0),(1,1),(2,0) }, # P
		array[] of { (0,0),(0,1),(0,2),(1,1),(2,1) }, # T
		array[] of { (0,0),(0,2),(1,0),(1,1),(1,2) }, # U
		array[] of { (0,0),(1,0),(2,0),(2,1),(2,2) }, # V
		array[] of { (0,0),(1,0),(1,1),(2,1),(2,2) }, # W
		array[] of { (0,1),(1,0),(1,1),(1,2),(2,1) }, # X
		array[] of { (0,1),(1,0),(1,1),(2,1),(3,1) }, # Y
		array[] of { (0,0),(0,1),(1,1),(2,1),(2,2) }, # Z
	};

	R := 6;
	C := 10;
	bio := open_out(outpath);
	hdr := "";
	for(i := 0; i < len names; i++) hdr += names[i] + " ";
	for(r := 0; r < R; r++)
		for(c := 0; c < C; c++)
			hdr += sprint("g%d%d ", r, c);
	bio.puts(hdr + "\n");

	for(pi := 0; pi < len shapes; pi++) {
		base := shapes[pi];
		seen: list of string;
		# Generate all 8 symmetries (4 rotations x 2 reflections)
		for(flip := 0; flip < 2; flip++) {
			for(rot := 0; rot < 4; rot++) {
				pts := array[5] of (int, int);
				minr := 99;
				minc := 99;
				for(k := 0; k < 5; k++) {
					(pr, pc) := base[k];
					if(flip) pc = -pc;
					for(rr := 0; rr < rot; rr++)
						(pr, pc) = (pc, -pr);
					pts[k] = (pr, pc);
					if(pr < minr) minr = pr;
					if(pc < minc) minc = pc;
				}
				maxr := 0;
				maxc := 0;
				for(k = 0; k < 5; k++) {
					(pr, pc) := pts[k];
					pr -= minr;
					pc -= minc;
					pts[k] = (pr, pc);
					if(pr > maxr) maxr = pr;
					if(pc > maxc) maxc = pc;
				}
				# Sort pts to canonical signature
				for(a := 0; a < 5; a++)
					for(b := a + 1; b < 5; b++) {
						(r1, c1) := pts[a];
						(r2, c2) := pts[b];
						if(r2 < r1 || (r2 == r1 && c2 < c1)) {
							pts[a] = (r2, c2);
							pts[b] = (r1, c1);
						}
					}
				sig := "";
				for(k = 0; k < 5; k++) {
					(pr, pc) := pts[k];
					sig += sprint("%d,%d;", pr, pc);
				}
				dup := 0;
				for(sl := seen; sl != nil; sl = tl sl)
					if(hd sl == sig) { dup = 1; break; }
				if(dup) continue;
				seen = sig :: seen;

				# Break symmetry on 'X' piece to avoid 4x mirrored duplicates
				rmax := R - maxr;
				cmax := C - maxc;
				if(names[pi] == "X") {
					if(rmax > 2) rmax = 2;
					if(cmax > 4) cmax = 4;
				}
				for(r := 0; r < rmax; r++) {
					for(c := 0; c < cmax; c++) {
						line := names[pi];
						for(k = 0; k < 5; k++) {
							(pr, pc) := pts[k];
							line += sprint(" g%d%d", r + pr, c + pc);
						}
						bio.puts(line + "\n");
					}
				}
			}
		}
	}
	bio.flush();
	if(outpath != "" && outpath != "-")
		bio.close();
}

# 4. Repair Matching XCC Encoder (Exact Cover with Colors — Obsidian note [2346]):
# Primary items = component distresses that must each be repaired exactly once:
#   d_crack, d_corrosion, d_wear, d_seal, d_align
# Secondary colored items = shared repair bay / process / alloy compatibility constraints:
#   process:W (weld) / process:M (machine) / process:C (coat), bay:A / bay:B, alloy:T / alloy:S
# Two selected repairs sharing a secondary item must agree on its color (e.g. compatible process/alloy)!
encode_repair_matching(outpath: string)
{
	bio := open_out(outpath);
	bio.puts("d_crack d_corrosion d_wear d_seal d_align | process bay alloy\n");
	bio.puts("# Repair options: cover one or more distresses subject to compatible process/bay/alloy colors\n");
	bio.puts("d_crack d_wear process:W bay:A alloy:T\n");
	bio.puts("d_crack process:W bay:B alloy:S\n");
	bio.puts("d_corrosion d_wear process:C bay:A alloy:T\n");
	bio.puts("d_corrosion process:C bay:B alloy:S\n");
	bio.puts("d_corrosion d_seal process:W bay:A alloy:T\n");
	bio.puts("d_wear d_align process:M bay:A alloy:T\n");
	bio.puts("d_seal d_align process:W bay:A alloy:T\n");
	bio.puts("d_seal process:M bay:B alloy:S\n");
	bio.puts("d_align process:W bay:A alloy:T\n");
	bio.puts("d_align process:M bay:B alloy:S\n");
	bio.flush();
	if(outpath != "" && outpath != "-")
		bio.close();
}

# 5. Knight's Tour (Warnsdorff heuristic + backtracking) on NxN board
KMOVE_R := array[] of { -2, -1, 1, 2, 2, 1, -1, -2 };
KMOVE_C := array[] of { 1, 2, 2, 1, -1, -2, -2, -1 };

kdeg(board: array of int, n, r, c: int): int
{
	d := 0;
	for(k := 0; k < 8; k++) {
		nr := r + KMOVE_R[k];
		nc := c + KMOVE_C[k];
		if(nr >= 0 && nr < n && nc >= 0 && nc < n && board[nr*n + nc] == 0)
			d++;
	}
	return d;
}

ksolve(board: array of int, n, r, c, step: int): int
{
	if(step == n * n)
		return 1;
	# Collect valid moves and sort by Warnsdorff degree
	mr := array[8] of int;
	mc := array[8] of int;
	md := array[8] of int;
	nm := 0;
	for(k := 0; k < 8; k++) {
		nr := r + KMOVE_R[k];
		nc := c + KMOVE_C[k];
		if(nr >= 0 && nr < n && nc >= 0 && nc < n && board[nr*n + nc] == 0) {
			mr[nm] = nr;
			mc[nm] = nc;
			md[nm] = kdeg(board, n, nr, nc);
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
		nr := mr[i];
		nc := mc[i];
		board[nr*n + nc] = step + 1;
		if(ksolve(board, n, nr, nc, step + 1))
			return 1;
		board[nr*n + nc] = 0;
	}
	return 0;
}

solve_knight(n: int)
{
	board := array[n * n] of { * => 0 };
	board[0] = 1;
	if(!ksolve(board, n, 0, 0, 1)) {
		print("knight: no tour found for %dx%d\n", n, n);
		return;
	}
	print("Knight's Tour (%dx%d):\n", n, n);
	for(r := 0; r < n; r++) {
		for(c := 0; c < n; c++)
			print("%3d ", board[r*n + c]);
		print("\n");
	}
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;

	if(len args < 2) {
		sys->fprint(sys->fildes(2),
			"usage: puzzles nqueens <N> [out.dlx] | sudoku [grid81] [out.dlx] | pentomino [out.dlx] | repair [out.dlx] | knight [N]\n");
		raise "fail:usage";
	}
	sub := hd tl args;
	rest := tl tl args;

	case sub {
	"nqueens" =>
		n := 8;
		out := "";
		if(rest != nil) {
			n = int hd rest;
			if(tl rest != nil) out = hd tl rest;
		}
		encode_nqueens(n, out);
	"sudoku" =>
		grid := DEFAULT_SUDOKU;
		out := "";
		if(rest != nil) {
			if(len hd rest == 81) {
				grid = hd rest;
				if(tl rest != nil) out = hd tl rest;
			} else {
				out = hd rest;
			}
		}
		encode_sudoku(grid, out);
	"pentomino" =>
		out := "";
		if(rest != nil) out = hd rest;
		encode_pentomino(out);
	"repair" =>
		out := "";
		if(rest != nil) out = hd rest;
		encode_repair_matching(out);
	"knight" =>
		n := 8;
		if(rest != nil) n = int hd rest;
		solve_knight(n);
	* =>
		sys->fprint(sys->fildes(2), "puzzles: unknown problem %q\n", sub);
		raise "fail:usage";
	}
}
