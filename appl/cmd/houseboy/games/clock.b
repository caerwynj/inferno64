# Adapted from Inferno /appl/wm/clock.b
# for HouseBoy (220x176 landscape LCD, D-pad + A/B/Start/Select).
implement Clock;

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Image, Font, Point, Rect: import draw;
include "math.m";
	math: Math;
include "daytime.m";
	daytime: Daytime;
	Tm: import daytime;
include "keyboard.m";
	Esc: import Keyboard;
include "hbgame.m";

Clock: module
{
	init:	fn(ctxt: ref Draw->Context, argv: list of string);
	run:	fn(d: ref Draw->Display, f: ref Draw->Font, pal: array of ref Draw->Image, keyc: chan of int);
};

ZP: con Point(0, 0);

disp: ref Display;
img: ref Image;
font: ref Font;
pal: array of ref Image;

hr24: int;		# 0 = 12-hour AM/PM, 1 = 24-hour
bigdig: int;		# 0 = Analog + Digital split, 1 = Large Digital display

DAYS: array of string;
MONTHS: array of string;
SEGMASK: array of int;

init(ctxt: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	if(draw == nil){
		sys->fprint(sys->fildes(2), "clock: cannot load Draw: %r\n");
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
		sys->fprint(sys->fildes(2), "clock: Display.allocate failed: %r\n");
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
	math = load Math Math->PATH;
	daytime = load Daytime Daytime->PATH;

	if(d == nil || f == nil || draw == nil || math == nil || daytime == nil)
		return;

	DAYS = array[] of { "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" };
	MONTHS = array[] of { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" };
	# 7-segment bitmasks: bit0=top, bit1=tr, bit2=br, bit3=bot, bit4=bl, bit5=tl, bit6=mid
	SEGMASK = array[] of {
		16r3F,	# 0
		16r06,	# 1
		16r5B,	# 2
		16r4F,	# 3
		16r66,	# 4
		16r6D,	# 5
		16r7D,	# 6
		16r07,	# 7
		16r7F,	# 8
		16r6F,	# 9
	};

	disp = d;
	font = f;
	img = disp.image;
	img.flush(Draw->Flushoff);
	initpal(p);

	hr24 = 0;
	bigdig = 0;

	now := daytime->now();
	drawclock(now);

	tickc := chan of int;
	tpidc := chan of int;
	spawn ticker(tickc, tpidc);
	tpid := <-tpidc;

	done := 0;
	while(!done){
		alt {
		ch := <-keyc =>
			if(ch < 0 || ch == '\t' || ch == 'q' || ch == Esc){
				done = 1;
				break;
			}
			case ch {
			'a' or ' ' =>
				hr24 = !hr24;
				drawclock(daytime->now());
			'b' or '\n' or '\r' =>
				bigdig = !bigdig;
				drawclock(daytime->now());
			}
		<-tickc =>
			t := daytime->now();
			if(t != now){
				now = t;
				drawclock(now);
			}
		}
	}

	killpid(tpid);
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

drawclock(t: int)
{
	tms := daytime->local(t);
	img.draw(img.r, pal[Hbgame->P_DARKBG], nil, ZP);

	if(bigdig)
		drawdigital(tms);
	else
		drawanalog(tms);

	img.flush(Draw->Flushnow);
}

drawanalog(tms: ref Tm)
{
	# Analog face on the left (center 72, 88; radius 66)
	c := Point(72, 88);
	rad := 64;
	img.fillellipse(c, rad + 5, rad + 5, pal[Hbgame->P_GOLD], ZP);
	img.fillellipse(c, rad + 3, rad + 3, pal[Hbgame->P_NAVY], ZP);
	img.fillellipse(c, rad, rad, pal[Hbgame->P_HUD], ZP);

	for(i := 0; i < 12; i++){
		pt := circlept(c, rad - 7, 90 - i * 30);
		if(i % 3 == 0)
			img.fillellipse(pt, 3, 3, pal[Hbgame->P_YELLOW], ZP);
		else
			img.fillellipse(pt, 1, 1, pal[Hbgame->P_SILVER], ZP);
	}

	anghr := 90 - ((tms.hour % 12) * 30 + tms.min / 2);
	angmin := 90 - (tms.min * 6 + tms.sec / 10);
	angsec := 90 - tms.sec * 6;

	# Hour, minute, second hands
	img.line(c, circlept(c, (rad * 50) / 100, anghr), 0, 0, 2, pal[Hbgame->P_WHITE], ZP);
	img.line(c, circlept(c, (rad * 74) / 100, angmin), 0, 0, 1, pal[Hbgame->P_CYAN], ZP);
	img.line(c, circlept(c, (rad * 82) / 100, angsec), 0, 0, 0, pal[Hbgame->P_RED], ZP);
	img.fillellipse(c, 3, 3, pal[Hbgame->P_YELLOW], ZP);

	# Right panel: Digital readout + date + controls
	rx := 148;
	img.text((rx, 10), pal[Hbgame->P_YELLOW], ZP, font, "CLOCK");

	(hh, ampm) := fmthour(tms.hour);
	img.draw(Rect((rx - 2, 30), (217, 68)), pal[Hbgame->P_BLACK], nil, ZP);
	# Compact 7-seg HH:MM
	drawseg(rx + 2, 36, 11, 20, 2, hh / 10, pal[Hbgame->P_CYAN]);
	drawseg(rx + 16, 36, 11, 20, 2, hh % 10, pal[Hbgame->P_CYAN]);
	img.draw(Rect((rx + 30, 41), (rx + 32, 44)), pal[Hbgame->P_YELLOW], nil, ZP);
	img.draw(Rect((rx + 30, 49), (rx + 32, 52)), pal[Hbgame->P_YELLOW], nil, ZP);
	drawseg(rx + 36, 36, 11, 20, 2, tms.min / 10, pal[Hbgame->P_CYAN]);
	drawseg(rx + 50, 36, 11, 20, 2, tms.min % 10, pal[Hbgame->P_CYAN]);

	secstr := sys->sprint(":%2.2d %s", tms.sec, ampm);
	img.text((rx + 2, 74), pal[Hbgame->P_WHITE], ZP, font, secstr);

	# Date
	dow := DAYS[tms.wday % 7];
	mon := MONTHS[tms.mon % 12];
	img.text((rx, 96), pal[Hbgame->P_LIME], ZP, font, sys->sprint("%s %s %d", dow, mon, tms.mday));
	img.text((rx, 112), pal[Hbgame->P_SILVER], ZP, font, sys->sprint("%d", tms.year + 1900));

	# Hints
	img.text((rx, 134), pal[Hbgame->P_STEEL], ZP, font, "A:12/24h");
	img.text((rx, 148), pal[Hbgame->P_STEEL], ZP, font, "B:Big");
	img.text((rx, 162), pal[Hbgame->P_STEEL], ZP, font, "Sel:Ex");
}

drawdigital(tms: ref Tm)
{
	# Header
	img.draw(Rect((0, 0), (220, 20)), pal[Hbgame->P_NAVY], nil, ZP);
	img.text((8, 3), pal[Hbgame->P_YELLOW], ZP, font, "HOUSEBOY CLOCK");
	if(hr24)
		img.text((176, 3), pal[Hbgame->P_CYAN], ZP, font, "24H");
	else
		img.text((176, 3), pal[Hbgame->P_CYAN], ZP, font, "12H");

	(hh, ampm) := fmthour(tms.hour);
	# Large 7-segment display panel
	img.draw(Rect((8, 30), (212, 108)), pal[Hbgame->P_BLACK], nil, ZP);
	img.draw(Rect((8, 30), (212, 32)), pal[Hbgame->P_SLATE], nil, ZP);
	img.draw(Rect((8, 106), (212, 108)), pal[Hbgame->P_SLATE], nil, ZP);

	# HH:MM big digits (24x46, stroke 4) + smaller :SS (14x26, stroke 3)
	drawseg(16, 44, 24, 48, 4, hh / 10, pal[Hbgame->P_CYAN]);
	drawseg(46, 44, 24, 48, 4, hh % 10, pal[Hbgame->P_CYAN]);
	# Colon
	if((tms.sec & 1) == 0){
		img.draw(Rect((76, 56), (80, 61)), pal[Hbgame->P_YELLOW], nil, ZP);
		img.draw(Rect((76, 76), (80, 81)), pal[Hbgame->P_YELLOW], nil, ZP);
	}
	drawseg(86, 44, 24, 48, 4, tms.min / 10, pal[Hbgame->P_CYAN]);
	drawseg(116, 44, 24, 48, 4, tms.min % 10, pal[Hbgame->P_CYAN]);

	# Seconds (smaller) + AM/PM badge
	drawseg(152, 64, 15, 28, 3, tms.sec / 10, pal[Hbgame->P_LIME]);
	drawseg(172, 64, 15, 28, 3, tms.sec % 10, pal[Hbgame->P_LIME]);
	if(ampm != "")
		img.text((156, 42), pal[Hbgame->P_YELLOW], ZP, font, ampm);

	# Date banner
	dow := DAYS[tms.wday % 7];
	mon := MONTHS[tms.mon % 12];
	dstr := sys->sprint("%s, %s %d, %d", dow, mon, tms.mday, tms.year + 1900);
	img.text((28, 120), pal[Hbgame->P_WHITE], ZP, font, dstr);

	# Bottom bar
	img.draw(Rect((0, 154), (220, 176)), pal[Hbgame->P_HUD], nil, ZP);
	img.text((8, 158), pal[Hbgame->P_SILVER], ZP, font, "A:12/24h  B:Analog  Sel:Ex");
}

fmthour(h: int): (int, string)
{
	if(hr24)
		return (h, "");
	ampm := "AM";
	if(h >= 12)
		ampm = "PM";
	h = h % 12;
	if(h == 0)
		h = 12;
	return (h, ampm);
}

drawseg(x, y, w, h, t, d: int, c: ref Image)
{
	if(d < 0 || d > 9)
		return;
	m := SEGMASK[d];
	mid := y + (h - t) / 2;
	# top
	if(m & 16r01) img.draw(Rect((x + t, y), (x + w - t, y + t)), c, nil, ZP);
	# top-right
	if(m & 16r02) img.draw(Rect((x + w - t, y + t), (x + w, mid)), c, nil, ZP);
	# bottom-right
	if(m & 16r04) img.draw(Rect((x + w - t, mid + t), (x + w, y + h - t)), c, nil, ZP);
	# bottom
	if(m & 16r08) img.draw(Rect((x + t, y + h - t), (x + w - t, y + h)), c, nil, ZP);
	# bottom-left
	if(m & 16r10) img.draw(Rect((x, mid + t), (x + t, y + h - t)), c, nil, ZP);
	# top-left
	if(m & 16r20) img.draw(Rect((x, y + t), (x + t, mid)), c, nil, ZP);
	# middle
	if(m & 16r40) img.draw(Rect((x + t, mid), (x + w - t, mid + t)), c, nil, ZP);
}

circlept(c: Point, r, degrees: int): Point
{
	rad := real degrees * Math->Pi / 180.0;
	c.x += int (math->cos(rad) * real r);
	c.y -= int (math->sin(rad) * real r);
	return c;
}

ticker(tickc, pidc: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	for(;;){
		sys->sleep(500);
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
