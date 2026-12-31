implement Query;

#
# Copyright © 2003 Vita Nuova Holdings Limited.  All rights reserved.
# Updated to improve registry navigation: by-resource/by-host grouping,
# expand all, live service details panel, and quick Mount/Shell/Connect/View/Claw actions.
#

include "sys.m";
	sys : Sys;
include "draw.m";
	draw: Draw;
	Display, Rect, Image: import draw;
include "tk.m";
	tk: Tk;
include "tkclient.m";
	tkclient: Tkclient;
include "readdir.m";
	readdir: Readdir;
include "sh.m";
include "workdir.m";
include "registries.m";
	registries: Registries;
	Service, Attributes: import registries;
include "grid/pathreader.m";
	reader: PathReader;
include "grid/browser.m";
	browser: Browser;
	Browse, File: import browser;
include "grid/srvbrowse.m";
	srvbrowse: Srvbrowse;
include "grid/fbrowse.m";
include "grid/announce.m";
	announce: Announce;

srvfilter : list of list of (string, string);
byhost := 0;

Query : module {
	init : fn (context : ref Draw->Context, nil : list of string);
	readpath: fn (dir: File): (array of ref sys->Dir, int);
};

ensurecs()
{
	if (sys->stat("/net/cs").t0 >= 0)
		return;
	cs := load Command "/dis/ndb/cs.dis";
	if (cs != nil)
		cs->init(nil, "cs" :: nil);
}

realinit()
{
	sys = load Sys Sys->PATH;
	if (sys == nil)
		badmod(Sys->PATH);
	readdir = load Readdir Readdir->PATH;
	if (readdir == nil)
		badmod(Readdir->PATH);
	draw = load Draw Draw->PATH;
	if (draw == nil)
		badmod(Draw->PATH);
	tk = load Tk Tk->PATH;
	if (tk == nil)
		badmod(Tk->PATH);
	tkclient = load Tkclient Tkclient->PATH;
	if (tkclient == nil)
		badmod(Tkclient->PATH);
	tkclient->init();
	workdir := load Workdir Workdir->PATH;
	if (workdir == nil)
		badmod(Workdir->PATH);
	registries = load Registries Registries->PATH;
	if (registries == nil)
		badmod(Registries->PATH);
	registries->init();
	browser = load Browser Browser->PATH;
	if (browser == nil)
		badmod(Browser->PATH);
	browser->init();
	ensurecs();
	srvbrowse = load Srvbrowse Srvbrowse->PATH;
	if (srvbrowse == nil)
		badmod(Srvbrowse->PATH);
	srvbrowse->init();
	announce = load Announce Announce->PATH;
	if (announce == nil)
		badmod(Announce->PATH);
	announce->init();
	reader = load PathReader "$self";
	if (reader == nil)
		badmod("PathReader");
}

init(ctxt : ref Draw->Context, nil: list of string)
{
	realinit();
	spawn start(ctxt, 1);
}

start(ctxt: ref Draw->Context, standalone: int)
{
	sys->pctl(sys->FORKNS | sys->NEWPGRP, nil);
	if (ctxt == nil)
		ctxt = tkclient->makedrawcontext();

	if (standalone)
		sys->create("/tmp/query", sys->OREAD, sys->DMDIR | 8r777);
	(top, titlebar) := tkclient->toplevel(ctxt,"","Registry Browser", tkclient->Appl);
	butchan := chan of string;
	tk->namechan(top, butchan, "butchan");
	browsechan := chan of string;
	tk->namechan(top, browsechan, "browsechan");
	br := Browse.new(top, "browsechan", "services/", "Services", 1, reader);
	br.addopened(File ("services/", nil), 1);
	srvbrowse->refreshservices(srvfilter);
	br.refresh();

	for (ik := 0; ik < len mainscreen; ik++)
		tkcmd(top, mainscreen[ik]);

	tkcmd(top, "pack .f -fill both -expand 1; pack propagate . 0");
	showdetails(top, nil);
	title := "";
	resize(top, 560, 520);
	tkclient->onscreen(top, nil);
	tkclient->startinput(top, "kbd"::"ptr"::nil);
	tkpath: string;
	main: for (;;) {
		alt {
		s := <-top.ctxt.kbd =>
			tk->keyboard(top, s);
		s := <-top.ctxt.ptr =>
			tk->pointer(top, *s);
		inp := <-browsechan =>
			(nil, lst) := sys->tokenize(inp, " \n\t");
			if (len lst > 1)
				tkpath = hd tl lst;
			selected := br.getselected(0);
			br.defaultaction(lst, nil);
			if (!File.eq(selected, br.getselected(0))) {
				sf := br.selected[0].file;
				srvc := resolveService(sf);
				actionbutton(top, sf.path, br.selected[0].tkpath, srvc);
				showdetails(top, srvc);
			}
			tkcmd(top, "update");
		inp := <-butchan =>
			(nil, lst) := sys->tokenize(inp, " \n\t");
			if (len lst > 1)
				tkpath = hd tl lst;
			case hd lst {
				"search" =>
					if (tl lst == nil)
						spawn srvbrowse->searchwin(ctxt, butchan, nil);
					else {
						if (hd tl lst == "select") {
							file := hd tl tl lst;
							for (tmp := tl tl tl lst; tl tmp != nil; tmp = tl tmp)
								file += " "+hd tmp;
							qid := hd tmp;
							if (byhost) {
								byhost = 0;
								tkcmd(top, ".f.ftop.bg configure -text {By Host}");
								br.root = "services/";
								br.rlabel = "Services";
								br.opened = File("services/", nil) :: nil;
								br.refresh();
							}
							br.gotoselectfile(File (file, qid));
							sf := br.selected[0].file;
							srvc := resolveService(sf);
							actionbutton(top, sf.path, br.selected[0].tkpath, srvc);
							showdetails(top, srvc);
						}
						else if (hd tl lst == "search") {
							srvbrowse->refreshservices(srvfilter);
							br.refresh();
						}
					}
				"refresh" =>
					srvbrowse->refreshservices(srvfilter);
					br.refresh();
					actionbutton(top, nil, nil, nil);
					showdetails(top, nil);
				"group" =>
					byhost = !byhost;
					if (byhost) {
						tkcmd(top, ".f.ftop.bg configure -text {By Resource}");
						br.root = "hosts/";
						br.rlabel = "Hosts";
						br.opened = File("hosts/", nil) :: nil;
					} else {
						tkcmd(top, ".f.ftop.bg configure -text {By Host}");
						br.root = "services/";
						br.rlabel = "Services";
						br.opened = File("services/", nil) :: nil;
					}
					br.refresh();
					actionbutton(top, nil, nil, nil);
					showdetails(top, nil);
				"expand" =>
					expandgroups(br);
					br.refresh();
				"mount" =>
					fp := br.getpath(tkpath);
					if (fp != nil) {
						srvc := resolveService(*fp);
						if (srvc != nil)
							spawn mountsrv(ctxt, *fp, srvc, getcoords(top));
					}
				"shell" =>
					fp := br.getpath(tkpath);
					if (fp != nil) {
						srvc := resolveService(*fp);
						if (srvc != nil)
							spawn shellsrv(ctxt, srvc);
					}
				"connect" =>
					fp := br.getpath(tkpath);
					if (fp != nil) {
						srvc := resolveService(*fp);
						if (srvc != nil)
							spawn connectsrv(ctxt, srvc);
					}
				"clawui" =>
					fp := br.getpath(tkpath);
					if (fp != nil) {
						srvc := resolveService(*fp);
						if (srvc != nil)
							spawn launchclaw(ctxt, srvc);
					}
				"viewcam" =>
					fp := br.getpath(tkpath);
					if (fp != nil) {
						srvc := resolveService(*fp);
						if (srvc != nil)
							spawn viewcam(ctxt, srvc);
					}
				"watchlobby" =>
					fp := br.getpath(tkpath);
					if (fp != nil) {
						srvc := resolveService(*fp);
						if (srvc != nil)
							spawn watchlobby(ctxt, srvc);
					}
				"browsefs" =>
					fp := br.getpath(tkpath);
					if (fp != nil) {
						srvc := resolveService(*fp);
						if (srvc != nil)
							spawn browsefs(ctxt, srvc);
					}
				"testtts" =>
					fp := br.getpath(tkpath);
					if (fp != nil) {
						srvc := resolveService(*fp);
						if (srvc != nil)
							spawn testtts(srvc);
					}
				* =>
					break;
			}
			tkcmd(top, "update");

		title = <-top.ctxt.ctl or
		title = <-top.wreq or
		title = <-titlebar =>
			if (title == "exit")
				break main;
			tkclient->wmctl(top, title);
		}
	}
	killg(sys->pctl(0,nil));
}

expandgroups(br: ref Browse)
{
	rootf := File(br.root, nil);
	(dirs, nil) := readpath(rootf);
	opened: list of File = nil;
	opened = rootf :: opened;
	for (i := 0; i < len dirs; i++) {
		df := File(br.root + dirs[i].name + "/", nil);
		opened = df :: opened;
	}
	br.opened = opened;
}

resize(top: ref Tk->Toplevel, w, h: int)
{
	tkcmd(top, ". configure -x 0 -width "+string min(top.screenr.dx(), w));
	tkcmd(top, ". configure -y 0 -height "+string min(top.screenr.dy(), h));
}

min(a, b: int): int
{
	if (a < b)
		return a;
	return b;
}

# Resolve a Browser File to its Registries->Service in either By Resource or By Host mode
resolveService(file: File): ref Service
{
	if (file.path == nil)
		return nil;
	(n, nil) := sys->tokenize(file.path, "/");
	if (n < 3)
		return nil;
	if (file.qid != nil) {
		for (tmpl := srvbrowse->services; tmpl != nil; tmpl = tl tmpl) {
			srvc := hd tmpl;
			if (srvbrowse->getqid(srvc) == file.qid)
				return srvc;
		}
	}
	if (!byhost && n == 3) {
		lsrv := srvbrowse->servicepath2Service(file.path, file.qid);
		if (lsrv != nil)
			return hd lsrv;
	}
	return nil;
}

showdetails(top: ref Tk->Toplevel, srvc: ref Service)
{
	tkcmd(top, ".f.info delete 1.0 end");
	if (srvc == nil) {
		cnt := len srvbrowse->services;
		msg := sys->sprint("%d services in registry. Expand a category or click Expand, then select a service.", cnt);
		tkcmd(top, ".f.info insert end {" + msg + "}");
		return;
	}
	res := srvc.attrs.get("resource");
	if (res == nil) res = "Other";
	sysn := srvc.attrs.get("sysname");
	if (sysn == nil) sysn = "-";
	proto := srvc.attrs.get("proto");
	if (proto == nil) proto = "styx";
	auth := srvc.attrs.get("auth");
	if (auth == nil) auth = "default";

	txt := sys->sprint("Address:  %s\nResource: %s   Host: %s   Proto: %s   Auth: %s",
		srvc.addr, res, sysn, proto, auth);
	if (srvc.attrs != nil) {
		extras := "";
		for (al := srvc.attrs.attrs; al != nil; al = tl al) {
			(k, v) := hd al;
			if (k == "resource" || k == "sysname" || k == "proto" || k == "auth")
				continue;
			if (extras != "")
				extras += "   ";
			extras += k + "=" + v;
		}
		if (extras != "")
			txt += "\nAttrs:    " + extras;
	}
	tkcmd(top, ".f.info insert end {" + tkquote(txt) + "}");
}

tkquote(s: string): string
{
	out := "";
	for (i := 0; i < len s; i++) {
		c := s[i];
		if (c == '{' || c == '}')
			c = ' ';
		out[len out] = c;
	}
	return out;
}

nactionbuttons := 0;
actionbutton(top: ref Tk->Toplevel, path, tkpath: string, srvc: ref Service)
{
	for (i := 0; i < nactionbuttons; i++) {
		tkcmd(top, "grid forget .f.ftop.baction"+string i);
		tkcmd(top, "destroy .f.ftop.baction"+string i);
	}
	if (path == nil || srvc == nil) {
		nactionbuttons = 0;
		return;
	}
	(n, nil) := sys->tokenize(path, "/");
	buttons : list of (string, string) = nil;
	if (n == 3) {
		proto := srvc.attrs.get("proto");
		res := srvc.attrs.get("resource");
		if (proto == "rstyxd") {
			buttons = ("Connect", "connect "+tkpath) :: buttons;
		} else {
			if (res == "claw")
				buttons = ("Claw UI", "clawui "+tkpath) :: buttons;
			else if (res == "camera")
				buttons = ("View", "viewcam "+tkpath) :: buttons;
			else if (res == "spree")
				buttons = ("Watch Lobby", "watchlobby "+tkpath) :: buttons;
			else if (res == "tts")
				buttons = ("Test TTS", "testtts "+tkpath) :: buttons;
			else if (res == "fs")
				buttons = ("Filer", "browsefs "+tkpath) :: buttons;
			buttons = ("Shell", "shell "+tkpath) :: buttons;
			buttons = ("Mount", "mount "+tkpath) :: buttons;
		}
	}

	nactionbuttons = len buttons;
	for (i = 0; i < nactionbuttons; i++) {
		name := ".f.ftop.baction"+string i+" ";
		(text, cmd) := hd buttons;
		tkcmd(top, "button "+name+"-text {"+text+"} "+
				"-font /fonts/charon/bold.normal.font "+
				"-command {send butchan "+cmd+"}");
		tkcmd(top, "grid "+name+" -row 0 -column "+string (5+i));
		buttons = tl buttons;
	}
}

kill(pid: int)
{
	if ((fd := sys->open("/prog/" + string pid + "/ctl", Sys->OWRITE)) != nil)
		sys->fprint(fd, "kill");
}

killg(pid: int)
{
	if ((fd := sys->open("/prog/" + string pid + "/ctl", Sys->OWRITE)) != nil)
		sys->fprint(fd, "killgrp");
}

mainscreen := array[] of {
	"frame .f",
	"frame .f.ftop",
	"variable opt command",
	"button .f.ftop.br -text {Refresh} -command {send butchan refresh} -font /fonts/charon/bold.normal.font",
	"button .f.ftop.bs -text {Search} -command {send butchan search} -font /fonts/charon/bold.normal.font",
	"button .f.ftop.bg -text {By Host} -command {send butchan group} -font /fonts/charon/bold.normal.font",
	"button .f.ftop.be -text {Expand} -command {send butchan expand} -font /fonts/charon/bold.normal.font",
	"grid .f.ftop.br .f.ftop.bs .f.ftop.bg .f.ftop.be -row 0",
	"grid columnconfigure .f.ftop 4 -minsize 16",
	"grid .f.ftop -row 0 -column 0 -pady 2 -sticky w",
	"label .f.l -text { } -height 1 -bg #336699",
	"grid .f.l -row 1 -column 0 -sticky ew",
	"grid .fbrowse -in .f -row 2 -column 0 -sticky nsew",
	"text .f.info -height 56 -bg #f4f6f8 -borderwidth 1 -relief sunken -font /fonts/charon/plain.normal.font -wrap word",
	"grid .f.info -row 3 -column 0 -sticky ew -padx 2 -pady 2",

	"grid columnconfigure .f 0 -weight 1",
	"grid rowconfigure .f 2 -weight 1",

	"bind .Wm_t <Button-1> +{focus .Wm_t}",
	"bind .Wm_t.title <Button-1> +{focus .Wm_t}",
	"focus .Wm_t",
};

# Host-grouped tree reader for By Host mode
readhostpath(dir: File): (array of ref sys->Dir, int)
{
	res : list of (string, string) = nil;
	(nil, lst) := sys->tokenize(dir.path, "/");
	l := len lst;
	phost, pname: string;
	pattrib := 0;
	if (l > 1)
		phost = hd tl lst;
	if (l > 2)
		pname = hd tl tl lst;
	if (l == 4 && hd tl tl tl lst == "attributes")
		pattrib = 1;
	qid := int dir.qid;

	for (tmpl := srvbrowse->services; tmpl != nil; tmpl = tl tmpl) {
		srvc := hd tmpl;
		host := cleanseg(srvc.attrs.get("sysname"));
		if (host == nil || host == "")
			host = "unknown";
		(resource, nil) := srvbrowse->getresname(srvc);
		qual := srvc.attrs.get("service");
		if (qual == nil) qual = srvc.attrs.get("model");
		if (qual == nil) qual = srvc.attrs.get("speaker");
		if (qual == nil) qual = srvc.attrs.get("mic");
		if (qual == nil) qual = srvc.attrs.get("description");
		sname := resource;
		if (qual != nil && qual != "")
			sname += " (" + cleanseg(qual) + ")";
		else
			sname += " (" + cleanseg(srvc.addr) + ")";

		if (l == 1) {
			if (!isin(res, host))
				res = (host, nil) :: res;
		} else if (l == 2) {
			if (host == phost)
				res = (sname, srvbrowse->getqid(srvc)) :: res;
		} else if (l == 3) {
			if (host == phost && sname == pname && qid == int srvbrowse->getqid(srvc)) {
				if (srvc.attrs != nil)
					res = ("attributes", srvbrowse->getqid(srvc)) :: res;
				res = ("address:\0"+srvc.addr, srvbrowse->getqid(srvc)) :: res;
				break;
			}
		} else if (l == 4) {
			if (host == phost && sname == pname && pattrib && qid == int srvbrowse->getqid(srvc)) {
				for (al := srvc.attrs.attrs; al != nil; al = tl al) {
					(k, v) := hd al;
					res = (k + ":\0" + v, srvbrowse->getqid(srvc)) :: res;
				}
				break;
			}
		}
	}

	resa := array[len res] of ref sys->Dir;
	i := len resa - 1;
	for (; res != nil; res = tl res) {
		d : sys->Dir;
		sqid : string;
		(d.name, sqid) = hd res;
		if (l < 3 || d.name == "attributes")
			d.mode = 8r777 | sys->DMDIR;
		else
			d.mode = 8r777;
		if (sqid != nil)
			d.qid.path = big sqid;
		resa[i--] = ref d;
	}
	dups := 0;
	if (l >= 2)
		dups = 1;
	return (resa, dups);
}

isin(l: list of (string, string), s: string): int
{
	for (; l != nil; l = tl l)
		if ((hd l).t0 == s)
			return 1;
	return 0;
}

cleanseg(s: string): string
{
	if (s == nil)
		return nil;
	out := "";
	for (i := 0; i < len s; i++) {
		c := s[i];
		if (c == '/')
			c = '-';
		else if (c == '{' || c == '}' || c == '\n' || c == '\r')
			c = ' ';
		out[len out] = c;
	}
	return out;
}

readpath(dir: File): (array of ref sys->Dir, int)
{
	if (byhost)
		return readhostpath(dir);
	return srvbrowse->servicepath2Dir(dir.path, int dir.qid);
}

badmod(path: string)
{
	sys->print("Query: failed to load %s: %r\n",path);
	exit;
}

# --- Quick Actions ---

shellsrv(ctxt: ref Draw->Context, srvc: ref Service)
{
	sys->pctl(Sys->FORKNS | Sys->NEWPGRP, nil);
	attached := srvc.attach(nil, nil);
	if (attached == nil) {
		sys->print("Query: attach %s failed: %r\n", srvc.addr);
		return;
	}
	res := cleanseg(srvc.attrs.get("resource"));
	if (res == nil || res == "")
		res = "service";
	mnt := "/n/" + res;
	if (sys->stat(mnt).t0 < 0)
		sys->create(mnt, Sys->OREAD, Sys->DMDIR | 8r755);
	if (sys->mount(attached.fd, nil, mnt, Sys->MREPL | Sys->MCREATE, nil) < 0) {
		sys->print("Query: mount %s on %s failed: %r\n", srvc.addr, mnt);
		return;
	}
	sys->chdir(mnt);
	wmsh := load Command "/dis/wm/sh.dis";
	if (wmsh != nil)
		wmsh->init(ctxt, "wm/sh" :: nil);
}

connectsrv(ctxt: ref Draw->Context, srvc: ref Service)
{
	sys->pctl(Sys->FORKNS | Sys->NEWPGRP, nil);
	auth := srvc.attrs.get("auth");
	cmd := "rcmd " + srvc.addr;
	if (auth == "none")
		cmd = "rcmd -A " + srvc.addr;
	wmsh := load Command "/dis/wm/sh.dis";
	if (wmsh != nil)
		wmsh->init(ctxt, "wm/sh" :: "-c" :: cmd :: nil);
}

launchclaw(ctxt: ref Draw->Context, srvc: ref Service)
{
	sys->pctl(Sys->FORKNS | Sys->NEWPGRP, nil);
	wmclaw := load Command "/dis/wm/claw.dis";
	if (wmclaw != nil)
		wmclaw->init(ctxt, "wm/claw" :: "-a" :: srvc.addr :: nil);
}

viewcam(ctxt: ref Draw->Context, srvc: ref Service)
{
	sys->pctl(Sys->FORKNS | Sys->NEWPGRP, nil);
	attached := srvc.attach(nil, nil);
	if (attached == nil) {
		sys->print("Query: attach camera %s failed: %r\n", srvc.addr);
		return;
	}
	mnt := "/n/camera";
	if (sys->stat(mnt).t0 < 0)
		sys->create(mnt, Sys->OREAD, Sys->DMDIR | 8r755);
	if (sys->mount(attached.fd, nil, mnt, Sys->MREPL, nil) < 0) {
		sys->print("Query: mount camera %s failed: %r\n", srvc.addr);
		return;
	}
	imgf := srvc.attrs.get("file");
	if (imgf == nil || imgf == "")
		imgf = "image.jpg";
	view := load Command "/dis/wm/view.dis";
	if (view != nil)
		view->init(ctxt, "wm/view" :: (mnt + "/" + imgf) :: nil);
}

watchlobby(ctxt: ref Draw->Context, srvc: ref Service)
{
	sys->pctl(Sys->FORKNS | Sys->NEWPGRP, nil);
	attached := srvc.attach(nil, nil);
	if (attached == nil) {
		sys->print("Query: attach spree %s failed: %r\n", srvc.addr);
		return;
	}
	mnt := "/n/spree";
	if (sys->stat(mnt).t0 < 0)
		sys->create(mnt, Sys->OREAD, Sys->DMDIR | 8r755);
	if (sys->mount(attached.fd, nil, mnt, Sys->MREPL | Sys->MCREATE, nil) < 0) {
		sys->print("Query: mount spree %s failed: %r\n", srvc.addr);
		return;
	}
	join := load Command "/dis/spree/join.dis";
	if (join != nil)
		join->init(ctxt, "spree/join" :: "-d" :: mnt :: "-j" :: "watch" :: "0" :: nil);
}

browsefs(ctxt: ref Draw->Context, srvc: ref Service)
{
	sys->pctl(Sys->FORKNS | Sys->NEWPGRP, nil);
	attached := srvc.attach(nil, nil);
	if (attached == nil) {
		sys->print("Query: attach %s failed: %r\n", srvc.addr);
		return;
	}
	res := cleanseg(srvc.attrs.get("resource"));
	if (res == nil || res == "")
		res = "fs";
	mnt := "/n/" + res;
	if (sys->stat(mnt).t0 < 0)
		sys->create(mnt, Sys->OREAD, Sys->DMDIR | 8r755);
	if (sys->mount(attached.fd, nil, mnt, Sys->MREPL | Sys->MCREATE, nil) < 0) {
		sys->print("Query: mount %s on %s failed: %r\n", srvc.addr, mnt);
		return;
	}
	wmdir := load Command "/dis/wm/dir.dis";
	if (wmdir != nil)
		wmdir->init(ctxt, "wm/dir" :: mnt :: nil);
}

testtts(srvc: ref Service)
{
	sys->pctl(Sys->FORKNS | Sys->NEWPGRP, nil);
	attached := srvc.attach(nil, nil);
	if (attached == nil)
		return;
	if (sys->stat("/n/tts").t0 < 0)
		sys->create("/n/tts", Sys->OREAD, Sys->DMDIR | 8r755);
	if (sys->mount(attached.fd, nil, "/n/tts", Sys->MREPL | Sys->MCREATE, nil) < 0)
		return;

	# Find a speaker-capable audio service in registry
	audsrv: ref Service = nil;
	for (l := srvbrowse->services; l != nil; l = tl l) {
		s := hd l;
		if (s.attrs.get("resource") == "audio" && s.attrs.get("speaker") != nil) {
			audsrv = s;
			break;
		}
	}
	if (audsrv == nil) {
		sys->print("Query: no speaker-capable audio service found in registry\n");
		return;
	}
	aatt := audsrv.attach(nil, nil);
	if (aatt == nil)
		return;
	if (sys->stat("/n/audio").t0 < 0)
		sys->create("/n/audio", Sys->OREAD, Sys->DMDIR | 8r755);
	if (sys->mount(aatt.fd, nil, "/n/audio", Sys->MREPL | Sys->MCREATE, nil) < 0)
		return;

	tfd := sys->open("/n/tts/say", Sys->ORDWR);
	afd := sys->open("/n/audio/audio", Sys->OWRITE);
	if (tfd == nil || afd == nil)
		return;
	msg := array of byte "Inferno registry audio check";
	sys->write(tfd, msg, len msg);
	buf := array[8192] of byte;
	for (;;) {
		n := sys->read(tfd, buf, len buf);
		if (n <= 0)
			break;
		sys->write(afd, buf, n);
	}
}

mountscr := array[] of {
	"frame .f -borderwidth 2 -relief raised",
	"text .f.t -width 200 -height 60 -borderwidth 1 -bg white -font /fonts/charon/plain.normal.font",
	"button .f.b -text {Cancel} -command {send butchan cancel} -width 70 -font /fonts/charon/plain.normal.font",
	"grid .f.t -row 0 -column 0 -padx 10 -pady 10",
	"grid .f.b -row 1 -column 0 -sticky n",
	"grid rowconfigure .f 1 -minsize 30",
};

mountsrv(ctxt: ref Draw->Context, srvfile: File, srvc: ref Service, coords: draw->Rect)
{
	(top, nil) := tkclient->toplevel(ctxt, "", nil, tkclient->Plain);
	ctlchan := chan of string;
	butchan := chan of string;
	tk->namechan(top, butchan, "butchan");
	tkcmds(top, mountscr);
	tkcmd(top, ". configure "+getcentre(top, coords)+"; pack .f; update");
	spawn mountit(ctxt, srvfile, srvc, ctlchan);
	pid := int <-ctlchan;
	tkclient->onscreen(top, "exact");
	tkclient->startinput(top, "kbd"::"ptr"::nil);
	for (;;) {
		alt {
		s := <-top.ctxt.kbd =>
			tk->keyboard(top, s);
		s := <-top.ctxt.ptr =>
			tk->pointer(top, *s);
		e := <- ctlchan =>
			if (e[0] == '!') {
				tkcmd(top, ".f.t insert end {"+e[1:]+"}");
				tkcmd(top, ".f.b configure -text {close}; update");
				pid = -1;
			}
			else if (e == "ok")
				return;
			else
				tkcmd(top, ".f.t insert end {"+e+"}; update");
		<- butchan =>
			if (pid != -1)
				kill(pid);
			return;
		}
	}
}

mountit(ctxt: ref Draw->Context, srvfile: File, srvc: ref Service, ctlchan: chan of string)
{
	ctlchan <-= string sys->pctl(0, nil);

	ctlchan <-= "Connecting...\n";
	if (srvc == nil) {
		ctlchan <-= "!could not find service";
		return;
	}

	ctlchan <-= "Mounting...\n";

	id := 0;
	dir : string;
	for (;;) {
		dir = "/tmp/query/"+string id;
		(n2, nil) := sys->stat(dir);
		if (n2 == -1) {
			fdtmp := sys->create(dir, sys->OREAD, sys->DMDIR | 8r777);
			if (fdtmp != nil)
				break;
		}
		else {
			(dirs2, nil) := readdir->init(dir, readdir->NAME | readdir->COMPACT);
			if (len dirs2 == 0)
				break;
		}
		id++;
	}
	attached := srvc.attach(nil, nil);
	if (attached == nil) {
		ctlchan <-= sys->sprint("!could not connect: %r");
		return;
	}
	if (sys->mount(attached.fd, nil, dir, sys->MREPL | sys->MCREATE, nil) != -1) {
		ctlchan <-= "ok";
		fbrowse := load FBrowse FBrowse->PATH;
		if (fbrowse == nil)
			badmod(FBrowse->PATH);
		fbrowse->init(ctxt, srvfile.path, dir, dir);
		sys->unmount(nil, dir);
		attached = nil;
	}
	else
		ctlchan <-= sys->sprint("!mount failed: %r");
}

getcoords(top: ref Tk->Toplevel): draw->Rect
{
	h := int tkcmd(top, ". cget -height");
	w := int tkcmd(top, ". cget -width");
	x := int tkcmd(top, ". cget -actx");
	y := int tkcmd(top, ". cget -acty");
	r := draw->Rect((x,y),(x+w,y+h));
	return r;
}

getcentre(top: ref Tk->Toplevel, winr: draw->Rect): string
{
	h := int tkcmd(top, ".f cget -height");
	w := int tkcmd(top, ".f cget -width");
	midx := winr.min.x + (winr.dx() / 2);
	midy := winr.min.y + (winr.dy() / 2);
	newx := midx - (w/2);
	newy := midy - (h/2);
	return "-x "+string newx+" -y "+string newy;
}

tkcmd(top: ref Tk->Toplevel, cmd: string): string
{
	e := tk->cmd(top, cmd);
	if (e != "" && e[0] == '!')
		sys->print("Tk error: '%s': %s\n",cmd,e);
	return e;
}

tkcmds(top: ref Tk->Toplevel, a: array of string)
{
	for (j := 0; j < len a; j++)
		tkcmd(top, a[j]);
}
