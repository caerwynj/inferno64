implement JobMonitor;

#
# Copyright © 2003 Vita Nuova Holdings Limited.  All rights reserved
#

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Image, Font, Rect, Display: import draw;
include "daytime.m";
	daytime: Daytime;
include "tk.m";
	tk: Tk;
include "tkclient.m";
	tkclient: Tkclient;
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "string.m";
	str: String;
include "sexprs.m";
	sexprs: Sexprs;
	Sexp: import sexprs;
include "format.m";
	format: Format;
	Fmt, Fmtspec, Fmtval, Fmtfile: import format;
include "./pathreader.m";
	reader: PathReader;
include "./browser.m";
	browser: Browser;
	Browse, File, Parameter: import browser;
include "readdir.m";
	readdir: Readdir;
include "common.m";
	common: Common;
include "arg.m";

JobMonitor: module {
	init: fn (ctxt: ref Draw->Context, argv: list of string);
	readpath: fn (file: File): (array of ref sys->Dir, int);
};

C: ref Context;

pOFF, pON, pONOPT: con iota;

LT: con Common->LT;
EQ: con Common->EQ;
GT: con Common->GT;


jJOBNO, jCMDNAME, jSTATUS, jTASKS: con iota;

jNAME, jCMD, jPRE: con iota;
INT, STRING, PATH: con iota;
NILJOBSTATUS: con JobStatus (-1, -1, nil, nil, nil, nil, nil, 0, 0, nil, 0, 0);

RES_FILES, RES_SUMMARY, RES_LOG, RES_NODES: con iota;
MAXPREVIEW: con 131072;

JOBS, NSORTS: con iota;

VJjobno, VJargv, VJstatus, VJprereq, VJncomplete, VJntotal: con iota;
jobsfmtspec := array[] of {
	VJjobno => Fmtspec("id", nil),
	VJargv => Fmtspec("argv", nil),
	VJstatus => Fmtspec("status", nil),
	VJprereq => Fmtspec("prereq", nil),
	VJncomplete => Fmtspec("ncomplete", nil),
	VJntotal => Fmtspec("ntotal", nil),
};

CN_NCONS, CN_NCOMP, CN_ATTRS: con iota;
clusternodespec := array[] of {
	CN_NCONS => Fmtspec("nconnected", nil),
	CN_NCOMP => Fmtspec("ncompleted", nil),
	CN_ATTRS => Fmtspec("attrs", array[] of {
		Fmtspec("attr", nil),
		Fmtspec("val", nil),
	}),
};

TOTAL, COMPLETE, WAITING, RUNNING, FAILED, TASKTIME, NSTATS: con iota;
monitorfmtspec := array[] of {
	TOTAL => Fmtspec("total", nil),
	COMPLETE => Fmtspec("complete", nil),
	RUNNING => Fmtspec("running", nil),
	FAILED => Fmtspec("failed", nil),
	TASKTIME => Fmtspec("totaltime", nil),
};

jobfmt: Fmtfile;
monitorfmt: Fmtfile;
clusterfmt: Fmtfile;

font: con Common->font;
fontb: con Common->fontb;
fontsm: con Common->fontsm;
fontbsm: con Common->fontbsm;
fontcw: con Common->fontcw;
nobg: con Common->nobg;
bgchrome: con Common->bgchrome;
bgcard: con Common->bgcard;
bgheader: con Common->bgheader;
bgsel: con Common->bgsel;
bgselovl: con Common->bgselovl;
fgaccent: con Common->fgaccent;
adminpath: con Common->adminpath;


jobconfigpath: list of string;
display: ref Draw->Display;
schedaddr := "";
schedrootaddr := "";
schedrootpath := "";
packages: array of string;
jobviewpref := 0;
autowait := 10;

JobStatus: adt {
	jobno, qpos: int;
	jobid, shortcmd, outfile: string;
	args, status: string;
	ncomplete, ntotal: int;
	taskstats: array of int;
	starttime, selected: int;
	cmp: fn (a1, a2: ref JobStatus, sortkey: int): int;
};

ResEntry: adt {
	label, path: string;
	isdir: int;
	size: big;
};

JobConfig: adt {
	name, cmd, prereq: string;
	prereqmode: int;
	preargs: array of JobArg;
	cmdargs: array of JobArg;
};

JobArg: adt {
	atype: int;
	desc: string;
	opt: int;
	argid, path, lastpath: string;
	exts: list of string;
	min, max: int;
};

Context: adt {
	ajs: array of ref JobStatus;
	lastsortmode: array of int;
	invsortmode: array of int;
	selectjobi: int;
	selectjobname: int;
	completedjobs: list of int;
	jobview: int;
	aminsize: array of array of int;
	updatechan: chan of array of int;
	readersync: chan of int;
	readerpid, jobsver: int;
	jobstag, jobbindtag, jobselecttag: string;
	jobconfig: array of ref JobConfig;
	resmode: int;
	resroot, resdir, resfile: string;
	resentries: array of ref ResEntry;
	new: fn (): ref Context;
};

jobctlicons := array[] of {
	"refresh",
	"go",
	"stop",
	"del",
	"pup",
	"pdown",
};

jobcol := array[] of {
	"#FF0000",
	"#FF8000",
	"#FFFF00",
	"#AAFF00",
	"#00FF80",
	"#00FFFF",
	"#0000FF",
	"#8000FF",
	"#FF66FF",
	"#FFFFFF",
	"#999999",
	"#000000",
};

mainscr := array[] of {
	"frame .f -bg "+bgchrome,
	"frame .fbody -bg "+bgchrome,
	"frame .fjob -relief sunken -borderwidth 1 -bg "+bgcard,
	"pack .f -fill both -expand 1",
};

jobrowminsize := array[] of {1, 6, 7, 8, 9, 10, 11};

reconnectscr := array[] of {
	"frame .fpopup -borderwidth 1 -relief raised",
	"frame .fpopup1 -borderwidth 1 -relief sunken",
	"label .fpopup1.l -text { } -anchor w "+font,
	"button .fpopup1.bTry -text {Try Now} -command {send butchan trynow} -takefocus 0"+font,
	"button .fpopup1.bQuit -text {   Quit   } -command {send butchan exit} -takefocus 0"+font,
	"pack .fpopup",
	"grid .fpopup1 -row 0 -column 0 -in .fpopup",
	"grid .fpopup1.l -row 1 -column 0 -padx 20 -pady 10 -columnspan 2",
	"grid .fpopup1.bTry -row 2 -column 0 -padx 10 -pady 10",
	"grid .fpopup1.bQuit -row 2 -column 1 -padx 10 -pady 10",
	"grid rowconfigure .fpopup1 0 -minsize 10",
	"grid rowconfigure .fpopup1 3 -minsize 10",
};

ctlscr := array[] of {
	"frame .fctl1 -borderwidth 1 -relief raised -bg "+bgheader,
	"frame .fctl -bg "+bgheader,
	"menu .mnew"+fontsm,
	"label .fctl.ltitle -text {Owen Scheduler} -bg "+bgheader+" -fg "+fgaccent+fontb,
	"menubutton .fctl.bjmenu -menu .mnew -text {New Job} -borderwidth 1 -relief raised -bg "+bgcard+fontsm,
	"button .fctl.bref -text {Refresh} -command {send butchan refresh} -takefocus 0 -bg "+bgcard+fontsm,
	"button .fctl.bgo -text {Start} -command {send butchan jobbutton go} -takefocus 0 -bg "+bgcard+fontsm,
	"button .fctl.bstop -text {Stop} -command {send butchan jobbutton stop} -takefocus 0 -bg "+bgcard+fontsm,
	"button .fctl.bdel -text {Delete} -command {send butchan jobbutton del} -takefocus 0 -bg "+bgcard+fontsm,
	"button .fctl.bpup -text {Up} -command {send butchan jobbutton pup} -takefocus 0 -bg "+bgcard+fontsm,
	"button .fctl.bpdown -text {Down} -command {send butchan jobbutton pdown} -takefocus 0 -bg "+bgcard+fontsm,
	"label .fctl.lcluster -text {Cluster: ...} -bg "+bgheader+" -fg "+fgaccent+fontsm,
	"pack .fctl.ltitle -side left -padx 8 -pady 4",
	"pack .fctl.bjmenu .fctl.bref .fctl.bgo .fctl.bstop .fctl.bdel .fctl.bpup .fctl.bpdown -side left -padx 2 -pady 4",
	"pack .fctl.lcluster -side right -padx 8 -pady 4",
	"pack .fctl -in .fctl1 -fill x",
};

jobdatascr := array[] of {
	"frame .fjobdata1 -borderwidth 1 -relief sunken -bg "+bgcard,
	"frame .fjobdata -bg "+bgcard,
	"label .fjobdata.ljobinfo -text {Job Information} -bg "+bgheader+" -fg "+fgaccent+" -anchor w"+fontbsm,
	"label .fjobdata.ljobid -text {} -bg "+bgheader+" -fg #5a6675 -anchor e"+fontsm,

	"label .fjobdata.lfinished -text {Completed:} -bg "+bgcard+fontsm,
	"label .fjobdata.lprocessing -text {Processing:} -bg "+bgcard+fontsm,
	"label .fjobdata.lwaiting -text {Remaining:} -bg "+bgcard+fontsm,
	"label .fjobdata.lfailed -text {Failed:} -bg "+bgcard+fontsm,
	"label .fjobdata.ltotal -text {Tasks:} -bg "+bgcard+fontsm,
	"label .fjobdata.lelapsed -text {Elapsed:} -bg "+bgcard+fontsm,
	"label .fjobdata.lpredicted -text {Predicted:} -bg "+bgcard+fontsm,
	"label .fjobdata.ltelapsed -text { } -anchor w -bg "+bgcard+fontsm,
	"label .fjobdata.ltpredicted -text { } -anchor w -bg "+bgcard+fontsm,
	"panel .fjobdata.p0",
	"panel .fjobdata.p1",
	"panel .fjobdata.p2",
	"panel .fjobdata.p3",
	"label .fjobdata.lt -bg "+bgcard+" -font /fonts/charon/plain.small.font -text {0} -anchor w",
	"label .fjobdata.ln0 -bg "+bgcard+" -font /fonts/charon/plain.small.font -text {0 (0%)} -anchor w",
	"label .fjobdata.ln1 -bg "+bgcard+" -font /fonts/charon/plain.small.font -text {0 (0%)} -anchor w",
	"label .fjobdata.ln2 -bg "+bgcard+" -font /fonts/charon/plain.small.font -text {0 (0%)} -anchor w",
	"label .fjobdata.ln3 -bg "+bgcard+" -font /fonts/charon/plain.small.font -text {0 (0%)} -anchor w",
	"frame .fjobdata.fb -bg "+bgcard,
	"button .fjobdata.fb.bview -command {send butchan tasksview} -image nos -takefocus 0",

	"frame .fjobdata.farg -bg "+bgcard,
	"label .fjobdata.farg.ldesc -text {Description / Parameters} -bg "+bgcard+" -fg #5a6675"+fontsm,
	"scrollbar .fjobdata.farg.sb -command {.fjobdata.farg.t yview}",
	"text .fjobdata.farg.t -yscrollcommand {.fjobdata.farg.sb set} -wrap word -bg white" +
		" -height 54 -width 260 -borderwidth 1 -state disabled "+fontsm,
	"canvas .fjobdata.farg.c -height 56 -width 262 -borderwidth 0 -bg white",
	"grid .fjobdata.farg.ldesc -column 0 -row 0 -columnspan 2 -sticky w",
	"grid .fjobdata.farg.sb -column 0 -row 1 -sticky nsw",
	"grid .fjobdata.farg.c -column 1 -row 1 -sticky w",
	".fjobdata.farg.c create window 0 0 -window .fjobdata.farg.t -anchor nw",
	
	"grid .fjobdata.ljobinfo -column 0 -row 0 -sticky ew -ipadx 4 -ipady 2",
	"grid .fjobdata.ljobid -column 1 -row 0 -sticky ew -ipadx 4 -ipady 2",
	"grid .fjobdata.farg -column 0 -row 1 -columnspan 2 -sticky w -padx 4 -pady 2",
	"grid .fjobdata.ltotal -column 0 -row 4 -sticky w -padx 4",
	"grid .fjobdata.lfinished -column 0 -row 5 -sticky w -padx 4",
	"grid .fjobdata.lt -column 1 -row 4 -sticky ew",
	"grid .fjobdata.p0 -column 1 -row 5 -padx 2 -sticky w",
	"grid .fjobdata.p1 -column 1 -row 6 -padx 2 -sticky w",
	"grid .fjobdata.ln2 -column 1 -row 7 -sticky ew",
	"grid .fjobdata.ln3 -column 1 -row 8 -sticky ew",
	"grid .fjobdata.lprocessing -column 0 -row 7 -sticky w -padx 4",
	"grid .fjobdata.lwaiting -column 0 -row 6 -sticky w -padx 4",
	"grid .fjobdata.lfailed -column 0 -row 8 -sticky w -padx 4",

	"grid .fjobdata.lelapsed -column 0 -row 10 -sticky w -padx 4",
	"grid .fjobdata.lpredicted -column 0 -row 11 -sticky w -padx 4",
	"grid .fjobdata.ltelapsed -column 1 -row 10 -sticky w",
	"grid .fjobdata.ltpredicted -column 1 -row 11 -sticky w",

	"grid .fjobdata.fb -column 0 -row 9 -sticky e -columnspan 2 -padx 4",
	"grid .fjobdata.fb.bview -column 2 -row 0 -sticky ens",

	"grid columnconfigure .fjobdata 1 -weight 1",
	"pack .fjobdata -in .fjobdata1 -fill both -expand 1",
};

resultsscr := array[] of {
	"frame .fres1 -borderwidth 1 -relief sunken -bg "+bgcard,
	"frame .fres -bg "+bgcard,

	"frame .fres.fhdr -bg "+bgheader,
	"label .fres.ltitle -text {Job Results Browser} -bg "+bgheader+" -fg "+fgaccent+" -anchor w"+fontbsm,
	"button .fres.bm0 -text {Files} -command {send butchan resmode 0} -takefocus 0 -bg "+bgcard+fontsm,
	"button .fres.bm1 -text {Summary} -command {send butchan resmode 1} -takefocus 0 -bg "+bgchrome+fontsm,
	"button .fres.bm2 -text {Log} -command {send butchan resmode 2} -takefocus 0 -bg "+bgchrome+fontsm,
	"button .fres.bm3 -text {Nodes} -command {send butchan resmode 3} -takefocus 0 -bg "+bgchrome+fontsm,
	"button .fres.breload -text {Reload} -command {send butchan resreload} -takefocus 0 -bg "+bgchrome+fontsm,
	"pack .fres.ltitle -in .fres.fhdr -side left -padx 6 -pady 3",
	"pack .fres.breload .fres.bm3 .fres.bm2 .fres.bm1 .fres.bm0 -in .fres.fhdr -side right -padx 2 -pady 2",

	"frame .fres.fnav -bg "+bgchrome,
	"button .fres.bup -text {Up ..} -command {send butchan resup} -takefocus 0 -bg "+bgcard+fontsm,
	"button .fres.broot -text {Work Dir} -command {send butchan resroot} -takefocus 0 -bg "+bgcard+fontsm,
	"label .fres.lpath -text {(select a job to browse its results)} -anchor w -bg "+bgchrome+" -fg #5a6675"+fontsm,
	"pack .fres.bup .fres.broot -in .fres.fnav -side left -padx 3 -pady 2",
	"pack .fres.lpath -in .fres.fnav -side left -fill x -expand 1 -padx 4",

	"frame .fres.flist -bg "+bgcard,
	"scrollbar .fres.flist.sb -command {.fres.flist.lb yview}",
	"listbox .fres.flist.lb -yscrollcommand {.fres.flist.sb set} -height 145 -bg white -selectbackground "+bgsel+" -selectforeground black -borderwidth 1 "+fontcw,
	"bind .fres.flist.lb <ButtonRelease-1> {send butchan respick}",
	"pack .fres.flist.sb -in .fres.flist -side left -fill y",
	"pack .fres.flist.lb -in .fres.flist -side left -fill both -expand 1",

	"frame .fres.fview -bg "+bgcard,
	"scrollbar .fres.fview.sby -command {.fres.fview.t yview}",
	"scrollbar .fres.fview.sbx -orient horizontal -command {.fres.fview.t xview}",
	"text .fres.fview.t -yscrollcommand {.fres.fview.sby set} -xscrollcommand {.fres.fview.sbx set} -wrap none -bg white -borderwidth 1 "+fontcw,
	"grid .fres.fview.sby -row 0 -column 0 -sticky ns",
	"grid .fres.fview.t -row 0 -column 1 -sticky nsew",
	"grid .fres.fview.sbx -row 1 -column 1 -sticky ew",
	"grid rowconfigure .fres.fview 0 -weight 1",
	"grid columnconfigure .fres.fview 1 -weight 1",

	"label .fres.lstat -text {Ready} -anchor w -bg "+bgchrome+" -fg #5a6675"+fontsm,

	"pack .fres.fhdr -in .fres -side top -fill x",
	"pack .fres.fnav -in .fres -side top -fill x",
	"pack .fres.flist -in .fres -side top -fill x -padx 4 -pady 3",
	"pack .fres.fview -in .fres -side top -fill both -expand 1 -padx 4 -pady 2",
	"pack .fres.lstat -in .fres -side bottom -fill x -ipadx 6 -ipady 2",
	"pack .fres -in .fres1 -fill both -expand 1",
};


init(ctxt: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	if (sys == nil)
		badmod(Sys->PATH);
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
	daytime = load Daytime Daytime->PATH;
	if (daytime == nil)
		badmod(Daytime->PATH);
	bufio = load Bufio Bufio->PATH;
	if (bufio == nil)
		badmod(Bufio->PATH);
	str = load String String->PATH;
	if (str == nil)
		badmod(String->PATH);
	sexprs = load Sexprs Sexprs->PATH;
	if (sexprs == nil)
		badmod(Sexprs->PATH);
	sexprs->init();
	format = load Format Format->PATH;
	if (format == nil)
		badmod(Format->PATH);
	format->init();
	readdir = load Readdir Readdir->PATH;
	if (readdir == nil)
		badmod(Readdir->PATH);
	browser = load Browser Browser->PATH;
	if (browser == nil)
		badmod(Browser->PATH);
	browser->init();
	reader = load PathReader "$self";
	if (reader == nil)
		sys->print("cannot load reader!\n");
	arg := load Arg Arg->PATH;
	if (arg == nil)
		badmod(Arg->PATH);
	common = load Common Common->PATH;
	if (common == nil)
		badmod(Common->PATH);

	jobfmt = Fmtfile.new(jobsfmtspec);
	monitorfmt = Fmtfile.new(monitorfmtspec);
	clusterfmt = Fmtfile.new(clusternodespec);

	jobconfig: list of ref JobConfig = nil;
	jobconfigpath = "/grid/master" :: nil;
	noauth := 0;
	keyfile: string;
	arg->init(argv);
	arg->setusage("jobmonitor [-A] [-a nsecs] [-j newjobpath] [-k keyfile] scheduleraddress [schedulerrootaddress]");
	while ((opt := arg->opt()) != 0) {
		case opt {
		'A' =>
			noauth = 1;
		'a' =>
			autowait = int arg->earg();
			if (autowait < 1)
				arg->usage();
		'j' =>
			jobconfigpath = arg->earg() :: jobconfigpath;
		'k' =>
			keyfile = arg->earg();
		* =>
			arg->usage();
		}
	}
	argv = arg->argv();
	if (argv == nil || len argv > 2)
		arg->usage();
	schedaddr = hd argv;
	if (tl argv != nil) {
		schedrootaddr = hd tl argv;
		schedrootpath = "/n/local";
	}
	arg = nil;
	sys->pctl(sys->NEWPGRP | Sys->FORKNS, nil);
	
	if (ctxt == nil)
		ctxt = tkclient->makedrawcontext();
	display = ctxt.display;

	common->init(display, schedrootpath, schedrootaddr, schedaddr, noauth, keyfile);
	if (schedrootpath != nil)
		common->mountschedroot();

	for (; jobconfigpath != nil; jobconfigpath = tl jobconfigpath) {
		path := schedrootpath + hd jobconfigpath;
		(dirs, nil) := readdir->init(path, readdir->NAME | readdir->COMPACT);
		for (i := 0; i < len dirs; i++) {
			if (len dirs[i].name > 4 && dirs[i].name[len dirs[i].name - 4:] == ".new") {
				jc := getjobconfig(path+"/"+dirs[i].name);
				if (jc != nil)
					jobconfig = jc :: jobconfig;
				else
					sys->fprint(sys->fildes(2), "Invalid file format: %s/%s\n", path, dirs[i].name);
			}
		}
	}			
	jobconfig = ref JobConfig("Generic", "", "", pONOPT,
				array[] of { JobArg (STRING, "Prerequisite", 1, nil, nil, nil, nil, 0, 0) },
				array[] of {
					JobArg (STRING, "Description", 1, nil, nil, nil, nil, 0, 0),
					JobArg (STRING, "Command", 0, "", "", "", nil, 0, 0)
				}) :: jobconfig;

	spawn window(ctxt, jobconfig);
}

badmod(path: string)
{
	sys->print("Jobmonitor: failed to load: %s\n",path);
	exit;
}

loadicons(top: ref Tk->Toplevel)
{
	tkcmd(top, "image create bitmap bars -file @/icons/monitor/bars.bit");
	tkcmd(top, "image create bitmap nos -file @/icons/monitor/nos.bit");
	for (i := 0; i < len jobctlicons; i++)
		tkcmd(top, "image create bitmap "+jobctlicons[i]+" -file @/icons/monitor/"+
			jobctlicons[i]+".bit -maskfile @/icons/monitor/"+jobctlicons[i]+"mask.bit");
}

window(ctxt: ref Draw->Context, jobconfig: list of ref JobConfig)
{
 	i: int;
	C = Context.new();
	C.jobconfig = common->list2array(jobconfig);
	jobconfig = nil;
	(top, title) := tkclient->toplevel(ctxt, "", "Owen Scheduler", tkclient->Appl);
	butchan := chan of string;
	tk->namechan(top, butchan, "butchan");

	drawscreen(top, C);

	barimg := common->getbarimg();
	drawfont := Font.open(display, "/fonts/charon/plain.small.font");
	if (drawfont == nil)
 		error(sys->sprint("could not open /fonts/charon/plain.small.font: %r"), 0);
	bar := array[4] of ref Image;
	col := array[len bar] of ref Image;
	for (i = 0; i < len bar; i++) {
		bar[i] = display.newimage(((0,0),(104,Common->BARH)), Draw->RGB24, 0, Draw->Black);
		bar[i].draw(barimg.r, barimg, nil, barimg.r.min);
		col[i] = common->getcol(i);
		tk->putimage(top, ".fjobdata.p"+string i, bar[i], nil);
	}
	powerimg := display.newimage(((0,0),(104,Common->BARH)), Draw->RGB24, 0, Draw->Black);
	powerimg.draw(barimg.r, barimg, nil, barimg.r.min);

	timer := chan of int;
	spawn common->secondtimer(timer);

	tkcmd(top, "send butchan refresh");
	tkcmd(top, "pack propagate . 0");
	tkcmd(top, ". configure -width 920 -height 600");
	resize(top);
	firsttime := 1;
	tkclient->onscreen(top, nil);
	tkclient->startinput(top, "kbd"::"ptr"::nil);
	tcount := 0;
	connected := 1;
	topdialog: ref Tk->Toplevel = nil;
	dialogpid := -1;
	retrykillchan := chan[1] of int;

	spawn common->tkhandler(top, butchan, title);
	main: for (;;) alt {
		inp := <- butchan =>
			if (topdialog != nil) {
				if (inp == "closedialog") {
					tkcmd(top, "raise .; focus .");
					topdialog = nil;
					dialogpid = -1;
				}
				else if (inp == "exit") {
					retrykillchan <-= 1;
					break main;
				}
				else
					break;
			}
			# sys->print("inp: %s\n", inp);
			(nil, lst) := sys->tokenize(inp, " \t\n");
			case hd lst {
				"alert" =>
					titlec: chan of string;
					sync := chan of int;
					(topdialog, titlec) = tkclient->toplevel(ctxt,
							"", "Alert", tkclient->Popup);
					spawn common->dialog(top, topdialog, titlec, butchan,
							("  Ok  ", nil) :: nil, common->list2string(tl lst), sync);
					dialogpid = <-sync;
				"newjob" =>
					spawn newjob(C, ctxt, top, int hd tl lst, butchan);
				"jobbutton" =>
					if (C.selectjobi == -1)
						break;
					jobno := C.ajs[C.selectjobi].jobno;
					
					case hd tl lst {
						"refresh" =>
							refresh(top, C, firsttime, 0);
							firsttime = 0;
						"del" =>
							dtitle, msg: string;
							butlist: list of (string, string);
							if (C.ajs[C.selectjobi].taskstats != nil &&
								iscomplete(C, C.ajs[C.selectjobi].jobno)) {
								dtitle = "Confirm";
								butlist = ("Ok", "jobbutton reallydel "+string jobno) ::
									("Cancel", nil) :: nil;
								msg = "Remove completed job: "+string jobno+"?";
							}
							else {
								dtitle = "Warning!";
								butlist = ("Delete", "jobbutton reallydel "+string jobno) ::
									("Cancel", nil) :: nil;
								msg = "Warning: Job "+string jobno+" is still running!";
							}
							titlec: chan of string;
							sync := chan of int;
							(topdialog, titlec) = tkclient->toplevel(ctxt,
									"", dtitle, tkclient->Popup);
							spawn common->dialog(top, topdialog, titlec, butchan,
									butlist, msg, sync);
							dialogpid = <-sync;
						"reallydel" =>
							common->jobctlwrite(int hd tl tl lst, "delete");
							C.selectjobi++;
							if (C.selectjobi >= len C.ajs)
								C.selectjobi -= 2;
							if (C.selectjobi < 0)
								C.selectjobname = -1;
							else
								C.selectjobname = C.ajs[C.selectjobi].jobno;
							tkcmd(top, "send butchan refreshjobs");
						* =>
							# If job is complete then the following 
							# actions should have no effect

							if (iscomplete(C, jobno))
								break;

							case hd tl lst {
							"go" =>
								common->jobctlwrite(jobno, "start");
								tkcmd(top, "send butchan refreshjobs");
							"stop" =>
								titlec: chan of string;
								sync := chan of int;
								(topdialog, titlec) = tkclient->toplevel(ctxt,
										"", "Alert", tkclient->Popup);
								spawn common->dialog(top, topdialog, titlec, butchan,
										("Just Stop", "jobbutton reallystop 0") ::
										("Stop & Teardown", "jobbutton reallystop 1") :: nil, 
										"Teardown current tasks for job "+
										string jobno+"?", sync);
								dialogpid = <-sync;
							"reallystop" =>
								teardown := int hd tl tl lst;
								common->jobctlwrite(jobno, "stop");
								if (teardown)
									common->jobctlwrite(jobno, "teardown");
								tkcmd(top, "send butchan refreshjobs");
	
							"pmax" =>
								common->jobctlwrite(jobno, "priority high");
								tkcmd(top, "send butchan refreshjobs");
							"pmin" =>
								common->jobctlwrite(jobno, "priority low");
								tkcmd(top, "send butchan refreshjobs");
							"pup" =>
								changepriority(C, C.selectjobi, -1);
								tkcmd(top, "send butchan refreshjobs");
							"pdown" =>
								changepriority(C, C.selectjobi, +2);
								tkcmd(top, "send butchan refreshjobs");
							}
					}

				"reconnect" =>
					(topdialog, nil) = tkclient->toplevel(ctxt, "", "", tkclient->Plain);
					rsync := chan of int;
					spawn common->reconnect(top, topdialog, butchan, rsync, retrykillchan);
					dialogpid = <-rsync;
					connected = 0;
				"reconnected" =>
					connected = 1;
					selectfirst := 0;
					C.completedjobs = nil; # reset this as we can't guarantee that that
										# the job no.s are the same since remount
					if (C.selectjobname == -1)
						selectfirst = 1;
					refresh(top, C, selectfirst, 0);
				"refreshjobs" =>
					refreshjobs(top, C);
				"refresh" =>
					refresh(top, C, firsttime, 0);
					firsttime = 0;
				"select" =>
					if (hd tl lst == "job") {
						if (len C.ajs == 0)
							break;
						id := int hd tl tl lst;
						if (hd tl tl lst == "YPoint2") {
							id = int hd tl tl tl lst/17;
							if (id < 0 || id >= len C.ajs)
								break;
						}
						else break;
						selectjob(top, C, id);
					}

				"sort" =>
					stype := int hd tl lst;
					sortmode := int hd tl tl lst;
					if (sortmode == C.lastsortmode[stype])
						C.invsortmode[stype] = ++C.invsortmode[stype] % 2;
					else
						C.invsortmode[stype] = 0;
					C.lastsortmode[stype] = sortmode;
					if (stype == JOBS) {
						common->sort(C.ajs, sortmode, C.invsortmode[stype]);
						updatejobswin(top, C);
					}
				"tasksview" =>
					if (C.jobview != jobviewpref)
						break;
					C.jobview = ++C.jobview % 2;
					jobviewpref = C.jobview;
					showbars(top, C);
					tkcmd(top, "update");
				"resmode" =>
					if (tl lst != nil) {
						C.resmode = int hd tl lst;
						setresmodebuttons(top, C.resmode);
						if (C.selectjobi != -1 && C.selectjobi < len C.ajs)
							showresults(top, C, C.ajs[C.selectjobi], 0);
					}
				"resreload" =>
					if (C.selectjobi != -1 && C.selectjobi < len C.ajs)
						showresults(top, C, C.ajs[C.selectjobi], 0);
				"resup" =>
					if (C.selectjobi != -1 && C.selectjobi < len C.ajs && C.resmode == RES_FILES) {
						if (C.resdir != nil && C.resdir != C.resroot && len C.resdir > len C.resroot) {
							p := common->isatback(C.resdir, "/");
							if (p > 0) {
								nd := C.resdir[:p];
								if (len nd >= len C.resroot)
									C.resdir = nd;
								else
									C.resdir = C.resroot;
							} else
								C.resdir = C.resroot;
							populatefiles(top, C, C.ajs[C.selectjobi], 0);
						}
					}
				"resroot" =>
					if (C.selectjobi != -1 && C.selectjobi < len C.ajs) {
						C.resmode = RES_FILES;
						setresmodebuttons(top, C.resmode);
						C.resdir = C.resroot;
						populatefiles(top, C, C.ajs[C.selectjobi], 0);
					}
				"respick" =>
					sel := tkcmd(top, ".fres.flist.lb curselection");
					if (sel != nil && C.resentries != nil) {
						idx := int sel;
						if (idx >= 0 && idx < len C.resentries) {
							ent := C.resentries[idx];
							if (ent.isdir) {
								C.resdir = ent.path;
								if (C.selectjobi != -1 && C.selectjobi < len C.ajs)
									populatefiles(top, C, C.ajs[C.selectjobi], 0);
							} else {
								C.resfile = ent.path;
								previewfile(top, ent.path, ent.label);
							}
						}
					}
				"nojob" =>
					updatejobdata2(top, nil, drawfont, barimg, bar, col);
					updatejobdata(top, nil);
					updatetime(top, nil,0);
					clearresults(top, C);
				"resize" =>
					resize(top);
				"exit" =>
					break main;
			}
			tkcmd(top, "update");
		n := <-C.readersync =>
			if (n < 0) {
				if (C.selectjobi != -1) {
					addcompletedjob(C, C.ajs[C.selectjobi].jobno);
					updatetime(top, C.ajs[C.selectjobi],1);
				}
			}
			else
				common->kill(C.readerpid);
			C.readerpid = -1;
		au := <-C.updatechan =>
			C.ajs[C.selectjobi].taskstats = au;
			updatejobdata2(top, C.ajs[C.selectjobi], drawfont, barimg, bar, col);
			updatetime(top, C.ajs[C.selectjobi], iscomplete(C, C.ajs[C.selectjobi].jobno));
			tkcmd(top, "update");
		<-timer =>
			if (topdialog != nil) {
				common->centrewin(top, topdialog);
				tkcmd(topdialog, "focus .");
			}
			tcount++;
			if (tcount % autowait == 0) {
				refresh(top, C, firsttime, 1);
				tcount = 0;
				firsttime = 0;
			}
			if (!connected)
				break;

			if (C.selectjobi == -1 || len C.ajs <= C.selectjobi)
				break;
			if (C.ajs[C.selectjobi].taskstats == nil || iscomplete(C, C.ajs[C.selectjobi].jobno))
				break;
			updatetime(top, C.ajs[C.selectjobi], 0);
	}
	if (dialogpid != -1)
		common->killg(dialogpid);
	common->killg(sys->pctl(0, nil));
}


selectjob(top: ref Tk->Toplevel, C: ref Context, id: int)
{
	if (id >= len C.ajs)
		return;
	if (id != -1 && C.selectjobname == C.ajs[id].jobno)
		return;

	if (C.readerpid != -1)
		common->kill(C.readerpid);

	if (C.jobselecttag != nil)
		tkcmd(top, ".fjob.fdisp.c delete "+C.jobselecttag);
	C.jobselecttag = nil;
	tk->cmd(top, "destroy .fselectjob");
	if (id != -1) {
		w := string common->max(int tkcmd(top, ".fjobs cget -width"),
						int tkcmd(top, ".fjob.fdisp.c cget -width"));
		tkcmd(top, "frame .fselectjob -bg "+bgselovl+" -height 17 -width "+w);
		C.jobselecttag = tkcmd(top, ".fjob.fdisp.c create window 0 "+
			string (17*id)+" -window .fselectjob -anchor nw");
		tkcmd(top, ".fjob.fdisp.c see 0 "+string (17 * id)+" 1 " +
			string ((17 * (id + 1)) - 1));
		C.selectjobname = C.ajs[id].jobno;
		spawn jobreader(C);
		C.readerpid = <-C.readersync;
		updatejobdata(top, C.ajs[id]);
		showresults(top, C, C.ajs[id], 1);
	}
	else {
		C.selectjobname = -1;
		C.readerpid = -1;
		tkcmd(top, "send butchan nojob");
	}
	C.selectjobi = id;
}

showbars(top: ref Tk->Toplevel, C: ref Context)
{
	for (i := 0; i < 2; i++) {
		tk->cmd(top, "grid forget .fjobdata.p"+string i);
		tk->cmd(top, "grid forget .fjobdata.ln"+string i);
	}
	if (C.jobview == 1) {
		for (i = 0; i < 2; i++)
			tkcmd(top, "grid .fjobdata.ln"+string i+
				" -sticky w -column 1 -row "+string (i+5));
		tkcmd(top, ".fjobdata.fb.bview configure -image bars");
	}
	else {
		for (i = 0; i < 2; i++)
			tkcmd(top, "grid .fjobdata.p"+string i+
				" -sticky w -padx 2 -column 1 -row "+string (i+5));
		tkcmd(top, ".fjobdata.fb.bview configure -image nos");
	}
}

selist2s(se: list of ref Sexp): string
{
	if(se == nil)
		return nil;
	s := sys->sprint("%q", (hd se).astext());
	for(se = tl se; se != nil; se = tl se)
		s += sys->sprint(" %q", (hd se).astext());
	return s;
}
		
updatetime(top: ref Tk->Toplevel, js: ref JobStatus, completed: int)
{
	if (js == nil) {
		tkcmd(top, ".fjobdata.ltpredicted configure -text {}");
		tkcmd(top, ".fjobdata.ltelapsed configure -text {}");
		tkcmd(top, "update");
		return;
	}
	predicted := "unknown";
	elapsed := "unknown";
	ts := js.taskstats;
	if (completed) {
		predicted = "finished";
		duration := getduration(js.jobno);
		if (duration != -1)
			elapsed = common->formattime(duration);
	}
	else if (ts[TOTAL] == -1) {
		if (js.starttime != -1)
			elapsed = common->formattime(daytime->now() - js.starttime);
	}
	else {
		if (ts[COMPLETE] > 0 && ts[RUNNING] > 0 && ts[TASKTIME] > 0)
			predicted = common->formattime(int (( real (ts[TOTAL] - ts[COMPLETE]) * 
							(real ts[TASKTIME])/real ts[COMPLETE]) /
							real ts[RUNNING]));
		if (js.starttime != -1)
			elapsed = common->formattime(daytime->now() - js.starttime);
	}
	tkcmd(top, ".fjobdata.ltpredicted configure -text {"+predicted+"}");
	tkcmd(top, ".fjobdata.ltelapsed configure -text {"+elapsed+"}");
	tkcmd(top, "update");
}

tkcmds(top: ref Tk->Toplevel, a: array of string)
{
	for (i := 0; i < len a; i++)
		tkcmd(top, a[i]);
}

tkcmd(top: ref Tk->Toplevel, cmd: string): string
{
	e := tk->cmd(top, cmd);
	if (e != nil && e[0] == '!')
		sys->print("Job Monitor: TK Error: %s - '%s'\n",e,cmd);
	return e;
}

Context.new(): ref Context
{
	lastsort := array[NSORTS] of { * => 0};
	invsort := array[NSORTS] of { * => 0};
	lastsort[JOBS] = jJOBNO;
	invsort[JOBS] = 1;
	aminsize: array of array of int;
	dummy: array of int = nil;
	aminsize = array[NSORTS] of { * => dummy };
	return ref Context(nil, lastsort, invsort, -1, -1, nil,
				0, aminsize, chan of array of int, chan of int,
				-1, -1,
				nil, nil, nil, nil,
				RES_FILES, nil, nil, nil, nil);
}

JobStatus.cmp(a1, a2: ref JobStatus, sortkey: int): int
{
	if (sortkey == jSTATUS) {
		if (a1.status < a2.status)
			return LT;
		if (a1.status > a2.status)
			return GT;
		return common->sortint(a1.jobno, a2.jobno);
	}
	else if (sortkey == jCMDNAME) {
		if (a1.shortcmd < a2.shortcmd)
			return LT;
		if (a1.shortcmd > a2.shortcmd)
			return GT;
		return common->sortint(a1.jobno, a2.jobno);
	}
	else if (sortkey == jTASKS) {
		return common->sortint(a1.ncomplete, a2.ncomplete);
	}
	return common->sortint(a1.jobno, a2.jobno);
}


readjobstatus(C: ref Context, auto: int): int
{

	if (auto) {
		(n, dir) := sys->stat(adminpath+"/jobs");
		if (n == -1) {
			error(sys->sprint("could not stat %s/jobs: %r",adminpath), 0);
			C.jobsver = 1;
			return 0;
		}
		if (dir.qid.vers == C.jobsver)
			return 0;
	}
	
	# C.jobsver = dir.qid.vers;
	iobuf := jobfmt.open(adminpath+"/jobs");
	if (iobuf == nil) {
		error(sys->sprint("could not open %s/jobs: %r",adminpath), 0);
		return 0;
	}
	l: list of ref JobStatus = nil;
	for (;;) {
		(v, err) := jobfmt.read(iobuf);
		if(v == nil){
			if(err != nil)
				error("error reading jobs file: "+err, 0);
			break;
		}
		jobno := int v[VJjobno].text();
		jobid := getjobid(jobno);
		starttime := -1;
		duration := getduration(jobno);
		desc := getdescription(jobno);
		if (desc != nil) {
			if (desc[len desc -1] != '\n')
				desc[len desc] = '\n';
			desc += "\nParameters:\n";
		}
	
		if (duration != -1)
			starttime = daytime->now() - duration;
		argels := v[VJargv].val.els();
		(shortcmd, outfile) := parseargvinfo(argels);
		desc += selist2s(argels);
		prereq := v[VJprereq].val;
		if(prereq.els() != nil)
			desc += "\nPrerequisite:\n"+selist2s(prereq.els());
		ncomp := int v[VJncomplete].text();
		ntot := int v[VJntotal].text();
		js := ref JobStatus (jobno, -1, jobid, shortcmd, outfile, desc, v[VJstatus].val.astext(), ncomp, ntot, nil, starttime, 0);
		l = js :: l;
	}
	C.ajs = array[len l] of ref JobStatus;
	i := len l - 1;
	for (; l != nil; l = tl l) {
		C.ajs[i] = hd l;
		C.ajs[i].qpos = i;
		i--;
	}
	cleancompletedjobs(C);
	return 1;
}

getduration(jobno: int): int
{
	duration := -1;
	iobuf := bufio->open(adminpath+"/"+string jobno+"/duration", bufio->OREAD);
	if (iobuf != nil) {
		s := iobuf.gets('\n');
		if (s != nil)
			duration = int (big s/ big 1000);	
	}
	else
		error(sys->sprint("cannot read %s/%d/duration: %r\n",adminpath,jobno), 0);
	return duration;
}

getdescription(jobno: int): string
{
	iobuf := bufio->open(adminpath+"/"+string jobno+"/description", bufio->OREAD);
	if (iobuf != nil)
		return iobuf.gets('\n');
	return nil;
}

getjobid(jobno: int): string
{
	iobuf := bufio->open(adminpath+"/"+string jobno+"/id", bufio->OREAD);
	if (iobuf != nil)
		return delnewline(iobuf.gets('\n'));
	return nil;
}

parseargvinfo(se: list of ref Sexp): (string, string)
{
	cmd := "";
	outfile := "";
	prev := "";
	for (; se != nil; se = tl se) {
		t := (hd se).astext();
		if (prev == "-o")
			outfile = t;
		if (cmd == nil)
			cmd = t;
		else if (t != nil && t[0] != '-' && prev != "-o" && prev != "-d") {
			p := common->isatback(t, "/");
			if (p >= 0 && p + 1 < len t)
				t = t[p+1:];
			if (len cmd + len t + 1 <= 22)
				cmd += " " + t;
		}
		prev = t;
	}
	if (cmd == nil)
		cmd = "job";
	return (cmd, outfile);
}

statuscolor(st: string): string
{
	case st {
	"running" => return "#117a37";
	"complete" => return "#1a5fb4";
	"stopped" => return "#b06000";
	* => return "#cc2222";
	}
}

updatejobdata(top: ref Tk->Toplevel, js: ref JobStatus)
{
	if (js == nil) {
		tkcmd(top, ".fjobdata.ljobid configure -text {}");
		tkcmd(top, ".fjobdata.farg.t delete 1.0 end");
	}
	else {
		tkcmd(top, ".fjobdata.ljobid configure -text {"+js.jobid+"}");
		if (js.args != tkcmd(top, ".fjobdata.farg.t get 1.0 end")) {
			tkcmd(top, ".fjobdata.farg.t delete 1.0 end");
			tkcmd(top, ".fjobdata.farg.t insert 1.0 "+tk->quote(js.args));
		}
	}
}

updatejobswin(top: ref Tk->Toplevel, C: ref Context): int
{
	if (C.jobstag != nil)
		tkcmd(top, ".fjob.fdisp.c delete "+C.jobstag);

	tk->cmd(top, "destroy .fjobs");
	tkcmd(top, "frame .fjobs "+nobg);
	C.jobstag = tkcmd(top, ".fjob.fdisp.c create window 0 0 -window .fjobs -anchor nw");

	showselected := -1;

	common->setminsize(top, ".fjobs", C.aminsize[JOBS]);
	row := 0;
	for (i := 0; i < len C.ajs; i++) {
		if (C.ajs[i].jobno == C.selectjobname)
			showselected = i;
		si := string i;
		sr := string row;
		tasksstr := string C.ajs[i].ncomplete;
		if (C.ajs[i].ntotal >= 0)
			tasksstr += "/" + string C.ajs[i].ntotal;
		tkcmd(top, "frame .fjobs.fcol"+si+" -width 10 -height 10 -borderwidth 1"+
			" -relief raised -bg "+ jobcol[C.ajs[i].jobno % len jobcol]);
		tkcmd(top, "label .fjobs.lname"+si+" -text {"+string C.ajs[i].jobno+"}"+nobg+fontsm);
		tkcmd(top, "label .fjobs.lcmd"+si+" -text {"+C.ajs[i].shortcmd+"}"+nobg+fontsm);
		tkcmd(top, "label .fjobs.lstatus"+si+" -text {"+C.ajs[i].status+"} -fg "+statuscolor(C.ajs[i].status)+nobg+fontbsm);
		tkcmd(top, "label .fjobs.ltasks"+si+" -text {"+tasksstr+"}"+nobg+fontsm);
		tkcmd(top, "grid .fjobs.fcol"+si+" -row "+sr+" -column 0 -padx 2 -pady 2");
		tkcmd(top, "grid .fjobs.lname"+si+" -row "+sr+" -column 1 -sticky w -padx 2");
		tkcmd(top, "grid .fjobs.lcmd"+si+" -row "+sr+" -column 2 -sticky w -padx 3");
		tkcmd(top, "grid .fjobs.lstatus"+si+" -row "+sr+" -column 3 -sticky w -padx 3");
		tkcmd(top, "grid .fjobs.ltasks"+si+" -row "+sr+" -column 4 -sticky w -padx 3");
		row++;
	}
	tkcmd(top, "frame .fjobs.fl -bg white -width 0 -height 0");
	tkcmd(top, "grid .fjobs.fl -row 0 -column 5");
	w := string common->max(int tkcmd(top, ".fjobs cget -width"),
					int tkcmd(top, ".fjob.fdisp.c cget -width"));
	h := tkcmd(top, ".fjobs cget -height");
	tkcmd(top, ".fjob.fdisp.c configure -scrollregion {0 0 "+ w + " " + h + "}");

	if (C.jobbindtag == nil) {
		tkcmd(top, "frame .fjobbind -bg #00000000 -width "+w+" -height "+h);
		tkcmd(top, "bind .fjobbind <Button-1> {send butchan select job YPoint2 %y}");
		C.jobbindtag = tkcmd(top, ".fjob.fdisp.c create window 0 0"+
						" -window .fjobbind -anchor nw");
	}
	else
		tkcmd(top, ".fjobbind configure -width "+w+" -height "+h);
	tkcmd(top, ".fjob.fdisp.c raise "+C.jobbindtag+" "+C.jobstag);
	if (showselected != -1) {
		C.selectjobname = -1;
		selectjob(top, C, showselected);
		return 1;
	}
	else {
		if (C.jobselecttag != nil)
			tkcmd(top, ".fjob.fdisp.c delete "+C.jobselecttag);	
		C.jobselecttag = nil;
		tk->cmd(top, "destroy .fselectjob");
		selectjob(top, C, -1);
		return 0;
	}
}

jobreader(C: ref Context)
{
	path := adminpath+"/"+string C.selectjobname+"/monitor";
	iobuf := monitorfmt.open(path);
	if (iobuf == nil) {
		error(sys->sprint("could not open %s: %r", path), 0);
		C.readersync <-= -1;
		return;
	}
	C.readersync <-= sys->pctl(0, nil);
	for (;;) {
		(v, err) := monitorfmt.read(iobuf);
		if(v == nil){
			if(err != nil)
				error("error reading monitor file: "+err, 0);
			C.readersync <-= -2;
			return;
		}
		taskstats := array[NSTATS] of int;
		for(i := 0; i < NSTATS; i++)
			taskstats[i] = int v[i].val.astext();
		C.updatechan <-= taskstats;
	}
}

updatejobdata2(top: ref Tk->Toplevel, js: ref JobStatus, font: ref Font, barimg: ref Image, bar, col: array of ref Image)
{
	if (js == nil) {
		js = ref NILJOBSTATUS;
		js.taskstats = array[1 + FAILED] of { * => 0 };
	}
	C.jobview = jobviewpref;
	if (js.taskstats[TOTAL] == -1) {
		tkcmd(top, ".fjobdata.lt configure -text {unknown}");
		if (C.jobview == 0)
			C.jobview = 1;
	}
	else
		tkcmd(top, ".fjobdata.lt configure -text {"+string js.taskstats[TOTAL]+"}");
	showbars(top, C);
	js.taskstats[WAITING] = js.taskstats[TOTAL] - js.taskstats[COMPLETE];
	if (js.taskstats[WAITING] < 0)
		js.taskstats[WAITING] = 0;

	k := 0;
	for (i := COMPLETE; i <= FAILED; i++) {
		percent: int;
		if (js.taskstats[TOTAL] < 1)
			percent = 0;
		else
			percent = (js.taskstats[i] * 100) / js.taskstats[TOTAL];
		bar[k].draw(barimg.r, barimg, nil, barimg.r.min);
		tkcmd(top, sys->sprint(".fjobdata.ln%d configure -text {%s (%d%%)}",
			k, common->formatno(js.taskstats[i]), percent));
		if (i == FAILED) {
			fgcol := "black";
			if (js.taskstats[FAILED] > 0)
				fgcol = "red";
			tkcmd(top, ".fjobdata.ln"+string k+" configure -fg "+fgcol);
		}
		
		bar[k].draw(((2,2),(2+percent,Common->BARH-2)), col[k], nil, (0,0));
		if (font != nil)
			bar[k].text((41,2), display.black, (0,0), font, string percent+"%");
		tkcmd(top, ".fjobdata.p"+string k+" dirty");
		k++;
	}
	tkcmd(top, "update");
}

resize(top: ref Tk->Toplevel)
{
	tkcmd(top, "update");
}

drawscreen(top: ref Tk->Toplevel, C: ref Context)
{
	i: int;
	loadicons(top);
	tkcmds(top, mainscr);
	tkcmds(top, ctlscr);
	for (i = 0; i < len C.jobconfig; i++)
		tkcmd(top, ".mnew add command -command {send butchan newjob "+
			string i+"} -label {"+C.jobconfig[i].name+" Job}");
	tkcmds(top, jobdatascr);
	tkcmds(top, resultsscr);
	tkcmd(top, "grid columnconfigure .fjobdata 1 -minsize 130");

	common->makescrollbox(top, JOBS, ".fjob.fdisp", 295, 160,  "-bg white -borderwidth 1",
					(nil, nil) :: ("#", nil) :: ("Job", nil) :: ("Status", nil) :: ("Tasks", nil) :: nil);
	tkcmd(top, "grid rowconfigure .fjob.fdisp 1 -weight 1");

	tkcmd(top, "grid .fjob.fdisp -column 0 -row 0 -sticky nsew -padx 3 -pady 3");
	tkcmd(top, "grid rowconfigure .fjob 0 -weight 1");
	tkcmd(top, "grid columnconfigure .fjob 0 -weight 1");

	tkcmd(top, "frame .f.fleft -bg "+bgchrome);
	tkcmd(top, "pack .fjob -in .f.fleft -side top -fill both -expand 1");
	tkcmd(top, "pack .fjobdata1 -in .f.fleft -side top -fill x -pady 6");

	tkcmd(top, "pack .fctl1 -in .f -side top -fill x");
	tkcmd(top, "pack .fbody -in .f -side top -fill both -expand 1");
	tkcmd(top, "pack .f.fleft -in .fbody -padx 8 -pady 8 -fill y -expand 0 -side left");
	tkcmd(top, "pack .fres1 -in .fbody -padx 8 -pady 8 -fill both -expand 1 -side left");

	common->minsize(top, ".fjobdata");

	showbars(top, C);
	for (i = 0; i < len jobrowminsize; i++)
		tkcmd(top, "grid rowconfigure .fjobdata "+string jobrowminsize[i]+" -minsize 20");
	setresmodebuttons(top, C.resmode);
}

updateclustersummary(top: ref Tk->Toplevel)
{
	iobuf := clusterfmt.open(adminpath+"/nodes");
	if (iobuf == nil)
		return;
	online := 0;
	total := 0;
	tasks := 0;
	for (;;) {
		(v, nil) := clusterfmt.read(iobuf);
		if (v == nil)
			break;
		if (len v[CN_ATTRS].recs == 0 && int v[CN_NCOMP].text() == 0)
			continue;
		total++;
		if (int v[CN_NCONS].text() > 0)
			online++;
		tasks += int v[CN_NCOMP].text();
	}
	tkcmd(top, ".fctl.lcluster configure -text {Workers: "+string online+"/"+string total+" online  |  "+string tasks+" tasks done}");
}

setresmodebuttons(top: ref Tk->Toplevel, mode: int)
{
	for (i := 0; i < 4; i++) {
		bg := bgchrome;
		if (i == mode)
			bg = bgcard;
		tkcmd(top, ".fres.bm"+string i+" configure -bg "+bg);
	}
}

clearresults(top: ref Tk->Toplevel, C: ref Context)
{
	C.resroot = nil;
	C.resdir = nil;
	C.resfile = nil;
	C.resentries = nil;
	tkcmd(top, ".fres.ltitle configure -text {Job Results Browser}");
	tkcmd(top, ".fres.lpath configure -text {(select a job to browse its results)}");
	tkcmd(top, ".fres.flist.lb delete 0 end");
	tkcmd(top, ".fres.fview.t delete 1.0 end");
	tkcmd(top, ".fres.lstat configure -text {No job selected}");
}

findworkdir(jobid: string): string
{
	if (jobid == nil)
		return nil;
	if (schedrootpath != nil) {
		p := schedrootpath + "/grid/master/work/" + jobid;
		if (sys->stat(p).t0 == 0)
			return p;
	}
	p2 := "/grid/master/work/" + jobid;
	if (sys->stat(p2).t0 == 0)
		return p2;
	return nil;
}

showresults(top: ref Tk->Toplevel, C: ref Context, js: ref JobStatus, autopreview: int)
{
	if (js == nil) {
		clearresults(top, C);
		return;
	}
	hdr := "Job #" + string js.jobno + " (" + js.shortcmd + ")";
	if (js.jobid != nil)
		hdr += "  [" + js.jobid + "]";
	tkcmd(top, ".fres.ltitle configure -text "+tk->quote(hdr));

	wdir := findworkdir(js.jobid);
	if (C.resroot != wdir) {
		C.resroot = wdir;
		C.resdir = wdir;
		C.resfile = nil;
	}

	case C.resmode {
	RES_FILES =>
		populatefiles(top, C, js, autopreview);
	RES_SUMMARY =>
		showsummary(top, C, js);
	RES_LOG =>
		showjoblog(top, js);
	RES_NODES =>
		showjobnodes(top, js);
	}
}

setviewer(top: ref Tk->Toplevel, content, statmsg: string)
{
	tkcmd(top, ".fres.fview.t delete 1.0 end");
	tkcmd(top, ".fres.fview.t insert 1.0 "+tk->quote(content));
	tkcmd(top, ".fres.fview.t see 1.0");
	tkcmd(top, ".fres.lstat configure -text "+tk->quote(statmsg));
}

filepriority(name: string): int
{
	case name {
	"solutions.txt" or "results.txt" => return 1;
	"output.log" or "result" => return 2;
	"xcc_splits.txt" => return 3;
	"log" => return 4;
	* => return 5;
	}
}

populatefiles(top: ref Tk->Toplevel, C: ref Context, js: ref JobStatus, autopreview: int)
{
	tkcmd(top, ".fres.flist.lb delete 0 end");
	dir := C.resdir;
	if (dir == nil)
		dir = C.resroot;

	entries: list of ref ResEntry = nil;

	# Pin explicit -o output file at top if it exists outside workdir
	if (js.outfile != nil) {
		ofp := js.outfile;
		if (schedrootpath != nil && sys->stat(schedrootpath + ofp).t0 == 0)
			ofp = schedrootpath + ofp;
		(ok, d) := sys->stat(ofp);
		if (ok == 0 && (d.mode & Sys->DMDIR) == 0) {
			lbl := sys->sprint("[OUT] %-34s %s", ofp, common->formatsize(d.length));
			entries = ref ResEntry(lbl, ofp, 0, d.length) :: entries;
		}
	}

	if (dir != nil) {
		tkcmd(top, ".fres.lpath configure -text "+tk->quote(dir));
		if (dir != C.resroot && len dir > len C.resroot) {
			p := common->isatback(dir, "/");
			up := C.resroot;
			if (p > 0 && p >= len C.resroot)
				up = dir[:p];
			entries = ref ResEntry("[DIR] .. (parent directory)", up, 1, big 0) :: entries;
		}
		(dirs, n) := readdir->init(dir, readdir->NAME | readdir->COMPACT);
		# Pass 1: priority files in priority order (solutions.txt/results.txt before splits & log)
		for (prio := 1; prio <= 4; prio++) {
			for (i := 0; i < n; i++) {
				if ((dirs[i].mode & Sys->DMDIR) == 0 && filepriority(dirs[i].name) == prio) {
					fp := dir + "/" + dirs[i].name;
					lbl := sys->sprint("      %-34s %s", dirs[i].name, common->formatsize(dirs[i].length));
					entries = ref ResEntry(lbl, fp, 0, dirs[i].length) :: entries;
				}
			}
		}
		# Pass 2: other regular files
		for (i := 0; i < n; i++) {
			if ((dirs[i].mode & Sys->DMDIR) == 0 && filepriority(dirs[i].name) >= 5) {
				fp := dir + "/" + dirs[i].name;
				lbl := sys->sprint("      %-34s %s", dirs[i].name, common->formatsize(dirs[i].length));
				entries = ref ResEntry(lbl, fp, 0, dirs[i].length) :: entries;
			}
		}
		# Pass 3: subdirectories (task folders)
		for (i = 0; i < n; i++) {
			if ((dirs[i].mode & Sys->DMDIR) != 0) {
				dp := dir + "/" + dirs[i].name;
				lbl := sys->sprint("[DIR] %s/", dirs[i].name);
				entries = ref ResEntry(lbl, dp, 1, big 0) :: entries;
			}
		}
	} else {
		tkcmd(top, ".fres.lpath configure -text {(work directory not accessible locally; try Log or Nodes)}");
	}

	# Reverse into array preserving order
	cnt := len entries;
	arr := array[cnt] of ref ResEntry;
	for (k := cnt - 1; k >= 0; k--) {
		arr[k] = hd entries;
		entries = tl entries;
	}
	C.resentries = arr;

	for (i := 0; i < len arr; i++)
		tkcmd(top, ".fres.flist.lb insert end "+tk->quote(arr[i].label));

	if (autopreview) {
		# Auto-open best primary output file
		picked := -1;
		for (i = 0; i < len arr; i++) {
			if (!arr[i].isdir) {
				picked = i;
				break;
			}
		}
		if (picked != -1) {
			tkcmd(top, ".fres.flist.lb selection set "+string picked);
			C.resfile = arr[picked].path;
			previewfile(top, arr[picked].path, arr[picked].label);
		} else if (dir != nil) {
			# Check task0/Output/output.log or 0.done/result
			p1 := dir + "/task0/Output/output.log";
			p2 := dir + "/0.done/result";
			if (sys->stat(p1).t0 == 0)
				previewfile(top, p1, "task0/Output/output.log");
			else if (sys->stat(p2).t0 == 0)
				previewfile(top, p2, "0.done/result");
			else
				showsummary(top, C, js);
		} else {
			showjoblog(top, js);
		}
	}
}

readpreview(path: string): (string, big, int, int)
{
	fd := sys->open(path, Sys->OREAD);
	if (fd == nil)
		return (sys->sprint("Cannot open %s: %r", path), big 0, 0, 0);
	(ok, st) := sys->fstat(fd);
	total := big 0;
	if (ok == 0)
		total = st.length;
	buf := array[8192] of byte;
	out := "";
	got := 0;
	trunc := 0;
	while (got < MAXPREVIEW) {
		want := len buf;
		if (got + want > MAXPREVIEW)
			want = MAXPREVIEW - got;
		n := sys->read(fd, buf, want);
		if (n <= 0)
			break;
		out += string buf[:n];
		got += n;
	}
	if (total > big got)
		trunc = 1;
	lines := 0;
	for (i := 0; i < len out; i++)
		if (out[i] == '\n')
			lines++;
	if (trunc)
		out += sys->sprint("\n\n--- Truncated at %s of %s ---\n",
			common->formatsize(big got), common->formatsize(total));
	return (out, total, lines, trunc);
}

previewfile(top: ref Tk->Toplevel, path, nil: string)
{
	(txt, sz, lines, trunc) := readpreview(path);
	stat := sys->sprint("Viewing: %s   (%s, %d lines)", path, common->formatsize(sz), lines);
	if (trunc)
		stat += " [truncated]";
	setviewer(top, txt, stat);
}

showsummary(top: ref Tk->Toplevel, C: ref Context, js: ref JobStatus)
{
	tkcmd(top, ".fres.lpath configure -text {Summary for Job #"+string js.jobno+"}");
	s := sys->sprint("Job #%d  (%s)\n", js.jobno, js.jobid);
	s += sys->sprint("Status:   %s  (%d / %d tasks completed)\n", js.status, js.ncomplete, js.ntotal);
	s += sys->sprint("Command:  %s\n", js.shortcmd);
	if (C.resroot != nil)
		s += sys->sprint("Work Dir: %s\n", C.resroot);
	s += "------------------------------------------------------------\n\n";

	# Check primary result files (solutions.txt, results.txt, or -o outfile)
	primary := "";
	if (C.resroot != nil && sys->stat(C.resroot + "/solutions.txt").t0 == 0)
		primary = C.resroot + "/solutions.txt";
	else if (C.resroot != nil && sys->stat(C.resroot + "/results.txt").t0 == 0)
		primary = C.resroot + "/results.txt";
	else if (js.outfile != nil && sys->stat(js.outfile).t0 == 0)
		primary = js.outfile;

	if (primary != nil) {
		bio := bufio->open(primary, Sys->OREAD);
		if (bio != nil) {
			nsols := 0;
			nlines := 0;
			headtxt := "";
			lastline := "";
			while ((ln := bio.gets('\n')) != nil) {
				nlines++;
				if (len ln >= 4 && (ln[:4] == "SOL:" || (len ln > 10 && str->in('S', ln) && common->isatback(ln, "] SOL:") >= 0)))
					nsols++;
				if (nlines <= 25)
					headtxt += ln;
				lastline = ln;
			}
			bio.close();
			s += sys->sprint("Primary Result File: %s\n", primary);
			s += sys->sprint("Total Lines: %d", nlines);
			if (nsols > 0)
				s += sys->sprint("   |   Solutions Found: %d", nsols);
			s += "\n";
			if (lastline != nil)
				s += "Final Line: " + lastline;
			s += "\n--- Preview (first 25 lines) ---\n" + headtxt;
		}
	} else if (C.resroot != nil) {
		# Aggregate task*/Output/output.log or *.done/result
		(dirs, n) := readdir->init(C.resroot, readdir->NAME | readdir->COMPACT);
		shown := 0;
		for (i := 0; i < n && shown < 50; i++) {
			if ((dirs[i].mode & Sys->DMDIR) == 0)
				continue;
			p1 := C.resroot + "/" + dirs[i].name + "/Output/output.log";
			p2 := C.resroot + "/" + dirs[i].name + "/result";
			fp := "";
			if (sys->stat(p1).t0 == 0)
				fp = p1;
			else if (sys->stat(p2).t0 == 0)
				fp = p2;
			if (fp != nil) {
				(txt, nil) := common->readfile(fp);
				if (len txt > 200)
					txt = txt[:200] + "...\n";
				s += sys->sprint("[%s] %s", dirs[i].name, txt);
				if (len txt == 0 || txt[len txt - 1] != '\n')
					s += "\n";
				shown++;
			}
		}
		if (shown == 0)
			s += "No task output files found yet in " + C.resroot + "\n";
	} else {
		s += "Work directory not accessible locally. Switch to Log or Nodes tabs to view scheduler data.\n";
	}

	setviewer(top, s, sys->sprint("Summary for Job #%d (%s)", js.jobno, js.status));
}

showjoblog(top: ref Tk->Toplevel, js: ref JobStatus)
{
	p := adminpath + "/" + string js.jobno + "/log";
	tkcmd(top, ".fres.lpath configure -text "+tk->quote(p));
	(txt, sz, lines, nil) := readpreview(p);
	if (txt == nil)
		txt = "(job log is empty)\n";
	setviewer(top, txt, sys->sprint("Scheduler Log: %s (%s, %d lines)", p, common->formatsize(sz), lines));
}

showjobnodes(top: ref Tk->Toplevel, js: ref JobStatus)
{
	p := adminpath + "/" + string js.jobno + "/nodes";
	tkcmd(top, ".fres.lpath configure -text "+tk->quote(p));
	(txt, err) := common->readfile(p);
	if (err != 0 || txt == nil)
		txt = "(no active node entries for this job)\n";
	(grp, gerr) := common->readfile(adminpath + "/" + string js.jobno + "/group");
	out := "=== Job #" + string js.jobno + " Group ===\n";
	if (gerr == 0 && grp != nil)
		out += grp + "\n";
	else
		out += "(all global nodes)\n";
	out += "\n=== Job Nodes (/admin/" + string js.jobno + "/nodes) ===\n" + txt + "\n";
	setviewer(top, out, "Job Nodes for Job #"+string js.jobno);
}

refreshjobs(top: ref Tk->Toplevel, C: ref Context)
{
	(n, nil) := sys->stat(adminpath);
	if (n == -1) {
		tkcmd(top, "send butchan reconnect");
		return;
	}
	updateclustersummary(top);
	readjobs := readjobstatus(C, 0);
	if (readjobs) {
		common->sort(C.ajs, C.lastsortmode[JOBS], C.invsortmode[JOBS]);
		updatejobswin(top, C);
		C.aminsize[JOBS] = common->doheading(top, ".fjobs", ".fjob.fdisp", nil, 1);
	}	
}

refresh(top: ref Tk->Toplevel, C: ref Context, firsttime, auto: int)
{
	(n, nil) := sys->stat(adminpath);
	if (n == -1) {
		tkcmd(top, "send butchan reconnect");
		return;
	}
	updateclustersummary(top);

	if (readjobstatus(C, auto)) {
		common->sort(C.ajs, C.lastsortmode[JOBS], C.invsortmode[JOBS]);
		if (firsttime && len C.ajs > 0) {
			C.selectjobname = C.ajs[0].jobno;
		}
		updatejobswin(top, C);
		C.aminsize[JOBS] = common->doheading(top, ".fjobs", ".fjob.fdisp", nil, 1);
	}	
}

error(s: string, fail: int)
{
	sys->fprint(sys->fildes(2), "Jobmonitor: Error: %s\n",s);
	if (fail)
		raise "fail:error";
}

changepriority(C: ref Context, id, mv: int)
{
	s := "";
	max := len C.ajs - 1;
	qpos := C.ajs[id].qpos + mv;
	if (qpos <= 0)
		s = "high";
	else if (qpos >= max)
		s = "low";
	else {
		for (i := 0; i < len C.ajs; i++) {
			if (C.ajs[i].qpos == qpos-1) {
				s = string C.ajs[i].jobno;
				break;
			}
		}
	}
	if (s != nil)
		common->jobctlwrite(C.ajs[id].jobno, "priority "+s);	
}


getjobconfig(path: string): ref JobConfig
{
	iobuf := bufio->open(path, bufio->OREAD);
	if (iobuf == nil)
		return nil;
	cmdargs := JobArg (STRING, "Description", 1, nil, nil, nil, nil, 0, 0) :: nil;
	preargs: list of JobArg = nil;
	prereqmode := pOFF;
	mode := -1;

	s := array[3] of string;
	s[1] = "";
	s[2] = "";
	s[0] = delnewline(iobuf.gets('\n'));
	if (s[0] == nil)
		return nil;

	test := "jobconfig:";
	if (len s[0] <= len test || str->tolower(s[0][:len test]) != test)
		return nil;
	(nil, lnm) := sys->tokenize(s[0][len test:], " \t");
	if (lnm == nil)
		return nil;
	s[0] = hd lnm;
	for (;;) {
		a := iobuf.gets('\n');
		if (a == nil)
			break;
		lst := str->unquoted(a);
		if (lst == nil)
			continue;
		if (hd lst == "pre:") {
			mode = jPRE;
			prereqmode = pON;
			s[jPRE] = common->list2string(tl lst);
			continue;
		}
		if (hd lst == "preopt:") {
			mode = jPRE;
			prereqmode = pONOPT;
			s[jPRE] = common->list2string(tl lst);
			continue;
		}
		else if (hd lst == "cmd:") {
			mode = jCMD;
			s[jCMD] = common->list2string(tl lst);
			continue;
		}
		if (mode == -1)
			continue;
		if (len lst < 4)
			continue;
		arg := JobArg(STRING, hd tl lst, int hd tl tl lst, hd tl tl tl lst, "/", nil, nil, 0, 0);
		case hd lst {
			"int" => arg.atype = INT;
			"string" => arg.atype = STRING;
			"path" => arg.atype = PATH;
			* => continue;
		}
		lst = tl tl tl tl lst;
		if (arg.atype == INT && len lst >= 2) {
			arg.min = int hd lst;
			arg.max = int hd tl lst;
		}
		else if (arg.atype == PATH && len lst >= 1) {
			arg.path = hd lst;
			if (arg.path == nil || arg.path[len arg.path - 1] != '/')
				arg.path[len arg.path] = '/';
			arg.exts = tl lst;
		}
		arg.lastpath = arg.path;
		if (mode == jCMD)
			cmdargs = arg :: cmdargs;
		else
			preargs = arg :: preargs;
	}
	if (cmdargs == nil || s[jCMD] == nil)
		return nil;
	
	return ref JobConfig (s[jNAME], s[jCMD], s[jPRE], prereqmode,
			jobarglist2array(preargs), jobarglist2array(cmdargs));
}

jobarglist2array(args: list of JobArg): array of JobArg
{
	l := len args;
	jargs := array[l] of JobArg;
	for (; args != nil; args = tl args)
		jargs[--l] = hd args;
	return jargs;
}

delnewline(s: string): string
{
	if (s != nil && s[len s - 1] == '\n')
		return s[:len s - 1];
	return s;
}

makenewjobscr(top: ref Tk->Toplevel, C: ref Context, id: int)
{
	tk->cmd(top, "destroy .f");
	tkcmd(top, "image create bitmap folder -file @/icons/monitor/browse.bit" +
		" -maskfile @/icons/monitor/browsemask.bit");
	
	tkcmd(top, "frame .f; frame .f.f1; frame .f.f2");

	createArgWidgets(top, ".f.f1", C.jobconfig[id].cmdargs);
	if (C.jobconfig[id].prereqmode != pOFF) {
		# only show prereq bit if there are args to modify
		if (len C.jobconfig[id].preargs > 0) {
			tkcmd(top, "frame .f.fpre");
			if (C.jobconfig[id].prereqmode == pONOPT)
				tkcmd(top, "checkbutton .f.cbpre -variable pre -text {Prerequisite}"+fontb);
			else
				tkcmd(top, "label .f.cbpre -text {Prerequisite}"+fontb);
			createArgWidgets(top, ".f.fpre", C.jobconfig[id].preargs);
			tkcmd(top, "grid .f.cbpre -row 2 -column 0 -padx 10 -pady 10 -sticky w");
			tkcmd(top, "grid .f.fpre -row 3 -column 0 -padx 10 -pady 5 -sticky w");
			tkcmd(top, "grid rowconfigure .f.fpre 0 -minsize 40");
		}
		tkcmd(top, "variable pre 1");
	}
	else
		tkcmd(top, "variable pre 0");

	tkcmd(top, "button .f.f2.bstart -text {Start Job} -takefocus 0 -command {send butchan start}"+font);
	tkcmd(top, "button .f.f2.bcancel -text {Cancel} -takefocus 0 -command {send butchan cancel}"+font);
	tkcmd(top, "grid .f.f2.bstart .f.f2.bcancel -row 0 -padx 20");
	tkcmd(top, "grid .f.f1 -row 1 -column 0 -padx 10 -pady 10");
	tkcmd(top, "grid .f.f2 -row 4 -column 0 -padx 10 -pady 10");
	tkcmd(top, "grid rowconfigure .f.f1 0 -minsize 40");
	tkcmd(top, "pack .f; focus .; raise .");
}

createArgWidgets(top: ref Tk->Toplevel, frame: string, args: array of JobArg)
{
	for (i := 0; i < len args; i++) {
		sr := string i;
		w := 240;
		browse := 0;
		if (args[i].atype == INT)
			w = 60;
		else if (args[i].atype == PATH)
			browse = 1;

		tkcmd(top, "label "+frame+".l"+sr+" -text {"+args[i].desc+":}"+font);
		tkcmd(top, "grid "+frame+".l"+sr+" -sticky wn -row "+sr+" -column 0");
		tkcmd(top, "entry "+frame+".e"+sr+" -width "+string w+" -bg white "+font);
		tkcmd(top, "bind "+frame+".e"+sr+" <Key> {send butchan key "+frame+" "+sr+" %s}");
		if (browse) {
			tkcmd(top, "button "+frame+".b"+sr+" -takefocus 0 -image folder"+
				" -command {send butchan browse "+frame+" "+sr+"}");
			tkcmd(top, "grid "+frame+".b"+sr+" -sticky wn -row "+sr+" -column 3");
		}
		if (w == 60) {
			if (args[i].min < args[i].max) {
				tkcmd(top, "frame "+frame+".fs"+sr);
				tkcmd(top, "button "+frame+".fs"+sr+".badd -text {+} -height 15 -width 15" +
					" -command {send butchan add "+frame+" "+sr+" 1} -takefocus 0"+
					" -font /fonts/charon/plain.small.font");
				tkcmd(top, "button "+frame+".fs"+sr+".bdel -text {-} -height 15 -width 15" +
					" -command {send butchan add "+frame+" "+sr+" -1} -takefocus 0"+
					" -font /fonts/charon/plain.small.font");
				tkcmd(top, "scale "+frame+".fs"+sr+".s -orient horizontal -takefocus 0"+
					" -from "+string args[i].min + " -bigincrement 10" +
					" -to "+string args[i].max +
					" -command {send butchan set "+frame+" "+sr+"} -showvalue 0 -height 23");
				tkcmd(top, "grid "+frame+".fs"+sr+".bdel "+frame+".fs"+sr+
					".badd "+frame+".fs"+sr+".s"+" -row 0");
				tkcmd(top, "grid "+frame+".fs"+sr+" -sticky ew -row "+sr+" -column 2");
			}
			tkcmd(top, "grid "+frame+".e"+sr+" -sticky wn -row "+sr+" -column 1");
		}
		else
			tkcmd(top, "grid "+frame+".e"+sr+" -sticky wn -columnspan 2 -row "+sr+" -column 1");
		tkcmd(top, "grid rowconfigure "+frame+" "+sr+" -minsize 25");
	}
}

newjob(C: ref Context, ctxt: ref Draw->Context, oldtop: ref Tk->Toplevel, id: int, chanout: chan of string)
{
	title := "New "+C.jobconfig[id].name+" Job";
	(top, titlectl) := tkclient->toplevel(ctxt, "", title, tkclient->Hide);
	butchan := chan of string;
	tk->namechan(top, butchan, "butchan");
	makenewjobscr(top, C, id);
	common->centrewin(oldtop, top);
	tkcmd(top, "focus .f.f1.e0; update");
	tkclient->onscreen(top, "exact");
	tkclient->startinput(top, "kbd"::"ptr"::nil);
	for (;;) {
		alt {
		s := <-top.ctxt.kbd =>
			tk->keyboard(top, s);
		s := <-top.ctxt.ptr =>
			tk->pointer(top, *s);
		inp := <- butchan =>
			lst := str->unquoted(inp);
			case hd lst {
				"add" =>
					w := hd tl lst + ".e" + hd tl tl lst;
					argi := int hd tl tl lst;
					val := int hd tl tl tl lst + int tkcmd(top, w+" get");
					if (val < C.jobconfig[id].cmdargs[argi].min)
						val = C.jobconfig[id].cmdargs[argi].min;
					if (val > C.jobconfig[id].cmdargs[argi].max)
						val = C.jobconfig[id].cmdargs[argi].max;
					tkcmd(top, w+" delete 0 end");
					tkcmd(top, w+" insert insert {"+string val+"}");
					tkcmd(top, hd tl lst+".fs"+hd tl tl lst+".s set "+string val+"; update");
				"set" =>
					w := hd tl lst +".e" + hd tl tl lst;
					val := int hd tl tl tl lst;
					tkcmd(top, w+" delete 0 end");
					tkcmd(top, w+" insert insert {"+string val+"}; update");
				"key" =>
					argi := int hd tl tl lst;
					key := " ";
					key[0] = int hd tl tl tl lst;
					iscmd := 1;
					ja: array of JobArg;
					if (hd tl lst == ".f.f1")
						ja = C.jobconfig[id].cmdargs;
					else {
						ja = C.jobconfig[id].preargs;
						iscmd = 0;
					}
					if (key == "\t") {
						frame := hd tl lst;			
						argi++;
						if (argi >= len ja) {
							argi = 0;
							if (!iscmd || len C.jobconfig[id].preargs == 0)
								frame = ".f.f1";
							else
								frame = ".f.fpre";
						}
						tkcmd(top, "focus "+frame+".e"+string argi+"; update");
						break;
					}
					if (ja[argi].atype == INT) {
						if ((key < "0" || key > "9") && key != "." && key != "-")
							break;
					}
					w := hd tl lst +".e"+string argi;
					if (tkcmd(top, w + " selection present") == "1")
						tkcmd(top, w + " delete sel.first sel.last");
					tkcmd(top, w + " insert insert "+tk->quote(key));
					tkcmd(top, w + " see insert; update");
				"addfile" =>
					sargi := hd tl tl lst;
					argi := int sargi;
					file := hd tl tl tl lst;
					w := hd tl lst +".e"+ sargi;
					tkcmd(top, w + " delete 0 end");
					ja: array of JobArg;
					if (hd tl lst == ".f.f1")
						ja = C.jobconfig[id].cmdargs;
					else
						ja = C.jobconfig[id].preargs;
					ja[argi].lastpath = file[:1+common->isatback(file, "/")];
					tkcmd(top, w + " insert 0 {"+file[len string id + len sargi + 3:]+"}");
					tkcmd(top, "focus "+w+"; update");
				"browse" =>
					argi := int hd tl tl lst;
					ja: array of JobArg;
					if (hd tl lst == ".f.f1")
						ja = C.jobconfig[id].cmdargs;
					else
						ja = C.jobconfig[id].preargs;

					btitle := "Select "+ja[argi].desc;
					rootpath := "/" + string id + "/"+string argi+"/";

					spawn filewin(top, ctxt, btitle, "addfile "+hd tl lst+" "+string argi,
						ja[argi].path, rootpath,
						ja[argi].lastpath, butchan);
				"cancel" =>
					return;
				"start" =>
					tkcmd(top, ".f.f2.bstart configure -state disabled");
					tkcmd(top, ".f.f2.bcancel configure -state disabled");
					tkcmd(top, "update");
					prereq := "";
					desc := tkcmd(top, ".f.f1.e0 get");
					(cmd, runit) := args2string(top, ".f.f1", C.jobconfig[id].cmdargs, 1);
					if (tkcmd(top, "variable pre") == "1" && runit) {
						
						(prereq, runit) = args2string(top, ".f.fpre",
											C.jobconfig[id].preargs, 0);
						prereq = "prereq "+C.jobconfig[id].prereq + prereq;
					}
					if (!runit)
						break;

					cmd = "load " + C.jobconfig[id].cmd + cmd;

					#sys->fprint(sys->fildes(2), "cmd: '%s'\npre: '%s'\n", cmd, prereq);
					#break;

					buf := array[sys->ATOMICIO] of byte;
					fd := sys->open(adminpath+"/clone", sys->ORDWR);
					err := 0;
					if (fd != nil) {
						i := sys->read(fd, buf, len buf);
						if (i > 0) {
							jobno := int string buf[:i];
							i = sys->fprint(fd, "%s", cmd);
							if (i > 0) {
								if (prereq != nil)
									sys->fprint(fd, "%s", prereq);
								sys->fprint(fd, "start");
								fddesc := sys->open(adminpath+"/"+
									string jobno+"/description", sys->OWRITE);
								if (fddesc != nil && desc != nil)
									sys->fprint(fddesc, "%s", desc);
								chanout <-= sys->sprint("refreshjobs");
								# chanout <-= sys->sprint("alert Job %d loaded", jobno);
								return;
							}
							else
								err = 1;
						}
						else
							err = 1;
					}
					else
						err = 1;
					if (err)
						chanout <-= sys->sprint("alert Failed to start job: %r");
					tkcmd(top, ".f.f2.bstart configure -state normal");
					tkcmd(top, ".f.f2.bcancel configure -state normal");
					tkcmd(top, "update");
			}

		s := <-top.ctxt.ctl or
		s = <-top.wreq or
		s = <-titlectl =>
			if (s == "exit")
				return;
			tkclient->wmctl(top, s);
		}
	}
}

args2string(top: ref Tk->Toplevel, frame: string, args: array of JobArg, startat: int): (string, int)
{
	focus := "";
	argstr := "";
	runit := 1;
	for (argi := startat; argi < len args; argi++) {
		si := string argi;
		val := tkcmd(top, frame+".e"+si+" get");
		if (val != nil) {
			if (args[argi].atype == PATH && val[0] != '/')
				val = args[argi].path + val;
			if (args[argi].argid != nil)
				argstr += " " + args[argi].argid;
			argstr += " "+val;
			tkcmd(top, frame+".l"+si+" configure -fg black");
		}
		else {
			if (!args[argi].opt) {
				tkcmd(top, frame+".l"+si+" configure -fg red");
				runit = 0;
				if (focus == nil)
					focus = frame+".e"+si;
			}
		}
	}
	if (!runit) {
		if (focus != nil)
			tkcmd(top, "focus "+focus);
		tkcmd(top, ".f.f2.bstart configure -state normal");
		tkcmd(top, ".f.f2.bcancel configure -state normal");
		tkcmd(top, "update");
		return (nil, 0);
	}
	return (argstr, 1);
}

makefileselectscreen(top: ref Tk->Toplevel, rootpane: string)
{
	fileselectscr := array[] of {
		"frame .f -bg green",
		"pack "+rootpane+" -in .f -fill both -expand 1",
		"bind .Wm_t <Button-1> +{focus .Wm_t}",
		"bind .Wm_t.title <Button-1> +{focus .Wm_t}",
		"focus .Wm_t",
	};
	tkcmds(top, fileselectscr);
}

filewin(oldtop: ref Tk->Toplevel, ctxt: ref Draw->Context, title, actionstr, root, rootpath, lastfilepath: string, loadchan: chan of string)
{
	(top, titlebar) := tkclient->toplevel(ctxt,"", title, tkclient->OK | tkclient->Appl);
	browsechan := chan of string;
	tk->namechan(top, browsechan, "browsechan");
	br := Browse.new(top, "browsechan", rootpath, root, 2, reader);
	br.addopened(File (rootpath, nil), 1);
	br.gotoselectfile(File (lastfilepath, nil));

	makefileselectscreen(top, br.rootpane);
	
	tkcmd(top, "pack .f -fill both -expand 1; pack propagate . 0");
	tkcmd(top, ". configure -width 450 -height 300");
	br.resize();
	tkcmd(top, "update");
	
	common->centrewin(oldtop, top);
	tkclient->onscreen(top, "exact");
	tkclient->startinput(top, "kbd"::"ptr"::nil);

	for (;;) {
		alt {
		s := <-top.ctxt.kbd =>
			tk->keyboard(top, s);
		s := <-top.ctxt.ptr =>
			tk->pointer(top, *s);
		inp := <-browsechan =>
			(nil, lst) := sys->tokenize(inp, " \n\t");
			case hd lst {
				"double1pane1" =>
					tkpath := hd tl lst;
					f := br.getpath(tkpath);
					if (f.path != nil && f.path[len f.path - 1] == '/')
						br.defaultaction(lst, f);
					else {
						loadchan <-= actionstr + " " + f.path;
						return;
					}
				* =>
					br.defaultaction(lst, nil);
			}
			tkcmd(top, "update");
		titlectl := <-top.ctxt.ctl or
		titlectl = <-top.wreq or
		titlectl = <-titlebar =>
			if (titlectl == "exit")
				return;
			if (titlectl == "ok") {
				sfile := br.getselected(1).path;
				if (sfile == nil)
					sfile = br.getselected(0).path;
				if (sfile != nil) {
					loadchan <-= actionstr + " " + sfile;
					return;
				}
			}
			e := tkclient->wmctl(top, titlectl);
			if (e == nil && titlectl[0] == '!') {
				br.resize();
				tkcmd(top, "update");
			}
		}
	}
	
}

readpath(file: File): (array of ref sys->Dir, int)
{
	(nil, lst) := sys->tokenize(file.path, "/");
	id := int hd lst;
	argi := int hd tl lst;
	path := schedrootpath + C.jobconfig[id].cmdargs[argi].path +
			file.path[len hd lst + len hd tl lst + 3:];
	# sys->print("reading: %s\n",path);
	(dirs, nil) := readdir->init(path, readdir->NAME | readdir->COMPACT);
	dirs2 := array[len dirs] of ref sys->Dir;
	n := 0;
	for (i := 0; i < len dirs; i++) {
		tmp := C.jobconfig[id].cmdargs[argi].exts;
		if (tmp == nil || dirs[i].mode & sys->DMDIR)
			dirs2[n++] = dirs[i];
		else {
			ext := common->getext(dirs[i].name);
			for (; tmp != nil; tmp = tl tmp)
				if (ext == hd tmp) {
					dirs2[n++] = dirs[i];
					break;
			}
		}
	}
	return (dirs2[:n], 0);
}

addcompletedjob(C: ref Context, jobno: int)
{
	for (tmp := C.completedjobs; tmp != nil; tmp = tl tmp)
		if (hd tmp == jobno)
			return;
	C.completedjobs = jobno :: C.completedjobs;
}

cleancompletedjobs(C: ref Context)
{
	tmp := C.completedjobs;
	C.completedjobs = nil;
	
	for (i := 0; i < len C.ajs; i++) {		
		for (tmp2 := tmp; tmp2 != nil; tmp2 = tl tmp2) {
			if (hd tmp2 == C.ajs[i].jobno)
				C.completedjobs = C.ajs[i].jobno :: C.completedjobs;
		}
	}
}

iscomplete(C: ref Context, jobno: int): int
{
	for (tmp := C.completedjobs; tmp != nil; tmp = tl tmp)
		if (hd tmp == jobno)
			return 1;
	return 0;
}
