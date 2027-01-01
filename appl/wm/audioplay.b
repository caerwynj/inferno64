implement AudioPlay;

#
# wm/audioplay — Inferno Tk Audio Playlist Player.
#
# Plays .wav (via wavplay), .iaf (via auplay), .mid/.midi (via midiplay), and
# .ski scores (via audio/sequencer) to either local /dev/audio or any remote
# audioboard/audio Styx service discovered in /mnt/registry.
#
# Usage:
#   wm/audioplay [file ...]
#

include "sys.m";
	sys: Sys;
	sprint, fprint, fildes, open, read, stat, OREAD: import sys;
include "draw.m";
	draw: Draw;
include "tk.m";
	tk: Tk;
	Toplevel: import tk;
include "tkclient.m";
	tkclient: Tkclient;
include "selectfile.m";
	selectfile: Selectfile;
include "dial.m";
	dial: Dial;
include "sh.m";
	sh: Sh;
include "string.m";
	str: String;

AudioPlay: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

REG_DEF: con "tcp!192.168.0.201!6675";

tracks: array of string;
ntracks := 0;
curidx := -1;
playpid := -1;
audiotarget := "local (/dev/audio)";
audiodevs: array of (string, string);	# (label, addr-or-"local")

tkcfg := array[] of {
	"frame .top -bd 1 -relief raised",
	"button .top.add -text {Add...} -command {send cmd add}",
	"button .top.play -text {Play} -command {send cmd play}",
	"button .top.stop -text {Stop} -command {send cmd stop}",
	"button .top.prev -text {Prev} -command {send cmd prev}",
	"button .top.next -text {Next} -command {send cmd next}",
	"button .top.rm -text {Clear} -command {send cmd clear}",
	"pack .top.add .top.play .top.stop .top.prev .top.next .top.rm -side left -padx 2 -pady 2",

	"frame .dev -bd 1 -relief groove",
	"label .dev.l -text {Output:}",
	"menubutton .dev.mb -text {local (/dev/audio)} -menu .dev.mb.m -relief raised",
	"menu .dev.mb.m",
	"button .dev.ref -text {Scan Registry} -command {send cmd scan}",
	"pack .dev.l -side left -padx 4",
	"pack .dev.mb -side left -fill x -expand 1 -padx 2 -pady 2",
	"pack .dev.ref -side right -padx 4 -pady 2",

	"frame .list",
	"scrollbar .list.sb -command {.list.lb yview}",
	"listbox .list.lb -yscrollcommand {.list.sb set} -width 48w -height 12h -selectmode single",
	"bind .list.lb <Double-Button-1> {send cmd play}",
	"pack .list.sb -side right -fill y",
	"pack .list.lb -side left -fill both -expand 1",

	"label .st -text {Ready — add .wav, .iaf, .mid, or .ski files} -anchor w -bd 1 -relief sunken",

	"pack .top -fill x",
	"pack .dev -fill x",
	"pack .list -fill both -expand 1",
	"pack .st -fill x",
};

init(ctxt: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	tk = load Tk Tk->PATH;
	tkclient = load Tkclient Tkclient->PATH;
	selectfile = load Selectfile Selectfile->PATH;
	dial = load Dial Dial->PATH;
	sh = load Sh Sh->PATH;
	str = load String String->PATH;

	sys->pctl(Sys->NEWPGRP, nil);
	tkclient->init();
	selectfile->init();

	(top, wmchan) := tkclient->toplevel(ctxt, "", "Audio Player", Tkclient->Appl);
	cmdch := chan of string;
	tk->namechan(top, cmdch, "cmd");
	for(i := 0; i < len tkcfg; i++)
		tk->cmd(top, tkcfg[i]);
	tkclient->onscreen(top, nil);
	tkclient->startinput(top, "kbd" :: "ptr" :: nil);

	tracks = array[64] of string;
	scan_outputs(top);

	if(args != nil) {
		for(l := tl args; l != nil; l = tl l)
			add_track(top, hd l);
	}
	# Add sample organ pipe & Bach score if playlist empty and files exist
	if(ntracks == 0) {
		(ok, nil) := stat("/lib/audio/045-A.wav");
		if(ok >= 0) add_track(top, "/lib/audio/045-A.wav");
		(ok2, nil) := stat("/lib/audio/bachfugue.ski");
		if(ok2 >= 0) add_track(top, "/lib/audio/bachfugue.ski");
	}
	tk->cmd(top, "update");

	donech := chan of string;

	for(;;) alt {
	s := <-top.ctxt.kbd =>
		tk->keyboard(top, s);
	p := <-top.ctxt.ptr =>
		tk->pointer(top, *p);
	w := <-top.ctxt.ctl or
	w = <-top.wreq or
	w = <-wmchan =>
		if(w == "exit") {
			stop_play();
			tkclient->wmctl(top, w);
			return;
		}
		tkclient->wmctl(top, w);
	msg := <-donech =>
		playpid = -1;
		set_status(top, msg);
	c := <-cmdch =>
		(nil, flds) := sys->tokenize(c, " \t");
		if(flds == nil)
			break;
		case hd flds {
		"add" =>
			pat := list of { "*.wav", "*.iaf", "*.mid", "*.ski", "*" };
			f := selectfile->filename(ctxt, top.image, "Add Audio File", pat, "/lib/audio");
			if(f != nil && f != "") {
				add_track(top, f);
				tk->cmd(top, "update");
			}
		"clear" =>
			stop_play();
			ntracks = 0;
			curidx = -1;
			tk->cmd(top, ".list.lb delete 0 end; update");
			set_status(top, "Playlist cleared");
		"scan" =>
			scan_outputs(top);
			set_status(top, sprint("Found %d audio output(s)", len audiodevs));
		"dev" =>
			if(tl flds != nil) {
				idx := int hd tl flds;
				if(idx >= 0 && idx < len audiodevs) {
					(lbl, nil) := audiodevs[idx];
					audiotarget = lbl;
					tk->cmd(top, ".dev.mb configure -text " + tk->quote(lbl) + "; update");
					set_status(top, "Selected output: " + lbl);
				}
			}
		"stop" =>
			stop_play();
			set_status(top, "Stopped");
		"play" =>
			sel := tk->cmd(top, ".list.lb curselection");
			idx := 0;
			if(sel != nil && sel != "")
				idx = int sel;
			else if(curidx >= 0)
				idx = curidx;
			if(idx >= 0 && idx < ntracks) {
				curidx = idx;
				start_play(ctxt, top, tracks[idx], donech);
			}
		"prev" =>
			if(ntracks > 0) {
				curidx--;
				if(curidx < 0) curidx = ntracks - 1;
				tk->cmd(top, sprint(".list.lb selection clear 0 end; .list.lb selection set %d; .list.lb see %d", curidx, curidx));
				start_play(ctxt, top, tracks[curidx], donech);
			}
		"next" =>
			if(ntracks > 0) {
				curidx = (curidx + 1) % ntracks;
				tk->cmd(top, sprint(".list.lb selection clear 0 end; .list.lb selection set %d; .list.lb see %d", curidx, curidx));
				start_play(ctxt, top, tracks[curidx], donech);
			}
		}
	}
}

add_track(top: ref Toplevel, path: string)
{
	if(ntracks >= len tracks) {
		nt := array[len tracks * 2] of string;
		nt[0:] = tracks;
		tracks = nt;
	}
	tracks[ntracks++] = path;
	tk->cmd(top, ".list.lb insert end " + tk->quote(path));
}

set_status(top: ref Toplevel, s: string)
{
	tk->cmd(top, ".st configure -text " + tk->quote(s) + "; update");
}

stop_play()
{
	if(playpid > 0) {
		fd := sys->open(sprint("#p/%d/ctl", playpid), Sys->OWRITE);
		if(fd != nil)
			sys->fprint(fd, "killgrp");
		playpid = -1;
	}
}

start_play(ctxt: ref Draw->Context, top: ref Toplevel, path: string, donech: chan of string)
{
	stop_play();
	addr := "local";
	for(i := 0; i < len audiodevs; i++) {
		(lbl, a) := audiodevs[i];
		if(lbl == audiotarget) {
			addr = a;
			break;
		}
	}
	set_status(top, "Playing: " + path + " -> " + audiotarget);
	sync := chan of int;
	spawn playproc(ctxt, path, addr, sync, donech);
	playpid = <-sync;
}

playproc(ctxt: ref Draw->Context, path, addr: string, sync: chan of int, donech: chan of string)
{
	pid := sys->pctl(Sys->NEWPGRP | Sys->FORKNS, nil);
	sync <-= pid;

	if(addr != "local") {
		cc := dial->dial(addr, nil);
		if(cc == nil) {
			donech <-= sprint("Error dialing %s: %r", addr);
			return;
		}
		if(sys->mount(cc.dfd, nil, "/dev", Sys->MBEFORE, nil) < 0) {
			donech <-= sprint("Error mounting %s: %r", addr);
			return;
		}
	}

	ext := lowext(path);
	cmd := "";
	case ext {
	".wav" =>
		cmd = "wavplay " + shquote(path);
	".iaf" =>
		cmd = "auplay " + shquote(path);
	".mid" or ".midi" =>
		cmd = "midiplay " + shquote(path);
	".ski" =>
		cmd = "audio/sequencer " + shquote(path);
	* =>
		cmd = "wavplay " + shquote(path);
	}
	err := sh->system(ctxt, cmd);
	if(err != nil && err != "")
		donech <-= "Done (" + err + "): " + path;
	else
		donech <-= "Finished: " + path;
}

scan_outputs(top: ref Toplevel)
{
	devs: list of (string, string);
	devs = ("local (/dev/audio)", "local") :: nil;

	(ok, nil) := stat("/mnt/registry/index");
	if(ok < 0) {
		cc := dial->dial(REG_DEF, nil);
		if(cc != nil)
			sys->mount(cc.dfd, nil, "/mnt/registry", Sys->MREPL, nil);
	}
	fd := open("/mnt/registry/index", OREAD);
	if(fd != nil) {
		buf := array[8192] of byte;
		s := "";
		while((n := read(fd, buf, len buf)) > 0)
			s += string buf[:n];
		(nil, lines) := sys->tokenize(s, "\n");
		for(l := lines; l != nil; l = tl l) {
			(nil, toks) := sys->tokenize(hd l, " \t");
			if(toks == nil) continue;
			addr := hd toks;
			res := "";
			sysn := "";
			for(t := tl toks; t != nil && tl t != nil; t = tl tl t) {
				if(hd t == "resource") res = hd tl t;
				if(hd t == "sysname") sysn = hd tl t;
			}
			if(res == "audio" || res == "audioboard" || res == "speaker") {
				lbl := res;
				if(sysn != "") lbl = sysn + " (" + addr + ")";
				else lbl = res + " (" + addr + ")";
				devs = (lbl, addr) :: devs;
			}
		}
	}

	# Reverse into array
	rev: list of (string, string);
	for(d := devs; d != nil; d = tl d)
		rev = hd d :: rev;
	audiodevs = array[len rev] of (string, string);
	tk->cmd(top, ".dev.mb.m delete 0 end");
	i := 0;
	for(d = rev; d != nil; d = tl d) {
		(lbl, addr) := hd d;
		audiodevs[i] = (lbl, addr);
		tk->cmd(top, sprint(".dev.mb.m add command -label %s -command {send cmd dev %d}", tk->quote(lbl), i));
		i++;
	}
	tk->cmd(top, "update");
}

lowext(s: string): string
{
	for(i := len s - 1; i >= 0; i--) {
		if(s[i] == '.') {
			e := s[i:];
			out := "";
			for(j := 0; j < len e; j++) {
				c := e[j];
				if(c >= 'A' && c <= 'Z') c += 'a' - 'A';
				out[len out] = c;
			}
			return out;
		}
		if(s[i] == '/')
			break;
	}
	return "";
}

shquote(s: string): string
{
	r := "'";
	for(i := 0; i < len s; i++) {
		if(s[i] == '\'') r += "''";
		else r[len r] = s[i];
	}
	return r + "'";
}
