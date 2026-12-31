# Adapted from Inferno /appl/wm/reversi.b (Copyright © 2000 Vita Nuova Limited)
# for HouseBoy (220x176 landscape LCD, D-pad + A/B/Start/Select).
implement Reversi;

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

Reversi: module
{
	init:	fn(ctxt: ref Draw->Context, argv: list of string);
	run:	fn(d: ref Draw->Display, f: ref Draw->Font, pal: array of ref Draw->Image, keyc: chan of int);
};

SZB: con 8;
SZF: con SZB + 2;
MC1: con SZB / 2;
MC2: con MC1 + 1;
PIECES: con SZB * SZB;
SQUARES: con PIECES - 4;

BLACK, WHITE, EMPTY, BORDER: con iota;
MACHINE, HUMAN: con iota;

INF: con (1 << 30);

# Layout (220x176)
CELL: con 19;		# 8*19 = 152 px
OX: con 5;
OY: con 19;
HUDX: con 162;

disp: ref Display;
img: ref Image;
font: ref Font;
pal: array of ref Image;

brd: array of array of int;
val: array of array of int;
order: array of (int, int);
pieces: array of int;
value: array of int;

cx, cy: int;		# cursor (1..8, 1..8)
lastm, lastn: int;	# last move placed
turn: int;		# BLACK (Human) or WHITE (CPU / P2)
mode: int;		# 0=CPU Lv2, 1=CPU Lv4, 2=CPU Lv5, 3=2P
skill: int;
gameover: int;
statusmsg: string;
fullsrch: int;
bwins, wwins: int;

MODES: array of string;
SKILLS: array of int;

init(ctxt: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	if(draw == nil){
		sys->fprint(sys->fildes(2), "reversi: cannot load Draw: %r\n");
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
		sys->fprint(sys->fildes(2), "reversi: Display.allocate failed: %r\n");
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

	MODES = array[] of { "Lv2", "Lv4", "Lv5", "2P" };
	SKILLS = array[] of { 2, 4, 5, 0 };

	disp = d;
	font = f;
	img = disp.image;
	img.flush(Draw->Flushoff);
	initpal(p);
	initstatic();

	mode = 1;		# default CPU Lv4
	skill = SKILLS[mode];
	bwins = 0;
	wwins = 0;
	newgame();

	for(;;){
		ch := <-keyc;
		if(ch < 0 || ch == '\t' || ch == 'q' || ch == Esc)
			break;

		case ch {
		Up or 'w' or 'k' =>
			movecur(cx, ((cy - 1 + SZB - 1) % SZB) + 1);
		Down or 's' or 'j' =>
			movecur(cx, (cy % SZB) + 1);
		Left or 'h' =>
			movecur(((cx - 1 + SZB - 1) % SZB) + 1, cy);
		Right or 'l' =>
			movecur((cx % SZB) + 1, cy);
		'b' =>
			mode = (mode + 1) % len MODES;
			skill = SKILLS[mode];
			drawhud();
			img.flush(Draw->Flushnow);
		'\n' or '\r' =>
			newgame();
		'a' or ' ' =>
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
	brd = array[SZF] of array of int;
	val = array[SZF] of array of int;
	for(i := 0; i < SZF; i++){
		brd[i] = array[SZF] of int;
		val[i] = array[SZF] of int;
	}
	s := -pow(-1, SZB / 2);
	for(i = 0; i < SZF; i++){
		val[i][0] = val[i][SZF - 1] = 0;
		for(j := 1; j <= SZB; j++){
			for(k := SZB / 2; k > 0; k--){
				if(i == k || i == SZB + 1 - k || j == k || j == SZB + 1 - k){
					val[i][j] = s * pow(-7, SZB / 2 - k);
					break;
				}
			}
		}
	}
	order = array[SQUARES] of (int, int);
	n := 0;
	for(i = 1; i <= SZB; i++){
		for(j := 1; j <= SZB; j++){
			if(i < SZB / 2 || j < SZB / 2 || i > SZB / 2 + 1 || j > SZB / 2 + 1)
				order[n++] = (i, j);
		}
	}
	for(k := 0; k < SQUARES - 1; k++){
		for(l := k + 1; l < SQUARES; l++){
			(i0, j0) := order[k];
			(a, b) := order[l];
			if(val[i0][j0] > val[a][b])
				(order[k], order[l]) = (order[l], order[k]);
		}
	}
	pieces = array[2] of int;
	value = array[2] of int;
}

newgame()
{
	for(i := 0; i < SZF; i++)
		for(j := 0; j < SZF; j++)
			brd[i][j] = EMPTY;
	for(i = 0; i < SZF; i++)
		brd[i][0] = brd[i][SZF - 1] = BORDER;
	for(j = 0; j < SZF; j++)
		brd[0][j] = brd[SZF - 1][j] = BORDER;
	brd[MC1][MC1] = brd[MC2][MC2] = BLACK;
	brd[MC1][MC2] = brd[MC2][MC1] = WHITE;
	pieces[BLACK] = 2;
	pieces[WHITE] = 2;
	value[BLACK] = -2;
	value[WHITE] = -2;

	turn = BLACK;
	gameover = 0;
	cx = 3;
	cy = 4;
	lastm = 0;
	lastn = 0;
	statusmsg = "BLK turn";
	drawall();
}

islegal(m, n, me, you: int): int
{
	if(m < 1 || n < 1 || m > SZB || n > SZB || brd[m][n] != EMPTY)
		return 0;
	(ok, nil) := makemove(m, n, me, you, 0, 1);
	return ok;
}

tryhumanmove()
{
	me := turn;
	you := BLACK + WHITE - me;
	if(!islegal(cx, cy, me, you)){
		statusmsg = "Illegal!";
		drawhdr();
		img.flush(Draw->Flushnow);
		return;
	}
	makemove(cx, cy, me, you, 1, 0);
	lastm = cx;
	lastn = cy;
	advance(you, me);
}

advance(next, prev: int)
{
	if(pieces[BLACK] + pieces[WHITE] == PIECES){
		finishgame();
		return;
	}
	nmvs := findmoves(next, prev);
	if(nmvs == nil){
		pmvs := findmoves(prev, next);
		if(pmvs == nil){
			finishgame();
			return;
		}
		if(next == WHITE && mode != 3)
			statusmsg = "CPU passes!";
		else if(next == BLACK)
			statusmsg = "BLK passes!";
		else
			statusmsg = "WHT passes!";
		turn = prev;
		drawall();
		if(turn == WHITE && mode != 3)
			docputurn();
		return;
	}

	turn = next;
	if(turn == WHITE && mode != 3){
		statusmsg = "CPU thinking...";
		drawall();
		docputurn();
	} else {
		if(turn == BLACK)
			statusmsg = "BLK turn";
		else
			statusmsg = "WHT turn";
		drawall();
	}
}

docputurn()
{
	mvs := findmoves(WHITE, BLACK);
	if(mvs == nil){
		advance(BLACK, WHITE);
		return;
	}
	plies := skill;
	left := PIECES - (pieces[BLACK] + pieces[WHITE]);
	if(left < plies)
		plies = left;
	else if(left < 2 * plies)
		plies = left;
	else if(plies > 0){
		k := left / plies;
		if(k < 3)
			plies = ((k + 2) * plies) / (k + 1);
	}
	fullsrch = (plies == left);
	(nil, (m, n)) := minimax(WHITE, BLACK, plies, INF, 1);
	if(m >= 1 && n >= 1){
		makemove(m, n, WHITE, BLACK, 1, 0);
		lastm = m;
		lastn = n;
	}
	advance(BLACK, WHITE);
}

finishgame()
{
	gameover = 1;
	if(pieces[BLACK] > pieces[WHITE]){
		bwins++;
		if(mode == 3)
			statusmsg = "BLK WINS!";
		else
			statusmsg = "YOU WIN!";
	} else if(pieces[WHITE] > pieces[BLACK]){
		wwins++;
		if(mode == 3)
			statusmsg = "WHT WINS!";
		else
			statusmsg = "CPU WINS!";
	} else {
		statusmsg = "DRAW!";
	}
	drawall();
}

# --- Rendering ---

drawall()
{
	img.draw(img.r, pal[Hbgame->P_DARKBG], nil, (0, 0));
	drawhdr();
	drawboard();
	drawhud();
	img.flush(Draw->Flushnow);
}

drawhdr()
{
	img.draw(Rect((0, 0), (220, 17)), pal[Hbgame->P_NAVY], nil, (0, 0));
	img.text((6, 2), pal[Hbgame->P_YELLOW], (0, 0), font, "REVERSI");
	sc := pal[Hbgame->P_WHITE];
	if(gameover)
		sc = pal[Hbgame->P_LIME];
	img.text((76, 2), sc, (0, 0), font, statusmsg);
}

drawboard()
{
	bw := SZB * CELL;
	img.draw(Rect((OX - 1, OY - 1), (OX + bw + 1, OY + bw + 1)), pal[Hbgame->P_GOLD], nil, (0, 0));
	for(n := 1; n <= SZB; n++)
		for(m := 1; m <= SZB; m++)
			drawcell(m, n);
}

drawcell(m, n: int)
{
	px := OX + (m - 1) * CELL;
	py := OY + (n - 1) * CELL;
	r := Rect((px, py), (px + CELL, py + CELL));
	img.draw(r, pal[Hbgame->P_BLACK], nil, (0, 0));
	img.draw(Rect((px + 1, py + 1), (px + CELL, py + CELL)), pal[Hbgame->P_FOREST], nil, (0, 0));

	mid := Point(px + CELL / 2, py + CELL / 2);
	rad := (CELL - 5) / 2;
	p := brd[m][n];
	if(p == BLACK){
		img.fillellipse(mid, rad, rad, pal[Hbgame->P_BLACK], (0, 0));
		img.fillellipse(mid.sub((2, 2)), 2, 2, pal[Hbgame->P_SLATE], (0, 0));
		if(m == lastm && n == lastn)
			img.fillellipse(mid, 2, 2, pal[Hbgame->P_YELLOW], (0, 0));
	} else if(p == WHITE){
		img.fillellipse(mid, rad, rad, pal[Hbgame->P_SILVER], (0, 0));
		img.fillellipse(mid, rad - 1, rad - 1, pal[Hbgame->P_WHITE], (0, 0));
		if(m == lastm && n == lastn)
			img.fillellipse(mid, 2, 2, pal[Hbgame->P_RED], (0, 0));
	} else if(!gameover && (turn == BLACK || mode == 3)){
		you := BLACK + WHITE - turn;
		if(islegal(m, n, turn, you))
			img.fillellipse(mid, 2, 2, pal[Hbgame->P_GREEN], (0, 0));
	}

	if(m == cx && n == cy){
		c := pal[Hbgame->P_CYAN];
		img.draw(Rect((px + 1, py + 1), (px + CELL, py + 3)), c, nil, (0, 0));
		img.draw(Rect((px + 1, py + CELL - 2), (px + CELL, py + CELL)), c, nil, (0, 0));
		img.draw(Rect((px + 1, py + 1), (px + 3, py + CELL)), c, nil, (0, 0));
		img.draw(Rect((px + CELL - 2, py + 1), (px + CELL, py + CELL)), c, nil, (0, 0));
	}
}

movecur(nx, ny: int)
{
	ox := cx;
	oy := cy;
	cx = nx;
	cy = ny;
	drawcell(ox, oy);
	drawcell(cx, cy);
	img.flush(Draw->Flushnow);
}

drawhud()
{
	img.draw(Rect((HUDX, 18), (220, 176)), pal[Hbgame->P_DARKBG], nil, (0, 0));

	# Black score badge
	img.fillellipse(Point(HUDX + 7, 30), 5, 5, pal[Hbgame->P_BLACK], (0, 0));
	img.text((HUDX + 16, 23), pal[Hbgame->P_WHITE], (0, 0), font, sys->sprint("%d", pieces[BLACK]));

	# White score badge
	img.fillellipse(Point(HUDX + 7, 48), 5, 5, pal[Hbgame->P_WHITE], (0, 0));
	img.text((HUDX + 16, 41), pal[Hbgame->P_WHITE], (0, 0), font, sys->sprint("%d", pieces[WHITE]));

	img.text((HUDX, 64), pal[Hbgame->P_YELLOW], (0, 0), font, "Mode:");
	img.text((HUDX, 78), pal[Hbgame->P_CYAN], (0, 0), font, MODES[mode]);
	img.text((HUDX, 96), pal[Hbgame->P_SILVER], (0, 0), font, sys->sprint("W %d:%d", bwins, wwins));

	img.text((HUDX, 118), pal[Hbgame->P_SILVER], (0, 0), font, "A:Put");
	img.text((HUDX, 132), pal[Hbgame->P_SILVER], (0, 0), font, "B:Mode");
	img.text((HUDX, 146), pal[Hbgame->P_SILVER], (0, 0), font, "St:New");
	img.text((HUDX, 160), pal[Hbgame->P_SILVER], (0, 0), font, "Sel:Ex");
}

# --- Reversi AI (from Inferno /appl/wm/reversi.b) ---

findmoves(me, you: int): list of (int, int)
{
	mvs: list of (int, int);
	for(k := 0; k < SQUARES; k++){
		(i, j) := order[k];
		if(brd[i][j] == EMPTY){
			(valid, nil) := makemove(i, j, me, you, 0, 1);
			if(valid)
				mvs = (i, j) :: mvs;
		}
	}
	return mvs;
}

makemove(m, n, me, you, move, gen: int): (int, list of (int, int))
{
	sqs: list of (int, int);
	if(move){
		pieces[me]++;
		value[me] += val[m][n];
		brd[m][n] = me;
	}
	valid := 0;
	for(i := -1; i < 2; i++){
		for(j := -1; j < 2; j++){
			if(i != 0 || j != 0){
				v: int;
				(v, sqs) = dirmove(m, n, i, j, me, you, move, gen, sqs);
				valid |= v;
				if(valid && !move)
					return (1, sqs);
			}
		}
	}
	return (valid, sqs);
}

dirmove(m, n, dx, dy, me, you, move, gen: int, sqs: list of (int, int)): (int, list of (int, int))
{
	p := 0;
	m += dx;
	n += dy;
	while(brd[m][n] == you){
		m += dx;
		n += dy;
		p++;
	}
	if(p > 0 && brd[m][n] == me){
		if(move){
			pieces[me] += p;
			pieces[you] -= p;
			m -= p * dx;
			n -= p * dy;
			while(--p >= 0){
				brd[m][n] = me;
				value[me] += val[m][n];
				value[you] -= val[m][n];
				if(gen)
					sqs = (m, n) :: sqs;
				m += dx;
				n += dy;
			}
		}
		return (1, sqs);
	}
	return (0, sqs);
}

undomove(m, n, me, you: int, sqs: list of (int, int))
{
	brd[m][n] = EMPTY;
	pieces[me]--;
	value[me] -= val[m][n];
	for(; sqs != nil; sqs = tl sqs){
		(x, y) := hd sqs;
		brd[x][y] = you;
		pieces[me]--;
		pieces[you]++;
		value[me] -= val[x][y];
		value[you] += val[x][y];
	}
}

minimax(me, you, plies, ab, mv: int): (int, (int, int))
{
	if(plies == 0)
		return (eval(me, you), (0, 0));
	mvs := findmoves(me, you);
	if(mvs == nil){
		v: int;
		if(mv)
			(v, nil) = minimax(you, me, plies, INF, 0);
		else
			(v, nil) = minimax(you, me, plies - 1, INF, 0);
		return (-v, (0, 0));
	}
	bestv := -INF;
	bestm := (0, 0);
	e := 0;
	for(; mvs != nil; mvs = tl mvs){
		(m, n) := hd mvs;
		(nil, sqs) := makemove(m, n, me, you, 1, 1);
		(v, nil) := minimax(you, me, plies - 1, -bestv, 1);
		v = -v;
		undomove(m, n, me, you, sqs);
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

eval(me, you: int): int
{
	d := pieces[me] - pieces[you];
	if(fullsrch)
		return d;
	n := pieces[me] + pieces[you];
	v := 0;
	for(i := 1; i <= SZB; i += SZB - 1)
		for(j := 1; j <= SZB; j += SZB - 1)
			v += line(i, j, me, you);
	return (PIECES - n) * (value[me] - value[you] + v) + n * d;
}

line(m, n, me, you: int): int
{
	if(brd[m][n] == EMPTY)
		return 0;
	dx := -1;
	dy := -1;
	if(m == 1)
		dx = 1;
	if(n == 1)
		dy = 1;
	return line0(m, n, 0, dy, me, you) +
		line0(m, n, dx, 0, me, you) +
		line0(m, n, dx, dy, me, you);
}

line0(m, n, dx, dy, me, you: int): int
{
	v := 0;
	p := brd[m][n];
	i := val[1][1];
	while(brd[m][n] == p){
		v += i;
		m += dx;
		n += dy;
	}
	if(p == you)
		return -v;
	return v;
}

pow(n, m: int): int
{
	p := 1;
	while(--m >= 0)
		p *= n;
	return p;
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
