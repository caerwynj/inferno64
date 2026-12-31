implement Hbmenu;

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Image, Font, Point, Rect: import draw;
include "hbgame.m";
include "keyboard.m";

Hbmenu: module
{
	init:	fn(ctxt: ref Draw->Context, argv: list of string);
};

MAXITEMS: con 6;
HDRH: con 22;
STATY: con 154;
ROWY: con 25;
ROWH: con 21;

MENU_MAIN, MENU_GAMES: con iota;

MAIN_ITEMS: array of string;
GAME_ITEMS: array of string;
GAME_PATHS: array of string;
# { bg, fg, hdrbg, hdrfg, selbg, selfg, statbg, statfg, line }
THEMES: array of array of int;

init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;

	if(draw == nil){
		sys->fprint(sys->fildes(2), "hbmenu: cannot load Draw: %r\n");
		return;
	}

	MAIN_ITEMS = array[] of {
		"Games >",
		"HAL 9000",
		"Clock",
		"Stopwatch",
		"System Info",
		"Button Tester",
		"Cycle Theme",
		"Quit",
	};

	GAME_ITEMS = array[] of {
		"HouseQuest",
		"Tetris",
		"Snake",
		"Sweeper",
		"Reversi",
		"Connect 4",
		".. Back",
	};

	GAME_PATHS = array[] of {
		"/dis/houseboy/housequest.dis",
		"/dis/houseboy/tetris.dis",
		"/dis/houseboy/snake.dis",
		"/dis/houseboy/sweeper.dis",
		"/dis/houseboy/reversi.dis",
		"/dis/houseboy/c4.dis",
	};

	THEMES = array[] of {
		array[] of {
			Hbgame->P_DARKBG, Hbgame->P_WHITE,
			Hbgame->P_NAVY,   Hbgame->P_WHITE,
			Hbgame->P_CYAN,   Hbgame->P_BLACK,
			Hbgame->P_HUD,    Hbgame->P_YELLOW,
			Hbgame->P_SLATE,
		},
		array[] of {
			Hbgame->P_BLACK,  Hbgame->P_LIME,
			Hbgame->P_FOREST, Hbgame->P_LIME,
			Hbgame->P_GREEN,  Hbgame->P_BLACK,
			Hbgame->P_FOREST, Hbgame->P_YELLOW,
			Hbgame->P_GREEN,
		},
		array[] of {
			Hbgame->P_HUD,    Hbgame->P_WHITE,
			Hbgame->P_VIOLET, Hbgame->P_BLACK,
			Hbgame->P_ORANGE, Hbgame->P_BLACK,
			Hbgame->P_NAVY,   Hbgame->P_YELLOW,
			Hbgame->P_STEEL,
		},
	};

	display := Display.allocate(nil);
	if(display == nil)
		display = Display.allocate("/mnt/term/dev");
	if(display == nil){
		sys->fprint(sys->fildes(2), "hbmenu: Display.allocate failed: %r\n");
		return;
	}

	img := display.image;
	w := img.r.dx();
	h := img.r.dy();

	# Allocate ONE Font and ONE 24-color CMAP8-native palette shared across
	# hbmenu and all games/tools (zero per-launch SRAM growth on RP2040).
	font := Font.open(display, "*default*");
	if(font == nil){
		sys->fprint(sys->fildes(2), "hbmenu: Font.open failed: %r\n");
		return;
	}
	pal := allocpal(display);
	if(pal == nil){
		sys->fprint(sys->fildes(2), "hbmenu: allocpal failed: %r\n");
		return;
	}

	menu := MENU_MAIN;
	sel := 0;
	topidx := 0;
	theme := 0;
	btntest := 0;
	status := "Up/Dn:Move  A/Start:OK";

	drawmenu(img, font, pal, theme, menu, sel, topidx, status);

	keyc := chan of int;
	kfd := openkbd();
	if(kfd == nil){
		drawstatus(img, font, pal, theme, "No /dev/keyboard");
		return;
	}
	kpidc := chan of int;
	spawn kbdreader(kfd, keyc, kpidc);
	kbdpid := <-kpidc;

	for(;;){
		ch := <-keyc;
		if(ch < 0)
			break;

		if(btntest){
			if(ch == 'b' || ch == '\t' || ch == 'q' || ch == Keyboard->Esc){
				btntest = 0;
				status = "Up/Dn:Move  A/Start:OK";
			} else {
				status = "Key: " + keyname(ch) + "  (B=Back)";
			}
			drawstatus(img, font, pal, theme, status);
			continue;
		}

		items := curitems(menu);
		nitems := len items;

		case ch {
		Keyboard->Up or 'k' or 'w' =>
			old := sel;
			oldtop := topidx;
			sel = (sel + nitems - 1) % nitems;
			topidx = clamptop(sel, topidx, nitems);
			status = items[sel];
			if(topidx != oldtop)
				drawmenu(img, font, pal, theme, menu, sel, topidx, status);
			else
				updaterows(img, font, pal, theme, menu, old, sel, topidx, status);
		Keyboard->Down or 'j' or 's' =>
			old := sel;
			oldtop := topidx;
			sel = (sel + 1) % nitems;
			topidx = clamptop(sel, topidx, nitems);
			status = items[sel];
			if(topidx != oldtop)
				drawmenu(img, font, pal, theme, menu, sel, topidx, status);
			else
				updaterows(img, font, pal, theme, menu, old, sel, topidx, status);
		Keyboard->Left =>
			if(menu == MENU_GAMES){
				menu = MENU_MAIN;
				sel = 0;
				topidx = 0;
				status = "Up/Dn:Move  A/Start:OK";
			} else {
				theme = (theme + len THEMES - 1) % len THEMES;
				status = sys->sprint("Theme %d/%d", theme+1, len THEMES);
			}
			drawmenu(img, font, pal, theme, menu, sel, topidx, status);
		Keyboard->Right =>
			if(menu == MENU_MAIN && sel == 0){
				menu = MENU_GAMES;
				sel = 0;
				topidx = 0;
				status = "A/Start:Play  Sel:Exit";
			} else {
				theme = (theme + 1) % len THEMES;
				status = sys->sprint("Theme %d/%d", theme+1, len THEMES);
			}
			drawmenu(img, font, pal, theme, menu, sel, topidx, status);
		'\t' =>
			if(menu == MENU_GAMES){
				menu = MENU_MAIN;
				sel = 0;
				topidx = 0;
				status = "Up/Dn:Move  A/Start:OK";
				drawmenu(img, font, pal, theme, menu, sel, topidx, status);
			} else {
				old := sel;
				oldtop := topidx;
				sel = (sel + 1) % nitems;
				topidx = clamptop(sel, topidx, nitems);
				status = items[sel];
				if(topidx != oldtop)
					drawmenu(img, font, pal, theme, menu, sel, topidx, status);
				else
					updaterows(img, font, pal, theme, menu, old, sel, topidx, status);
			}
		'b' =>
			if(menu == MENU_GAMES){
				menu = MENU_MAIN;
				sel = 0;
				topidx = 0;
				status = "Up/Dn:Move  A/Start:OK";
				drawmenu(img, font, pal, theme, menu, sel, topidx, status);
			} else {
				status = "Up/Dn:Move  A/Start:OK";
				drawstatus(img, font, pal, theme, status);
			}
		'\n' or '\r' or 'a' or ' ' =>
			if(menu == MENU_MAIN){
				case sel {
				0 =>
					menu = MENU_GAMES;
					sel = 0;
					topidx = 0;
					status = "A/Start:Play  Sel:Exit";
					drawmenu(img, font, pal, theme, menu, sel, topidx, status);
				1 =>
					drawstatus(img, font, pal, theme, "Loading HAL 9000...");
					gerr := launchgame(display, font, pal, keyc, "/dis/houseboy/hal.dis");
					if(gerr != nil) status = gerr;
					else status = "Up/Dn:Move  A/Start:OK";
					drawmenu(img, font, pal, theme, menu, sel, topidx, status);
				2 =>
					drawstatus(img, font, pal, theme, "Loading Clock...");
					gerr := launchgame(display, font, pal, keyc, "/dis/houseboy/clock.dis");
					if(gerr != nil) status = gerr;
					else status = "Up/Dn:Move  A/Start:OK";
					drawmenu(img, font, pal, theme, menu, sel, topidx, status);
				3 =>
					drawstatus(img, font, pal, theme, "Loading Stopwatch...");
					gerr := launchgame(display, font, pal, keyc, "/dis/houseboy/stopwatch.dis");
					if(gerr != nil) status = gerr;
					else status = "Up/Dn:Move  A/Start:OK";
					drawmenu(img, font, pal, theme, menu, sel, topidx, status);
				4 =>
					status = sysinfo(w, h);
					drawstatus(img, font, pal, theme, status);
				5 =>
					btntest = 1;
					status = "Press any key (B=Back)";
					drawstatus(img, font, pal, theme, status);
				6 =>
					theme = (theme + 1) % len THEMES;
					status = sys->sprint("Theme %d/%d", theme+1, len THEMES);
					drawmenu(img, font, pal, theme, menu, sel, topidx, status);
				7 =>
					drawstatus(img, font, pal, theme, "Bye!");
					killpid(kbdpid);
					return;
				}
			} else {
				if(sel < len GAME_PATHS){
					drawstatus(img, font, pal, theme, "Loading " + GAME_ITEMS[sel] + "...");
					gerr := launchgame(display, font, pal, keyc, GAME_PATHS[sel]);
					if(gerr != nil)
						status = gerr;
					else
						status = "A/Start:Play  B:Back";
					drawmenu(img, font, pal, theme, menu, sel, topidx, status);
				} else {
					menu = MENU_MAIN;
					sel = 0;
					topidx = 0;
					status = "Up/Dn:Move  A/Start:OK";
					drawmenu(img, font, pal, theme, menu, sel, topidx, status);
				}
			}
		'q' or Keyboard->Esc =>
			killpid(kbdpid);
			return;
		* =>
			status = "Key: " + keyname(ch);
			drawstatus(img, font, pal, theme, status);
		}
	}

	killpid(kbdpid);
}

curitems(menu: int): array of string
{
	if(menu == MENU_GAMES)
		return GAME_ITEMS;
	return MAIN_ITEMS;
}

clamptop(sel, topidx, nitems: int): int
{
	if(nitems <= MAXITEMS)
		return 0;
	if(sel < topidx)
		topidx = sel;
	if(sel >= topidx + MAXITEMS)
		topidx = sel - MAXITEMS + 1;
	if(topidx < 0)
		topidx = 0;
	if(topidx > nitems - MAXITEMS)
		topidx = nitems - MAXITEMS;
	return topidx;
}

drawmenu(img: ref Image, font: ref Font, pal: array of ref Image, theme, menu, sel, topidx: int, status: string)
{
	th := THEMES[theme];
	w := img.r.dx();
	h := img.r.dy();
	items := curitems(menu);
	nitems := len items;

	img.flush(Draw->Flushoff);
	img.draw(img.r, pal[th[0]], nil, (0, 0));

	# Header bar + scroll indicator
	hdr := "HOUSEBOY MENU";
	if(menu == MENU_GAMES)
		hdr = "HOUSEBOY / GAMES";
	img.draw(Rect((0, 0), (w, HDRH-1)), pal[th[2]], nil, (0, 0));
	img.draw(Rect((0, HDRH-1), (w, HDRH)), pal[th[8]], nil, (0, 0));
	img.text((8, 4), pal[th[3]], (0, 0), font, hdr);
	if(nitems > MAXITEMS){
		ind := "";
		if(topidx > 0) ind += "^";
		if(topidx + MAXITEMS < nitems) ind += "v";
		img.text((w - 22, 4), pal[th[7]], (0, 0), font, ind);
	}

	# Visible menu rows
	for(v := 0; v < MAXITEMS; v++){
		idx := topidx + v;
		if(idx < nitems)
			drawrow(img, font, pal, th, v, items[idx], idx == sel);
	}

	# Status bar
	img.draw(Rect((0, STATY), (w, STATY+1)), pal[th[8]], nil, (0, 0));
	img.draw(Rect((0, STATY+1), (w, h)), pal[th[6]], nil, (0, 0));
	img.text((8, STATY+4), pal[th[7]], (0, 0), font, status);

	img.flush(Draw->Flushnow);
}

drawrow(img: ref Image, font: ref Font, pal: array of ref Image, th: array of int, vrow: int, label: string, selected: int)
{
	w := img.r.dx();
	ry := ROWY + vrow * ROWH;
	if(selected){
		img.draw(Rect((4, ry), (w-4, ry+ROWH-2)), pal[th[4]], nil, (0, 0));
		img.text((10, ry+3), pal[th[5]], (0, 0), font, "> " + label);
	} else {
		img.draw(Rect((4, ry), (w-4, ry+ROWH-2)), pal[th[0]], nil, (0, 0));
		img.text((10, ry+3), pal[th[1]], (0, 0), font, "  " + label);
	}
}

updaterows(img: ref Image, font: ref Font, pal: array of ref Image, theme, menu, oldsel, sel, topidx: int, status: string)
{
	th := THEMES[theme];
	items := curitems(menu);
	w := img.r.dx();
	h := img.r.dy();

	img.flush(Draw->Flushoff);
	ov := oldsel - topidx;
	if(ov >= 0 && ov < MAXITEMS && oldsel >= 0 && oldsel < len items)
		drawrow(img, font, pal, th, ov, items[oldsel], 0);
	nv := sel - topidx;
	if(nv >= 0 && nv < MAXITEMS && sel >= 0 && sel < len items)
		drawrow(img, font, pal, th, nv, items[sel], 1);
	img.draw(Rect((0, STATY+1), (w, h)), pal[th[6]], nil, (0, 0));
	img.text((8, STATY+4), pal[th[7]], (0, 0), font, status);
	img.flush(Draw->Flushnow);
}

drawstatus(img: ref Image, font: ref Font, pal: array of ref Image, theme: int, status: string)
{
	th := THEMES[theme];
	w := img.r.dx();
	h := img.r.dy();

	img.flush(Draw->Flushoff);
	img.draw(Rect((0, STATY+1), (w, h)), pal[th[6]], nil, (0, 0));
	img.text((8, STATY+4), pal[th[7]], (0, 0), font, status);
	img.flush(Draw->Flushnow);
}

allocpal(disp: ref Display): array of ref Image
{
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
	pal := array[Hbgame->NPAL] of ref Image;
	r := Rect((0, 0), (1, 1));
	chans := disp.image.chans;
	for(i := 0; i < Hbgame->NPAL; i++){
		pal[i] = disp.newimage(r, chans, 1, rgba[i]);
		if(pal[i] == nil){
			sys->fprint(sys->fildes(2), "hbmenu: pal[%d] alloc failed: %r\n", i);
			return nil;
		}
	}
	return pal;
}

launchgame(display: ref Display, font: ref Font, pal: array of ref Image, keyc: chan of int, path: string): string
{
	mod := load Hbgame path;
	if(mod == nil){
		e := sys->sprint("Load err: %r");
		sys->fprint(sys->fildes(2), "hbmenu: %s (%s)\n", e, path);
		return e;
	}

	done := chan of string;
	spawn runchild(mod, display, font, pal, keyc, done);
	return <-done;
}

runchild(mod: Hbgame, display: ref Display, font: ref Font, pal: array of ref Image, keyc: chan of int, done: chan of string)
{
	err: string;
	{
		mod->run(display, font, pal, keyc);
	} exception e {
	"*" =>
		err = "Err: " + e;
		sys->fprint(sys->fildes(2), "hbmenu: game exception: %s\n", e);
	}
	display.image.flush(Draw->Flushon);
	done <-= err;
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

sysinfo(w, h: int): string
{
	name := readfirst("/dev/sysname");
	if(name == "")
		name = "inferno";
	return sys->sprint("%s %dx%d", name, w, h);
}

readfirst(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return "";
	b := array[64] of byte;
	n := sys->read(fd, b, len b);
	if(n <= 0)
		return "";
	s := string b[0:n];
	while(len s > 0 && (s[len s - 1] == '\n' || s[len s - 1] == '\r'))
		s = s[0:len s - 1];
	return s;
}

keyname(ch: int): string
{
	case ch {
	Keyboard->Up =>		return "UP";
	Keyboard->Down =>	return "DOWN";
	Keyboard->Left =>	return "LEFT";
	Keyboard->Right =>	return "RIGHT";
	'\n' or '\r' =>		return "START";
	'\t' =>			return "SELECT";
	'a' =>			return "A";
	'b' =>			return "B";
	Keyboard->Esc =>	return "ESC";
	* =>
		if(ch >= 16r20 && ch < 16r7f)
			return sys->sprint("'%c'", ch);
		return sys->sprint("0x%x", ch);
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
