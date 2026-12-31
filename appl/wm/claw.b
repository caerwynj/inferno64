implement WmClaw;

#
# wm/claw — Inferno tkclient GUI for clawfs(4).
#
# Connects over Styx/9P to the long-running `clawfs` daemon (at /n/claw or
# auto-discovered via `resource claw` in /mnt/registry), allocates a private
# request slot /n/claw/req/<N>, tails live events from /n/claw/stream, shows
# real-time status & FreeHand meter telemetry, and lets you chat, search FTS5
# memory, and manage scheduled background jobs from any host running wm/wm.
#
# Usage:
#   wm/claw [-a addr] [-m mntpt] [-r regaddr]
#

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "draw.m";
	draw: Draw;
include "tk.m";
	tk: Tk;
include "tkclient.m";
	tkclient: Tkclient;
include "dial.m";
	dial: Dial;
include "string.m";
	str: String;
include "arg.m";

WmClaw: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

REG_DEF: con "tcp!192.168.0.201!6675";

clawmnt := "/n/claw";
clawaddr := "";
regaddr := REG_DEF;
reqid := "";
showstream := 1;
busy := 0;

tkcfg := array[] of {
	"frame .bar -bd 1 -relief raised -bg #e8ecee",
	"button .bar.status -text Status -command {send cmd status}",
	"button .bar.jobs -text Jobs -command {send cmd jobs}",
	"button .bar.mem -text Memory -command {send cmd mem}",
	"checkbutton .bar.stream -text Stream -variable showstream -command {send cmd stream}",
	".bar.stream select",
	"button .bar.reset -text Reset -command {send cmd reset}",
	"button .bar.clear -text Clear -command {send cmd clear}",
	"label .bar.st -text {Connecting...} -bg #e8ecee -fg #224466",
	"pack .bar.status .bar.jobs .bar.mem .bar.stream .bar.reset .bar.clear -side left -padx 2 -pady 2",
	"pack .bar.st -side right -padx 6",

	"frame .mbar -bg #f4f6f7 -bd 1 -relief sunken",
	"label .mbar.meter -text {[connecting to clawfs...]} -anchor w -bg #f4f6f7 -fg #445566",
	"pack .mbar.meter -side left -fill x -expand 1 -padx 4 -pady 1",

	"frame .body",
	"scrollbar .body.sb -command {.body.txt yview}",
	"text .body.txt -width 640 -height 400 -wrap word -bg #ffffff -fg #111111 -yscrollcommand {.body.sb set}",
	".body.txt tag configure user -fg #0044aa",
	".body.txt tag configure claw -fg #005533",
	".body.txt tag configure tool -fg #666677",
	".body.txt tag configure meta -fg #006677",
	".body.txt tag configure err -fg #aa1111",
	".body.txt tag configure job -fg #662288",
	"pack .body.sb -side left -fill y",
	"pack .body.txt -side left -fill both -expand 1",

	"frame .in -bd 1 -relief sunken -bg #eef2f4",
	"label .in.p -text {>} -bg #eef2f4 -fg #0044aa",
	"entry .in.e -bg #ffffff -fg #111111",
	"button .in.send -text Send -command {send cmd send}",
	"pack .in.p -side left -padx 4",
	"pack .in.e -side left -fill x -expand 1 -padx 2 -pady 3",
	"pack .in.send -side right -padx 4 -pady 2",

	"pack .Wm_t -fill x",
	"pack .bar -fill x",
	"pack .mbar -fill x",
	"pack .body -fill both -expand 1",
	"pack .in -fill x",
	"pack propagate . 0",

	"bind .in.e {<Key-\n>} {send cmd send}",
	"focus .in.e",
};

nomod(p: string)
{
	sys->fprint(sys->fildes(2), "wm/claw: cannot load %s: %r\n", p);
	raise "fail:load";
}

init(ctxt: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	tk = load Tk Tk->PATH;
	if(tk == nil) nomod(Tk->PATH);
	tkclient = load Tkclient Tkclient->PATH;
	if(tkclient == nil) nomod(Tkclient->PATH);
	dial = load Dial Dial->PATH;
	if(dial == nil) nomod(Dial->PATH);
	str = load String String->PATH;
	if(str == nil) nomod(String->PATH);
	arg := load Arg Arg->PATH;
	if(arg == nil) nomod(Arg->PATH);

	sys->pctl(Sys->NEWPGRP, nil);
	tkclient->init();

	arg->init(args);
	arg->setusage("wm/claw [-a addr] [-m mntpt] [-r regaddr]");
	while((o := arg->opt()) != 0)
		case o {
		'a' => clawaddr = arg->earg();
		'm' => clawmnt = arg->earg();
		'r' => regaddr = arg->earg();
		* =>   arg->usage();
		}
	if(arg->argv() != nil)
		arg->usage();

	if(ctxt == nil)
		ctxt = tkclient->makedrawcontext();
	if(ctxt == nil) {
		sys->fprint(sys->fildes(2), "wm/claw: no Draw->Context (run inside wm/wm)\n");
		raise "fail:no draw context";
	}

	title := "Claw";
	(top, wmchan) := tkclient->toplevel(ctxt, "", title, Tkclient->Appl);
	if(top == nil) {
		sys->fprint(sys->fildes(2), "wm/claw: could not create window\n");
		raise "fail:window";
	}

	cmdch := chan of string;
	tk->namechan(top, cmdch, "cmd");

	for(i := 0; i < len tkcfg; i++)
		tk->cmd(top, tkcfg[i]);
	if((terr := tk->cmd(top, "variable lasterror")) != nil) {
		sys->fprint(sys->fildes(2), "wm/claw: tk error: %s\n", terr);
		raise "fail:tk";
	}

	tkclient->onscreen(top, nil);
	tkclient->startinput(top, "kbd" :: "ptr" :: nil);

	# Connect to clawfs
	(ok, conninfo) := connect_clawfs();
	if(!ok) {
		append_text(top, "Could not connect to clawfs: " + conninfo + "\n", "err");
		append_text(top, "Ensure clawfs is registered in " + regaddr + " or pass -a tcp!host!6673.\n", "meta");
		set_status(top, "Disconnected", "#aa1111");
	} else {
		tkclient->settitle(top, "Claw (" + conninfo + ")");
		(rid, rerr) := read_all(clawmnt + "/clone");
		if(rerr != nil || rid == nil) {
			append_text(top, "Failed to clone request slot: " + rerr + "\n", "err");
			set_status(top, "Clone Error", "#aa1111");
		} else {
			reqid = trimws(rid);
			append_text(top, sprint("Connected to clawfs at %s (%s), slot req/%s\n", clawmnt, conninfo, reqid), "meta");
			append_text(top, "Type a prompt or /status /jobs /job add|run|remove /memory <q> /reset /model <id>\n\n", "meta");
			refresh_bar(top);
		}
	}
	tk->cmd(top, "update");

	streamch := chan[16] of string;
	replych := chan[4] of (string, string);
	pollch := chan[4] of (string, string);

	if(reqid != "") {
		spawn stream_reader(clawmnt + "/stream", streamch);
		spawn status_poller(clawmnt, pollch);
	}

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
			killgrp(sys->pctl(0, nil));
			return;
		}
		tkclient->wmctl(top, w);

	ev := <-streamch =>
		if(showstream && ev != nil && len ev > 0) {
			append_stream_lines(top, ev);
			tk->cmd(top, "update");
		}

	(st, mt) := <-pollch =>
		if(st != nil) {
			fg := "#006633";
			if(st != "Idle")
				fg = "#bb6600";
			if(len st >= 5 && st[:5] == "Error")
				fg = "#aa1111";
			set_status(top, st, fg);
		}
		if(mt != nil)
			tk->cmd(top, ".mbar.meter configure -text " + tk->quote(mt));
		tk->cmd(top, "update");

	(reply, rerr) := <-replych =>
		busy = 0;
		tk->cmd(top, ".in.send configure -state normal");
		if(rerr != nil)
			append_text(top, "Error: " + rerr + "\n\n", "err");
		else if(!showstream)
			append_text(top, "Claw: " + reply + "\n\n", "claw");
		refresh_bar(top);
		tk->cmd(top, "focus .in.e; update");

	c := <-cmdch =>
		case c {
		"stream" =>
			showstream = int tk->cmd(top, "variable showstream");
		"clear" =>
			tk->cmd(top, ".body.txt delete 1.0 end; update");
		"status" =>
			if(reqid != "") {
				(s, err) := read_all(clawmnt + "/ctl");
				if(err != nil) append_text(top, "Status error: " + err + "\n", "err");
				else append_text(top, "--- clawfs status ---\n" + s + "\n", "meta");
				tk->cmd(top, "update");
			}
		"jobs" =>
			if(reqid != "") {
				show_jobs(top);
				tk->cmd(top, "update");
			}
		"mem" =>
			if(reqid != "") {
				q := trimws(tk->cmd(top, ".in.e get"));
				if(q == "") {
					append_text(top, "Enter a search query in the input box and click Memory (or type /memory <query>).\n", "meta");
				} else {
					tk->cmd(top, ".in.e delete 0 end");
					show_memory(top, q);
				}
				tk->cmd(top, "update");
			}
		"reset" =>
			if(reqid != "") {
				write_full(clawmnt + "/ctl", "reset");
				append_text(top, "[context reset]\n", "meta");
				refresh_bar(top);
				tk->cmd(top, "update");
			}
		"send" =>
			line := trimws(tk->cmd(top, ".in.e get"));
			if(line == "")
				break;
			tk->cmd(top, ".in.e delete 0 end");
			handle_input(top, line, replych);
			tk->cmd(top, "update");
		}
	}
}

# --- Input & Command Dispatch -------------------------------------------

handle_input(top: ref Tk->Toplevel, line: string, replych: chan of (string, string))
{
	if(reqid == "") {
		append_text(top, "Not connected to clawfs.\n", "err");
		return;
	}

	if(line[0] == '/') {
		rest := line[1:];
		sp := 0;
		while(sp < len rest && rest[sp] != ' ' && rest[sp] != '\t')
			sp++;
		cmd := rest[:sp];
		cargs := "";
		if(sp < len rest)
			cargs = trimws(rest[sp+1:]);
		case cmd {
		"clear" =>
			tk->cmd(top, ".body.txt delete 1.0 end");
			return;
		"status" =>
			(s, nil) := read_all(clawmnt + "/ctl");
			append_text(top, "--- clawfs status ---\n" + s + "\n", "meta");
			return;
		"meter" =>
			(m, nil) := read_all(clawmnt + "/meter");
			append_text(top, m + "\n", "meta");
			return;
		"jobs" =>
			show_jobs(top);
			return;
		"job" =>
			handle_job_cmd(top, cargs);
			return;
		"memory" =>
			show_memory(top, cargs);
			return;
		"reset" =>
			write_full(clawmnt + "/ctl", "reset");
			append_text(top, "[context reset]\n", "meta");
			refresh_bar(top);
			return;
		"model" =>
			if(cargs != "") {
				write_full(clawmnt + "/ctl", "model " + cargs);
				append_text(top, sprint("[model -> %s]\n", cargs), "meta");
				refresh_bar(top);
			}
			return;
		}
	}

	if(busy) {
		append_text(top, "Still waiting for previous reply...\n", "meta");
		return;
	}

	if(!showstream)
		append_text(top, "You > " + line + "\n", "user");
	busy = 1;
	tk->cmd(top, ".in.send configure -state disabled");
	set_status(top, "Thinking...", "#bb6600");
	spawn ask_worker(sprint("%s/req/%s", clawmnt, reqid), line, replych);
}

ask_worker(rdir, prompt: string, replych: chan of (string, string))
{
	werr := write_full(rdir + "/prompt", prompt);
	if(werr != nil) {
		replych <-= (nil, werr);
		return;
	}
	(reply, rerr) := read_all(rdir + "/reply");
	replych <-= (reply, rerr);
}

stream_reader(path: string, ch: chan of string)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return;
	buf := array[4096] of byte;
	for(;;) {
		n := sys->read(fd, buf, len buf);
		if(n <= 0)
			break;
		ch <-= string buf[0:n];
	}
}

status_poller(mnt: string, ch: chan of (string, string))
{
	for(;;) {
		sys->sleep(1500);
		(st, nil) := read_all(mnt + "/status");
		(mt, nil) := read_all(mnt + "/meter");
		if(st != nil) st = trimws(st);
		if(mt != nil) mt = trimws(mt);
		alt {
		ch <-= (st, mt) => ;
		* => ;
		}
	}
}

# --- UI Helpers ---------------------------------------------------------

set_status(top: ref Tk->Toplevel, s, fg: string)
{
	if(len s > 44)
		s = s[:41] + "...";
	tk->cmd(top, sprint(".bar.st configure -text %s -fg %s", tk->quote(s), fg));
}

refresh_bar(top: ref Tk->Toplevel)
{
	(st, nil) := read_all(clawmnt + "/status");
	(mt, nil) := read_all(clawmnt + "/meter");
	if(st != nil) {
		st = trimws(st);
		fg := "#006633";
		if(st != "Idle") fg = "#bb6600";
		set_status(top, st, fg);
	}
	if(mt != nil)
		tk->cmd(top, ".mbar.meter configure -text " + tk->quote(trimws(mt)));
}

append_text(top: ref Tk->Toplevel, s, tag: string)
{
	if(s == nil || len s == 0)
		return;
	if(tag != nil && tag != "")
		tk->cmd(top, sprint(".body.txt insert end %s %s", tk->quote(s), tag));
	else
		tk->cmd(top, sprint(".body.txt insert end %s", tk->quote(s)));
	tk->cmd(top, ".body.txt see end");
}

append_stream_lines(top: ref Tk->Toplevel, chunk: string)
{
	(nil, lines) := sys->tokenize(chunk, "\n");
	for(; lines != nil; lines = tl lines) {
		ln := hd lines;
		tag := "";
		if(str->contains(ln, "] > "))
			tag = "user";
		else if(str->contains(ln, "] < "))
			tag = "claw";
		else if(str->contains(ln, "[shell]"))
			tag = "tool";
		else if(str->contains(ln, "ERROR:"))
			tag = "err";
		else if(len ln >= 5 && ln[:5] == "[job/")
			tag = "job";
		else if(str->contains(ln, "[turn=") || str->contains(ln, "[clawfs]"))
			tag = "meta";
		append_text(top, ln + "\n", tag);
	}
}

show_jobs(top: ref Tk->Toplevel)
{
	jdir := clawmnt + "/jobs";
	fd := sys->open(jdir, Sys->OREAD);
	if(fd == nil) {
		append_text(top, sprint("Cannot open %s: %r\n", jdir), "err");
		return;
	}
	found := 0;
	for(;;) {
		(n, a) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < len a; i++) {
			nm := a[i].name;
			if(nm == "clone")
				continue;
			found = 1;
			(ctl, nil) := read_all(jdir + "/" + nm + "/ctl");
			(pr, nil) := read_all(jdir + "/" + nm + "/prompt");
			append_text(top, sprint("--- job %s ---\n%sprompt: %s\n", nm, ctl, trimws(pr)), "job");
		}
	}
	if(!found)
		append_text(top, "(no scheduled jobs)\n", "meta");
}

handle_job_cmd(top: ref Tk->Toplevel, args: string)
{
	(nt, toks) := sys->tokenize(args, " \t");
	if(nt < 1) {
		show_jobs(top);
		return;
	}
	jdir := clawmnt + "/jobs";
	case hd toks {
	"list" =>
		show_jobs(top);
	"add" =>
		if(nt < 4) {
			append_text(top, "usage: /job add <secs> <name> <prompt...>\n", "meta");
			return;
		}
		iv := hd tl toks;
		jname := hd tl tl toks;
		(_, tail) := str->splitstrl(args, jname);
		jprompt := "";
		if(tail != nil && len tail > len jname)
			jprompt = trimws(tail[len jname:]);
		(jid, cerr) := read_all(jdir + "/clone");
		if(cerr != nil || jid == nil) {
			append_text(top, "Job clone error: " + cerr + "\n", "err");
			return;
		}
		jid = trimws(jid);
		write_full(jdir + "/" + jid + "/prompt", jprompt);
		write_full(jdir + "/" + jid + "/ctl", sprint("name %s\nevery %s\nenable\n", jname, iv));
		append_text(top, sprint("Created job %s (%s, every %ss)\n", jid, jname, iv), "job");
	"run" or "enable" or "disable" or "remove" or "delete" =>
		if(nt < 2) {
			append_text(top, sprint("usage: /job %s <id>\n", hd toks), "meta");
			return;
		}
		err := write_full(jdir + "/" + hd tl toks + "/ctl", hd toks);
		if(err != nil) append_text(top, "Error: " + err + "\n", "err");
		else append_text(top, sprint("job %s: %s ok\n", hd tl toks, hd toks), "job");
	"output" =>
		if(nt < 2) {
			append_text(top, "usage: /job output <id>\n", "meta");
			return;
		}
		(out, err) := read_all(jdir + "/" + hd tl toks + "/output");
		if(err != nil) append_text(top, "Error: " + err + "\n", "err");
		else append_text(top, sprint("--- job %s output ---\n%s\n", hd tl toks, out), "job");
	* =>
		append_text(top, "usage: /job [list | add <secs> <name> <prompt> | run|enable|disable|remove|output <id>]\n", "meta");
	}
}

show_memory(top: ref Tk->Toplevel, q: string)
{
	if(q == "") {
		append_text(top, "usage: /memory <fts5 query>\n", "meta");
		return;
	}
	werr := write_full(clawmnt + "/memory", q);
	if(werr != nil) {
		append_text(top, "Memory query error: " + werr + "\n", "err");
		return;
	}
	(res, err) := read_all(clawmnt + "/memory");
	if(err != nil) {
		append_text(top, "Memory read error: " + err + "\n", "err");
		return;
	}
	append_text(top, sprint("--- memory: %s ---\n", q), "meta");
	if(res == nil || res == "")
		append_text(top, "(no matches)\n", "meta");
	else
		append_text(top, res + "\n", "claw");
}

# --- Registry & 9P Helpers ----------------------------------------------

ensuredir(p: string)
{
	if(sys->stat(p).t0 >= 0)
		return;
	sys->create(p, Sys->OREAD, Sys->DMDIR | 8r755);
}

mounttcp(addr, mntpt: string): int
{
	ensuredir(mntpt);
	c := dial->dial(addr, nil);
	if(c == nil)
		return 0;
	return sys->mount(c.dfd, nil, mntpt, Sys->MREPL | Sys->MCREATE, "") >= 0;
}

find_clawfs_in_registry(): string
{
	if(sys->stat("/mnt/registry/index").t0 < 0)
		mounttcp(regaddr, "/mnt/registry");
	(idx, err) := read_all("/mnt/registry/index");
	if(err != nil || idx == nil)
		return "";
	(nil, lines) := sys->tokenize(idx, "\n");
	for(; lines != nil; lines = tl lines) {
		toks := str->unquoted(hd lines);
		if(toks == nil)
			continue;
		addr := hd toks;
		toks = tl toks;
		while(toks != nil && tl toks != nil) {
			k := hd toks;
			v := hd tl toks;
			toks = tl tl toks;
			if(k == "resource" && v == "claw")
				return addr;
		}
	}
	return "";
}

connect_clawfs(): (int, string)
{
	if(clawaddr != "") {
		if(!mounttcp(clawaddr, clawmnt))
			return (0, sprint("mount %s failed: %r", clawaddr));
		if(sys->stat(clawmnt + "/clone").t0 < 0)
			return (0, "no clone file at " + clawmnt);
		return (1, clawaddr);
	}
	if(sys->stat(clawmnt + "/clone").t0 >= 0)
		return (1, clawmnt);
	addr := find_clawfs_in_registry();
	if(addr == "")
		return (0, "no resource=claw in registry");
	if(!mounttcp(addr, clawmnt))
		return (0, sprint("mount %s failed: %r", addr));
	if(sys->stat(clawmnt + "/clone").t0 < 0)
		return (0, "no clone file at " + clawmnt);
	return (1, addr);
}

trimws(s: string): string
{
	while(len s > 0 && (s[0] == ' ' || s[0] == '\t' || s[0] == '\n' || s[0] == '\r'))
		s = s[1:];
	while(len s > 0 && (s[len s - 1] == ' ' || s[len s - 1] == '\t' || s[len s - 1] == '\n' || s[len s - 1] == '\r'))
		s = s[:len s - 1];
	return s;
}

write_full(path, text: string): string
{
	fd := sys->open(path, Sys->OWRITE);
	if(fd == nil)
		return sprint("open %s: %r", path);
	buf := array of byte text;
	off := 0;
	while(off < len buf) {
		chunk := len buf - off;
		if(chunk > 4096)
			chunk = 4096;
		n := sys->write(fd, buf[off:off+chunk], chunk);
		if(n <= 0)
			return sprint("write %s: %r", path);
		off += n;
	}
	return nil;
}

read_all(path: string): (string, string)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return (nil, sprint("open %s: %r", path));
	out := "";
	chunk := array[8192] of byte;
	for(;;) {
		n := sys->read(fd, chunk, len chunk);
		if(n < 0)
			return (nil, sprint("read %s: %r", path));
		if(n == 0)
			break;
		out += string chunk[0:n];
	}
	return (out, nil);
}

killgrp(pid: int)
{
	fd := sys->open(sprint("/prog/%d/ctl", pid), Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "killgrp");
}
