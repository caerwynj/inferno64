implement FreeCell;

#
# wm/freecell — Classic FreeCell Solitaire (Microsoft Deal #1..32000).
#
# Click a source card (free cell or cascade bottom) then click a destination
# (free cell, foundation, or cascade). Auto-safe foundation moves optional.
#

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "draw.m";
	draw: Draw;
include "tk.m";
	tk: Tk;
	Toplevel: import tk;
include "tkclient.m";
	tkclient: Tkclient;

FreeCell: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

SUITS := array[] of { "C", "D", "H", "S" };
RANKS := array[] of { "", "A", "2", "3", "4", "5", "6", "7", "8", "9", "10", "J", "Q", "K" };

# Card encoding: suit (0..3: C,D,H,S) + 4*(rank-1) where rank=1..13; -1 = empty
freecells: array of int;	# 4
foundations: array of int;	# 4 (stores top rank 0..13 per suit)
cascades: array of array of int;
clen: array of int;

dealnum := 1;
moves := 0;
selkind := -1;	# 0=free, 1=cascade
selidx := -1;

tkcfg := array[] of {
	"frame .top -bd 1 -relief raised",
	"label .top.dl -text {Deal #:}",
	"entry .top.de -width 6w",
	".top.de insert 0 1",
	"bind .top.de <Key-\n> {send cmd deal}",
	"button .top.go -text {Deal} -command {send cmd deal}",
	"button .top.nxt -text {Next Deal} -command {send cmd next}",
	"button .top.auto -text {Auto Foundation} -command {send cmd auto}",
	"pack .top.dl .top.de .top.go .top.nxt .top.auto -side left -padx 2 -pady 2",

	"canvas .c -width 580 -height 420 -bg #1b5e20",
	"label .st -text {FreeCell Deal #1 — Click a card, then click destination} -anchor w -bd 1 -relief sunken",

	"pack .top -fill x",
	"pack .c -fill both -expand 1",
	"pack .st -fill x",
};

init(ctxt: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	tk = load Tk Tk->PATH;
	tkclient = load Tkclient Tkclient->PATH;

	sys->pctl(Sys->NEWPGRP, nil);
	tkclient->init();

	(top, wmchan) := tkclient->toplevel(ctxt, "", "FreeCell", Tkclient->Appl);
	cmdch := chan of string;
	tk->namechan(top, cmdch, "cmd");
	for(i := 0; i < len tkcfg; i++)
		tk->cmd(top, tkcfg[i]);
	tk->cmd(top, "bind .c <ButtonRelease-1> {send cmd click %x %y}");

	tkclient->onscreen(top, nil);
	tkclient->startinput(top, "kbd" :: "ptr" :: nil);

	start_deal(top, 1);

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
		"deal" =>
			d := int tk->cmd(top, ".top.de get");
			if(d < 1) d = 1;
			start_deal(top, d);
		"next" =>
			dealnum++;
			tk->cmd(top, ".top.de delete 0 end; .top.de insert 0 " + string dealnum);
			start_deal(top, dealnum);
		"auto" =>
			auto_foundations(top);
		"click" =>
			if(len flds >= 3) {
				x := int hd tl flds;
				y := int hd tl tl flds;
				handle_click(top, x, y);
			}
		}
	}
}

card_suit(c: int): int { return c & 3; }
card_rank(c: int): int { return (c >> 2) + 1; }
card_red(c: int): int { s := c & 3; return s == 1 || s == 2; }
card_str(c: int): string { return RANKS[card_rank(c)] + SUITS[card_suit(c)]; }

# Standard Microsoft FreeCell LCG deal
start_deal(top: ref Toplevel, seed: int)
{
	dealnum = seed;
	moves = 0;
	selkind = -1;
	selidx = -1;
	freecells = array[4] of { * => -1 };
	foundations = array[4] of { * => 0 };
	cascades = array[8] of array of int;
	clen = array[8] of { * => 0 };
	for(i := 0; i < 8; i++)
		cascades[i] = array[32] of { * => -1 };

	deck := array[52] of int;
	for(i = 0; i < 52; i++) deck[i] = i;

	state := seed;
	wleft := 52;
	col := 0;
	while(wleft > 0) {
		state = (state * 214013 + 2531011) & 16r7fffffff;
		r := (state >> 16) % wleft;
		card := deck[r];
		wleft--;
		deck[r] = deck[wleft];
		cascades[col][clen[col]++] = card;
		col = (col + 1) & 7;
	}
	redraw(top, sprint("FreeCell Deal #%d — Click card to select, then destination", dealnum));
}

handle_click(top: ref Toplevel, x, y: int)
{
	# Top row: y in [10..78] -> 0..3 freecells, 4..7 foundations
	if(y >= 10 && y <= 82) {
		slot := (x - 16) / 68;
		if(slot < 0 || slot > 7) return;
		if(slot < 4) {
			# Free cell
			if(selkind < 0) {
				if(freecells[slot] >= 0) {
					selkind = 0; selidx = slot;
					redraw(top, "Selected free cell: " + card_str(freecells[slot]));
				}
			} else {
				if(selkind == 0 && selidx == slot) {
					selkind = -1; redraw(top, "Selection cleared"); return;
				}
				if(freecells[slot] < 0) {
					card := pop_selected();
					freecells[slot] = card;
					moves++;
					selkind = -1;
					redraw(top, sprint("Moved %s to free cell (%d moves)", card_str(card), moves));
				} else {
					selkind = -1;
					redraw(top, "Free cell is occupied");
				}
			}
		} else {
			# Foundation
			fsuit := slot - 4;
			if(selkind >= 0) {
				card := peek_selected();
				if(card >= 0 && card_suit(card) == fsuit && card_rank(card) == foundations[fsuit] + 1) {
					pop_selected();
					foundations[fsuit]++;
					moves++;
					selkind = -1;
					check_win(top, card);
				} else {
					selkind = -1;
					redraw(top, "Cannot move to that foundation");
				}
			}
		}
		return;
	}

	# Cascade row: y >= 96
	if(y >= 96) {
		col := (x - 16) / 68;
		if(col < 0 || col > 7) return;
		if(selkind < 0) {
			if(clen[col] > 0) {
				selkind = 1; selidx = col;
				card := cascades[col][clen[col]-1];
				redraw(top, "Selected " + card_str(card) + " — click destination");
			}
		} else {
			if(selkind == 1 && selidx == col) {
				# Double-click on same column tries foundation!
				card := peek_selected();
				if(card >= 0 && card_rank(card) == foundations[card_suit(card)] + 1) {
					pop_selected();
					foundations[card_suit(card)]++;
					moves++;
					selkind = -1;
					check_win(top, card);
					return;
				}
				selkind = -1;
				redraw(top, "Selection cleared");
				return;
			}
			card := peek_selected();
			if(card < 0) { selkind = -1; return; }
			ok := 0;
			if(clen[col] == 0) {
				ok = 1;
			} else {
				topc := cascades[col][clen[col]-1];
				if(card_red(card) != card_red(topc) && card_rank(card) == card_rank(topc) - 1)
					ok = 1;
			}
			if(ok) {
				pop_selected();
				cascades[col][clen[col]++] = card;
				moves++;
				selkind = -1;
				redraw(top, sprint("Moved %s to column %d (%d moves)", card_str(card), col+1, moves));
			} else {
				selkind = -1;
				redraw(top, "Illegal move (need alternating color, descending rank)");
			}
		}
	}
}

peek_selected(): int
{
	if(selkind == 0 && selidx >= 0) return freecells[selidx];
	if(selkind == 1 && selidx >= 0 && clen[selidx] > 0) return cascades[selidx][clen[selidx]-1];
	return -1;
}

pop_selected(): int
{
	if(selkind == 0) {
		c := freecells[selidx];
		freecells[selidx] = -1;
		return c;
	}
	clen[selidx]--;
	return cascades[selidx][clen[selidx]];
}

auto_foundations(top: ref Toplevel)
{
	moved := 0;
	progress := 1;
	while(progress) {
		progress = 0;
		for(i := 0; i < 4; i++) {
			c := freecells[i];
			if(c >= 0 && card_rank(c) == foundations[card_suit(c)] + 1) {
				freecells[i] = -1;
				foundations[card_suit(c)]++;
				moves++; moved++; progress = 1;
			}
		}
		for(col := 0; col < 8; col++) {
			if(clen[col] > 0) {
				c := cascades[col][clen[col]-1];
				if(card_rank(c) == foundations[card_suit(c)] + 1) {
					clen[col]--;
					foundations[card_suit(c)]++;
					moves++; moved++; progress = 1;
				}
			}
		}
	}
	selkind = -1;
	check_win(top, -1);
}

check_win(top: ref Toplevel, lastc: int)
{
	tot := foundations[0] + foundations[1] + foundations[2] + foundations[3];
	if(tot == 52)
		redraw(top, sprint("YOU WON Deal #%d in %d moves!", dealnum, moves));
	else if(lastc >= 0)
		redraw(top, sprint("Foundation %s (%d/52, %d moves)", card_str(lastc), tot, moves));
	else
		redraw(top, sprint("Auto-moved to foundation (%d/52, %d moves)", tot, moves));
}

draw_card(top: ref Toplevel, x, y, card, selected: int)
{
	outline := "#222222";
	width := 1;
	if(selected) { outline = "#ffd600"; width = 3; }
	tk->cmd(top, sprint(".c create rectangle %d %d %d %d -fill #ffffff -outline %s -width %d",
		x, y, x+58, y+68, outline, width));
	fg := "#111111";
	if(card_red(card)) fg = "#cc1122";
	lbl := card_str(card);
	tk->cmd(top, sprint(".c create text %d %d -text %s -fill %s -anchor nw",
		x+5, y+4, tk->quote(lbl), fg));
	tk->cmd(top, sprint(".c create text %d %d -text %s -fill %s -anchor center",
		x+29, y+38, tk->quote(lbl), fg));
}

redraw(top: ref Toplevel, status: string)
{
	tk->cmd(top, ".c delete all");
	# Free cells (0..3)
	for(i := 0; i < 4; i++) {
		x := 16 + i * 68;
		if(freecells[i] >= 0)
			draw_card(top, x, 12, freecells[i], selkind == 0 && selidx == i);
		else {
			tk->cmd(top, sprint(".c create rectangle %d 12 %d 80 -fill #144a18 -outline #66aa66", x, x+58));
			tk->cmd(top, sprint(".c create text %d 46 -text FREE -fill #88cc88", x+29));
		}
	}
	# Foundations (4..7)
	for(i = 0; i < 4; i++) {
		x := 16 + (i + 4) * 68;
		if(foundations[i] > 0) {
			c := ((foundations[i] - 1) << 2) | i;
			draw_card(top, x, 12, c, 0);
		} else {
			tk->cmd(top, sprint(".c create rectangle %d 12 %d 80 -fill #144a18 -outline #aadd88", x, x+58));
			tk->cmd(top, sprint(".c create text %d 46 -text %s -fill #cceecc", x+29, SUITS[i]));
		}
	}
	# Cascades (0..7)
	for(col := 0; col < 8; col++) {
		x := 16 + col * 68;
		if(clen[col] == 0) {
			tk->cmd(top, sprint(".c create rectangle %d 98 %d 166 -fill #144a18 -outline #448844", x, x+58));
			continue;
		}
		for(r := 0; r < clen[col]; r++) {
			y := 98 + r * 22;
			is_sel := (selkind == 1 && selidx == col && r == clen[col] - 1);
			draw_card(top, x, y, cascades[col][r], is_sel);
		}
	}
	tk->cmd(top, ".st configure -text " + tk->quote(status) + "; update");
}
