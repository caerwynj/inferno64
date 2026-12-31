implement Regwatch;

#
# regwatch: Snapshot /mnt/registry/index against a state file; if any new
# services came online since the previous check, announce them via /n/tts
# to a registered speaker audio node (preferring speaker=max98357a, falling
# back to any resource=audio service with a speaker attribute) and print them.
#
# Usage: regwatch [-s statefile] [-n]
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "string.m";
	str: String;

Regwatch: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

Svc: adt {
	addr: string;
	sysname: string;
	resource: string;
	speaker: string;
	desc: string;
	raw: string;
};

parse_line(line: string): ref Svc
{
	toks := str->unquoted(line);
	if(toks == nil)
		return nil;
	s := ref Svc(hd toks, "", "", "", "", line);
	toks = tl toks;
	while(toks != nil && tl toks != nil){
		k := hd toks;
		v := hd tl toks;
		toks = tl tl toks;
		if(k == "sysname")
			s.sysname = v;
		else if(k == "resource")
			s.resource = v;
		else if(k == "speaker")
			s.speaker = v;
		else if(k == "description")
			s.desc = v;
	}
	return s;
}

read_registry(): list of ref Svc
{
	b := bufio->open("/mnt/registry/index", Bufio->OREAD);
	if(b == nil)
		return nil;
	out: list of ref Svc;
	while((line := b.gets('\n')) != nil){
		while(len line > 0 && (line[len line - 1] == '\n' || line[len line - 1] == '\r'))
			line = line[0:len line - 1];
		if(len line == 0)
			continue;
		s := parse_line(line);
		if(s != nil)
			out = s :: out;
	}
	b.close();
	rev: list of ref Svc;
	for(; out != nil; out = tl out)
		rev = hd out :: rev;
	return rev;
}

read_seen(path: string): (list of string, int)
{
	b := bufio->open(path, Bufio->OREAD);
	if(b == nil)
		return (nil, 0);
	out: list of string;
	while((line := b.gets('\n')) != nil){
		while(len line > 0 && (line[len line - 1] == '\n' || line[len line - 1] == '\r'))
			line = line[0:len line - 1];
		if(len line > 0)
			out = line :: out;
	}
	b.close();
	return (out, 1);
}

write_seen(path: string, svcs: list of ref Svc)
{
	b := bufio->create(path, Bufio->OWRITE, 8r644);
	if(b == nil)
		return;
	for(; svcs != nil; svcs = tl svcs)
		b.puts((hd svcs).addr + "\n");
	b.flush();
	b.close();
}

in_list(x: string, lst: list of string): int
{
	for(; lst != nil; lst = tl lst)
		if(hd lst == x)
			return 1;
	return 0;
}

pick_speaker(svcs: list of ref Svc): string
{
	fallback := "";
	for(; svcs != nil; svcs = tl svcs){
		s := hd svcs;
		if(s.resource == "audio" && len s.speaker > 0){
			if(s.speaker == "max98357a")
				return s.addr;
			if(len fallback == 0)
				fallback = s.addr;
		}
	}
	return fallback;
}

speak(msg: string, audaddr: string): int
{
	if(len audaddr == 0)
		return -1;
	sys->pctl(Sys->FORKNS, nil);
	(ok, conn) := sys->dial(audaddr, nil);
	if(ok < 0){
		sys->fprint(sys->fildes(2), "regwatch: dial %s failed: %r\n", audaddr);
		return -1;
	}
	if(sys->mount(conn.dfd, nil, "/n/audio", Sys->MREPL, nil) < 0){
		sys->fprint(sys->fildes(2), "regwatch: mount %s failed: %r\n", audaddr);
		return -1;
	}

	ctlfd := sys->open("/n/audio/audioctl", Sys->OWRITE);
	if(ctlfd != nil){
		sys->fprint(ctlfd, "rate 22050\n");
		sys->fprint(ctlfd, "chans 1\n");
		sys->fprint(ctlfd, "vol 80\n");
		ctlfd = nil;
	}

	cfd := sys->open("/n/tts/clone", Sys->OREAD);
	if(cfd == nil){
		sys->fprint(sys->fildes(2), "regwatch: open /n/tts/clone failed: %r\n");
		return -1;
	}
	idbuf := array[32] of byte;
	n := sys->read(cfd, idbuf, len idbuf);
	if(n <= 0)
		return -1;
	id := string idbuf[0:n];
	while(len id > 0 && (id[len id - 1] == '\n' || id[len id - 1] == '\r' || id[len id - 1] == ' '))
		id = id[0:len id - 1];

	tfd := sys->open("/n/tts/" + id + "/text", Sys->OWRITE);
	if(tfd == nil){
		sys->fprint(sys->fildes(2), "regwatch: open /n/tts/%s/text failed: %r\n", id);
		return -1;
	}
	mb := array of byte msg;
	sys->write(tfd, mb, len mb);
	tfd = nil;

	afd := sys->open("/n/tts/" + id + "/audio", Sys->OREAD);
	ofd := sys->open("/n/audio/audio", Sys->OWRITE);
	if(afd == nil || ofd == nil){
		sys->fprint(sys->fildes(2), "regwatch: open audio stream failed: %r\n");
		return -1;
	}
	buf := array[4096] of byte;
	for(;;){
		r := sys->read(afd, buf, len buf);
		if(r <= 0)
			break;
		if(sys->write(ofd, buf, r) != r)
			break;
	}
	return 0;
}

format_announcement(newsvcs: list of ref Svc): string
{
	msg := "";
	count := 0;
	for(l := newsvcs; l != nil; l = tl l){
		s := hd l;
		count++;
		if(count > 1)
			msg += " ";
		res := s.resource;
		if(len res == 0)
			res = "service";
		host := s.sysname;
		if(len host == 0)
			host = s.addr;
		msg += "New " + res + " service came online on " + host + ".";
	}
	return msg;
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	str = load String String->PATH;

	statepath := "/usr/inferno/regwatch.seen";
	initonly := 0;

	if(args != nil)
		args = tl args;
	while(args != nil){
		a := hd args;
		args = tl args;
		if(a == "-s" && args != nil){
			statepath = hd args;
			args = tl args;
		} else if(a == "-n") {
			initonly = 1;
		}
	}

	svcs := read_registry();
	(seen, existed) := read_seen(statepath);

	if(!existed || initonly){
		write_seen(statepath, svcs);
		sys->print("baseline recorded (%d services)\n", len svcs);
		return;
	}

	newsvcs: list of ref Svc;
	for(l := svcs; l != nil; l = tl l){
		s := hd l;
		if(!in_list(s.addr, seen))
			newsvcs = s :: newsvcs;
	}
	rev: list of ref Svc;
	for(; newsvcs != nil; newsvcs = tl newsvcs)
		rev = hd newsvcs :: rev;
	newsvcs = rev;

	write_seen(statepath, svcs);

	if(newsvcs == nil){
		sys->print("no new services\n");
		return;
	}

	msg := format_announcement(newsvcs);
	sys->print("%s\n", msg);

	aud := pick_speaker(svcs);
	if(len aud > 0){
		rc := speak(msg, aud);
		if(rc == 0)
			sys->print("announced via %s\n", aud);
	}
}
