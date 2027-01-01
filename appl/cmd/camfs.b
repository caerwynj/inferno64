implement Camfs;

include "sys.m";
	sys: Sys;
include "draw.m";
include "arg.m";
include "daytime.m";
	daytime: Daytime;
include "string.m";
	str: String;
include "styx.m";
	styx: Styx;
	Rmsg, Tmsg: import styx;
include "styxservers.m";
	styxservers: Styxservers;
	Ebadfid, Eperm, Ebadarg: import Styxservers;
	Styxserver, Navigator, Fid, readbytes, readstr: import styxservers;
	nametree: Nametree;
	Tree: import nametree;

Camfs: module {
	init: fn(nil: ref Draw->Context, argv: list of string);
};

Qroot, Qimage, Qctl: con iota;

Openres: adt {
	m: ref Tmsg.Open;
	c: ref Fid;
	mode: int;
	qid: Sys->Qid;
	data: array of byte;
	err: string;
};

camdev := "/dev/video0";
width := 1920;
height := 1080;
skip := 5;
imgname := "image.jpg";
owner := "inferno";
imagevers := 0;

camlock: chan of int;
tree: ref Tree;

badmodule(p: string)
{
	sys->fprint(sys->fildes(2), "camfs: cannot load %s: %r\n", p);
	raise "fail:bad module";
}

init(nil: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	arg := load Arg Arg->PATH;
	if(arg == nil)
		badmodule(Arg->PATH);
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
	arg->setusage("camfs [-D] [-d device] [-s WxH] [-k skip] [-n filename]");
	while((opt := arg->opt()) != 0) {
		case opt {
		'D' =>
			debug = 1;
		'd' =>
			d := arg->earg();
			if(!validdev(d))
				fail("invalid video device: " + d);
			camdev = d;
		's' =>
			(w, h, ok) := parsesize(arg->earg());
			if(!ok)
				fail("invalid size (expected WxH)");
			width = w;
			height = h;
		'k' =>
			(k, ok) := parseuint(arg->earg());
			if(!ok || k > 120)
				fail("invalid skip count (0..120)");
			skip = k;
		'n' =>
			n := arg->earg();
			if(n == "" || n == "." || n == ".." || str->in('/', n))
				fail("invalid filename: " + n);
			imgname = n;
		* =>
			arg->usage();
		}
	}
	if(arg->argv() != nil)
		arg->usage();
	arg = nil;

	owner = readuser();
	camlock = chan[1] of int;
	if(debug)
		styxservers->traceset(1);

	navop: chan of ref Styxservers->Navop;
	(tree, navop) = nametree->start();
	nav := Navigator.new(navop);

	now := daytime->now();
	tree.create(big Qroot, mkd(".", Sys->DMDIR|8r555, big Qroot, now));
	tree.create(big Qroot, mkd(imgname, 8r444, big Qimage, now));
	tree.create(big Qroot, mkd("ctl", 8r664, big Qctl, now));

	(tchan, srv) := Styxserver.new(sys->fildes(0), nav, big Qroot);
	donechan := chan of ref Openres;
	pending: list of int;

	for(;;) alt {
	gm := <-tchan =>
		if(gm == nil) {
			tree.quit();
			exit;
		}
		pick m := gm {
		Readerror =>
			tree.quit();
			exit;
		Open =>
			(c, mode, f, err) := srv.canopen(m);
			if(c == nil) {
				srv.error(m, err);
				break;
			}
			if(int c.path == Qimage) {
				pending = m.tag :: pending;
				spawn opencapture(m, c, mode, f.qid, camdev, width, height, skip, donechan);
			} else {
				c.open(mode, f.qid);
				srv.reply(ref Rmsg.Open(m.tag, f.qid, srv.iounit()));
			}
		Flush =>
			pending = removetag(pending, m.oldtag);
			srv.reply(ref Rmsg.Flush(m.tag));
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
			Qimage =>
				srv.reply(readbytes(m, c.data));
			Qctl =>
				srv.reply(readstr(m, ctlstatus()));
			* =>
				srv.error(m, Eperm);
			}
		Write =>
			(c, err) := srv.canwrite(m);
			if(c == nil) {
				srv.error(m, err);
				break;
			}
			if(int c.path != Qctl) {
				srv.error(m, Eperm);
				break;
			}
			cerr := handlectl(string m.data);
			if(cerr != nil)
				srv.error(m, cerr);
			else
				srv.reply(ref Rmsg.Write(m.tag, len m.data));
		Stat =>
			c := srv.getfid(m.fid);
			if(c == nil) {
				srv.error(m, Ebadfid);
				break;
			}
			if(int c.path == Qimage && c.isopen && c.data != nil) {
				d := mkd(imgname, 8r444, big Qimage, daytime->now());
				d.qid.vers = imagevers;
				d.length = big len c.data;
				srv.reply(ref Rmsg.Stat(m.tag, d));
			} else
				srv.stat(m);
		Clunk =>
			c := srv.clunk(m);
			if(c != nil)
				c.data = nil;
		* =>
			srv.default(gm);
		}

	res := <-donechan =>
		if(!hastag(pending, res.m.tag))
			continue;
		pending = removetag(pending, res.m.tag);
		if(res.err != nil) {
			srv.error(res.m, res.err);
			continue;
		}
		imagevers++;
		res.qid.vers = imagevers;
		res.c.data = res.data;
		res.c.open(res.mode, res.qid);
		now = daytime->now();
		d := mkd(imgname, 8r444, big Qimage, now);
		d.qid.vers = imagevers;
		d.length = big len res.data;
		tree.wstat(big Qimage, d);
		srv.reply(ref Rmsg.Open(res.m.tag, res.qid, srv.iounit()));
	}
}

opencapture(m: ref Tmsg.Open, c: ref Fid, mode: int, qid: Sys->Qid,
	dev: string, w, h, nskip: int, done: chan of ref Openres)
{
	(data, err) := capture(dev, w, h, nskip);
	done <-= ref Openres(m, c, mode, qid, data, err);
}

capture(dev: string, w, h, nskip: int): (array of byte, string)
{
	camlock <-= 1;
	(data, err) := capture1(dev, w, h, nskip);
	<-camlock;
	return (data, err);
}

capture1(dev: string, w, h, nskip: int): (array of byte, string)
{
	cfd := sys->open("#C/cmd/clone", Sys->ORDWR);
	if(cfd == nil)
		return (nil, sys->sprint("cannot open #C/cmd/clone: %r"));

	buf := array[32] of byte;
	n := sys->read(cfd, buf, len buf);
	if(n <= 0)
		return (nil, sys->sprint("cannot read #C/cmd/clone: %r"));
	dir := "#C/cmd/" + string buf[0:n];

	wfd := sys->open(dir + "/wait", Sys->OREAD);
	sys->fprint(cfd, "killonclose");

	args := "v4l2-ctl" :: "-d" :: dev
		:: sys->sprint("--set-fmt-video=width=%d,height=%d,pixelformat=MJPG", w, h)
		:: "--stream-mmap"
		:: sys->sprint("--stream-skip=%d", nskip)
		:: "--stream-count=1"
		:: "--stream-to=-" :: nil;

	if(sys->fprint(cfd, "exec %s", str->quoted(args)) < 0)
		return (nil, sys->sprint("camera exec failed: %r"));

	# close child's stdin immediately
	tocmd := sys->open(dir + "/data", Sys->OWRITE);
	tocmd = nil;

	fromcmd := sys->open(dir + "/data", Sys->OREAD);
	if(fromcmd == nil)
		return (nil, sys->sprint("cannot open cmd data: %r"));
	errcmd := sys->open(dir + "/stderr", Sys->OREAD);

	errch := chan of array of byte;
	if(errcmd != nil)
		spawn readallproc(errcmd, errch);

	raw := readall(fromcmd);
	fromcmd = nil;

	errbytes: array of byte;
	if(errcmd != nil) {
		errbytes = <-errch;
		errcmd = nil;
	}

	werr := "";
	if(wfd != nil) {
		status := array[512] of byte;
		wn := sys->read(wfd, status, len status);
		if(wn > 0) {
			flds := str->unquoted(string status[0:wn]);
			if(len flds >= 5 && hd tl tl tl tl flds != nil)
				werr = hd tl tl tl tl flds;
		}
		wfd = nil;
	}
	cfd = nil;

	if(werr != nil) {
		msg := "camera capture failed: " + werr;
		if(len errbytes > 0)
			msg += ": " + trim(string errbytes);
		return (nil, msg);
	}
	if(len raw < 4 || raw[0] != byte 16rFF || raw[1] != byte 16rD8)
		return (nil, "camera returned invalid JPEG data");

	return (fixjpeg(raw), nil);
}

readallproc(fd: ref Sys->FD, ch: chan of array of byte)
{
	ch <-= readall(fd);
}

readall(fd: ref Sys->FD): array of byte
{
	chunks: list of array of byte;
	total := 0;
	for(;;) {
		b := array[16384] of byte;
		n := sys->read(fd, b, len b);
		if(n <= 0)
			break;
		chunks = b[0:n] :: chunks;
		total += n;
	}
	if(total == 0)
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

# Ensure standard JFIF APP0 header (needed by wm/view and strict decoders)
# and trim trailing zero padding after JPEG EOI (FF D9).
fixjpeg(raw: array of byte): array of byte
{
	n := len raw;
	while(n > 2 && raw[n-1] == byte 0)
		n--;
	if(n < len raw)
		raw = raw[0:n];

	# Check if JFIF APP0 header is already present right after SOI (FF D8)
	if(len raw >= 11 &&
	   raw[2] == byte 16rFF && raw[3] == byte 16rE0 &&
	   raw[6] == byte 'J' && raw[7] == byte 'F' &&
	   raw[8] == byte 'I' && raw[9] == byte 'F' &&
	   raw[10] == byte 0)
		return raw;

	jfif := array[] of {
		byte 16rFF, byte 16rE0, byte 16r00, byte 16r10,
		byte 'J', byte 'F', byte 'I', byte 'F', byte 0,
		byte 1, byte 1, byte 0,
		byte 0, byte 1, byte 0, byte 1,
		byte 0, byte 0
	};
	out := array[len raw + len jfif] of byte;
	out[0] = raw[0];
	out[1] = raw[1];
	out[2:] = jfif;
	out[2 + len jfif:] = raw[2:];
	return out;
}

ctlstatus(): string
{
	return sys->sprint("device %s\nsize %dx%d\nskip %d\n", camdev, width, height, skip);
}

handlectl(s: string): string
{
	(n, flds) := sys->tokenize(s, " \t\r\n");
	if(n == 0)
		return nil;
	case hd flds {
	"size" =>
		if(n != 2)
			return Ebadarg;
		(w, h, ok) := parsesize(hd tl flds);
		if(!ok)
			return "invalid size (expected WxH)";
		width = w;
		height = h;
	"skip" =>
		if(n != 2)
			return Ebadarg;
		(k, ok) := parseuint(hd tl flds);
		if(!ok || k > 120)
			return "invalid skip count (0..120)";
		skip = k;
	"device" =>
		if(n != 2)
			return Ebadarg;
		d := hd tl flds;
		if(!validdev(d))
			return "invalid video device";
		camdev = d;
	* =>
		return "unknown ctl command";
	}
	return nil;
}

validdev(d: string): int
{
	if(len d < 10)
		return 0;
	if(!str->prefix("/dev/video", d) && !str->prefix("/dev/v4l/", d))
		return 0;
	for(i := 0; i < len d; i++) {
		c := d[i];
		if(c <= ' ' || c > '~')
			return 0;
		if(c == '.' && i+1 < len d && d[i+1] == '.')
			return 0;
	}
	return 1;
}

parsesize(s: string): (int, int, int)
{
	(ws, rest) := str->splitl(s, "xX");
	if(len rest < 2)
		return (0, 0, 0);
	(w, ok1) := parseuint(ws);
	(h, ok2) := parseuint(rest[1:]);
	if(!ok1 || !ok2 || w < 64 || h < 64 || w > 8192 || h > 8192)
		return (0, 0, 0);
	return (w, h, 1);
}

parseuint(s: string): (int, int)
{
	if(len s == 0)
		return (0, 0);
	v := 0;
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c < '0' || c > '9')
			return (0, 0);
		v = v*10 + (c - '0');
	}
	return (v, 1);
}

trim(s: string): string
{
	while(len s > 0 && (s[len s - 1] == '\n' || s[len s - 1] == '\r'))
		s = s[0:len s - 1];
	return s;
}

hastag(l: list of int, tag: int): int
{
	for(; l != nil; l = tl l)
		if(hd l == tag)
			return 1;
	return 0;
}

removetag(l: list of int, tag: int): list of int
{
	out: list of int;
	for(; l != nil; l = tl l)
		if(hd l != tag)
			out = hd l :: out;
	return out;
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
	sys->fprint(sys->fildes(2), "camfs: %s\n", msg);
	raise "fail:" + msg;
}
