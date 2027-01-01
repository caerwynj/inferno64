implement WmConfig;

#
# wm/config — Inferno64 Desktop Configuration Hub (!Config).
#
# Quick editor and viewer for core system files & desktop settings:
#   - /lib/ndb/local (network & master host configuration)
#   - /usr/inferno/lib/plumbing (plumbing rules)
#   - /mnt/registry/index (live distributed services)
#   - /usr/inferno/lib/rss.feeds (RSS subscriptions)
#   - Pinboard backdrop switcher
#

include "sys.m";
	sys: Sys;
	sprint, open, create, read, write, stat, OREAD, OWRITE: import sys;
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

WmConfig: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

REG_DEF: con "tcp!192.168.0.201!6675";

curpath := "/lib/ndb/local";
curro := 0;

tkcfg := array[] of {
	"frame .tabs -bd 1 -relief raised",
	"button .tabs.ndb -text {NDB Local} -command {send cmd open /lib/ndb/local 0}",
	"button .tabs.plumb -text {Plumbing} -command {send cmd open /usr/inferno/lib/plumbing 0}",
	"button .tabs.rss -text {RSS Feeds} -command {send cmd open /usr/inferno/lib/rss.feeds 0}",
	"button .tabs.reg -text {Registry (Live)} -command {send cmd registry}",
	"button .tabs.bg -text {Backdrop...} -command {send cmd backdrop}",
	"pack .tabs.ndb .tabs.plumb .tabs.rss .tabs.reg .tabs.bg -side left -padx 2 -pady 2",

	"frame .act -bd 1 -relief groove",
	"label .act.path -text {/lib/ndb/local} -anchor w",
	"button .act.save -text {Save} -command {send cmd save}",
	"button .act.reload -text {Reload} -command {send cmd reload}",
	"pack .act.path -side left -fill x -expand 1 -padx 4",
	"pack .act.reload .act.save -side right -padx 2 -pady 2",

	"frame .ed",
	"scrollbar .ed.sb -command {.ed.t yview}",
	"text .ed.t -yscrollcommand {.ed.sb set} -width 72w -height 24h -bg #ffffff -fg #111111",
	"pack .ed.sb -side right -fill y",
	"pack .ed.t -side left -fill both -expand 1",

	"label .st -text {Ready} -anchor w -bd 1 -relief sunken",

	"pack .tabs -fill x",
	"pack .act -fill x",
	"pack .ed -fill both -expand 1",
	"pack .st -fill x",
};

init(ctxt: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	tk = load Tk Tk->PATH;
	tkclient = load Tkclient Tkclient->PATH;
	selectfile = load Selectfile Selectfile->PATH;
	dial = load Dial Dial->PATH;

	sys->pctl(Sys->NEWPGRP, nil);
	tkclient->init();
	selectfile->init();

	(top, wmchan) := tkclient->toplevel(ctxt, "", "Inferno64 Config", Tkclient->Appl);
	cmdch := chan of string;
	tk->namechan(top, cmdch, "cmd");
	for(i := 0; i < len tkcfg; i++)
		tk->cmd(top, tkcfg[i]);
	tkclient->onscreen(top, nil);
	tkclient->startinput(top, "kbd" :: "ptr" :: nil);

	load_file(top, "/lib/ndb/local", 0);

	for(;;) alt {
	s := <-top.ctxt.kbd =>
		tk->keyboard(top, s);
	p := <-top.ctxt.ptr =>
		tk->pointer(top, *p);
	w := <-top.ctxt.ctl or
	w = <-top.wreq or
	w = <-wmchan =>
		if(w == "exit") {
			tkclient->wmctl(top, w);
			return;
		}
		tkclient->wmctl(top, w);
	c := <-cmdch =>
		(nil, flds) := sys->tokenize(c, " \t");
		if(flds == nil) break;
		case hd flds {
		"open" =>
			if(len flds >= 3)
				load_file(top, hd tl flds, int hd tl tl flds);
		"reload" =>
			if(curpath == "/mnt/registry/index")
				load_registry(top);
			else
				load_file(top, curpath, curro);
		"save" =>
			if(curro) {
				set_status(top, "Read-only view (not saved)");
			} else {
				txt := tk->cmd(top, ".ed.t get 1.0 end");
				if(write_all(curpath, txt) < 0)
					set_status(top, sprint("Save failed (%s): %r", curpath));
				else
					set_status(top, sprint("Saved %s (%d bytes)", curpath, len txt));
			}
		"registry" =>
			load_registry(top);
		"backdrop" =>
			pat := list of { "*.bit", "*.jpg", "*.png", "*.gif", "*" };
			f := selectfile->filename(ctxt, top.image, "Select Backdrop Image", pat, "/icons");
			if(f != nil && f != "") {
				fd := open("/chan/pinboard", OWRITE);
				if(fd != nil) {
					sys->fprint(fd, "backdrop %s\n", f);
					set_status(top, "Updated pinboard backdrop -> " + f);
				} else {
					set_status(top, "Pinboard control channel (/chan/pinboard) not mounted");
				}
			}
		}
	}
}

load_registry(top: ref Toplevel)
{
	(ok, nil) := stat("/mnt/registry/index");
	if(ok < 0) {
		cc := dial->dial(REG_DEF, nil);
		if(cc != nil)
			sys->mount(cc.dfd, nil, "/mnt/registry", Sys->MREPL, nil);
	}
	load_file(top, "/mnt/registry/index", 1);
}

load_file(top: ref Toplevel, path: string, ro: int)
{
	curpath = path;
	curro = ro;
	tk->cmd(top, ".act.path configure -text " + tk->quote(path));
	(txt, err) := read_all(path);
	tk->cmd(top, ".ed.t delete 1.0 end");
	if(err != nil) {
		tk->cmd(top, ".ed.t insert end " + tk->quote("# " + path + " (new or unreadable: " + err + ")\n"));
		set_status(top, "Opened " + path + " (" + err + ")");
	} else {
		tk->cmd(top, ".ed.t insert end " + tk->quote(txt));
		set_status(top, sprint("Loaded %s (%d bytes)", path, len txt));
	}
	tk->cmd(top, "update");
}

set_status(top: ref Toplevel, s: string)
{
	tk->cmd(top, ".st configure -text " + tk->quote(s) + "; update");
}

read_all(path: string): (string, string)
{
	fd := open(path, OREAD);
	if(fd == nil) return ("", sprint("%r"));
	buf := array[8192] of byte;
	out := "";
	while((n := read(fd, buf, len buf)) > 0)
		out += string buf[:n];
	return (out, nil);
}

write_all(path, s: string): int
{
	fd := create(path, OWRITE, 8r664);
	if(fd == nil) return -1;
	b := array of byte s;
	if(write(fd, b, len b) != len b) return -1;
	return 0;
}
