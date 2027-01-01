implement Gallery;

#
# wm/gallery — Inferno Tk Image & Photo Gallery Viewer.
#
# Browses folders of .jpg, .png, .gif, and .bit images with Prev/Next navigation,
# sidebar file list, fit/actual display, and image metadata bar.
#
# Usage:
#   wm/gallery [dir-or-image]
#

include "sys.m";
	sys: Sys;
	sprint, stat: import sys;
include "draw.m";
	draw: Draw;
	Display, Image, Rect, Point: import draw;
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "imagefile.m";
	imageremap: Imageremap;
	readgif: RImagefile;
	readjpg: RImagefile;
	readpng: RImagefile;
include "readdir.m";
	readdir: Readdir;
include "tk.m";
	tk: Tk;
	Toplevel: import tk;
include "tkclient.m";
	tkclient: Tkclient;
include "selectfile.m";
	selectfile: Selectfile;

Gallery: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

curdir := "/lib/popi";
files: array of string;
curidx := -1;
display: ref Display;

tkcfg := array[] of {
	"frame .bar -bd 1 -relief raised",
	"button .bar.open -text {Open...} -command {send cmd open}",
	"button .bar.prev -text {<< Prev} -command {send cmd prev}",
	"button .bar.next -text {Next >>} -command {send cmd next}",
	"label .bar.dir -text {}",
	"pack .bar.open .bar.prev .bar.next -side left -padx 2 -pady 2",
	"pack .bar.dir -side left -padx 8",

	"frame .main",
	"frame .main.side",
	"scrollbar .main.side.sb -command {.main.side.lb yview}",
	"listbox .main.side.lb -yscrollcommand {.main.side.sb set} -width 22w -height 20h -selectmode single",
	"bind .main.side.lb <ButtonRelease-1> {send cmd pick}",
	"pack .main.side.sb -side right -fill y",
	"pack .main.side.lb -side left -fill y",

	"panel .main.p -width 480 -height 360 -bd 1 -relief sunken",
	"pack .main.side -side left -fill y",
	"pack .main.p -side left -fill both -expand 1 -padx 4 -pady 4",

	"label .st -text {Ready} -anchor w -bd 1 -relief sunken",

	"pack .bar -fill x",
	"pack .main -fill both -expand 1",
	"pack .st -fill x",
};

init(ctxt: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	bufio = load Bufio Bufio->PATH;
	imageremap = load Imageremap Imageremap->PATH;
	readgif = load RImagefile RImagefile->READGIFPATH;
	readjpg = load RImagefile RImagefile->READJPGPATH;
	readpng = load RImagefile RImagefile->READPNGPATH;
	if(readgif != nil) readgif->init(bufio);
	if(readjpg != nil) readjpg->init(bufio);
	if(readpng != nil) readpng->init(bufio);
	readdir = load Readdir Readdir->PATH;
	tk = load Tk Tk->PATH;
	tkclient = load Tkclient Tkclient->PATH;
	selectfile = load Selectfile Selectfile->PATH;

	sys->pctl(Sys->NEWPGRP, nil);
	tkclient->init();
	selectfile->init();

	(top, wmchan) := tkclient->toplevel(ctxt, "", "Gallery", Tkclient->Appl);
	display = top.display;
	cmdch := chan of string;
	tk->namechan(top, cmdch, "cmd");
	for(i := 0; i < len tkcfg; i++)
		tk->cmd(top, tkcfg[i]);
	tkclient->onscreen(top, nil);
	tkclient->startinput(top, "kbd" :: "ptr" :: nil);

	startfile := "";
	if(args != nil && tl args != nil) {
		p := hd tl args;
		(ok, d) := stat(p);
		if(ok >= 0 && (d.mode & Sys->DMDIR))
			curdir = p;
		else {
			startfile = p;
			curdir = dirname(p);
		}
	} else {
		(ok, nil) := stat("/icons");
		if(ok >= 0) curdir = "/icons";
	}
	load_dir(top, curdir, startfile);

	for(;;) alt {
	s := <-top.ctxt.kbd =>
		if(s == ' ' || s == 'n')
			step(top, 1);
		else if(s == 'p' || s == '\b')
			step(top, -1);
		else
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
		case c {
		"open" =>
			pat := list of { "*.jpg", "*.png", "*.gif", "*.bit", "*" };
			f := selectfile->filename(ctxt, top.image, "Open Image", pat, curdir);
			if(f != nil && f != "") {
				(ok, d) := stat(f);
				if(ok >= 0 && (d.mode & Sys->DMDIR))
					load_dir(top, f, "");
				else
					load_dir(top, dirname(f), f);
			}
		"prev" => step(top, -1);
		"next" => step(top, 1);
		"pick" =>
			sel := tk->cmd(top, ".main.side.lb curselection");
			if(sel != nil && sel != "")
				show_image(top, int sel);
		}
	}
}

load_dir(top: ref Toplevel, dir, selectpath: string)
{
	curdir = dir;
	tk->cmd(top, ".bar.dir configure -text " + tk->quote(dir));
	tk->cmd(top, ".main.side.lb delete 0 end");

	(dirs, n) := readdir->init(dir, Readdir->NAME);
	listf: list of string;
	for(i := 0; i < n; i++) {
		if((dirs[i].mode & Sys->DMDIR) == 0 && isimage(dirs[i].name))
			listf = dirs[i].name :: listf;
	}
	files = array[len listf] of string;
	idx := len listf - 1;
	for(l := listf; l != nil; l = tl l)
		files[idx--] = hd l;

	selidx := 0;
	for(i = 0; i < len files; i++) {
		tk->cmd(top, ".main.side.lb insert end " + tk->quote(files[i]));
		full := dir + "/" + files[i];
		if(selectpath != "" && (full == selectpath || files[i] == selectpath))
			selidx = i;
	}
	if(len files > 0)
		show_image(top, selidx);
	else {
		curidx = -1;
		tk->cmd(top, ".st configure -text {No images in " + dir + "}; update");
	}
}

step(top: ref Toplevel, delta: int)
{
	if(len files == 0) return;
	n := (curidx + delta + len files) % len files;
	show_image(top, n);
}

show_image(top: ref Toplevel, idx: int)
{
	if(idx < 0 || idx >= len files) return;
	curidx = idx;
	tk->cmd(top, sprint(".main.side.lb selection clear 0 end; .main.side.lb selection set %d; .main.side.lb see %d", idx, idx));
	path := curdir + "/" + files[idx];
	(im, err) := decode_image(path);
	if(im == nil) {
		tk->cmd(top, ".st configure -text " + tk->quote("Error: " + path + ": " + err) + "; update");
		return;
	}
	tk->putimage(top, ".main.p", im, nil);
	tk->cmd(top, sprint(".main.p configure -width %d -height %d", im.r.dx(), im.r.dy()));
	tk->cmd(top, ".st configure -text " + tk->quote(sprint("[%d/%d] %s (%dx%d)", idx+1, len files, files[idx], im.r.dx(), im.r.dy())) + "; update");
}

decode_image(path: string): (ref Image, string)
{
	ext := lowext(path);
	if(ext == ".bit") {
		im := display.open(path);
		if(im == nil) return (nil, sprint("%r"));
		return (im, nil);
	}
	ib := bufio->open(path, Bufio->OREAD);
	if(ib == nil) return (nil, sprint("%r"));
	mod: RImagefile;
	case ext {
	".jpg" or ".jpeg" => mod = readjpg;
	".png" => mod = readpng;
	".gif" => mod = readgif;
	}
	if(mod == nil)
		return (nil, "unsupported format " + ext);
	(ri, err) := mod->read(ib);
	ib.close();
	if(err != nil || ri == nil)
		return (nil, err);
	(im, rerr) := imageremap->remap(ri, display, 0);
	return (im, rerr);
}

isimage(name: string): int
{
	e := lowext(name);
	return e == ".jpg" || e == ".jpeg" || e == ".png" || e == ".gif" || e == ".bit";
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
		if(s[i] == '/') break;
	}
	return "";
}

dirname(p: string): string
{
	for(i := len p - 1; i >= 0; i--)
		if(p[i] == '/') {
			if(i == 0) return "/";
			return p[:i];
		}
	return ".";
}
