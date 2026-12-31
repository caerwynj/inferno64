implement Board;

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Image, Point, Rect, Font: import draw;
include "tk.m";
include "wmclient.m";
	wmclient: Wmclient;
	Window: import wmclient;

Board: module
{
	init:	fn(nil: ref Draw->Context, nil: list of string);
};

display: ref Display;
piecefont: ref Font;
light, dark, border: ref Image;

ZP := Point(0, 0);

SQ: con 40;			# square size in pixels
N:  con 8;			# squares per side
BOARD: con N * SQ;

# initial chess position; row 0 is top of window (black back rank).
pieces := array[] of {
	array[] of {"♜", "♞", "♝", "♛", "♚", "♝", "♞", "♜"},
	array[] of {"♟", "♟", "♟", "♟", "♟", "♟", "♟", "♟"},
	array[] of {"",  "",  "",  "",  "",  "",  "",  ""},
	array[] of {"",  "",  "",  "",  "",  "",  "",  ""},
	array[] of {"",  "",  "",  "",  "",  "",  "",  ""},
	array[] of {"",  "",  "",  "",  "",  "",  "",  ""},
	array[] of {"♙", "♙", "♙", "♙", "♙", "♙", "♙", "♙"},
	array[] of {"♖", "♘", "♗", "♕", "♔", "♗", "♘", "♖"},
};

init(ctxt: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	wmclient = load Wmclient Wmclient->PATH;

	sys->pctl(Sys->NEWPGRP, nil);
	wmclient->init();
	if(ctxt == nil)
		ctxt = wmclient->makedrawcontext();

	w := wmclient->window(ctxt, "chess", Wmclient->Appl);
	display = w.display;

	piecefont = Font.open(display, "/fonts/lucidasans/unicode.9x24.font");
	if(piecefont == nil)
		piecefont = Font.open(display, "*default*");

	light  = display.color(Draw->Palebluegreen);
	dark   = display.color(Draw->Medgreen);
	border = display.color(Draw->Black);

	w.reshape(Rect((0, 0), (BOARD, BOARD)));
	w.onscreen("place");
	w.startinput("ptr" :: "kbd" :: nil);

	drawboard(w.image);

	for(;;) alt{
	ctl := <-w.ctl or
	ctl  = <-w.ctxt.ctl =>
		w.wmctl(ctl);
		if(ctl != nil && ctl[0] == '!')
			drawboard(w.image);
	p := <-w.ctxt.ptr =>
		w.pointer(*p);
	c := <-w.ctxt.kbd =>
		if(c == 'q' || c == 16r1b)	# q or Esc
			return;
	}
}

drawboard(screen: ref Image)
{
	if(screen == nil)
		return;

	r := screen.r;
	origin := r.min;

	for(i := 0; i < N; i++){
		for(j := 0; j < N; j++){
			sq := Rect(
				Point(origin.x + i*SQ,     origin.y + j*SQ),
				Point(origin.x + (i+1)*SQ, origin.y + (j+1)*SQ));
			col := light;
			if((i + j) % 2 == 1)
				col = dark;
			screen.draw(sq, col, nil, ZP);

			p := pieces[j][i];
			if(p != ""){
				tw := piecefont.width(p);
				th := piecefont.height;
				pt := Point(
					sq.min.x + (SQ - tw)/2,
					sq.min.y + (SQ - th)/2);
				screen.text(pt, border, ZP, piecefont, p);
			}
		}
	}
	screen.flush(Draw->Flushnow);
}
