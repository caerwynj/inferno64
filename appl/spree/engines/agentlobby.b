implement Engine;

#
# agentlobby — Inferno Spree engine for multi-agent collaboration & delegation.
#
# Roles:
#   - principal   : single sophisticated orchestrator (e.g. Claw / frontier model)
#   - subordinate : one or more lower-cost / local worker agents
#   - observer    : read-only / chat monitor
#
# Join syntax (first write to /n/spree/<id>/ctl):
#   join [as <name>] principal [model] [caps]
#   join [as <name>] subordinate [model] [tier] [caps]
#   join [as <name>] observer
#   watch [as <name>]
#
# Commands:
#   say <message...>
#   status <idle|busy>
#   delegate <target|*> <cap|*> <escaped_prompt...>   (principal only)
#   claim <taskid>                                    (subordinate only)
#   progress <taskid> <escaped_msg...>                (assigned subordinate)
#   complete <taskid> <cost> <ms> <escaped_result...> (assigned subordinate)
#   fail <taskid> <cost> <ms> <escaped_reason...>     (assigned subordinate)
#   cancel <taskid>                                   (principal only)
#   ping
#
# Read-only snapshot files exposed in /n/spree/<id>/:
#   agents    — live table of joined agents
#   tasks     — live summary of delegated tasks
#   log       — recent lobby event transcript
#   task.<id> — full metadata, prompt, and multi-line result of task <id>
#

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "draw.m";
include "sets.m";
	sets: Sets;
	Set, All, None: import sets;
include "string.m";
	str: String;
include "../spree.m";
	spree: Spree;
	Object, Clique, Member: import spree;

F_AGENTS:    con 1;
F_TASKS:     con 2;
F_LOG:       con 3;
F_TASK_BASE: con 100;

MAX_LOG:     con 200;

AgentInfo: adt {
	member:      ref Member;
	obj:         ref Object;
	name:        string;
	role:        string;	# "principal", "subordinate", "observer"
	model:       string;
	tier:        string;	# "principal", "local", "free", "lowcost", "observer"
	caps:        string;	# comma-separated tags, e.g. "general,summarize,shell"
	status:      string;	# "idle", "busy", "watching"
	cur_task:    int;	# 0 if idle
	tasks_done:  int;
	tasks_fail:  int;
	cost_total:  real;
};

TaskInfo: adt {
	id:         int;
	obj:        ref Object;
	from:       string;
	target:     string;	# specific agent name or "*"
	assignee:   string;	# currently assigned agent name or ""
	cap:        string;	# required capability or "*"
	status:     string;	# pending, assigned, running, done, failed, cancelled
	prompt:     string;	# unescaped full prompt
	result:     string;	# unescaped full result
	err:        string;
	model:      string;
	cost_usd:   real;
	elapsed_ms: int;
};

clique:     ref Clique;
agents_obj: ref Object;
tasks_obj:  ref Object;

agents:     array of ref AgentInfo;
nagents:    int = 0;

tasks:      array of ref TaskInfo;
ntasks:     int = 0;
next_tid:   int = 1;

loglines:   array of string;
nlog:       int = 0;
loghead:    int = 0;

# Pre-rendered read-only snapshots for race-free readfile()
snap_agents: string = "";
snap_tasks:  string = "";
snap_log:    string = "";

init(srvmod: Spree, g: ref Clique, nil: list of string): string
{
	sys = load Sys Sys->PATH;
	sets = load Sets Sets->PATH;
	if (sets == nil)
		return "cannot load sets";
	str = load String String->PATH;
	if (str == nil)
		return "cannot load string";

	spree = srvmod;
	clique = g;

	agents = array[16] of ref AgentInfo;
	tasks = array[32] of ref TaskInfo;
	loglines = array[MAX_LOG] of string;

	agents_obj = clique.newobject(nil, All, "agents");
	tasks_obj  = clique.newobject(nil, All, "tasks");

	create_ro_file(F_AGENTS, "agents");
	create_ro_file(F_TASKS,  "tasks");
	create_ro_file(F_LOG,    "log");

	addlog("agentlobby initialized");
	refresh_snapshots();

	clique.start();
	return nil;
}

create_ro_file(fid: int, name: string)
{
	d := Sys->zerodir;
	d.name = name;
	d.uid = "spree";
	d.gid = "spree";
	d.mode = 8r444;
	d.qid.qtype = Sys->QTFILE;
	d.length = big 0;
	clique.fcreate(fid, -1, d);
}

join(p: ref Member, cmd: string, nil: int): string
{
	(nt, toks) := sys->tokenize(cmd, " \t\r\n");
	verb := "join";
	if (nt > 0) {
		verb = hd toks;
		toks = tl toks;
	}
	# Strip optional "as <alias>" already handled by spree.b
	if (toks != nil && hd toks == "as") {
		toks = tl toks;
		if (toks != nil)
			toks = tl toks;
	}

	role := "observer";
	model := "-";
	tier := "observer";
	caps := "general";

	if (verb == "watch") {
		role = "observer";
		tier = "observer";
	} else if (toks != nil) {
		r := str->tolower(hd toks);
		toks = tl toks;
		if (r == "principal" || r == "subordinate" || r == "observer") {
			role = r;
		} else {
			return "bad role (expected principal, subordinate, or observer)";
		}
		if (toks != nil) {
			model = hd toks;
			toks = tl toks;
		}
		if (role == "principal") {
			tier = "principal";
			if (toks != nil)
				caps = hd toks;
			else
				caps = "orchestrate";
		} else if (role == "subordinate") {
			tier = "lowcost";
			if (toks != nil) {
				t1 := str->tolower(hd toks);
				if (t1 == "free" || t1 == "local" || t1 == "lowcost" || t1 == "standard") {
					tier = t1;
					toks = tl toks;
				}
			}
			if (toks != nil)
				caps = hd toks;
			else
				caps = "general";
		} else {
			tier = "observer";
			caps = "watch";
		}
	}

	# Enforce single active principal invariant
	if (role == "principal") {
		curp := find_principal();
		if (curp != nil)
			return "principal already present: " + curp.name;
	}

	status := "idle";
	if (role == "observer")
		status = "watching";

	o := clique.newobject(agents_obj, All, "agent");
	o.setattr("name", p.name, All);
	o.setattr("role", role, All);
	o.setattr("model", model, All);
	o.setattr("tier", tier, All);
	o.setattr("caps", caps, All);
	o.setattr("status", status, All);
	o.setattr("task", "", All);
	o.setattr("done", "0", All);
	o.setattr("failed", "0", All);
	o.setattr("cost", "0.000000", All);

	ag := ref AgentInfo(p, o, p.name, role, model, tier, caps, status, 0, 0, 0, 0.0);
	if (nagents >= len agents) {
		na := array[len agents * 2] of ref AgentInfo;
		na[0:] = agents;
		agents = na;
	}
	agents[nagents++] = ag;

	clique.notify(clique.parentid, "join " + p.name);
	me := None.add(p.id);
	clique.action("clienttype agentlobby", nil, nil, me);
	clique.breakmsg(me);
	clique.action(sprint("welcome %s %s %s %s", p.name, role, model, tier), nil, nil, me);
	clique.action(sprint("agent_joined %s %s %s %s %s", p.name, role, model, tier, caps), nil, nil, All);

	addlog(sprint("join %s role=%s model=%s tier=%s caps=%s", p.name, role, model, tier, caps));
	if (role == "subordinate")
		dispatch_pending();
	refresh_snapshots();
	return nil;
}

leave(p: ref Member): int
{
	ag := find_agent_by_member(p);
	if (ag == nil)
		return 1;

	aname := ag.name;
	arole := ag.role;
	remove_agent(ag);
	clique.notify(clique.parentid, "leave " + aname);
	clique.action(sprint("agent_left %s %s", aname, arole), nil, nil, All);
	addlog(sprint("leave %s role=%s", aname, arole));

	# Handle any in-flight tasks held by this disconnected subordinate
	if (arole == "subordinate") {
		requeued := 0;
		for (i := 0; i < ntasks; i++) {
			t := tasks[i];
			if (t.assignee == aname && (t.status == "assigned" || t.status == "running")) {
				if (t.target == "*") {
					t.assignee = "";
					t.status = "pending";
					t.obj.setattr("assignee", "", All);
					t.obj.setattr("status", "pending", All);
					clique.action(sprint("task_requeued %d %s", t.id, aname), nil, nil, All);
					addlog(sprint("task %d requeued after %s disconnected", t.id, aname));
					requeued = 1;
				} else {
					t.status = "failed";
					t.err = "subordinate disconnected";
					t.obj.setattr("status", "failed", All);
					t.obj.setattr("error", t.err, All);
					clique.action(sprint("task_failed %d %s 0 0 %s", t.id, aname, esc_line(t.err)), nil, nil, All);
					addlog(sprint("task %d failed: %s disconnected", t.id, aname));
				}
			}
		}
		if (requeued)
			dispatch_pending();
	}

	refresh_snapshots();
	return 1;
}

notify(nil: int, nil: string)
{
}

readfile(f: int, offset: big, count: int): array of byte
{
	s: string;
	if (f == F_AGENTS)
		s = snap_agents;
	else if (f == F_TASKS)
		s = snap_tasks;
	else if (f == F_LOG)
		s = snap_log;
	else if (f >= F_TASK_BASE)
		s = format_task_detail(f - F_TASK_BASE);
	else
		return nil;

	b := array of byte s;
	off := int offset;
	if (off >= len b)
		return nil;
	end := off + count;
	if (end > len b)
		end = len b;
	return b[off:end];
}

command(p: ref Member, rawcmd: string): string
{
	ag := find_agent_by_member(p);
	if (ag == nil)
		return "not a member";

	cmd := strip_eol(rawcmd);
	if (cmd == "")
		return nil;

	(verb, rest) := split1(cmd);
	case verb {
	"ping" =>
		return nil;

	"say" =>
		if (rest == "")
			return "usage: say <message>";
		clique.action(sprint("chat %s %s %s", ag.name, ag.role, esc_line(rest)), nil, nil, All);
		addlog(sprint("chat <%s/%s> %s", ag.name, ag.role, unesc_line(rest)));
		refresh_snapshots();
		return nil;

	"status" =>
		(st, nil) := split1(rest);
		if (st != "idle" && st != "busy" && st != "watching")
			return "usage: status <idle|busy|watching>";
		ag.status = st;
		ag.obj.setattr("status", st, All);
		clique.action(sprint("agent_status %s %s", ag.name, st), nil, nil, All);
		if (st == "idle" && ag.role == "subordinate")
			dispatch_pending();
		refresh_snapshots();
		return nil;

	"delegate" =>
		if (ag.role != "principal")
			return "permission denied: only principal may delegate";
		(target, r1) := split1(rest);
		(cap, prompt_esc) := split1(r1);
		if (target == "" || cap == "" || prompt_esc == "")
			return "usage: delegate <target|*> <cap|*> <prompt>";
		if (target != "*") {
			dst := find_agent_by_name(target);
			if (dst == nil || dst.role != "subordinate")
				return "unknown subordinate: " + target;
		}
		prompt := unesc_line(prompt_esc);
		t := create_task(ag.name, target, cap, prompt);
		clique.action(sprint("task_created %d %s %s %s %s",
			t.id, t.from, t.target, t.cap, esc_line(t.prompt)), nil, nil, All);
		addlog(sprint("task %d created by %s target=%s cap=%s: %s",
			t.id, t.from, t.target, t.cap, preview(t.prompt, 70)));

		# Try immediate assignment to target or best idle subordinate
		picked := pick_subordinate(target, cap);
		if (picked != nil) {
			assign_task(t, picked);
		} else {
			clique.action(sprint("task_pending %d %s %s %s %s",
				t.id, t.from, t.target, t.cap, esc_line(t.prompt)), nil, nil, All);
		}
		refresh_snapshots();
		return nil;

	"claim" =>
		if (ag.role != "subordinate")
			return "permission denied: only subordinates may claim";
		if (ag.status != "idle")
			return "agent is busy";
		(tid_s, nil) := split1(rest);
		t := find_task(int tid_s);
		if (t == nil)
			return "unknown task";
		if (t.status != "pending")
			return "task already " + t.status;
		if (t.target != "*" && t.target != ag.name)
			return "task targeted to " + t.target;
		assign_task(t, ag);
		refresh_snapshots();
		return nil;

	"progress" =>
		if (ag.role != "subordinate")
			return "permission denied";
		(tid_s, msg_esc) := split1(rest);
		t := find_task(int tid_s);
		if (t == nil)
			return "unknown task";
		if (t.assignee != ag.name)
			return "task not assigned to you";
		if (t.status == "assigned") {
			t.status = "running";
			t.obj.setattr("status", "running", All);
		}
		clique.action(sprint("task_progress %d %s %s", t.id, ag.name, esc_line(unesc_line(msg_esc))), nil, nil, All);
		addlog(sprint("task %d progress (%s): %s", t.id, ag.name, preview(unesc_line(msg_esc), 70)));
		refresh_snapshots();
		return nil;

	"complete" =>
		if (ag.role != "subordinate")
			return "permission denied";
		(tid_s, r1) := split1(rest);
		(cost_s, r2) := split1(r1);
		(ms_s, res_esc) := split1(r2);
		t := find_task(int tid_s);
		if (t == nil)
			return "unknown task";
		if (t.assignee != ag.name)
			return "task not assigned to you";
		if (t.status != "assigned" && t.status != "running")
			return "task is " + t.status;

		cost := real cost_s;
		ms := int ms_s;
		res := unesc_line(res_esc);
		t.status = "done";
		t.result = res;
		t.model = ag.model;
		t.cost_usd = cost;
		t.elapsed_ms = ms;
		t.obj.setattr("status", "done", All);
		t.obj.setattr("result", preview(res, 200), All);
		t.obj.setattr("model", ag.model, All);
		t.obj.setattr("cost", sprint("%.6f", cost), All);
		t.obj.setattr("elapsed_ms", string ms, All);

		ag.tasks_done++;
		ag.cost_total += cost;
		ag.cur_task = 0;
		ag.status = "idle";
		ag.obj.setattr("done", string ag.tasks_done, All);
		ag.obj.setattr("cost", sprint("%.6f", ag.cost_total), All);
		ag.obj.setattr("task", "", All);
		ag.obj.setattr("status", "idle", All);

		clique.action(sprint("task_done %d %s %.6f %d %s",
			t.id, ag.name, cost, ms, esc_line(res)), nil, nil, All);
		addlog(sprint("task %d done by %s (%s, $%.6f, %dms): %s",
			t.id, ag.name, ag.model, cost, ms, preview(res, 70)));

		dispatch_pending();
		refresh_snapshots();
		return nil;

	"fail" =>
		if (ag.role != "subordinate")
			return "permission denied";
		(tid_s, r1) := split1(rest);
		(cost_s, r2) := split1(r1);
		(ms_s, err_esc) := split1(r2);
		t := find_task(int tid_s);
		if (t == nil)
			return "unknown task";
		if (t.assignee != ag.name)
			return "task not assigned to you";
		if (t.status != "assigned" && t.status != "running")
			return "task is " + t.status;

		cost := real cost_s;
		ms := int ms_s;
		emsg := unesc_line(err_esc);
		t.status = "failed";
		t.err = emsg;
		t.model = ag.model;
		t.cost_usd = cost;
		t.elapsed_ms = ms;
		t.obj.setattr("status", "failed", All);
		t.obj.setattr("error", preview(emsg, 200), All);
		t.obj.setattr("model", ag.model, All);
		t.obj.setattr("cost", sprint("%.6f", cost), All);
		t.obj.setattr("elapsed_ms", string ms, All);

		ag.tasks_fail++;
		ag.cost_total += cost;
		ag.cur_task = 0;
		ag.status = "idle";
		ag.obj.setattr("failed", string ag.tasks_fail, All);
		ag.obj.setattr("cost", sprint("%.6f", ag.cost_total), All);
		ag.obj.setattr("task", "", All);
		ag.obj.setattr("status", "idle", All);

		clique.action(sprint("task_failed %d %s %.6f %d %s",
			t.id, ag.name, cost, ms, esc_line(emsg)), nil, nil, All);
		addlog(sprint("task %d failed by %s: %s", t.id, ag.name, preview(emsg, 70)));

		dispatch_pending();
		refresh_snapshots();
		return nil;

	"cancel" =>
		if (ag.role != "principal")
			return "permission denied: only principal may cancel";
		(tid_s, nil) := split1(rest);
		t := find_task(int tid_s);
		if (t == nil)
			return "unknown task";
		if (t.status == "done" || t.status == "failed" || t.status == "cancelled")
			return "task already " + t.status;

		old_assignee := t.assignee;
		t.status = "cancelled";
		t.obj.setattr("status", "cancelled", All);
		if (old_assignee != "") {
			sub := find_agent_by_name(old_assignee);
			if (sub != nil && sub.cur_task == t.id) {
				sub.cur_task = 0;
				sub.status = "idle";
				sub.obj.setattr("task", "", All);
				sub.obj.setattr("status", "idle", All);
			}
		}
		clique.action(sprint("task_cancelled %d %s", t.id, ag.name), nil, nil, All);
		addlog(sprint("task %d cancelled by %s", t.id, ag.name));
		dispatch_pending();
		refresh_snapshots();
		return nil;

	* =>
		return "unknown command: " + verb;
	}
}

# --- Task Creation & Cost-Aware Dispatch ---

create_task(from, target, cap, prompt: string): ref TaskInfo
{
	tid := next_tid++;
	o := clique.newobject(tasks_obj, All, "task");
	o.setattr("id", string tid, All);
	o.setattr("from", from, All);
	o.setattr("target", target, All);
	o.setattr("assignee", "", All);
	o.setattr("cap", cap, All);
	o.setattr("status", "pending", All);
	o.setattr("prompt", preview(prompt, 160), All);
	o.setattr("result", "", All);
	o.setattr("error", "", All);
	o.setattr("model", "", All);
	o.setattr("cost", "0.000000", All);
	o.setattr("elapsed_ms", "0", All);

	t := ref TaskInfo(tid, o, from, target, "", cap, "pending", prompt, "", "", "", 0.0, 0);
	if (ntasks >= len tasks) {
		nt := array[len tasks * 2] of ref TaskInfo;
		nt[0:] = tasks;
		tasks = nt;
	}
	tasks[ntasks++] = t;
	create_ro_file(F_TASK_BASE + tid, sprint("task.%d", tid));
	return t;
}

assign_task(t: ref TaskInfo, sub: ref AgentInfo)
{
	t.assignee = sub.name;
	t.status = "assigned";
	t.model = sub.model;
	t.obj.setattr("assignee", sub.name, All);
	t.obj.setattr("status", "assigned", All);
	t.obj.setattr("model", sub.model, All);

	sub.status = "busy";
	sub.cur_task = t.id;
	sub.obj.setattr("status", "busy", All);
	sub.obj.setattr("task", string t.id, All);

	clique.action(sprint("task_assigned %d %s %s %s %s",
		t.id, t.from, sub.name, t.cap, esc_line(t.prompt)), nil, nil, All);
	addlog(sprint("task %d assigned -> %s (%s/%s)", t.id, sub.name, sub.model, sub.tier));
}

dispatch_pending()
{
	for (i := 0; i < ntasks; i++) {
		t := tasks[i];
		if (t.status != "pending")
			continue;
		sub := pick_subordinate(t.target, t.cap);
		if (sub != nil)
			assign_task(t, sub);
	}
}

# Select best idle subordinate:
#   1. If target != "*", only that exact subordinate if idle
#   2. Prefer lowest cost tier (free/local=0 < lowcost=1 < standard=2)
#   3. Break ties by fewest completed tasks (fair load balancing)
pick_subordinate(target, cap: string): ref AgentInfo
{
	best: ref AgentInfo = nil;
	best_rank := 999999;
	best_done := 999999;

	for (i := 0; i < nagents; i++) {
		a := agents[i];
		if (a.role != "subordinate" || a.status != "idle")
			continue;
		if (target != "*" && a.name != target)
			continue;
		if (target == "*" && !has_cap(a.caps, cap))
			continue;
		r := tier_rank(a.tier);
		if (best == nil || r < best_rank || (r == best_rank && a.tasks_done < best_done)) {
			best = a;
			best_rank = r;
			best_done = a.tasks_done;
		}
	}
	return best;
}

tier_rank(tier: string): int
{
	case tier {
	"free" or "local" => return 0;
	"lowcost" =>         return 1;
	"standard" =>        return 2;
	* =>                 return 3;
	}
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

# --- Lookup Helpers ---

find_principal(): ref AgentInfo
{
	for (i := 0; i < nagents; i++)
		if (agents[i].role == "principal")
			return agents[i];
	return nil;
}

find_agent_by_member(p: ref Member): ref AgentInfo
{
	for (i := 0; i < nagents; i++)
		if (agents[i].member == p)
			return agents[i];
	return nil;
}

find_agent_by_name(name: string): ref AgentInfo
{
	for (i := 0; i < nagents; i++)
		if (agents[i].name == name)
			return agents[i];
	return nil;
}

remove_agent(ag: ref AgentInfo)
{
	if (ag.obj != nil)
		ag.obj.delete();
	for (i := 0; i < nagents; i++) {
		if (agents[i] == ag) {
			for (j := i; j < nagents - 1; j++)
				agents[j] = agents[j + 1];
			agents[nagents - 1] = nil;
			nagents--;
			return;
		}
	}
}

find_task(id: int): ref TaskInfo
{
	if (id <= 0)
		return nil;
	for (i := 0; i < ntasks; i++)
		if (tasks[i].id == id)
			return tasks[i];
	return nil;
}

# --- Snapshot & Log Rendering ---

addlog(msg: string)
{
	line := sprint("[%d] %s", sys->millisec() / 1000, msg);
	loglines[loghead] = line;
	loghead = (loghead + 1) % MAX_LOG;
	if (nlog < MAX_LOG)
		nlog++;
}

refresh_snapshots()
{
	# 1. /agents
	sa := sprint("%-14s %-11s %-8s %-8s %-4s %-10s %-30s %s\n",
		"NAME", "ROLE", "TIER", "STATUS", "DONE", "COST_USD", "MODEL", "CAPS");
	for (i := 0; i < nagents; i++) {
		a := agents[i];
		st := a.status;
		if (a.cur_task > 0)
			st = sprint("busy#%d", a.cur_task);
		sa += sprint("%-14s %-11s %-8s %-8s %-4d $%-9.6f %-30s %s\n",
			a.name, a.role, a.tier, st, a.tasks_done, a.cost_total, a.model, a.caps);
	}
	if (nagents == 0)
		sa += "(no agents connected)\n";
	snap_agents = sa;

	# 2. /tasks
	st := sprint("%-4s %-9s %-10s %-12s %-8s %-10s %-7s %s\n",
		"ID", "STATUS", "FROM", "ASSIGNEE", "CAP", "COST_USD", "MS", "PROMPT");
	for (i = 0; i < ntasks; i++) {
		t := tasks[i];
		asgn := t.assignee;
		if (asgn == "")
			asgn = t.target;
		st += sprint("%-4d %-9s %-10s %-12s %-8s $%-9.6f %-7d %s\n",
			t.id, t.status, t.from, asgn, t.cap, t.cost_usd, t.elapsed_ms, preview(t.prompt, 64));
	}
	if (ntasks == 0)
		st += "(no tasks yet)\n";
	snap_tasks = st;

	# 3. /log
	sl := "";
	start := (loghead - nlog + MAX_LOG) % MAX_LOG;
	for (i = 0; i < nlog; i++) {
		sl += loglines[(start + i) % MAX_LOG] + "\n";
	}
	snap_log = sl;
}

format_task_detail(tid: int): string
{
	t := find_task(tid);
	if (t == nil)
		return "";
	s := sprint("id: %d\nstatus: %s\nfrom: %s\ntarget: %s\nassignee: %s\ncap: %s\nmodel: %s\ncost_usd: %.6f\nelapsed_ms: %d\n",
		t.id, t.status, t.from, t.target, t.assignee, t.cap, t.model, t.cost_usd, t.elapsed_ms);
	s += "\n--- PROMPT ---\n" + t.prompt + "\n";
	if (t.status == "done")
		s += "\n--- RESULT ---\n" + t.result + "\n";
	else if (t.status == "failed")
		s += "\n--- ERROR ---\n" + t.err + "\n";
	return s;
}

# --- String Utilities ---

strip_eol(s: string): string
{
	j := len s;
	while (j > 0 && (s[j-1] == '\n' || s[j-1] == '\r'))
		j--;
	i := 0;
	while (i < j && (s[i] == ' ' || s[i] == '\t'))
		i++;
	return s[i:j];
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
