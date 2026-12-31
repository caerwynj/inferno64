# Adapted from Inferno /appl/wm/snake.b
# for HouseBoy (220x176 landscape LCD, D-pad + A/B/Start/Select).
implement Snake;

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

Snake: module
{
	init:	fn(ctxt: ref Draw->Context, argv: list of string);
	run:	fn(d: ref Draw->Display, f: ref Draw->Font, pal: array of ref Draw->Image, keyc: chan of int);
};

DX: con 26;		# 26*8 = 208 px
DY: con 19;		# 19*8 = 152 px
CELL: con 8;
OX: con 6;
OY: con 20;

EMPTY, BODY, FOOD: con iota;

C_BG, C_FIELD, C_BORDER, C_HDR, C_TEXT, C_HI, C_HEAD, C_BODY, C_FOOD, C_CRASH: con iota;

disp: ref Display;
img: ref Image;
font: ref Font;
cols: array of ref Image;

board: array of array of int;
snake: array of Point;
dir, pendingdir: Point;
food: Point;
score, best, grow, paused, gameover, delayms: int;

init(ctxt: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	if(draw == nil){
		sys->fprint(sys->fildes(2), "snake: cannot load Draw: %r\n");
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
		sys->fprint(sys->fildes(2), "snake: Display.allocate failed: %r\n");
		return;
	}
	f := Font.open(d, "*default*");
	if(f == nil){
		sys->fprint(sys->fildes(2), "snake: Font.open failed: %r\n");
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
		sys->fprint(sys->fildes(2), "snake: cannot load Draw/Rand: %r\n");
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
	tpidc := chan of int;
	spawn ticker(tickc, tpidc);
	tpid := <-tpidc;

	best = 0;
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
				drawhdr();
				disp.image.flush(Draw->Flushnow);
				break;
			}
			ndir := pendingdir;
			case ch {
			Up or 'w' or 'k' =>	ndir = Point(0, -1);
			Down or 's' or 'j' =>	ndir = Point(0, 1);
			Left or 'h' =>		ndir = Point(-1, 0);
			Right or 'l' =>		ndir = Point(1, 0);
			}
			# Prevent 180-degree reversal relative to last moved direction
			if(!ndir.eq(dir.mul(-1)))
				pendingdir = ndir;
		<-tickc =>
			if(!paused && !gameover)
				step();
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
	cols = array[10] of ref Image;
	if(pal != nil){
		cols[C_BG]     = pal[Hbgame->P_DARKBG];
		cols[C_FIELD]  = pal[Hbgame->P_BLACK];
		cols[C_BORDER] = pal[Hbgame->P_GREEN];
		cols[C_HDR]    = pal[Hbgame->P_FOREST];
		cols[C_TEXT]   = pal[Hbgame->P_WHITE];
		cols[C_HI]     = pal[Hbgame->P_YELLOW];
		cols[C_HEAD]   = pal[Hbgame->P_LIME];
		cols[C_BODY]   = pal[Hbgame->P_GREEN];
		cols[C_FOOD]   = pal[Hbgame->P_RED];
		cols[C_CRASH]  = pal[Hbgame->P_YELLOW];
		return;
	}
	r := Rect((0, 0), (1, 1));
	ch := disp.image.chans;
	cols[C_BG]     = disp.newimage(r, ch, 1, int 16r0D1810FF);
	cols[C_FIELD]  = disp.newimage(r, ch, 1, int 16r08120AFF);
	cols[C_BORDER] = disp.newimage(r, ch, 1, int 16r30A058FF);
	cols[C_HDR]    = disp.newimage(r, ch, 1, int 16r123020FF);
	cols[C_TEXT]   = disp.newimage(r, ch, 1, int 16rE0F8E8FF);
	cols[C_HI]     = disp.newimage(r, ch, 1, int 16rFFD166FF);
	cols[C_HEAD]   = disp.newimage(r, ch, 1, int 16r70FF88FF);
	cols[C_BODY]   = disp.newimage(r, ch, 1, int 16r20C058FF);
	cols[C_FOOD]   = disp.newimage(r, ch, 1, int 16rFF4444FF);
	cols[C_CRASH]  = disp.newimage(r, ch, 1, int 16rFFEE33FF);
}

newgame()
{
	board = array[DX] of { * => array[DY] of { * => EMPTY } };
	dir = Point(1, 0);
	pendingdir = dir;
	score = 0;
	grow = 0;
	paused = 0;
	gameover = 0;
	delayms = 125;

	img.draw(img.r, cols[C_BG], nil, (0, 0));
	img.draw(Rect((OX-1, OY-1), (OX + DX*CELL + 1, OY + DY*CELL + 1)), cols[C_BORDER], nil, (0, 0));
	img.draw(Rect((OX, OY), (OX + DX*CELL, OY + DY*CELL)), cols[C_FIELD], nil, (0, 0));

	snake = array[5] of Point;
	sx := DX / 2 - 2;
	sy := DY / 2;
	for(i := 0; i < len snake; i++){
		p := Point(sx + i, sy);
		snake[i] = p;
		board[p.x][p.y] = BODY;
		if(i == len snake - 1)
			drawcell(p, C_HEAD);
		else
			drawcell(p, C_BODY);
	}
	placefood();
	drawhdr();
	disp.image.flush(Draw->Flushnow);
}

drawhdr()
{
	img.draw(Rect((0, 0), (220, 18)), cols[C_HDR], nil, (0, 0));
	if(gameover)
		img.text((6, 2), cols[C_CRASH], (0, 0), font, sys->sprint("CRASH! %d  St:New Sel:Ex", score));
	else if(paused)
		img.text((6, 2), cols[C_HI], (0, 0), font, sys->sprint("PAUSED  Sc:%d  Sel:Exit", score));
	else
		img.text((6, 2), cols[C_TEXT], (0, 0), font, sys->sprint("SNAKE Sc:%d Hi:%d Sel:Ex", score, best));
}

drawcell(p: Point, ci: int)
{
	px := OX + p.x * CELL;
	py := OY + p.y * CELL;
	if(ci == C_FIELD){
		img.draw(Rect((px, py), (px + CELL, py + CELL)), cols[C_FIELD], nil, (0, 0));
	} else if(ci == C_FOOD){
		img.draw(Rect((px+1, py+1), (px+CELL-1, py+CELL-1)), cols[C_FOOD], nil, (0, 0));
	} else {
		img.draw(Rect((px, py), (px+CELL-1, py+CELL-1)), cols[ci], nil, (0, 0));
	}
}

placefood()
{
	for(tries := 0; tries < 500; tries++){
		p := Point(rand->rand(DX), rand->rand(DY));
		if(board[p.x][p.y] == EMPTY){
			food = p;
			board[p.x][p.y] = FOOD;
			drawcell(p, C_FOOD);
			return;
		}
	}
	for(y := 0; y < DY; y++){
		for(x := 0; x < DX; x++){
			if(board[x][y] == EMPTY){
				food = Point(x, y);
				board[x][y] = FOOD;
				drawcell(food, C_FOOD);
				return;
			}
		}
	}
}

step()
{
	dir = pendingdir;
	oldhead := snake[len snake - 1];
	np := Point((oldhead.x + dir.x + DX) % DX, (oldhead.y + dir.y + DY) % DY);

	if(grow){
		ns := array[len snake + 1] of Point;
		ns[0:] = snake;
		snake = ns;
		grow = 0;
	} else {
		tail := snake[0];
		board[tail.x][tail.y] = EMPTY;
		drawcell(tail, C_FIELD);
		snake[0:] = snake[1:];
	}

	if(board[np.x][np.y] == BODY){
		gameover = 1;
		drawcell(np, C_CRASH);
		drawhdr();
		disp.image.flush(Draw->Flushnow);
		return;
	}

	ate := board[np.x][np.y] == FOOD;
	drawcell(oldhead, C_BODY);
	snake[len snake - 1] = np;
	board[np.x][np.y] = BODY;
	drawcell(np, C_HEAD);

	if(ate){
		score++;
		if(score > best)
			best = score;
		grow = 1;
		if(delayms > 65)
			delayms -= 2;
		placefood();
		drawhdr();
	}
	disp.image.flush(Draw->Flushnow);
}

ticker(tickc, pidc: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	for(;;){
		d := delayms;
		if(d < 50)
			d = 50;
		sys->sleep(d);
		tickc <-= 1;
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
