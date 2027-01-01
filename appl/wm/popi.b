implement Popi;

# From the original popi of the book Beyond Photography - The Digital Darkroom
# By Gerard J. Holzmann
#	Copyright (c) 1988 by Bell Telephone Laboratories, Incorporated.
#
# Permission to use is granted provided that credit is given to the original
# source, and the copyright (1988) of AT&T Bell Laboratories is mentioned
# in revisions and extensions of the original code.
#
# Extended with an interactive Tk UI, built-in Beyond Photography demos,
# file loader, and AI formula generator via /n/llm (llmfs).

include "draw.m";
	draw: Draw;
	Rect, Display, Screen, Image, Point: import draw;
include "sys.m";
	sys: Sys;
	fildes, fprint, print, sprint: import sys;
include "math.m";
	math: Math;
	atan2, hypot, sin, pow, sqrt, cos, atan, log: import math;
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "libc.m";
	libc: Libc;
	isalpha, isdigit: import libc;
include "rand.m";
	rand: Rand;
include "arg.m";
	arg: Arg;
include "string.m";
	str: String;
include "dial.m";
	dial: Dial;
include "selectfile.m";
	selectfile: Selectfile;
include "tk.m";
	tk: Tk;
	Toplevel: import tk;
include "tkclient.m";
	tkclient: Tkclient;

noerr: int;
lasterr: string;
DEF_X: con 248;
DEF_Y: con 248;
MANY: con 128;
Zmax: con 255;
RVAL, LVAL, FNAME, VALUE, NAME,
NEW, OLD, AND, OR, EQ, NE, GE, LE,
UMIN, POW, SIN, COS, ATAN, SQRT, LOG, ABS: con 257+iota;

SRC: adt{
	pix: array of array of int;	# pix[y][x]
	str: string;
};

Demo: adt{
	label: string;
	expr: string;
};

demos := array[] of {
	Demo("Original ($1)",             "new = $1"),
	Demo("Negative",                  "new = Z - $1"),
	Demo("Mirror Horizontal",         "new = $1[X-x, y]"),
	Demo("Flip Vertical",             "new = $1[x, Y-y]"),
	Demo("Polar Swirl",               "new = $1[r, a + r*2]"),
	Demo("Polar Pinch",               "new = $1[(r*r)/R, a]"),
	Demo("Kaleidoscope (6-fold)",     "new = $1[r, a%60]"),
	Demo("Wave Ripple",               "new = $1[x + sin(y*4)/18, y]"),
	Demo("Edge Detect",               "new = abs($1[x+1,y] - $1[x-1,y]) + abs($1[x,y+1] - $1[x,y-1])"),
	Demo("Emboss Relief",             "new = 128 + ($1[x+1,y+1] - $1[x-1,y-1])"),
	Demo("Posterize (4 levels)",      "new = ($1 / 64) * 85"),
	Demo("Solarize",                  "new = ($1 > 128) ? (Z - $1)*2 : $1*2"),
	Demo("Mosaic (8x8)",              "new = $1[(x/8)*8, (y/8)*8]"),
	Demo("Radial Vignette",           "new = ($1 * (R - r)) / R"),
	Demo("Face Blend ($1+$2)/2",      "new = ($1 + $2) / 2"),
	Demo("Synthetic Plasma",          "new = (sin(x*3) + cos(y*3) + sin(r*4) + Z*3) / 6"),
	Demo("Synthetic Rings",           "new = (sin(r*12) + Z) / 2"),
	Demo("User: Oil Painting",        "u oil"),
	Demo("User: Melting",             "u melting"),
	Demo("User: Slicer",              "u slicer"),
	Demo("User: Shear",               "u shear"),
	Demo("User: Tiling",              "u tiling"),
	Demo("User: Matte",               "u matte"),
};

POPI_SYS_PROMPT: con
	"You are an expert in Gerard Holzmann's Popi image-transformation language (Beyond Photography, 1988).\n" +
	"Translate the user's requested visual effect into ONE valid single-line Popi expression.\n" +
	"Rules of Popi:\n" +
	"- Image is 248x248 grayscale (pixel intensity 0..255).\n" +
	"- Constants: X=247, Y=247, Z=255, R=175 (max radius), A=360.\n" +
	"- Coordinates: Cartesian x, y; Polar r (0..175 from center), a (angle in degrees -180..180).\n" +
	"- Source images: $1 (portrait 1), $2 (portrait 2), old (current displayed image).\n" +
	"- Pixel lookup: $1 (at x,y), $1[xexpr, yexpr] (Cartesian), or $1[rexpr, aexpr] (Polar when r and a are used).\n" +
	"- Operators (ALL INTEGER arithmetic, NO floats): + - * / % ** > < >= <= == != && || ^ ! cond ? a : b.\n" +
	"- Functions: sin(deg) returns -255..255, cos(deg) returns -255..255, atan(y,x), sqrt(n), log(n), abs(n).\n" +
	"- Built-in user filters: u oil, u melting, u slicer, u shear, u tiling, u matte.\n" +
	"- Always write expressions that start with 'new = ' (or 'u <filter>').\n" +
	"- Output ONLY the single Popi line with NO markdown, NO backticks, NO explanation.\n" +
	"Examples:\n" +
	"  new = Z - $1\n" +
	"  new = $1[r, a + r*2]\n" +
	"  new = $1[x + sin(y*5)/15, y]\n" +
	"  new = ($1 > 128) ? Z : 0\n";

parsed := array[MANY] of int;
src := array[MANY] of ref SRC;
CUROLD: int = 0;
CURNEW: int = 1;
lexval: int;
prs: int = 0;
nsrc: int = 2;
text: string;
io: ref Iobuf;
ctxt: ref Draw->Context;
eflag: string;
aibusy := 0;

Popi: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

init(ct: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	math = load Math Math->PATH;
	bufio = load Bufio Bufio->PATH;
	libc = load Libc Libc->PATH;
	rand = load Rand Rand->PATH;
	draw = load Draw Draw->PATH;
	arg = load Arg Arg->PATH;
	str = load String String->PATH;
	dial = load Dial Dial->PATH;
	selectfile = load Selectfile Selectfile->PATH;
	tk = load Tk Tk->PATH;
	tkclient = load Tkclient Tkclient->PATH;

	ctxt = ct;
	sys->pctl(Sys->NEWPGRP|Sys->FORKNS, nil);
	rand->init(sys->millisec());
	if(selectfile != nil)
		selectfile->init();

	arg->init(argv);
	while((c := arg->opt()) != 0)
		case c {
		'e' => eflag = arg->earg();
		* => sys->fprint(fildes(2), "popi: unknown option -%c\n", c);
		}
	argv = arg->argv();

	for(i := 0; i < MANY; i++)
		src[i] = ref SRC;
	src[CUROLD].pix = array[DEF_Y] of array of int;
	src[CURNEW].pix = array[DEF_Y] of array of int;
	for(i = 0; i < DEF_Y; i++){
		src[CUROLD].pix[i] = array[DEF_X] of {* => 0};
		src[CURNEW].pix[i] = array[DEF_X] of {* => 0};
	}
	mkpolar();

	if(argv != nil) {
		for(; argv != nil; argv = tl argv)
			getpix(src[nsrc], hd argv);
	} else {
		# Auto-load default Beyond Photography sample images
		if(sys->stat("/lib/popi/face1").t0 >= 0)
			getpix(src[nsrc], "/lib/popi/face1");
		if(sys->stat("/lib/popi/face2").t0 >= 0)
			getpix(src[nsrc], "/lib/popi/face2");
	}
	if(nsrc > 2)
		copy_src_to_old(2);

	if(eflag != nil)
		eval_line(eflag);

	tkclient->init();
	run_gui();
}

copy_src_to_old(idx: int)
{
	if(idx < 0 || idx >= nsrc || src[idx].pix == nil)
		return;
	for(y := 0; y < DEF_Y; y++)
		for(x := 0; x < DEF_X; x++)
			src[CUROLD].pix[y][x] = src[idx].pix[y][x];
}

load_slot1(path: string): int
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return -1;
	into := src[2];
	if(into.pix == nil) {
		into.pix = array[DEF_Y] of array of int;
		for(i := 0; i < DEF_Y; i++)
			into.pix[i] = array[DEF_X] of int;
	}
	buf := array[DEF_X] of byte;
	for(i := 0; i < DEF_Y; i++) {
		n := sys->read(fd, buf, DEF_X);
		for(j := 0; j < DEF_X; j++) {
			if(j < n)
				into.pix[i][j] = int buf[j];
			else
				into.pix[i][j] = 0;
		}
	}
	into.str = path;
	if(nsrc < 3)
		nsrc = 3;
	copy_src_to_old(2);
	return 0;
}

eval_line(line: string): (int, string)
{
	line = trimws(line);
	if(line == "")
		return (0, "Empty formula");
	noerr = 1;
	lasterr = nil;
	io = bufio->sopen(line + "\n");
	parse();
	if(!noerr) {
		if(lasterr == nil) lasterr = "syntax error";
		return (0, lasterr);
	}
	return (1, "OK");
}

run_gui()
{
	(top, ctl) := tkclient->toplevel(ctxt, nil, "Popi — Digital Darkroom", Tkclient->Appl);
	cmdch := chan of string;
	aich := chan of (string, string);
	tk->namechan(top, cmdch, "cmd");

	# Menu bar
	cmd(top, "frame .mbar -bd 1 -relief raised");
	cmd(top, "menubutton .mbar.file -text {File} -menu .mbar.file.m");
	cmd(top, "menu .mbar.file.m");
	for(fi := 1; fi <= 5; fi++)
		cmd(top, sprint(".mbar.file.m add command -label {Load face%d ($1)} -command {send cmd load /lib/popi/face%d}", fi, fi));
	cmd(top, ".mbar.file.m add separator");
	cmd(top, ".mbar.file.m add command -label {Open image...} -command {send cmd open}");
	cmd(top, ".mbar.file.m add command -label {Save raw (/tmp/popi_out.raw)} -command {send cmd save}");
	cmd(top, ".mbar.file.m add command -label {Reset to $1} -command {send cmd reset}");
	cmd(top, ".mbar.file.m add command -label {Swap old/new} -command {send cmd swap}");
	cmd(top, ".mbar.file.m add separator");
	cmd(top, ".mbar.file.m add command -label {Quit} -command {send cmd quit}");

	cmd(top, "menubutton .mbar.demo -text {Demos} -menu .mbar.demo.m");
	cmd(top, "menu .mbar.demo.m");
	for(di := 0; di < len demos; di++)
		cmd(top, sprint(".mbar.demo.m add command -label %s -command {send cmd demo %d}",
			tk->quote(demos[di].label), di));

	cmd(top, "menubutton .mbar.help -text {Help} -menu .mbar.help.m");
	cmd(top, "menu .mbar.help.m");
	cmd(top, ".mbar.help.m add command -label {Syntax Reference} -command {send cmd help}");
	cmd(top, ".mbar.help.m add command -label {Loaded Files ($1..)} -command {send cmd files}");
	cmd(top, ".mbar.help.m add command -label {Clear Log} -command {send cmd clearlog}");
	cmd(top, "pack .mbar.file .mbar.demo .mbar.help -side left -padx 4 -pady 2");

	# Middle pane: Image panel (left) + History/Log (right)
	cmd(top, "frame .mid");
	cmd(top, "frame .mid.left -bd 1 -relief groove");
	cmd(top, sprint("panel .c -width %d -height %d -bd 1 -relief sunken", DEF_X, DEF_Y));
	cmd(top, "pack .c -in .mid.left -padx 6 -pady 6");

	cmd(top, "frame .mid.right");
	cmd(top, "scrollbar .mid.right.sb -command {.log yview}");
	cmd(top, "text .log -width 38w -height 15h -bg #f8f9fa -yscrollcommand {.mid.right.sb set}");
	cmd(top, "pack .mid.right.sb -in .mid.right -side right -fill y");
	cmd(top, "pack .log -in .mid.right -side left -fill both -expand 1");
	cmd(top, "pack .mid.left -side left -padx 4 -pady 4");
	cmd(top, "pack .mid.right -side left -fill both -expand 1 -padx 4 -pady 4");

	# Formula input bar
	cmd(top, "frame .fbar -bd 1 -relief groove");
	cmd(top, "label .fbar.l -text {Formula:} -width 9w -anchor e");
	cmd(top, "entry .fbar.e -width 42w -bg white");
	cmd(top, ".fbar.e insert 0 {new = $1[r, a + r*2]}");
	cmd(top, "bind .fbar.e <Key-\n> {send cmd run}");
	cmd(top, "button .fbar.run -text {Run} -command {send cmd run}");
	cmd(top, "button .fbar.rst -text {Reset} -command {send cmd reset}");
	cmd(top, "pack .fbar.l -side left -padx 2 -pady 3");
	cmd(top, "pack .fbar.e -side left -fill x -expand 1 -padx 2 -pady 3");
	cmd(top, "pack .fbar.run .fbar.rst -side left -padx 2 -pady 3");

	# AI prompt bar
	cmd(top, "frame .abar -bd 1 -relief groove");
	cmd(top, "label .abar.l -text {AI Effect:} -width 9w -anchor e");
	cmd(top, "entry .abar.e -width 34w -bg #eef6ff");
	cmd(top, ".abar.e insert 0 {swirl portrait into a vortex}");
	cmd(top, "bind .abar.e <Key-\n> {send cmd ai}");
	cmd(top, "button .abar.go -text {Ask AI} -command {send cmd ai}");
	cmd(top, "button .abar.idea -text {AI Idea} -command {send cmd ai_idea}");
	cmd(top, "pack .abar.l -side left -padx 2 -pady 3");
	cmd(top, "pack .abar.e -side left -fill x -expand 1 -padx 2 -pady 3");
	cmd(top, "pack .abar.go .abar.idea -side left -padx 2 -pady 3");

	# Status bar
	cmd(top, "label .st -text {Ready — Pick a Demo, enter a Popi formula, or ask AI} -anchor w -bd 1 -relief sunken");

	cmd(top, "pack .mbar -fill x");
	cmd(top, "pack .mid -fill both -expand 1");
	cmd(top, "pack .fbar -fill x -padx 4 -pady 2");
	cmd(top, "pack .abar -fill x -padx 4 -pady 2");
	cmd(top, "pack .st -fill x");

	refresh_img(top);
	append_log(top, "Popi — Beyond Photography (G. Holzmann, 1988)\n");
	for(k := 2; k < nsrc; k++)
		append_log(top, sprint("  $%d = %s\n", k-1, src[k].str));
	append_log(top, "Tip: Pick Demos -> any effect, type a formula, or describe an effect in AI Effect.\n\n");

	tkclient->startinput(top, "ptr" :: "kbd" :: nil);
	tkclient->onscreen(top, nil);

	for(;;) alt {
	s := <-ctl or
	s = <-top.ctxt.ctl or
	s = <-top.wreq =>
		if(s == "exit") {
			tkclient->wmctl(top, s);
			return;
		}
		tkclient->wmctl(top, s);
	p := <-top.ctxt.ptr =>
		tk->pointer(top, *p);
	c := <-top.ctxt.kbd =>
		tk->keyboard(top, c);
	(formula, aierr) := <-aich =>
		aibusy = 0;
		cmd(top, ".abar.go configure -text {Ask AI}");
		if(aierr != nil) {
			append_log(top, "AI error: " + aierr + "\n");
			set_status(top, "AI error: " + aierr);
		} else {
			cmd(top, ".fbar.e delete 0 end; .fbar.e insert 0 " + tk->quote(formula));
			append_log(top, "AI -> " + formula + "\n");
			(ok, msg) := eval_line(formula);
			if(ok) {
				refresh_img(top);
				set_status(top, "AI applied: " + formula);
			} else {
				append_log(top, "  error: " + msg + "\n");
				set_status(top, "Error: " + msg);
			}
		}
	ev := <-cmdch =>
		(nil, flds) := sys->tokenize(ev, " \t");
		if(flds == nil) break;
		case hd flds {
		"quit" =>
			tkclient->wmctl(top, "exit");
			return;
		"run" =>
			formula := tk->cmd(top, ".fbar.e get");
			append_log(top, "> " + formula + "\n");
			(ok, msg) := eval_line(formula);
			if(ok) {
				refresh_img(top);
				set_status(top, "Ran: " + formula);
			} else {
				append_log(top, "  error: " + msg + "\n");
				set_status(top, "Error: " + msg);
			}
		"demo" =>
			if(tl flds != nil) {
				idx := int hd tl flds;
				if(idx >= 0 && idx < len demos) {
					d := demos[idx];
					cmd(top, ".fbar.e delete 0 end; .fbar.e insert 0 " + tk->quote(d.expr));
					append_log(top, sprint("[%s] %s\n", d.label, d.expr));
					(ok, msg) := eval_line(d.expr);
					if(ok) {
						refresh_img(top);
						set_status(top, sprint("%s: %s", d.label, d.expr));
					} else {
						append_log(top, "  error: " + msg + "\n");
						set_status(top, "Error: " + msg);
					}
				}
			}
		"reset" =>
			if(nsrc > 2) {
				copy_src_to_old(2);
				refresh_img(top);
				append_log(top, "Reset to $1 (" + src[2].str + ")\n");
				set_status(top, "Reset to $1");
			}
		"swap" =>
			CUROLD = CURNEW;
			CURNEW = 1 - CUROLD;
			refresh_img(top);
			set_status(top, "Swapped old/new buffers");
		"load" =>
			if(tl flds != nil) {
				path := hd tl flds;
				if(load_slot1(path) == 0) {
					refresh_img(top);
					append_log(top, "Loaded $1 = " + path + "\n");
					set_status(top, "Loaded " + path);
				} else {
					set_status(top, "Failed to open " + path);
				}
			}
		"open" =>
			if(selectfile != nil) {
				pat := list of { "* (All files)" };
				path := selectfile->filename(ctxt, top.image, "Open Popi 248x248 Image", pat, "/lib/popi");
				if(path != nil && path != "") {
					if(load_slot1(path) == 0) {
						refresh_img(top);
						append_log(top, "Loaded $1 = " + path + "\n");
						set_status(top, "Loaded " + path);
					} else {
						set_status(top, "Failed to open " + path);
					}
				}
			}
		"save" =>
			outp := "/tmp/popi_out.raw";
			putpix(src[CUROLD], outp);
			append_log(top, "Saved 248x248 raw grayscale -> " + outp + "\n");
			set_status(top, "Saved -> " + outp);
		"files" =>
			append_log(top, "Loaded images:\n");
			for(fk := 2; fk < nsrc; fk++)
				append_log(top, sprint("  $%d = %s\n", fk-1, src[fk].str));
		"help" =>
			append_log(top,
				"--- Popi Quick Reference ---\n" +
				"Coords: x,y (0..247) | Polar: r (0..175), a (deg)\n" +
				"Consts: X=247, Y=247, Z=255, R=175, A=360\n" +
				"Images: $1, $2, old | Index: $1[x,y] or $1[r,a]\n" +
				"Funcs:  sin cos atan(y,x) sqrt log abs\n" +
				"Ops:    + - * / % ** ? : == != < > <= >= && ||\n" +
				"Filters: u oil | u melting | u slicer | u shear | u tiling | u matte\n" +
				"----------------------------\n");
		"clearlog" =>
			cmd(top, ".log delete 1.0 end; update");
		"ai" =>
			if(aibusy) {
				set_status(top, "AI request already running...");
				break;
			}
			req := trimws(tk->cmd(top, ".abar.e get"));
			if(req == "") {
				set_status(top, "Enter a description in AI Effect first");
				break;
			}
			aibusy = 1;
			cmd(top, ".abar.go configure -text {Working...}");
			set_status(top, "Asking /n/llm to generate Popi formula...");
			append_log(top, "Prompt: " + req + "\n");
			spawn ask_ai(req, aich);
		"ai_idea" =>
			if(aibusy) {
				set_status(top, "AI request already running...");
				break;
			}
			aibusy = 1;
			cmd(top, ".abar.go configure -text {Working...}");
			set_status(top, "Asking /n/llm for a creative Beyond Photography formula...");
			req := sprint("Invent a surprising, visually striking single-line Popi optical distortion or artistic effect on portrait $1 (seed %d). Output ONLY the single 'new = ...' line.", rand->rand(10000));
			append_log(top, "Prompt: [AI Creative Idea]\n");
			spawn ask_ai(req, aich);
		}
	}
}

refresh_img(top: ref Toplevel)
{
	image := getimg();
	tk->putimage(top, ".c", image, nil);
	cmd(top, ".c dirty; update");
}

append_log(top: ref Toplevel, s: string)
{
	cmd(top, ".log insert end " + tk->quote(s) + "; .log see end; update");
}

set_status(top: ref Toplevel, s: string)
{
	cmd(top, ".st configure -text " + tk->quote(s) + "; update");
}

# Ensure /n/llm is mounted, auto-discovering via /mnt/registry or localhost:6672
ensure_llm(): string
{
	if(sys->stat("/n/llm/clone").t0 >= 0)
		return nil;

	addr := "";
	# Check /mnt/registry/index for a registered llm service
	rfd := sys->open("/mnt/registry/index", Sys->OREAD);
	if(rfd != nil) {
		buf := array[8192] of byte;
		n := sys->read(rfd, buf, len buf);
		if(n > 0) {
			(nil, lines) := sys->tokenize(string buf[:n], "\n");
			for(; lines != nil; lines = tl lines) {
				ln := hd lines;
				(nil, toks) := sys->tokenize(ln, " \t");
				if(toks == nil) continue;
				isllm := 0;
				for(t := tl toks; t != nil && tl t != nil; t = tl tl t)
					if(hd t == "resource" && hd tl t == "llm")
						isllm = 1;
				if(isllm) {
					addr = hd toks;
					break;
				}
			}
		}
	}

	cands: list of string;
	if(addr != "")
		cands = addr :: "tcp!127.0.0.1!6672" :: nil;
	else
		cands = "tcp!127.0.0.1!6672" :: "tcp!192.168.0.201!6672" :: nil;

	for(; cands != nil; cands = tl cands) {
		c := dial->dial(hd cands, nil);
		if(c != nil && c.dfd != nil) {
			if(sys->mount(c.dfd, nil, "/n/llm", Sys->MREPL, nil) >= 0)
				return nil;
		}
	}
	return "cannot find /n/llm (mount llmfs or start inferno-services)";
}

ask_ai(userprompt: string, reply: chan of (string, string))
{
	err := ensure_llm();
	if(err != nil) {
		reply <-= (nil, err);
		return;
	}
	cfd := sys->open("/n/llm/clone", Sys->OREAD);
	if(cfd == nil) {
		reply <-= (nil, sprint("open /n/llm/clone: %r"));
		return;
	}
	cbuf := array[64] of byte;
	cn := sys->read(cfd, cbuf, len cbuf);
	if(cn <= 0) {
		reply <-= (nil, "read /n/llm/clone failed");
		return;
	}
	cid := trimws(string cbuf[:cn]);
	base := "/n/llm/" + cid;

	# Include full Popi rules in data prompt
	# (llmfs Mdata mode sends only data_prompt as the user message).
	fullprompt := POPI_SYS_PROMPT + "\nUser request: " + userprompt + "\nPopi formula:\n";

	# Write prompt to data and close writer to trigger generation
	wfd := sys->open(base + "/data", Sys->OWRITE|Sys->OTRUNC);
	if(wfd == nil) {
		reply <-= (nil, sprint("open %s/data: %r", base));
		return;
	}
	pb := array of byte fullprompt;
	if(sys->write(wfd, pb, len pb) != len pb) {
		reply <-= (nil, sprint("write %s/data: %r", base));
		return;
	}
	wfd = nil;	# clunk triggers generation

	# Read generated response
	rfd := sys->open(base + "/data", Sys->OREAD);
	if(rfd == nil) {
		reply <-= (nil, sprint("read-open %s/data: %r", base));
		return;
	}
	out := "";
	rbuf := array[4096] of byte;
	for(;;) {
		rn := sys->read(rfd, rbuf, len rbuf);
		if(rn < 0) {
			reply <-= (nil, sprint("read %s/data: %r", base));
			return;
		}
		if(rn == 0)
			break;
		out += string rbuf[:rn];
	}
	rfd = nil;
	cfd = nil;

	formula := extract_formula(out);
	if(formula == "") {
		reply <-= (nil, "empty AI response");
		return;
	}
	reply <-= (formula, nil);
}

extract_formula(raw: string): string
{
	(nil, lines) := sys->tokenize(raw, "\r\n");
	first := "";
	for(; lines != nil; lines = tl lines) {
		ln := trimws(hd lines);
		if(ln == "" || (len ln >= 3 && ln[:3] == "```"))
			continue;
		# Strip inline backticks if wrapped
		if(len ln >= 2 && ln[0] == '`' && ln[len ln - 1] == '`')
			ln = trimws(ln[1:len ln - 1]);
		if(first == "")
			first = ln;
		if((len ln >= 4 && ln[:4] == "new ") || (len ln >= 4 && ln[:4] == "new=") ||
		   (len ln >= 4 && ln[:4] == "new[") || (len ln >= 2 && ln[:2] == "u "))
			return ln;
	}
	return first;
}

trimws(s: string): string
{
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\r' || s[i] == '\n'))
		i++;
	j := len s;
	while(j > i && (s[j-1] == ' ' || s[j-1] == '\t' || s[j-1] == '\r' || s[j-1] == '\n'))
		j--;
	return s[i:j];
}

parse(): int
{
	while(noerr)
		case(lat = lex()){
		'q' =>
			return 0;
		'\n' =>
			return 1;
		';' =>
			;
		'f' =>
			showfiles();
		'r' =>
			getname();
			if(!noerr)
				continue;
			getpix(src[nsrc], text);
		'w' =>
			getname();
			if(!noerr)
				continue;
			putpix(src[CUROLD], text);
		'u' =>
			getname();
			if(!noerr)
				continue;
			case text {
			"slicer" =>
				slicer();
			"oil" =>
				oil();
			"matte" =>
				matte();
			"shear" =>
				shear();
			"tiling" =>
				tiling();
			"melting" =>
				melting();
			* =>
				error("unknown user function: " + text, 0);
				continue;
			}
			CUROLD = CURNEW;
			CURNEW = 1-CUROLD;
		* =>
			transform();
			if(noerr)
				run();
		}
	return 1;
}

getname()
{
	t: int = lex();

	if(t != NAME && t != FNAME && !(isalpha(t)))
		error("expected name, bad token: ", t);
}

emit(what: int)
{
	if(prs >= MANY)
		error("expression too long", 0);
	parsed[prs++] = what;
}

error(s: string, d: int)
{
	lasterr = sprint("%s%d", s, d);
	sys->fprint(fildes(2), "popi: %s\n", lasterr);
	t := lat;
	while(t != '\n' && t != 'q')
		t = lex();
	noerr = 0;
}

Pow(a: int, b: int): int
{
	c: real = real a;
	d: real = real b;
	return int math->pow(c, d);
}

CART, POLAR: con iota;
Node: adt
{
	n: int;
	typ: int;
	b: array of int;
};

run()
{
	R := array[MANY] of Node;
	rr, tr: int;
	u, p: array of int;
	k, a, b, c, x, y: int;
	an, bn: Node;

	for(y = 0; y < DEF_Y; y++){
		p = src[CURNEW].pix[y];
		for(x = 0; x < DEF_X; x++){
			for((k, rr) = (0, 0); k < prs; k++){
				if(parsed[k] == VALUE){
					R[rr].typ = CART;
					R[rr++].n = parsed[++k];
					continue;
				}
				if(parsed[k] == '@'){
					v := R[--rr].n;
					if(v < 0) v = 0;
					else if(v > 255) v = 255;
					p[x] = v;
					continue;
				}
				case(parsed[k]){
				'+' =>
					a = R[--rr].n;
					tr = rr-1;
					R[tr].n = R[tr].n+a;
					if(R[rr].typ == POLAR) R[tr].typ = POLAR;
				'-' =>
					a = R[--rr].n;
					tr = rr-1;
					R[tr].n = R[tr].n-a;
					if(R[rr].typ == POLAR) R[tr].typ = POLAR;
				'*' =>
					a = R[--rr].n;
					tr = rr-1;
					R[tr].n = R[tr].n*a;
					if(R[rr].typ == POLAR) R[tr].typ = POLAR;
				'/' =>
					a = R[--rr].n;
					tr = rr-1;
					if(a == 0)
						R[tr].n = 0;
					else
						R[tr].n = R[tr].n/a;
					if(R[rr].typ == POLAR) R[tr].typ = POLAR;
				'%' =>
					a = R[--rr].n;
					tr = rr-1;
					if(a == 0)
						R[tr].n = 0;
					else
						R[tr].n = R[tr].n%a;
					if(R[rr].typ == POLAR) R[tr].typ = POLAR;
				'>' =>
					a = R[--rr].n;
					tr = rr-1;
					R[tr].n = R[tr].n > a;
				'<' =>
					a = R[--rr].n;
					tr = rr-1;
					R[tr].n = R[tr].n < a;
				GE =>
					a = R[--rr].n;
					tr = rr-1;
					R[tr].n = R[tr].n >= a;
				LE =>
					a = R[--rr].n;
					tr = rr-1;
					R[tr].n = R[tr].n <= a;
				EQ =>
					a = R[--rr].n;
					tr = rr-1;
					R[tr].n = R[tr].n == a;
				NE =>
					a = R[--rr].n;
					tr = rr-1;
					R[tr].n = R[tr].n != a;
				AND =>
					a = R[--rr].n;
					tr = rr-1;
					R[tr].n = R[tr].n && a;
				OR =>
					a = R[--rr].n;
					tr = rr-1;
					R[tr].n = R[tr].n || a;
				'^' =>
					a = R[--rr].n;
					tr = rr-1;
					R[tr].n = R[tr].n|a;
				'x' =>
					R[rr].typ = CART;
					R[rr++].n = x;
				'y' =>
					R[rr].typ = CART;
					R[rr++].n = y;
				'a' =>
					R[rr].typ = POLAR;
					R[rr++].n = avals[y*DEF_X + x];
				'r' =>
					R[rr].typ = POLAR;
					R[rr++].n = rvals[y*DEF_X + x];
				UMIN =>
					tr = rr-1;
					R[tr].n = -R[tr].n;
				'!' =>
					tr = rr-1;
					R[tr].n = !R[tr].n;
				'=' =>
					a = R[--rr].n;
					if(a < 0) a = 0;
					else if(a > 255) a = 255;
					u = R[--rr].b;
					u[0] = a;
				RVAL =>
					an = R[--rr];
					bn = R[--rr];
					if(an.typ != POLAR && bn.typ != POLAR){
						a = clamp(an.n, DEF_Y);
						b = clamp(bn.n, DEF_X);
					}else{
						b = clamp(int (real bn.n * cos(DtoR(real an.n)) + real DEF_X / 2.0), DEF_Y);
						a = clamp(int (real -bn.n * sin(DtoR(real an.n)) + real DEF_Y / 2.0), DEF_X);
					}
					tr = rr-1;
					c = R[tr].n;
					R[tr].typ = CART;
					R[tr].n = int src[c].pix[a][b];
				LVAL =>
					an = R[--rr];
					bn = R[--rr];
					if(an.typ != POLAR && bn.typ != POLAR){
						a = clamp(an.n, DEF_Y);
						b = clamp(bn.n, DEF_X);
					}else{
						b = clamp(int (real bn.n * cos(DtoR(real an.n)) + real DEF_X / 2.0), DEF_Y);
						a = clamp(int (real -bn.n * sin(DtoR(real an.n)) + real DEF_Y / 2.0), DEF_X);
					}
					tr = rr-1;
					c = R[tr].n;
					R[tr].typ = CART;
					R[tr].b = src[c].pix[a][b:];
				POW =>
					a = R[--rr].n;
					R[rr-1].n = Pow(R[rr-1].n, a);
				'?' =>
					a = R[--rr].n;
					k++;
					if(!a)
						k = parsed[k];
				':' =>
					k = parsed[k+1];
				SIN =>
					tr = rr-1;
					R[tr].n = int (sin(DtoR(real R[tr].n)) * real Zmax);
				COS =>
					tr = rr-1;
					R[tr].n = int (cos(DtoR(real R[tr].n)) * real Zmax);
				ATAN =>
					a = R[--rr].n;
					tr = rr-1;
					R[tr].n = int RtoD(atan2(real R[tr].n, real a));
				SQRT =>
					tr = rr-1;
					if(R[tr].n > 0)
						R[tr].n = int sqrt(real R[tr].n);
					else
						R[tr].n = 0;
				LOG =>
					tr = rr-1;
					if(R[tr].n > 0)
						R[tr].n = int log(real R[tr].n);
					else
						R[tr].n = 0;
				ABS =>
					tr = rr-1;
					if(R[tr].n < 0)
						R[tr].n = -R[tr].n;
				* =>
					error("run: unknown operator ", parsed[k]);
					return;
				}
			}
		}
	}
	CUROLD = CURNEW;
	CURNEW = 1-CUROLD;
}

lex(): int
{
	c: int;

	do{
		c = io.getc();
	}while(c == ' ' || c == '\t');
	if(isdigit(c))
		c = getnumber(c);
	else if(isalpha(c) || c == '_')
		c = getstring(c);
	case(c){
	Bufio->EOF =>
		c = 'q';
	'*' =>
		c = follow('*', POW, c);
	'>' =>
		c = follow('=', GE, c);
	'<' =>
		c = follow('=', LE, c);
	'!' =>
		c = follow('=', NE, c);
	'=' =>
		c = follow('=', EQ, c);
	'|' =>
		c = follow('|', OR, c);
	'&' =>
		c = follow('&', AND, c);
	'Z' =>
		c = VALUE;
		lexval = 255;
	'Y' =>
		c = VALUE;
		lexval = DEF_Y-1;
	'X' =>
		c = VALUE;
		lexval = DEF_X-1;
	'R' =>
		c = VALUE;
		lexval = int hypot(real(DEF_X/2), real(DEF_Y/2));
	'A' =>
		c = VALUE;
		lexval = 360;
	* =>
		;
	}
	return c;
}

getnumber(first: int): int
{
	c: int;

	lexval = first-'0';
	while(isdigit(c = io.getc()))
		lexval = 10*lexval+c-'0';
	pushback(c);
	return VALUE;
}

getstring(first: int): int
{
	c: int = first;
	buf := array[128] of byte;
	n := 0;

	do{
		if(n < len buf)
			buf[n++] = byte c;
		c = io.getc();
	}while(isalpha(c) || c == '_' || isdigit(c));
	pushback(c);
	text = string buf[0:n];
	case (text) {
	"new" => return NEW;
	"old" => return OLD;
	"sin" => return SIN;
	"cos" => return COS;
	"atan" => return ATAN;
	"sqrt" => return SQRT;
	"log" => return LOG;
	"abs" => return ABS;
	};
	for(c = 2; c < nsrc; c++)
		if(src[c].str == text){
			lexval = c-1;
			return FNAME;
		}
	if(len text > 1)
		return NAME;
	return first;
}

follow(tok: int, ifyes: int, ifno: int): int
{
	c: int;

	if((c = io.getc()) == tok)
		return ifyes;
	pushback(c);
	return ifno;
}

pushback(nil: int)
{
	io.ungetc();
}

getpix(into: ref SRC, s: string)
{
	fd: ref Sys->FD;
	i: int;

	if((fd = sys->open(s, Sys->OREAD)) == nil){
		fprint(fildes(2), "popi: no file %s\n", s);
		return;
	}
	if(into.pix == nil){
		into.pix = array[DEF_Y] of array of int;
		for(i = 0; i < DEF_Y; i++)
			into.pix[i] = array[DEF_X] of int;
	}
	buf := array[DEF_X] of byte;
	for(i = 0; i < DEF_Y; i++){
		sys->read(fd, buf, DEF_X);
		for(j := 0; j < DEF_X; j++)
			into.pix[i][j] = int buf[j];
	}
	into.str = s;
	nsrc++;
}

putpix(into: ref SRC, s: string)
{
	fd: ref Sys->FD;
	i, j, c: int;
	buf := array[DEF_X] of byte;

	if((fd = sys->create(s, Sys->OWRITE, 8r666)) == nil){
		fprint(fildes(2), "popi: cannot create %s\n", s);
		return;
	}
	for(i = 0; i < DEF_Y; i++){
		for(j = 0; j < DEF_X; j++){
			c = int into.pix[i][j];
			if(c == 10 || c == 26)
				buf[j] = byte (c-1);
			else
				buf[j] = byte c;
		}
		sys->write(fd, buf, DEF_X);
	}
}

showfiles()
{
	n: int;

	if(nsrc == 2)
		sys->print("no files open\n");
	else
		for(n = 2; n < nsrc; n++)
			sys->print("$%d = %s\n", n-1, src[n].str);
}

lat: int;
op := array[4] of {
	array[7] of { '*', '/', '%', 0, 0, 0, 0 },
	array[7] of { '+', '-', 0, 0, 0, 0, 0 },
	array[7] of { '>', '<', GE, LE, EQ, NE, 0 },
	array[7] of { '^', AND, OR, 0, 0, 0, 0 },
};

expr()
{
	remem1, remem2: int;

	level(3);
	if(lat == '?'){
		lat = lex();
		emit('?');
		remem1 = prs;
		emit(0);
		expr();
		expect(':');
		emit(':');
		remem2 = prs;
		emit(0);
		parsed[remem1] = prs-1;
		expr();
		parsed[remem2] = prs-1;
	}
}

level(nr: int)
{
	i: int;

	if(nr < 0){
		factor();
		return;
	}
	level(nr-1);
	for(i = 0; op[nr][i] != 0 && noerr; i++)
		if(lat == op[nr][i]){
			lat = lex();
			level(nr);
			emit(op[nr][i]);
			break;
		}
}

transform()
{
	prs = 0;
	if(lat != NEW){
		expr();
		emit('@');
		pushback(lat);
		return;
	}
	lat = lex();
	if(lat == '['){
		fileref(CURNEW, LVAL);
		expect('=');
		expr();
		emit('=');
	}else{
		expect('=');
		expr();
		emit('@');
	}
	if(lat != '\n' && lat != ';' && lat != 'q')
		error("syntax error, separator ", lat);
	pushback(lat);
}

factor()
{
	n: int;

	case(lat){
	'(' =>
		lat = lex();
		expr();
		expect(')');
	'-' =>
		lat = lex();
		factor();
		emit(UMIN);
	'!' =>
		lat = lex();
		factor();
		emit('!');
	OLD =>
		lat = lex();
		fileref(CUROLD, RVAL);
	FNAME =>
		n = lexval;
		lat = lex();
		fileref(n+1, RVAL);
	'$' =>
		lat = lex();
		expect(VALUE);
		fileref(lexval+1, RVAL);
	VALUE =>
		emit(VALUE);
		emit(lexval);
		lat = lex();
	'y' or 'x' or 'a' or 'r' =>
		emit(lat);
		lat = lex();
	SIN =>
		lat = lex();
		expr();
		emit(SIN);
	COS =>
		lat = lex();
		expr();
		emit(COS);
	ATAN =>
		lat = lex();
		expect('(');
		expr();
		expect(',');
		expr();
		expect(')');
		emit(ATAN);
	ABS =>
		lat = lex();
		expr();
		emit(ABS);
	LOG =>
		lat = lex();
		expr();
		emit(LOG);
	SQRT =>
		lat = lex();
		expr();
		emit(SQRT);
	* =>
		error("expr error, token ", lat);
	}
	if(lat == POW){
		lat = lex();
		factor();
		emit(POW);
	}
}

fileref(val: int, tok: int)
{
	if(val < 0 || val >= nsrc)
		error("bad file number: ", val);
	emit(VALUE);
	emit(val);
	if(lat == '['){
		lat = lex();
		expr();
		expect(',');
		expr();
		expect(']');
	}
	else{
		emit('x');
		emit('y');
	}
	emit(tok);
}

expect(t: int)
{
	if(lat == t)
		lat = lex();
	else
		error("expected token ", t);
}

N: con 3;

oil()
{
	x, y, dx, dy, mfp: int;
	histo := array[256] of int;

	for(y = N; y < DEF_Y-N; y++)
		for(x = N; x < DEF_X-N; x++){
			for(dx = 0; dx < 256; dx++)
				histo[dx] = 0;
			for(dy = y-N; dy <= y+N; dy++)
				for(dx = x-N; dx <= x+N; dx++)
					histo[int src[CUROLD].pix[dy][dx]]++;
			for(dx = dy = 0; dx < 256; dx++)
				if(histo[dx] > dy){
					dy = histo[dx];
					mfp = dx;
				}
			src[CURNEW].pix[y][x] = mfp;
		}
}

shear()
{
	x, y, r, dx, dy: int;
	yshift := array[DEF_X] of int;

	for(x = r = 0; x < DEF_X; x++){
		if(rand->rand(256) < 128)
			r--;
		else
			r++;
		yshift[x] = r;
	}
	for(y = 0; y < DEF_Y; y++){
		if(rand->rand(256) < 128)
			r--;
		else
			r++;
		for(x = 0; x < DEF_X; x++){
			dx = x+r;
			dy = y+yshift[x];
			if(dx >= DEF_X || dy >= DEF_Y || dx < 0 || dy < 0)
				continue;
			src[CURNEW].pix[y][x] = src[CUROLD].pix[dy][dx];
		}
	}
}

slicer()
{
	x, y, r, dx, dy: int;
	xshift := array[DEF_Y] of int;
	yshift := array[DEF_X] of int;

	for(x = dx = 0; x < DEF_X; x++){
		if(dx == 0){
			r = (rand->rand(64))-32;
			dx = 8+rand->rand(32);
		}
		else
			dx--;
		yshift[x] = r;
	}
	for(y = dy = 0; y < DEF_Y; y++){
		if(dy == 0){
			r = (rand->rand(64))-32;
			dy = 8+rand->rand(32);
		}
		else
			dy--;
		xshift[y] = r;
	}
	for(y = 0; y < DEF_Y; y++)
		for(x = 0; x < DEF_X; x++){
			dx = x+xshift[y];
			dy = y+yshift[x];
			if(dx < DEF_X && dy < DEF_Y && dx >= 0 && dy >= 0)
				src[CURNEW].pix[y][x] = src[CUROLD].pix[dy][dx];
		}
}

T: con 25;

tiling()
{
	x, y, dx, dy, ox, oy, nx, ny: int;

	for(y = 0; y < DEF_Y-T; y += T)
		for(x = 0; x < DEF_X-T; x += T){
			ox = (rand->rand(32))-16;
			oy = (rand->rand(32))-16;
			for(dy = y; dy < y+T; dy++)
				for(dx = x; dx < x+T; dx++){
					nx = dx+ox;
					ny = dy+oy;
					if(nx >= DEF_X || ny >= DEF_Y || nx < 0 || ny < 0)
						continue;
					src[CURNEW].pix[ny][nx] = src[CUROLD].pix[dy][dx];
				}
		}
}

melting()
{
	x, y, val, k: int;

	for(k = 0; k < DEF_X*DEF_Y; k++){
		x = rand->rand(DEF_X);
		y = rand->rand(DEF_Y-1);
		while(y < DEF_Y-1 && src[CUROLD].pix[y][x] <= src[CUROLD].pix[y+1][x]){
			val = int src[CUROLD].pix[y][x];
			src[CUROLD].pix[y][x] = src[CUROLD].pix[y+1][x];
			src[CUROLD].pix[y+1][x] = val;
			y++;
		}
	}
	for(y = 0; y < DEF_Y; y++)
		for(x = 0; x < DEF_X; x++)
			src[CURNEW].pix[y][x] = src[CUROLD].pix[y][x];
}

G: con 7.5;

matte()
{
	x, y: int;
	lookup := array[256] of int;

	for(x = 0; x < 256; x++)
		if(255.*math->pow(real x/255., G) < 3.)
			lookup[x] = 255;
		else
			lookup[x] = 0;
	for(y = 0; y < DEF_Y; y++)
		for(x = 0; x < DEF_X; x++)
			src[CURNEW].pix[y][x] = lookup[int src[CUROLD].pix[y][x]];
}

RtoD(v: real): real
{
	return v / (2.0 * Math->Pi) * 360.0;
}

DtoR(v: real): real
{
	return (v / 360.0) * 2.0 * Math->Pi;
}

rvals: array of int;
avals: array of int;

mkpolar()
{
	avals = array[DEF_X*DEF_Y] of int;
	rvals = array[DEF_X*DEF_Y] of int;
	x, y, ap, rp, ymax, ymin, xmin, xmax: int;

	ymax = DEF_Y / 2;
	ymin = -(DEF_Y - 1)/2;
	xmin = -DEF_X / 2;
	xmax = (DEF_X - 1)/2;
	ap = 0;
	rp = 0;
	for(y = ymax; y >= ymin; y--){
		for(x = xmin; x <= xmax; x++){
			xd := real x;
			yd := real y;
			avals[ap++] = int RtoD(atan2(yd, xd));
			rvals[rp++] = int hypot(xd, yd);
		}
	}
}

dowrap := 0;
clamp(n: int, max: int): int
{
	if(dowrap)
		return wrap(n, max);
	else
		return minmax(n, max);
}

wrap(n: int, max: int): int
{
	while(n < 0)
		n += max;
	if(n >= max)
		return n % max;
	else
		return n;
}

minmax(n: int, max: int): int
{
	if(n < 0)
		return 0;
	else if(n >= max)
		return max - 1;
	else
		return n;
}

getimg(): ref Draw->Image
{
	i, j, c: int;
	buf := array[DEF_X*DEF_Y] of byte;
	into := src[CUROLD];
	for(i = 0; i < DEF_Y; i++){
		for(j = 0; j < DEF_X; j++){
			c = int into.pix[i][j];
			if(c < 0) c = 0;
			else if(c > 255) c = 255;
			buf[(i*DEF_X) + j] = byte c;
		}
	}
	image := ctxt.display.newimage(Rect((0, 0), (DEF_X, DEF_Y)), Draw->GREY8, 0, Draw->Black);
	image.writepixels(Rect((0, 0), (DEF_X, DEF_Y)), buf);
	return image;
}

cmd(t: ref Tk->Toplevel, s: string): string
{
	rv := tk->cmd(t, s);
	if(rv != nil && rv[0] == '!')
		fprint(fildes(2), "popi tk->cmd(%s): %s\n", s, rv);
	return rv;
}
