implement WmStore;

#
# wm/store — Styx-backed Inferno !Store App & Card Catalog Browser.
#
# Reads /n/store/catalog (auto-launching local storefs if not mounted),
# filters by category or search text, displays app metadata, and launches
# any !App directly.
#

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "draw.m";
include "tk.m";
	tk: Tk;
include "tkclient.m";
	tkclient: Tkclient;
include "string.m";
	str: String;
include "sh.m";
	sh: Sh;

WmStore: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

Item: adt {
	name:   string;
	cat:    string;
	status: string;
	target: string;
	desc:   string;
};

gctxt: ref Draw->Context;
top: ref Tk->Toplevel;
all_items: array of ref Item;
shown: array of ref Item;
cur_cat := "All";
selected := -1;
store_mnt := "/n/store";

cmd(t: ref Tk->Toplevel, s: string): string
{
	r := tk->cmd(t, s);
	if(len r > 0 && r[0] == '!')
		sys->fprint(sys->fildes(2), "store tk error: %s [%s]\n", r, s);
	return r;
}

tkquote(s: string): string
{
	out := "{";
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c == '{' || c == '}' || c == '\\')
			out += "\\";
		out[len out] = c;
	}
	return out + "}";
}

contains_ci(hay, needle: string): int
{
	if(needle == nil || needle == "")
		return 1;
	h := str->tolower(hay);
	n := str->tolower(needle);
	(l, r) := str->splitstrl(h, n);
	return len r > 0 || l != h;
}

read_all(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return nil;
	out := "";
	buf := array[8192] of byte;
	for(;;) {
		n := sys->read(fd, buf, len buf);
		if(n <= 0) break;
		out += string buf[0:n];
	}
	return out;
}

load_catalog()
{
	txt := read_all(store_mnt + "/catalog");
	if(txt == nil) {
		# Start a local storefs on /n/store
		sh->system(gctxt, sprint("load std; mkdir -p %s; storefs -m %s", store_mnt, store_mnt));
		txt = read_all(store_mnt + "/catalog");
	}
	if(txt == nil) {
		all_items = array[0] of ref Item;
		return;
	}
	(nil, lines) := sys->tokenize(txt, "\n");
	ilist: list of ref Item;
	cnt := 0;
	for(; lines != nil; lines = tl lines) {
		(nt, toks) := sys->tokenize(hd lines, "\t");
		if(nt < 5) continue;
		nm := hd toks; toks = tl toks;
		cat := hd toks; toks = tl toks;
		st := hd toks; toks = tl toks;
		tgt := hd toks; toks = tl toks;
		desc := hd toks;
		ilist = ref Item(nm, cat, st, tgt, desc) :: ilist;
		cnt++;
	}
	all_items = array[cnt] of ref Item;
	for(i := cnt - 1; i >= 0; i--) {
		all_items[i] = hd ilist;
		ilist = tl ilist;
	}
}

refresh_list()
{
	flt := cmd(top, ".top.q get");
	cmd(top, ".mid.l delete 0 end");
	slist: list of ref Item;
	cnt := 0;
	for(i := 0; i < len all_items; i++) {
		it := all_items[i];
		if(cur_cat != "All" && it.cat != cur_cat)
			continue;
		if(!contains_ci(it.name + " " + it.desc + " " + it.cat, flt))
			continue;
		slist = it :: slist;
		cnt++;
	}
	shown = array[cnt] of ref Item;
	for(i = cnt - 1; i >= 0; i--) {
		shown[i] = hd slist;
		slist = tl slist;
	}
	for(i = 0; i < len shown; i++) {
		it := shown[i];
		row := sprint("%-14s  [%-17s]  %s", it.name, it.cat, it.desc);
		cmd(top, sprint(".mid.l insert end %s", tkquote(row)));
	}
	selected = -1;
	cmd(top, sprint(".status configure -text %s",
		tkquote(sprint("Category: %s  |  Showing %d / %d !Apps (source: %s)", cur_cat, len shown, len all_items, store_mnt))));
	cmd(top, "update");
}

show_details(idx: int)
{
	if(idx < 0 || idx >= len shown)
		return;
	selected = idx;
	it := shown[idx];
	run_txt := read_all(store_mnt + "/pkg/" + it.name + "/run");
	if(run_txt == nil) run_txt = "";
	body := sprint("App: %s\nCategory: %s\nStatus: %s\nTarget: %s\n\n%s\n\n--- !Run ---\n%s",
		it.name, it.cat, it.status, it.target, it.desc, run_txt);
	cmd(top, ".det.t delete 1.0 end");
	cmd(top, sprint(".det.t insert end %s", tkquote(body)));
	cmd(top, "update");
}

launch_selected()
{
	if(selected < 0 || selected >= len shown)
		return;
	it := shown[selected];
	spawn run_bg(sprint("/Apps/%s/!Run", it.name));
	cmd(top, sprint(".status configure -text %s", tkquote("Launched " + it.name)));
	cmd(top, "update");
}

run_bg(c: string)
{
	if(sh != nil)
		sh->system(gctxt, c);
}

init(ctxt: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	tk = load Tk Tk->PATH;
	tkclient = load Tkclient Tkclient->PATH;
	str = load String String->PATH;
	sh = load Sh Sh->PATH;

	sys->pctl(Sys->NEWPGRP, nil);
	gctxt = ctxt;
	tkclient->init();

	if(len args >= 2)
		store_mnt = hd tl args;

	wmctl: chan of string;
	(top, wmctl) = tkclient->toplevel(ctxt, "", "Inferno !Store", Tkclient->Appl);
	evch := chan of string;
	tk->namechan(top, evch, "ev");

	cfg := array[] of {
		"frame .top -bg #e6ecf2",
		"label .top.ql -text {Search:} -bg #e6ecf2",
		"entry .top.q -width 22 -bg white",
		"button .top.go -text {Filter} -command {send ev filter}",
		"button .top.ref -text {Refresh} -command {send ev refresh}",
		"button .top.launch -text {Launch !App} -bg #2b9348 -fg white -command {send ev launch}",
		"pack .top.ql .top.q .top.go .top.ref .top.launch -side left -padx 3 -pady 4",

		"frame .cats -bg #dce3ea",
		"button .cats.all -text {All} -command {send ev cat All}",
		"button .cats.ai -text {AI & Agents} -command {send ev cat AI}",
		"button .cats.cs -text {Compute & Science} -command {send ev cat Compute}",
		"button .cats.net -text {Network} -command {send ev cat Network}",
		"button .cats.sys -text {System} -command {send ev cat System}",
		"button .cats.prod -text {Productivity} -command {send ev cat Productivity}",
		"button .cats.fun -text {Media & Fun} -command {send ev cat Media}",
		"pack .cats.all .cats.ai .cats.cs .cats.net .cats.sys .cats.prod .cats.fun -side left -padx 2 -pady 2",

		"frame .mid",
		"listbox .mid.l -width 74 -height 14 -bg white -yscrollcommand {.mid.sb set}",
		"scrollbar .mid.sb -command {.mid.l yview}",
		"pack .mid.sb -side right -fill y",
		"pack .mid.l -side left -fill both -expand 1",

		"frame .det",
		"text .det.t -width 74 -height 9 -bg #fafbfc -yscrollcommand {.det.sb set}",
		"scrollbar .det.sb -command {.det.t yview}",
		"pack .det.sb -side right -fill y",
		"pack .det.t -side left -fill both -expand 1",

		"label .status -text {Loading catalog...} -anchor w -bg #dce3ea",
		"pack .top .cats -fill x",
		"pack .mid -fill both -expand 1",
		"pack .det -fill x",
		"pack .status -fill x",

		"bind .top.q <Key-\n> {send ev filter}",
		"bind .mid.l <ButtonRelease-1> +{send ev sel}",
		"bind .mid.l <Double-Button-1> +{send ev launch}",
	};
	for(i := 0; i < len cfg; i++)
		cmd(top, cfg[i]);

	load_catalog();
	refresh_list();

	tkclient->onscreen(top, nil);
	tkclient->startinput(top, "kbd" :: "ptr" :: nil);

	for(;;) alt {
	s := <-top.ctxt.kbd =>
		tk->keyboard(top, s);
	s := <-top.ctxt.ptr =>
		tk->pointer(top, *s);
	s := <-top.ctxt.ctl or s = <-top.wreq or s = <-wmctl =>
		tkclient->wmctl(top, s);
	ev := <-evch =>
		(nt, toks) := sys->tokenize(ev, " ");
		if(nt < 1) continue;
		case hd toks {
		"filter" =>
			refresh_list();
		"refresh" =>
			fd := sys->open(store_mnt + "/ctl", Sys->OWRITE);
			if(fd != nil) {
				b := array of byte "refresh";
				sys->write(fd, b, len b);
			}
			load_catalog();
			refresh_list();
		"cat" =>
			if(nt >= 2) {
				case hd tl toks {
				"All" =>          cur_cat = "All";
				"AI" =>           cur_cat = "AI & Agents";
				"Compute" =>      cur_cat = "Compute & Science";
				"Network" =>      cur_cat = "Network";
				"System" =>       cur_cat = "System";
				"Productivity" => cur_cat = "Productivity";
				"Media" =>        cur_cat = "Media & Fun";
				}
				refresh_list();
			}
		"sel" =>
			sstr := cmd(top, ".mid.l curselection");
			if(sstr != "")
				show_details(int sstr);
		"launch" =>
			sstr := cmd(top, ".mid.l curselection");
			if(sstr != "")
				show_details(int sstr);
			launch_selected();
		}
	}
}
