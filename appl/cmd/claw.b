implement Agent;

#
# Claw — Thin multi-host 9P CLI client for clawfs(4) (with -l standalone fallback).
#
# By default connects to the shared long-running `clawfs` daemon at /n/claw
# (auto-discovering `resource claw` from /mnt/registry if not already mounted),
# allocating a private request slot via /n/claw/clone so multiple hosts, voice
# agents, and UIs share one persistent brain, memory, and job scheduler.
#
# Usage:
#   claw [-q] [-a addr] [-m mntpt] [-r regaddr] [-1 prompt] [-s] [-j] [-f query]
#   claw -l [-q] [-d dbpath] [llmconn]     # standalone local mode (no clawfs)
#

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "draw.m";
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
include "sqlite.m";
	sqlite: Sqlite;

Agent: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

Skill: adt
{
	name:          string;
	description:   string;
	trigger:       string;
	userinvocable: int;
	body:          string;
	path:          string;
};

ToolCall: adt
{
	id:   string;
	name: string;
	args: ref JValue;
};

REG_DEF: con "tcp!192.168.0.201!6675";

# Common options
quietmode:   int = 0;
localmode:   int = 0;
clawmnt:     string = "/n/claw";
clawaddr:    string = "";
regaddr:     string = REG_DEF;
oneshot:     string = "";
showstatus:  int = 0;
showjobs:    int = 0;
findmem:     string = "";
skills:      list of ref Skill = nil;

# Standalone-only state
llmconn:          string = "0";
model_name:       string = "";
max_context:      int = 1024*64;
price_prompt:     real = 0.0;
price_completion: real = 0.0;
start_ms:         int = 0;
turn_count:       int = 0;
cum_in_toks:      int = 0;
cum_out_toks:     int = 0;
cum_cost:         real = 0.0;
dbpath:           string = "transcript.db";
dbconn:           ref Sqlite->Conn;
session_id:       int = 0;

logf(s: string)
{
	if(quietmode)
		sys->fprint(sys->fildes(2), "%s", s);
	else
		sys->print("%s", s);
}

init(ctxt: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	dial = load Dial Dial->PATH;
	str = load String String->PATH;
	json = load JSON JSON->PATH;
	json->init(bufio);
	sh = load Sh Sh->PATH;
	sqlite = load Sqlite Sqlite->PATH;

	start_ms = sys->millisec();

	if(argv != nil)
		argv = tl argv;
	while(argv != nil && len hd argv > 1 && (hd argv)[0] == '-') {
		opt := hd argv;
		argv = tl argv;
		case opt {
		"-q" => quietmode = 1;
		"-l" => localmode = 1;
		"-s" => showstatus = 1;
		"-j" => showjobs = 1;
		"-a" => if(argv != nil) { clawaddr = hd argv; argv = tl argv; }
		"-m" => if(argv != nil) { clawmnt = hd argv; argv = tl argv; }
		"-r" => if(argv != nil) { regaddr = hd argv; argv = tl argv; }
		"-1" => if(argv != nil) { oneshot = hd argv; argv = tl argv; }
		"-f" => if(argv != nil) { findmem = hd argv; argv = tl argv; }
		"-d" => if(argv != nil) { dbpath = hd argv; argv = tl argv; }
		}
	}

	load_skills();

	# Prefer thin-client mode against clawfs unless -l was explicitly requested
	if(!localmode) {
		if(connect_clawfs()) {
			run_clawfs_client(ctxt);
			return;
		}
		if(clawaddr != "" || showstatus || showjobs || findmem != "") {
			sys->fprint(sys->fildes(2), "claw: could not connect to clawfs at %s\n", clawmnt);
			return;
		}
		logf("No clawfs found; falling back to standalone local mode (-l).\n");
	}

	run_standalone(ctxt, argv);
}

# --- Thin 9P Client for clawfs(4) ---------------------------------------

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

connect_clawfs(): int
{
	if(clawaddr != "") {
		if(!mounttcp(clawaddr, clawmnt))
			return 0;
		return sys->stat(clawmnt + "/clone").t0 >= 0;
	}
	if(sys->stat(clawmnt + "/clone").t0 >= 0)
		return 1;
	addr := find_clawfs_in_registry();
	if(addr == "")
		return 0;
	if(!mounttcp(addr, clawmnt))
		return 0;
	logf(sprint("Connected to clawfs at %s (%s)\n", clawmnt, addr));
	return sys->stat(clawmnt + "/clone").t0 >= 0;
}

print_jobs()
{
	jdir := clawmnt + "/jobs";
	fd := sys->open(jdir, Sys->OREAD);
	if(fd == nil) {
		sys->print("Cannot open %s: %r\n", jdir);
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
			sys->print("--- job %s ---\n%sprompt: %s\n", nm, ctl, trimws(pr));
		}
	}
	if(!found)
		sys->print("(no scheduled jobs)\n");
}

search_memory(q: string)
{
	if(write_full(clawmnt + "/memory", q) != nil) {
		sys->fprint(sys->fildes(2), "claw: memory write failed: %r\n");
		return;
	}
	(res, err) := read_all(clawmnt + "/memory");
	if(err != nil) {
		sys->fprint(sys->fildes(2), "claw: memory read failed: %s\n", err);
		return;
	}
	if(res == nil || res == "")
		sys->print("(no matches)\n");
	else
		sys->print("%s", res);
}

ask_clawfs(reqid, prompt: string): (string, string)
{
	rdir := sprint("%s/req/%s", clawmnt, reqid);
	werr := write_full(rdir + "/prompt", prompt);
	if(werr != nil)
		return (nil, werr);
	return read_all(rdir + "/reply");
}

handle_job_cmd(args: string)
{
	(nt, toks) := sys->tokenize(args, " \t");
	if(nt < 1) {
		print_jobs();
		return;
	}
	jdir := clawmnt + "/jobs";
	case hd toks {
	"list" =>
		print_jobs();
	"add" =>
		# /job add <secs> <name> <prompt...>
		if(nt < 4) {
			sys->print("usage: /job add <interval_secs> <name> <prompt...>\n");
			return;
		}
		iv := hd tl toks;
		jname := hd tl tl toks;
		# grab rest of string after jname
		(_, tail) := str->splitstrl(args, jname);
		jprompt := "";
		if(tail != nil && len tail > len jname)
			jprompt = trimws(tail[len jname:]);
		(jid, cerr) := read_all(jdir + "/clone");
		if(cerr != nil || jid == nil) {
			sys->print("Error cloning job: %s\n", cerr);
			return;
		}
		jid = trimws(jid);
		write_full(jdir + "/" + jid + "/prompt", jprompt);
		write_full(jdir + "/" + jid + "/ctl", sprint("name %s\nevery %s\nenable\n", jname, iv));
		sys->print("Created job %s (%s, every %ss)\n", jid, jname, iv);
	"run" or "enable" or "disable" or "remove" or "delete" =>
		if(nt < 2) {
			sys->print("usage: /job %s <id>\n", hd toks);
			return;
		}
		err := write_full(jdir + "/" + hd tl toks + "/ctl", hd toks);
		if(err != nil)
			sys->print("Error: %s\n", err);
		else
			sys->print("job %s: %s ok\n", hd tl toks, hd toks);
	"output" =>
		if(nt < 2) {
			sys->print("usage: /job output <id>\n");
			return;
		}
		(out, err) := read_all(jdir + "/" + hd tl toks + "/output");
		if(err != nil)
			sys->print("Error: %s\n", err);
		else
			sys->print("%s\n", out);
	* =>
		sys->print("usage: /job [list | add <secs> <name> <prompt> | run|enable|disable|remove|output <id>]\n");
	}
}

run_clawfs_client(ctxt: ref Draw->Context)
{
	if(showstatus) {
		(s, err) := read_all(clawmnt + "/ctl");
		if(err != nil) sys->fprint(sys->fildes(2), "claw: %s\n", err);
		else sys->print("%s", s);
		return;
	}
	if(showjobs) {
		print_jobs();
		return;
	}
	if(findmem != "") {
		search_memory(findmem);
		return;
	}

	(reqid, err) := read_all(clawmnt + "/clone");
	if(err != nil || reqid == nil) {
		sys->fprint(sys->fildes(2), "claw: clone %s/clone failed: %s\n", clawmnt, err);
		return;
	}
	reqid = trimws(reqid);
	if(quietmode)
		write_full(sprint("%s/req/%s/ctl", clawmnt, reqid), "mode voice");

	if(oneshot != "") {
		(reply, rerr) := ask_clawfs(reqid, oneshot);
		if(rerr != nil) {
			sys->fprint(sys->fildes(2), "claw: %s\n", rerr);
			return;
		}
		if(quietmode)
			sys->print("%s\n<<<CLAW_END>>>\n", reply);
		else
			sys->print("%s\n", reply);
		return;
	}

	logf(sprint("Attached to clawfs (%s/req/%s). Commands: /status /meter /jobs /job /memory /reset /model !sh\n", clawmnt, reqid));
	stdin := bufio->fopen(sys->fildes(0), Sys->OREAD);
	for(;;) {
		if(!quietmode)
			sys->print("\n> ");
		input := stdin.gets('\n');
		if(input == nil)
			break;
		if(len input > 0 && input[len input - 1] == '\n')
			input = input[:len input - 1];
		if(input == "exit" || input == "quit")
			break;
		if(len input == 0)
			continue;

		if(input[0] == '!') {
			serr := sh->system(ctxt, input[1:]);
			if(serr != nil)
				logf(sprint("! %s\n", serr));
			continue;
		}

		if(input[0] == '/') {
			rest := input[1:];
			sp := 0;
			while(sp < len rest && rest[sp] != ' ' && rest[sp] != '\t')
				sp++;
			cmd := rest[:sp];
			cargs := "";
			if(sp < len rest)
				cargs = trimws(rest[sp+1:]);
			case cmd {
			"status" =>
				(s, nil) := read_all(clawmnt + "/ctl");
				sys->print("%s", s);
				continue;
			"meter" =>
				(s, nil) := read_all(clawmnt + "/meter");
				sys->print("%s", s);
				continue;
			"jobs" =>
				print_jobs();
				continue;
			"job" =>
				handle_job_cmd(cargs);
				continue;
			"memory" =>
				search_memory(cargs);
				continue;
			"reset" =>
				write_full(clawmnt + "/ctl", "reset");
				logf("[reset]\n");
				continue;
			"model" =>
				if(cargs != "") {
					write_full(clawmnt + "/ctl", "model " + cargs);
					logf(sprint("[model -> %s]\n", cargs));
				}
				continue;
			* =>
				sk := find_skill(cmd);
				if(sk == nil || !sk.userinvocable) {
					logf(sprint("Unknown command or skill '/%s'.\n", cmd));
					continue;
				}
				input = "[/skill: " + sk.name + "]\n" + sk.body;
				if(len cargs > 0)
					input += "\n\nArgs: " + cargs;
			}
		}

		(reply, rerr) := ask_clawfs(reqid, input);
		if(rerr != nil) {
			logf(sprint("Error: %s\n", rerr));
			if(quietmode)
				sys->print("\n<<<CLAW_END>>>\n");
			continue;
		}
		(m, nil) := read_all(clawmnt + "/meter");
		if(quietmode) {
			sys->print("%s\n<<<CLAW_END>>>\n", reply);
			if(m != nil)
				logf(m);
		} else {
			sys->print("%s\n", reply);
			if(m != nil)
				sys->print("%s", m);
		}
	}
}

# --- Standalone Local Mode (-l) -----------------------------------------

run_standalone(ctxt: ref Draw->Context, argv: list of string)
{
	if(argv != nil) {
		llmconn = hd argv;
	} else {
		cfd := sys->open("/n/llm/clone", Sys->OREAD);
		if(cfd == nil) {
			logf(sprint("Error: Could not open /n/llm/clone: %r\n"));
			return;
		}
		buf := array[32] of byte;
		n := sys->read(cfd, buf, len buf);
		if(n <= 0) {
			logf("Error reading /n/llm/clone\n");
			return;
		}
		llmconn = trimws(string buf[0:n]);
	}

	logf(sprint("Starting standalone Claw on /n/llm/%s (transcript db: %s)\n", llmconn, dbpath));
	fetch_info();
	db_init();

	sys_prompt := build_system_prompt();
	base := sprint("/n/llm/%s", llmconn);
	write_full(base + "/ctl", "reset");
	write_full(base + "/system", sys_prompt);
	write_full(base + "/tools", native_tools_md());

	if(oneshot != "") {
		standalone_turn(ctxt, oneshot);
		db_close();
		return;
	}

	stdin := bufio->fopen(sys->fildes(0), Sys->OREAD);
	for(;;) {
		if(!quietmode)
			sys->print("\n> ");
		input := stdin.gets('\n');
		if(input == nil)
			break;
		if(len input > 0 && input[len input - 1] == '\n')
			input = input[:len input - 1];
		if(input == "exit" || input == "quit")
			break;
		if(len input == 0)
			continue;
		if(input[0] == '!') {
			serr := sh->system(ctxt, input[1:]);
			if(serr != nil)
				logf(sprint("! %s\n", serr));
			continue;
		}
		if(input == "/reset") {
			write_full(base + "/ctl", "reset");
			write_full(base + "/system", sys_prompt);
			write_full(base + "/tools", native_tools_md());
			logf("[reset]\n");
			continue;
		}
		standalone_turn(ctxt, input);
	}
	db_close();
}

standalone_turn(ctxt: ref Draw->Context, input: string)
{
	ut := alloc_turn();
	if(ut < 0) {
		logf("Error: could not allocate llmfs turn\n");
		return;
	}
	write_field(ut, "role", "user");
	write_field(ut, "content", input);
	turn_count++;
	db_log_turn(ut, "user", input, "", "", "", 0, len input / 4, cum_cost);

	for(;;) {
		t0 := sys->millisec();
		prompt_toks := estimate_context_tokens();
		asst := next_free_turn();
		err := write_full(sprint("/n/llm/%s/ctl", llmconn), "send");
		if(err != nil) {
			logf(sprint("Error: ctl send failed: %s\n", err));
			break;
		}
		(finish, ferr) := read_field_err(asst, "finish_reason");
		if(ferr != nil || finish == "error") {
			if(ferr != nil)
				logf(sprint("Error from llmfs: %s\n", ferr));
			else
				logf("Error from llmfs: api error\n");
			sys->remove(sprint("/n/llm/%s/messages/%d", llmconn, asst));
			if(quietmode)
				sys->print("\n<<<CLAW_END>>>\n");
			break;
		}
		content := read_field(asst, "content");
		tc_text := "";
		if(finish == "tool_calls")
			tc_text = read_field(asst, "tool_calls");

		dt := sys->millisec() - t0;
		comp_toks := (len content + len tc_text) / 4;
		cum_in_toks += prompt_toks;
		cum_out_toks += comp_toks;
		cum_cost += real prompt_toks * price_prompt + real comp_toks * price_completion;
		turn_count++;
		ctx_now := estimate_context_tokens();
		db_log_turn(asst, "assistant", content, tc_text, "", finish, dt, ctx_now, cum_cost);

		if(finish == "tool_calls") {
			(calls, perr) := parse_tool_calls(tc_text);
			if(perr != nil) {
				logf(sprint("[tool_calls parse error: %s]\n", perr));
				break;
			}
			for(cl := calls; cl != nil; cl = tl cl) {
				call := hd cl;
				cmd := get_string_arg(call.args, "command");
				timeout := get_int_arg(call.args, "timeout", 0);
				logf(sprint("[shell] %s\n", cmd));
				t1 := sys->millisec();
				res := "";
				if(call.name == "shell" && cmd != nil)
					res = tool_shell(ctxt, cmd, timeout);
				else
					res = sprint("Error: only `shell` tool is available (got %q)", call.name);
				res_dt := sys->millisec() - t1;
				meter := format_meter(estimate_context_tokens());
				logf(meter + "\n");
				tt := alloc_turn();
				if(tt < 0)
					break;
				write_field(tt, "role", "tool");
				write_field(tt, "tool_call_id", call.id);
				write_field(tt, "content", res + "\n" + meter);
				turn_count++;
				db_log_turn(tt, "tool", res, "", call.id, "", res_dt, estimate_context_tokens(), cum_cost);
			}
			continue;
		}

		if(quietmode) {
			sys->print("%s\n<<<CLAW_END>>>\n", content);
			logf(format_meter(ctx_now) + "\n");
		} else {
			sys->print("%s\n%s\n", content, format_meter(ctx_now));
		}
		break;
	}
}

# --- Shared Utilities ---------------------------------------------------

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

load_skills()
{
	dir := "/lib/claw/skills";
	fd := sys->open(dir, Sys->OREAD);
	if(fd == nil) {
		dir = "./skills";
		fd = sys->open(dir, Sys->OREAD);
		if(fd == nil)
			return;
	}
	for(;;) {
		(n, a) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < len a; i++) {
			nm := a[i].name;
			if(len nm > 3 && nm[len nm - 3:] == ".md") {
				sk := load_skill_file(dir + "/" + nm);
				if(sk != nil)
					skills = sk :: skills;
			}
		}
	}
}

load_skill_file(path: string): ref Skill
{
	(content, err) := read_all(path);
	if(err != nil || content == nil)
		return nil;
	base := path;
	j := len base - 1;
	while(j >= 0 && base[j] != '/')
		j--;
	base = base[j+1:];
	if(len base > 3 && base[len base - 3:] == ".md")
		base = base[:len base - 3];

	name := base;
	desc := "";
	trig := "";
	uinv := 0;
	body := content;
	if(len content >= 4 && content[0:4] == "---\n") {
		(head, tail) := str->splitstrl(content[4:], "\n---\n");
		if(tail != nil && len tail > 0) {
			body = tail[5:];
			(nil, lines) := sys->tokenize(head, "\n");
			for(; lines != nil; lines = tl lines) {
				(k, vr) := str->splitstrl(hd lines, ":");
				if(vr != nil && len vr > 1) {
					v := trimws(vr[1:]);
					case k {
					"name" =>        if(len v > 0) name = v;
					"description" => desc = v;
					"trigger" =>     trig = v;
					"user-invocable" or "user_invocable" =>
						if(v == "true" || v == "1" || v == "yes") uinv = 1;
					}
				}
			}
		}
	}
	return ref Skill(name, desc, trig, uinv, body, path);
}

find_skill(name: string): ref Skill
{
	for(ss := skills; ss != nil; ss = tl ss)
		if((hd ss).name == name)
			return hd ss;
	return nil;
}

# --- Standalone Helpers -------------------------------------------------

fetch_info()
{
	(content, err) := read_all("/n/llm/info");
	if(err != nil || content == nil)
		return;
	(nil, lines) := sys->tokenize(content, "\n");
	for(; lines != nil; lines = tl lines) {
		(k, vr) := str->splitstrl(hd lines, ":");
		if(vr == nil || len vr <= 1)
			continue;
		v := trimws(vr[1:]);
		case k {
		"model" =>              model_name = v;
		"context_length" =>     max_context = int v;
		"pricing_prompt" =>     price_prompt = real v;
		"pricing_completion" => price_completion = real v;
		}
	}
}

build_system_prompt(): string
{
	(soul, err) := read_all("/lib/claw/SOUL.md");
	if(err != nil || soul == nil || len soul == 0)
		(soul, err) = read_all("./SOUL.md");
	if(err != nil || soul == nil || len soul == 0)
		soul = "You are Claw, a coding and systems agent on Inferno OS. Tool: `shell` (Inferno `sh`).";

	runtime := sprint(
		"\n\nYour editable live context is stored in /n/llm/%s/messages/ and /n/llm/%s/system. Edit turns, `rm /n/llm/%s/messages/<n>`, or `echo 'trim keep N' > /n/llm/%s/ctl` to manage context. Full history is archived in SQLite3 + FTS5 at %s (tables: sessions, turns, turns_fts).\n\n" +
		"After each turn the framework appends a meter line with turn number, context size, cumulative tokens/cost, and elapsed time. Reply without calling a tool to finish.",
		llmconn, llmconn, llmconn, llmconn, dbpath
	);
	idx := "";
	if(skills != nil) {
		idx = "\n\nReference guides in /lib/claw/skills/:\n";
		for(ss := skills; ss != nil; ss = tl ss)
			idx += sprint("- %s — %s\n", (hd ss).path, (hd ss).description);
	}
	voice := "";
	if(quietmode)
		voice = "\n\nVoice mode: run needed shell commands first, then reply in 1 to 3 concise plain spoken sentences without markdown.\n";
	return soul + runtime + idx + voice;
}

native_tools_md(): string
{
	return
		"# shell\nExecute an Inferno sh command in the current 9P namespace and return combined stdout and stderr. Use single quotes '...' for strings containing '=' or '#'.\n" +
		"```json\n{\"type\":\"object\",\"properties\":{\"command\":{\"type\":\"string\"},\"timeout\":{\"type\":\"integer\"}},\"required\":[\"command\"]}\n```\n";
}

db_exec(sql: string): int
{
	if(dbconn == nil) return 0;
	(stmt, rc) := sqlite->prepare(dbconn, sql);
	if(rc != Sqlite->OK || stmt == nil) return 0;
	src := sqlite->step(stmt);
	sqlite->finalize(stmt);
	return src == Sqlite->DONE || src == Sqlite->ROW;
}

db_init()
{
	if(sqlite == nil) return;
	(conn, rc) := sqlite->open(dbpath);
	if(rc != Sqlite->OK || conn == nil) return;
	dbconn = conn;
	db_exec("CREATE TABLE IF NOT EXISTS sessions (id INTEGER PRIMARY KEY AUTOINCREMENT, started_ms INTEGER, model TEXT, llmconn TEXT, mode TEXT)");
	db_exec("CREATE TABLE IF NOT EXISTS turns (id INTEGER PRIMARY KEY AUTOINCREMENT, session_id INTEGER, turn_index INTEGER, ts_ms INTEGER, role TEXT, content TEXT, tool_calls TEXT, tool_call_id TEXT, finish_reason TEXT, elapsed_ms INTEGER, est_tokens INTEGER, est_cost REAL)");
	db_exec("CREATE VIRTUAL TABLE IF NOT EXISTS turns_fts USING fts5(role, content, tool_calls, content='turns', content_rowid='id')");
	db_exec("CREATE TRIGGER IF NOT EXISTS turns_ai AFTER INSERT ON turns BEGIN INSERT INTO turns_fts(rowid, role, content, tool_calls) VALUES (new.id, new.role, new.content, new.tool_calls); END");
	mode := "standalone";
	if(quietmode) mode = "voice";
	(stmt, prc) := sqlite->prepare(dbconn, "INSERT INTO sessions (started_ms, model, llmconn, mode) VALUES (?, ?, ?, ?)");
	if(prc == Sqlite->OK && stmt != nil) {
		sqlite->bind_int(stmt, 1, start_ms);
		sqlite->bind_text(stmt, 2, model_name);
		sqlite->bind_text(stmt, 3, llmconn);
		sqlite->bind_text(stmt, 4, mode);
		sqlite->step(stmt);
		sqlite->finalize(stmt);
	}
	(qstmt, qrc) := sqlite->prepare(dbconn, "SELECT last_insert_rowid()");
	if(qrc == Sqlite->OK && qstmt != nil) {
		if(sqlite->step(qstmt) == Sqlite->ROW)
			session_id = sqlite->column_int(qstmt, 0);
		sqlite->finalize(qstmt);
	}
}

db_log_turn(turn_idx: int, role, content, tool_calls, tool_call_id, finish_reason: string, elapsed_ms, est_toks: int, cost: real)
{
	if(dbconn == nil) return;
	(stmt, rc) := sqlite->prepare(dbconn, "INSERT INTO turns (session_id, turn_index, ts_ms, role, content, tool_calls, tool_call_id, finish_reason, elapsed_ms, est_tokens, est_cost) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)");
	if(rc != Sqlite->OK || stmt == nil) return;
	if(content == nil) content = "";
	if(tool_calls == nil) tool_calls = "";
	if(tool_call_id == nil) tool_call_id = "";
	if(finish_reason == nil) finish_reason = "";
	sqlite->bind_int(stmt, 1, session_id);
	sqlite->bind_int(stmt, 2, turn_idx);
	sqlite->bind_int(stmt, 3, sys->millisec());
	sqlite->bind_text(stmt, 4, role);
	sqlite->bind_text(stmt, 5, content);
	sqlite->bind_text(stmt, 6, tool_calls);
	sqlite->bind_text(stmt, 7, tool_call_id);
	sqlite->bind_text(stmt, 8, finish_reason);
	sqlite->bind_int(stmt, 9, elapsed_ms);
	sqlite->bind_int(stmt, 10, est_toks);
	sqlite->bind_real(stmt, 11, cost);
	sqlite->step(stmt);
	sqlite->finalize(stmt);
}

db_close()
{
	if(dbconn != nil) {
		sqlite->close(dbconn);
		dbconn = nil;
	}
}

estimate_context_tokens(): int
{
	base := sprint("/n/llm/%s", llmconn);
	chars := 0;
	(sp, nil) := read_all(base + "/system");
	if(sp != nil) chars += len sp;
	mdir := base + "/messages";
	fd := sys->open(mdir, Sys->OREAD);
	if(fd == nil) return chars / 4;
	for(;;) {
		(n, a) := sys->dirread(fd);
		if(n <= 0) break;
		for(i := 0; i < len a; i++) {
			if(a[i].name == "clone") continue;
			(c, nil) := read_all(mdir + "/" + a[i].name + "/content");
			if(c != nil) chars += len c + 24;
			(tc, nil) := read_all(mdir + "/" + a[i].name + "/tool_calls");
			if(tc != nil) chars += len tc;
		}
	}
	return chars / 4;
}

format_meter(ctx_toks: int): string
{
	elapsed_s := real (sys->millisec() - start_ms) / 1000.0;
	pct := 0;
	if(max_context > 0) pct = (ctx_toks * 100) / max_context;
	return sprint("[turn=%d ctx=~%d/%d (%d%%) tok=~%din+%dout cost=~$%.5f elapsed=%.1fs]",
		turn_count, ctx_toks, max_context, pct, cum_in_toks, cum_out_toks, cum_cost, elapsed_s);
}

next_free_turn(): int
{
	mdir := sprint("/n/llm/%s/messages", llmconn);
	fd := sys->open(mdir, Sys->OREAD);
	if(fd == nil) return 0;
	used := array[64] of { * => 0 };
	for(;;) {
		(n, a) := sys->dirread(fd);
		if(n <= 0) break;
		for(i := 0; i < len a; i++) {
			nm := a[i].name;
			if(nm == "clone") continue;
			idx := int nm;
			if(idx >= 0 && string idx == nm) {
				if(idx >= len used) {
					nu := array[idx + 64] of { * => 0 };
					nu[0:] = used;
					used = nu;
				}
				used[idx] = 1;
			}
		}
	}
	for(i := 0; i < len used; i++)
		if(!used[i]) return i;
	return len used;
}

alloc_turn(): int
{
	(s, err) := read_all(sprint("/n/llm/%s/messages/clone", llmconn));
	if(err != nil || s == nil) return -1;
	return int trimws(s);
}

write_field(turn: int, field, value: string): int
{
	return write_full(sprint("/n/llm/%s/messages/%d/%s", llmconn, turn, field), value) == nil;
}

read_field(turn: int, field: string): string
{
	(s, nil) := read_all(sprint("/n/llm/%s/messages/%d/%s", llmconn, turn, field));
	if(s == nil) return "";
	return s;
}

read_field_err(turn: int, field: string): (string, string)
{
	(s, err) := read_all(sprint("/n/llm/%s/messages/%d/%s", llmconn, turn, field));
	if(err != nil) return ("", err);
	if(s == nil) return ("", nil);
	return (s, nil);
}

tool_shell(ctxt: ref Draw->Context, cmd: string, timeout: int): string
{
	tmp := "/tmp/claw_sh_" + string sys->millisec();
	full := "{ " + cmd + " } > " + tmp + " >[2=1]";
	res: string;
	if(timeout <= 0) {
		res = sh->system(ctxt, full);
	} else {
		done := chan[1] of string;
		pidc := chan[1] of int;
		timer := chan[1] of int;
		spawn run_shell(ctxt, full, pidc, done);
		cpid := <-pidc;
		spawn timer_fn(timeout * 1000, timer);
		alt {
		r := <-done => res = r;
		<-timer =>
			killgrp(cpid);
			sys->remove(tmp);
			return sprint("Error: command timed out after %ds", timeout);
		}
	}
	(output, rerr) := read_all(tmp);
	sys->remove(tmp);
	if(rerr != nil || output == nil) output = "";
	if(res != nil) return "Exit Status: " + res + "\n" + output;
	if(len output == 0) return "(no output)";
	return output;
}

run_shell(ctxt: ref Draw->Context, cmd: string, pidc: chan of int, done: chan of string)
{
	pidc <-= sys->pctl(Sys->NEWPGRP, nil);
	done <-= sh->system(ctxt, cmd);
}

killgrp(pid: int)
{
	fd := sys->open(sprint("/prog/%d/ctl", pid), Sys->OWRITE);
	if(fd != nil) sys->fprint(fd, "killgrp");
}

timer_fn(ms: int, c: chan of int)
{
	sys->sleep(ms);
	c <-= 1;
}

parse_tool_calls(s: string): (list of ref ToolCall, string)
{
	if(s == "") return (nil, "empty tool_calls");
	rb := bufio->aopen(array of byte s);
	if(rb == nil) return (nil, "bufio aopen failed");
	(jv, jerr) := json->readjson(rb);
	if(jerr != nil) return (nil, jerr);
	if(jv == nil || !jv.isarray()) return (nil, "tool_calls not an array");
	out: list of ref ToolCall;
	pick av := jv {
	Array =>
		for(i := 0; i < len av.a; i++) {
			el := av.a[i];
			if(el == nil) continue;
			id := get_string_arg(el, "id");
			fn_obj := el.get("function");
			if(fn_obj == nil) continue;
			name := get_string_arg(fn_obj, "name");
			args_text := get_string_arg(fn_obj, "arguments");
			args: ref JValue;
			if(args_text != nil && args_text != "") {
				ab := bufio->aopen(array of byte args_text);
				if(ab != nil) {
					(av2, aerr) := json->readjson(ab);
					if(aerr == nil) args = av2;
				}
			}
			if(args == nil) args = json->jvobject(nil);
			out = ref ToolCall(id, name, args) :: out;
		}
	}
	rev: list of ref ToolCall;
	for(; out != nil; out = tl out) rev = hd out :: rev;
	return (rev, nil);
}

get_string_arg(args: ref JValue, name: string): string
{
	if(args == nil) return nil;
	v := args.get(name);
	if(v != nil && v.isstring()) {
		pick sval := v { String => return sval.s; }
	}
	return nil;
}

get_int_arg(args: ref JValue, name: string, dflt: int): int
{
	if(args == nil) return dflt;
	v := args.get(name);
	if(v == nil) return dflt;
	if(v.isint()) { pick iv := v { Int => return int iv.value; } }
	if(v.isstring()) {
		pick sv := v {
		String =>
			(i, rest) := str->toint(sv.s, 10);
			if(len rest < len sv.s) return i;
		}
	}
	return dflt;
}
