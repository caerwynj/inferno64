implement Hbgame;

# HAL 9000 Voice Assistant client for HouseBoy (220x176 CMAP8 LCD)
#
# Imports an audio speaker service over 9P (discovered from /mnt/registry
# with resource=audio and preferring entries with a speaker attribute, falling
# back to auxi/rstyxd's tcp!127.0.0.1!17012 export), queries the host AI helper
# (/home/caerwyn/.local/bin/hal-ask) in HAL 9000's persona, displays the
# response on HouseBoy, and streams the text through Piper TTS (22050 Hz mono)
# straight to /n/remote/audio.

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Image, Font, Point, Rect: import draw;
include "dial.m";
	dial: Dial;
include "string.m";
	str: String;
include "keyboard.m";
include "hbgame.m";

HDRH: con 22;
STATY: con 154;
ROWY: con 26;
ROWH: con 21;

HAL_ADDR: con "tcp!127.0.0.1!17012";
REG_ADDR: con "tcp!127.0.0.1!6675";
HAL_ASK:  con "/home/caerwyn/.local/bin/hal-ask";
PIPER:    con "/home/caerwyn/.local/bin/piper";

VIEW_LIST, VIEW_RESP: con iota;

LABELS: array of string;
TOPICS: array of string;

Ev: adt {
	kind:	int;	# 0 = status, 1 = text, 2 = done
	msg:	string;
};

run(disp: ref Draw->Display, font: ref Draw->Font, pal: array of ref Draw->Image, keyc: chan of int)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	dial = load Dial Dial->PATH;
	str = load String String->PATH;

	LABELS = array[] of {
		"Network Status",
		"Current Weather",
		"Date & Time",
		"System Status",
		"Daily Briefing",
		"Pod Bay Doors",
	};
	TOPICS = array[] of {
		"network",
		"weather",
		"datetime",
		"system",
		"briefing",
		"podbay",
	};

	img := disp.image;
	sel := 0;
	view := VIEW_LIST;
	busy := 0;
	curlabel := "";
	curtext := "";
	status := "A:Ask  B/Sel:Back";
	wpid := 0;
	evc := chan of ref Ev;

	(online, peername) := probehal();
	if(online)
		status = "HAL (" + peername + ") online";
	else
		status = "Audio offline (text only)";

	drawlist(img, font, pal, sel, online, peername, status);

	for(;;){
		alt {
		ch := <-keyc =>
			if(ch < 0 || ch == '\t' || ch == 'q' || ch == Keyboard->Esc){
				if(wpid > 0)
					killpgrp(wpid);
				return;
			}
			if(view == VIEW_LIST){
				n := len LABELS;
				case ch {
				Keyboard->Up or 'k' or 'w' =>
					sel = (sel + n - 1) % n;
					drawlist(img, font, pal, sel, online, peername, LABELS[sel]);
				Keyboard->Down or 'j' or 's' =>
					sel = (sel + 1) % n;
					drawlist(img, font, pal, sel, online, peername, LABELS[sel]);
				'b' or Keyboard->Left =>
					return;
				'\n' or '\r' or 'a' or ' ' =>
					view = VIEW_RESP;
					busy = 1;
					curlabel = LABELS[sel];
					curtext = "";
					status = "Querying HAL 9000...";
					drawresp(img, font, pal, curlabel, curtext, status, 1);
					pidch := chan of int;
					spawn askworker(TOPICS[sel], nil, evc, pidch);
					wpid = <-pidch;
				}
			}else{
				case ch {
				'b' or Keyboard->Left =>
					if(wpid > 0){
						killpgrp(wpid);
						wpid = 0;
					}
					busy = 0;
					view = VIEW_LIST;
					(online, peername) = probehal();
					if(online)
						status = "HAL (" + peername + ") online";
					else
						status = "Audio offline (text only)";
					drawlist(img, font, pal, sel, online, peername, status);
				'\n' or '\r' or 'a' or ' ' =>
					if(!busy && curtext != nil){
						busy = 1;
						status = "Replaying via Piper...";
						drawresp(img, font, pal, curlabel, curtext, status, 2);
						pidch := chan of int;
						spawn askworker(nil, curtext, evc, pidch);
						wpid = <-pidch;
					}
				}
			}

		ev := <-evc =>
			if(ev == nil)
				continue;
			if(view != VIEW_RESP)
				continue;
			case ev.kind {
			0 =>
				status = ev.msg;
				phase := 1;
				if(len status >= 5 && status[0:5] == "Speak")
					phase = 2;
				drawresp(img, font, pal, curlabel, curtext, status, phase);
			1 =>
				curtext = ev.msg;
				drawresp(img, font, pal, curlabel, curtext, status, 2);
			2 =>
				busy = 0;
				wpid = 0;
				status = ev.msg;
				drawresp(img, font, pal, curlabel, curtext, status, 0);
			}
		}
	}
}

# Worker proc: runs in its own forked namespace + pgrp so mounting HAL's
# 9P audio export and running host #C commands are isolated and cleanly
# cancellable via killpgrp().
askworker(topic, replaytext: string, evc: chan of ref Ev, pidch: chan of int)
{
	sys->pctl(Sys->FORKNS | Sys->FORKFD | Sys->NEWPGRP, nil);
	pidch <-= sys->pctl(0, nil);

	ensurecmd();

	text := replaytext;
	if(text == nil){
		evc <-= ref Ev(0, "Thinking...");
		text = runhalask(topic);
		if(text == nil){
			evc <-= ref Ev(2, "AI query failed (B:Back)");
			return;
		}
		evc <-= ref Ev(1, text);
	}

	evc <-= ref Ev(0, "Importing HAL audio...");
	(ok, audpath, ctlpath, errstr) := mounthal();
	if(!ok){
		evc <-= ref Ev(2, errstr + " (B:Back)");
		return;
	}

	# Configure Pico W /dev/audioctl for HAL 9000 native 22050 Hz mono
	ctlfd := sys->open(ctlpath, Sys->OWRITE);
	if(ctlfd != nil){
		sys->fprint(ctlfd, "rate 22050\n");
		sys->fprint(ctlfd, "chans 1\n");
		sys->fprint(ctlfd, "vol 80\n");
		ctlfd = nil;
	}

	evc <-= ref Ev(0, "Speaking on HAL...");
	serr := speakpiper(text, audpath);
	sys->unmount(nil, "/n/remote");
	if(serr != nil)
		evc <-= ref Ev(2, serr + " (B:Back)");
	else
		evc <-= ref Ev(2, "A:Replay  B:Back  Sel:Exit");
}

ensurecmd()
{
	if(sys->stat("/cmd/clone").t0 < 0)
		sys->bind("#C", "/", Sys->MBEFORE);
}

readregindex(): string
{
	fd := sys->open("/mnt/registry/index", Sys->OREAD);
	if(fd != nil)
		return readall(fd);

	# Fallback: dial local registry if /mnt/registry is not mounted in this ns
	if(dial == nil)
		return nil;
	c := dial->dial(REG_ADDR, nil);
	if(c == nil)
		return nil;
	if(sys->mount(c.dfd, nil, "/mnt/registry", Sys->MREPL, "") < 0)
		return nil;
	c = nil;
	fd = sys->open("/mnt/registry/index", Sys->OREAD);
	s: string;
	if(fd != nil){
		s = readall(fd);
		fd = nil;
	}
	sys->unmount(nil, "/mnt/registry");
	return s;
}

readall(fd: ref Sys->FD): string
{
	out := "";
	buf := array[2048] of byte;
	for(;;){
		n := sys->read(fd, buf, len buf);
		if(n <= 0)
			break;
		out += string buf[0:n];
	}
	return out;
}

# Discover an audio output service from the Inferno registry.
# Prefers resource=audio entries that advertise a speaker attribute
# (skipping mic-only nodes like the webcam), falling back to HAL_ADDR.
findaudio(): (string, string)
{
	idx := readregindex();
	bestaddr := "";
	bestname := "";
	bestscore := 0;

	if(idx != nil && str != nil){
		(nil, lines) := sys->tokenize(idx, "\n");
		for(; lines != nil; lines = tl lines){
			toks := str->unquoted(hd lines);
			if(toks == nil)
				continue;
			addr := hd toks;
			toks = tl toks;
			is_audio := 0;
			has_speaker := 0;
			has_mic := 0;
			sname := "audio";
			while(toks != nil && tl toks != nil){
				k := hd toks;
				v := hd tl toks;
				toks = tl tl toks;
				if(k == "resource" && v == "audio")
					is_audio = 1;
				else if(k == "speaker" && v != nil && v != "none")
					has_speaker = 1;
				else if(k == "mic")
					has_mic = 1;
				else if(k == "sysname" && v != nil)
					sname = v;
			}
			if(!is_audio)
				continue;
			score := 1;
			if(has_speaker)
				score = 3;
			else if(!has_mic)
				score = 2;
			if(score > bestscore){
				bestscore = score;
				bestaddr = addr;
				bestname = sname;
			}
		}
	}

	if(bestaddr != "")
		return (bestaddr, bestname);
	return (HAL_ADDR, "hal");
}

probehal(): (int, string)
{
	if(dial == nil)
		return (0, "");
	(addr, peer) := findaudio();
	c := dial->dial(addr, nil);
	if(c == nil && addr != HAL_ADDR){
		addr = HAL_ADDR;
		peer = "hal";
		c = dial->dial(addr, nil);
	}
	if(c == nil)
		return (0, "");
	# Quick check succeeds; close without mounting in main namespace
	c = nil;
	return (1, peer);
}

mounthal(): (int, string, string, string)
{
	if(dial == nil)
		return (0, nil, nil, "No Dial module");
	(addr, nil) := findaudio();
	c := dial->dial(addr, nil);
	if(c == nil && addr != HAL_ADDR)
		c = dial->dial(HAL_ADDR, nil);
	if(c == nil)
		return (0, nil, nil, "Audio offline");
	if(sys->mount(c.dfd, nil, "/n/remote", Sys->MREPL, "") < 0)
		return (0, nil, nil, "9P mount failed");
	c = nil;

	if(sys->stat("/n/remote/audio").t0 >= 0)
		return (1, "/n/remote/audio", "/n/remote/audioctl", nil);
	if(sys->stat("/n/remote/dev/audio").t0 >= 0)
		return (1, "/n/remote/dev/audio", "/n/remote/dev/audioctl", nil);
	sys->unmount(nil, "/n/remote");
	return (0, nil, nil, "No /audio on peer");
}

runhalask(topic: string): string
{
	cfd := sys->open("/cmd/clone", Sys->ORDWR);
	if(cfd == nil)
		return nil;
	idbuf := array[32] of byte;
	n := sys->read(cfd, idbuf, len idbuf);
	if(n <= 0)
		return nil;
	dir := "/cmd/" + trimstr(string idbuf[0:n]);

	sys->fprint(cfd, "killonclose");
	args := HAL_ASK :: topic :: nil;
	if(sys->fprint(cfd, "exec %s", str->quoted(args)) < 0)
		return nil;

	# Open and immediately close OWRITE end so child receives stdin EOF
	tocmd := sys->open(dir + "/data", Sys->OWRITE);
	tocmd = nil;

	fromcmd := sys->open(dir + "/data", Sys->OREAD);
	if(fromcmd == nil)
		return nil;
	errcmd := sys->open(dir + "/stderr", Sys->OREAD);
	if(errcmd != nil)
		spawn drain(errcmd);

	out := "";
	buf := array[1024] of byte;
	for(;;){
		nr := sys->read(fromcmd, buf, len buf);
		if(nr <= 0)
			break;
		out += string buf[0:nr];
	}
	return trimstr(out);
}

speakpiper(text, audpath: string): string
{
	audfd := sys->open(audpath, Sys->OWRITE);
	if(audfd == nil)
		return "Open audio failed";

	cfd := sys->open("/cmd/clone", Sys->ORDWR);
	if(cfd == nil)
		return "No /cmd/clone";
	idbuf := array[32] of byte;
	n := sys->read(cfd, idbuf, len idbuf);
	if(n <= 0)
		return "Read /cmd/clone failed";
	dir := "/cmd/" + trimstr(string idbuf[0:n]);

	sys->fprint(cfd, "killonclose");
	args := PIPER :: "--output-raw" :: nil;
	if(sys->fprint(cfd, "exec %s", str->quoted(args)) < 0)
		return "Exec piper failed";

	tocmd := sys->open(dir + "/data", Sys->OWRITE);
	fromcmd := sys->open(dir + "/data", Sys->OREAD);
	errcmd := sys->open(dir + "/stderr", Sys->OREAD);
	if(tocmd == nil || fromcmd == nil)
		return "Open piper data failed";
	if(errcmd != nil)
		spawn drain(errcmd);

	# Write text and close stdin so Piper synthesizes and exits cleanly
	tb := array of byte (text + "\n");
	sys->write(tocmd, tb, len tb);
	tocmd = nil;

	buf := array[4096] of byte;
	for(;;){
		nr := sys->read(fromcmd, buf, len buf);
		if(nr <= 0)
			break;
		if(sys->write(audfd, buf, nr) < 0)
			return "Audio write error";
	}
	audfd = nil;
	return nil;
}

drain(fd: ref Sys->FD)
{
	buf := array[512] of byte;
	while(sys->read(fd, buf, len buf) > 0)
		;
}

killpgrp(pid: int)
{
	if(pid <= 0)
		return;
	fd := sys->open(sys->sprint("/prog/%d/ctl", pid), Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "killgrp");
}

trimstr(s: string): string
{
	if(s == nil)
		return nil;
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r'))
		i++;
	j := len s;
	while(j > i && (s[j-1] == ' ' || s[j-1] == '\t' || s[j-1] == '\n' || s[j-1] == '\r'))
		j--;
	return s[i:j];
}

# --- Drawing routines (220x176 CMAP8, shared Font & Palette) ---

drawhaleye(img: ref Image, pal: array of ref Image, cx, cy, rad, glow: int)
{
	img.fillellipse((cx, cy), rad+2, rad+2, pal[Hbgame->P_SILVER], (0, 0));
	img.fillellipse((cx, cy), rad, rad, pal[Hbgame->P_BLACK], (0, 0));
	if(glow == 0){
		img.fillellipse((cx, cy), rad-3, rad-3, pal[Hbgame->P_CRIMSON], (0, 0));
		img.fillellipse((cx, cy), 2, 2, pal[Hbgame->P_RED], (0, 0));
	}else if(glow == 1){
		img.fillellipse((cx, cy), rad-2, rad-2, pal[Hbgame->P_CRIMSON], (0, 0));
		img.fillellipse((cx, cy), rad-5, rad-5, pal[Hbgame->P_RED], (0, 0));
		img.fillellipse((cx, cy), 2, 2, pal[Hbgame->P_ORANGE], (0, 0));
	}else{
		img.fillellipse((cx, cy), rad-1, rad-1, pal[Hbgame->P_RED], (0, 0));
		img.fillellipse((cx, cy), rad-4, rad-4, pal[Hbgame->P_ORANGE], (0, 0));
		img.fillellipse((cx, cy), 2, 2, pal[Hbgame->P_YELLOW], (0, 0));
	}
}

drawlist(img: ref Image, font: ref Font, pal: array of ref Image, sel, online: int, peername, status: string)
{
	w := img.r.dx();
	h := img.r.dy();

	img.flush(Draw->Flushoff);
	img.draw(img.r, pal[Hbgame->P_BLACK], nil, (0, 0));

	# Header
	img.draw(Rect((0, 0), (w, HDRH-1)), pal[Hbgame->P_HUD], nil, (0, 0));
	img.draw(Rect((0, HDRH-1), (w, HDRH)), pal[Hbgame->P_CRIMSON], nil, (0, 0));
	drawhaleye(img, pal, 13, 10, 6, online);
	img.text((26, 4), pal[Hbgame->P_WHITE], (0, 0), font, "HAL 9000");
	if(online){
		img.fillellipse((w - 58, 11), 3, 3, pal[Hbgame->P_LIME], (0, 0));
		img.text((w - 50, 4), pal[Hbgame->P_LIME], (0, 0), font, "AUDIO");
	}else{
		img.fillellipse((w - 58, 11), 3, 3, pal[Hbgame->P_SLATE], (0, 0));
		img.text((w - 50, 4), pal[Hbgame->P_SLATE], (0, 0), font, "LOCAL");
	}

	# Prompt rows
	for(i := 0; i < len LABELS; i++){
		ry := ROWY + i * ROWH;
		if(i == sel){
			img.draw(Rect((4, ry), (w-4, ry+ROWH-2)), pal[Hbgame->P_CRIMSON], nil, (0, 0));
			img.text((10, ry+3), pal[Hbgame->P_WHITE], (0, 0), font, "> " + LABELS[i]);
		}else{
			img.text((10, ry+3), pal[Hbgame->P_SILVER], (0, 0), font, "  " + LABELS[i]);
		}
	}

	# Status bar
	img.draw(Rect((0, STATY), (w, STATY+1)), pal[Hbgame->P_CRIMSON], nil, (0, 0));
	img.draw(Rect((0, STATY+1), (w, h)), pal[Hbgame->P_HUD], nil, (0, 0));
	img.text((8, STATY+4), pal[Hbgame->P_YELLOW], (0, 0), font, status);

	img.flush(Draw->Flushnow);
}

drawresp(img: ref Image, font: ref Font, pal: array of ref Image, label, text, status: string, glow: int)
{
	w := img.r.dx();
	h := img.r.dy();

	img.flush(Draw->Flushoff);
	img.draw(img.r, pal[Hbgame->P_BLACK], nil, (0, 0));

	# Header
	img.draw(Rect((0, 0), (w, HDRH-1)), pal[Hbgame->P_HUD], nil, (0, 0));
	img.draw(Rect((0, HDRH-1), (w, HDRH)), pal[Hbgame->P_CRIMSON], nil, (0, 0));
	drawhaleye(img, pal, 13, 10, 6, glow);
	img.text((26, 4), pal[Hbgame->P_WHITE], (0, 0), font, "HAL / " + label);

	if(text == nil){
		# Centered big HAL 9000 eye while thinking
		drawhaleye(img, pal, w/2, 82, 24, glow);
		img.text((w/2 - font.width(status)/2, 118), pal[Hbgame->P_SILVER], (0, 0), font, status);
	}else{
		# Word-wrap text into up to 7 lines inside (8, 28) .. (w-8, STATY-4)
		lines := wraptext(font, text, w - 16, 7);
		y := 28;
		for(i := 0; i < len lines; i++){
			img.text((8, y), pal[Hbgame->P_WHITE], (0, 0), font, lines[i]);
			y += 17;
		}
	}

	# Status bar
	img.draw(Rect((0, STATY), (w, STATY+1)), pal[Hbgame->P_CRIMSON], nil, (0, 0));
	img.draw(Rect((0, STATY+1), (w, h)), pal[Hbgame->P_HUD], nil, (0, 0));
	img.text((8, STATY+4), pal[Hbgame->P_YELLOW], (0, 0), font, status);

	img.flush(Draw->Flushnow);
}

wraptext(font: ref Font, s: string, maxw, maxlines: int): array of string
{
	(nil, words) := sys->tokenize(s, " \t\r\n");
	out := array[maxlines] of string;
	n := 0;
	cur := "";
	for(; words != nil && n < maxlines; words = tl words){
		w := hd words;
		cand := w;
		if(cur != "")
			cand = cur + " " + w;
		if(cur != "" && font.width(cand) > maxw){
			out[n++] = cur;
			cur = w;
		}else{
			cur = cand;
		}
	}
	if(cur != "" && n < maxlines)
		out[n++] = cur;
	return out[0:n];
}
