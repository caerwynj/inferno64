implement Sttfs;

#
# sttfs: Styx/9P Speech-to-Text fileserver backed by whisper.cpp (whisper-stt).
#
# Usage:
#   sttfs [-D] [-w whisper-stt] [-r rate]          # serve Styx on fd 0 (for grid/regstyxlisten or mount -c)
#   sttfs [-D] [-w whisper-stt] [-r rate] -m /n/stt # self-mount at /n/stt
#
# Namespace:
#   /ctl            read: config info; write: "whisper <path>", "rate <hz>", "filter on|off"
#   /clone          open & read returns new session id ("1", "2", ...)
#   /audio          shorthand for session 0/audio
#   /text           shorthand for session 0/text
#   /<N>/ctl        read: session id; write: "reset", "clear", "rate <hz>", "filter on|off"
#   /<N>/audio      write: 16-bit mono s16le PCM (or complete WAV file auto-detected via "RIFF")
#   /<N>/text       read: transcribes buffered audio via whisper-stt and returns transcript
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

Sttfs: module {
	init:	fn(nil: ref Draw->Context, args: list of string);
};

Qroot, Qctl, Qclone, Qraudio, Qrtext,
Qsdir, Qsctl, Qsaudio, Qstext: con iota;

TYPEMASK:	con 16r0F;
SESSHIFT:	con 4;

Session: adt {
	id:	int;
	rate:	int;
	filter:	int;
	buf:	array of byte;
	nbuf:	int;
	text:	string;
	dirty:	int;
};

sessions: array of ref Session;
nsessions := 0;
whisperbin := "/home/caerwyn/.local/bin/whisper-stt";
defrate := 16000;
deffilter := 1;
user := "sttfs";
tmpseq := 0;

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
	sys->fprint(sys->fildes(2), "sttfs: cannot load %s: %r\n", p);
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
	arg->setusage("sttfs [-D] [-m mntpt] [-w whisper-stt] [-r rate]");
	while((o := arg->opt()) != 0)
		case o {
		'D' =>	styxservers->traceset(1);
		'm' =>	mntpt = arg->earg();
		'w' =>	whisperbin = arg->earg();
		'r' =>	defrate = int arg->earg();
		* =>	arg->usage();
		}
	if(arg->argv() != nil)
		arg->usage();

	if(defrate <= 0)
		defrate = 16000;

	u := readfile("/dev/user");
	if(u != nil)
		user = u;

	ensurecmd();

	sessions = array[16] of ref Session;
	# Session 0 backs /audio and /text one-shot shortcuts
	allocsession();

	navops := chan of ref Navop;
	spawn navigator(navops);

	if(mntpt != ""){
		fds := array[2] of ref Sys->FD;
		if(sys->pipe(fds) < 0){
			sys->fprint(sys->fildes(2), "sttfs: pipe: %r\n");
			raise "fail:pipe";
		}
		(tchan, srv) := Styxserver.new(fds[0], Navigator.new(navops), mkpath(Qroot, 0));
		fds[0] = nil;
		pidc := chan of int;
		spawn serveloop(tchan, srv, navops, pidc);
		<-pidc;
		if(sys->mount(fds[1], nil, mntpt, Sys->MREPL|Sys->MCREATE, nil) < 0){
			sys->fprint(sys->fildes(2), "sttfs: mount %s: %r\n", mntpt);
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
	s := ref Session(nsessions, defrate, deffilter, nil, 0, "", 0);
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
	Qraudio =>	return (dirgen(p, "audio", 8r666, big 0), nil);
	Qrtext =>	return (dirgen(p, "text", 8r444, big 0), nil);
	Qsdir =>
		if(getsess(sid) == nil)
			return (nil, Enotfound);
		return (dirgen(p, string sid, Sys->DMDIR|8r555, big 0), nil);
	Qsctl =>
		if(getsess(sid) == nil)
			return (nil, Enotfound);
		return (dirgen(p, "ctl", 8r666, big 0), nil);
	Qsaudio =>
		s := getsess(sid);
		if(s == nil)
			return (nil, Enotfound);
		return (dirgen(p, "audio", 8r666, big s.nbuf), nil);
	Qstext =>
		s := getsess(sid);
		if(s == nil)
			return (nil, Enotfound);
		return (dirgen(p, "text", 8r444, big len array of byte s.text), nil);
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
				"audio" =>	m.reply <-= statpath(mkpath(Qraudio, 0));
				"text" =>	m.reply <-= statpath(mkpath(Qrtext, 0));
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
				"audio" =>	m.reply <-= statpath(mkpath(Qsaudio, sid));
				"text" =>	m.reply <-= statpath(mkpath(Qstext, sid));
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
					2 =>	m.reply <-= statpath(mkpath(Qraudio, 0));
					3 =>	m.reply <-= statpath(mkpath(Qrtext, 0));
					* =>	m.reply <-= statpath(mkpath(Qsdir, i - nfixed));
					}
				}
				m.reply <-= (nil, nil);
			Qsdir =>
				sid := qsid(m.path);
				for(i := m.offset; i < 3 && i < m.offset + m.count; i++){
					case i {
					0 =>	m.reply <-= statpath(mkpath(Qsctl, sid));
					1 =>	m.reply <-= statpath(mkpath(Qsaudio, sid));
					2 =>	m.reply <-= statpath(mkpath(Qstext, sid));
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
			if((mode & Sys->OTRUNC) && (qt == Qraudio || qt == Qsaudio)){
				s := getsess(qsid(fid.path));
				if(s != nil){
					s.nbuf = 0;
					s.text = "";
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
				fstr := "off";
				if(deffilter)
					fstr = "on";
				info := sprint("whisper %s\nrate %d\nchans 1\nbits 16\nenc pcm\nfilter %s\nsessions %d\n",
					whisperbin, defrate, fstr, nsessions);
				srv.reply(styxservers->readstr(m, info));
			Qsctl =>
				s := getsess(sid);
				if(s == nil){
					srv.reply(ref Rmsg.Error(m.tag, Enotfound));
					continue;
				}
				srv.reply(styxservers->readstr(m, sprint("%d\n", s.id)));
			Qraudio or Qsaudio =>
				s := getsess(sid);
				if(s == nil){
					srv.reply(ref Rmsg.Error(m.tag, Enotfound));
					continue;
				}
				if(s.buf == nil || s.nbuf == 0)
					srv.reply(styxservers->readbytes(m, array[0] of byte));
				else
					srv.reply(styxservers->readbytes(m, s.buf[0:s.nbuf]));
			Qrtext or Qstext =>
				s := getsess(sid);
				if(s == nil){
					srv.reply(ref Rmsg.Error(m.tag, Enotfound));
					continue;
				}
				if(m.offset == big 0 && s.dirty){
					(txt, terr) := transcribe(s);
					if(terr != nil){
						srv.reply(ref Rmsg.Error(m.tag, terr));
						continue;
					}
					s.text = txt;
					s.dirty = 0;
				}
				srv.reply(styxservers->readstr(m, s.text));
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
			Qraudio or Qsaudio =>
				s := getsess(sid);
				if(s == nil){
					srv.reply(ref Rmsg.Error(m.tag, Enotfound));
					continue;
				}
				if(m.offset == big 0)
					s.nbuf = 0;
				appendbytes(s, m.data);
				s.text = "";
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

appendbytes(s: ref Session, d: array of byte)
{
	n := len d;
	if(n == 0)
		return;
	need := s.nbuf + n;
	if(s.buf == nil){
		cap := 65536;
		while(cap < need)
			cap *= 2;
		s.buf = array[cap] of byte;
	}else if(need > len s.buf){
		cap := len s.buf * 2;
		while(cap < need)
			cap *= 2;
		nb := array[cap] of byte;
		nb[0:] = s.buf[0:s.nbuf];
		s.buf = nb;
	}
	s.buf[s.nbuf:] = d;
	s.nbuf = need;
}

applyctl(s: ref Session, cmd: string): string
{
	(nil, lines) := sys->tokenize(cmd, "\r\n");
	for(; lines != nil; lines = tl lines){
		toks := str->unquoted(hd lines);
		if(toks == nil)
			continue;
		case hd toks {
		"whisper" =>
			if(tl toks == nil)
				return Ebadarg;
			whisperbin = hd tl toks;
		"rate" =>
			if(tl toks == nil)
				return Ebadarg;
			r := int hd tl toks;
			if(r < 8000 || r > 48000)
				return Ebadarg;
			if(s != nil)
				s.rate = r;
			else{
				defrate = r;
				if(sessions[0] != nil)
					sessions[0].rate = r;
			}
		"filter" =>
			if(tl toks == nil)
				return Ebadarg;
			v := hd tl toks;
			on := (v == "on" || v == "1" || v == "true");
			if(s != nil)
				s.filter = on;
			else{
				deffilter = on;
				if(sessions[0] != nil)
					sessions[0].filter = on;
			}
		"reset" or "clear" =>
			if(s != nil){
				s.nbuf = 0;
				s.text = "";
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

putle16(b: array of byte, off, v: int)
{
	b[off] = byte (v & 16rFF);
	b[off+1] = byte ((v >> 8) & 16rFF);
}

putle32(b: array of byte, off, v: int)
{
	b[off] = byte (v & 16rFF);
	b[off+1] = byte ((v >> 8) & 16rFF);
	b[off+2] = byte ((v >> 16) & 16rFF);
	b[off+3] = byte ((v >> 24) & 16rFF);
}

iswav(b: array of byte, n: int): int
{
	return n >= 12 &&
		b[0] == byte 'R' && b[1] == byte 'I' && b[2] == byte 'F' && b[3] == byte 'F' &&
		b[8] == byte 'W' && b[9] == byte 'A' && b[10] == byte 'V' && b[11] == byte 'E';
}

writewav(hostpath: string, data: array of byte, ndata, rate: int): string
{
	# Write via #U* so whisper-stt on host Linux sees the exact file path
	fd := sys->create("#U*" + hostpath, Sys->OWRITE, 8r644);
	if(fd == nil)
		return sprint("create %s: %r", hostpath);

	if(iswav(data, ndata)){
		if(writeall(fd, data, ndata) < 0)
			return sprint("write wav: %r");
		return nil;
	}

	# Align to 16-bit sample boundary and remove residual DC offset
	nbytes := ndata & ~1;
	nsamp := nbytes / 2;
	pcm := array[nbytes] of byte;
	if(nsamp > 0){
		sum := big 0;
		for(i := 0; i < nsamp; i++){
			v := int data[i*2] | (int data[i*2+1] << 8);
			if(v >= 32768)
				v -= 65536;
			sum += big v;
		}
		mean := int (sum / big nsamp);
		for(i = 0; i < nsamp; i++){
			v := int data[i*2] | (int data[i*2+1] << 8);
			if(v >= 32768)
				v -= 65536;
			v -= mean;
			if(v > 32767)
				v = 32767;
			else if(v < -32768)
				v = -32768;
			pcm[i*2] = byte (v & 16rFF);
			pcm[i*2+1] = byte ((v >> 8) & 16rFF);
		}
	}

	hdr := array[44] of byte;
	hdr[0:] = array of byte "RIFF";
	putle32(hdr, 4, 36 + nbytes);
	hdr[8:] = array of byte "WAVE";
	hdr[12:] = array of byte "fmt ";
	putle32(hdr, 16, 16);		# PCM fmt chunk size
	putle16(hdr, 20, 1);		# PCM format
	putle16(hdr, 22, 1);		# mono
	putle32(hdr, 24, rate);		# sample rate
	putle32(hdr, 28, rate * 2);	# byte rate
	putle16(hdr, 32, 2);		# block align
	putle16(hdr, 34, 16);		# bits per sample
	hdr[36:] = array of byte "data";
	putle32(hdr, 40, nbytes);

	if(writeall(fd, hdr, 44) < 0 || writeall(fd, pcm, nbytes) < 0)
		return sprint("write pcm wav: %r");
	return nil;
}

writeall(fd: ref Sys->FD, b: array of byte, n: int): int
{
	off := 0;
	while(off < n){
		chunk := n - off;
		if(chunk > 16384)
			chunk = 16384;
		nw := sys->write(fd, b[off:off+chunk], chunk);
		if(nw <= 0)
			return -1;
		off += nw;
	}
	return 0;
}

transcribe(s: ref Session): (string, string)
{
	if(s.buf == nil || s.nbuf < 320)
		return ("", nil);

	tmpseq++;
	pid := sys->pctl(0, nil);
	wavpath := sprint("/tmp/sttfs_%d_%d.wav", pid, tmpseq);
	filtpath := sprint("/tmp/sttfs_%d_%d_f.wav", pid, tmpseq);

	werr := writewav(wavpath, s.buf, s.nbuf, s.rate);
	if(werr != nil)
		return (nil, werr);

	target := wavpath;
	if(s.filter){
		fargs := "/usr/bin/ffmpeg" :: "-y" :: "-loglevel" :: "error" ::
			"-i" :: wavpath ::
			"-af" :: "highpass=f=120,lowpass=f=5000,dynaudnorm=f=150:g=11" ::
			"-ar" :: "16000" :: "-ac" :: "1" :: filtpath :: nil;
		(nil, ferr) := runhostcmd(fargs);
		if(ferr == nil && sys->stat("#U*" + filtpath).t0 >= 0)
			target = filtpath;
	}

	(out, rerr) := runhostcmd(whisperbin :: target :: nil);
	sys->remove("#U*" + wavpath);
	sys->remove("#U*" + filtpath);
	if(rerr != nil)
		return (nil, rerr);
	t := trimstr(out);
	if(t != "")
		t += "\n";
	return (t, nil);
}

runhostcmd(args: list of string): (string, string)
{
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
	if(sys->fprint(cfd, "exec %s", str->quoted(args)) < 0)
		return (nil, sprint("exec: %r"));

	tocmd := sys->open(dir + "/data", Sys->OWRITE);
	tocmd = nil;
	fromcmd := sys->open(dir + "/data", Sys->OREAD);
	errcmd := sys->open(dir + "/stderr", Sys->OREAD);
	if(fromcmd == nil)
		return (nil, "open cmd data failed");
	if(errcmd != nil)
		spawn drain(errcmd);

	out := "";
	buf := array[2048] of byte;
	for(;;){
		nr := sys->read(fromcmd, buf, len buf);
		if(nr <= 0)
			break;
		out += string buf[0:nr];
	}
	return (out, nil);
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
