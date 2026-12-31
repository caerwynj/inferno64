implement SubAgent;

#
# spree/subagent — Low-cost subordinate worker agent for Inferno Spree agentlobby.
#
# Discovers `resource spree` and `resource llm` via /mnt/registry (or explicit flags),
# joins /n/spree/0/ctl as a subordinate agent advertising its model, cost tier, and
# capabilities, and executes tasks delegated by the Principal agent (e.g. Claw).
#
# Usage:
#   spree/subagent [-n name] [-M model] [-T tier] [-c caps]
#                  [-s spreeaddr] [-m spreemnt] [-L llmaddr] [-l llmmnt]
#                  [-P provider] [-r regaddr] [-S] [-v]
#
# Examples:
#   # Local zero-cost llama.cpp subordinate (discovered via registry):
#   spree/subagent -n nemotron -P llama.cpp -c general,summarize,extract,classify
#
#   # Low-cost OpenRouter subordinate with shell capability:
#   spree/subagent -n nano-sh -P openrouter -M openai/gpt-4.1-nano -S -c general,shell,code
#

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "draw.m";
include "arg.m";
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "dial.m";
	dial: Dial;
include "string.m";
	str: String;
include "json.m";
	json: JSON;
	JValue: import json;
include "sh.m";
	sh: Sh;

SubAgent: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

TaskResult: adt {
	tid:  int;
	ok:   int;
	cost: real;
	ms:   int;
	text: string;
};

ToolCall: adt {
	id:   string;
	name: string;
	args: ref JValue;
};

MAX_TURNS:   con 6;
SHELL_TMO:   con 30;
MAX_OUT:     con 16384;

agent_name:  string = "";
model_arg:   string = "";
model_name:  string = "";
tier_arg:    string = "";
tier_name:   string = "lowcost";
caps_str:    string = "general,summarize,extract,classify,format";
spree_addr:  string = "";
spree_mnt:   string = "/n/spree";
llm_addr:    string = "";
llm_mnt:     string = "/n/llm";
llm_prov:    string = "";
reg_addr:    string = "tcp!192.168.0.201!6675";
allow_shell: int = 0;
no_think:    int = 0;
max_tokens:  int = 0;
verbose:     int = 0;

llm_conn:    string = "";
price_in:    real = 0.0;
price_out:   real = 0.0;

logf(s: string)
{
	if (verbose)
		sys->fprint(sys->fildes(2), "[%s] %s", agent_name, s);
}

init(ctxt: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	arg := load Arg Arg->PATH;
	bufio = load Bufio Bufio->PATH;
	dial = load Dial Dial->PATH;
	str = load String String->PATH;
	json = load JSON JSON->PATH;
	if (json != nil && bufio != nil)
		json->init(bufio);
	sh = load Sh Sh->PATH;

	# Fork namespace so mounting a custom llmfs/spree never disturbs caller's namespace
	sys->pctl(Sys->FORKNS|Sys->NEWPGRP, nil);

	caps_set := 0;
	arg->init(args);
	arg->setusage("spree/subagent [-n name] [-M model] [-T tier] [-c caps] [-x max_tokens] [-s spreeaddr] [-m spreemnt] [-L llmaddr] [-l llmmnt] [-P provider] [-r regaddr] [-S] [-N] [-v]");
	while ((o := arg->opt()) != 0)
		case o {
		'n' => agent_name = arg->earg();
		'M' => model_arg = arg->earg();
		'T' => tier_arg = arg->earg();
		'c' => caps_str = arg->earg(); caps_set = 1;
		'x' => max_tokens = int arg->earg();
		's' => spree_addr = arg->earg();
		'm' => spree_mnt = arg->earg();
		'L' => llm_addr = arg->earg();
		'l' => llm_mnt = arg->earg();
		'P' => llm_prov = arg->earg();
		'r' => reg_addr = arg->earg();
		'S' => allow_shell = 1;
		'N' => no_think = 1;
		'v' => verbose = 1;
		* =>   arg->usage();
		}

	if (allow_shell && !caps_set)
		caps_str += ",shell";

	ensure_registry();

	# Setup LLM filesystem mount
	if (!setup_llm()) {
		sys->fprint(sys->fildes(2), "subagent: failed to connect to llmfs\n");
		raise "fail:llm";
	}

	# Read /info to determine model name, pricing, and cost tier
	fetch_llm_info();
	if (model_arg != "")
		model_name = model_arg;
	if (model_name == "")
		model_name = "unknown";
	if (tier_arg != "")
		tier_name = tier_arg;
	else if (model_arg == "" && price_in == 0.0 && price_out == 0.0)
		tier_name = "local";
	else
		tier_name = "lowcost";

	if (agent_name == "")
		agent_name = sprint("sub-%d", sys->pctl(0, nil));

	sys->fprint(sys->fildes(2), "subagent '%s': model=%s tier=%s caps=%s shell=%d llm=%s\n",
		agent_name, model_name, tier_name, caps_str, allow_shell, llm_mnt);

	# Main reconnect loop for spree lobby
	for (;;) {
		if (!setup_spree()) {
			logf("waiting for spree service...\n");
			sys->sleep(3000);
			continue;
		}
		serve_lobby(ctxt);
		logf("disconnected from spree lobby; reconnecting in 3s...\n");
		sys->sleep(3000);
	}
}

# --- Registry & Mount Discovery ---

ensure_registry()
{
	if (sys->stat("/mnt/registry/index").t0 >= 0)
		return;
	c := dial->dial(reg_addr, nil);
	if (c == nil)
		return;
	sys->mount(c.dfd, nil, "/mnt/registry", Sys->MREPL, nil);
}

find_in_registry(resource, key, val: string): string
{
	(txt, err) := read_all("/mnt/registry/index");
	if (err != nil || txt == nil)
		return nil;
	(nil, lines) := sys->tokenize(txt, "\n");
	for (; lines != nil; lines = tl lines) {
		ln := hd lines;
		toks := parse_reg_tokens(ln);
		if (toks == nil)
			continue;
		addr := hd toks;
		attrs := tl toks;
		res_ok := 0;
		kv_ok := (key == "");
		while (attrs != nil && tl attrs != nil) {
			k := hd attrs;
			v := hd tl attrs;
			attrs = tl tl attrs;
			if (k == "resource" && v == resource)
				res_ok = 1;
			if (key != "" && k == key && v == val)
				kv_ok = 1;
		}
		if (res_ok && kv_ok)
			return addr;
	}
	return nil;
}

mount_styx(addr, mnt: string): int
{
	c := dial->dial(addr, nil);
	if (c == nil) {
		sys->fprint(sys->fildes(2), "subagent: dial %s failed: %r\n", addr);
		return 0;
	}
	if (sys->mount(c.dfd, nil, mnt, Sys->MREPL|Sys->MCREATE, nil) < 0) {
		sys->fprint(sys->fildes(2), "subagent: mount %s on %s failed: %r\n", addr, mnt);
		return 0;
	}
	return 1;
}

setup_llm(): int
{
	if (llm_addr != "") {
		if (llm_mnt == "/n/llm")
			llm_mnt = "/n/llm_sub";
		sys->create(llm_mnt, Sys->OREAD, Sys->DMDIR|8r755);
		if (!mount_styx(llm_addr, llm_mnt))
			return 0;
	} else if (llm_prov != "") {
		addr := find_in_registry("llm", "provider", llm_prov);
		if (addr == nil) {
			sys->fprint(sys->fildes(2), "subagent: no llm with provider=%s in registry\n", llm_prov);
			return 0;
		}
		if (llm_mnt == "/n/llm")
			llm_mnt = "/n/llm_sub";
		sys->create(llm_mnt, Sys->OREAD, Sys->DMDIR|8r755);
		if (!mount_styx(addr, llm_mnt))
			return 0;
	} else if (sys->stat(llm_mnt + "/clone").t0 < 0) {
		# Try registry discovery (prefer llama.cpp if no -M model override, else openrouter)
		addr: string = nil;
		if (model_arg == "")
			addr = find_in_registry("llm", "provider", "llama.cpp");
		if (addr == nil)
			addr = find_in_registry("llm", "provider", "openrouter");
		if (addr == nil)
			addr = find_in_registry("llm", "", "");
		if (addr == nil)
			return 0;
		sys->create(llm_mnt, Sys->OREAD, Sys->DMDIR|8r755);
		if (!mount_styx(addr, llm_mnt))
			return 0;
	}

	(id, err) := read_all(llm_mnt + "/clone");
	if (err != nil || id == nil)
		return 0;
	llm_conn = trimws(id);
	return llm_conn != "";
}

setup_spree(): int
{
	if (spree_addr == "" && sys->stat(spree_mnt + "/0/ctl").t0 >= 0)
		return 1;
	addr := spree_addr;
	if (addr == "") {
		ensure_registry();
		addr = find_in_registry("spree", "", "");
	}
	if (addr == nil || addr == "")
		return 0;
	sys->create(spree_mnt, Sys->OREAD, Sys->DMDIR|8r755);
	return mount_styx(addr, spree_mnt);
}

fetch_llm_info()
{
	(info, err) := read_all(llm_mnt + "/info");
	if (err != nil || info == nil)
		return;
	(nil, lines) := sys->tokenize(info, "\n");
	for (; lines != nil; lines = tl lines) {
		ln := hd lines;
		if (startswith(ln, "model: "))
			model_name = trimws(ln[7:]);
		else if (startswith(ln, "pricing_prompt: "))
			price_in = real trimws(ln[16:]);
		else if (startswith(ln, "pricing_completion: "))
			price_out = real trimws(ln[20:]);
	}
}

# --- Spree Lobby Session ---

serve_lobby(ctxt: ref Draw->Context)
{
	ctlpath := spree_mnt + "/0/ctl";
	fd := sys->open(ctlpath, Sys->ORDWR);
	if (fd == nil) {
		sys->fprint(sys->fildes(2), "subagent: open %s: %r\n", ctlpath);
		return;
	}

	joincmd := sprint("join as %s subordinate %s %s %s\n",
		agent_name, model_name, tier_name, caps_str);
	if (!write_fd(fd, joincmd)) {
		sys->fprint(sys->fildes(2), "subagent: join failed: %r\n");
		return;
	}
	sys->fprint(sys->fildes(2), "subagent '%s': joined %s\n", agent_name, ctlpath);

	evch := chan of string;
	donech := chan of ref TaskResult;
	progch := chan of (int, string);

	spawn spree_reader(fd, evch);

	busy := 0;
	cur_tid := 0;

	for (;;) alt {
	ev := <-evch =>
		if (ev == nil)
			return;
		(verb, rest) := split1(ev);
		case verb {
		"task_assigned" =>
			# task_assigned <id> <from> <assignee> <cap> <escaped_prompt>
			(tid_s, r1) := split1(rest);
			(from, r2) := split1(r1);
			(assignee, r3) := split1(r2);
			(cap, prompt_esc) := split1(r3);
			if (assignee == agent_name) {
				tid := int tid_s;
				prompt := unesc_line(prompt_esc);
				busy = 1;
				cur_tid = tid;
				sys->fprint(sys->fildes(2), "[%s] task #%d from %s (cap=%s): %s\n",
					agent_name, tid, from, cap, preview(prompt, 80));
				spawn exec_task(ctxt, tid, prompt, progch, donech);
			}
		"task_pending" =>
			# task_pending <id> <from> <target> <cap> <escaped_prompt>
			if (!busy) {
				(tid_s, r1) := split1(rest);
				(nil, r2) := split1(r1);
				(target, r3) := split1(r2);
				(cap, nil) := split1(r3);
				if ((target == "*" || target == agent_name) && has_cap(caps_str, cap)) {
					write_fd(fd, sprint("claim %s\n", tid_s));
				}
			}
		"task_cancelled" =>
			(tid_s, nil) := split1(rest);
			if (busy && int tid_s == cur_tid) {
				logf(sprint("task #%d cancelled\n", cur_tid));
				write_file(llm_mnt + "/" + llm_conn + "/ctl", "cancel");
			}
		"welcome" =>
			logf(ev + "\n");
		}

	(tid, pmsg) := <-progch =>
		write_fd(fd, sprint("progress %d %s\n", tid, esc_line(pmsg)));

	res := <-donech =>
		busy = 0;
		cur_tid = 0;
		if (res.ok) {
			sys->fprint(sys->fildes(2), "[%s] task #%d done ($%.6f, %dms)\n",
				agent_name, res.tid, res.cost, res.ms);
			write_fd(fd, sprint("complete %d %.6f %d %s\n",
				res.tid, res.cost, res.ms, esc_line(res.text)));
		} else {
			sys->fprint(sys->fildes(2), "[%s] task #%d failed: %s\n",
				agent_name, res.tid, res.text);
			write_fd(fd, sprint("fail %d %.6f %d %s\n",
				res.tid, res.cost, res.ms, esc_line(res.text)));
		}
	}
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
		# Spree appends "\n*" when more buffered updates remain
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

# --- LLM Task Execution ---

exec_task(ctxt: ref Draw->Context, tid: int, prompt: string,
	progch: chan of (int, string), donech: chan of ref TaskResult)
{
	t0 := sys->millisec();
	base := llm_mnt + "/" + llm_conn;

	progch <-= (tid, sprint("running on %s", model_name));

	if (!write_file(base + "/ctl", "reset")) {
		donech <-= ref TaskResult(tid, 0, 0.0, sys->millisec() - t0, "llmfs reset failed");
		return;
	}
	if (model_arg != "")
		write_file(base + "/ctl", "model " + model_arg);
	if (no_think)
		write_file(base + "/ctl", "thinking off");
	if (max_tokens > 0)
		write_file(base + "/ctl", sprint("max_tokens %d", max_tokens));

	sysp := "You are a fast, concise subordinate worker agent in an Inferno OS multi-agent lobby. " +
		"Complete the delegated task accurately and concisely. Output only the requested answer without filler.";
	if (allow_shell) {
		sysp = "You are a concise subordinate worker agent in an Inferno OS multi-agent lobby. " +
			"You have access to the `shell` tool (Inferno sh). Use it only when needed to inspect files, " +
			"query services, or run commands, then return a clear, concise final answer.";
		write_file(base + "/tools", default_tools_md());
	}
	write_file(base + "/system", sysp);

	ut := alloc_turn(base);
	if (ut < 0) {
		donech <-= ref TaskResult(tid, 0, 0.0, sys->millisec() - t0, "llmfs messages/clone failed");
		return;
	}
	write_file(sprint("%s/messages/%d/role", base, ut), "user");
	write_file(sprint("%s/messages/%d/content", base, ut), prompt);

	in_toks := (len sysp + len prompt) / 4;
	out_toks := 0;
	final_text := "";

	for (turn := 0; turn < MAX_TURNS; turn++) {
		asst := next_free_turn(base);
		if (!write_file(base + "/ctl", "send")) {
			donech <-= ref TaskResult(tid, 0, calc_cost(in_toks, out_toks),
				sys->millisec() - t0, "llmfs ctl send failed");
			return;
		}
		(finish, ferr) := read_all(sprint("%s/messages/%d/finish_reason", base, asst));
		if (ferr != nil || trimws(finish) == "error") {
			msg := "llmfs api error";
			if (ferr != nil)
				msg = ferr;
			donech <-= ref TaskResult(tid, 0, calc_cost(in_toks, out_toks),
				sys->millisec() - t0, msg);
			return;
		}
		finish = trimws(finish);
		(content, nil) := read_all(sprint("%s/messages/%d/content", base, asst));
		if (content == nil)
			content = "";
		out_toks += len content / 4;

		if (allow_shell && finish == "tool_calls") {
			(tc_text, nil) := read_all(sprint("%s/messages/%d/tool_calls", base, asst));
			if (tc_text == nil)
				tc_text = "";
			out_toks += len tc_text / 4;
			(calls, perr) := parse_tool_calls(tc_text);
			if (perr != nil || calls == nil) {
				final_text = content;
				break;
			}
			for (cl := calls; cl != nil; cl = tl cl) {
				call := hd cl;
				cmd := get_string_arg(call.args, "command");
				res := "";
				if (call.name == "shell" && cmd != nil) {
					progch <-= (tid, "shell: " + preview(cmd, 60));
					res = run_shell(ctxt, cmd);
				} else {
					res = "Error: only `shell` tool is supported";
				}
				tt := alloc_turn(base);
				if (tt < 0)
					break;
				write_file(sprint("%s/messages/%d/role", base, tt), "tool");
				write_file(sprint("%s/messages/%d/tool_call_id", base, tt), call.id);
				write_file(sprint("%s/messages/%d/content", base, tt), res);
				in_toks += len res / 4;
			}
			continue;
		}

		final_text = trimws(content);
		break;
	}

	dt := sys->millisec() - t0;
	cost := calc_cost(in_toks, out_toks);
	donech <-= ref TaskResult(tid, 1, cost, dt, final_text);
}

calc_cost(in_toks, out_toks: int): real
{
	pin := price_in;
	pout := price_out;
	# If overriding OpenRouter model via -M, use conservative nano/flash estimate if /info was for a frontier model
	if (model_arg != "") {
		low := str->tolower(model_arg);
		if (contains(low, "nano") || contains(low, "flash-lite")) {
			pin = 0.0000001;
			pout = 0.0000004;
		} else if (contains(low, "mini") || contains(low, "flash")) {
			pin = 0.0000003;
			pout = 0.0000012;
		}
	}
	return real in_toks * pin + real out_toks * pout;
}

default_tools_md(): string
{
	return "# shell\nExecute an Inferno shell (`sh`) command and return stdout/stderr.\n\n" +
		"```json\n" +
		"{\"type\":\"object\",\"properties\":{\"command\":{\"type\":\"string\"}},\"required\":[\"command\"]}\n" +
		"```\n";
}

run_shell(ctxt: ref Draw->Context, cmd: string): string
{
	if (sh == nil)
		return "Error: sh module unavailable";
	fds := array[2] of ref Sys->FD;
	if (sys->pipe(fds) < 0)
		return sprint("Error: pipe failed: %r");

	pidch := chan of int;
	errch := chan of string;
	spawn shell_child(ctxt, cmd, fds[1], pidch, errch);
	cpid := <-pidch;
	fds[1] = nil;

	out := "";
	buf := array[4096] of byte;
	tmoch := chan of int;
	fired := chan of int;
	spawn timer_proc(SHELL_TMO * 1000, cpid, tmoch, fired);

	for (;;) {
		n := sys->read(fds[0], buf, len buf);
		if (n <= 0)
			break;
		if (len out < MAX_OUT)
			out += string buf[0:n];
	}
	fds[0] = nil;

	err := "";
	alt {
	err = <-errch =>
		tmoch <-= 1;
	<-fired =>
		err = sprint("timed out after %ds", SHELL_TMO);
	}
	if (len out > MAX_OUT)
		out = out[0:MAX_OUT] + "\n...(truncated)";
	if (err != nil && err != "")
		out += "\n[exit: " + err + "]";
	if (out == "")
		out = "(ok, no output)";
	return out;
}

shell_child(ctxt: ref Draw->Context, cmd: string, wfd: ref Sys->FD, pidch: chan of int, errch: chan of string)
{
	pid := sys->pctl(Sys->NEWFD|Sys->NEWPGRP, list of {wfd.fd});
	sys->dup(wfd.fd, 1);
	sys->dup(wfd.fd, 2);
	wfd = nil;
	pidch <-= pid;
	err := sh->system(ctxt, cmd);
	# Close all fds BEFORE sending on errch so parent's pipe read sees EOF immediately
	sys->pctl(Sys->NEWFD, nil);
	errch <-= err;
}

timer_proc(ms, pid: int, cancel, fired: chan of int)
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
	fd := sys->open(sprint("/prog/%d/ctl", pid), Sys->OWRITE);
	if (fd != nil)
		sys->fprint(fd, "killgrp");
	fired <-= 1;
}

# --- llmfs Helpers ---

alloc_turn(base: string): int
{
	(s, err) := read_all(base + "/messages/clone");
	if (err != nil || s == nil)
		return -1;
	return int trimws(s);
}

next_free_turn(base: string): int
{
	mdir := base + "/messages";
	fd := sys->open(mdir, Sys->OREAD);
	if (fd == nil)
		return 0;
	maxid := -1;
	for (;;) {
		(n, a) := sys->dirread(fd);
		if (n <= 0)
			break;
		for (i := 0; i < len a; i++) {
			nm := a[i].name;
			if (nm == "clone")
				continue;
			idx := int nm;
			if (idx >= 0 && string idx == nm && idx > maxid)
				maxid = idx;
		}
	}
	return maxid + 1;
}

parse_tool_calls(s: string): (list of ref ToolCall, string)
{
	if (json == nil || s == nil || trimws(s) == "")
		return (nil, "empty");
	(jv, err) := json->readjson(bufio->sopen(s));
	if (err != nil || jv == nil)
		return (nil, err);
	pick a := jv {
	Array =>
		rev: list of ref ToolCall = nil;
		for (i := 0; i < len a.a; i++) {
			item := a.a[i];
			id := jgetstr(item, "id");
			fnobj := item.get("function");
			if (fnobj == nil)
				continue;
			fnname := jgetstr(fnobj, "name");
			argstr := jgetstr(fnobj, "arguments");
			var_args: ref JValue = nil;
			if (argstr != nil && argstr != "") {
				(ajv, nil) := json->readjson(bufio->sopen(argstr));
				var_args = ajv;
			}
			rev = ref ToolCall(id, fnname, var_args) :: rev;
		}
		out: list of ref ToolCall = nil;
		for (; rev != nil; rev = tl rev)
			out = hd rev :: out;
		return (out, nil);
	* =>
		return (nil, "not array");
	}
}

jgetstr(jv: ref JValue, key: string): string
{
	if (jv == nil)
		return nil;
	v := jv.get(key);
	if (v == nil)
		return nil;
	pick s := v {
	String => return s.s;
	* =>      return nil;
	}
}

get_string_arg(jv: ref JValue, key: string): string
{
	return jgetstr(jv, key);
}

# --- File & String Helpers ---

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

write_file(path, data: string): int
{
	fd := sys->open(path, Sys->OWRITE|Sys->OTRUNC);
	if (fd == nil)
		fd = sys->open(path, Sys->OWRITE);
	if (fd == nil)
		return 0;
	b := array of byte data;
	return sys->write(fd, b, len b) == len b;
}

write_fd(fd: ref Sys->FD, data: string): int
{
	b := array of byte data;
	return sys->write(fd, b, len b) == len b;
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

has_cap(agent_caps, req_cap: string): int
{
	if (req_cap == "" || req_cap == "*" || req_cap == "any")
		return 1;
	if (agent_caps == "*" || agent_caps == "any")
		return 1;
	req := str->tolower(req_cap);
	(nil, toks) := sys->tokenize(str->tolower(agent_caps), ", ");
	for (; toks != nil; toks = tl toks)
		if (hd toks == req || hd toks == "*")
			return 1;
	return 0;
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

startswith(s, p: string): int
{
	return len s >= len p && s[0:len p] == p;
}

contains(s, sub: string): int
{
	if (len sub == 0)
		return 1;
	for (i := 0; i + len sub <= len s; i++)
		if (s[i:i+len sub] == sub)
			return 1;
	return 0;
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

preview(s: string, maxn: int): string
{
	out := "";
	for (i := 0; i < len s; i++) {
		c := s[i];
		if (c == '\n' || c == '\r' || c == '\t')
			c = ' ';
		out[len out] = c;
		if (len out >= maxn - 3 && i + 1 < len s) {
			out += "...";
			break;
		}
	}
	return out;
}
