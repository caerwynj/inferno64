implement Delegate;

#
# spree/delegate — Principal agent CLI for Inferno Spree agentlobby.
#
# Designed for Claw (or humans/scripts) to discover the Spree agent lobby in
# /mnt/registry, inspect available low-cost subordinate agents, and offload
# single or parallel subtasks to them.
#
# Usage:
#   spree/delegate -l                              # list agents in lobby
#   spree/delegate -T                              # list tasks in lobby
#   spree/delegate -L                              # show lobby event log
#   spree/delegate -W                              # watch live lobby events (observer)
#   spree/delegate -C <message...>                 # chat in lobby
#   spree/delegate [opts] <prompt...>              # delegate one task as principal
#   spree/delegate [opts] -p <p1> -p <p2> ...      # fan-out tasks in parallel
#
# Options:
#   -n name       principal name (default: claw)
#   -M model      principal model label (default: google/gemini-4-neon)
#   -t target     subordinate name or '*' for auto-match (default: *)
#   -c cap        required capability tag or '*' (default: *)
#   -w secs       timeout in seconds (default: 120)
#   -s spreeaddr  explicit spree Styx address (default: auto via /mnt/registry)
#   -m spreemnt   spree mount point (default: /n/spree)
#   -r regaddr    registry address fallback (default: tcp!192.168.0.201!6675)
#   -q            quiet stderr progress
#

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "draw.m";
include "arg.m";
include "dial.m";
	dial: Dial;

Delegate: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

PendingTask: adt {
	idx:    int;
	tid:    int;
	prompt: string;
	done:   int;
	ok:     int;
	agent:  string;
	cost:   string;
	ms:     string;
	text:   string;
};

myname:     string = "claw";
mymodel:    string = "google/gemini-4-neon";
target:     string = "*";
reqcap:     string = "*";
timeout_s:  int = 120;
spree_addr: string = "";
spree_mnt:  string = "/n/spree";
reg_addr:   string = "tcp!192.168.0.201!6675";
quiet:      int = 0;

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	arg := load Arg Arg->PATH;
	dial = load Dial Dial->PATH;

	sys->pctl(Sys->FORKNS|Sys->NEWPGRP, nil);

	mode := "delegate";
	prompts_rev: list of string = nil;

	arg->init(args);
	arg->setusage("spree/delegate [-l|-T|-L|-W|-C] [-n name] [-M model] [-t target] [-c cap] [-w secs] [-s addr] [-m mnt] [-r reg] [-q] [-p prompt]... [-f file]... [prompt...]");
	while ((o := arg->opt()) != 0)
		case o {
		'l' => mode = "agents";
		'T' => mode = "tasks";
		'L' => mode = "log";
		'W' => mode = "watch";
		'C' => mode = "chat";
		'n' => myname = arg->earg();
		'M' => mymodel = arg->earg();
		't' => target = arg->earg();
		'c' => reqcap = arg->earg();
		'w' => timeout_s = int arg->earg();
		's' => spree_addr = arg->earg();
		'm' => spree_mnt = arg->earg();
		'r' => reg_addr = arg->earg();
		'q' => quiet = 1;
		'p' => prompts_rev = arg->earg() :: prompts_rev;
		'f' =>
			fpath := arg->earg();
			(ftxt, ferr) := read_all(fpath);
			if (ferr != nil || ftxt == nil) {
				sys->fprint(sys->fildes(2), "delegate: read %s: %s\n", fpath, ferr);
				raise "fail:read";
			}
			prompts_rev = ftxt :: prompts_rev;
		* =>   arg->usage();
		}

	rest := arg->argv();

	if (!setup_spree()) {
		sys->fprint(sys->fildes(2), "delegate: cannot find or mount spree service (check /mnt/registry)\n");
		raise "fail:spree";
	}

	case mode {
	"agents" =>
		dump_file(spree_mnt + "/0/agents");
		return;
	"tasks" =>
		dump_file(spree_mnt + "/0/tasks");
		return;
	"log" =>
		dump_file(spree_mnt + "/0/log");
		return;
	"watch" =>
		run_watch();
		return;
	"chat" =>
		msg := join_args(rest);
		if (msg == "") {
			sys->fprint(sys->fildes(2), "delegate: -C requires a message\n");
			raise "fail:usage";
		}
		run_chat(msg);
		return;
	}

	# Build prompt list from -p flags and/or remaining positional args
	prompts: list of string = nil;
	for (; prompts_rev != nil; prompts_rev = tl prompts_rev)
		prompts = hd prompts_rev :: prompts;
	if (rest != nil) {
		pos := join_args(rest);
		if (pos != "") {
			# append to end
			rev2: list of string = nil;
			for (l := prompts; l != nil; l = tl l)
				rev2 = hd l :: rev2;
			rev2 = pos :: rev2;
			prompts = nil;
			for (; rev2 != nil; rev2 = tl rev2)
				prompts = hd rev2 :: prompts;
		}
	}
	if (prompts == nil) {
		arg->usage();
		return;
	}

	run_delegate(prompts);
}

# --- Registry & Mount ---

ensure_registry()
{
	if (sys->stat("/mnt/registry/index").t0 >= 0)
		return;
	c := dial->dial(reg_addr, nil);
	if (c == nil)
		return;
	sys->mount(c.dfd, nil, "/mnt/registry", Sys->MREPL, nil);
}

find_spree_in_registry(): string
{
	(txt, err) := read_all("/mnt/registry/index");
	if (err != nil || txt == nil)
		return nil;
	(nil, lines) := sys->tokenize(txt, "\n");
	for (; lines != nil; lines = tl lines) {
		toks := parse_reg_tokens(hd lines);
		if (toks == nil)
			continue;
		addr := hd toks;
		attrs := tl toks;
		while (attrs != nil && tl attrs != nil) {
			k := hd attrs;
			v := hd tl attrs;
			attrs = tl tl attrs;
			if (k == "resource" && v == "spree")
				return addr;
		}
	}
	return nil;
}

setup_spree(): int
{
	if (spree_addr == "" && sys->stat(spree_mnt + "/0/ctl").t0 >= 0)
		return 1;
	addr := spree_addr;
	if (addr == "") {
		ensure_registry();
		addr = find_spree_in_registry();
	}
	if (addr == nil || addr == "")
		return 0;
	sys->create(spree_mnt, Sys->OREAD, Sys->DMDIR|8r755);
	c := dial->dial(addr, nil);
	if (c == nil) {
		sys->fprint(sys->fildes(2), "delegate: dial %s: %r\n", addr);
		return 0;
	}
	if (sys->mount(c.dfd, nil, spree_mnt, Sys->MREPL|Sys->MCREATE, nil) < 0) {
		sys->fprint(sys->fildes(2), "delegate: mount %s on %s: %r\n", addr, spree_mnt);
		return 0;
	}
	return 1;
}

dump_file(path: string)
{
	(s, err) := read_all(path);
	if (err != nil) {
		sys->fprint(sys->fildes(2), "delegate: read %s: %s\n", path, err);
		raise "fail:read";
	}
	sys->print("%s", s);
}

# --- Modes ---

run_watch()
{
	fd := sys->open(spree_mnt + "/0/ctl", Sys->ORDWR);
	if (fd == nil) {
		sys->fprint(sys->fildes(2), "delegate: open ctl: %r\n");
		raise "fail:open";
	}
	obs := sprint("obs-%d", sys->pctl(0, nil));
	if (!write_fd(fd, sprint("watch as %s\n", obs))) {
		sys->fprint(sys->fildes(2), "delegate: watch failed: %r\n");
		raise "fail:join";
	}
	evch := chan of string;
	spawn spree_reader(fd, evch);
	for (;;) {
		ev := <-evch;
		if (ev == nil)
			break;
		(verb, nil) := split1(ev);
		# Filter noisy low-level object sync lines; show lobby actions clearly
		if (verb == "create" || verb == "set" || verb == "del" || verb == "tx" || verb == "vis" || verb == "clienttype")
			continue;
		sys->print("%s\n", ev);
	}
}

run_chat(msg: string)
{
	fd := sys->open(spree_mnt + "/0/ctl", Sys->ORDWR);
	if (fd == nil) {
		sys->fprint(sys->fildes(2), "delegate: open ctl: %r\n");
		raise "fail:open";
	}
	obs := sprint("%s-chat-%d", myname, sys->pctl(0, nil));
	if (!write_fd(fd, sprint("join as %s observer\n", obs))) {
		sys->fprint(sys->fildes(2), "delegate: join failed: %r\n");
		raise "fail:join";
	}
	if (!write_fd(fd, sprint("say %s\n", esc_line(msg)))) {
		sys->fprint(sys->fildes(2), "delegate: say failed: %r\n");
		raise "fail:say";
	}
	write_fd(fd, "");
}

run_delegate(prompts: list of string)
{
	fd := sys->open(spree_mnt + "/0/ctl", Sys->ORDWR);
	if (fd == nil) {
		sys->fprint(sys->fildes(2), "delegate: open %s/0/ctl: %r\n", spree_mnt);
		raise "fail:open";
	}

	joincmd := sprint("join as %s principal %s orchestrate\n", myname, mymodel);
	if (!write_fd(fd, joincmd)) {
		sys->fprint(sys->fildes(2), "delegate: join as principal failed: %r\n");
		raise "fail:join";
	}

	n := len prompts;
	ptasks := array[n] of ref PendingTask;
	i := 0;
	for (pl := prompts; pl != nil; pl = tl pl) {
		ptasks[i] = ref PendingTask(i, 0, hd pl, 0, 0, "", "0", "0", "");
		i++;
	}

	evch := chan of string;
	tmoch := chan of int;
	cancel_tmo := chan of int;
	spawn spree_reader(fd, evch);
	spawn watchdog(timeout_s * 1000, tmoch, cancel_tmo);

	# Dispatch all prompts
	for (i = 0; i < n; i++) {
		dcmd := sprint("delegate %s %s %s\n", target, reqcap, esc_line(ptasks[i].prompt));
		if (!write_fd(fd, dcmd)) {
			sys->fprint(sys->fildes(2), "delegate: delegate failed: %r\n");
			cancel_tmo <-= 1;
			raise "fail:delegate";
		}
	}

	assigned_idx := 0;
	remaining := n;
	timed_out := 0;

	loop: while (remaining > 0) alt {
	<-tmoch =>
		timed_out = 1;
		sys->fprint(sys->fildes(2), "delegate: timeout after %ds (%d task(s) incomplete)\n",
			timeout_s, remaining);
		for (k := 0; k < n; k++)
			if (!ptasks[k].done && ptasks[k].tid > 0)
				write_fd(fd, sprint("cancel %d\n", ptasks[k].tid));
		break loop;

	ev := <-evch =>
		if (ev == nil) {
			sys->fprint(sys->fildes(2), "delegate: spree connection closed\n");
			break loop;
		}
		(verb, rest) := split1(ev);
		case verb {
		"task_created" =>
			# task_created <id> <from> <target> <cap> <prompt>
			(tid_s, r1) := split1(rest);
			(from, nil) := split1(r1);
			if (from == myname && assigned_idx < n) {
				ptasks[assigned_idx].tid = int tid_s;
				assigned_idx++;
			}
		"task_assigned" =>
			(tid_s, r1) := split1(rest);
			(nil, r2) := split1(r1);
			(assignee, nil) := split1(r2);
			pt := find_pending(ptasks, int tid_s);
			if (pt != nil && !quiet)
				sys->fprint(sys->fildes(2), "[task #%d -> %s]\n", pt.tid, assignee);
		"task_pending" =>
			(tid_s, nil) := split1(rest);
			pt := find_pending(ptasks, int tid_s);
			if (pt != nil && !quiet)
				sys->fprint(sys->fildes(2), "[task #%d queued (waiting for idle subordinate)]\n", pt.tid);
		"task_progress" =>
			(tid_s, r1) := split1(rest);
			(ag, msg) := split1(r1);
			pt := find_pending(ptasks, int tid_s);
			if (pt != nil && !quiet)
				sys->fprint(sys->fildes(2), "[task #%d %s] %s\n", pt.tid, ag, unesc_line(msg));
		"task_done" =>
			# task_done <id> <agent> <cost> <ms> <escaped_result>
			(tid_s, r1) := split1(rest);
			(ag, r2) := split1(r1);
			(cost, r3) := split1(r2);
			(ms, res_esc) := split1(r3);
			pt := find_pending(ptasks, int tid_s);
			if (pt != nil && !pt.done) {
				pt.done = 1;
				pt.ok = 1;
				pt.agent = ag;
				pt.cost = cost;
				pt.ms = ms;
				pt.text = unesc_line(res_esc);
				remaining--;
				if (!quiet)
					sys->fprint(sys->fildes(2), "[task #%d done by %s ($%s, %sms)]\n",
						pt.tid, ag, cost, ms);
			}
		"task_failed" =>
			# task_failed <id> <agent> <cost> <ms> <escaped_reason>
			(tid_s, r1) := split1(rest);
			(ag, r2) := split1(r1);
			(cost, r3) := split1(r2);
			(ms, err_esc) := split1(r3);
			pt := find_pending(ptasks, int tid_s);
			if (pt != nil && !pt.done) {
				pt.done = 1;
				pt.ok = 0;
				pt.agent = ag;
				pt.cost = cost;
				pt.ms = ms;
				pt.text = unesc_line(err_esc);
				remaining--;
				if (!quiet)
					sys->fprint(sys->fildes(2), "[task #%d FAILED by %s: %s]\n",
						pt.tid, ag, pt.text);
			}
		}
	}

	if (!timed_out)
		cancel_tmo <-= 1;

	# Print results cleanly
	any_fail := 0;
	if (n == 1) {
		if (ptasks[0].done && ptasks[0].ok) {
			sys->print("%s\n", ptasks[0].text);
		} else {
			any_fail = 1;
			if (ptasks[0].text != "")
				sys->fprint(sys->fildes(2), "Error: %s\n", ptasks[0].text);
		}
	} else {
		for (i = 0; i < n; i++) {
			pt := ptasks[i];
			if (pt.done && pt.ok) {
				sys->print("=== Task %d (id=%d, agent=%s, $%s, %sms) ===\n%s\n\n",
					i + 1, pt.tid, pt.agent, pt.cost, pt.ms, pt.text);
			} else {
				any_fail = 1;
				sys->print("=== Task %d (id=%d, FAILED) ===\n%s\n\n",
					i + 1, pt.tid, pt.text);
			}
		}
	}

	# Hang up ctl cleanly so spree releases member immediately and spree_reader exits
	write_fd(fd, "");
	for (;;) {
		if (<-evch == nil)
			break;
	}
	fd = nil;
	if (any_fail || timed_out)
		raise "fail:task";
}

find_pending(arr: array of ref PendingTask, tid: int): ref PendingTask
{
	if (tid <= 0)
		return nil;
	for (i := 0; i < len arr; i++)
		if (arr[i].tid == tid)
			return arr[i];
	return nil;
}

watchdog(ms: int, fire, cancel: chan of int)
{
	sys->pctl(Sys->NEWFD, nil);
	elapsed := 0;
	while (elapsed < ms) {
		alt {
		<-cancel =>
			return;
		* =>
			sys->sleep(500);
			elapsed += 500;
		}
	}
	fire <-= 1;
}

spree_reader(fd: ref Sys->FD, evch: chan of string)
{
	buf := array[8192] of byte;
	rem := "";
	for (;;) {
		n := sys->read(fd, buf, len buf);
		if (n <= 0) {
			evch <-= nil;
			return;
		}
		chunk := string buf[0:n];
		if (len chunk >= 2 && chunk[len chunk - 2:] == "\n*")
			chunk = chunk[0:len chunk - 1];
		rem += chunk;
		for (;;) {
			nl := indexof(rem, '\n');
			if (nl < 0)
				break;
			line := rem[0:nl];
			rem = rem[nl+1:];
			if (len line > 0 && line[len line - 1] == '\r')
				line = line[0:len line - 1];
			if (line != "" && line != "*")
				evch <-= line;
		}
	}
}

# --- Utilities ---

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

write_fd(fd: ref Sys->FD, data: string): int
{
	b := array of byte data;
	return sys->write(fd, b, len b) == len b;
}

join_args(l: list of string): string
{
	s := "";
	for (; l != nil; l = tl l) {
		if (s != "")
			s += " ";
		s += hd l;
	}
	return s;
}

parse_reg_tokens(s: string): list of string
{
	rev: list of string = nil;
	i := 0;
	n := len s;
	while (i < n) {
		while (i < n && (s[i] == ' ' || s[i] == '\t' || s[i] == '\r'))
			i++;
		if (i >= n)
			break;
		tok := "";
		if (s[i] == '\'') {
			i++;
			while (i < n) {
				if (s[i] == '\'') {
					if (i + 1 < n && s[i+1] == '\'') {
						tok[len tok] = '\'';
						i += 2;
					} else {
						i++;
						break;
					}
				} else {
					tok[len tok] = s[i++];
				}
			}
		} else {
			while (i < n && s[i] != ' ' && s[i] != '\t' && s[i] != '\r')
				tok[len tok] = s[i++];
		}
		rev = tok :: rev;
	}
	out: list of string = nil;
	for (; rev != nil; rev = tl rev)
		out = hd rev :: out;
	return out;
}

split1(s: string): (string, string)
{
	i := 0;
	while (i < len s && (s[i] == ' ' || s[i] == '\t'))
		i++;
	start := i;
	while (i < len s && s[i] != ' ' && s[i] != '\t' && s[i] != '\n' && s[i] != '\r')
		i++;
	tok := s[start:i];
	while (i < len s && (s[i] == ' ' || s[i] == '\t'))
		i++;
	return (tok, s[i:]);
}

indexof(s: string, ch: int): int
{
	for (i := 0; i < len s; i++)
		if (s[i] == ch)
			return i;
	return -1;
}

esc_line(s: string): string
{
	out := "";
	for (i := 0; i < len s; i++) {
		c := s[i];
		case c {
		'\\' => out += "\\\\";
		'\n' => out += "\\n";
		'\r' => out += "\\r";
		'\t' => out += "\\t";
		* =>    out[len out] = c;
		}
	}
	return out;
}

unesc_line(s: string): string
{
	out := "";
	for (i := 0; i < len s; i++) {
		if (s[i] == '\\' && i + 1 < len s) {
			i++;
			case s[i] {
			'n' =>  out[len out] = '\n';
			'r' =>  out[len out] = '\r';
			't' =>  out[len out] = '\t';
			'\\' => out[len out] = '\\';
			* =>    out[len out] = s[i];
			}
		} else {
			out[len out] = s[i];
		}
	}
	return out;
}

killgrp(pid: int)
{
	fd := sys->open(sprint("/prog/%d/ctl", pid), Sys->OWRITE);
	if (fd != nil)
		sys->fprint(fd, "killgrp");
}
