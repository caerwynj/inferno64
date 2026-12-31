implement WmNs;

#
# wm/ns — Inferno Tk Namespace & Mount Browser.
#
# Displays the current process namespace (/prog/<pid>/ns), lets the user filter
# mounts vs binds, inspect target stat & directory contents, open a Filer window
# (wm/dir) or shell (wm/sh) at any mountpoint, and unmount targets.
#
# Usage:
#   wm/ns [pid]
#

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "draw.m";
	draw: Draw;
	Rect: import draw;
include "tk.m";
	tk: Tk;
include "tkclient.m";
	tkclient: Tkclient;
include "sh.m";

WmNs: module {
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

NsEntry: adt {
	raw:    string;
	op:     string;		# "mount", "bind", "cd"
	flags:  string;
	src:    string;
	target: string;
};

FONT_UI:   con "/fonts/charon/plain.normal.font";
FONT_BOLD: con "/fonts/charon/bold.normal.font";
FONT_MONO: con "/fonts/vera/veramono/veramono.12.font";

target_pid: int = 0;
filter_mode: string = "all";	# "all", "mount", "bind"
entries: array of ref NsEntry;
nentries: int = 0;
shown: array of ref NsEntry;
nshown: int = 0;
sel_idx: int = -1;

tkcfg := array[] of {
	# Toolbar
	"frame .bar -bd 1 -relief raised -bg #e6ecf0",
	"button .bar.all -text {All} -font " + FONT_BOLD + " -command {send cmd filt_all}",
	"button .bar.mnt -text {Mounts} -font " + FONT_UI + " -command {send cmd filt_mount}",
	"button .bar.bnd -text {Binds} -font " + FONT_UI + " -command {send cmd filt_bind}",
	"button .bar.ref -text {Refresh} -font " + FONT_UI + " -command {send cmd refresh}",
	"button .bar.dir -text {Filer} -font " + FONT_BOLD + " -command {send cmd filer}",
	"button .bar.sh -text {Shell} -font " + FONT_UI + " -command {send cmd shell}",
	"button .bar.umnt -text {Unmount} -font " + FONT_UI + " -command {send cmd unmount}",
	"label .bar.st -text {} -bg #e6ecf0 -fg #224466 -font " + FONT_UI,
	"pack .bar.all .bar.mnt .bar.bnd .bar.ref -side left -padx 2 -pady 2",
	"pack .bar.dir .bar.sh .bar.umnt -side left -padx 4 -pady 2",
	"pack .bar.st -side right -padx 6",

	# Namespace list
	"frame .list -bd 1 -relief sunken",
	"label .list.lbl -text {Namespace Table (/prog/pid/ns)} -anchor w -bg #dce4ec -fg #112233 -font " + FONT_BOLD,
	"frame .list.f",
	"scrollbar .list.f.ysb -command {.list.f.lb yview}",
	"listbox .list.f.lb -width 740 -height 240 -bg #ffffff -fg #111111 -selectbackground #3366aa -selectforeground #ffffff -font " + FONT_MONO + " -yscrollcommand {.list.f.ysb set}",
	"pack .list.f.ysb -side right -fill y",
	"pack .list.f.lb -side left -fill both -expand 1",
	"pack .list.lbl -fill x",
	"pack .list.f -fill both -expand 1",

	# Target inspector
	"frame .det -bd 1 -relief sunken",
	"label .det.lbl -text {Target Inspector & Listing Preview} -anchor w -bg #dce4ec -fg #112233 -font " + FONT_BOLD,
	"frame .det.f",
	"scrollbar .det.f.ysb -command {.det.f.txt yview}",
	"text .det.f.txt -height 190 -wrap word -bg #fafcfe -fg #1a2633 -font " + FONT_MONO + " -yscrollcommand {.det.f.ysb set}",
	".det.f.txt tag configure hdr -fg #0e3a66",
	".det.f.txt tag configure dir -fg #0b6633",
	".det.f.txt tag configure err -fg #bb1111",
	".det.f.txt tag configure meta -fg #556677",
	"pack .det.f.ysb -side right -fill y",
	"pack .det.f.txt -side left -fill both -expand 1",
	"pack .det.lbl -fill x",
	"pack .det.f -fill both -expand 1",

	"pack .Wm_t -fill x",
	"pack .bar -fill x",
	"pack .list -fill both -expand 1 -padx 2 -pady 2",
	"pack .det -fill x -padx 2 -pady 2",
	"pack propagate . 0",

	"bind .list.f.lb <ButtonRelease-1> +{send cmd sel}",
	"bind .list.f.lb {<Key-\n>} +{send cmd sel}",
};

init(ctxt: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	tk = load Tk Tk->PATH;
	tkclient = load Tkclient Tkclient->PATH;
	if (tk == nil || tkclient == nil) {
		sys->fprint(sys->fildes(2), "wm/ns: cannot load tk/tkclient: %r\n");
		raise "fail:load";
	}

	sys->pctl(Sys->NEWPGRP, nil);
	tkclient->init();

	if (len argv >= 2)
		target_pid = int hd tl argv;
	if (target_pid <= 0)
		target_pid = sys->pctl(0, nil);

	if (ctxt == nil)
		ctxt = tkclient->makedrawcontext();
	if (ctxt == nil) {
		sys->fprint(sys->fildes(2), "wm/ns: no Draw->Context\n");
		raise "fail:nodraw";
	}

	title := sprint("Namespace — /prog/%d/ns", target_pid);
	(top, wmchan) := tkclient->toplevel(ctxt, "", title, Tkclient->Appl);
	if (top == nil)
		raise "fail:window";

	cmdch := chan of string;
	tk->namechan(top, cmdch, "cmd");

	for (i := 0; i < len tkcfg; i++) {
		e := tk->cmd(top, tkcfg[i]);
		if (e != "" && e[0] == '!')
			sys->fprint(sys->fildes(2), "wm/ns: tk '%s': %s\n", tkcfg[i], e);
	}

	w := 780;
	h := 520;
	if (top.screenr.dx() > 0 && w > top.screenr.dx() - 20)
		w = top.screenr.dx() - 20;
	if (top.screenr.dy() > 0 && h > top.screenr.dy() - 40)
		h = top.screenr.dy() - 40;
	tk->cmd(top, sprint(". configure -width %d -height %d", w, h));

	tkclient->onscreen(top, nil);
	tkclient->startinput(top, "kbd" :: "ptr" :: nil);

	reload_ns(top);
	tk->cmd(top, "update");

	main: for (;;) alt {
	s := <-top.ctxt.kbd =>
		tk->keyboard(top, s);
	s := <-top.ctxt.ptr =>
		tk->pointer(top, *s);
	s := <-top.ctxt.ctl or
	s = <-top.wreq or
	s = <-wmchan =>
		if (s == "exit")
			break main;
		tkclient->wmctl(top, s);

	c := <-cmdch =>
		case c {
		"filt_all" =>
			filter_mode = "all";
			apply_filter(top);
		"filt_mount" =>
			filter_mode = "mount";
			apply_filter(top);
		"filt_bind" =>
			filter_mode = "bind";
			apply_filter(top);
		"refresh" =>
			reload_ns(top);
		"sel" =>
			s := trimws(tk->cmd(top, ".list.f.lb curselection"));
			if (s != "") {
				idx := int s;
				if (idx >= 0 && idx < nshown) {
					sel_idx = idx;
					inspect_entry(top, shown[idx]);
				}
			}
		"filer" =>
			if (sel_idx >= 0 && sel_idx < nshown)
				spawn open_filer(ctxt, shown[sel_idx].target);
		"shell" =>
			if (sel_idx >= 0 && sel_idx < nshown)
				spawn open_shell(ctxt, shown[sel_idx].target);
		"unmount" =>
			if (sel_idx >= 0 && sel_idx < nshown) {
				ent := shown[sel_idx];
				if (ent.op == "cd") {
					set_status(top, "Cannot unmount cd entry");
				} else {
					rc := sys->unmount(nil, ent.target);
					if (rc < 0)
						set_status(top, sprint("Unmount %s failed: %r", ent.target));
					else {
						set_status(top, "Unmounted " + ent.target);
						reload_ns(top);
					}
				}
			}
		}
		tk->cmd(top, "update");
	}
	killgrp(sys->pctl(0, nil));
}

reload_ns(top: ref Tk->Toplevel)
{
	nspath := sprint("/prog/%d/ns", target_pid);
	(txt, err) := read_all(nspath);
	if (err != nil || txt == nil) {
		set_status(top, "Failed to read " + nspath);
		return;
	}
	(nil, lines) := sys->tokenize(txt, "\n");
	entries = array[len lines + 8] of ref NsEntry;
	nentries = 0;

	for (; lines != nil; lines = tl lines) {
		ln := trimws(hd lines);
		if (ln == "")
			continue;
		ent := parse_ns_line(ln);
		if (ent != nil)
			entries[nentries++] = ent;
	}
	apply_filter(top);
}

parse_ns_line(ln: string): ref NsEntry
{
	(n, toks) := sys->tokenize(ln, " \t");
	if (n < 2)
		return nil;
	op := hd toks;
	toks = tl toks;
	flags := "";
	while (toks != nil && len hd toks > 0 && (hd toks)[0] == '-') {
		if (flags != "")
			flags += " ";
		flags += hd toks;
		toks = tl toks;
	}
	src := "";
	target := "";
	if (op == "cd") {
		if (toks != nil)
			target = hd toks;
	} else {
		if (toks != nil) {
			src = hd toks;
			toks = tl toks;
		}
		if (toks != nil)
			target = hd toks;
	}
	return ref NsEntry(ln, op, flags, src, target);
}

apply_filter(top: ref Tk->Toplevel)
{
	shown = array[nentries + 1] of ref NsEntry;
	nshown = 0;
	sel_idx = -1;
	tk->cmd(top, ".list.f.lb delete 0 end");

	nm := 0;
	nb := 0;
	for (i := 0; i < nentries; i++) {
		e := entries[i];
		if (e.op == "mount") nm++;
		else if (e.op == "bind") nb++;
		if (filter_mode != "all" && e.op != filter_mode)
			continue;
		shown[nshown++] = e;
		disp := sprint("%-5s %-5s %-28s -> %s", e.op, e.flags, trunc(e.src, 28), e.target);
		if (e.op == "cd")
			disp = sprint("%-5s %-5s %s", "cd", "", e.target);
		tk->cmd(top, ".list.f.lb insert end " + tk->quote(disp));
	}
	set_status(top, sprint("%d shown (%d mounts, %d binds)", nshown, nm, nb));
	clear_det(top);
	if (nshown > 0) {
		sel_idx = 0;
		tk->cmd(top, ".list.f.lb selection set 0");
		inspect_entry(top, shown[0]);
	} else {
		append_det(top, "No namespace entries match current filter.\n", "meta");
	}
}

inspect_entry(top: ref Tk->Toplevel, e: ref NsEntry)
{
	clear_det(top);
	append_det(top, sprint("Rule:   %s\n", e.raw), "hdr");
	append_det(top, sprint("Target: %s\n", e.target), "hdr");
	if (e.target == "")
		return;

	(ok, d) := sys->stat(e.target);
	if (ok < 0) {
		append_det(top, sprint("stat(%s) failed: %r\n", e.target), "err");
		return;
	}
	kind := "file";
	if (d.mode & Sys->DMDIR)
		kind = "directory";
	append_det(top, sprint("Stat:   %s  mode=%uo  uid=%s  gid=%s  size=%bd  dtype=#%c\n\n",
		kind, d.mode & 8r777, d.uid, d.gid, d.length, d.dtype), "meta");

	if (d.mode & Sys->DMDIR) {
		fd := sys->open(e.target, Sys->OREAD);
		if (fd == nil) {
			append_det(top, sprint("open(%s) failed: %r\n", e.target), "err");
			return;
		}
		cnt := 0;
		for (;;) {
			(n, dirs) := sys->dirread(fd);
			if (n <= 0)
				break;
			for (i := 0; i < n; i++) {
				nm := dirs[i].name;
				if (dirs[i].mode & Sys->DMDIR) {
					append_det(top, sprint("  %s/\n", nm), "dir");
				} else {
					append_det(top, sprint("  %-26s (%bd bytes)\n", nm, dirs[i].length), nil);
				}
				cnt++;
				if (cnt >= 40) {
					append_det(top, "  ...(more entries; click Filer to browse all)\n", "meta");
					return;
				}
			}
		}
		if (cnt == 0)
			append_det(top, "  (empty directory)\n", "meta");
	}
}

open_filer(ctxt: ref Draw->Context, target: string)
{
	if (target == "")
		return;
	sys->pctl(Sys->NEWPGRP, nil);
	wmdir := load Command "/dis/wm/dir.dis";
	if (wmdir != nil)
		wmdir->init(ctxt, "wm/dir" :: target :: nil);
}

open_shell(ctxt: ref Draw->Context, target: string)
{
	if (target == "")
		return;
	sys->pctl(Sys->FORKNS | Sys->NEWPGRP, nil);
	sys->chdir(target);
	wmsh := load Command "/dis/wm/sh.dis";
	if (wmsh != nil)
		wmsh->init(ctxt, "wm/sh" :: nil);
}

clear_det(top: ref Tk->Toplevel)
{
	tk->cmd(top, ".det.f.txt delete 1.0 end");
}

append_det(top: ref Tk->Toplevel, s, tag: string)
{
	if (s == nil || s == "")
		return;
	if (tag != nil && tag != "")
		tk->cmd(top, ".det.f.txt insert end " + tk->quote(s) + " " + tag);
	else
		tk->cmd(top, ".det.f.txt insert end " + tk->quote(s));
}

set_status(top: ref Tk->Toplevel, s: string)
{
	tk->cmd(top, ".bar.st configure -text " + tk->quote(s));
}

read_all(path: string): (string, string)
{
	fd := sys->open(path, Sys->OREAD);
	if (fd == nil)
		return (nil, sprint("%r"));
	buf := array[8192] of byte;
	out := "";
	for (;;) {
		n := sys->read(fd, buf, len buf);
		if (n < 0)
			return (nil, sprint("%r"));
		if (n == 0)
			break;
		out += string buf[0:n];
	}
	return (out, nil);
}

trimws(s: string): string
{
	if (s == nil)
		return "";
	i := 0;
	while (i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r'))
		i++;
	j := len s;
	while (j > i && (s[j-1] == ' ' || s[j-1] == '\t' || s[j-1] == '\n' || s[j-1] == '\r'))
		j--;
	return s[i:j];
}

trunc(s: string, maxn: int): string
{
	if (len s <= maxn)
		return s;
	if (maxn > 1)
		return s[0:maxn-1] + "~";
	return s[0:maxn];
}

killgrp(pid: int)
{
	fd := sys->open(sprint("/prog/%d/ctl", pid), Sys->OWRITE);
	if (fd != nil)
		sys->fprint(fd, "killgrp");
}
