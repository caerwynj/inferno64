implement Worktopfs;

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Image, Font, Point, Rect: import draw;
include "math.m";
	math: Math;
include "arg.m";
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "imagefile.m";
	readjpg: RImagefile;
	readpng: RImagefile;
	readgif: RImagefile;
include "daytime.m";
	daytime: Daytime;
include "string.m";
	str: String;
include "styx.m";
	styx: Styx;
	Rmsg, Tmsg: import styx;
include "styxservers.m";
	styxservers: Styxservers;
	Eperm, Ebadarg: import Styxservers;
	Styxserver, Navigator, readstr, readbytes: import styxservers;
	nametree: Nametree;
	Tree: import nametree;

Worktopfs: module {
	init: fn(nil: ref Draw->Context, argv: list of string);
};

Qroot, Qctl, Qinfo, Qimg: con iota;

Ocircle, Oarrow, Oline, Orect, Otext, Oimage: con iota;

MAXIMGSIZE: con 16 * 1024 * 1024;

Obj: adt {
	id:		string;
	kind:	int;
	# geometry (in pixels if norm==0, 0..1 if norm==1, 0..1000 if norm==1000)
	x1, y1:	real;
	x2, y2:	real;
	r:		real;
	norm:	int;
	# appearance
	color:	int;		# 0xRRGGBBFF
	hasfill:	int;
	fill:		int;		# 0xRRGGBBFF
	width:	int;
	pulse:	int;
	text:	string;
	fontpath:	string;
	img:		ref Image;
};

ImgBuf: adt {
	fid:		int;
	chunks:	list of array of byte;
	total:	int;
};

BrushEntry: adt {
	rgba:	int;
	img:		ref Image;
};

FontEntry: adt {
	path:	string;
	font:	ref Font;
};

disp: ref Display;
screen: ref Image;
back: ref Image;
canvasW := 0;
canvasH := 0;
bgcol := int 16r000000FF;
deffontpath := "/fonts/vera/verabd/verabd.20.font";
deffont: ref Font;

owner := "inferno";
fps := 20;
phase := 0.0;

# 3x3 homography mapping normalized (u, v) in [0,1] -> projector pixels (x, y)
H: array of real;

# Retained-mode objects (kept in insertion order)
objs: list of ref Obj;

# Resource caches
brushes: list of ref BrushEntry;
nbrushes := 0;
fonts: list of ref FontEntry;

# Uploaded image buffer (/n/worktop/img)
imgbufs: list of ref ImgBuf;
uploaded: array of byte;

badmodule(p: string)
{
	sys->fprint(sys->fildes(2), "worktopfs: cannot load %s: %r\n", p);
	raise "fail:bad module";
}

init(nil: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	if(draw == nil)
		badmodule(Draw->PATH);
	math = load Math Math->PATH;
	if(math == nil)
		badmodule(Math->PATH);
	arg := load Arg Arg->PATH;
	if(arg == nil)
		badmodule(Arg->PATH);
	bufio = load Bufio Bufio->PATH;
	if(bufio == nil)
		badmodule(Bufio->PATH);
	daytime = load Daytime Daytime->PATH;
	if(daytime == nil)
		badmodule(Daytime->PATH);
	str = load String String->PATH;
	if(str == nil)
		badmodule(String->PATH);
	styx = load Styx Styx->PATH;
	if(styx == nil)
		badmodule(Styx->PATH);
	styx->init();
	styxservers = load Styxservers Styxservers->PATH;
	if(styxservers == nil)
		badmodule(Styxservers->PATH);
	styxservers->init(styx);
	nametree = load Nametree Nametree->PATH;
	if(nametree == nil)
		badmodule(Nametree->PATH);
	nametree->init();

	debug := 0;
	arg->init(argv);
	arg->setusage("worktopfs [-D] [-f font] [-r fps]");
	while((opt := arg->opt()) != 0) {
		case opt {
		'D' =>
			debug = 1;
		'f' =>
			deffontpath = arg->earg();
		'r' =>
			(v, rem) := str->toint(arg->earg(), 10);
			if(rem != "" || v < 1 || v > 60)
				fail("invalid fps (1..60)");
			fps = v;
		* =>
			arg->usage();
		}
	}
	if(arg->argv() != nil)
		arg->usage();
	arg = nil;

	disp = Display.allocate(nil);
	if(disp == nil)
		fail(sys->sprint("cannot allocate display (/dev/draw): %r"));
	screen = disp.image;
	canvasW = screen.r.dx();
	canvasH = screen.r.dy();
	back = disp.newimage(screen.r, screen.chans, 0, bgcol);
	if(back == nil)
		fail(sys->sprint("cannot allocate backbuffer: %r"));

	deffont = Font.open(disp, deffontpath);
	if(deffont == nil)
		deffont = Font.open(disp, "*default*");
	if(deffont == nil)
		fail("cannot load default font");

	resethomography();
	render();

	owner = readuser();
	if(debug)
		styxservers->traceset(1);

	(tree, navop) := nametree->start();
	nav := Navigator.new(navop);
	now := daytime->now();
	tree.create(big Qroot, mkd(".", Sys->DMDIR|8r555, big Qroot, now));
	tree.create(big Qroot, mkd("ctl", 8r666, big Qctl, now));
	tree.create(big Qroot, mkd("info", 8r444, big Qinfo, now));
	tree.create(big Qroot, mkd("img", 8r666, big Qimg, now));

	(tchan, srv) := Styxserver.new(sys->fildes(0), nav, big Qroot);

	tickchan := chan of int;
	pulseact := chan[1] of int;
	stopchan := chan[1] of int;
	spawn ticker(tickchan, pulseact, stopchan, 1000 / fps);
	pulsing := 0;

	for(;;) alt {
	gm := <-tchan =>
		if(gm == nil) {
			stopchan <-= 1;
			tree.quit();
			exit;
		}
		pick m := gm {
		Readerror =>
			stopchan <-= 1;
			tree.quit();
			exit;
		Read =>
			(c, err) := srv.canread(m);
			if(c == nil) {
				srv.error(m, err);
				break;
			}
			if(c.qtype & Sys->QTDIR) {
				srv.read(m);
				break;
			}
			case int c.path {
			Qinfo =>
				srv.reply(readstr(m, formatinfo()));
			Qctl =>
				srv.reply(readstr(m, ctlhelp()));
			Qimg =>
				srv.reply(readbytes(m, uploaded));
			* =>
				srv.error(m, Eperm);
			}
		Write =>
			(c, err) := srv.canwrite(m);
			if(c == nil) {
				srv.error(m, err);
				break;
			}
			case int c.path {
			Qctl =>
				cerr := execscript(string m.data);
				if(cerr != nil) {
					srv.error(m, cerr);
					break;
				}
				render();
				nowp := haspulse();
				if(nowp != pulsing) {
					pulsing = nowp;
					if(pulsing) {
						# wake ticker if idle
						alt {
						pulseact <-= 1 => ;
						* => ;
						}
					}
				}
				srv.reply(ref Rmsg.Write(m.tag, len m.data));
			Qimg =>
				werr := writeimgchunk(c.fid, m.offset, m.data);
				if(werr != nil)
					srv.error(m, werr);
				else
					srv.reply(ref Rmsg.Write(m.tag, len m.data));
			* =>
				srv.error(m, Eperm);
			}
		Clunk =>
			c := srv.clunk(m);
			if(c != nil && int c.path == Qimg) {
				b := takeimgbuf(c.fid);
				if(b != nil) {
					uploaded = assemblechunks(b.chunks, b.total);
					d := mkd("img", 8r666, big Qimg, daytime->now());
					d.length = big len uploaded;
					tree.wstat(big Qimg, d);
				}
			}
		* =>
			srv.default(gm);
		}

	<-tickchan =>
		if(haspulse()) {
			phase += 0.20;
			if(phase > 2.0 * Math->Pi)
				phase -= 2.0 * Math->Pi;
			render();
		} else {
			pulsing = 0;
		}
	}
}

ticker(tickchan, wakechan, stopchan: chan of int, ms: int)
{
	active := 0;
	for(;;) {
		if(!active) {
			alt {
			<-wakechan =>
				active = 1;
			<-stopchan =>
				exit;
			}
		}
		sys->sleep(ms);
		alt {
		<-stopchan =>
			exit;
		tickchan <-= 1 =>
			if(!haspulse())
				active = 0;
		}
	}
}

haspulse(): int
{
	for(l := objs; l != nil; l = tl l)
		if((hd l).pulse)
			return 1;
	return 0;
}

# --- Command parsing & execution ---

execscript(data: string): string
{
	# Split into lines and execute each non-empty, non-comment line.
	# Validate before mutating on single-line writes; for multi-line writes,
	# stop and return the first error.
	rest := data;
	while(rest != "") {
		(line, r) := str->splitl(rest, "\r\n");
		rest = str->drop(r, "\r\n");
		line = trimws(line);
		if(line == "" || line[0] == '#')
			continue;
		err := execcommand(line);
		if(err != nil)
			return err;
	}
	return nil;
}

execcommand(line: string): string
{
	(toks, perr) := parsetokens(line);
	if(perr != nil)
		return perr;
	if(toks == nil)
		return nil;

	cmd := str->tolower(hd toks);
	args := tl toks;

	case cmd {
	"clear" =>
		if(args != nil)
			return "clear takes no arguments";
		objs = nil;
		return nil;

	"del" or "delete" or "rm" =>
		if(len args != 1)
			return "usage: del <id>";
		id := hd args;
		if(str->prefix("id=", id))
			id = id[3:];
		if(id == "")
			return "del: empty id";
		delobj(id);
		return nil;

	"bg" =>
		if(len args != 1)
			return "usage: bg #RRGGBB";
		cstr := hd args;
		if(str->prefix("color=", cstr))
			cstr = cstr[6:];
		(col, ok) := parsecolor(cstr);
		if(!ok)
			return "bg: invalid color " + cstr;
		bgcol = col;
		return nil;

	"homography" =>
		if(len args == 1 && str->tolower(hd args) == "reset") {
			resethomography();
			return nil;
		}
		if(len args != 9)
			return "usage: homography h00 h01 h02 h10 h11 h12 h20 h21 h22 | reset";
		nh := array[9] of real;
		i := 0;
		for(l := args; l != nil; l = tl l) {
			(v, ok) := parsereal(hd l);
			if(!ok)
				return "homography: invalid number " + hd l;
			nh[i++] = v;
		}
		H = nh;
		return nil;

	"calibrate" =>
		mode := "show";
		if(args != nil) {
			if(len args != 1)
				return "usage: calibrate [show|clear]";
			mode = str->tolower(hd args);
		}
		if(mode == "clear") {
			clearcalibration();
			return nil;
		}
		if(mode == "show") {
			showcalibration();
			return nil;
		}
		return "usage: calibrate [show|clear]";

	"circle" =>
		return parsecirclereq(args);

	"arrow" =>
		return parselinereq(Oarrow, args);

	"line" =>
		return parselinereq(Oline, args);

	"rect" =>
		return parserectreq(args);

	"text" =>
		return parsetextreq(args);

	"image" =>
		return parseimagereq(args);

	* =>
		return "unknown command: " + cmd;
	}
}

parsecirclereq(args: list of string): string
{
	o := ref Obj(
		"", Ocircle,
		0.0, 0.0, 0.0, 0.0, 0.0, 0,
		int 16r00FF88FF, 0, 0, 3, 0, "", "", nil
	);
	hasid := 0; hasx := 0; hasy := 0; hasr := 0;

	for(; args != nil; args = tl args) {
		(k, v, ok) := splitkv(hd args);
		if(!ok)
			return "circle: expected key=value, got " + hd args;
		case k {
		"id" =>
			if(!validid(v))
				return "circle: invalid id";
			o.id = v; hasid = 1;
		"x" =>
			(rv, rok) := parsereal(v);
			if(!rok) return "circle: invalid x";
			o.x1 = rv; hasx = 1;
		"y" =>
			(rv, rok) := parsereal(v);
			if(!rok) return "circle: invalid y";
			o.y1 = rv; hasy = 1;
		"r" or "radius" =>
			(rv, rok) := parsereal(v);
			if(!rok || rv < 0.0) return "circle: invalid r";
			o.r = rv; hasr = 1;
		"color" =>
			(c, cok) := parsecolor(v);
			if(!cok) return "circle: invalid color " + v;
			o.color = c;
		"fill" =>
			if(v == "none") {
				o.hasfill = 0;
			} else {
				(c, cok) := parsecolor(v);
				if(!cok) return "circle: invalid fill " + v;
				o.fill = c; o.hasfill = 1;
			}
		"width" =>
			(w, wok) := parseintrange(v, 0, 100);
			if(!wok) return "circle: invalid width";
			o.width = w;
		"pulse" =>
			(p, pok) := parseintrange(v, 0, 1);
			if(!pok) return "circle: invalid pulse (0 or 1)";
			o.pulse = p;
		"norm" =>
			(nm, nok) := parsenorm(v);
			if(!nok) return "circle: invalid norm (0, 1, or 1000)";
			o.norm = nm;
		* =>
			return "circle: unknown key " + k;
		}
	}
	if(!hasid || !hasx || !hasy || !hasr)
		return "circle: requires id, x, y, r";
	upsertobj(o);
	return nil;
}

parselinereq(kind: int, args: list of string): string
{
	cname := "line";
	defcol := int 16r00FFFFFF;
	defw := 3;
	if(kind == Oarrow) {
		cname = "arrow";
		defcol = int 16rFFCC00FF;
		defw = 4;
	}
	o := ref Obj(
		"", kind,
		0.0, 0.0, 0.0, 0.0, 0.0, 0,
		defcol, 0, 0, defw, 0, "", "", nil
	);
	hasid := 0; hasx1 := 0; hasy1 := 0; hasx2 := 0; hasy2 := 0;

	for(; args != nil; args = tl args) {
		(k, v, ok) := splitkv(hd args);
		if(!ok)
			return cname + ": expected key=value, got " + hd args;
		case k {
		"id" =>
			if(!validid(v)) return cname + ": invalid id";
			o.id = v; hasid = 1;
		"x1" =>
			(rv, rok) := parsereal(v);
			if(!rok) return cname + ": invalid x1";
			o.x1 = rv; hasx1 = 1;
		"y1" =>
			(rv, rok) := parsereal(v);
			if(!rok) return cname + ": invalid y1";
			o.y1 = rv; hasy1 = 1;
		"x2" =>
			(rv, rok) := parsereal(v);
			if(!rok) return cname + ": invalid x2";
			o.x2 = rv; hasx2 = 1;
		"y2" =>
			(rv, rok) := parsereal(v);
			if(!rok) return cname + ": invalid y2";
			o.y2 = rv; hasy2 = 1;
		"color" =>
			(c, cok) := parsecolor(v);
			if(!cok) return cname + ": invalid color " + v;
			o.color = c;
		"width" =>
			(w, wok) := parseintrange(v, 1, 100);
			if(!wok) return cname + ": invalid width";
			o.width = w;
		"pulse" =>
			(p, pok) := parseintrange(v, 0, 1);
			if(!pok) return cname + ": invalid pulse (0 or 1)";
			o.pulse = p;
		"norm" =>
			(nm, nok) := parsenorm(v);
			if(!nok) return cname + ": invalid norm (0, 1, or 1000)";
			o.norm = nm;
		* =>
			return cname + ": unknown key " + k;
		}
	}
	if(!hasid || !hasx1 || !hasy1 || !hasx2 || !hasy2)
		return cname + ": requires id, x1, y1, x2, y2";
	upsertobj(o);
	return nil;
}

parserectreq(args: list of string): string
{
	o := ref Obj(
		"", Orect,
		0.0, 0.0, 0.0, 0.0, 0.0, 0,
		int 16r00E5FFFF, 0, 0, 3, 0, "", "", nil
	);
	hasid := 0;
	hasx := 0; hasy := 0; hasw := 0; hash := 0;
	hasx2 := 0; hasy2 := 0;
	rw := 0.0; rh := 0.0;

	for(; args != nil; args = tl args) {
		(k, v, ok) := splitkv(hd args);
		if(!ok)
			return "rect: expected key=value, got " + hd args;
		case k {
		"id" =>
			if(!validid(v)) return "rect: invalid id";
			o.id = v; hasid = 1;
		"x" or "x1" =>
			(rv, rok) := parsereal(v);
			if(!rok) return "rect: invalid x";
			o.x1 = rv; hasx = 1;
		"y" or "y1" =>
			(rv, rok) := parsereal(v);
			if(!rok) return "rect: invalid y";
			o.y1 = rv; hasy = 1;
		"x2" =>
			(rv, rok) := parsereal(v);
			if(!rok) return "rect: invalid x2";
			o.x2 = rv; hasx2 = 1;
		"y2" =>
			(rv, rok) := parsereal(v);
			if(!rok) return "rect: invalid y2";
			o.y2 = rv; hasy2 = 1;
		"w" or "width_box" =>
			(rv, rok) := parsereal(v);
			if(!rok || rv < 0.0) return "rect: invalid w";
			rw = rv; hasw = 1;
		"h" or "height" =>
			(rv, rok) := parsereal(v);
			if(!rok || rv < 0.0) return "rect: invalid h";
			rh = rv; hash = 1;
		"color" =>
			(c, cok) := parsecolor(v);
			if(!cok) return "rect: invalid color " + v;
			o.color = c;
		"fill" =>
			if(v == "none") {
				o.hasfill = 0;
			} else {
				(c, cok) := parsecolor(v);
				if(!cok) return "rect: invalid fill " + v;
				o.fill = c; o.hasfill = 1;
			}
		"width" =>
			(w, wok) := parseintrange(v, 0, 100);
			if(!wok) return "rect: invalid width";
			o.width = w;
		"pulse" =>
			(p, pok) := parseintrange(v, 0, 1);
			if(!pok) return "rect: invalid pulse (0 or 1)";
			o.pulse = p;
		"norm" =>
			(nm, nok) := parsenorm(v);
			if(!nok) return "rect: invalid norm (0, 1, or 1000)";
			o.norm = nm;
		* =>
			return "rect: unknown key " + k;
		}
	}
	if(hasw && hash) {
		o.x2 = o.x1 + rw;
		o.y2 = o.y1 + rh;
		hasx2 = 1;
		hasy2 = 1;
	}
	if(!hasid || !hasx || !hasy || !hasx2 || !hasy2)
		return "rect: requires id, x, y, w, h (or x1, y1, x2, y2)";
	upsertobj(o);
	return nil;
}

parsetextreq(args: list of string): string
{
	o := ref Obj(
		"", Otext,
		0.0, 0.0, 0.0, 0.0, 0.0, 0,
		int 16rFFFFFFFF, 0, 0, 0, 0, "", "", nil
	);
	hasid := 0; hasx := 0; hasy := 0; hasstr := 0;

	for(; args != nil; args = tl args) {
		(k, v, ok) := splitkv(hd args);
		if(!ok)
			return "text: expected key=value, got " + hd args;
		case k {
		"id" =>
			if(!validid(v)) return "text: invalid id";
			o.id = v; hasid = 1;
		"x" =>
			(rv, rok) := parsereal(v);
			if(!rok) return "text: invalid x";
			o.x1 = rv; hasx = 1;
		"y" =>
			(rv, rok) := parsereal(v);
			if(!rok) return "text: invalid y";
			o.y1 = rv; hasy = 1;
		"str" or "text" =>
			o.text = v; hasstr = 1;
		"color" =>
			(c, cok) := parsecolor(v);
			if(!cok) return "text: invalid color " + v;
			o.color = c;
		"bg" or "fill" =>
			if(v == "none") {
				o.hasfill = 0;
			} else {
				(c, cok) := parsecolor(v);
				if(!cok) return "text: invalid bg " + v;
				o.fill = c; o.hasfill = 1;
			}
		"font" =>
			if(getfont(v) == nil)
				return "text: cannot open font " + v;
			o.fontpath = v;
		"pulse" =>
			(p, pok) := parseintrange(v, 0, 1);
			if(!pok) return "text: invalid pulse (0 or 1)";
			o.pulse = p;
		"norm" =>
			(nm, nok) := parsenorm(v);
			if(!nok) return "text: invalid norm (0, 1, or 1000)";
			o.norm = nm;
		* =>
			return "text: unknown key " + k;
		}
	}
	if(!hasid || !hasx || !hasy || !hasstr)
		return "text: requires id, x, y, str";
	upsertobj(o);
	return nil;
}

# --- Scene graph helpers ---

upsertobj(o: ref Obj)
{
	# Update in-place if ID exists, otherwise append to preserve draw order
	out: list of ref Obj;
	found := 0;
	for(l := objs; l != nil; l = tl l) {
		cur := hd l;
		if(cur.id == o.id) {
			out = o :: out;
			found = 1;
		} else {
			out = cur :: out;
		}
	}
	if(!found)
		out = o :: out;
	objs = revobjs(out);
}

delobj(id: string)
{
	out: list of ref Obj;
	for(l := objs; l != nil; l = tl l)
		if((hd l).id != id)
			out = hd l :: out;
	objs = revobjs(out);
}

revobjs(l: list of ref Obj): list of ref Obj
{
	r: list of ref Obj;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

resethomography()
{
	H = array[] of {
		real canvasW, 0.0, 0.0,
		0.0, real canvasH, 0.0,
		0.0, 0.0, 1.0
	};
}

showcalibration()
{
	m := 80;
	pts := array[] of {
		Point(m, m),
		Point(canvasW - m, m),
		Point(canvasW - m, canvasH - m),
		Point(m, canvasH - m),
	};
	for(i := 0; i < len pts; i++) {
		p := pts[i];
		id := sys->sprint("_cal%d", i);
		upsertobj(ref Obj(id + "_c", Ocircle, real p.x, real p.y, 0.0, 0.0, 24.0, 0, int 16r00FF00FF, 0, 0, 3, 0, "", "", nil));
		upsertobj(ref Obj(id + "_h", Oline, real(p.x - 36), real p.y, real(p.x + 36), real p.y, 0.0, 0, int 16rFFFFFFFF, 0, 0, 2, 0, "", "", nil));
		upsertobj(ref Obj(id + "_v", Oline, real p.x, real(p.y - 36), real p.x, real(p.y + 36), 0.0, 0, int 16rFFFFFFFF, 0, 0, 2, 0, "", "", nil));
		lbl := sys->sprint("C%d(%d,%d)", i, p.x, p.y);
		tw := deffont.width(lbl);
		tx := p.x + 44;
		if(p.x > canvasW / 2)
			tx = p.x - tw - 44;
		ty := p.y - deffont.height / 2;
		upsertobj(ref Obj(id + "_t", Otext, real tx, real ty, 0.0, 0.0, 0.0, 0, int 16rFFFF00FF, 0, 0, 0, 0, lbl, "", nil));
	}
}

clearcalibration()
{
	for(i := 0; i < 4; i++) {
		id := sys->sprint("_cal%d", i);
		delobj(id + "_c");
		delobj(id + "_h");
		delobj(id + "_v");
		delobj(id + "_t");
	}
}

# --- Coordinate projection ---

mappt(x, y: real, norm: int): Point
{
	if(norm == 0)
		return Point(int math->rint(x), int math->rint(y));
	u := x;
	v := y;
	if(norm == 1000) {
		u = x / 1000.0;
		v = y / 1000.0;
	}
	w := H[6]*u + H[7]*v + H[8];
	if(math->fabs(w) < 1e-9)
		w = 1.0;
	px := (H[0]*u + H[1]*v + H[2]) / w;
	py := (H[3]*u + H[4]*v + H[5]) / w;
	return Point(int math->rint(px), int math->rint(py));
}

mapradius(x, y, r: real, norm: int): (int, int)
{
	if(norm == 0) {
		ri := int math->rint(r);
		return (ri, ri);
	}
	c := mappt(x, y, norm);
	px := mappt(x + r, y, norm);
	py := mappt(x, y + r, norm);
	rx := int math->rint(math->hypot(real(px.x - c.x), real(px.y - c.y)));
	ry := int math->rint(math->hypot(real(py.x - c.x), real(py.y - c.y)));
	if(rx < 1) rx = 1;
	if(ry < 1) ry = 1;
	return (rx, ry);
}

# --- Rendering ---

render()
{
	# Fill backbuffer with background color (pure black #000000 by default)
	back.draw(back.r, getbrush(bgcol), nil, Point(0, 0));

	wave := 0.5 + 0.5 * math->sin(phase);	# 0.0 .. 1.0

	for(l := objs; l != nil; l = tl l)
		drawobj(hd l, wave);

	# Atomic blit to display
	screen.draw(screen.r, back, nil, back.r.min);
	screen.flush(Draw->Flushnow);
}

drawobj(o: ref Obj, wave: real)
{
	col := o.color;
	if(o.pulse)
		col = pulsecolor(col, 0.55 + 0.45 * wave);
	brush := getbrush(col);
	zp := Point(0, 0);

	case o.kind {
	Ocircle =>
		c := mappt(o.x1, o.y1, o.norm);
		(rx, ry) := mapradius(o.x1, o.y1, o.r, o.norm);
		if(o.pulse) {
			scale := 0.94 + 0.16 * wave;
			rx = int math->rint(real rx * scale);
			ry = int math->rint(real ry * scale);
		}
		if(o.hasfill) {
			fcol := o.fill;
			if(o.pulse)
				fcol = pulsecolor(fcol, 0.55 + 0.45 * wave);
			back.fillellipse(c, rx, ry, getbrush(fcol), zp);
		}
		if(o.width > 0) {
			thick := (o.width - 1) / 2;
			if(o.pulse) {
				# Subtle outer halo ring for projector visibility
				halo := getbrush(pulsecolor(o.color, 0.25 + 0.30 * wave));
				back.ellipse(c, rx + o.width + 4, ry + o.width + 4, 0, halo, zp);
			}
			back.ellipse(c, rx, ry, thick, brush, zp);
		}

	Oline =>
		p1 := mappt(o.x1, o.y1, o.norm);
		p2 := mappt(o.x2, o.y2, o.norm);
		rad := o.width / 2;
		back.line(p1, p2, Draw->Enddisc, Draw->Enddisc, rad, brush, zp);

	Oarrow =>
		p1 := mappt(o.x1, o.y1, o.norm);
		p2 := mappt(o.x2, o.y2, o.norm);
		drawarrow(p1, p2, o.width, o.pulse, wave, brush);

	Orect =>
		p1 := mappt(o.x1, o.y1, o.norm);
		p2 := mappt(o.x2, o.y2, o.norm);
		r := Rect(p1, p2).canon();
		if(o.hasfill) {
			fcol := o.fill;
			if(o.pulse)
				fcol = pulsecolor(fcol, 0.55 + 0.45 * wave);
			back.draw(r, getbrush(fcol), nil, zp);
		}
		if(o.width > 0)
			back.border(r, o.width, brush, zp);

	Otext =>
		p := mappt(o.x1, o.y1, o.norm);
		f := deffont;
		if(o.fontpath != "") {
			nf := getfont(o.fontpath);
			if(nf != nil)
				f = nf;
		}
		if(o.hasfill) {
			tw := f.width(o.text);
			pad := 6;
			r := Rect(Point(p.x - pad, p.y - pad), Point(p.x + tw + pad, p.y + f.height + pad));
			back.draw(r, getbrush(o.fill), nil, zp);
		}
		back.text(p, brush, zp, f, o.text);

	Oimage =>
		if(o.img != nil) {
			p := mappt(o.x1, o.y1, o.norm);
			r := Rect(p, p.add(o.img.r.size()));
			back.draw(r, o.img, nil, o.img.r.min);
		}
	}
}

drawarrow(p1, p2: Point, width, pulse: int, wave: real, brush: ref Image)
{
	dx := real(p2.x - p1.x);
	dy := real(p2.y - p1.y);
	dist := math->hypot(dx, dy);
	rad := width / 2;
	zp := Point(0, 0);

	if(dist < 1.0) {
		back.fillellipse(p1, rad + 2, rad + 2, brush, zp);
		return;
	}

	ux := dx / dist;
	uy := dy / dist;

	headlen := real(width * 6);
	if(headlen < 24.0)
		headlen = 24.0;
	if(pulse)
		headlen *= 0.95 + 0.15 * wave;
	if(headlen > dist * 0.65)
		headlen = dist * 0.65;
	headw := headlen * 0.50;

	# Shaft ends cleanly at the base of the arrowhead
	bx := real p2.x - ux * (headlen * 0.80);
	by := real p2.y - uy * (headlen * 0.80);
	base := Point(int math->rint(bx), int math->rint(by));
	back.line(p1, base, Draw->Enddisc, Draw->Endsquare, rad, brush, zp);

	# Triangular arrowhead
	hx := real p2.x - ux * headlen;
	hy := real p2.y - uy * headlen;
	nx := -uy;
	ny := ux;
	left := Point(int math->rint(hx + nx * headw), int math->rint(hy + ny * headw));
	right := Point(int math->rint(hx - nx * headw), int math->rint(hy - ny * headw));
	tri := array[] of { p2, left, right, p2 };
	back.fillpoly(tri, ~0, brush, zp);
	back.poly(tri, Draw->Enddisc, Draw->Enddisc, 0, brush, zp);
}

pulsecolor(rgba: int, factor: real): int
{
	r := int(real((rgba >> 24) & 16rFF) * factor);
	g := int(real((rgba >> 16) & 16rFF) * factor);
	b := int(real((rgba >> 8) & 16rFF) * factor);
	if(r > 255) r = 255;
	if(g > 255) g = 255;
	if(b > 255) b = 255;
	return (r << 24) | (g << 16) | (b << 8) | (rgba & 16rFF);
}

getbrush(rgba: int): ref Image
{
	for(l := brushes; l != nil; l = tl l) {
		e := hd l;
		if(e.rgba == rgba)
			return e.img;
	}
	if(nbrushes >= 128) {
		brushes = nil;
		nbrushes = 0;
	}
	img := disp.color(rgba);
	brushes = ref BrushEntry(rgba, img) :: brushes;
	nbrushes++;
	return img;
}

getfont(path: string): ref Font
{
	for(l := fonts; l != nil; l = tl l) {
		e := hd l;
		if(e.path == path)
			return e.font;
	}
	f := Font.open(disp, path);
	if(f != nil)
		fonts = ref FontEntry(path, f) :: fonts;
	return f;
}

# --- Info & help formatting ---

formatinfo(): string
{
	s := sys->sprint("size %d %d\n", canvasW, canvasH);
	s += sys->sprint("bg %s\n", fmtcolor(bgcol));
	s += sys->sprint("homography %.6g %.6g %.6g %.6g %.6g %.6g %.6g %.6g %.6g\n",
		H[0], H[1], H[2], H[3], H[4], H[5], H[6], H[7], H[8]);
	s += sys->sprint("objects %d\n", len objs);
	for(l := objs; l != nil; l = tl l) {
		o := hd l;
		case o.kind {
		Ocircle =>
			s += sys->sprint("%s circle x=%.6g y=%.6g r=%.6g color=%s width=%d pulse=%d",
				o.id, o.x1, o.y1, o.r, fmtcolor(o.color), o.width, o.pulse);
			if(o.hasfill)
				s += " fill=" + fmtcolor(o.fill);
			if(o.norm)
				s += sys->sprint(" norm=%d", o.norm);
			s += "\n";
		Oarrow =>
			s += sys->sprint("%s arrow x1=%.6g y1=%.6g x2=%.6g y2=%.6g color=%s width=%d pulse=%d",
				o.id, o.x1, o.y1, o.x2, o.y2, fmtcolor(o.color), o.width, o.pulse);
			if(o.norm)
				s += sys->sprint(" norm=%d", o.norm);
			s += "\n";
		Oline =>
			s += sys->sprint("%s line x1=%.6g y1=%.6g x2=%.6g y2=%.6g color=%s width=%d pulse=%d",
				o.id, o.x1, o.y1, o.x2, o.y2, fmtcolor(o.color), o.width, o.pulse);
			if(o.norm)
				s += sys->sprint(" norm=%d", o.norm);
			s += "\n";
		Orect =>
			s += sys->sprint("%s rect x1=%.6g y1=%.6g x2=%.6g y2=%.6g color=%s width=%d pulse=%d",
				o.id, o.x1, o.y1, o.x2, o.y2, fmtcolor(o.color), o.width, o.pulse);
			if(o.hasfill)
				s += " fill=" + fmtcolor(o.fill);
			if(o.norm)
				s += sys->sprint(" norm=%d", o.norm);
			s += "\n";
		Otext =>
			s += sys->sprint("%s text x=%.6g y=%.6g str=%q color=%s pulse=%d",
				o.id, o.x1, o.y1, o.text, fmtcolor(o.color), o.pulse);
			if(o.hasfill)
				s += " bg=" + fmtcolor(o.fill);
			if(o.fontpath != "")
				s += " font=" + o.fontpath;
			if(o.norm)
				s += sys->sprint(" norm=%d", o.norm);
			s += "\n";
		Oimage =>
			s += sys->sprint("%s image x=%.6g y=%.6g w=%.6g h=%.6g",
				o.id, o.x1, o.y1, o.x2, o.y2);
			if(o.text != "")
				s += sys->sprint(" path=%q", o.text);
			if(o.norm)
				s += sys->sprint(" norm=%d", o.norm);
			s += "\n";
		}
	}
	return s;
}

ctlhelp(): string
{
	return "clear\n"
		+ "del <id>\n"
		+ "bg #RRGGBB\n"
		+ "circle id=<id> x=<n> y=<n> r=<n> [color=#RRGGBB] [fill=#RRGGBB] [width=3] [pulse=0|1] [norm=0|1|1000]\n"
		+ "arrow id=<id> x1=<n> y1=<n> x2=<n> y2=<n> [color=#RRGGBB] [width=4] [pulse=0|1] [norm=0|1|1000]\n"
		+ "line id=<id> x1=<n> y1=<n> x2=<n> y2=<n> [color=#RRGGBB] [width=3] [pulse=0|1] [norm=0|1|1000]\n"
		+ "rect id=<id> x=<n> y=<n> w=<n> h=<n> [color=#RRGGBB] [fill=#RRGGBB] [width=3] [pulse=0|1] [norm=0|1|1000]\n"
		+ "text id=<id> x=<n> y=<n> str=\"...\" [color=#RRGGBB] [bg=#RRGGBB] [font=/fonts/...] [pulse=0|1] [norm=0|1|1000]\n"
		+ "image id=<id> [x=<n>] [y=<n>] [w=<n>] [h=<n>] [path=<file>|src=upload] [norm=0|1|1000]\n"
		+ "homography h00 h01 h02 h10 h11 h12 h20 h21 h22 | reset\n"
		+ "calibrate [show|clear]\n";
}

# --- Parsing utilities ---

# Tokenizes a command line, respecting "..." and '...' (including inside key="val with spaces").
parsetokens(s: string): (list of string, string)
{
	toks: list of string;
	n := len s;
	i := 0;
	while(i < n) {
		while(i < n && (s[i] == ' ' || s[i] == '\t'))
			i++;
		if(i >= n)
			break;
		tok := "";
		while(i < n && s[i] != ' ' && s[i] != '\t') {
			c := s[i];
			if(c == '"' || c == '\'') {
				q := c;
				i++;
				closed := 0;
				while(i < n) {
					if(s[i] == '\\' && q == '"' && i + 1 < n) {
						i++;
						tok[len tok] = s[i];
						i++;
						continue;
					}
					if(s[i] == q) {
						closed = 1;
						i++;
						break;
					}
					tok[len tok] = s[i];
					i++;
				}
				if(!closed)
					return (nil, "unterminated quote");
			} else {
				tok[len tok] = c;
				i++;
			}
		}
		toks = tok :: toks;
	}
	# reverse
	out: list of string;
	for(; toks != nil; toks = tl toks)
		out = hd toks :: out;
	return (out, nil);
}

splitkv(tok: string): (string, string, int)
{
	(k, rest) := str->splitl(tok, "=");
	if(k == "" || rest == "")
		return ("", "", 0);
	return (str->tolower(k), rest[1:], 1);
}

validid(id: string): int
{
	if(id == "" || len id > 64)
		return 0;
	for(i := 0; i < len id; i++) {
		c := id[i];
		if(c <= ' ' || c > '~')
			return 0;
	}
	return 1;
}

parsereal(s: string): (real, int)
{
	if(s == "")
		return (0.0, 0);
	(v, rem) := str->toreal(s, 10);
	if(rem != "" || math->isnan(v) || !math->finite(v))
		return (0.0, 0);
	return (v, 1);
}

parseintrange(s: string, lo, hi: int): (int, int)
{
	if(s == "")
		return (0, 0);
	(v, rem) := str->toint(s, 10);
	if(rem != "" || v < lo || v > hi)
		return (0, 0);
	return (v, 1);
}

parsenorm(s: string): (int, int)
{
	if(s == "0" || s == "1" || s == "1000")
		return (int s, 1);
	return (0, 0);
}

parsecolor(s: string): (int, int)
{
	if(len s > 0 && s[0] == '#')
		s = s[1:];
	if(len s == 6) {
		(rgb, rem) := str->toint(s, 16);
		if(rem != "" || rgb < 0)
			return (0, 0);
		return ((rgb << 8) | 16rFF, 1);
	}
	if(len s == 8) {
		(hi, rem1) := str->toint(s[0:4], 16);
		(lo, rem2) := str->toint(s[4:8], 16);
		if(rem1 != "" || rem2 != "" || hi < 0 || lo < 0)
			return (0, 0);
		return ((hi << 16) | lo, 1);
	}
	return (0, 0);
}

fmtcolor(rgba: int): string
{
	return sys->sprint("#%02x%02x%02x",
		(rgba >> 24) & 16rFF, (rgba >> 16) & 16rFF, (rgba >> 8) & 16rFF);
}

trimws(s: string): string
{
	s = str->drop(s, " \t\r\n");
	while(len s > 0) {
		c := s[len s - 1];
		if(c == ' ' || c == '\t' || c == '\r' || c == '\n')
			s = s[0:len s - 1];
		else
			break;
	}
	return s;
}

# --- Image upload & decoding (JPEG, PNG, GIF) ---

writeimgchunk(fid: int, offset: big, data: array of byte): string
{
	b := findimgbuf(fid);
	if(offset == big 0 || b == nil) {
		if(offset != big 0)
			return "img: write must start at offset 0";
		takeimgbuf(fid);
		b = ref ImgBuf(fid, nil, 0);
		imgbufs = b :: imgbufs;
	}
	if(offset != big b.total)
		return "img: non-sequential write";
	if(b.total + len data > MAXIMGSIZE)
		return "img: image exceeds maximum size (16MB)";
	cp := array[len data] of byte;
	cp[0:] = data;
	b.chunks = cp :: b.chunks;
	b.total += len cp;
	return nil;
}

findimgbuf(fid: int): ref ImgBuf
{
	for(l := imgbufs; l != nil; l = tl l)
		if((hd l).fid == fid)
			return hd l;
	return nil;
}

takeimgbuf(fid: int): ref ImgBuf
{
	out: list of ref ImgBuf;
	found: ref ImgBuf;
	for(l := imgbufs; l != nil; l = tl l) {
		if((hd l).fid == fid)
			found = hd l;
		else
			out = hd l :: out;
	}
	imgbufs = out;
	return found;
}

assemblechunks(chunks: list of array of byte, total: int): array of byte
{
	if(total <= 0)
		return nil;
	out := array[total] of byte;
	pos := total;
	for(; chunks != nil; chunks = tl chunks) {
		c := hd chunks;
		pos -= len c;
		out[pos:] = c;
	}
	return out;
}

readfilebytes(path: string): (array of byte, string)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return (nil, sys->sprint("cannot open %s: %r", path));
	chunks: list of array of byte;
	total := 0;
	for(;;) {
		buf := array[16384] of byte;
		n := sys->read(fd, buf, len buf);
		if(n < 0)
			return (nil, sys->sprint("read error on %s: %r", path));
		if(n == 0)
			break;
		if(total + n > MAXIMGSIZE)
			return (nil, "image file exceeds maximum size (16MB)");
		chunks = buf[0:n] :: chunks;
		total += n;
	}
	if(total == 0)
		return (nil, "empty image file: " + path);
	return (assemblechunks(chunks, total), nil);
}

parseimagereq(args: list of string): string
{
	o := ref Obj(
		"", Oimage,
		0.0, 0.0, 0.0, 0.0, 0.0, 0,
		int 16rFFFFFFFF, 0, 0, 0, 0, "", "", nil
	);
	hasid := 0;
	hasw := 0; hash := 0;
	rw := 0.0; rh := 0.0;
	path := "";

	for(; args != nil; args = tl args) {
		(k, v, ok) := splitkv(hd args);
		if(!ok)
			return "image: expected key=value, got " + hd args;
		case k {
		"id" =>
			if(!validid(v)) return "image: invalid id";
			o.id = v; hasid = 1;
		"x" =>
			(rv, rok) := parsereal(v);
			if(!rok) return "image: invalid x";
			o.x1 = rv;
		"y" =>
			(rv, rok) := parsereal(v);
			if(!rok) return "image: invalid y";
			o.y1 = rv;
		"w" or "width" =>
			(rv, rok) := parsereal(v);
			if(!rok || rv <= 0.0) return "image: invalid w";
			rw = rv; hasw = 1;
		"h" or "height" =>
			(rv, rok) := parsereal(v);
			if(!rok || rv <= 0.0) return "image: invalid h";
			rh = rv; hash = 1;
		"path" or "file" or "src" =>
			path = v;
		"norm" =>
			(nm, nok) := parsenorm(v);
			if(!nok) return "image: invalid norm (0, 1, or 1000)";
			o.norm = nm;
		* =>
			return "image: unknown key " + k;
		}
	}
	if(!hasid)
		return "image: requires id";

	data: array of byte;
	err: string;
	if(path == "" || path == "upload" || path == "img") {
		if(len uploaded == 0)
			return "image: no image uploaded to img file";
		data = uploaded;
		o.text = "upload";
	} else {
		(data, err) = readfilebytes(path);
		if(err != nil)
			return "image: " + err;
		o.text = path;
	}

	(raw, derr) := decodeimage(data);
	if(derr != nil)
		return "image: " + derr;

	srcW := raw.r.dx();
	srcH := raw.r.dy();
	if(srcW <= 0 || srcH <= 0)
		return "image: empty decoded image";

	dstW := 0;
	dstH := 0;
	if(hasw) {
		if(o.norm > 0) {
			p0 := mappt(o.x1, o.y1, o.norm);
			p1 := mappt(o.x1 + rw, o.y1, o.norm);
			dstW = int math->rint(math->hypot(real(p1.x - p0.x), real(p1.y - p0.y)));
		} else
			dstW = int math->rint(rw);
	}
	if(hash) {
		if(o.norm > 0) {
			p0 := mappt(o.x1, o.y1, o.norm);
			p1 := mappt(o.x1, o.y1 + rh, o.norm);
			dstH = int math->rint(math->hypot(real(p1.x - p0.x), real(p1.y - p0.y)));
		} else
			dstH = int math->rint(rh);
	}

	if(dstW <= 0 && dstH <= 0) {
		# Fit within canvas preserving aspect ratio if larger than canvas
		dstW = srcW;
		dstH = srcH;
		if(dstW > canvasW) {
			dstH = (dstH * canvasW) / dstW;
			dstW = canvasW;
		}
		if(dstH > canvasH) {
			dstW = (dstW * canvasH) / dstH;
			dstH = canvasH;
		}
	} else if(dstW <= 0) {
		dstW = (srcW * dstH) / srcH;
	} else if(dstH <= 0) {
		dstH = (srcH * dstW) / srcW;
	}

	if(dstW < 1) dstW = 1;
	if(dstH < 1) dstH = 1;
	if(dstW > 4096 || dstH > 4096)
		return "image: target dimensions too large";

	(img, rerr) := rawtoimage(raw, dstW, dstH);
	if(rerr != nil)
		return "image: " + rerr;

	o.img = img;
	o.x2 = real dstW;
	o.y2 = real dstH;
	upsertobj(o);
	return nil;
}

decodeimage(data: array of byte): (ref RImagefile->Rawimage, string)
{
	if(len data < 8)
		return (nil, "image data too short");

	mod: RImagefile;
	if(data[0] == byte 16rFF && data[1] == byte 16rD8) {
		if(readjpg == nil) {
			readjpg = load RImagefile RImagefile->READJPGPATH;
			if(readjpg == nil)
				return (nil, sys->sprint("cannot load %s: %r", RImagefile->READJPGPATH));
			readjpg->init(bufio);
		}
		mod = readjpg;
	} else if(data[0] == byte 137 && data[1] == byte 'P' && data[2] == byte 'N' && data[3] == byte 'G') {
		if(readpng == nil) {
			readpng = load RImagefile RImagefile->READPNGPATH;
			if(readpng == nil)
				return (nil, sys->sprint("cannot load %s: %r", RImagefile->READPNGPATH));
			readpng->init(bufio);
		}
		mod = readpng;
	} else if(string data[0:6] == "GIF87a" || string data[0:6] == "GIF89a") {
		if(readgif == nil) {
			readgif = load RImagefile RImagefile->READGIFPATH;
			if(readgif == nil)
				return (nil, sys->sprint("cannot load %s: %r", RImagefile->READGIFPATH));
			readgif->init(bufio);
		}
		mod = readgif;
	} else {
		return (nil, "unsupported image format (expected JPEG, PNG, or GIF)");
	}

	iob := bufio->aopen(data);
	if(iob == nil)
		return (nil, "cannot open image buffer");
	(raw, err) := mod->read(iob);
	iob.close();
	if(err != "")
		return (nil, err);
	if(raw == nil)
		return (nil, "failed to decode image");
	return (raw, nil);
}

# Convert Rawimage to a true-color Draw->RGB24 Image scaled to dstW x dstH.
# Inferno Draw->RGB24 stores pixels in B, G, R byte order.
rawtoimage(raw: ref RImagefile->Rawimage, dstW, dstH: int): (ref Image, string)
{
	srcW := raw.r.dx();
	srcH := raw.r.dy();
	img := disp.newimage(Rect(Point(0, 0), Point(dstW, dstH)), Draw->RGB24, 0, Draw->Black);
	if(img == nil)
		return (nil, sys->sprint("cannot allocate draw image (%dx%d): %r", dstW, dstH));

	pixels := array[dstW * dstH * 3] of byte;
	xmap := array[dstW] of int;
	for(x := 0; x < dstW; x++)
		xmap[x] = (x * srcW) / dstW;

	case raw.chandesc {
	RImagefile->CRGB =>
		if(raw.nchans < 3)
			return (nil, sys->sprint("RGB image has %d channels", raw.nchans));
		rp := raw.chans[0];
		gp := raw.chans[1];
		bp := raw.chans[2];
		di := 0;
		for(y := 0; y < dstH; y++) {
			row := ((y * srcH) / dstH) * srcW;
			for(x = 0; x < dstW; x++) {
				si := row + xmap[x];
				pixels[di++] = bp[si];
				pixels[di++] = gp[si];
				pixels[di++] = rp[si];
			}
		}
	RImagefile->CY =>
		if(raw.nchans < 1)
			return (nil, "Y image has no channels");
		yp := raw.chans[0];
		di := 0;
		for(y := 0; y < dstH; y++) {
			row := ((y * srcH) / dstH) * srcW;
			for(x = 0; x < dstW; x++) {
				v := yp[row + xmap[x]];
				pixels[di++] = v;
				pixels[di++] = v;
				pixels[di++] = v;
			}
		}
	RImagefile->CRGB1 =>
		if(raw.nchans < 1 || len raw.cmap < 3)
			return (nil, "invalid paletted image");
		ip := raw.chans[0];
		cm := raw.cmap;
		di := 0;
		for(y := 0; y < dstH; y++) {
			row := ((y * srcH) / dstH) * srcW;
			for(x = 0; x < dstW; x++) {
				ci := int ip[row + xmap[x]] * 3;
				if(ci + 2 < len cm) {
					pixels[di++] = cm[ci + 2];
					pixels[di++] = cm[ci + 1];
					pixels[di++] = cm[ci + 0];
				} else {
					pixels[di++] = byte 0;
					pixels[di++] = byte 0;
					pixels[di++] = byte 0;
				}
			}
		}
	* =>
		return (nil, sys->sprint("unsupported channel format %d", raw.chandesc));
	}

	if(img.writepixels(img.r, pixels) < 0)
		return (nil, sys->sprint("writepixels failed: %r"));
	return (img, nil);
}

readuser(): string
{
	fd := sys->open("/dev/user", Sys->OREAD);
	if(fd == nil)
		return "inferno";
	buf := array[64] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return "inferno";
	return string buf[0:n];
}

mkd(name: string, perm: int, path: big, t: int): Sys->Dir
{
	d := Sys->zerodir;
	d.name = name;
	d.uid = owner;
	d.gid = owner;
	d.qid.path = path;
	if(perm & Sys->DMDIR)
		d.qid.qtype = Sys->QTDIR;
	else
		d.qid.qtype = Sys->QTFILE;
	d.mode = perm;
	d.atime = t;
	d.mtime = t;
	return d;
}

fail(msg: string)
{
	sys->fprint(sys->fildes(2), "worktopfs: %s\n", msg);
	raise "fail:" + msg;
}
