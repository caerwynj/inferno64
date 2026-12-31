implement Clawfs;

#
# clawfs — Long-running Styx/9P filesystem server for Claw.
#
# One persistent Claw brain serving multiple hosts, CLI clients, voice agents,
# UIs, and scheduled background jobs over 9P/Styx.
#
# Usage:
#   clawfs [-D] [-m mntpt] [-d dbpath] [-c llmconn]
#
# Hierarchy (mounted at /n/claw):
#   /ctl                 R: daemon summary; W: reset | model <id> | trim keep <k> | trim <n> | compact [keep]
#   /status              R: Idle | Thinking | Running <cmd> | Error <msg>
#   /meter               R: current FreeHand telemetry line
#   /ask                 W: prompt (close queues turn); R: blocks for reply (shorthand for req/0)
#   /stream              R: live event log stream (blocks for new lines)
#   /memory              W: FTS5 query; R: matching rows from turns_fts
#   /clone               R: allocates private request slot req/<N>, returns <N>
#   /req/<N>/ctl         R: state; W: mode voice|text | reset
#   /req/<N>/prompt      R/W: prompt text (close writer queues turn)
#   /req/<N>/reply       R: blocks until request completes, returns reply
#   /jobs/clone          R: allocates scheduled job slot jobs/<J>, returns <J>
#   /jobs/<J>/ctl        R: job info; W: name <n> | mode shell|llm | cmd <sh> | timeout <s> | every <s> | once <s> | enable | disable | run | remove
#   /jobs/<J>/prompt     R/W: LLM prompt (mode llm) or Inferno sh command (mode shell)
#   /jobs/<J>/output     R: output from last job run
#   /jobs/<J>/status     R: idle | queued | running | ok | error ...
#

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "draw.m";
include "styx.m";
	styx: Styx;
	Tmsg, Rmsg: import styx;
include "styxservers.m";
	styxservers: Styxservers;
	Styxserver, Navigator, Navop, Fid: import styxservers;
	Ebadfid, Enotfound, Eperm, Ebadarg: import styxservers;
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "string.m";
	str: String;
include "json.m";
	json: JSON;
	JValue: import json;
include "sh.m";
	sh: Sh;
include "arg.m";
include "sqlite.m";
	sqlite: Sqlite;

Clawfs: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

# QID types (low 5 bits, max 32)
Qroot, Qctl, Qstatus, Qmeter, Qask, Qstream, Qmemory, Qclone,
Qreqs, Qrdir, Qrctl, Qrprompt, Qrreply,
Qjobs, Qjclone, Qjdir, Qjctl, Qjprompt, Qjoutput, Qjstatus: con iota;

TYPEMASK:  con 16r1F;
SLOTSHIFT: con 5;

# Request / job states
SIdle, SQueued, SRunning, SDone, SError: con iota;
snames := array[] of { "Idle", "Queued", "Running", "Done", "Error" };

# Work item kinds
WReq, WJob, WReset, WModel, WShellJob, WCompact: con iota;

ReqSlot: adt {
	id:        int;
	state:     int;
	voicemode: int;
	prompt:    string;
	reply:     string;
	err:       string;
};

JobSlot: adt {
	id:          int;
	name:        string;
	prompt:      string;
	kind:        string;	# "llm" or "shell"
	timeout_s:   int;	# shell job timeout in seconds (0 = none)
	interval_s:  int;
	oneshot:     int;
	enabled:     int;
	runs:        int;
	next_run_ms: int;
	state:       int;
	output:      string;
	err:         string;
	deleted:     int;
};

Skill: adt {
	name:        string;
	description: string;
	path:        string;
};

ToolCall: adt {
	id:   string;
	name: string;
	args: ref JValue;
};

WorkItem: adt {
	kind:      int;
	id:        int;
	prompt:    string;
	voicemode: int;
};

WorkDone: adt {
	kind:  int;
	id:    int;
	reply: string;
	err:   string;
};

PendingReply: adt {
	tag:    int;
	offset: big;
	count:  int;
	reqid:  int;
};

StreamWaiter: adt {
	tag:   int;
	fid:   int;
	count: int;
};

StreamFid: adt {
	fid: int;
	off: int;
};

# Global configuration & brain state
gctxt:            ref Draw->Context;
user:             string = "clawfs";
mntpt:            string = "";
dbpath:           string = "claw.db";
llmconn:          string = "";
model_name:       string = "";
max_context:      int = 1024*64;
price_prompt:     real = 0.0;
price_completion: real = 0.0;
skills:           list of ref Skill;

# Metering & status (updated by worker, read by serveloop)
start_ms:     int = 0;
turn_count:   int = 0;
cum_in_toks:  int = 0;
cum_out_toks: int = 0;
cum_cost:     real = 0.0;
last_ctx:     int = 0;
brain_status: string = "Idle";

# SQLite state (guarded by dblock)
dbconn:     ref Sqlite->Conn;
dblock:     chan of int;
session_id: int = 0;

# Server tables (owned by serveloop, read by navigator)
reqs:      array of ref ReqSlot;
nreqs:     int = 0;
jobs:      array of ref JobSlot;
njobs:     int = 0;
mem_query: string = "";
mem_res:   string = "";

# Event stream ring buffer (owned by serveloop)
stream_buf: string = "";
STREAM_MAX: con 65536;

mkpath(qt, slot: int): big
{
	return (big slot << SLOTSHIFT) | big (qt & TYPEMASK);
}

qtype(p: big): int
{
	return int (p & big TYPEMASK);
}

qslot(p: big): int
{
	return int (p >> SLOTSHIFT);
}

nomod(p: string)
{
	sys->fprint(sys->fildes(2), "clawfs: cannot load %s: %r\n", p);
	raise "fail:load";
}

init(ctxt: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	sys->pctl(Sys->NEWPGRP, nil);
	gctxt = ctxt;

	styx = load Styx Styx->PATH;
	if(styx == nil) nomod(Styx->PATH);
	styxservers = load Styxservers Styxservers->PATH;
	if(styxservers == nil) nomod(Styxservers->PATH);
	bufio = load Bufio Bufio->PATH;
	if(bufio == nil) nomod(Bufio->PATH);
	str = load String String->PATH;
	if(str == nil) nomod(String->PATH);
	json = load JSON JSON->PATH;
	if(json == nil) nomod(JSON->PATH);
	sh = load Sh Sh->PATH;
	if(sh == nil) nomod(Sh->PATH);
	arg := load Arg Arg->PATH;
	if(arg == nil) nomod(Arg->PATH);
	sqlite = load Sqlite Sqlite->PATH;

	styx->init();
	styxservers->init(styx);
	json->init(bufio);

	start_ms = sys->millisec();
	dblock = chan[1] of int;
	dblock <-= 1;

	arg->init(args);
	arg->setusage("clawfs [-D] [-m mntpt] [-d dbpath] [-c llmconn]");
	while((o := arg->opt()) != 0)
		case o {
		'D' =>	styxservers->traceset(1);
		'm' =>	mntpt = arg->earg();
		'd' =>	dbpath = arg->earg();
		'c' =>	llmconn = arg->earg();
		* =>	arg->usage();
		}
	if(arg->argv() != nil)
		arg->usage();

	u := readfile("/dev/user");
	if(u != nil)
		user = u;

	if(llmconn == "") {
		cfd := sys->open("/n/llm/clone", Sys->OREAD);
		if(cfd == nil) {
			sys->fprint(sys->fildes(2), "clawfs: cannot open /n/llm/clone: %r\n");
			raise "fail:nollm";
		}
		buf := array[32] of byte;
		n := sys->read(cfd, buf, len buf);
		if(n <= 0) {
			sys->fprint(sys->fildes(2), "clawfs: cannot read /n/llm/clone\n");
			raise "fail:nollm";
		}
		llmconn = trimws(string buf[0:n]);
	}

	fetch_info();
	load_skills();
	db_init();

	reqs = array[16] of ref ReqSlot;
	allocreq();	# slot 0 backs /ask shorthand

	jobs = array[16] of ref JobSlot;
	load_jobs_from_db();

	setup_llm_session();

	workch := chan of ref WorkItem;
	donech := chan of ref WorkDone;
	evch := chan[32] of string;
	tickch := chan of int;

	spawn worker(workch, donech, evch);
	spawn ticker(tickch);

	navops := chan of ref Navop;
	spawn navigator(navops);

	if(mntpt != "") {
		fds := array[2] of ref Sys->FD;
		if(sys->pipe(fds) < 0) {
			sys->fprint(sys->fildes(2), "clawfs: pipe: %r\n");
			raise "fail:pipe";
		}
		(tchan, srv) := Styxserver.new(fds[0], Navigator.new(navops), mkpath(Qroot, 0));
		fds[0] = nil;
		pidc := chan of int;
		spawn serveloop(tchan, srv, pidc, navops, workch, donech, evch, tickch);
		<-pidc;
		if(sys->mount(fds[1], nil, mntpt, Sys->MREPL|Sys->MCREATE, nil) < 0) {
			sys->fprint(sys->fildes(2), "clawfs: mount on %s: %r\n", mntpt);
			raise "fail:mount";
		}
	} else {
		(tchan, srv) := Styxserver.new(sys->fildes(0), Navigator.new(navops), mkpath(Qroot, 0));
		serveloop(tchan, srv, nil, navops, workch, donech, evch, tickch);
	}
}

# --- Helpers ------------------------------------------------------------

trimws(s: string): string
{
	while(len s > 0 && (s[0] == ' ' || s[0] == '\t' || s[0] == '\n' || s[0] == '\r'))
		s = s[1:];
	while(len s > 0 && (s[len s - 1] == ' ' || s[len s - 1] == '\t' || s[len s - 1] == '\n' || s[len s - 1] == '\r'))
		s = s[:len s - 1];
	return s;
}

readfile(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return nil;
	buf := array[256] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return nil;
	return trimws(string buf[0:n]);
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

killgrp(pid: int)
{
	fd := sys->open(sprint("/prog/%d/ctl", pid), Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "killgrp");
}

# --- Slots --------------------------------------------------------------

allocreq(): ref ReqSlot
{
	id := nreqs++;
	if(id >= len reqs) {
		nr := array[len reqs * 2] of ref ReqSlot;
		nr[0:] = reqs;
		reqs = nr;
	}
	r := ref ReqSlot(id, SIdle, 0, "", "", nil);
	reqs[id] = r;
	return r;
}

getreq(id: int): ref ReqSlot
{
	if(id < 0 || id >= nreqs)
		return nil;
	return reqs[id];
}

allocjob(): ref JobSlot
{
	id := njobs++;
	if(id >= len jobs) {
		nj := array[len jobs * 2] of ref JobSlot;
		nj[0:] = jobs;
		jobs = nj;
	}
	j := ref JobSlot(id, sprint("job%d", id), "", "llm", 30, 0, 0, 0, 0, 0, SIdle, "", nil, 0);
	jobs[id] = j;
	db_save_job(j);
	return j;
}

getjob(id: int): ref JobSlot
{
	if(id < 0 || id >= njobs)
		return nil;
	j := jobs[id];
	if(j == nil || j.deleted)
		return nil;
	return j;
}

active_job_count(): int
{
	c := 0;
	for(i := 0; i < njobs; i++)
		if(jobs[i] != nil && !jobs[i].deleted)
			c++;
	return c;
}

# --- Metadata & Skills --------------------------------------------------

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
	if(len content >= 4 && content[0:4] == "---\n") {
		(head, tail) := str->splitstrl(content[4:], "\n---\n");
		if(tail != nil && len tail > 0) {
			(nil, lines) := sys->tokenize(head, "\n");
			for(; lines != nil; lines = tl lines) {
				(k, vr) := str->splitstrl(hd lines, ":");
				if(vr != nil && len vr > 1) {
					v := trimws(vr[1:]);
					if(k == "name" && len v > 0)
						name = v;
					else if(k == "description")
						desc = v;
				}
			}
		}
	}
	return ref Skill(name, desc, path);
}

# --- SQLite3 + FTS5 Persistence -----------------------------------------

db_exec_locked(sql: string): int
{
	if(dbconn == nil)
		return 0;
	(stmt, rc) := sqlite->prepare(dbconn, sql);
	if(rc != Sqlite->OK || stmt == nil)
		return 0;
	src := sqlite->step(stmt);
	sqlite->finalize(stmt);
	return src == Sqlite->DONE || src == Sqlite->ROW;
}

db_init()
{
	if(sqlite == nil)
		return;
	<-dblock;
	(conn, rc) := sqlite->open(dbpath);
	if(rc != Sqlite->OK || conn == nil) {
		sys->fprint(sys->fildes(2), "clawfs: sqlite open %s failed (rc=%d)\n", dbpath, rc);
		dblock <-= 1;
		return;
	}
	dbconn = conn;

	db_exec_locked(
		"CREATE TABLE IF NOT EXISTS sessions (" +
		"id INTEGER PRIMARY KEY AUTOINCREMENT, " +
		"started_ms INTEGER, model TEXT, llmconn TEXT, mode TEXT)"
	);
	db_exec_locked(
		"CREATE TABLE IF NOT EXISTS turns (" +
		"id INTEGER PRIMARY KEY AUTOINCREMENT, " +
		"session_id INTEGER, turn_index INTEGER, ts_ms INTEGER, " +
		"role TEXT, content TEXT, tool_calls TEXT, tool_call_id TEXT, " +
		"finish_reason TEXT, elapsed_ms INTEGER, est_tokens INTEGER, est_cost REAL)"
	);
	db_exec_locked(
		"CREATE VIRTUAL TABLE IF NOT EXISTS turns_fts USING fts5(" +
		"role, content, tool_calls, content='turns', content_rowid='id')"
	);
	db_exec_locked(
		"CREATE TRIGGER IF NOT EXISTS turns_ai AFTER INSERT ON turns BEGIN " +
		"INSERT INTO turns_fts(rowid, role, content, tool_calls) " +
		"VALUES (new.id, new.role, new.content, new.tool_calls); END"
	);
	db_exec_locked(
		"CREATE TABLE IF NOT EXISTS jobs (" +
		"id INTEGER PRIMARY KEY, name TEXT, prompt TEXT, " +
		"kind TEXT DEFAULT 'llm', timeout_s INTEGER DEFAULT 30, " +
		"interval_s INTEGER, oneshot INTEGER, enabled INTEGER, " +
		"runs INTEGER, output TEXT, err TEXT)"
	);
	# Idempotent migrations for pre-existing claw.db databases
	db_exec_locked("ALTER TABLE jobs ADD COLUMN kind TEXT DEFAULT 'llm'");
	db_exec_locked("ALTER TABLE jobs ADD COLUMN timeout_s INTEGER DEFAULT 30");

	(stmt, prc) := sqlite->prepare(dbconn,
		"INSERT INTO sessions (started_ms, model, llmconn, mode) VALUES (?, ?, ?, ?)");
	if(prc == Sqlite->OK && stmt != nil) {
		sqlite->bind_int(stmt, 1, start_ms);
		sqlite->bind_text(stmt, 2, model_name);
		sqlite->bind_text(stmt, 3, llmconn);
		sqlite->bind_text(stmt, 4, "clawfs");
		sqlite->step(stmt);
		sqlite->finalize(stmt);
	}
	(qstmt, qrc) := sqlite->prepare(dbconn, "SELECT last_insert_rowid()");
	if(qrc == Sqlite->OK && qstmt != nil) {
		if(sqlite->step(qstmt) == Sqlite->ROW)
			session_id = sqlite->column_int(qstmt, 0);
		sqlite->finalize(qstmt);
	}
	dblock <-= 1;
}

db_log_turn(turn_idx: int, role, content, tool_calls, tool_call_id, finish_reason: string, elapsed_ms, est_toks: int, cost: real)
{
	if(dbconn == nil)
		return;
	<-dblock;
	(stmt, rc) := sqlite->prepare(dbconn,
		"INSERT INTO turns (session_id, turn_index, ts_ms, role, content, tool_calls, tool_call_id, finish_reason, elapsed_ms, est_tokens, est_cost) " +
		"VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)");
	if(rc == Sqlite->OK && stmt != nil) {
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
	dblock <-= 1;
}

db_save_job(j: ref JobSlot)
{
	if(dbconn == nil || j == nil)
		return;
	<-dblock;
	if(j.deleted) {
		(stmt, rc) := sqlite->prepare(dbconn, "DELETE FROM jobs WHERE id = ?");
		if(rc == Sqlite->OK && stmt != nil) {
			sqlite->bind_int(stmt, 1, j.id);
			sqlite->step(stmt);
			sqlite->finalize(stmt);
		}
	} else {
		(stmt, rc) := sqlite->prepare(dbconn,
			"INSERT OR REPLACE INTO jobs (id, name, prompt, kind, timeout_s, interval_s, oneshot, enabled, runs, output, err) " +
			"VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)");
		if(rc == Sqlite->OK && stmt != nil) {
			k := j.kind;
			if(k == nil || k == "") k = "llm";
			sqlite->bind_int(stmt, 1, j.id);
			sqlite->bind_text(stmt, 2, j.name);
			sqlite->bind_text(stmt, 3, j.prompt);
			sqlite->bind_text(stmt, 4, k);
			sqlite->bind_int(stmt, 5, j.timeout_s);
			sqlite->bind_int(stmt, 6, j.interval_s);
			sqlite->bind_int(stmt, 7, j.oneshot);
			sqlite->bind_int(stmt, 8, j.enabled);
			sqlite->bind_int(stmt, 9, j.runs);
			sqlite->bind_text(stmt, 10, j.output);
			e := j.err;
			if(e == nil) e = "";
			sqlite->bind_text(stmt, 11, e);
			sqlite->step(stmt);
			sqlite->finalize(stmt);
		}
	}
	dblock <-= 1;
}

load_jobs_from_db()
{
	if(dbconn == nil)
		return;
	<-dblock;
	(stmt, rc) := sqlite->prepare(dbconn,
		"SELECT id, name, prompt, kind, timeout_s, interval_s, oneshot, enabled, runs, output, err FROM jobs ORDER BY id");
	if(rc == Sqlite->OK && stmt != nil) {
		now := sys->millisec();
		while(sqlite->step(stmt) == Sqlite->ROW) {
			id := sqlite->column_int(stmt, 0);
			name := sqlite->column_text(stmt, 1);
			prompt := sqlite->column_text(stmt, 2);
			kind := sqlite->column_text(stmt, 3);
			tmo := sqlite->column_int(stmt, 4);
			iv := sqlite->column_int(stmt, 5);
			os := sqlite->column_int(stmt, 6);
			en := sqlite->column_int(stmt, 7);
			runs := sqlite->column_int(stmt, 8);
			out := sqlite->column_text(stmt, 9);
			err := sqlite->column_text(stmt, 10);
			if(name == nil) name = sprint("job%d", id);
			if(prompt == nil) prompt = "";
			if(kind != "shell") kind = "llm";
			if(tmo < 0) tmo = 30;
			if(out == nil) out = "";
			if(err == "") err = nil;
			while(id >= len jobs) {
				nj := array[len jobs * 2] of ref JobSlot;
				nj[0:] = jobs;
				jobs = nj;
			}
			nxt := 0;
			if(en && iv > 0)
				nxt = now + iv * 1000;
			jobs[id] = ref JobSlot(id, name, prompt, kind, tmo, iv, os, en, runs, nxt, SIdle, out, err, 0);
			if(id >= njobs)
				njobs = id + 1;
		}
		sqlite->finalize(stmt);
	}
	dblock <-= 1;
}

db_search_memory(query: string): string
{
	if(dbconn == nil)
		return "sqlite unavailable\n";
	q := trimws(query);
	if(q == "")
		return "";
	<-dblock;
	out := "";
	(stmt, rc) := sqlite->prepare(dbconn,
		"SELECT rowid, role, snippet(turns_fts, 1, '[', ']', '...', 16) " +
		"FROM turns_fts WHERE turns_fts MATCH ? ORDER BY bm25(turns_fts) LIMIT 20");
	if(rc != Sqlite->OK || stmt == nil) {
		dblock <-= 1;
		return sprint("fts5 query error (rc=%d)\n", rc);
	}
	sqlite->bind_text(stmt, 1, q);
	while(sqlite->step(stmt) == Sqlite->ROW) {
		rid := sqlite->column_int(stmt, 0);
		role := sqlite->column_text(stmt, 1);
		snip := sqlite->column_text(stmt, 2);
		if(role == nil) role = "";
		if(snip == nil) snip = "";
		out += sprint("%d\t%s\t%s\n", rid, role, snip);
	}
	sqlite->finalize(stmt);
	dblock <-= 1;
	return out;
}

# --- LLM Brain (FreeHand single-tool loop) ------------------------------

build_system_prompt(): string
{
	(soul, err) := read_all("/lib/claw/SOUL.md");
	if(err != nil || soul == nil || len soul == 0)
		(soul, err) = read_all("./SOUL.md");
	if(err != nil || soul == nil || len soul == 0) {
		soul =
			"You are Claw, a long-running coding and systems agent on Inferno OS. You run inside a minimal framework: one loop that sends this conversation to you, executes the tools you call, and appends their results. Nothing else is decided for you. How you approach the task, how you use your context, and so on are all yours to manage. We do not restrict how you complete the task; your goal is to complete it as efficiently and accurately as possible, giving it your best effort.\n\n" +
			"Tool: `shell` (Inferno `sh`; use single quotes `'...'` for strings containing `=` or `#`). Every service and device in Inferno (`/mnt/registry`, `/n/*`, `/lib`, `/man`) is a file in the 9P namespace. You may set an optional `timeout` per command and write or compile any scripts or Limbo tools you need.";
	}

	runtime := sprint(
		"\n\nYou are running as the persistent `clawfs` daemon (mounted at /n/claw) serving multiple hosts and scheduled background jobs.\n" +
		"- Your editable live context is stored in /n/llm/%s/messages/ (numbered turn dirs 0, 1, ... containing role, content, tool_calls, tool_call_id) and /n/llm/%s/system. You can edit any turn's content file to shorten or reorganize it, delete turns with `rm /n/llm/%s/messages/<n>`, or drop oldest turns with `echo 'trim keep N' > /n/llm/%s/ctl`; whatever is in /n/llm/%s/messages/ is what gets sent next. Good context management reduces overhead and keeps you focused.\n" +
		"- Persistent memory & transcript (SQLite3 + FTS5): %s (tables: sessions, turns, turns_fts, jobs), searchable with `sqlite3 %s \"SELECT rowid, role, content FROM turns_fts WHERE turns_fts MATCH '...' ORDER BY bm25(turns_fts) LIMIT 10\"`.\n" +
		"- Scheduled jobs live in /n/claw/jobs/ (`clone`, `<J>/ctl` accepting `name`, `mode shell|llm`, `cmd <sh command>`, `timeout <secs>`, `every <secs>`, `once <secs>`, `enable`, `disable`, `run`, `remove`, and `<J>/prompt`). Prefer `mode shell` (runs Inferno sh directly with zero LLM calls and zero context growth) for polling, watchers, and periodic scripts; only use `mode llm` when LLM reasoning is genuinely needed on every tick.\n\n" +
		"After each turn the framework appends one line with the turn number, current context size, cumulative tokens and cost so far, and elapsed time. When the task is done, reply without calling a tool: that reply ends the task, so say what was produced and where.",
		llmconn, llmconn, llmconn, llmconn, llmconn, dbpath, dbpath
	);

	idx := "";
	if(skills != nil) {
		idx = "\n\nReference guides in /lib/claw/skills/ (read with `cat` when relevant):\n";
		for(ss := skills; ss != nil; ss = tl ss) {
			sk := hd ss;
			idx += sprint("- %s — %s\n", sk.path, sk.description);
		}
	}

	return soul + runtime + idx;
}

native_tools_md(): string
{
	return
		"# shell\n" +
		"Execute an Inferno sh command in the current 9P namespace and return combined stdout and stderr. " +
		"Use single quotes '...' for strings containing '=' or '#'.\n" +
		"```json\n" +
		"{\"type\":\"object\"," +
		"\"properties\":{" +
		"\"command\":{\"type\":\"string\",\"description\":\"Inferno sh command to execute\"}," +
		"\"timeout\":{\"type\":\"integer\",\"description\":\"Optional timeout in seconds; 0 = no timeout\"}" +
		"},\"required\":[\"command\"]}\n" +
		"```\n";
}

setup_llm_session()
{
	base := sprint("/n/llm/%s", llmconn);
	write_full(base + "/ctl", "reset");
	write_full(base + "/system", build_system_prompt());
	write_full(base + "/tools", native_tools_md());
	last_ctx = estimate_context_tokens();
}

estimate_context_tokens(): int
{
	base := sprint("/n/llm/%s", llmconn);
	chars := 0;
	(sp, nil) := read_all(base + "/system");
	if(sp != nil)
		chars += len sp;
	mdir := base + "/messages";
	fd := sys->open(mdir, Sys->OREAD);
	if(fd == nil)
		return chars / 4;
	for(;;) {
		(n, a) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < len a; i++) {
			nm := a[i].name;
			if(nm == "clone")
				continue;
			(c, nil) := read_all(mdir + "/" + nm + "/content");
			if(c != nil)
				chars += len c + 24;
			(tc, nil) := read_all(mdir + "/" + nm + "/tool_calls");
			if(tc != nil)
				chars += len tc;
		}
	}
	return chars / 4;
}

format_meter(ctx_toks: int): string
{
	elapsed_s := real (sys->millisec() - start_ms) / 1000.0;
	pct := 0;
	if(max_context > 0)
		pct = (ctx_toks * 100) / max_context;
	return sprint("[turn=%d ctx=~%d/%d (%d%%) tok=~%din+%dout cost=~$%.5f elapsed=%.1fs]",
		turn_count, ctx_toks, max_context, pct, cum_in_toks, cum_out_toks, cum_cost, elapsed_s);
}

next_free_turn(): int
{
	mdir := sprint("/n/llm/%s/messages", llmconn);
	fd := sys->open(mdir, Sys->OREAD);
	if(fd == nil)
		return 0;
	used := array[64] of { * => 0 };
	for(;;) {
		(n, a) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < len a; i++) {
			nm := a[i].name;
			if(nm == "clone")
				continue;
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
		if(!used[i])
			return i;
	return len used;
}

alloc_turn(): int
{
	cfd := sys->open(sprint("/n/llm/%s/messages/clone", llmconn), Sys->OREAD);
	if(cfd == nil)
		return -1;
	buf := array[16] of byte;
	n := sys->read(cfd, buf, len buf);
	if(n <= 0)
		return -1;
	return int trimws(string buf[0:n]);
}

write_field(turn: int, field, value: string): int
{
	return write_full(sprint("/n/llm/%s/messages/%d/%s", llmconn, turn, field), value) == nil;
}

read_field(turn: int, field: string): string
{
	(s, nil) := read_all(sprint("/n/llm/%s/messages/%d/%s", llmconn, turn, field));
	if(s == nil)
		return "";
	return s;
}

read_field_err(turn: int, field: string): (string, string)
{
	(s, err) := read_all(sprint("/n/llm/%s/messages/%d/%s", llmconn, turn, field));
	if(err != nil)
		return ("", err);
	if(s == nil)
		return ("", nil);
	return (s, nil);
}

emit_event(evch: chan of string, line: string)
{
	alt {
	evch <-= line => ;
	* => ;
	}
}

list_turn_ids(): array of int
{
	mdir := sprint("/n/llm/%s/messages", llmconn);
	fd := sys->open(mdir, Sys->OREAD);
	if(fd == nil)
		return array[0] of int;
	ids := array[64] of int;
	cnt := 0;
	for(;;) {
		(n, a) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < len a; i++) {
			nm := a[i].name;
			if(nm == "clone")
				continue;
			idx := int nm;
			if(idx >= 0 && string idx == nm) {
				if(cnt >= len ids) {
					nids := array[len ids * 2] of int;
					nids[0:] = ids;
					ids = nids;
				}
				ids[cnt++] = idx;
			}
		}
	}
	res := ids[0:cnt];
	# Insertion sort ascending
	for(i := 1; i < len res; i++) {
		k := res[i];
		j := i - 1;
		while(j >= 0 && res[j] > k) {
			res[j+1] = res[j];
			j--;
		}
		res[j+1] = k;
	}
	return res;
}

compact_context(keep: int, evch: chan of string): string
{
	if(keep < 0)
		keep = 0;
	ids := list_turn_ids();
	if(len ids <= keep || len ids <= 2) {
		emit_event(evch, sprint("[clawfs] compact: %d turns <= keep %d (nothing to compact)\n", len ids, keep));
		return nil;
	}
	before_ctx := estimate_context_tokens();
	cut := len ids - keep;
	# Avoid splitting an assistant(tool_calls) / tool turn sequence
	while(cut < len ids && read_field(ids[cut], "role") == "tool")
		cut++;
	if(cut <= 0) {
		emit_event(evch, "[clawfs] compact: no compactable turn boundary\n");
		return nil;
	}
	keep_actual := len ids - cut;

	# Build condensed transcript of turns [0..cut-1]
	transcript := "";
	(prev_sys, nil) := read_all(sprint("/n/llm/%s/system", llmconn));
	marker := "\n\n## Compacted Prior Context\n";
	(base_sys, existing_mem) := str->splitstrl(prev_sys, marker);
	if(existing_mem != nil && len existing_mem > len marker)
		transcript += "[previous compacted memory]\n" + existing_mem[len marker:] + "\n\n";

	for(i := 0; i < cut; i++) {
		tid := ids[i];
		role := trimws(read_field(tid, "role"));
		body := trimws(read_field(tid, "content"));
		if(len body > 1200)
			body = body[:1200] + "... [truncated]";
		if(body != "")
			transcript += sprint("[%d %s] %s\n", tid, role, body);
		if(len transcript > 32000) {
			transcript = transcript[:32000] + "\n... [transcript truncated]\n";
			break;
		}
	}

	# Summarize via a temporary /n/llm/clone slot
	cfd := sys->open("/n/llm/clone", Sys->OREAD);
	if(cfd == nil)
		return sprint("compact: open /n/llm/clone: %r");
	buf := array[32] of byte;
	n := sys->read(cfd, buf, len buf);
	if(n <= 0)
		return "compact: read /n/llm/clone failed";
	tmpconn := trimws(string buf[0:n]);
	tbase := sprint("/n/llm/%s", tmpconn);
	if(model_name != "")
		write_full(tbase + "/ctl", "model " + model_name);
	write_full(tbase + "/system",
		"You are a conversation memory compactor. Produce a concise, factual summary of the conversation below " +
		"(bullet points, max ~350 words) preserving key user goals, decisions, file paths, commands run, bugs fixed, " +
		"facts discovered, and any open tasks. Output only the summary.");

	mcfd := sys->open(tbase + "/messages/clone", Sys->OREAD);
	if(mcfd == nil) {
		write_full(tbase + "/ctl", "reset");
		return sprint("compact: open %s/messages/clone: %r", tbase);
	}
	mbuf := array[16] of byte;
	mn := sys->read(mcfd, mbuf, len mbuf);
	if(mn <= 0) {
		write_full(tbase + "/ctl", "reset");
		return "compact: alloc temp turn failed";
	}
	ut := int trimws(string mbuf[0:mn]);
	write_full(sprint("%s/messages/%d/role", tbase, ut), "user");
	write_full(sprint("%s/messages/%d/content", tbase, ut), "Compact this conversation history:\n\n" + transcript);

	serr := write_full(tbase + "/ctl", "send");
	if(serr != nil) {
		write_full(tbase + "/ctl", "reset");
		return "compact: send: " + serr;
	}
	(finish, ferr) := read_all(sprint("%s/messages/%d/finish_reason", tbase, ut + 1));
	(summary, serr2) := read_all(sprint("%s/messages/%d/content", tbase, ut + 1));
	write_full(tbase + "/ctl", "reset");
	if(ferr != nil || serr2 != nil || trimws(finish) == "error" || trimws(summary) == "")
		return "compact: summarization failed";

	summary = trimws(summary);
	# Update system prompt with compacted memory block and trim older turns
	if(base_sys == nil || base_sys == "")
		base_sys = build_system_prompt();
	write_full(sprint("/n/llm/%s/system", llmconn), base_sys + marker + summary + "\n");
	terr := write_full(sprint("/n/llm/%s/ctl", llmconn), sprint("trim keep %d", keep_actual));
	if(terr != nil)
		return "compact: trim keep: " + terr;

	last_ctx = estimate_context_tokens();
	db_log_turn(-1, "system", "[compact] " + summary, "", "", "compact", 0, last_ctx, cum_cost);
	emit_event(evch, sprint("[clawfs] compacted %d older turns (kept %d); ctx ~%d -> ~%d tokens\n",
		cut, keep_actual, before_ctx, last_ctx));
	return nil;
}

worker(workch: chan of ref WorkItem, donech: chan of ref WorkDone, evch: chan of string)
{
	for(;;) {
		wi := <-workch;
		if(wi == nil)
			return;
		if(wi.kind == WReset) {
			setup_llm_session();
			brain_status = "Idle";
			emit_event(evch, "[clawfs] context reset\n");
			donech <-= ref WorkDone(WReset, 0, "ok", nil);
			continue;
		}
		if(wi.kind == WModel) {
			err := write_full(sprint("/n/llm/%s/ctl", llmconn), "model " + wi.prompt);
			if(err == nil)
				model_name = wi.prompt;
			emit_event(evch, sprint("[clawfs] model -> %s\n", model_name));
			donech <-= ref WorkDone(WModel, 0, model_name, err);
			continue;
		}
		if(wi.kind == WCompact) {
			brain_status = "Compacting";
			err := compact_context(wi.id, evch);
			if(err != nil) {
				brain_status = "Error " + err;
				emit_event(evch, sprint("[clawfs] compact ERROR: %s\n", err));
			} else {
				brain_status = "Idle";
			}
			donech <-= ref WorkDone(WCompact, 0, "ok", err);
			continue;
		}

		tag := sprint("req/%d", wi.id);
		if(wi.kind == WJob)
			tag = sprint("job/%d", wi.id);
		emit_event(evch, sprint("[%s] > %s\n", tag, wi.prompt));

		prompt := wi.prompt;
		if(wi.voicemode)
			prompt += "\n\n(Voice mode: run any shell commands needed first, then give your final reply as 1 to 3 concise plain spoken sentences with no markdown, asterisks, or bullet points.)";

		brain_status = "Thinking";
		ut := alloc_turn();
		if(ut < 0) {
			brain_status = "Error";
			donech <-= ref WorkDone(wi.kind, wi.id, "", "could not allocate llmfs turn");
			continue;
		}
		write_field(ut, "role", "user");
		write_field(ut, "content", prompt);
		turn_count++;
		db_log_turn(ut, "user", prompt, "", "", "", 0, len prompt / 4, cum_cost);

		final_reply := "";
		final_err: string = nil;

		for(;;) {
			brain_status = "Thinking";
			t0 := sys->millisec();
			prompt_toks := estimate_context_tokens();
			asst := next_free_turn();
			serr := write_full(sprint("/n/llm/%s/ctl", llmconn), "send");
			if(serr != nil) {
				final_err = "ctl send: " + serr;
				break;
			}
			(finish, ferr) := read_field_err(asst, "finish_reason");
			if(ferr != nil || finish == "error") {
				if(ferr != nil)
					final_err = "llmfs: " + ferr;
				else
					final_err = "llmfs api error";
				sys->remove(sprint("/n/llm/%s/messages/%d", llmconn, asst));
				dt := sys->millisec() - t0;
				db_log_turn(asst, "assistant", "", "", "", "error: " + final_err, dt, last_ctx, cum_cost);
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
			last_ctx = estimate_context_tokens();
			db_log_turn(asst, "assistant", content, tc_text, "", finish, dt, last_ctx, cum_cost);

			if(finish == "tool_calls") {
				(calls, perr) := parse_tool_calls(tc_text);
				if(perr != nil) {
					final_err = "tool_calls parse: " + perr;
					break;
				}
				for(cl := calls; cl != nil; cl = tl cl) {
					call := hd cl;
					cmd := get_string_arg(call.args, "command");
					timeout := get_int_arg(call.args, "timeout", 0);
					brain_status = "Running " + cmd;
					emit_event(evch, sprint("[%s][shell] %s\n", tag, cmd));
					t1 := sys->millisec();
					res := "";
					if(call.name == "shell" && cmd != nil)
						res = tool_shell(gctxt, cmd, timeout);
					else
						res = sprint("Error: only `shell` tool is available (got %q)", call.name);
					res_dt := sys->millisec() - t1;
					last_ctx = estimate_context_tokens();
					meter := format_meter(last_ctx);
					emit_event(evch, sprint("[%s] %s\n", tag, meter));

					tt := alloc_turn();
					if(tt < 0) {
						final_err = "could not allocate tool turn";
						break;
					}
					write_field(tt, "role", "tool");
					write_field(tt, "tool_call_id", call.id);
					write_field(tt, "content", res + "\n" + meter);
					turn_count++;
					db_log_turn(tt, "tool", res, "", call.id, "", res_dt, estimate_context_tokens(), cum_cost);
				}
				if(final_err != nil)
					break;
				continue;
			}

			final_reply = content;
			break;
		}

		if(final_err != nil) {
			brain_status = "Error " + final_err;
			emit_event(evch, sprint("[%s] ERROR: %s\n", tag, final_err));
		} else {
			brain_status = "Idle";
			emit_event(evch, sprint("[%s] < %s\n[%s] %s\n", tag, final_reply, tag, format_meter(last_ctx)));
		}
		donech <-= ref WorkDone(wi.kind, wi.id, final_reply, final_err);
	}
}

ticker(tickch: chan of int)
{
	for(;;) {
		sys->sleep(1000);
		alt {
		tickch <-= sys->millisec() => ;
		* => ;
		}
	}
}

# --- Tool Execution -----------------------------------------------------

tool_shell_exec(ctxt: ref Draw->Context, cmd: string, timeout: int): (string, string)
{
	tmp := sprint("/tmp/clawfs_sh_%d_%d", sys->pctl(0, nil), sys->millisec());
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
		r := <-done =>
			res = r;
		<-timer =>
			killgrp(cpid);
			sys->remove(tmp);
			return ("", sprint("command timed out after %ds", timeout));
		}
	}

	(output, rerr) := read_all(tmp);
	sys->remove(tmp);
	if(rerr != nil || output == nil)
		output = "";
	return (output, res);
}

tool_shell(ctxt: ref Draw->Context, cmd: string, timeout: int): string
{
	(output, res) := tool_shell_exec(ctxt, cmd, timeout);
	if(res != nil) {
		if(len output == 0)
			return "Error: " + res;
		return "Exit Status: " + res + "\n" + output;
	}
	if(len output == 0)
		return "(no output)";
	return output;
}

run_shell_job(jid: int, cmd: string, timeout: int, donech: chan of ref WorkDone, evch: chan of string)
{
	(output, err) := tool_shell_exec(gctxt, cmd, timeout);
	trimmed := trimws(output);
	if(err != nil)
		emit_event(evch, sprint("[job/%d][sh] ERROR: %s\n", jid, err));
	else if(trimmed != "")
		emit_event(evch, sprint("[job/%d][sh] %s\n", jid, trimmed));
	donech <-= ref WorkDone(WShellJob, jid, output, err);
}

run_shell(ctxt: ref Draw->Context, cmd: string, pidc: chan of int, done: chan of string)
{
	pidc <-= sys->pctl(Sys->NEWPGRP, nil);
	done <-= sh->system(ctxt, cmd);
}

timer_fn(ms: int, c: chan of int)
{
	sys->sleep(ms);
	c <-= 1;
}

parse_tool_calls(s: string): (list of ref ToolCall, string)
{
	if(s == "")
		return (nil, "empty tool_calls");
	rb := bufio->aopen(array of byte s);
	if(rb == nil)
		return (nil, "bufio aopen failed");
	(jv, jerr) := json->readjson(rb);
	if(jerr != nil)
		return (nil, jerr);
	if(jv == nil || !jv.isarray())
		return (nil, "tool_calls not an array");
	out: list of ref ToolCall;
	pick av := jv {
	Array =>
		for(i := 0; i < len av.a; i++) {
			el := av.a[i];
			if(el == nil)
				continue;
			id := get_string_arg(el, "id");
			fn_obj := el.get("function");
			if(fn_obj == nil)
				continue;
			name := get_string_arg(fn_obj, "name");
			args_text := get_string_arg(fn_obj, "arguments");
			args: ref JValue;
			if(args_text != nil && args_text != "") {
				ab := bufio->aopen(array of byte args_text);
				if(ab != nil) {
					(av2, aerr) := json->readjson(ab);
					if(aerr == nil)
						args = av2;
				}
			}
			if(args == nil)
				args = json->jvobject(nil);
			out = ref ToolCall(id, name, args) :: out;
		}
	}
	rev: list of ref ToolCall;
	for(; out != nil; out = tl out)
		rev = hd out :: rev;
	return (rev, nil);
}

get_string_arg(args: ref JValue, name: string): string
{
	if(args == nil)
		return nil;
	v := args.get(name);
	if(v != nil && v.isstring()) {
		pick sval := v {
		String =>	return sval.s;
		}
	}
	return nil;
}

get_int_arg(args: ref JValue, name: string, dflt: int): int
{
	if(args == nil)
		return dflt;
	v := args.get(name);
	if(v == nil)
		return dflt;
	if(v.isint()) {
		pick iv := v {
		Int =>	return int iv.value;
		}
	}
	if(v.isstring()) {
		pick sv := v {
		String =>
			(i, rest) := str->toint(sv.s, 10);
			if(len rest < len sv.s)
				return i;
		}
	}
	return dflt;
}

# --- Styx Directory / Navigator -----------------------------------------

mkdir(qid: Sys->Qid, name: string, length: big, perm: int): ref Sys->Dir
{
	d := ref sys->zerodir;
	d.qid = qid;
	if(qid.qtype & Sys->QTDIR)
		perm |= Sys->DMDIR;
	d.mode = perm;
	d.name = name;
	d.uid = user;
	d.gid = user;
	d.length = length;
	return d;
}

rootfiles := array[] of {
	(Qctl,    "ctl",    8r666, Sys->QTFILE),
	(Qstatus, "status", 8r444, Sys->QTFILE),
	(Qmeter,  "meter",  8r444, Sys->QTFILE),
	(Qask,    "ask",    8r666, Sys->QTFILE),
	(Qstream, "stream", 8r444, Sys->QTFILE),
	(Qmemory, "memory", 8r666, Sys->QTFILE),
	(Qclone,  "clone",  8r444, Sys->QTFILE),
	(Qreqs,   "req",    8r555, Sys->QTDIR),
	(Qjobs,   "jobs",   8r555, Sys->QTDIR),
};

reqfiles := array[] of {
	(Qrctl,    "ctl",    8r666),
	(Qrprompt, "prompt", 8r666),
	(Qrreply,  "reply",  8r444),
};

jobfiles := array[] of {
	(Qjctl,    "ctl",    8r666),
	(Qjprompt, "prompt", 8r666),
	(Qjoutput, "output", 8r444),
	(Qjstatus, "status", 8r444),
};

dirgen(p: big): (ref Sys->Dir, string)
{
	t := qtype(p);
	s := qslot(p);
	case t {
	Qroot =>   return (mkdir(Sys->Qid(p, 0, Sys->QTDIR), ".", big 0, 8r555), nil);
	Qctl =>    return (mkdir(Sys->Qid(p, 0, Sys->QTFILE), "ctl", big 0, 8r666), nil);
	Qstatus => return (mkdir(Sys->Qid(p, 0, Sys->QTFILE), "status", big 0, 8r444), nil);
	Qmeter =>  return (mkdir(Sys->Qid(p, 0, Sys->QTFILE), "meter", big 0, 8r444), nil);
	Qask =>    return (mkdir(Sys->Qid(p, 0, Sys->QTFILE), "ask", big 0, 8r666), nil);
	Qstream => return (mkdir(Sys->Qid(p, 0, Sys->QTFILE), "stream", big 0, 8r444), nil);
	Qmemory => return (mkdir(Sys->Qid(p, 0, Sys->QTFILE), "memory", big 0, 8r666), nil);
	Qclone =>  return (mkdir(Sys->Qid(p, 0, Sys->QTFILE), "clone", big 0, 8r444), nil);
	Qreqs =>   return (mkdir(Sys->Qid(p, 0, Sys->QTDIR), "req", big 0, 8r555), nil);
	Qrdir =>
		if(getreq(s) == nil)
			return (nil, Enotfound);
		return (mkdir(Sys->Qid(p, 0, Sys->QTDIR), string s, big 0, 8r555), nil);
	Qrctl =>    return (mkdir(Sys->Qid(p, 0, Sys->QTFILE), "ctl", big 0, 8r666), nil);
	Qrprompt => return (mkdir(Sys->Qid(p, 0, Sys->QTFILE), "prompt", big 0, 8r666), nil);
	Qrreply =>  return (mkdir(Sys->Qid(p, 0, Sys->QTFILE), "reply", big 0, 8r444), nil);
	Qjobs =>    return (mkdir(Sys->Qid(p, 0, Sys->QTDIR), "jobs", big 0, 8r555), nil);
	Qjclone =>  return (mkdir(Sys->Qid(p, 0, Sys->QTFILE), "clone", big 0, 8r444), nil);
	Qjdir =>
		if(getjob(s) == nil)
			return (nil, Enotfound);
		return (mkdir(Sys->Qid(p, 0, Sys->QTDIR), string s, big 0, 8r555), nil);
	Qjctl =>    return (mkdir(Sys->Qid(p, 0, Sys->QTFILE), "ctl", big 0, 8r666), nil);
	Qjprompt => return (mkdir(Sys->Qid(p, 0, Sys->QTFILE), "prompt", big 0, 8r666), nil);
	Qjoutput => return (mkdir(Sys->Qid(p, 0, Sys->QTFILE), "output", big 0, 8r444), nil);
	Qjstatus => return (mkdir(Sys->Qid(p, 0, Sys->QTFILE), "status", big 0, 8r444), nil);
	}
	return (nil, Enotfound);
}

navigator(navops: chan of ref Navop)
{
	while((m := <-navops) != nil) {
	Pick:
		pick n := m {
		Stat =>
			n.reply <-= dirgen(n.path);
		Walk =>
			t := qtype(n.path);
			s := qslot(n.path);
			case t {
			Qroot =>
				if(n.name == "..") {
					n.reply <-= dirgen(mkpath(Qroot, 0));
					break;
				}
				for(i := 0; i < len rootfiles; i++) {
					(ft, fnm, nil, nil) := rootfiles[i];
					if(n.name == fnm) {
						n.reply <-= dirgen(mkpath(ft, 0));
						break Pick;
					}
				}
				n.reply <-= (nil, Enotfound);
			Qreqs =>
				if(n.name == "..") {
					n.reply <-= dirgen(mkpath(Qroot, 0));
					break;
				}
				id := int n.name;
				if(id >= 0 && string id == n.name && getreq(id) != nil) {
					n.reply <-= dirgen(mkpath(Qrdir, id));
					break;
				}
				n.reply <-= (nil, Enotfound);
			Qrdir =>
				if(n.name == "..") {
					n.reply <-= dirgen(mkpath(Qreqs, 0));
					break;
				}
				for(i := 0; i < len reqfiles; i++) {
					(ft, fnm, nil) := reqfiles[i];
					if(n.name == fnm) {
						n.reply <-= dirgen(mkpath(ft, s));
						break Pick;
					}
				}
				n.reply <-= (nil, Enotfound);
			Qjobs =>
				if(n.name == "..") {
					n.reply <-= dirgen(mkpath(Qroot, 0));
					break;
				}
				if(n.name == "clone") {
					n.reply <-= dirgen(mkpath(Qjclone, 0));
					break;
				}
				id := int n.name;
				if(id >= 0 && string id == n.name && getjob(id) != nil) {
					n.reply <-= dirgen(mkpath(Qjdir, id));
					break;
				}
				n.reply <-= (nil, Enotfound);
			Qjdir =>
				if(n.name == "..") {
					n.reply <-= dirgen(mkpath(Qjobs, 0));
					break;
				}
				for(i := 0; i < len jobfiles; i++) {
					(ft, fnm, nil) := jobfiles[i];
					if(n.name == fnm) {
						n.reply <-= dirgen(mkpath(ft, s));
						break Pick;
					}
				}
				n.reply <-= (nil, Enotfound);
			* =>
				n.reply <-= (nil, Enotfound);
			}
		Readdir =>
			t := qtype(n.path);
			s := qslot(n.path);
			case t {
			Qroot =>
				count := n.count;
				for(i := n.offset; count > 0 && i < len rootfiles; i++) {
					(ft, nil, nil, nil) := rootfiles[i];
					n.reply <-= dirgen(mkpath(ft, 0));
					count--;
				}
				n.reply <-= (nil, nil);
			Qreqs =>
				count := n.count;
				slot := 0;
				for(i := 0; i < nreqs && count > 0; i++) {
					if(reqs[i] == nil)
						continue;
					if(slot >= n.offset) {
						n.reply <-= dirgen(mkpath(Qrdir, i));
						count--;
					}
					slot++;
				}
				n.reply <-= (nil, nil);
			Qrdir =>
				count := n.count;
				for(i := n.offset; count > 0 && i < len reqfiles; i++) {
					(ft, nil, nil) := reqfiles[i];
					n.reply <-= dirgen(mkpath(ft, s));
					count--;
				}
				n.reply <-= (nil, nil);
			Qjobs =>
				count := n.count;
				slot := 0;
				if(slot >= n.offset && count > 0) {
					n.reply <-= dirgen(mkpath(Qjclone, 0));
					count--;
				}
				slot++;
				for(i := 0; i < njobs && count > 0; i++) {
					if(getjob(i) == nil)
						continue;
					if(slot >= n.offset) {
						n.reply <-= dirgen(mkpath(Qjdir, i));
						count--;
					}
					slot++;
				}
				n.reply <-= (nil, nil);
			Qjdir =>
				count := n.count;
				for(i := n.offset; count > 0 && i < len jobfiles; i++) {
					(ft, nil, nil) := jobfiles[i];
					n.reply <-= dirgen(mkpath(ft, s));
					count--;
				}
				n.reply <-= (nil, nil);
			* =>
				n.reply <-= (nil, nil);
			}
		}
	}
}

# --- Main Styx Serve Loop -----------------------------------------------

append_work(q: list of ref WorkItem, w: ref WorkItem): list of ref WorkItem
{
	if(q == nil)
		return w :: nil;
	return hd q :: append_work(tl q, w);
}

format_root_ctl(): string
{
	return sprint(
		"status %s\nmodel %s\nllmconn %s\ndb %s\nsession %d\nturns %d\nctx %d\nmax_context %d\ncost %.5f\njobs %d\n",
		brain_status, model_name, llmconn, dbpath, session_id,
		turn_count, last_ctx, max_context, cum_cost, active_job_count()
	);
}

format_job_ctl(j: ref JobSlot): string
{
	now := sys->millisec();
	nxt := 0;
	if(j.enabled && j.next_run_ms > now)
		nxt = (j.next_run_ms - now) / 1000;
	k := j.kind;
	if(k == nil || k == "") k = "llm";
	return sprint(
		"id %d\nname %s\nmode %s\ntimeout %d\ninterval %d\noneshot %d\nenabled %d\nruns %d\nnext_in %d\nstatus %s\n",
		j.id, j.name, k, j.timeout_s, j.interval_s, j.oneshot, j.enabled, j.runs, nxt, snames[j.state]
	);
}

reply_req_read(srv: ref Styxserver, tag: int, offset: big, count: int, r: ref ReqSlot)
{
	if(r.state == SError && r.err != nil) {
		srv.reply(ref Rmsg.Error(tag, r.err));
		return;
	}
	data := array of byte r.reply;
	off := int offset;
	if(off >= len data) {
		srv.reply(ref Rmsg.Read(tag, array[0] of byte));
		return;
	}
	end := off + count;
	if(end > len data)
		end = len data;
	srv.reply(ref Rmsg.Read(tag, data[off:end]));
}

serveloop(tchan: chan of ref Tmsg, srv: ref Styxserver, pidc: chan of int,
          navops: chan of ref Navop,
          workch: chan of ref WorkItem, donech: chan of ref WorkDone,
          evch: chan of string, tickch: chan of int)
{
	if(pidc != nil)
		pidc <-= sys->pctl(0, nil);

	workq: list of ref WorkItem;
	busy := 0;
	pending: list of ref PendingReply;
	swaiters: list of ref StreamWaiter;
	sfids: list of ref StreamFid;

	for(;;) {
		# Dispatch next queued work item if worker is idle
		if(!busy && workq != nil) {
			wi := hd workq;
			workq = tl workq;
			busy = 1;
			if(wi.kind == WReq) {
				r := getreq(wi.id);
				if(r != nil)
					r.state = SRunning;
			} else if(wi.kind == WJob) {
				j := getjob(wi.id);
				if(j != nil)
					j.state = SRunning;
			}
			workch <-= wi;
		}

		alt {
		gm := <-tchan =>
			if(gm == nil) {
				navops <-= nil;
				workch <-= nil;
				if(dbconn != nil)
					sqlite->close(dbconn);
				killgrp(sys->pctl(0, nil));
				return;
			}
			pick m := gm {
			Open =>
				(c, mode, nil, err) := srv.canopen(m);
				if(c == nil) {
					srv.reply(ref Rmsg.Error(m.tag, err));
					break;
				}
				case qtype(c.path) {
				Qclone =>
					r := allocreq();
					c.data = array of byte string r.id;
					c.open(mode, Sys->Qid(c.path, 0, Sys->QTFILE));
					srv.reply(ref Rmsg.Open(m.tag, Sys->Qid(c.path, 0, Sys->QTFILE), srv.iounit()));
				Qjclone =>
					j := allocjob();
					c.data = array of byte string j.id;
					c.open(mode, Sys->Qid(c.path, 0, Sys->QTFILE));
					srv.reply(ref Rmsg.Open(m.tag, Sys->Qid(c.path, 0, Sys->QTFILE), srv.iounit()));
				Qstream =>
					c.open(mode, Sys->Qid(c.path, 0, Sys->QTFILE));
					# Start new stream readers at current tail (or 0 if small)
					sfids = ref StreamFid(c.fid, 0) :: sfids;
					srv.reply(ref Rmsg.Open(m.tag, Sys->Qid(c.path, 0, Sys->QTFILE), srv.iounit()));
				* =>
					srv.open(m);
				}

			Read =>
				(c, err) := srv.canread(m);
				if(c == nil) {
					srv.reply(ref Rmsg.Error(m.tag, err));
					break;
				}
				if(c.qtype & Sys->QTDIR) {
					srv.read(m);
					break;
				}
				t := qtype(c.path);
				s := qslot(c.path);
				case t {
				Qclone or Qjclone =>
					srv.reply(styxservers->readbytes(m, c.data));
				Qctl =>
					srv.reply(styxservers->readstr(m, format_root_ctl()));
				Qstatus =>
					srv.reply(styxservers->readstr(m, brain_status + "\n"));
				Qmeter =>
					srv.reply(styxservers->readstr(m, format_meter(last_ctx) + "\n"));
				Qmemory =>
					srv.reply(styxservers->readstr(m, mem_res));
				Qstream =>
					sf: ref StreamFid = nil;
					for(sl := sfids; sl != nil; sl = tl sl)
						if((hd sl).fid == c.fid) {
							sf = hd sl;
							break;
						}
					if(sf == nil) {
						sf = ref StreamFid(c.fid, 0);
						sfids = sf :: sfids;
					}
					sb := array of byte stream_buf;
					if(sf.off < len sb) {
						end := sf.off + m.count;
						if(end > len sb)
							end = len sb;
						chunk := sb[sf.off:end];
						sf.off = end;
						srv.reply(ref Rmsg.Read(m.tag, chunk));
					} else {
						swaiters = ref StreamWaiter(m.tag, c.fid, m.count) :: swaiters;
					}
				Qask or Qrreply =>
					rid := s;
					if(t == Qask)
						rid = 0;
					r := getreq(rid);
					if(r == nil) {
						srv.reply(ref Rmsg.Error(m.tag, Enotfound));
						break;
					}
					if(r.state == SQueued || r.state == SRunning) {
						pending = ref PendingReply(m.tag, m.offset, m.count, rid) :: pending;
						break;
					}
					reply_req_read(srv, m.tag, m.offset, m.count, r);
				Qrctl =>
					r := getreq(s);
					if(r == nil) {
						srv.reply(ref Rmsg.Error(m.tag, Enotfound));
						break;
					}
					mode := "text";
					if(r.voicemode) mode = "voice";
					srv.reply(styxservers->readstr(m, sprint("id %d\nstate %s\nmode %s\n", r.id, snames[r.state], mode)));
				Qrprompt =>
					r := getreq(s);
					if(r == nil) {
						srv.reply(ref Rmsg.Error(m.tag, Enotfound));
						break;
					}
					srv.reply(styxservers->readstr(m, r.prompt));
				Qjctl =>
					j := getjob(s);
					if(j == nil) {
						srv.reply(ref Rmsg.Error(m.tag, Enotfound));
						break;
					}
					srv.reply(styxservers->readstr(m, format_job_ctl(j)));
				Qjprompt =>
					j := getjob(s);
					if(j == nil) {
						srv.reply(ref Rmsg.Error(m.tag, Enotfound));
						break;
					}
					srv.reply(styxservers->readstr(m, j.prompt));
				Qjoutput =>
					j := getjob(s);
					if(j == nil) {
						srv.reply(ref Rmsg.Error(m.tag, Enotfound));
						break;
					}
					srv.reply(styxservers->readstr(m, j.output));
				Qjstatus =>
					j := getjob(s);
					if(j == nil) {
						srv.reply(ref Rmsg.Error(m.tag, Enotfound));
						break;
					}
					st := snames[j.state];
					if(j.state == SError && j.err != nil)
						st += ": " + j.err;
					srv.reply(styxservers->readstr(m, st + "\n"));
				* =>
					srv.reply(ref Rmsg.Error(m.tag, Eperm));
				}

			Write =>
				(c, err) := srv.canwrite(m);
				if(c == nil) {
					srv.reply(ref Rmsg.Error(m.tag, err));
					break;
				}
				t := qtype(c.path);
				s := qslot(c.path);
				txt := string m.data;
				case t {
				Qctl =>
					(nt, toks) := sys->tokenize(txt, " \t\n\r");
					if(nt < 1) {
						srv.reply(ref Rmsg.Error(m.tag, Ebadarg));
						break;
					}
					verb := hd toks;
					case verb {
					"reset" =>
						workq = append_work(workq, ref WorkItem(WReset, 0, "", 0));
						srv.reply(ref Rmsg.Write(m.tag, len m.data));
					"model" =>
						if(nt < 2) {
							srv.reply(ref Rmsg.Error(m.tag, Ebadarg));
							break;
						}
						workq = append_work(workq, ref WorkItem(WModel, 0, hd tl toks, 0));
						srv.reply(ref Rmsg.Write(m.tag, len m.data));
					"trim" =>
						cerr := write_full(sprint("/n/llm/%s/ctl", llmconn), trimws(txt));
						if(cerr != nil)
							srv.reply(ref Rmsg.Error(m.tag, cerr));
						else
							srv.reply(ref Rmsg.Write(m.tag, len m.data));
					"compact" =>
						keep := 6;
						if(nt >= 2)
							keep = int hd tl toks;
						if(keep < 0)
							keep = 0;
						workq = append_work(workq, ref WorkItem(WCompact, keep, "", 0));
						srv.reply(ref Rmsg.Write(m.tag, len m.data));
					* =>
						srv.reply(ref Rmsg.Error(m.tag, "unknown ctl command"));
					}
				Qmemory =>
					if(m.offset == big 0)
						mem_query = "";
					mem_query += txt;
					mem_res = db_search_memory(mem_query);
					srv.reply(ref Rmsg.Write(m.tag, len m.data));
				Qask or Qrprompt =>
					rid := s;
					if(t == Qask)
						rid = 0;
					r := getreq(rid);
					if(r == nil) {
						srv.reply(ref Rmsg.Error(m.tag, Enotfound));
						break;
					}
					if(m.offset == big 0) {
						r.prompt = "";
						r.reply = "";
						r.err = nil;
					}
					r.prompt += txt;
					srv.reply(ref Rmsg.Write(m.tag, len m.data));
				Qrctl =>
					r := getreq(s);
					if(r == nil) {
						srv.reply(ref Rmsg.Error(m.tag, Enotfound));
						break;
					}
					(nt, toks) := sys->tokenize(txt, " \t\n\r");
					if(nt < 1) {
						srv.reply(ref Rmsg.Error(m.tag, Ebadarg));
						break;
					}
					case hd toks {
					"mode" =>
						if(nt < 2) {
							srv.reply(ref Rmsg.Error(m.tag, Ebadarg));
							break;
						}
						if(hd tl toks == "voice")
							r.voicemode = 1;
						else
							r.voicemode = 0;
						srv.reply(ref Rmsg.Write(m.tag, len m.data));
					"reset" =>
						r.state = SIdle;
						r.prompt = "";
						r.reply = "";
						r.err = nil;
						srv.reply(ref Rmsg.Write(m.tag, len m.data));
					* =>
						srv.reply(ref Rmsg.Error(m.tag, "unknown req ctl"));
					}
				Qjprompt =>
					j := getjob(s);
					if(j == nil) {
						srv.reply(ref Rmsg.Error(m.tag, Enotfound));
						break;
					}
					if(m.offset == big 0)
						j.prompt = "";
					j.prompt += txt;
					db_save_job(j);
					srv.reply(ref Rmsg.Write(m.tag, len m.data));
				Qjctl =>
					j := getjob(s);
					if(j == nil) {
						srv.reply(ref Rmsg.Error(m.tag, Enotfound));
						break;
					}
					(nil, lines) := sys->tokenize(txt, "\n\r");
					cerr: string = nil;
					for(; lines != nil && cerr == nil; lines = tl lines) {
						rawline := trimws(hd lines);
						(nt, toks) := sys->tokenize(rawline, " \t");
						if(nt < 1)
							continue;
						case hd toks {
						"name" =>
							if(nt < 2) cerr = Ebadarg;
							else j.name = hd tl toks;
						"mode" =>
							if(nt < 2) cerr = Ebadarg;
							else case hd tl toks {
							"shell" or "sh" =>	j.kind = "shell";
							"llm" =>		j.kind = "llm";
							* =>			cerr = "mode must be shell or llm";
							}
						"shell" =>
							j.kind = "shell";
						"cmd" =>
							(nil, rest) := str->splitstrl(rawline, " ");
							if(rest == nil)
								(nil, rest) = str->splitstrl(rawline, "\t");
							rest = trimws(rest);
							if(rest == "") cerr = Ebadarg;
							else {
								j.kind = "shell";
								j.prompt = rest;
							}
						"timeout" =>
							if(nt < 2) cerr = Ebadarg;
							else {
								tmo := int hd tl toks;
								if(tmo < 0) cerr = Ebadarg;
								else j.timeout_s = tmo;
							}
						"every" =>
							if(nt < 2) cerr = Ebadarg;
							else {
								iv := int hd tl toks;
								if(iv <= 0) cerr = Ebadarg;
								else {
									j.interval_s = iv;
									j.oneshot = 0;
									if(j.enabled)
										j.next_run_ms = sys->millisec() + iv * 1000;
								}
							}
						"once" =>
							if(nt < 2) cerr = Ebadarg;
							else {
								iv := int hd tl toks;
								if(iv <= 0) cerr = Ebadarg;
								else {
									j.interval_s = iv;
									j.oneshot = 1;
									j.enabled = 1;
									j.next_run_ms = sys->millisec() + iv * 1000;
								}
							}
						"enable" =>
							j.enabled = 1;
							if(j.interval_s > 0)
								j.next_run_ms = sys->millisec() + j.interval_s * 1000;
						"disable" =>
							j.enabled = 0;
							j.next_run_ms = 0;
						"run" =>
							if(trimws(j.prompt) == "")
								cerr = "empty job prompt";
							else if(j.kind == "shell") {
								if(j.state != SRunning) {
									j.state = SRunning;
									spawn run_shell_job(j.id, trimws(j.prompt), j.timeout_s, donech, evch);
								}
							} else {
								j.state = SQueued;
								workq = append_work(workq, ref WorkItem(WJob, j.id, trimws(j.prompt), 0));
							}
						"remove" or "delete" =>
							j.enabled = 0;
							j.deleted = 1;
						* =>
							cerr = "unknown job ctl: " + hd toks;
						}
					}
					if(cerr != nil)
						srv.reply(ref Rmsg.Error(m.tag, cerr));
					else {
						db_save_job(j);
						srv.reply(ref Rmsg.Write(m.tag, len m.data));
					}
				* =>
					srv.reply(ref Rmsg.Error(m.tag, Eperm));
				}

			Clunk =>
				c := srv.clunk(m);
				if(c == nil)
					break;
				# Clean up stream fid state
				if(qtype(c.path) == Qstream) {
					nsf: list of ref StreamFid;
					for(sl := sfids; sl != nil; sl = tl sl)
						if((hd sl).fid != c.fid)
							nsf = hd sl :: nsf;
					sfids = nsf;
				}
				# Closing a writer on /ask or /req/<N>/prompt submits the prompt!
				if(c.isopen && (c.mode & 3) != Styx->OREAD) {
					t := qtype(c.path);
					if(t == Qask || t == Qrprompt) {
						rid := qslot(c.path);
						if(t == Qask)
							rid = 0;
						r := getreq(rid);
						if(r != nil && trimws(r.prompt) != "") {
							r.state = SQueued;
							r.reply = "";
							r.err = nil;
							workq = append_work(workq, ref WorkItem(WReq, rid, trimws(r.prompt), r.voicemode));
						}
					}
				}

			Flush =>
				np: list of ref PendingReply;
				for(pl := pending; pl != nil; pl = tl pl)
					if((hd pl).tag != m.oldtag)
						np = hd pl :: np;
				pending = np;
				nsw: list of ref StreamWaiter;
				for(wl := swaiters; wl != nil; wl = tl wl)
					if((hd wl).tag != m.oldtag)
						nsw = hd wl :: nsw;
				swaiters = nsw;
				srv.default(gm);

			* =>
				srv.default(gm);
			}

		wd := <-donech =>
			if(wd.kind != WShellJob)
				busy = 0;
			if(wd.kind == WReq) {
				r := getreq(wd.id);
				if(r != nil) {
					if(wd.err != nil) {
						r.state = SError;
						r.err = wd.err;
					} else {
						r.state = SDone;
						r.reply = wd.reply;
						r.err = nil;
					}
					# Satisfy blocked readers waiting on this request
					np: list of ref PendingReply;
					for(pl := pending; pl != nil; pl = tl pl) {
						pr := hd pl;
						if(pr.reqid == wd.id)
							reply_req_read(srv, pr.tag, pr.offset, pr.count, r);
						else
							np = pr :: np;
					}
					pending = np;
				}
			} else if(wd.kind == WJob || wd.kind == WShellJob) {
				j := getjob(wd.id);
				if(j != nil) {
					j.runs++;
					j.output = wd.reply;
					if(wd.err != nil) {
						j.state = SError;
						j.err = wd.err;
					} else {
						j.state = SDone;
						j.err = nil;
					}
					db_save_job(j);
				}
			}

		ev := <-evch =>
			stream_buf += ev;
			if(len stream_buf > STREAM_MAX) {
				drop := len stream_buf - STREAM_MAX;
				stream_buf = stream_buf[drop:];
				for(sl := sfids; sl != nil; sl = tl sl) {
					(hd sl).off -= drop;
					if((hd sl).off < 0)
						(hd sl).off = 0;
				}
			}
			# Wake waiting /stream readers
			sb := array of byte stream_buf;
			nsw: list of ref StreamWaiter;
			for(wl := swaiters; wl != nil; wl = tl wl) {
				w := hd wl;
				sf: ref StreamFid = nil;
				for(sl := sfids; sl != nil; sl = tl sl)
					if((hd sl).fid == w.fid) {
						sf = hd sl;
						break;
					}
				if(sf != nil && sf.off < len sb) {
					end := sf.off + w.count;
					if(end > len sb)
						end = len sb;
					chunk := sb[sf.off:end];
					sf.off = end;
					srv.reply(ref Rmsg.Read(w.tag, chunk));
				} else {
					nsw = w :: nsw;
				}
			}
			swaiters = nsw;

		now := <-tickch =>
			for(i := 0; i < njobs; i++) {
				j := getjob(i);
				if(j == nil || !j.enabled || j.interval_s <= 0)
					continue;
				if(j.state == SQueued || j.state == SRunning)
					continue;
				if(j.next_run_ms == 0) {
					j.next_run_ms = now + j.interval_s * 1000;
					continue;
				}
				if(now >= j.next_run_ms && trimws(j.prompt) != "") {
					if(j.oneshot) {
						j.enabled = 0;
						j.next_run_ms = 0;
					} else {
						j.next_run_ms = now + j.interval_s * 1000;
					}
					if(j.kind == "shell") {
						j.state = SRunning;
						db_save_job(j);
						spawn run_shell_job(j.id, trimws(j.prompt), j.timeout_s, donech, evch);
					} else {
						j.state = SQueued;
						db_save_job(j);
						workq = append_work(workq, ref WorkItem(WJob, j.id, trimws(j.prompt), 0));
					}
				}
			}
		}
	}
}
