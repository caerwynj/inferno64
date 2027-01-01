implement PixelCamFS;

#
# pixelcamfs — Styx/9P camera server for Android/Termux (NDK Camera2 pixel-snap).
#
# Served files (compatible with camfs(4)):
#   image.jpg (-r--r--r--)  Each open() captures a fresh JPEG frame.
#   ctl       (-rw-rw-r--)  Read settings; write: camera <id>, size <WxH>, skip <N>, cmd <path>
#
# Usage:
#   pixelcamfs [-D] [-c camid] [-s WxH] [-k skip] [-p snapcmd] [-t tmpfile] [-m mntpt]
#   (Without -m, serves Styx on fd 0 for grid/regstyxlisten or mount -c.)
#

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "draw.m";
include "arg.m";
include "string.m";
	str: String;
include "styx.m";
	styx: Styx;
	Tmsg, Rmsg: import styx;
include "styxservers.m";
	styxservers: Styxservers;
	Styxserver, Navigator, Navop, Fid: import styxservers;
	Ebadarg, Enotfound, Eperm: import styxservers;

PixelCamFS: module
{
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

Qroot, Qimage, Qctl: con iota;

camid := "0";
capw := 1280;
caph := 720;
capskip := 3;
snapcmd := "/data/data/com.termux/files/home/bin/pixel-snap";
tmpfile := "/data/data/com.termux/files/usr/tmp/pixelcam.jpg";
lastsize := big 0;
caplock: chan of int;

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	arg := load Arg Arg->PATH;
	str = load String String->PATH;
	styx = load Styx Styx->PATH;
	styxservers = load Styxservers Styxservers->PATH;

	styx->init();
	styxservers->init(styx);

	mntpt := "";
	arg->init(args);
	arg->setusage("pixelcamfs [-D] [-c camid] [-s WxH] [-k skip] [-p snapcmd] [-t tmpfile] [-m mntpt]");
	while((o := arg->opt()) != 0) {
		case o {
		'D' => styxservers->traceset(1);
		'c' => camid = arg->earg();
		's' => parse_size(arg->earg());
		'k' => capskip = int arg->earg();
		'p' => snapcmd = arg->earg();
		't' => tmpfile = arg->earg();
		'm' => mntpt = arg->earg();
		* => arg->usage();
		}
	}

	if(sys->stat("/cmd/clone").t0 < 0)
		sys->bind("#C", "/", Sys->MBEFORE);

	caplock = chan[1] of int;
	caplock <-= 1;

	navch := chan of ref Navop;
	spawn navigator(navch);
	nav := Navigator.new(navch);

	if(mntpt != "") {
		fds := array[2] of ref Sys->FD;
		if(sys->pipe(fds) < 0) {
			sys->fprint(sys->fildes(2), "pixelcamfs: pipe: %r\n");
			raise "fail:pipe";
		}
		(tchan, srv) := Styxserver.new(fds[0], nav, big Qroot);
		spawn serveloop(tchan, srv);
		if(sys->mount(fds[1], nil, mntpt, Sys->MREPL|Sys->MCREATE, nil) < 0) {
			sys->fprint(sys->fildes(2), "pixelcamfs: mount %s: %r\n", mntpt);
			raise "fail:mount";
		}
	} else {
		(tchan, srv) := Styxserver.new(sys->fildes(0), nav, big Qroot);
		serveloop(tchan, srv);
	}
}

parse_size(s: string): int
{
	(ws, rest) := str->splitl(s, "xX");
	if(rest == nil || len rest < 2)
		return 0;
	w := int ws;
	h := int rest[1:];
	if(w < 160 || h < 120 || w > 8192 || h > 8192)
		return 0;
	capw = w;
	caph = h;
	return 1;
}

mkd(qpath: int, name: string, mode: int, length: big): ref Sys->Dir
{
	d := ref sys->zerodir;
	d.name = name;
	d.uid = "pixel8a";
	d.gid = "pixel8a";
	d.qid.path = big qpath;
	if(mode & Sys->DMDIR)
		d.qid.qtype = Sys->QTDIR;
	else
		d.qid.qtype = Sys->QTFILE;
	d.mode = mode;
	d.length = length;
	return d;
}

navigator(c: chan of ref Navop)
{
	for(;;) {
		req := <-c;
		if(req == nil)
			return;
		pick r := req {
		Stat =>
			case int r.path {
			Qroot =>
				r.reply <-= (mkd(Qroot, "/", Sys->DMDIR|8r555, big 0), nil);
			Qimage =>
				r.reply <-= (mkd(Qimage, "image.jpg", 8r444, lastsize), nil);
			Qctl =>
				r.reply <-= (mkd(Qctl, "ctl", 8r664, big len ctltext()), nil);
			* =>
				r.reply <-= (nil, Enotfound);
			}
		Walk =>
			if(int r.path != Qroot) {
				r.reply <-= (nil, Enotfound);
				continue;
			}
			case r.name {
			".." or "." =>
				r.reply <-= (mkd(Qroot, "/", Sys->DMDIR|8r555, big 0), nil);
			"image.jpg" =>
				r.reply <-= (mkd(Qimage, "image.jpg", 8r444, lastsize), nil);
			"ctl" =>
				r.reply <-= (mkd(Qctl, "ctl", 8r664, big len ctltext()), nil);
			* =>
				r.reply <-= (nil, Enotfound);
			}
		Readdir =>
			if(int r.path != Qroot) {
				r.reply <-= (nil, Enotfound);
				continue;
			}
			entries := array[] of {
				mkd(Qimage, "image.jpg", 8r444, lastsize),
				mkd(Qctl, "ctl", 8r664, big len ctltext()),
			};
			for(i := r.offset; i < len entries && i < r.offset + r.count; i++)
				r.reply <-= (entries[i], nil);
			r.reply <-= (nil, nil);
		}
	}
}

ctltext(): string
{
	return sprint("camera %s\nsize %dx%d\nskip %d\ncmd %s\n",
		camid, capw, caph, capskip, snapcmd);
}

apply_ctl(s: string): string
{
	(nil, lines) := sys->tokenize(s, "\r\n");
	for(; lines != nil; lines = tl lines) {
		(n, flds) := sys->tokenize(hd lines, " \t");
		if(n < 2)
			continue;
		k := hd flds;
		v := hd tl flds;
		case k {
		"camera" or "device" =>
			camid = v;
		"size" =>
			if(!parse_size(v))
				return "invalid size (use WxH)";
		"skip" =>
			sk := int v;
			if(sk < 0 || sk > 30)
				return "invalid skip (0..30)";
			capskip = sk;
		"cmd" =>
			snapcmd = v;
		* =>
			return "unknown ctl command: " + k;
		}
	}
	return nil;
}

capture_jpeg(): (array of byte, string)
{
	<-caplock;
	(data, err) := capture_jpeg_locked();
	caplock <-= 1;
	return (data, err);
}

capture_jpeg_locked(): (array of byte, string)
{
	cfd := sys->open("/cmd/clone", Sys->ORDWR);
	if(cfd == nil)
		return (nil, sprint("open /cmd/clone: %r"));
	buf := array[32] of byte;
	n := sys->read(cfd, buf, len buf);
	if(n <= 0)
		return (nil, "read /cmd/clone failed");
	cid := string buf[:n];
	while(len cid > 0 && (cid[len cid - 1] == '\n' || cid[len cid - 1] == ' '))
		cid = cid[:len cid - 1];

	# Open stderr & wait before exec so we capture any failure message
	wfd := sys->open("/cmd/" + cid + "/wait", Sys->OREAD);
	efd := sys->open("/cmd/" + cid + "/stderr", Sys->OREAD);

	execstr := sprint("exec %s -c %s -w %d -h %d -s %d %s",
		snapcmd, camid, capw, caph, capskip, tmpfile);
	if(sys->fprint(cfd, "%s", execstr) < 0)
		return (nil, sprint("exec %s: %r", snapcmd));

	errtxt := "";
	if(efd != nil) {
		eb := array[1024] of byte;
		en := sys->read(efd, eb, len eb);
		if(en > 0)
			errtxt = string eb[:en];
		efd = nil;
	}
	waitres := "";
	if(wfd != nil) {
		wb := array[256] of byte;
		wn := sys->read(wfd, wb, len wb);
		if(wn > 0)
			waitres = string wb[:wn];
		wfd = nil;
	}
	cfd = nil;

	# Read captured JPEG from host tmpfile via #U*
	hpath := "#U*" + tmpfile;
	jfd := sys->open(hpath, Sys->OREAD);
	if(jfd == nil) {
		if(errtxt != "")
			return (nil, "capture failed: " + errtxt);
		return (nil, sprint("open %s: %r", hpath));
	}
	(ok, dir) := sys->fstat(jfd);
	if(ok < 0 || dir.length <= big 0) {
		if(errtxt != "")
			return (nil, "capture empty: " + errtxt);
		return (nil, "empty capture");
	}
	sz := int dir.length;
	out := array[sz] of byte;
	got := 0;
	while(got < sz) {
		r := sys->read(jfd, out[got:], sz - got);
		if(r <= 0)
			break;
		got += r;
	}
	jfd = nil;
	if(got < 4 || out[0] != byte 16rff || out[1] != byte 16rd8) {
		if(errtxt != "")
			return (nil, "invalid jpeg: " + errtxt);
		return (nil, "invalid jpeg output");
	}
	lastsize = big got;
	return (out[:got], nil);
}

serveloop(tchan: chan of ref Tmsg, srv: ref Styxserver)
{
	for(;;) {
		gm := <-tchan;
		if(gm == nil)
			return;
		pick m := gm {
		Open =>
			(c, mode, d, err) := srv.canopen(m);
			if(err != nil) {
				srv.reply(ref Rmsg.Error(m.tag, err));
				break;
			}
			case int c.path {
			Qimage =>
				if((mode & 3) != Sys->OREAD) {
					srv.reply(ref Rmsg.Error(m.tag, Eperm));
					break;
				}
				(jpg, cerr) := capture_jpeg();
				if(cerr != nil) {
					srv.reply(ref Rmsg.Error(m.tag, cerr));
					break;
				}
				c.data = jpg;
				c.open(mode, d.qid);
				srv.reply(ref Rmsg.Open(m.tag, d.qid, srv.iounit()));
			* =>
				c.open(mode, d.qid);
				srv.reply(ref Rmsg.Open(m.tag, d.qid, srv.iounit()));
			}
		Read =>
			c := srv.getfid(m.fid);
			if(c == nil) {
				srv.reply(ref Rmsg.Error(m.tag, "bad fid"));
				break;
			}
			case int c.path {
			Qimage =>
				if(c.data == nil)
					srv.reply(styxservers->readbytes(m, array[0] of byte));
				else
					srv.reply(styxservers->readbytes(m, c.data));
			Qctl =>
				srv.reply(styxservers->readstr(m, ctltext()));
			* =>
				srv.default(m);
			}
		Write =>
			c := srv.getfid(m.fid);
			if(c == nil) {
				srv.reply(ref Rmsg.Error(m.tag, "bad fid"));
				break;
			}
			if(int c.path != Qctl) {
				srv.reply(ref Rmsg.Error(m.tag, Eperm));
				break;
			}
			err := apply_ctl(string m.data);
			if(err != nil)
				srv.reply(ref Rmsg.Error(m.tag, err));
			else
				srv.reply(ref Rmsg.Write(m.tag, len m.data));
		Clunk =>
			c := srv.getfid(m.fid);
			if(c != nil)
				c.data = nil;
			srv.default(m);
		* =>
			srv.default(m);
		}
	}
}
