# Adapted from Inferno /appl/wm/sweeper.b
# for HouseBoy (220x176 landscape LCD, D-pad cursor + A=Dig, B=Flag, Start=New, Select=Exit).
implement Sweeper;

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Image, Font, Point, Rect: import draw;
include "keyboard.m";
	Up, Down, Left, Right, Esc: import Keyboard;
include "rand.m";
	rand: Rand;
include "daytime.m";
	daytime: Daytime;
include "hbgame.m";

Sweeper: module
{
	init:	fn(ctxt: ref Draw->Context, argv: list of string);
	run:	fn(d: ref Draw->Display, f: ref Draw->Font, pal: array of ref Draw->Image, keyc: chan of int);
};

SZB: con 10;		# 10x10 board
CELL: con 15;		# 10*15 = 150x150 px
BX: con 6;
BY: con 21;
HUDX: con 162;
NMINES: con 15;

UNOPEN, OPEN, FLAGGED: con iota;

Cell: adt {
	mine:	int;
	state:	int;
	adj:	int;
};

C_BG, C_HDR, C_TEXT, C_HI, C_DIM, C_CLOSED, C_LIGHT, C_DARK, C_OPEN, C_CUR, C_FLAG, C_MINE, C_WIN: con iota;
C_N1, C_N2, C_N3, C_N4: con 13 + iota;

disp: ref Display;
img: ref Image;
font: ref Font;
cols: array of ref Image;

board: array of array of Cell;
cx, cy: int;
opened, flagged, mines, placed, finished, won: int;

init(ctxt: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	if(draw == nil){
		sys->fprint(sys->fildes(2), "sweeper: cannot load Draw: %r\n");
		return;
	}
	d: ref Display;
	if(ctxt != nil && ctxt.display != nil)
		d = ctxt.display;
	else {
		d = Display.allocate(nil);
		if(d == nil)
			d = Display.allocate("/mnt/term/dev");
	}
	if(d == nil){
		sys->fprint(sys->fildes(2), "sweeper: Display.allocate failed: %r\n");
		return;
	}
	f := Font.open(d, "*default*");
	if(f == nil){
		sys->fprint(sys->fildes(2), "sweeper: Font.open failed: %r\n");
		return;
	}
	kfd := openkbd();
	if(kfd == nil)
		return;
	keyc := chan of int;
	kpidc := chan of int;
	spawn kbdreader(kfd, keyc, kpidc);
	kbdpid := <-kpidc;

	run(d, f, nil, keyc);

	killpid(kbdpid);
}

run(d: ref Draw->Display, f: ref Draw->Font, pal: array of ref Draw->Image, keyc: chan of int)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	rand = load Rand Rand->PATH;
	daytime = load Daytime Daytime->PATH;

	if(d == nil || f == nil || draw == nil || rand == nil){
		sys->fprint(sys->fildes(2), "sweeper: cannot load Draw/Rand: %r\n");
		return;
	}

	if(daytime != nil)
		rand->init(daytime->now() ^ sys->millisec());
	else
		rand->init(sys->millisec());

	disp = d;
	font = f;
	img = disp.image;
	img.flush(Draw->Flushoff);
	initcolors(pal);

	newgame();

	for(;;){
		ch := <-keyc;
		if(ch < 0 || ch == '\t' || ch == 'q' || ch == Esc)
			break;

		case ch {
		Up or 'w' or 'k' =>
			movecursor(cx, (cy + SZB - 1) % SZB);
		Down or 's' or 'j' =>
			movecursor(cx, (cy + 1) % SZB);
		Left or 'h' =>
			movecursor((cx + SZB - 1) % SZB, cy);
		Right or 'l' =>
			movecursor((cx + 1) % SZB, cy);
		'a' or ' ' =>
			if(finished)
				newgame();
			else
				dig(cx, cy);
		'b' or 'f' =>
			if(!finished)
				toggleflag(cx, cy);
		'\n' or '\r' =>
			newgame();
		}
	}

	img.flush(Draw->Flushon);
	cols = nil;
	font = nil;
	img = nil;
	disp = nil;
}

initcolors(pal: array of ref Image)
{
	cols = array[17] of ref Image;
	if(pal != nil){
		cols[C_BG]     = pal[Hbgame->P_DARKBG];
		cols[C_HDR]    = pal[Hbgame->P_NAVY];
		cols[C_TEXT]   = pal[Hbgame->P_WHITE];
		cols[C_HI]     = pal[Hbgame->P_YELLOW];
		cols[C_DIM]    = pal[Hbgame->P_SILVER];
		cols[C_CLOSED] = pal[Hbgame->P_SILVER];
		cols[C_LIGHT]  = pal[Hbgame->P_WHITE];
		cols[C_DARK]   = pal[Hbgame->P_STEEL];
		cols[C_OPEN]   = pal[Hbgame->P_SLATE];
		cols[C_CUR]    = pal[Hbgame->P_CYAN];
		cols[C_FLAG]   = pal[Hbgame->P_ORANGE];
		cols[C_MINE]   = pal[Hbgame->P_RED];
		cols[C_WIN]    = pal[Hbgame->P_LIME];

		cols[C_N1]     = pal[Hbgame->P_SKY];
		cols[C_N2]     = pal[Hbgame->P_GREEN];
		cols[C_N3]     = pal[Hbgame->P_RED];
		cols[C_N4]     = pal[Hbgame->P_VIOLET];
		return;
	}
	r := Rect((0, 0), (1, 1));
	ch := disp.image.chans;
	cols[C_BG]     = disp.newimage(r, ch, 1, int 16r101820FF);
	cols[C_HDR]    = disp.newimage(r, ch, 1, int 16r183048FF);
	cols[C_TEXT]   = disp.newimage(r, ch, 1, int 16rE8F4F8FF);
	cols[C_HI]     = disp.newimage(r, ch, 1, int 16rFFD166FF);
	cols[C_DIM]    = disp.newimage(r, ch, 1, int 16r88A8B8FF);
	cols[C_CLOSED] = disp.newimage(r, ch, 1, int 16rA8B4C0FF);
	cols[C_LIGHT]  = disp.newimage(r, ch, 1, int 16rE0E8F0FF);
	cols[C_DARK]   = disp.newimage(r, ch, 1, int 16r506070FF);
	cols[C_OPEN]   = disp.newimage(r, ch, 1, int 16r24303CFF);
	cols[C_CUR]    = disp.newimage(r, ch, 1, int 16r00FFCCFF);
	cols[C_FLAG]   = disp.newimage(r, ch, 1, int 16rFF9922FF);
	cols[C_MINE]   = disp.newimage(r, ch, 1, int 16rFF3333FF);
	cols[C_WIN]    = disp.newimage(r, ch, 1, int 16r33EE77FF);

	cols[C_N1]     = disp.newimage(r, ch, 1, int 16r55BBFFFF);
	cols[C_N2]     = disp.newimage(r, ch, 1, int 16r44EE66FF);
	cols[C_N3]     = disp.newimage(r, ch, 1, int 16rFF5555FF);
	cols[C_N4]     = disp.newimage(r, ch, 1, int 16rEE77FFFF);
}

newgame()
{
	board = array[SZB] of array of Cell;
	for(y := 0; y < SZB; y++){
		board[y] = array[SZB] of Cell;
		for(x := 0; x < SZB; x++)
			board[y][x] = Cell(0, UNOPEN, 0);
	}
	cx = SZB / 2;
	cy = SZB / 2;
	opened = 0;
	flagged = 0;
	mines = NMINES;
	placed = 0;
	finished = 0;
	won = 0;

	img.draw(img.r, cols[C_BG], nil, (0, 0));
	drawhdr();
	drawside();
	for(y = 0; y < SZB; y++)
		for(x := 0; x < SZB; x++)
			drawcell(x, y);
	disp.image.flush(Draw->Flushnow);
}

placemines(safex, safey: int)
{
	n := 0;
	while(n < NMINES){
		x := rand->rand(SZB);
		y := rand->rand(SZB);
		if(x == safex && y == safey)
			continue;
		if(board[y][x].mine)
			continue;
		board[y][x].mine = 1;
		n++;
	}
	for(y := 0; y < SZB; y++){
		for(x := 0; x < SZB; x++){
			c := 0;
			for(dy := -1; dy <= 1; dy++){
				for(dx := -1; dx <= 1; dx++){
					nx := x + dx;
					ny := y + dy;
					if(nx >= 0 && nx < SZB && ny >= 0 && ny < SZB && board[ny][nx].mine)
						c++;
				}
			}
			board[y][x].adj = c;
		}
	}
	placed = 1;
}

drawhdr()
{
	img.draw(Rect((0, 0), (220, 18)), cols[C_HDR], nil, (0, 0));
	rem := mines - flagged;
	img.text((6, 2), cols[C_TEXT], (0, 0), font, sys->sprint("SWEEPER Mines:%d Open:%d", rem, opened));
}

drawside()
{
	img.draw(Rect((HUDX, 21), (219, 175)), cols[C_BG], nil, (0, 0));
	if(finished){
		if(won)
			img.text((HUDX, 28), cols[C_WIN], (0, 0), font, "WIN!");
		else
			img.text((HUDX, 28), cols[C_MINE], (0, 0), font, "BOOM!");
		img.text((HUDX, 46), cols[C_HI], (0, 0), font, "A/St:");
		img.text((HUDX, 60), cols[C_HI], (0, 0), font, "Again");
	} else {
		img.text((HUDX, 28), cols[C_HI], (0, 0), font, "PLAY");
	}
	img.text((HUDX, 92), cols[C_DIM], (0, 0), font, "A:Dig");
	img.text((HUDX, 108), cols[C_DIM], (0, 0), font, "B:Flag");
	img.text((HUDX, 124), cols[C_DIM], (0, 0), font, "St:New");
	img.text((HUDX, 140), cols[C_DIM], (0, 0), font, "Sel:Ex");
}

drawcell(x, y: int)
{
	px := BX + x * CELL;
	py := BY + y * CELL;
	r := Rect((px, py), (px + CELL, py + CELL));
	c := board[y][x];

	if(c.state == UNOPEN){
		img.draw(r, cols[C_DARK], nil, (0, 0));
		img.draw(Rect((px, py), (px+CELL-1, py+CELL-1)), cols[C_LIGHT], nil, (0, 0));
		img.draw(Rect((px+1, py+1), (px+CELL-1, py+CELL-1)), cols[C_CLOSED], nil, (0, 0));
	} else if(c.state == FLAGGED){
		img.draw(r, cols[C_DARK], nil, (0, 0));
		img.draw(Rect((px, py), (px+CELL-1, py+CELL-1)), cols[C_FLAG], nil, (0, 0));
		img.text((px+4, py+1), cols[C_BG], (0, 0), font, "F");
	} else {
		if(c.mine){
			img.draw(r, cols[C_MINE], nil, (0, 0));
			img.text((px+3, py+1), cols[C_TEXT], (0, 0), font, "*");
		} else {
			img.draw(r, cols[C_BG], nil, (0, 0));
			img.draw(Rect((px, py), (px+CELL-1, py+CELL-1)), cols[C_OPEN], nil, (0, 0));
			if(c.adj > 0){
				ci := C_N4;
				case c.adj {
				1 => ci = C_N1;
				2 => ci = C_N2;
				3 => ci = C_N3;
				}
				img.text((px+4, py+1), cols[ci], (0, 0), font, string c.adj);
			}
		}
	}

	# Highlight cursor cell
	if(x == cx && y == cy){
		img.draw(Rect((px, py), (px+CELL, py+2)), cols[C_CUR], nil, (0, 0));
		img.draw(Rect((px, py+CELL-2), (px+CELL, py+CELL)), cols[C_CUR], nil, (0, 0));
		img.draw(Rect((px, py), (px+2, py+CELL)), cols[C_CUR], nil, (0, 0));
		img.draw(Rect((px+CELL-2, py), (px+CELL, py+CELL)), cols[C_CUR], nil, (0, 0));
	}
}

movecursor(nx, ny: int)
{
	ox := cx;
	oy := cy;
	cx = nx;
	cy = ny;
	drawcell(ox, oy);
	drawcell(cx, cy);
	disp.image.flush(Draw->Flushnow);
}

toggleflag(x, y: int)
{
	if(board[y][x].state == OPEN)
		return;
	if(board[y][x].state == UNOPEN){
		board[y][x].state = FLAGGED;
		flagged++;
	} else {
		board[y][x].state = UNOPEN;
		flagged--;
	}
	drawcell(x, y);
	drawhdr();
	disp.image.flush(Draw->Flushnow);
}

dig(x, y: int)
{
	if(board[y][x].state != UNOPEN)
		return;
	if(!placed)
		placemines(x, y);

	if(board[y][x].mine){
		finished = 1;
		won = 0;
		revealmines();
		drawhdr();
		drawside();
		disp.image.flush(Draw->Flushnow);
		return;
	}

	flood(x, y);
	if(opened + mines >= SZB * SZB){
		finished = 1;
		won = 1;
		revealmines();
		drawside();
	}
	drawhdr();
	disp.image.flush(Draw->Flushnow);
}

flood(x, y: int)
{
	if(x < 0 || x >= SZB || y < 0 || y >= SZB)
		return;
	if(board[y][x].state != UNOPEN || board[y][x].mine)
		return;
	board[y][x].state = OPEN;
	opened++;
	drawcell(x, y);
	if(board[y][x].adj == 0){
		for(dy := -1; dy <= 1; dy++)
			for(dx := -1; dx <= 1; dx++)
				if(dx != 0 || dy != 0)
					flood(x + dx, y + dy);
	}
}

revealmines()
{
	for(y := 0; y < SZB; y++){
		for(x := 0; x < SZB; x++){
			if(board[y][x].mine){
				board[y][x].state = OPEN;
				drawcell(x, y);
			}
		}
	}
}

openkbd(): ref Sys->FD
{
	fd := sys->open("/dev/keyboard", Sys->OREAD);
	if(fd == nil)
		fd = sys->open("/mnt/term/dev/keyboard", Sys->OREAD);
	if(fd == nil)
		fd = sys->open("/dev/cons", Sys->OREAD);
	return fd;
}

kbdreader(fd: ref Sys->FD, keyc, pidc: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	buf := array[32] of byte;
	i := 0;
	for(;;){
		n := sys->read(fd, buf[i:], len buf - i);
		if(n <= 0){
			keyc <-= -1;
			return;
		}
		i += n;
		while(i > 0 && (nutf := sys->utfbytes(buf, i)) > 0){
			s := string buf[0:nutf];
			keyc <-= int s[0];
			buf[0:] = buf[nutf:i];
			i -= nutf;
		}
	}
}

killpid(pid: int)
{
	if(pid <= 0)
		return;
	fd := sys->open(sys->sprint("/prog/%d/ctl", pid), Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "kill");
}
