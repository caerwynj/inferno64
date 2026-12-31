# Adapted from Inferno /appl/wm/c4.b (Copyright © 2000 Vita Nuova Limited)
# for HouseBoy (220x176 landscape LCD, D-pad + A/B/Start/Select).
implement Connect;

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

Connect: module
{
	init:	fn(ctxt: ref Draw->Context, argv: list of string);
	run:	fn(d: ref Draw->Display, f: ref Draw->Font, pal: array of ref Draw->Image, keyc: chan of int);
};

SZW: con 7;
SZH: con 6;
SZC: con 4;
PIECES: con SZW * SZH;

RED, YEL, EMPTY: con iota;

INF: con (1 << 30);
WIN: con (1 << 20);

# Layout (220x176)
CELL: con 21;		# 7*21 = 147 wide, 6*21 = 126 tall
OX: con 7;
OY: con 44;		# top selector row sits at y = 21..41
HUDX: con 160;

disp: ref Display;
img: ref Image;
font: ref Font;
pal: array of ref Image;

brd: array of array of int;
col: array of int;
pieces: array of int;
val: array of int;
lines: array of array of int;
line: array of array of list of int;
colord: array of int;

curcol: int;		# 0..6
turn: int;		# RED (Human) or YEL (CPU / P2)
mode: int;		# 0=CPU Lv4, 1=CPU Lv6, 2=CPU Lv7, 3=2P
skill: int;
gameover: int;
winner: int;		# -1=none/draw, RED, YEL
statusmsg: string;
rwins, ywins: int;

MODES: array of string;
SKILLS: array of int;

init(ctxt: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	if(draw == nil){
		sys->fprint(sys->fildes(2), "c4: cannot load Draw: %r\n");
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
		sys->fprint(sys->fildes(2), "c4: Display.allocate failed: %r\n");
		return;
	}
	f := Font.open(d, "*default*");
	if(f == nil)
		return;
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

run(d: ref Draw->Display, f: ref Draw->Font, p: array of ref Draw->Image, keyc: chan of int)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	rand = load Rand Rand->PATH;
	daytime = load Daytime Daytime->PATH;

	if(d == nil || f == nil || draw == nil || rand == nil)
		return;

	if(daytime != nil)
		rand->init(daytime->now() ^ sys->millisec());
	else
		rand->init(sys->millisec());

	MODES = array[] of { "Lv4", "Lv6", "Lv7", "2P" };
	SKILLS = array[] of { 4, 6, 7, 0 };
	# Center-first column ordering speeds up alpha-beta pruning dramatically
	colord = array[] of { 3, 2, 4, 1, 5, 0, 6 };

	disp = d;
	font = f;
	img = disp.image;
	img.flush(Draw->Flushoff);
	initpal(p);
	initstatic();

	mode = 1;		# default CPU Lv6
	skill = SKILLS[mode];
	rwins = 0;
	ywins = 0;
	newgame();

	for(;;){
		ch := <-keyc;
		if(ch < 0 || ch == '\t' || ch == 'q' || ch == Esc)
			break;

		case ch {
		Left or 'h' =>
			curcol = (curcol + SZW - 1) % SZW;
			drawselector();
			img.flush(Draw->Flushnow);
		Right or 'l' =>
			curcol = (curcol + 1) % SZW;
			drawselector();
			img.flush(Draw->Flushnow);
		'b' =>
			mode = (mode + 1) % len MODES;
			skill = SKILLS[mode];
			drawhud();
			img.flush(Draw->Flushnow);
		'\n' or '\r' =>
			newgame();
		'a' or ' ' or Down or 's' or 'j' =>
			if(gameover){
				newgame();
				break;
			}
			tryhumanmove();
		}
	}

	img.flush(Draw->Flushon);
	pal = nil;
	font = nil;
	img = nil;
	disp = nil;
}

initpal(p: array of ref Image)
{
	if(p != nil){
		pal = p;
		return;
	}
	rgba := array[Hbgame->NPAL] of {
		Hbgame->P_BLACK		=> int 16r0A0E14FF,
		Hbgame->P_DARKBG	=> int 16r161E28FF,
		Hbgame->P_HUD		=> int 16r1A1820FF,
		Hbgame->P_SLATE		=> int 16r384858FF,
		Hbgame->P_STEEL		=> int 16r687C8CFF,
		Hbgame->P_SILVER	=> int 16rA8B8C4FF,
		Hbgame->P_WHITE		=> int 16rF0F4F8FF,
		Hbgame->P_RED		=> int 16rEE3333FF,
		Hbgame->P_CRIMSON	=> int 16rB83844FF,
		Hbgame->P_ORANGE	=> int 16rFF8822FF,
		Hbgame->P_YELLOW	=> int 16rFFEE38FF,
		Hbgame->P_GOLD		=> int 16rD4B878FF,
		Hbgame->P_TAN		=> int 16rA88450FF,
		Hbgame->P_WOOD		=> int 16r7C5430FF,
		Hbgame->P_BROWN		=> int 16r4E3018FF,
		Hbgame->P_SKIN		=> int 16rF8C890FF,
		Hbgame->P_LIME		=> int 16r60FF78FF,
		Hbgame->P_GREEN		=> int 16r28C048FF,
		Hbgame->P_FOREST	=> int 16r386830FF,
		Hbgame->P_CYAN		=> int 16r38E8F8FF,
		Hbgame->P_SKY		=> int 16r60B4F0FF,
		Hbgame->P_BLUE		=> int 16r3070D8FF,
		Hbgame->P_NAVY		=> int 16r183454FF,
		Hbgame->P_VIOLET	=> int 16rCC66FFFF,
	};
	pal = array[Hbgame->NPAL] of ref Image;
	r := Rect((0, 0), (1, 1));
	for(i := 0; i < Hbgame->NPAL; i++)
		pal[i] = disp.newimage(r, disp.image.chans, 1, rgba[i]);
}

initstatic()
{
	brd = array[SZW] of array of int;
	line = array[SZW] of array of list of int;
	col = array[SZW] of int;
	for(i := 0; i < SZW; i++){
		brd[i] = array[SZH] of int;
		line[i] = array[SZH] of list of int;
	}
	pieces = array[2] of int;
	val = array[2] of int;

	n := SZW * (SZH - SZC + 1) + SZH * (SZW - SZC + 1) + 2 * (SZH - SZC + 1) * (SZW - SZC + 1);
	lines = array[n] of array of int;
	for(i = 0; i < n; i++)
		lines[i] = array[2] of int;

	m := 0;
	for(i = 0; i < SZW; i++){
		for(j := 0; j <= SZH - SZC; j++){
			for(k := 0; k < SZC; k++)
				line[i][j + k] = m :: line[i][j + k];
			m++;
		}
	}
	for(i = 0; i < SZH; i++){
		for(j := 0; j <= SZW - SZC; j++){
			for(k := 0; k < SZC; k++)
				line[j + k][i] = m :: line[j + k][i];
			m++;
		}
	}
	for(i = 0; i <= SZW - SZC; i++){
		for(j := 0; j <= SZH - SZC; j++){
			for(k := 0; k < SZC; k++)
				line[i + k][j + k] = m :: line[i + k][j + k];
			m++;
		}
	}
	for(i = 0; i <= SZW - SZC; i++){
		for(j := 0; j <= SZH - SZC; j++){
			for(k := 0; k < SZC; k++)
				line[SZW - 1 - i - k][j + k] = m :: line[SZW - 1 - i - k][j + k];
			m++;
		}
	}
}

newgame()
{
	for(i := 0; i < SZW; i++){
		col[i] = 0;
		for(j := 0; j < SZH; j++)
			brd[i][j] = EMPTY;
	}
	pieces[RED] = 0;
	pieces[YEL] = 0;
	val[RED] = 0;
	val[YEL] = 0;
	for(i = 0; i < len lines; i++){
		lines[i][0] = 0;
		lines[i][1] = 0;
	}

	curcol = 3;
	turn = RED;
	gameover = 0;
	winner = -1;
	statusmsg = "RED turn";
	drawall();
}

tryhumanmove()
{
	m := curcol;
	n := col[m];
	if(n >= SZH){
		statusmsg = "Col full!";
		drawhdr();
		img.flush(Draw->Flushnow);
		return;
	}
	me := turn;
	you := RED + YEL - me;
	makemove(m, n, me, you);
	drawslot(m, n);

	if(win(me)){
		finishgame(me);
		return;
	}
	if(pieces[RED] + pieces[YEL] == PIECES){
		finishgame(-1);
		return;
	}

	turn = you;
	if(turn == YEL && mode != 3){
		statusmsg = "CPU thinking...";
		drawhdr();
		drawselector();
		img.flush(Draw->Flushnow);
		docputurn();
	} else {
		if(turn == RED)
			statusmsg = "RED turn";
		else
			statusmsg = "YEL turn";
		drawhdr();
		drawselector();
		img.flush(Draw->Flushnow);
	}
}

docputurn()
{
	plies := skill;
	left := PIECES - (pieces[RED] + pieces[YEL]);
	if(left < plies)
		plies = left;
	else if(left < 2 * plies && left <= 10)
		plies = left;
	(nil, (m, n)) := minimax(YEL, RED, plies, INF);
	makemove(m, n, YEL, RED);
	drawslot(m, n);

	if(win(YEL)){
		finishgame(YEL);
		return;
	}
	if(pieces[RED] + pieces[YEL] == PIECES){
		finishgame(-1);
		return;
	}
	turn = RED;
	statusmsg = "RED turn";
	drawhdr();
	drawselector();
	img.flush(Draw->Flushnow);
}

finishgame(w: int)
{
	gameover = 1;
	winner = w;
	if(w == RED){
		rwins++;
		if(mode == 3) statusmsg = "RED WINS!";
		else statusmsg = "YOU WIN!";
	} else if(w == YEL){
		ywins++;
		if(mode == 3) statusmsg = "YEL WINS!";
		else statusmsg = "CPU WINS!";
	} else {
		statusmsg = "DRAW!";
	}
	drawhdr();
	drawselector();
	if(w >= 0)
		highlight(w);
	drawhud();
	img.flush(Draw->Flushnow);
}

# --- Rendering ---

drawall()
{
	img.draw(img.r, pal[Hbgame->P_DARKBG], nil, (0, 0));
	drawhdr();
	drawselector();
	drawboard();
	drawhud();
	img.flush(Draw->Flushnow);
}

drawhdr()
{
	img.draw(Rect((0, 0), (220, 18)), pal[Hbgame->P_NAVY], nil, (0, 0));
	img.text((6, 2), pal[Hbgame->P_YELLOW], (0, 0), font, "CONNECT 4");
	sc := pal[Hbgame->P_WHITE];
	if(gameover)
		sc = pal[Hbgame->P_LIME];
	img.text((88, 2), sc, (0, 0), font, statusmsg);
}

drawselector()
{
	img.draw(Rect((OX - 2, 19), (OX + SZW * CELL + 2, OY - 2)), pal[Hbgame->P_DARKBG], nil, (0, 0));
	if(gameover)
		return;
	cx := OX + curcol * CELL + CELL / 2;
	cy := 31;
	c := pal[Hbgame->P_RED];
	if(turn == YEL)
		c = pal[Hbgame->P_YELLOW];
	img.fillellipse(Point(cx, cy), 7, 7, c, (0, 0));
	# Small pointer triangle below hovering disc
	img.draw(Rect((cx - 3, cy + 8), (cx + 4, cy + 10)), pal[Hbgame->P_CYAN], nil, (0, 0));
	img.draw(Rect((cx - 1, cy + 10), (cx + 2, cy + 12)), pal[Hbgame->P_CYAN], nil, (0, 0));
}

drawboard()
{
	bw := SZW * CELL;
	bh := SZH * CELL;
	img.draw(Rect((OX - 2, OY - 2), (OX + bw + 2, OY + bh + 2)), pal[Hbgame->P_SKY], nil, (0, 0));
	img.draw(Rect((OX, OY), (OX + bw, OY + bh)), pal[Hbgame->P_BLUE], nil, (0, 0));
	for(j := 0; j < SZH; j++)
		for(i := 0; i < SZW; i++)
			drawslot(i, j);
}

slotcenter(m, n: int): Point
{
	return Point(OX + m * CELL + CELL / 2, OY + (SZH - 1 - n) * CELL + CELL / 2);
}

drawslot(m, n: int)
{
	pt := slotcenter(m, n);
	rad := (CELL - 5) / 2;
	p := brd[m][n];
	if(p == RED){
		img.fillellipse(pt, rad, rad, pal[Hbgame->P_CRIMSON], (0, 0));
		img.fillellipse(pt, rad - 1, rad - 1, pal[Hbgame->P_RED], (0, 0));
	} else if(p == YEL){
		img.fillellipse(pt, rad, rad, pal[Hbgame->P_ORANGE], (0, 0));
		img.fillellipse(pt, rad - 1, rad - 1, pal[Hbgame->P_YELLOW], (0, 0));
	} else {
		img.fillellipse(pt, rad, rad, pal[Hbgame->P_BLACK], (0, 0));
	}
}

highlight(me: int)
{
	for(i := 0; i < len lines; i++){
		if(lines[i][me] == SZC){
			for(j := 0; j < SZW; j++){
				for(k := 0; k < SZH; k++){
					for(l := line[j][k]; l != nil; l = tl l){
						if(i == hd l){
							pt := slotcenter(j, k);
							img.fillellipse(pt, 3, 3, pal[Hbgame->P_WHITE], (0, 0));
						}
					}
				}
			}
		}
	}
}

drawhud()
{
	img.draw(Rect((HUDX, 20), (220, 176)), pal[Hbgame->P_DARKBG], nil, (0, 0));

	img.fillellipse(Point(HUDX + 7, 34), 5, 5, pal[Hbgame->P_RED], (0, 0));
	img.text((HUDX + 16, 27), pal[Hbgame->P_WHITE], (0, 0), font, sys->sprint("%d", rwins));

	img.fillellipse(Point(HUDX + 7, 52), 5, 5, pal[Hbgame->P_YELLOW], (0, 0));
	img.text((HUDX + 16, 45), pal[Hbgame->P_WHITE], (0, 0), font, sys->sprint("%d", ywins));

	img.text((HUDX, 68), pal[Hbgame->P_YELLOW], (0, 0), font, "Mode:");
	img.text((HUDX, 82), pal[Hbgame->P_CYAN], (0, 0), font, MODES[mode]);

	img.text((HUDX, 106), pal[Hbgame->P_SILVER], (0, 0), font, "L/R:Mv");
	img.text((HUDX, 120), pal[Hbgame->P_SILVER], (0, 0), font, "A:Drop");
	img.text((HUDX, 134), pal[Hbgame->P_SILVER], (0, 0), font, "B:Mode");
	img.text((HUDX, 148), pal[Hbgame->P_SILVER], (0, 0), font, "St:New");
	img.text((HUDX, 162), pal[Hbgame->P_SILVER], (0, 0), font, "Sel:Ex");
}

# --- Connect 4 AI (from Inferno /appl/wm/c4.b) ---

findmoves(): list of (int, int)
{
	mvs: list of (int, int);
	for(k := SZW - 1; k >= 0; k--){
		i := colord[k];
		if((j := col[i]) < SZH)
			mvs = (i, j) :: mvs;
	}
	return mvs;
}

makemove(m, n, me, you: int)
{
	pieces[me]++;
	brd[m][n] = me;
	col[m]++;
	for(l := line[m][n]; l != nil; l = tl l){
		i := hd l;
		a := lines[i][me];
		b := lines[i][you];
		lines[i][me]++;
		if(b == 0){
			val[me] += 2 * a + 1;
			if(a == SZC - 1)
				val[me] += WIN;
		} else if(a == 0)
			val[you] -= b * b;
	}
}

undomove(m, n, me, you: int)
{
	brd[m][n] = EMPTY;
	pieces[me]--;
	col[m]--;
	for(l := line[m][n]; l != nil; l = tl l){
		i := hd l;
		a := lines[i][me];
		b := lines[i][you];
		lines[i][me]--;
		if(b == 0){
			val[me] -= 2 * a - 1;
			if(a == SZC)
				val[me] -= WIN;
		} else if(a == 1)
			val[you] += b * b;
	}
}

win(me: int): int
{
	return val[me] > WIN / 2;
}

minimax(me, you, plies, ab: int): (int, (int, int))
{
	if(plies == 0)
		return (val[me] - val[you], (0, 0));
	mvs := findmoves();
	if(mvs == nil)
		return (0, (0, 0));
	bestv := -INF;
	bestm := (0, 0);
	e := 0;
	for(; mvs != nil; mvs = tl mvs){
		(m, n) := hd mvs;
		makemove(m, n, me, you);
		v: int;
		if(win(me))
			v = val[me] - val[you] + plies;
		else {
			(v, nil) = minimax(you, me, plies - 1, -bestv);
			v = -v;
		}
		undomove(m, n, me, you);
		if(v > bestv || (v == bestv && rand->rand(++e) == 0)){
			if(v > bestv)
				e = 1;
			bestv = v;
			bestm = (m, n);
			if(bestv >= ab)
				return (INF, (0, 0));
		}
	}
	return (bestv, bestm);
}

# --- Standalone keyboard helpers ---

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
