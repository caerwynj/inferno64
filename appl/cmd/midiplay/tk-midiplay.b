implement WmMidi;

include "sys.m";
	sys: Sys;

include "draw.m";
	draw: Draw;
	Rect, Display, Image: import draw;

include "tk.m";
	tk: Tk;
	Toplevel: import tk;

include	"tkclient.m";
	tkclient: Tkclient;
	ctxt: ref Draw->Context;

include "selectfile.m";
	selectfile: Selectfile;

include "dialog.m";
	dialog: Dialog;

WmMidi: module
{
	init:	fn(ctxt: ref Draw->Context, argv: list of string);
};

Command: module
{
	init:	fn(ctxt: ref Draw->Context, argv: list of string);
};

Stopped, Playing: con iota;
state	:= Stopped;

playpid := -1;

task_cfg := array[] of {
	"frame .b",
	"button .b.File -text File -command {send cmd file}",
	"button .b.Stop -text Stop -command {send cmd stop}",
	"button .b.Play -text Play -command {send cmd play}",
	"frame .f",
	"label .f.file -text {File:}",
	"label .f.name",
	"pack .f.file .f.name -side left",
	"pack .b.File .b.Stop .b.Play -side left",
	"pack .f -fill x",
	"pack .b -anchor w",
	"pack propagate . 0",
};

init(xctxt: ref Draw->Context, nil: list of string)
{
	sys  = load Sys  Sys->PATH;
	draw = load Draw Draw->PATH;
	tk   = load Tk   Tk->PATH;
	tkclient= load Tkclient Tkclient->PATH;
	dialog = load Dialog Dialog->PATH;
	selectfile = load Selectfile Selectfile->PATH;

	ctxt = xctxt;

	sys->pctl(Sys->NEWPGRP, nil);

	tkclient->init();
	dialog->init();
	selectfile->init();

	(t, wmctl) := tkclient->toplevel(ctxt, "", "Midi Player", 0);

	cmd := chan of string;
	tk->namechan(t, cmd, "cmd");

	for (c:=0; c<len task_cfg; c++)
		tk->cmd(t, task_cfg[c]);

	tk->cmd(t, "bind . <Configure> {send cmd resize}");
	tk->cmd(t, "update");
	tkclient->onscreen(t, nil);
	tkclient->startinput(t, "kbd"::"ptr"::nil);

	fname := "";
	state = Stopped;

	for(;;) alt {
	s := <-t.ctxt.kbd =>
		tk->keyboard(t, s);
	s := <-t.ctxt.ptr =>
		tk->pointer(t, *s);
	s := <-t.ctxt.ctl or
	s = <-t.wreq or
	s = <-wmctl =>
		if(s == "exit") {
			if(state == Playing)
				stop();
			state = Stopped;
			return;
		}
		tkclient->wmctl(t, s);
	press := <-cmd =>
		case press {
		"file" =>
			if(state == Playing) {
				stop();
				state = Stopped;
			}
			patterns := list of {
				"*.mid (MIDI files)",
				"*.midi (MIDI files)",
				"* (All Files)"
			};
			fname = selectfile->filename(ctxt, t.image, "Locate MIDI files",
				patterns, nil);
			if(fname != nil) {
				tk->cmd(t, ".f.name configure -text {"+fname+"}");
				tk->cmd(t, "update");
			}
		"play" =>
			if (state != Stopped) {
				continue;
			}
			if(fname != nil) {
				state = Playing;
				spawn play(t, fname, cmd);
			}
		"stop" =>
			if(state == Playing) {
				stop();
			}
			state = Stopped;
		"stopped" =>
			if(state == Playing) {
				state = Stopped;
			}
		}
	}
}

play(t: ref Toplevel, file: string, cmd: chan of string)
{
	sys->pctl(Sys->NEWPGRP, nil);
	playpid = sys->pctl(0, nil);

	mp := load Command "midiplay.dis";
	if (mp == nil) {
		dialog->prompt(ctxt, t.image, "error -fg red", "Play MIDI", "Unable to load midiplay.dis", 0, "Stop" :: nil);
		cmd <-= "stopped";
		exit;
	}
	
	mp->init(ctxt, "midiplay" :: file :: nil);
	cmd <-= "stopped";
}

stop()
{
	if(playpid != -1){
		fd := sys->open("/prog/" + string playpid + "/ctl", Sys->OWRITE);
		if(fd != nil)
			sys->fprint(fd, "killgrp");
		playpid = -1;
	}
}
