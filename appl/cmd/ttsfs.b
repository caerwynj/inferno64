implement Ttsfs;

#
# ttsfs: Styx/9P Text-to-Speech fileserver backed by Piper (--output-raw).
#
# Usage:
#   ttsfs [-D] [-p piper] [-M model]              # serve Styx on fd 0 (for grid/regstyxlisten or mount -c)
#   ttsfs [-D] [-p piper] [-M model] -m /n/tts    # self-mount at /n/tts
#
# Namespace:
#   /ctl            read: config info; write: "model <path>", "piper <path>"
#   /clone          open & read returns new session id ("1", "2", ...)
#   /text           shorthand for session 0/text
#   /audio          shorthand for session 0/audio
#   /<N>/ctl        read: session status; write: "model <path>", "reset"
#   /<N>/text       write: text to synthesize (offset 0 starts fresh)
#   /<N>/audio      read: synthesizes text via Piper (22050 Hz 16-bit mono s16le PCM)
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
include "arg.m";
include "string.m";
	str: String;

Ttsfs: module {
	init:	fn(nil: ref Draw->Context, args: list of string);
};

Qroot, Qctl, Qclone, Qrtext, Qraudio,
Qsdir, Qsctl, Qstext, Qsaudio: con iota;

TYPEMASK:	con 16r0F;
SESSHIFT:	con 4;

Session: adt {
	id:	int;
	model:	string;
	text:	string;
	pcm:	array of byte;
	dirty:	int;
	err:	string;
};

sessions: array of ref Session;
nsessions := 0;
piperbin := "/home/caerwyn/.local/bin/piper";
defmodel := "";
user := "ttsfs";

mkpath(qtype, sid: int): big
{
	return (big sid << SESSHIFT) | big (qtype & TYPEMASK);
}

qtype(p: big): int
{
	return int (p & big TYPEMASK);
}

qsid(p: big): int
{
	return int (p >> SESSHIFT);
}

nomod(p: string)
{
	sys->fprint(sys->fildes(2), "ttsfs: cannot load %s: %r\n", p);
	raise "fail:load";
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	sys->pctl(Sys->NEWPGRP, nil);

	styx = load Styx Styx->PATH;
	if(styx == nil) nomod(Styx->PATH);
	styxservers = load Styxservers Styxservers->PATH;
	if(styxservers == nil) nomod(Styxservers->PATH);
	str = load String String->PATH;
	if(str == nil) nomod(String->PATH);
	arg := load Arg Arg->PATH;
	if(arg == nil) nomod(Arg->PATH);

	styx->init();
	styxservers->init(styx);

	mntpt := "";
	arg->init(args);
	arg->setusage("ttsfs [-D] [-m mntpt] [-p piper] [-M model]");
	while((o := arg->opt()) != 0)
		case o {
		'D' =>	styxservers->traceset(1);
		'm' =>	mntpt = arg->earg();
		'p' =>	piperbin = arg->earg();
		'M' =>	defmodel = arg->earg();
		* =>	arg->usage();
		}
	if(arg->argv() != nil)
		arg->usage();

	u := readfile("/dev/user");
	if(u != nil)
		user = u;

	ensurecmd();

	sessions = array[16] of ref Session;
	# Session 0 backs /text and /audio one-shot shortcuts
	allocsession();

	navops := chan of ref Navop;
	spawn navigator(navops);

	if(mntpt != ""){
		fds := array[2] of ref Sys->FD;
		if(sys->pipe(fds) < 0){
			sys->fprint(sys->fildes(2), "ttsfs: pipe: %r\n");
			raise "fail:pipe";
		}
		(tchan, srv) := Styxserver.new(fds[0], Navigator.new(navops), mkpath(Qroot, 0));
		fds[0] = nil;
		pidc := chan of int;
		spawn serveloop(tchan, srv, navops, pidc);
		<-pidc;
		if(sys->mount(fds[1], nil, mntpt, Sys->MREPL|Sys->MCREATE, nil) < 0){
			sys->fprint(sys->fildes(2), "ttsfs: mount %s: %r\n", mntpt);
			raise "fail:mount";
		}
	}else{
		(tchan, srv) := Styxserver.new(sys->fildes(0), Navigator.new(navops), mkpath(Qroot, 0));
		serveloop(tchan, srv, navops, nil);
	}
}

allocsession(): ref Session
{
	if(nsessions >= len sessions){
		na := array[len sessions * 2] of ref Session;
		na[0:] = sessions;
		sessions = na;
	}
	s := ref Session(nsessions, "", "", nil, 0, nil);
	sessions[nsessions] = s;
	nsessions++;
	return s;
}

getsess(sid: int): ref Session
{
	if(sid < 0 || sid >= nsessions)
		return nil;
	return sessions[sid];
}

dirgen(q: big, name: string, perm: int, length: big): ref Sys->Dir
{
	d := ref sys->zerodir;
	d.name = name;
	d.uid = user;
	d.gid = user;
	d.qid.path = q;
	if(perm & Sys->DMDIR)
		d.qid.qtype = Sys->QTDIR;
	else
		d.qid.qtype = Sys->QTFILE;
	d.mode = perm;
	d.length = length;
	return d;
}

statpath(p: big): (ref Sys->Dir, string)
{
	qt := qtype(p);
	sid := qsid(p);
	case qt {
	Qroot =>	return (dirgen(p, "/", Sys->DMDIR|8r555, big 0), nil);
	Qctl =>		return (dirgen(p, "ctl", 8r666, big 0), nil);
	Qclone =>	return (dirgen(p, "clone", 8r444, big 0), nil);
	Qrtext =>	return (dirgen(p, "text", 8r666, big 0), nil);
	Qraudio =>	return (dirgen(p, "audio", 8r444, big 0), nil);
	Qsdir =>
		if(getsess(sid) == nil)
			return (nil, Enotfound);
		return (dirgen(p, string sid, Sys->DMDIR|8r555, big 0), nil);
	Qsctl =>
		if(getsess(sid) == nil)
			return (nil, Enotfound);
		return (dirgen(p, "ctl", 8r666, big 0), nil);
	Qstext =>
		if(getsess(sid) == nil)
			return (nil, Enotfound);
		return (dirgen(p, "text", 8r666, big 0), nil);
	Qsaudio =>
		s := getsess(sid);
		if(s == nil)
			return (nil, Enotfound);
		n := 0;
		if(s.pcm != nil)
			n = len s.pcm;
		return (dirgen(p, "audio", 8r444, big n), nil);
	}
	return (nil, Enotfound);
}

navigator(navops: chan of ref Navop)
{
	for(;;){
		op := <-navops;
		if(op == nil)
			return;
		pick m := op {
		Stat =>
			m.reply <-= statpath(m.path);
		Walk =>
			if(m.name == ".."){
				qt := qtype(m.path);
				if(qt == Qroot || qt == Qsdir)
					m.reply <-= statpath(mkpath(Qroot, 0));
				else
					m.reply <-= statpath(mkpath(Qsdir, qsid(m.path)));
				continue;
			}
			case qtype(m.path) {
			Qroot =>
				case m.name {
				"ctl" =>	m.reply <-= statpath(mkpath(Qctl, 0));
				"clone" =>	m.reply <-= statpath(mkpath(Qclone, 0));
				"text" =>	m.reply <-= statpath(mkpath(Qrtext, 0));
				"audio" =>	m.reply <-= statpath(mkpath(Qraudio, 0));
				* =>
					if(isdigits(m.name)){
						sid := int m.name;
						if(getsess(sid) != nil){
							m.reply <-= statpath(mkpath(Qsdir, sid));
							continue;
						}
					}
					m.reply <-= (nil, Enotfound);
				}
			Qsdir =>
				sid := qsid(m.path);
				case m.name {
				"ctl" =>	m.reply <-= statpath(mkpath(Qsctl, sid));
				"text" =>	m.reply <-= statpath(mkpath(Qstext, sid));
				"audio" =>	m.reply <-= statpath(mkpath(Qsaudio, sid));
				* =>		m.reply <-= (nil, Enotfound);
				}
			* =>
				m.reply <-= (nil, Enotfound);
			}
		Readdir =>
			case qtype(m.path) {
			Qroot =>
				nfixed := 4;
				total := nfixed + nsessions;
				for(i := m.offset; i < total && i < m.offset + m.count; i++){
					case i {
					0 =>	m.reply <-= statpath(mkpath(Qctl, 0));
					1 =>	m.reply <-= statpath(mkpath(Qclone, 0));
					2 =>	m.reply <-= statpath(mkpath(Qrtext, 0));
					3 =>	m.reply <-= statpath(mkpath(Qraudio, 0));
					* =>	m.reply <-= statpath(mkpath(Qsdir, i - nfixed));
					}
				}
				m.reply <-= (nil, nil);
			Qsdir =>
				sid := qsid(m.path);
				for(i := m.offset; i < 3 && i < m.offset + m.count; i++){
					case i {
					0 =>	m.reply <-= statpath(mkpath(Qsctl, sid));
					1 =>	m.reply <-= statpath(mkpath(Qstext, sid));
					2 =>	m.reply <-= statpath(mkpath(Qsaudio, sid));
					}
				}
				m.reply <-= (nil, nil);
			* =>
				m.reply <-= (nil, nil);
			}
		}
	}
}

serveloop(tchan: chan of ref Tmsg, srv: ref Styxserver, navops: chan of ref Navop, pidc: chan of int)
{
	if(pidc != nil)
		pidc <-= sys->pctl(0, nil);
	for(;;){
		gm := <-tchan;
		if(gm == nil)
			break;
		pick m := gm {
		Open =>
			(fid, mode, d, err) := srv.canopen(m);
			if(err != nil){
				srv.reply(ref Rmsg.Error(m.tag, err));
				continue;
			}
			qt := qtype(fid.path);
			if(qt == Qclone){
				s := allocsession();
				np := mkpath(Qsctl, s.id);
				fid.open(mode, (np, 0, Sys->QTFILE));
				srv.reply(ref Rmsg.Open(m.tag, (np, 0, Sys->QTFILE), 0));
				continue;
			}
			if((mode & Sys->OTRUNC) && (qt == Qrtext || qt == Qstext)){
				s := getsess(qsid(fid.path));
				if(s != nil){
					s.text = "";
					s.pcm = nil;
					s.dirty = 1;
				}
			}
			fid.open(mode, d.qid);
			srv.reply(ref Rmsg.Open(m.tag, d.qid, 0));

		Read =>
			(fid, err) := srv.canread(m);
			if(err != nil){
				srv.reply(ref Rmsg.Error(m.tag, err));
				continue;
			}
			if(fid.qtype & Sys->QTDIR){
				srv.read(m);
				continue;
			}
			qt := qtype(fid.path);
			sid := qsid(fid.path);
			case qt {
			Qctl =>
				mod := defmodel;
				if(mod == "")
					mod = "default";
				info := sprint("piper %s\nmodel %s\nrate 22050\nchans 1\nbits 16\nenc pcm\nsessions %d\n",
					piperbin, mod, nsessions);
				srv.reply(styxservers->readstr(m, info));
			Qsctl =>
				s := getsess(sid);
				if(s == nil){
					srv.reply(ref Rmsg.Error(m.tag, Enotfound));
					continue;
				}
				srv.reply(styxservers->readstr(m, sprint("%d\n", s.id)));
			Qrtext or Qstext =>
				s := getsess(sid);
				if(s == nil){
					srv.reply(ref Rmsg.Error(m.tag, Enotfound));
					continue;
				}
				srv.reply(styxservers->readstr(m, s.text));
			Qraudio or Qsaudio =>
				s := getsess(sid);
				if(s == nil){
					srv.reply(ref Rmsg.Error(m.tag, Enotfound));
					continue;
				}
				if(m.offset == big 0 && (s.dirty || s.pcm == nil)){
					(pcm, serr) := synthpiper(s.text, s.model);
					if(serr != nil){
						s.err = serr;
						srv.reply(ref Rmsg.Error(m.tag, serr));
						continue;
					}
					s.pcm = pcm;
					s.dirty = 0;
					s.err = nil;
				}
				srv.reply(styxservers->readbytes(m, s.pcm));
			* =>
				srv.reply(ref Rmsg.Error(m.tag, Eperm));
			}

		Write =>
			(fid, err) := srv.canwrite(m);
			if(err != nil){
				srv.reply(ref Rmsg.Error(m.tag, err));
				continue;
			}
			qt := qtype(fid.path);
			sid := qsid(fid.path);
			case qt {
			Qctl =>
				cerr := applyctl(nil, string m.data);
				if(cerr != nil)
					srv.reply(ref Rmsg.Error(m.tag, cerr));
				else
					srv.reply(ref Rmsg.Write(m.tag, len m.data));
			Qsctl =>
				s := getsess(sid);
				if(s == nil){
					srv.reply(ref Rmsg.Error(m.tag, Enotfound));
					continue;
				}
				cerr := applyctl(s, string m.data);
				if(cerr != nil)
					srv.reply(ref Rmsg.Error(m.tag, cerr));
				else
					srv.reply(ref Rmsg.Write(m.tag, len m.data));
			Qrtext or Qstext =>
				s := getsess(sid);
				if(s == nil){
					srv.reply(ref Rmsg.Error(m.tag, Enotfound));
					continue;
				}
				chunk := string m.data;
				if(m.offset == big 0)
					s.text = chunk;
				else
					s.text += chunk;
				s.pcm = nil;
				s.dirty = 1;
				srv.reply(ref Rmsg.Write(m.tag, len m.data));
			* =>
				srv.reply(ref Rmsg.Error(m.tag, Eperm));
			}

		* =>
			srv.default(gm);
		}
	}
	navops <-= nil;
	killgrp();
}

killgrp()
{
	fd := sys->open(sprint("/prog/%d/ctl", sys->pctl(0, nil)), Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "killgrp");
}

applyctl(s: ref Session, cmd: string): string
{
	(nil, lines) := sys->tokenize(cmd, "\r\n");
	for(; lines != nil; lines = tl lines){
		toks := str->unquoted(hd lines);
		if(toks == nil)
			continue;
		case hd toks {
		"model" =>
			if(tl toks == nil)
				return Ebadarg;
			v := hd tl toks;
			if(v == "default")
				v = "";
			if(s != nil){
				s.model = v;
				s.pcm = nil;
				s.dirty = 1;
			}else{
				defmodel = v;
				if(sessions[0] != nil){
					sessions[0].model = v;
					sessions[0].pcm = nil;
					sessions[0].dirty = 1;
				}
			}
		"piper" =>
			if(tl toks == nil)
				return Ebadarg;
			piperbin = hd tl toks;
		"reset" or "clear" =>
			if(s != nil){
				s.text = "";
				s.pcm = nil;
				s.dirty = 0;
			}
		* =>
			return "unknown ctl command: " + hd toks;
		}
	}
	return nil;
}

ensurecmd()
{
	if(sys->stat("/cmd/clone").t0 < 0)
		sys->bind("#C", "/", Sys->MBEFORE);
}

synthpiper(text, smodel: string): (array of byte, string)
{
	t := trimstr(text);
	if(t == nil || t == "")
		return (array[0] of byte, nil);

	ensurecmd();
	cfd := sys->open("/cmd/clone", Sys->ORDWR);
	if(cfd == nil)
		return (nil, sprint("open /cmd/clone: %r"));
	idbuf := array[32] of byte;
	n := sys->read(cfd, idbuf, len idbuf);
	if(n <= 0)
		return (nil, "read /cmd/clone failed");
	dir := "/cmd/" + trimstr(string idbuf[0:n]);

	sys->fprint(cfd, "killonclose");
	mod := smodel;
	if(mod == "")
		mod = defmodel;
	args: list of string;
	if(mod != "")
		args = piperbin :: "--model" :: mod :: "--output-raw" :: nil;
	else
		args = piperbin :: "--output-raw" :: nil;
	if(sys->fprint(cfd, "exec %s", str->quoted(args)) < 0)
		return (nil, sprint("exec piper: %r"));

	tocmd := sys->open(dir + "/data", Sys->OWRITE);
	fromcmd := sys->open(dir + "/data", Sys->OREAD);
	errcmd := sys->open(dir + "/stderr", Sys->OREAD);
	if(tocmd == nil || fromcmd == nil)
		return (nil, "open piper data failed");
	if(errcmd != nil)
		spawn drain(errcmd);

	tb := array of byte (t + "\n");
	sys->write(tocmd, tb, len tb);
	tocmd = nil;

	# Accumulate PCM in a growable byte buffer
	cap := 65536;
	out := array[cap] of byte;
	total := 0;
	buf := array[8192] of byte;
	for(;;){
		nr := sys->read(fromcmd, buf, len buf);
		if(nr <= 0)
			break;
		if(total + nr > cap){
			while(total + nr > cap)
				cap *= 2;
			nb := array[cap] of byte;
			nb[0:] = out[0:total];
			out = nb;
		}
		out[total:] = buf[0:nr];
		total += nr;
	}
	return (out[0:total], nil);
}

drain(fd: ref Sys->FD)
{
	buf := array[512] of byte;
	while(sys->read(fd, buf, len buf) > 0)
		;
}

isdigits(s: string): int
{
	if(s == nil || len s == 0)
		return 0;
	for(i := 0; i < len s; i++)
		if(s[i] < '0' || s[i] > '9')
			return 0;
	return 1;
}

trimstr(s: string): string
{
	if(s == nil)
		return nil;
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r'))
		i++;
	j := len s;
	while(j > i && (s[j-1] == ' ' || s[j-1] == '\t' || s[j-1] == '\n' || s[j-1] == '\r'))
		j--;
	return s[i:j];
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
	return trimstr(string buf[0:n]);
}
