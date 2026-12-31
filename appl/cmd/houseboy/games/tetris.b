# Adapted from Inferno /appl/wm/tetris.b (Copyright © 1999 Roger Peppe)
# for HouseBoy (220x176 landscape LCD, D-pad + A/B/Start/Select).
implement Tetris;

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

Tetris: module
{
	init:	fn(ctxt: ref Draw->Context, argv: list of string);
	run:	fn(d: ref Draw->Display, f: ref Draw->Font, pal: array of ref Draw->Image, keyc: chan of int);
};

BOARDW: con 10;
BOARDH: con 20;
CELL: con 8;		# 10*8 = 80 wide, 20*8 = 160 tall
BX: con 10;
BY: con 8;

HUDX: con 102;
NEXTX: con 112;
NEXTY: con 38;

Piece: adt {
	shape:	int;
	rot:	int;
};

Shape: adt {
	coords:	array of array of Point;
	col:	int;
	score:	array of int;
};

C_BG, C_WELL, C_BORDER, C_PANEL, C_TEXT, C_HI, C_DIM, C_GRID: con iota;
C_RED, C_ORANGE, C_YELLOW, C_GREEN, C_BLUE, C_CYAN, C_VIOLET, C_WHITE: con 8 + iota;

delays := array[] of { 360, 290, 230, 180, 135, 100, 75 };

shapes := array[] of {
	Shape(	# I
		array[] of {
			array[] of { Point(0,1), Point(1,1), Point(2,1), Point(3,1) },
			array[] of { Point(1,0), Point(1,1), Point(1,2), Point(1,3) },
		},
		C_RED, array[] of { 5, 8 }
	),
	Shape(	# O
		array[] of {
			array[] of { Point(0,0), Point(0,1), Point(1,0), Point(1,1) },
		},
		C_ORANGE, array[] of { 6 }
	),
	Shape(	# T
		array[] of {
			array[] of { Point(1,0), Point(0,1), Point(1,1), Point(2,1) },
			array[] of { Point(1,0), Point(1,1), Point(2,1), Point(1,2) },
			array[] of { Point(0,1), Point(1,1), Point(2,1), Point(1,2) },
			array[] of { Point(1,0), Point(0,1), Point(1,1), Point(1,2) },
		},
		C_YELLOW, array[] of { 5, 5, 6, 5 }
	),
	Shape(	# Z
		array[] of {
			array[] of { Point(0,0), Point(1,0), Point(1,1), Point(2,1) },
			array[] of { Point(1,0), Point(0,1), Point(1,1), Point(0,2) },
		},
		C_GREEN, array[] of { 6, 7 }
	),
	Shape(	# S
		array[] of {
			array[] of { Point(1,0), Point(2,0), Point(0,1), Point(1,1) },
			array[] of { Point(0,0), Point(0,1), Point(1,1), Point(1,2) },
		},
		C_BLUE, array[] of { 6, 7 }
	),
	Shape(	# L
		array[] of {
			array[] of { Point(2,0), Point(0,1), Point(1,1), Point(2,1) },
			array[] of { Point(0,0), Point(0,1), Point(0,2), Point(1,2) },
			array[] of { Point(0,0), Point(1,0), Point(2,0), Point(0,1) },
			array[] of { Point(0,0), Point(1,0), Point(1,1), Point(1,2) },
		},
		C_CYAN, array[] of { 6, 7, 6, 7 }
	),
	Shape(	# J
		array[] of {
			array[] of { Point(0,0), Point(1,0), Point(2,0), Point(2,1) },
			array[] of { Point(1,0), Point(1,1), Point(0,2), Point(1,2) },
			array[] of { Point(0,0), Point(0,1), Point(1,1), Point(2,1) },
			array[] of { Point(0,0), Point(1,0), Point(0,1), Point(0,2) },
		},
		C_VIOLET, array[] of { 6, 7, 6, 7 }
	),
};

disp: ref Display;
img: ref Image;
font: ref Font;
cols: array of ref Image;

board: array of array of int;	# 0 = empty, else C_* color index
curr, nextp: Piece;
pos: Point;
score, level, nrows, delayms: int;
paused, gameover: int;

init(ctxt: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	if(draw == nil){
		sys->fprint(sys->fildes(2), "tetris: cannot load Draw: %r\n");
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
		sys->fprint(sys->fildes(2), "tetris: Display.allocate failed: %r\n");
		return;
	}
	f := Font.open(d, "*default*");
	if(f == nil){
		sys->fprint(sys->fildes(2), "tetris: Font.open failed: %r\n");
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
		sys->fprint(sys->fildes(2), "tetris: cannot load Draw/Rand: %r\n");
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

	tickc := chan of int;
	stopc := chan of int;
	tpidc := chan of int;
	spawn ticker(tickc, stopc, tpidc);
	tpid := <-tpidc;

	newgame();

	done := 0;
	while(!done){
		alt {
		ch := <-keyc =>
			if(ch < 0 || ch == '\t' || ch == 'q' || ch == Esc){
				done = 1;
				break;
			}
			if(gameover){
				if(ch == '\n' || ch == '\r' || ch == 'a' || ch == ' ')
					newgame();
				break;
			}
			if(ch == '\n' || ch == '\r' || ch == 'p'){
				paused = !paused;
				drawstatus();
				disp.image.flush(Draw->Flushnow);
				break;
			}
			if(paused)
				break;
			case ch {
			Left or 'z' =>
				if(movepiece(-1, 0))
					img.flush(Draw->Flushnow);
			Right or 'c' =>
				if(movepiece(1, 0))
					img.flush(Draw->Flushnow);
			Down =>
				if(movepiece(0, 1))
					score++;
				else
					lockpiece();
				drawhud();
				img.flush(Draw->Flushnow);
			Up or ' ' =>
				harddrop();
				img.flush(Draw->Flushnow);
			'a' or 'x' =>
				if(rotatepiece(1))
					img.flush(Draw->Flushnow);
			'b' =>
				if(rotatepiece(-1))
					img.flush(Draw->Flushnow);
			}
		<-tickc =>
			if(!paused && !gameover){
				if(!movepiece(0, 1))
					lockpiece();
				img.flush(Draw->Flushnow);
			}
		}
	}

	killpid(tpid);
	img.flush(Draw->Flushon);
	cols = nil;
	font = nil;
	img = nil;
	disp = nil;
}

initcolors(pal: array of ref Image)
{
	cols = array[16] of ref Image;
	if(pal != nil){
		cols[C_BG]     = pal[Hbgame->P_DARKBG];
		cols[C_WELL]   = pal[Hbgame->P_BLACK];
		cols[C_BORDER] = pal[Hbgame->P_SKY];
		cols[C_PANEL]  = pal[Hbgame->P_NAVY];
		cols[C_TEXT]   = pal[Hbgame->P_WHITE];
		cols[C_HI]     = pal[Hbgame->P_YELLOW];
		cols[C_DIM]    = pal[Hbgame->P_SILVER];
		cols[C_GRID]   = pal[Hbgame->P_SLATE];

		cols[C_RED]    = pal[Hbgame->P_RED];
		cols[C_ORANGE] = pal[Hbgame->P_ORANGE];
		cols[C_YELLOW] = pal[Hbgame->P_YELLOW];
		cols[C_GREEN]  = pal[Hbgame->P_GREEN];
		cols[C_BLUE]   = pal[Hbgame->P_BLUE];
		cols[C_CYAN]   = pal[Hbgame->P_CYAN];
		cols[C_VIOLET] = pal[Hbgame->P_VIOLET];
		cols[C_WHITE]  = pal[Hbgame->P_WHITE];
		return;
	}
	r := Rect((0, 0), (1, 1));
	ch := disp.image.chans;
	cols[C_BG]     = disp.newimage(r, ch, 1, int 16r0E1620FF);
	cols[C_WELL]   = disp.newimage(r, ch, 1, int 16r060A10FF);
	cols[C_BORDER] = disp.newimage(r, ch, 1, int 16r4080A0FF);
	cols[C_PANEL]  = disp.newimage(r, ch, 1, int 16r162434FF);
	cols[C_TEXT]   = disp.newimage(r, ch, 1, int 16rE0F4E8FF);
	cols[C_HI]     = disp.newimage(r, ch, 1, int 16rFFD166FF);
	cols[C_DIM]    = disp.newimage(r, ch, 1, int 16r80A0B0FF);
	cols[C_GRID]   = disp.newimage(r, ch, 1, int 16r141E2AFF);

	cols[C_RED]    = disp.newimage(r, ch, 1, int 16rFF4444FF);
	cols[C_ORANGE] = disp.newimage(r, ch, 1, int 16rFF9922FF);
	cols[C_YELLOW] = disp.newimage(r, ch, 1, int 16rFFEE33FF);
	cols[C_GREEN]  = disp.newimage(r, ch, 1, int 16r33DD55FF);
	cols[C_BLUE]   = disp.newimage(r, ch, 1, int 16r3388FFFF);
	cols[C_CYAN]   = disp.newimage(r, ch, 1, int 16r33EEFFFF);
	cols[C_VIOLET] = disp.newimage(r, ch, 1, int 16rCC66FFFF);
	cols[C_WHITE]  = disp.newimage(r, ch, 1, int 16rFFFFFFFF);
}

newgame()
{
	board = array[BOARDH] of { * => array[BOARDW] of { * => 0 } };
	score = 0;
	level = 0;
	nrows = 0;
	delayms = delays[0];
	paused = 0;
	gameover = 0;
	nextp = randompiece();

	drawframe();
	spawnnext();
	drawhud();
	drawstatus();
	disp.image.flush(Draw->Flushnow);
}

randompiece(): Piece
{
	s := rand->rand(len shapes);
	r := rand->rand(len shapes[s].coords);
	return Piece(s, r);
}

drawframe()
{
	img.draw(img.r, cols[C_BG], nil, (0, 0));
	# Well border
	img.draw(Rect((BX-2, BY-2), (BX + BOARDW*CELL + 2, BY + BOARDH*CELL + 2)), cols[C_BORDER], nil, (0, 0));
	img.draw(Rect((BX, BY), (BX + BOARDW*CELL, BY + BOARDH*CELL)), cols[C_WELL], nil, (0, 0));

	# Title
	img.text((HUDX, 6), cols[C_HI], (0, 0), font, "TETRIS");
	img.text((HUDX, 22), cols[C_DIM], (0, 0), font, "NEXT");
	img.draw(Rect((NEXTX-2, NEXTY-2), (NEXTX + 4*CELL + 2, NEXTY + 4*CELL + 2)), cols[C_BORDER], nil, (0, 0));
	img.draw(Rect((NEXTX, NEXTY), (NEXTX + 4*CELL, NEXTY + 4*CELL)), cols[C_WELL], nil, (0, 0));

	# Controls hint at bottom-right
	img.text((HUDX, 146), cols[C_DIM], (0, 0), font, "A/B:Rot Up:Drp");
	img.text((HUDX, 160), cols[C_DIM], (0, 0), font, "St:Pau Sel:Ex");
}

drawcell(x, y, col: int)
{
	if(x < 0 || x >= BOARDW || y < 0 || y >= BOARDH)
		return;
	px := BX + x*CELL;
	py := BY + y*CELL;
	if(col == 0){
		img.draw(Rect((px, py), (px + CELL, py + CELL)), cols[C_WELL], nil, (0, 0));
	} else {
		img.draw(Rect((px, py), (px + CELL - 1, py + CELL - 1)), cols[col], nil, (0, 0));
	}
}

drawpiece(pc: Piece, p: Point, erase: int)
{
	c := shapes[pc.shape].coords[pc.rot];
	col := shapes[pc.shape].col;
	if(erase)
		col = 0;
	for(i := 0; i < len c; i++){
		q := p.add(c[i]);
		if(q.y >= 0)
			drawcell(q.x, q.y, col);
	}
}

drawnext()
{
	img.draw(Rect((NEXTX, NEXTY), (NEXTX + 4*CELL, NEXTY + 4*CELL)), cols[C_WELL], nil, (0, 0));
	spec := shapes[nextp.shape].coords[nextp.rot];
	col := shapes[nextp.shape].col;
	minx := 4; miny := 4; maxx := 0; maxy := 0;
	for(i := 0; i < len spec; i++){
		if(spec[i].x < minx) minx = spec[i].x;
		if(spec[i].y < miny) miny = spec[i].y;
		if(spec[i].x > maxx) maxx = spec[i].x;
		if(spec[i].y > maxy) maxy = spec[i].y;
	}
	ox := NEXTX + ((4 - (maxx - minx + 1)) * CELL) / 2 - minx * CELL;
	oy := NEXTY + ((4 - (maxy - miny + 1)) * CELL) / 2 - miny * CELL;
	for(i = 0; i < len spec; i++){
		px := ox + spec[i].x * CELL;
		py := oy + spec[i].y * CELL;
		img.draw(Rect((px, py), (px + CELL - 1, py + CELL - 1)), cols[col], nil, (0, 0));
	}
}

drawhud()
{
	img.draw(Rect((HUDX, 76), (218, 122)), cols[C_BG], nil, (0, 0));
	img.text((HUDX, 76), cols[C_TEXT], (0, 0), font, sys->sprint("SCORE %d", score));
	img.text((HUDX, 92), cols[C_TEXT], (0, 0), font, sys->sprint("LEVEL %d", level));
	img.text((HUDX, 108), cols[C_TEXT], (0, 0), font, sys->sprint("LINES %d", nrows));
}

drawstatus()
{
	img.draw(Rect((HUDX, 126), (218, 144)), cols[C_BG], nil, (0, 0));
	if(gameover)
		img.text((HUDX, 126), cols[C_RED], (0, 0), font, "OVER St:New");
	else if(paused)
		img.text((HUDX, 126), cols[C_HI], (0, 0), font, "PAUSED");
}

redrawboard()
{
	img.draw(Rect((BX, BY), (BX + BOARDW*CELL, BY + BOARDH*CELL)), cols[C_WELL], nil, (0, 0));
	for(y := 0; y < BOARDH; y++)
		for(x := 0; x < BOARDW; x++)
			if(board[y][x] != 0)
				drawcell(x, y, board[y][x]);
}

canmove(pc: Piece, p: Point): int
{
	c := shapes[pc.shape].coords[pc.rot];
	for(i := 0; i < len c; i++){
		q := p.add(c[i]);
		if(q.x < 0 || q.x >= BOARDW || q.y >= BOARDH)
			return 0;
		if(q.y >= 0 && board[q.y][q.x] != 0)
			return 0;
	}
	return 1;
}

movepiece(dx, dy: int): int
{
	np := pos.add((dx, dy));
	if(!canmove(curr, np))
		return 0;
	drawpiece(curr, pos, 1);
	pos = np;
	drawpiece(curr, pos, 0);
	return 1;
}

rotatepiece(dir: int): int
{
	nrots := len shapes[curr.shape].coords;
	np := Piece(curr.shape, (curr.rot + dir + nrots) % nrots);
	# Small wall-kick offsets (0, -1, +1) for smoother handheld play
	kicks := array[] of { 0, -1, 1 };
	for(k := 0; k < len kicks; k++){
		npos := pos.add((kicks[k], 0));
		if(canmove(np, npos)){
			drawpiece(curr, pos, 1);
			curr = np;
			pos = npos;
			drawpiece(curr, pos, 0);
			return 1;
		}
	}
	return 0;
}

harddrop()
{
	drawpiece(curr, pos, 1);
	while(canmove(curr, pos.add((0, 1)))){
		pos.y++;
		score += 2;
	}
	drawpiece(curr, pos, 0);
	lockpiece();
}

lockpiece()
{
	c := shapes[curr.shape].coords[curr.rot];
	col := shapes[curr.shape].col;
	for(i := 0; i < len c; i++){
		q := pos.add(c[i]);
		if(q.y < 0){
			gameover = 1;
			drawstatus();
			return;
		}
		board[q.y][q.x] = col;
	}

	# Clear full rows
	cleared := 0;
	dst := BOARDH - 1;
	for(y := BOARDH - 1; y >= 0; y--){
		full := 1;
		for(x := 0; x < BOARDW; x++){
			if(board[y][x] == 0){
				full = 0;
				break;
			}
		}
		if(full){
			cleared++;
		} else {
			if(dst != y)
				board[dst] = board[y];
			dst--;
		}
	}
	while(dst >= 0){
		board[dst] = array[BOARDW] of { * => 0 };
		dst--;
	}

	score += shapes[curr.shape].score[curr.rot];
	if(cleared > 0){
		nrows += cleared;
		score += cleared * cleared * 25;
		level = nrows / 10;
		li := level;
		if(li >= len delays)
			li = len delays - 1;
		delayms = delays[li];
		redrawboard();
	}
	drawhud();
	spawnnext();
}

spawnnext()
{
	curr = nextp;
	nextp = randompiece();
	pos = Point(3, -1);
	drawnext();
	if(!canmove(curr, pos)){
		gameover = 1;
		drawstatus();
		return;
	}
	drawpiece(curr, pos, 0);
}

ticker(tickc, stopc, pidc: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	for(;;){
		d := delayms;
		if(d < 50)
			d = 50;
		sys->sleep(d);
		alt {
		<-stopc =>
			return;
		tickc <-= 1 =>
			;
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
