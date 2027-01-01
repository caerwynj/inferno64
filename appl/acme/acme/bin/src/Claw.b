implement AcmeClaw;

#
# Claw — Acme coding agent client backed by clawfs(4).
#
# Run `Claw [prompt...]` from any Acme window to send the active window's file
# path and selected text (or buffer excerpt) to clawfs and stream the reply into
# a `+Claw` Acme window.
#
# Inside `+Claw`, tag commands:
#   Ask    — send the text after the last `---` separator (or selection) to Claw
#   Status — print /n/claw/ctl status
#   Reset  — reset Claw conversation context
#   Clear  — clear the `+Claw` window body
#   Del    — close the `+Claw` window
#

include "sys.m";
	sys: Sys;
	sprint, fprint, fildes, open, read, write, pread, stat, OREAD, OWRITE, ORDWR: import sys;
include "draw.m";
include "bufio.m";
	bufio: Bufio;
include "acmewin.m";
	acmewin: Acmewin;
	Win, Event: import acmewin;
include "dial.m";
	dial: Dial;
include "env.m";
	env: Env;
include "string.m";
	str: String;
include "arg.m";
	arg: Arg;

AcmeClaw: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

REG_DEF: con "tcp!192.168.0.201!6675";
MAXCTX: con 12000;

clawmnt := "/n/claw";
clawaddr := "";
regaddr := REG_DEF;
reqid := "";
srcwinid := "";
srcfile := "";

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	acmewin = load Acmewin Acmewin->PATH;
	acmewin->init();
	dial = load Dial Dial->PATH;
	env = load Env Env->PATH;
	str = load String String->PATH;
	arg = load Arg Arg->PATH;

	sys->pctl(Sys->NEWPGRP, nil);

	arg->init(args);
	while((c := arg->opt()) != 0)
		case c {
		'a' => clawaddr = arg->earg();
		'm' => clawmnt = arg->earg();
		'r' => regaddr = arg->earg();
		}
	rest := arg->argv();
	prompt := "";
	for(l := rest; l != nil; l = tl l) {
		if(prompt != "")
			prompt += " ";
		prompt += hd l;
	}

	srcwinid = env->getenv("acmewin");
	sel := "";
	if(srcwinid != nil && srcwinid != "")
		(srcfile, sel) = read_src_window(srcwinid);

	w := Win.wnew();
	w.wname("+Claw");
	w.wtagwrite("Ask Status Reset Clear ");
	w.wclean();

	(ok, info) := connect_clawfs();
	if(!ok) {
		w.wwritebody("Claw: could not connect to clawfs: " + info + "\n");
		w.wclean();
		spawn eventloop(w);
		return;
	}
	(rid, rerr) := read_all(clawmnt + "/clone");
	if(rerr != nil || trimws(rid) == "") {
		w.wwritebody("Claw: failed to clone slot: " + rerr + "\n");
		w.wclean();
		spawn eventloop(w);
		return;
	}
	reqid = trimws(rid);
	w.wwritebody(sprint("# Connected to clawfs (%s) slot req/%s\n", info, reqid));
	if(srcfile != "")
		w.wwritebody(sprint("# Source window: %s (acmewin=%s)\n", srcfile, srcwinid));
	w.wwritebody("# Type a prompt below a `---` line and middle-click `Ask` in the tag.\n\n");
	w.wclean();

	if(prompt != "" || sel != "") {
		full := build_prompt(prompt, srcfile, sel);
		ask_claw(w, full);
	}
	spawn eventloop(w);
}

build_prompt(prompt, file, sel: string): string
{
	if(prompt == "")
		prompt = "Explain this code and suggest any improvements or bug fixes:";
	if(file == "" && sel == "")
		return prompt;
	out := prompt + "\n";
	if(file != "")
		out += "\nFile: " + file + "\n";
	if(sel != "") {
		if(len sel > MAXCTX)
			sel = sel[:MAXCTX] + "\n... [truncated]\n";
		out += "```\n" + sel + "\n```\n";
	}
	return out;
}

ask_claw(w: ref Win, prompt: string)
{
	if(reqid == "") {
		w.wwritebody("Claw: not connected.\n");
		return;
	}
	w.wwritebody(">>> " + firstline(prompt) + "\n[thinking...]\n");
	w.wshow();
	w.wclean();

	pfile := clawmnt + "/req/" + reqid + "/prompt";
	rfile := clawmnt + "/req/" + reqid + "/reply";
	if(write_full(pfile, prompt) < 0) {
		w.wwritebody(sprint("Error writing prompt: %r\n\n"));
		w.wclean();
		return;
	}
	(reply, err) := read_all(rfile);
	if(err != nil)
		w.wwritebody("Error reading reply: " + err + "\n\n");
	else
		w.wwritebody(reply + "\n\n---\n");
	w.wshow();
	w.wclean();
}

eventloop(w: ref Win)
{
	c := chan of Event;
	spawn w.wslave(c);
	for(;;) {
		e := <-c;
		if(e.c1 == 0)
			break;
		if(e.c2 == 'x' || e.c2 == 'X') {
			cmd := trimws(string e.b[:e.nb]);
			case cmd {
			"Del" or "Delete" =>
				if(w.wdel(0))
					exit;
			"Clear" =>
				w.wreplace(",", "");
				w.wclean();
			"Status" =>
				(s, nil) := read_all(clawmnt + "/ctl");
				w.wwritebody("\n--- clawfs status ---\n" + s + "\n---\n");
				w.wshow();
				w.wclean();
			"Reset" =>
				write_full(clawmnt + "/ctl", "reset");
				w.wwritebody("\n[context reset]\n---\n");
				w.wshow();
				w.wclean();
			"Ask" =>
				body := w.wreadall();
				q := extract_after_sep(body);
				if(q == "") {
					w.wwritebody("\n# Nothing after last `---` line to send.\n---\n");
					w.wclean();
				} else {
					spawn ask_claw(w, q);
				}
			* =>
				w.wwriteevent(ref e);
			}
		} else if(e.c2 == 'l' || e.c2 == 'L') {
			w.wwriteevent(ref e);
		}
	}
}

extract_after_sep(s: string): string
{
	last := -1;
	n := len s;
	for(i := 0; i+3 <= n; i++) {
		if((i == 0 || s[i-1] == '\n') && s[i:i+3] == "---") {
			j := i + 3;
			while(j < n && s[j] != '\n')
				j++;
			if(j < n)
				j++;
			last = j;
		}
	}
	if(last < 0)
		return trimws(s);
	return trimws(s[last:]);
}

read_src_window(id: string): (string, string)
{
	base := "/mnt/acme/" + id;
	(tag, nil) := read_all(base + "/tag");
	fname := "";
	if(tag != "")
		(fname, nil) = str->splitl(tag, " \t\n");
	(sel, nil) := read_all(base + "/rdsel");
	if(trimws(sel) == "")
		(sel, nil) = read_all(base + "/body");
	return (fname, sel);
}

connect_clawfs(): (int, string)
{
	(ok, nil) := stat(clawmnt + "/ctl");
	if(ok >= 0)
		return (1, "mounted " + clawmnt);

	addr := clawaddr;
	if(addr == "")
		addr = discover_claw();
	if(addr == "")
		addr = "tcp!192.168.0.201!6673";

	cc := dial->dial(addr, nil);
	if(cc == nil)
		return (0, sprint("dial %s: %r", addr));
	if(sys->mount(cc.dfd, nil, clawmnt, Sys->MREPL, nil) < 0)
		return (0, sprint("mount %s at %s: %r", addr, clawmnt));
	return (1, addr);
}

discover_claw(): string
{
	(ok, nil) := stat("/mnt/registry/index");
	if(ok < 0) {
		cc := dial->dial(regaddr, nil);
		if(cc != nil)
			sys->mount(cc.dfd, nil, "/mnt/registry", Sys->MREPL, nil);
	}
	(idx, err) := read_all("/mnt/registry/index");
	if(err != nil || idx == "")
		return "";
	(nil, lines) := sys->tokenize(idx, "\n");
	for(l := lines; l != nil; l = tl l) {
		ln := hd l;
		(nil, toks) := sys->tokenize(ln, " \t");
		if(toks == nil)
			continue;
		addr := hd toks;
		hasclaw := 0;
		for(t := tl toks; t != nil && tl t != nil; t = tl tl t) {
			if(hd t == "resource" && hd tl t == "claw") {
				hasclaw = 1;
				break;
			}
		}
		if(hasclaw)
			return addr;
	}
	return "";
}

read_all(path: string): (string, string)
{
	fd := open(path, OREAD);
	if(fd == nil)
		return ("", sprint("%r"));
	buf := array[8192] of byte;
	out := "";
	while((n := read(fd, buf, len buf)) > 0)
		out += string buf[:n];
	return (out, nil);
}

write_full(path, s: string): int
{
	fd := open(path, OWRITE);
	if(fd == nil)
		return -1;
	b := array of byte s;
	if(write(fd, b, len b) != len b)
		return -1;
	return 0;
}

firstline(s: string): string
{
	for(i := 0; i < len s; i++)
		if(s[i] == '\n')
			return s[:i];
	return s;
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
