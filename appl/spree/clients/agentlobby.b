implement AgentLobbyClient;

#
# spree/clients/agentlobby — Inferno Tk observer client for the Spree agentlobby engine.
#
# Automatically launched by `spree/join` when joining or watching an `agentlobby` clique:
#   spree/join -d /n/spree 0
#   spree/join -d /n/spree -j watch 0
#
# Displays in real time:
#   - Connected Principals, Subordinates (model, cost tier, status, done count, cost, caps), and Observers
#   - Delegated tasks list; clicking any task displays its full prompt & verbatim result
#   - Color-coded live interaction feed (joins, leaves, delegations, progress/tool calls, completions, chat)
#   - Chat bar to post `say` messages into the lobby
#

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "draw.m";
	draw: Draw;
	Rect: import draw;
include "tk.m";
	tk: Tk;
include "tkclient.m";
	tkclient: Tkclient;

AgentLobbyClient: module {
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

Attr: adt {
	name: string;
	val:  string;
};

SObj: adt {
	id:      int;
	parent:  int;
	objtype: string;
	attrs:   list of ref Attr;
	fullres: string;	# full unescaped result from live action if available
};

FONT_UI:   con "/fonts/charon/plain.normal.font";
FONT_BOLD: con "/fonts/charon/bold.normal.font";
FONT_MONO: con "/fonts/vera/veramono/veramono.12.font";

cliquefd:   ref Sys->FD;
mntdir:     string = "";
cliquedir:  string = "";
myname:     string = "observer";
myrole:     string = "observer";

objs:       array of ref SObj;
task_ids:   array of int;	# maps Tasks listbox row -> task numeric ID
ntask_rows: int = 0;
sel_tid:    int = 0;

tkcfg := array[] of {
	# Top summary toolbar
	"frame .bar -bd 1 -relief raised -bg #e6ecf0",
	"label .bar.st -text {Live} -bg #228844 -fg #ffffff -font " + FONT_BOLD + " -padx 6",
	"label .bar.info -text {Connecting to agent lobby...} -bg #e6ecf0 -fg #112233 -font " + FONT_UI,
	"button .bar.log -text {Load History} -font " + FONT_UI + " -command {send cmd loadlog}",
	"button .bar.clr -text {Clear Feed} -font " + FONT_UI + " -command {send cmd clearfeed}",
	"pack .bar.st -side left -padx 4 -pady 2",
	"pack .bar.info -side left -padx 4",
	"pack .bar.clr .bar.log -side right -padx 3 -pady 2",

	# Upper split: Agents (left) + Tasks (right)
	"frame .upper",

	# Agents panel
	"frame .upper.ag -bd 1 -relief sunken -bg #f4f7fa",
	"label .upper.ag.lbl -text {Connected Agents (Principal / Subordinates / Observers)} -anchor w -bg #dce4ec -fg #112233 -font " + FONT_BOLD,
	"frame .upper.ag.f",
	"scrollbar .upper.ag.f.sb -command {.upper.ag.f.txt yview}",
	"text .upper.ag.f.txt -width 430 -height 135 -wrap none -bg #ffffff -fg #111111 -font " + FONT_MONO + " -yscrollcommand {.upper.ag.f.sb set}",
	".upper.ag.f.txt tag configure hdr -bg #e8eff6 -fg #0e2a47",
	".upper.ag.f.txt tag configure principal -fg #0044bb",
	".upper.ag.f.txt tag configure local -fg #0b6e35",
	".upper.ag.f.txt tag configure lowcost -fg #0c6278",
	".upper.ag.f.txt tag configure observer -fg #667788",
	".upper.ag.f.txt tag configure busy -bg #fff3d6 -fg #994400",
	".upper.ag.f.txt tag configure meta -fg #667788",
	"pack .upper.ag.f.sb -side right -fill y",
	"pack .upper.ag.f.txt -side left -fill both -expand 1",
	"pack .upper.ag.lbl -fill x",
	"pack .upper.ag.f -fill both -expand 1",

	# Tasks panel
	"frame .upper.tk -bd 1 -relief sunken -bg #f4f7fa",
	"label .upper.tk.lbl -text {Delegated Tasks (click to inspect)} -anchor w -bg #dce4ec -fg #112233 -font " + FONT_BOLD,
	"frame .upper.tk.f",
	"scrollbar .upper.tk.f.sb -command {.upper.tk.f.lb yview}",
	"listbox .upper.tk.f.lb -width 410 -height 135 -bg #ffffff -fg #111111 -selectbackground #3366aa -selectforeground #ffffff -font " + FONT_MONO + " -yscrollcommand {.upper.tk.f.sb set}",
	"pack .upper.tk.f.sb -side right -fill y",
	"pack .upper.tk.f.lb -side left -fill both -expand 1",
	"pack .upper.tk.lbl -fill x",
	"pack .upper.tk.f -fill both -expand 1",

	"pack .upper.ag -side left -fill both -expand 1 -padx 2 -pady 2",
	"pack .upper.tk -side left -fill both -expand 1 -padx 2 -pady 2",

	# Middle task detail inspector
	"frame .det -bd 1 -relief sunken -bg #f4f7fa",
	"label .det.lbl -text {Task Inspector} -anchor w -bg #dce4ec -fg #112233 -font " + FONT_BOLD,
	"frame .det.f",
	"scrollbar .det.f.sb -command {.det.f.txt yview}",
	"text .det.f.txt -height 95 -wrap word -bg #fafcfe -fg #1a2633 -font " + FONT_MONO + " -yscrollcommand {.det.f.sb set}",
	"pack .det.f.sb -side right -fill y",
	"pack .det.f.txt -side left -fill both -expand 1",
	"pack .det.lbl -fill x",
	"pack .det.f -fill both -expand 1",

	# Lower live interaction feed
	"frame .feed -bd 1 -relief sunken",
	"label .feed.lbl -text {Live Interaction Feed} -anchor w -bg #dce4ec -fg #112233 -font " + FONT_BOLD,
	"frame .feed.f",
	"scrollbar .feed.f.sb -command {.feed.f.txt yview}",
	"text .feed.f.txt -height 210 -wrap word -bg #ffffff -fg #111111 -font " + FONT_MONO + " -yscrollcommand {.feed.f.sb set}",
	".feed.f.txt tag configure join -fg #0a7038",
	".feed.f.txt tag configure leave -fg #778899",
	".feed.f.txt tag configure task -fg #114499",
	".feed.f.txt tag configure assign -fg #2233aa",
	".feed.f.txt tag configure prog -fg #664488",
	".feed.f.txt tag configure done -fg #0a6633",
	".feed.f.txt tag configure fail -fg #bb1111",
	".feed.f.txt tag configure warn -fg #995500",
	".feed.f.txt tag configure chat -fg #111111",
	".feed.f.txt tag configure meta -fg #556677",
	"pack .feed.f.sb -side right -fill y",
	"pack .feed.f.txt -side left -fill both -expand 1",
	"pack .feed.lbl -fill x",
	"pack .feed.f -fill both -expand 1",

	# Bottom chat input bar
	"frame .chat -bd 1 -relief raised -bg #e6ecf0",
	"label .chat.l -text {Chat:} -bg #e6ecf0 -fg #112233 -font " + FONT_BOLD,
	"entry .chat.e -bg #ffffff -fg #111111 -font " + FONT_UI,
	"button .chat.send -text {Send} -font " + FONT_BOLD + " -command {send cmd sendchat}",
	"pack .chat.l -side left -padx 4",
	"pack .chat.e -side left -fill x -expand 1 -padx 2 -pady 3",
	"pack .chat.send -side right -padx 4 -pady 2",

	# Top-level packing
	"pack .Wm_t -fill x",
	"pack .bar -fill x",
	"pack .upper -fill x -pady 1",
	"pack .det -fill x -padx 2 -pady 1",
	"pack .feed -fill both -expand 1 -padx 2 -pady 1",
	"pack .chat -fill x",
	"pack propagate . 0",

	# Bindings
	"bind .upper.tk.f.lb <ButtonRelease-1> +{send cmd seltask}",
	"bind .upper.tk.f.lb {<Key-\n>} +{send cmd seltask}",
	"bind .chat.e {<Key-\n>} {send cmd sendchat}",
};

init(ctxt: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	tk = load Tk Tk->PATH;
	tkclient = load Tkclient Tkclient->PATH;
	if (tk == nil || tkclient == nil) {
		sys->fprint(sys->fildes(2), "agentlobby client: cannot load tk/tkclient: %r\n");
		raise "fail:load";
	}

	sys->pctl(Sys->NEWPGRP, nil);
	tkclient->init();

	# argv from spree/join: "agentlobby" :: mnt :: dir :: extra...
	if (len argv >= 3) {
		mntdir = hd tl argv;
		cliquedir = hd tl tl argv;
	}

	cliquefd = sys->fildes(0);
	objs = array[64] of ref SObj;
	task_ids = array[64] of int;

	if (ctxt == nil)
		ctxt = tkclient->makedrawcontext();
	if (ctxt == nil) {
		sys->fprint(sys->fildes(2), "agentlobby client: no Draw->Context\n");
		raise "fail:nodraw";
	}

	(top, wmchan) := tkclient->toplevel(ctxt, "", "Spree Agent Lobby — Observer", Tkclient->Appl);
	if (top == nil) {
		sys->fprint(sys->fildes(2), "agentlobby client: cannot create window\n");
		raise "fail:window";
	}

	cmdch := chan of string;
	tk->namechan(top, cmdch, "cmd");

	for (i := 0; i < len tkcfg; i++) {
		e := tk->cmd(top, tkcfg[i]);
		if (e != "" && e[0] == '!')
			sys->fprint(sys->fildes(2), "agentlobby client: tk '%s': %s\n", tkcfg[i], e);
	}

	w := 880;
	h := 620;
	if (top.screenr.dx() > 0 && w > top.screenr.dx() - 20)
		w = top.screenr.dx() - 20;
	if (top.screenr.dy() > 0 && h > top.screenr.dy() - 40)
		h = top.screenr.dy() - 40;
	tk->cmd(top, sprint(". configure -width %d -height %d", w, h));

	tkclient->onscreen(top, nil);
	tkclient->startinput(top, "kbd" :: "ptr" :: nil);

	set_detail(top, "Select a task above to inspect its full prompt and verbatim result.");
	append_feed(top, "Connected to Spree agentlobby. Watching live interactions...\n", "meta");
	tk->cmd(top, "update");

	updch := chan of list of string;
	spawn readproc(cliquefd, updch);

	main: for (;;) alt {
	s := <-top.ctxt.kbd =>
		tk->keyboard(top, s);
	s := <-top.ctxt.ptr =>
		tk->pointer(top, *s);
	s := <-top.ctxt.ctl or
	s = <-top.wreq or
	s = <-wmchan =>
		if (s == "exit") {
			sys->write(cliquefd, array[0] of byte, 0);
			break main;
		}
		tkclient->wmctl(top, s);

	lines := <-updch =>
		if (lines == nil) {
			tk->cmd(top, ".bar.st configure -text {Disconnected} -bg #aa2222");
			append_feed(top, "[DISCONNECTED] Spree lobby stream closed.\n", "fail");
			tk->cmd(top, "update");
			continue;
		}
		ag_dirty := 0;
		tk_dirty := 0;
		for (; lines != nil; lines = tl lines) {
			(ad, td) := handle_update(top, hd lines);
			if (ad) ag_dirty = 1;
			if (td) tk_dirty = 1;
		}
		if (ag_dirty)
			render_agents(top);
		if (tk_dirty)
			render_tasks(top);
		if (ag_dirty || tk_dirty)
			update_summary(top);
		tk->cmd(top, "update");

	c := <-cmdch =>
		case c {
		"clearfeed" =>
			tk->cmd(top, ".feed.f.txt delete 1.0 end");
		"loadlog" =>
			load_history_log(top);
		"seltask" =>
			sel := trimws(tk->cmd(top, ".upper.tk.f.lb curselection"));
			if (sel != "") {
				idx := int sel;
				if (idx >= 0 && idx < ntask_rows) {
					sel_tid = task_ids[idx];
					show_task_detail(top, sel_tid);
				}
			}
		"sendchat" =>
			msg := trimws(tk->cmd(top, ".chat.e get"));
			if (msg != "") {
				tk->cmd(top, ".chat.e delete 0 end");
				if (sys->fprint(cliquefd, "say %s\n", esc_line(msg)) < 0)
					append_feed(top, sprint("[ERR] say failed: %r\n"), "fail");
			}
		}
		tk->cmd(top, "update");
	}

	killgrp(sys->pctl(0, nil));
}

# --- Spree Stream Reader ---

readproc(fd: ref Sys->FD, updch: chan of list of string)
{
	buf := array[Sys->ATOMICIO] of byte;
	rem := "";
	for (;;) {
		n := sys->read(fd, buf, len buf);
		if (n <= 0) {
			updch <-= nil;
			return;
		}
		chunk := string buf[0:n];
		if (len chunk >= 2 && chunk[len chunk - 2:] == "\n*")
			chunk = chunk[0:len chunk - 1];
		rem += chunk;

		rev: list of string = nil;
		for (;;) {
			nl := indexof(rem, '\n');
			if (nl < 0)
				break;
			line := rem[0:nl];
			rem = rem[nl+1:];
			if (len line > 0 && line[len line - 1] == '\r')
				line = line[0:len line - 1];
			if (line != "" && line != "*")
				rev = line :: rev;
		}
		if (rev != nil) {
			out: list of string = nil;
			for (; rev != nil; rev = tl rev)
				out = hd rev :: out;
			updch <-= out;
		}
	}
}

# --- Spree Update & Action Dispatch ---

handle_update(top: ref Tk->Toplevel, line: string): (int, int)
{
	(verb, rest) := split1(line);
	case verb {
	"create" =>
		# create <objid> <parentid> <vis> <objtype>
		(id_s, r1) := split1(rest);
		(pid_s, r2) := split1(r1);
		(nil, r3) := split1(r2);
		(otype, nil) := split1(r3);
		oid := int id_s;
		ensure_obj_cap(oid);
		objs[oid] = ref SObj(oid, int pid_s, otype, nil, "");
		if (otype == "agent")
			return (1, 0);
		if (otype == "task")
			return (0, 1);
		return (0, 0);

	"set" =>
		# set <objid> <attr> <val...>
		(id_s, r1) := split1(rest);
		(attr, val) := split1(r1);
		oid := int id_s;
		if (oid >= 0 && oid < len objs && objs[oid] != nil) {
			set_attr(objs[oid], attr, val);
			if (objs[oid].objtype == "agent")
				return (1, 0);
			if (objs[oid].objtype == "task") {
				if (sel_tid > 0 && int get_attr(objs[oid], "id") == sel_tid)
					show_task_detail(top, sel_tid);
				return (0, 1);
			}
		}
		return (0, 0);

	"del" =>
		# del <parentid> <start> <end> <objid>...
		(nil, r1) := split1(rest);
		(nil, r2) := split1(r1);
		(nil, r3) := split1(r2);
		(nil, ids) := sys->tokenize(r3, " \t");
		ad := 0;
		td := 0;
		for (; ids != nil; ids = tl ids) {
			oid := int hd ids;
			if (oid >= 0 && oid < len objs && objs[oid] != nil) {
				if (objs[oid].objtype == "agent")
					ad = 1;
				else if (objs[oid].objtype == "task")
					td = 1;
				objs[oid] = nil;
			}
		}
		return (ad, td);

	"tx" or "vis" or "clienttype" =>
		return (0, 0);

	"welcome" =>
		# welcome <name> <role> <model> <tier>
		(nm, r1) := split1(rest);
		(rl, nil) := split1(r1);
		myname = nm;
		myrole = rl;
		tkclient->settitle(top, sprint("Spree Agent Lobby — %s (%s)", myname, myrole));
		append_feed(top, sprint("[WELCOME] Joined as %s (%s)\n", myname, myrole), "meta");
		return (1, 0);

	"agent_joined" =>
		(nm, r1) := split1(rest);
		(rl, r2) := split1(r1);
		(mdl, r3) := split1(r2);
		(tr, caps) := split1(r3);
		append_feed(top, sprint("[JOIN] %s (%s, %s, %s) caps=%s\n", nm, rl, tr, mdl, caps), "join");
		return (1, 0);

	"agent_left" =>
		(nm, r1) := split1(rest);
		(rl, nil) := split1(r1);
		append_feed(top, sprint("[LEAVE] %s (%s)\n", nm, rl), "leave");
		return (1, 0);

	"agent_status" =>
		(nm, st) := split1(rest);
		append_feed(top, sprint("[STATUS] %s -> %s\n", nm, st), "meta");
		return (1, 0);

	"chat" =>
		(sender, r1) := split1(rest);
		(role, msg_esc) := split1(r1);
		append_feed(top, sprint("<%s/%s> %s\n", sender, role, unesc_line(msg_esc)), "chat");
		return (0, 0);

	"task_created" =>
		(tid_s, r1) := split1(rest);
		(from, r2) := split1(r1);
		(target, r3) := split1(r2);
		(cap, p_esc) := split1(r3);
		append_feed(top, sprint("[TASK #%s] %s delegated (target=%s cap=%s): %s\n",
			tid_s, from, target, cap, preview(unesc_line(p_esc), 110)), "task");
		return (0, 1);

	"task_assigned" =>
		(tid_s, r1) := split1(rest);
		(from, r2) := split1(r1);
		(asgn, r3) := split1(r2);
		(cap, nil) := split1(r3);
		append_feed(top, sprint("[ASSIGN #%s] %s -> %s (cap=%s)\n", tid_s, from, asgn, cap), "assign");
		return (1, 1);

	"task_pending" =>
		(tid_s, r1) := split1(rest);
		(from, r2) := split1(r1);
		(target, r3) := split1(r2);
		(cap, nil) := split1(r3);
		append_feed(top, sprint("[QUEUE #%s] from %s queued (target=%s cap=%s)\n", tid_s, from, target, cap), "warn");
		return (0, 1);

	"task_requeued" =>
		(tid_s, old_ag) := split1(rest);
		append_feed(top, sprint("[REQUEUE #%s] %s disconnected; returned to queue\n", tid_s, old_ag), "warn");
		return (0, 1);

	"task_progress" =>
		(tid_s, r1) := split1(rest);
		(ag, msg_esc) := split1(r1);
		append_feed(top, sprint("[PROG #%s %s] %s\n", tid_s, ag, unesc_line(msg_esc)), "prog");
		return (0, 0);

	"task_done" =>
		(tid_s, r1) := split1(rest);
		(ag, r2) := split1(r1);
		(cost, r3) := split1(r2);
		(ms, res_esc) := split1(r3);
		res := unesc_line(res_esc);
		tid := int tid_s;
		tobj := find_task_obj(tid);
		if (tobj != nil)
			tobj.fullres = res;
		append_feed(top, sprint("[DONE #%s %s] $%s, %sms -> %s\n",
			tid_s, ag, cost, ms, preview(res, 110)), "done");
		if (sel_tid == tid)
			show_task_detail(top, tid);
		return (1, 1);

	"task_failed" =>
		(tid_s, r1) := split1(rest);
		(ag, r2) := split1(r1);
		(cost, r3) := split1(r2);
		(ms, err_esc) := split1(r3);
		append_feed(top, sprint("[FAIL #%s %s] ($%s, %sms) %s\n",
			tid_s, ag, cost, ms, unesc_line(err_esc)), "fail");
		if (sel_tid == int tid_s)
			show_task_detail(top, sel_tid);
		return (1, 1);

	"task_cancelled" =>
		(tid_s, by) := split1(rest);
		append_feed(top, sprint("[CANCEL #%s] cancelled by %s\n", tid_s, by), "warn");
		if (sel_tid == int tid_s)
			show_task_detail(top, sel_tid);
		return (1, 1);

	* =>
		return (0, 0);
	}
}

# --- UI Rendering ---

render_agents(top: ref Tk->Toplevel)
{
	tk->cmd(top, ".upper.ag.f.txt delete 1.0 end");
	hdr := sprint("%-11s %-4s %-7s %-7s %-3s %-8s %s\n",
		"NAME", "ROLE", "TIER", "STATUS", "OK", "COST", "MODEL");
	tk->cmd(top, ".upper.ag.f.txt insert end " + tk->quote(hdr) + " hdr");

	cnt := 0;
	for (i := 0; i < len objs; i++) {
		o := objs[i];
		if (o == nil || o.objtype != "agent")
			continue;
		cnt++;
		nm := get_attr(o, "name");
		rl := get_attr(o, "role");
		tr := get_attr(o, "tier");
		st := get_attr(o, "status");
		tkid := get_attr(o, "task");
		dn := get_attr(o, "done");
		cs := get_attr(o, "cost");
		md := get_attr(o, "model");

		rshort := "obs";
		tag := "observer";
		if (rl == "principal") {
			rshort = "PRIN";
			tag = "principal";
		} else if (rl == "subordinate") {
			rshort = "SUB";
			if (tr == "local" || tr == "free")
				tag = "local";
			else
				tag = "lowcost";
		}
		if (st == "busy") {
			if (tkid != "")
				st = "busy#" + tkid;
			tag = "busy";
		}
		if (len cs > 7)
			cs = cs[0:7];
		line := sprint("%-11s %-4s %-7s %-7s %-3s $%-7s %s\n",
			trunc(nm, 11), rshort, trunc(tr, 7), trunc(st, 7), dn, cs, md);
		tk->cmd(top, ".upper.ag.f.txt insert end " + tk->quote(line) + " " + tag);
	}
	if (cnt == 0)
		tk->cmd(top, ".upper.ag.f.txt insert end {(no agents connected)\n} meta");
}

render_tasks(top: ref Tk->Toplevel)
{
	# Collect all task objects and sort descending by task id (newest first)
	list_t := array[len objs] of ref SObj;
	nt := 0;
	for (i := 0; i < len objs; i++) {
		o := objs[i];
		if (o != nil && o.objtype == "task")
			list_t[nt++] = o;
	}
	# Simple insertion sort descending by numeric id
	for (i = 1; i < nt; i++) {
		cur := list_t[i];
		cid := int get_attr(cur, "id");
		j := i - 1;
		while (j >= 0 && int get_attr(list_t[j], "id") < cid) {
			list_t[j + 1] = list_t[j];
			j--;
		}
		list_t[j + 1] = cur;
	}

	if (nt > len task_ids)
		task_ids = array[nt + 16] of int;
	ntask_rows = nt;

	tk->cmd(top, ".upper.tk.f.lb delete 0 end");
	sel_row := -1;
	for (i = 0; i < nt; i++) {
		o := list_t[i];
		tid := int get_attr(o, "id");
		task_ids[i] = tid;
		if (tid == sel_tid)
			sel_row = i;
		st := get_attr(o, "status");
		from := get_attr(o, "from");
		asgn := get_attr(o, "assignee");
		if (asgn == "")
			asgn = get_attr(o, "target");
		ms := get_attr(o, "elapsed_ms");
		pr := get_attr(o, "prompt");
		row := sprint("#%-3d [%-7s] %s->%s (%sms) %s",
			tid, trunc(st, 7), trunc(from, 8), trunc(asgn, 9), ms, preview(pr, 40));
		tk->cmd(top, ".upper.tk.f.lb insert end " + tk->quote(row));
	}
	if (sel_row >= 0)
		tk->cmd(top, sprint(".upper.tk.f.lb selection set %d", sel_row));
}

update_summary(top: ref Tk->Toplevel)
{
	nprin := 0;
	nsub := 0;
	nobs := 0;
	nbusy := 0;
	ntasks := 0;
	totcost := 0.0;

	for (i := 0; i < len objs; i++) {
		o := objs[i];
		if (o == nil)
			continue;
		if (o.objtype == "agent") {
			rl := get_attr(o, "role");
			if (rl == "principal") nprin++;
			else if (rl == "subordinate") nsub++;
			else nobs++;
			if (get_attr(o, "status") == "busy")
				nbusy++;
		} else if (o.objtype == "task") {
			ntasks++;
			totcost += real get_attr(o, "cost");
		}
	}
	info := sprint("Principal: %d | Subordinates: %d (%d busy) | Observers: %d | Tasks: %d | Total Cost: $%.5f",
		nprin, nsub, nbusy, nobs, ntasks, totcost);
	tk->cmd(top, ".bar.info configure -text " + tk->quote(info));
}

show_task_detail(top: ref Tk->Toplevel, tid: int)
{
	# Prefer reading full verbatim /n/spree/<dir>/task.<id> snapshot if mounted path is known
	if (mntdir != "" && cliquedir != "") {
		tpath := sprint("%s/%s/task.%d", mntdir, cliquedir, tid);
		(txt, err) := read_all(tpath);
		if (err == nil && txt != nil && txt != "") {
			set_detail(top, txt);
			return;
		}
	}
	o := find_task_obj(tid);
	if (o == nil) {
		set_detail(top, sprint("Task #%d not found.", tid));
		return;
	}
	res := o.fullres;
	if (res == "")
		res = get_attr(o, "result");
	s := sprint("Task #%d | status=%s | %s -> %s (cap=%s, model=%s, $%s, %sms)\nPrompt: %s\n",
		tid, get_attr(o, "status"), get_attr(o, "from"), get_attr(o, "assignee"),
		get_attr(o, "cap"), get_attr(o, "model"), get_attr(o, "cost"),
		get_attr(o, "elapsed_ms"), get_attr(o, "prompt"));
	if (res != "")
		s += "Result: " + res + "\n";
	e := get_attr(o, "error");
	if (e != "")
		s += "Error: " + e + "\n";
	set_detail(top, s);
}

load_history_log(top: ref Tk->Toplevel)
{
	if (mntdir == "" || cliquedir == "") {
		append_feed(top, "[INFO] History log path unavailable.\n", "meta");
		return;
	}
	lpath := sprint("%s/%s/log", mntdir, cliquedir);
	(txt, err) := read_all(lpath);
	if (err != nil || txt == nil) {
		append_feed(top, sprint("[ERR] Cannot read %s: %s\n", lpath, err), "fail");
		return;
	}
	append_feed(top, "--- Lobby History (" + lpath + ") ---\n", "meta");
	append_feed(top, txt, "meta");
	append_feed(top, "--- End History ---\n", "meta");
}

set_detail(top: ref Tk->Toplevel, s: string)
{
	tk->cmd(top, ".det.f.txt delete 1.0 end");
	tk->cmd(top, ".det.f.txt insert end " + tk->quote(s));
}

append_feed(top: ref Tk->Toplevel, s, tag: string)
{
	if (s == nil || s == "")
		return;
	if (tag != nil && tag != "")
		tk->cmd(top, ".feed.f.txt insert end " + tk->quote(s) + " " + tag);
	else
		tk->cmd(top, ".feed.f.txt insert end " + tk->quote(s));
	tk->cmd(top, ".feed.f.txt see end");
}

# --- Object Helpers ---

ensure_obj_cap(oid: int)
{
	if (oid < len objs)
		return;
	n := len objs * 2;
	if (n <= oid)
		n = oid + 32;
	na := array[n] of ref SObj;
	na[0:] = objs;
	objs = na;
}

set_attr(o: ref SObj, name, val: string)
{
	for (al := o.attrs; al != nil; al = tl al) {
		if ((hd al).name == name) {
			(hd al).val = val;
			return;
		}
	}
	o.attrs = ref Attr(name, val) :: o.attrs;
}

get_attr(o: ref SObj, name: string): string
{
	for (al := o.attrs; al != nil; al = tl al)
		if ((hd al).name == name)
			return (hd al).val;
	return "";
}

find_task_obj(tid: int): ref SObj
{
	if (tid <= 0)
		return nil;
	for (i := 0; i < len objs; i++) {
		o := objs[i];
		if (o != nil && o.objtype == "task" && int get_attr(o, "id") == tid)
			return o;
	}
	return nil;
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

trunc(s: string, maxn: int): string
{
	if (len s <= maxn)
		return s;
	if (maxn > 1)
		return s[0:maxn-1] + "~";
	return s[0:maxn];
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
