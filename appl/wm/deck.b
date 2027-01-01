implement WmDeck;

#
# wm/deck — HyperCard-style Programmable Micro-App Card Runner (!Deck).
#
# Each card lives in `<deckdir>/<card>.yaml` (default `/lib/deck/home.yaml`):
#   title: Bell Labs 1995 Terminal
#   bg: #101820
#   draw:
#     - rect 20 20 440 120 #1b2838 #66e0a0
#     - text 230 60 #66e0a0 INFERNO64 HYPERCARD DECK
#     - oval 360 150 420 210 #d9534f #ffffff
#     - line 20 140 440 140 #3a7ca5
#   buttons:
#     - Explore Lab | goto lab
#     - Run Date | sh date
#     - Unlock Secret | set unlocked=yes
#   text:
#     - Welcome to the personal hobby space.
#
# State persists in `<deckdir>/state.kv` (`key=val` lines) and can be referenced
# as `$(key)` inside card text/draw lines! Claw can author new cards directly
# as YAML files in `/lib/deck/`.
#

include "sys.m";
	sys: Sys;
	sprint, open, create, read, write, pipe, dup, pctl, OREAD, OWRITE: import sys;
include "draw.m";
	draw: Draw;
include "tk.m";
	tk: Tk;
	Toplevel: import tk;
include "tkclient.m";
	tkclient: Tkclient;
include "yaml.m";
	yaml: Yaml;
	Prop: import yaml;
include "sh.m";
	sh: Sh;

WmDeck: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

deckdir := "/lib/deck";
curcard := "home";
hist: list of string;
kvkeys: array of string;
kvvals: array of string;
nkv := 0;
actions: array of string;
gctxt: ref Draw->Context;

tkcfg := array[] of {
	"frame .top -bd 1 -relief raised",
	"button .top.home -text {Home} -command {send cmd goto home}",
	"button .top.back -text {< Back} -command {send cmd back}",
	"button .top.rel -text {Reload} -command {send cmd reload}",
	"label .top.title -text {HyperCard Deck}",
	"pack .top.home .top.back .top.rel -side left -padx 2 -pady 2",
	"pack .top.title -side left -padx 8",

	"canvas .c -width 460 -height 260 -bg #101820",
	"frame .btns -bd 1 -relief groove",
	"text .out -width 60w -height 5h -bg #f6f8fa -fg #111111",
	"label .st -text {Ready} -anchor w -bd 1 -relief sunken",

	"pack .top -fill x",
	"pack .c -fill both -expand 1",
	"pack .btns -fill x",
	"pack .out -fill x",
	"pack .st -fill x",
};

init(ctxt: ref Draw->Context, args: list of string)
{
	gctxt = ctxt;
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	tk = load Tk Tk->PATH;
	tkclient = load Tkclient Tkclient->PATH;
	yaml = load Yaml Yaml->PATH;
	yaml->init();
	sh = load Sh Sh->PATH;

	sys->pctl(Sys->NEWPGRP, nil);
	tkclient->init();

	if(args != nil && tl args != nil)
		deckdir = hd tl args;

	kvkeys = array[32] of string;
	kvvals = array[32] of string;
	load_state();

	(top, wmchan) := tkclient->toplevel(ctxt, "", "HyperCard Deck", Tkclient->Appl);
	cmdch := chan of string;
	tk->namechan(top, cmdch, "cmd");
	for(i := 0; i < len tkcfg; i++)
		tk->cmd(top, tkcfg[i]);
	tkclient->onscreen(top, nil);
	tkclient->startinput(top, "kbd" :: "ptr" :: nil);

	load_card(top, curcard, 0);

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
		"goto" =>
			if(tl flds != nil)
				load_card(top, hd tl flds, 1);
		"back" =>
			if(hist != nil) {
				prev := hd hist;
				hist = tl hist;
				load_card(top, prev, 0);
			}
		"reload" =>
			load_state();
			load_card(top, curcard, 0);
		"act" =>
			if(tl flds != nil) {
				idx := int hd tl flds;
				if(idx >= 0 && idx < len actions)
					run_action(top, actions[idx]);
			}
		}
	}
}

load_card(top: ref Toplevel, name: string, pushhist: int)
{
	if(pushhist && name != curcard)
		hist = curcard :: hist;
	curcard = name;
	path := deckdir + "/" + name + ".yaml";
	raw := readfile(path);
	if(raw == "") {
		tk->cmd(top, ".c delete all; .out delete 1.0 end");
		tk->cmd(top, ".out insert end " + tk->quote("Card not found: " + path + "\n"));
		tk->cmd(top, ".st configure -text " + tk->quote("Missing card: " + name) + "; update");
		return;
	}
	props := yaml->parse(raw);
	title := expand(yaml->getone(props, "title"));
	if(title == "") title = name;
	bg := yaml->getone(props, "bg");
	if(bg == "") bg = "#101820";

	tk->cmd(top, ".top.title configure -text " + tk->quote(title));
	tk->cmd(top, ".c configure -bg " + bg + "; .c delete all");

	# Render canvas primitives
	draws := yaml->get(props, "draw");
	for(dl := draws; dl != nil; dl = tl dl)
		draw_prim(top, expand(hd dl));

	# Render text lines
	tk->cmd(top, ".out delete 1.0 end");
	txts := yaml->get(props, "text");
	for(tl1 := txts; tl1 != nil; tl1 = tl tl1)
		tk->cmd(top, ".out insert end " + tk->quote(expand(hd tl1) + "\n"));

	# Rebuild buttons
	for(b := 0; b < 16; b++)
		tk->cmd(top, sprint("destroy .btns.b%d", b));
	blist := yaml->get(props, "buttons");
	actions = array[len blist] of string;
	bi := 0;
	for(bl := blist; bl != nil; bl = tl bl) {
		(lbl, act) := splitbar(hd bl);
		actions[bi] = act;
		tk->cmd(top, sprint("button .btns.b%d -text %s -command {send cmd act %d}", bi, tk->quote(expand(lbl)), bi));
		tk->cmd(top, sprint("pack .btns.b%d -side left -padx 3 -pady 3", bi));
		bi++;
	}
	tk->cmd(top, ".st configure -text " + tk->quote("Card: " + name + " (" + path + ")") + "; update");
}

draw_prim(top: ref Toplevel, line: string)
{
	(nil, f) := sys->tokenize(line, " \t");
	if(len f < 5) return;
	op := hd f; f = tl f;
	case op {
	"rect" =>
		if(len f < 5) return;
		x1 := hd f; f = tl f; y1 := hd f; f = tl f;
		x2 := hd f; f = tl f; y2 := hd f; f = tl f;
		fill := hd f; f = tl f;
		outl := fill;
		if(f != nil) outl = hd f;
		tk->cmd(top, sprint(".c create rectangle %s %s %s %s -fill %s -outline %s -width 2", x1, y1, x2, y2, fill, outl));
	"oval" =>
		if(len f < 5) return;
		x1 := hd f; f = tl f; y1 := hd f; f = tl f;
		x2 := hd f; f = tl f; y2 := hd f; f = tl f;
		fill := hd f; f = tl f;
		outl := fill;
		if(f != nil) outl = hd f;
		tk->cmd(top, sprint(".c create oval %s %s %s %s -fill %s -outline %s -width 2", x1, y1, x2, y2, fill, outl));
	"line" =>
		if(len f < 5) return;
		x1 := hd f; f = tl f; y1 := hd f; f = tl f;
		x2 := hd f; f = tl f; y2 := hd f; f = tl f;
		fill := hd f;
		tk->cmd(top, sprint(".c create line %s %s %s %s -fill %s -width 2", x1, y1, x2, y2, fill));
	"text" =>
		if(len f < 4) return;
		x := hd f; f = tl f; y := hd f; f = tl f;
		fill := hd f; f = tl f;
		txt := joinspace(f);
		tk->cmd(top, sprint(".c create text %s %s -text %s -fill %s", x, y, tk->quote(txt), fill));
	}
}

run_action(top: ref Toplevel, act: string)
{
	(nil, f) := sys->tokenize(act, " \t");
	if(f == nil) return;
	cmd := hd f;
	rest := joinspace(tl f);
	case cmd {
	"goto" =>
		load_card(top, rest, 1);
	"set" =>
		(k, v) := spliteq(rest);
		if(k != "") {
			set_kv(k, expand(v));
			save_state();
			load_card(top, curcard, 0);
		}
	"sh" =>
		out := run_sh(expand(rest));
		tk->cmd(top, ".out insert end " + tk->quote("$ " + rest + "\n" + out + "\n"));
		tk->cmd(top, ".out see end; update");
	}
}

run_sh(cmd: string): string
{
	fds := array[2] of ref Sys->FD;
	if(pipe(fds) < 0) return "";
	spawn exec_sh(cmd, fds[1]);
	fds[1] = nil;
	buf := array[4096] of byte;
	out := "";
	while((n := read(fds[0], buf, len buf)) > 0)
		out += string buf[:n];
	return out;
}

exec_sh(cmd: string, wfd: ref Sys->FD)
{
	pctl(Sys->FORKFD, nil);
	dup(wfd.fd, 1);
	dup(wfd.fd, 2);
	wfd = nil;
	sh->system(gctxt, cmd);
}

# --- Persistent Card State (state.kv) -----------------------------------

load_state()
{
	nkv = 0;
	s := readfile(deckdir + "/state.kv");
	(nil, lines) := sys->tokenize(s, "\n");
	for(l := lines; l != nil; l = tl l) {
		(k, v) := spliteq(hd l);
		if(k != "") set_kv(k, v);
	}
}

save_state()
{
	s := "";
	for(i := 0; i < nkv; i++)
		s += kvkeys[i] + "=" + kvvals[i] + "\n";
	fd := create(deckdir + "/state.kv", OWRITE, 8r664);
	if(fd != nil) {
		b := array of byte s;
		write(fd, b, len b);
	}
}

set_kv(k, v: string)
{
	for(i := 0; i < nkv; i++)
		if(kvkeys[i] == k) { kvvals[i] = v; return; }
	if(nkv >= len kvkeys) {
		nk := array[len kvkeys * 2] of string;
		nv := array[len kvvals * 2] of string;
		nk[0:] = kvkeys; nv[0:] = kvvals;
		kvkeys = nk; kvvals = nv;
	}
	kvkeys[nkv] = k;
	kvvals[nkv] = v;
	nkv++;
}

get_kv(k: string): string
{
	for(i := 0; i < nkv; i++)
		if(kvkeys[i] == k) return kvvals[i];
	return "(unset)";
}

expand(s: string): string
{
	out := "";
	i := 0;
	while(i < len s) {
		if(i+2 < len s && s[i] == '$' && s[i+1] == '(') {
			j := i + 2;
			while(j < len s && s[j] != ')') j++;
			if(j < len s) {
				out += get_kv(s[i+2:j]);
				i = j + 1;
				continue;
			}
		}
		out[len out] = s[i++];
	}
	return out;
}

splitbar(s: string): (string, string)
{
	for(i := 0; i < len s; i++)
		if(s[i] == '|')
			return (trimws(s[:i]), trimws(s[i+1:]));
	return (trimws(s), "");
}

spliteq(s: string): (string, string)
{
	for(i := 0; i < len s; i++)
		if(s[i] == '=')
			return (trimws(s[:i]), trimws(s[i+1:]));
	return ("", "");
}

joinspace(l: list of string): string
{
	s := "";
	for(; l != nil; l = tl l) {
		if(s != "") s += " ";
		s += hd l;
	}
	return s;
}

trimws(s: string): string
{
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\r' || s[i] == '\n')) i++;
	j := len s;
	while(j > i && (s[j-1] == ' ' || s[j-1] == '\t' || s[j-1] == '\r' || s[j-1] == '\n')) j--;
	return s[i:j];
}

readfile(path: string): string
{
	fd := open(path, OREAD);
	if(fd == nil) return "";
	buf := array[8192] of byte;
	out := "";
	while((n := read(fd, buf, len buf)) > 0)
		out += string buf[:n];
	return out;
}
