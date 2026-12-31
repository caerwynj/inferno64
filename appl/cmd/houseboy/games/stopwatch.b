# Adapted from Inferno /appl/wm/stopwatch.b
# for HouseBoy (220x176 landscape LCD, D-pad + A/B/Start/Select).
implement StopWatch;

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Image, Font, Point, Rect: import draw;
include "keyboard.m";
	Up, Down, Left, Right, Esc: import Keyboard;
include "hbgame.m";

StopWatch: module
{
	init:	fn(ctxt: ref Draw->Context, argv: list of string);
	run:	fn(d: ref Draw->Display, f: ref Draw->Font, pal: array of ref Draw->Image, keyc: chan of int);
};

ZP: con Point(0, 0);
NSPLITS: con 3;

disp: ref Display;
img: ref Image;
font: ref Font;
pal: array of ref Image;

running: int;
base_ms: int;		# accumulated ms while paused
start_ms: int;		# sys->millisec() when started
splits: array of int;	# recorded split times in ms (Time1, Time2, Time3)
curslot: int;		# selected split slot 0..2

SEGMASK: array of int;

init(ctxt: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	if(draw == nil){
		sys->fprint(sys->fildes(2), "stopwatch: cannot load Draw: %r\n");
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
		sys->fprint(sys->fildes(2), "stopwatch: Display.allocate failed: %r\n");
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
	if(d == nil || f == nil || draw == nil)
		return;

	SEGMASK = array[] of {
		16r3F, 16r06, 16r5B, 16r4F, 16r66,
		16r6D, 16r7D, 16r07, 16r7F, 16r6F,
	};

	disp = d;
	font = f;
	img = disp.image;
	img.flush(Draw->Flushoff);
	initpal(p);

	running = 0;
	base_ms = 0;
	start_ms = 0;
	splits = array[NSPLITS] of { * => 0 };
	curslot = 0;

	drawall();

	tickc := chan of int;
	tpid := 0;

	done := 0;
	while(!done){
		alt {
		ch := <-keyc =>
			if(ch < 0 || ch == '\t' || ch == 'q' || ch == Esc){
				done = 1;
				break;
			}
			case ch {
			'a' or ' ' or '\n' or '\r' =>
				if(running){
					base_ms = elapsedms();
					running = 0;
					if(tpid > 0){
						killpid(tpid);
						tpid = 0;
					}
				} else {
					start_ms = sys->millisec();
					running = 1;
					tpidc := chan of int;
					spawn ticker(tickc, tpidc);
					tpid = <-tpidc;
				}
				drawhdr();
				drawtime();
				img.flush(Draw->Flushnow);
			'b' =>
				# Record current elapsed time into selected split slot & advance
				splits[curslot] = elapsedms();
				curslot = (curslot + 1) % NSPLITS;
				drawsplits();
				img.flush(Draw->Flushnow);
			Up or 'w' or 'k' =>
				curslot = (curslot + NSPLITS - 1) % NSPLITS;
				drawsplits();
				img.flush(Draw->Flushnow);
			Down or 's' or 'j' =>
				curslot = (curslot + 1) % NSPLITS;
				drawsplits();
				img.flush(Draw->Flushnow);
			Left or 'r' =>
				# Reset timer (and clear splits if already stopped at 0)
				if(running){
					base_ms = 0;
					start_ms = sys->millisec();
				} else {
					if(base_ms == 0){
						for(i := 0; i < NSPLITS; i++)
							splits[i] = 0;
						curslot = 0;
					}
					base_ms = 0;
				}
				drawhdr();
				drawtime();
				drawsplits();
				img.flush(Draw->Flushnow);
			}
		<-tickc =>
			if(running){
				drawtime();
				img.flush(Draw->Flushnow);
			}
		}
	}

	if(tpid > 0)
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

elapsedms(): int
{
	if(!running)
		return base_ms;
	d := sys->millisec() - start_ms;
	if(d < 0)
		d = 0;
	return base_ms + d;
}

splitparts(ms: int): (int, int, int, int)
{
	tenths := (ms / 100) % 10;
	tot := ms / 1000;
	sec := tot % 60;
	min := (tot / 60) % 60;
	hr := tot / 3600;
	return (hr, min, sec, tenths);
}

fmtms(ms: int): string
{
	(hr, min, sec, tenths) := splitparts(ms);
	return sys->sprint("%d:%2.2d:%2.2d.%d", hr, min, sec, tenths);
}

drawall()
{
	img.draw(img.r, pal[Hbgame->P_DARKBG], nil, ZP);
	drawhdr();
	drawtime();
	drawsplits();
	img.draw(Rect((0, 154), (220, 155)), pal[Hbgame->P_SLATE], nil, ZP);
	img.draw(Rect((0, 155), (220, 176)), pal[Hbgame->P_HUD], nil, ZP);
	img.text((6, 158), pal[Hbgame->P_SILVER], ZP, font, "A:Go B:Lap L:Rst Sel:Ex");
	img.flush(Draw->Flushnow);
}

drawhdr()
{
	img.draw(Rect((0, 0), (220, 20)), pal[Hbgame->P_NAVY], nil, ZP);
	img.text((8, 3), pal[Hbgame->P_YELLOW], ZP, font, "STOPWATCH");
	if(running)
		img.text((152, 3), pal[Hbgame->P_LIME], ZP, font, "RUNNING");
	else if(base_ms > 0)
		img.text((158, 3), pal[Hbgame->P_YELLOW], ZP, font, "PAUSED");
	else
		img.text((164, 3), pal[Hbgame->P_SILVER], ZP, font, "READY");
}

drawtime()
{
	ms := elapsedms();
	(hr, min, sec, tenths) := splitparts(ms);

	img.draw(Rect((8, 25), (212, 76)), pal[Hbgame->P_BLACK], nil, ZP);
	img.draw(Rect((8, 25), (212, 27)), pal[Hbgame->P_SLATE], nil, ZP);
	img.draw(Rect((8, 74), (212, 76)), pal[Hbgame->P_SLATE], nil, ZP);

	dc := pal[Hbgame->P_WHITE];
	if(running)
		dc = pal[Hbgame->P_CYAN];
	else if(base_ms > 0)
		dc = pal[Hbgame->P_YELLOW];

	# H:MM:SS.t in crisp 7-segment digits
	drawseg(16, 33, 18, 34, 3, hr % 10, dc);
	img.draw(Rect((38, 42), (41, 45)), pal[Hbgame->P_SILVER], nil, ZP);
	img.draw(Rect((38, 56), (41, 59)), pal[Hbgame->P_SILVER], nil, ZP);

	drawseg(46, 33, 18, 34, 3, min / 10, dc);
	drawseg(69, 33, 18, 34, 3, min % 10, dc);
	img.draw(Rect((91, 42), (94, 45)), pal[Hbgame->P_SILVER], nil, ZP);
	img.draw(Rect((91, 56), (94, 59)), pal[Hbgame->P_SILVER], nil, ZP);

	drawseg(99, 33, 18, 34, 3, sec / 10, dc);
	drawseg(122, 33, 18, 34, 3, sec % 10, dc);

	# Decimal point + tenths digit
	img.draw(Rect((145, 63), (149, 67)), pal[Hbgame->P_YELLOW], nil, ZP);
	drawseg(154, 43, 14, 24, 3, tenths, pal[Hbgame->P_LIME]);
}

drawsplits()
{
	img.draw(Rect((8, 82), (212, 150)), pal[Hbgame->P_DARKBG], nil, ZP);
	for(i := 0; i < NSPLITS; i++){
		ry := 84 + i * 21;
		bg := pal[Hbgame->P_HUD];
		fg := pal[Hbgame->P_WHITE];
		lbl := pal[Hbgame->P_SILVER];
		if(i == curslot){
			bg = pal[Hbgame->P_SLATE];
			lbl = pal[Hbgame->P_YELLOW];
		}
		img.draw(Rect((8, ry), (212, ry + 19)), bg, nil, ZP);
		prefix := "  ";
		if(i == curslot)
			prefix = "> ";
		img.text((14, ry + 3), lbl, ZP, font, sys->sprint("%sTime %d", prefix, i + 1));
		img.text((112, ry + 3), fg, ZP, font, fmtms(splits[i]));
	}
}

drawseg(x, y, w, h, t, d: int, c: ref Image)
{
	if(d < 0 || d > 9)
		return;
	m := SEGMASK[d];
	mid := y + (h - t) / 2;
	if(m & 16r01) img.draw(Rect((x + t, y), (x + w - t, y + t)), c, nil, ZP);
	if(m & 16r02) img.draw(Rect((x + w - t, y + t), (x + w, mid)), c, nil, ZP);
	if(m & 16r04) img.draw(Rect((x + w - t, mid + t), (x + w, y + h - t)), c, nil, ZP);
	if(m & 16r08) img.draw(Rect((x + t, y + h - t), (x + w - t, y + h)), c, nil, ZP);
	if(m & 16r10) img.draw(Rect((x, mid + t), (x + t, y + h - t)), c, nil, ZP);
	if(m & 16r20) img.draw(Rect((x, y + t), (x + t, mid)), c, nil, ZP);
	if(m & 16r40) img.draw(Rect((x + t, mid), (x + w - t, mid + t)), c, nil, ZP);
}

ticker(tickc, pidc: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	for(;;){
		sys->sleep(100);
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
