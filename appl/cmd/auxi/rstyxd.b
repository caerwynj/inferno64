implement Rstyxd;

include "sys.m";
include "draw.m";
include "sh.m";
include "string.m";

sys: Sys;
str: String;
stderr: ref Sys->FD;

TAGDIR: con "/n/rdbg";	# unused mountpoint (avoid /n/local used by /lib/sh/profile)

Rstyxd: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

#
# Run under `listen -A` (no authentication/encryption) or normal `listen`.
# If invoked with command arguments (e.g. `auxi/rstyxd sh -i`), runs that
# command directly after mounting fd 0; if invoked with no arguments, reads
# the standard rstyxd length-prefixed command line from fd 0 first.
# When the command exits (normally or on connection EOF), terminates every
# Limbo prog forked during the session (including NEWPGRP/FORKNS children).
#
init(nil: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	str = load String String->PATH;
	if(str == nil)
		badmod(String->PATH);

	fd := sys->fildes(0);
	stderr = sys->fildes(2);
	netdir := fd0netdir();
	sys->pctl(Sys->FORKFD, fd.fd :: stderr.fd :: nil);

	if(argv != nil)
		argv = tl argv;

	args: list of string;
	if(argv != nil){
		args = argv;
	}else{
		args = readargs(fd);
		if(args == nil)
			err(sys->sprint("error reading arguments: %r"));
	}

	cmd := hd args;
	s := "";
	for(a := args; a != nil; a = tl a)
		s += hd a + " ";
	sys->fprint(stderr, "rstyxd: cmd: %s(%s)\n", s, netdir);
	s = nil;

	mod := loadcmd(cmd);
	if(mod == nil)
		badmod(cmd);

	# Supervisor runs in its own namespace holding the /n/client mount,
	# WITHOUT the TAGDIR session tag so killsession never kills us.
	sys->pctl(Sys->FORKNS | Sys->FORKENV | Sys->NEWPGRP, nil);

	if(sys->mount(fd, nil, "/n/client", Sys->MREPL, "") < 0)
		err(sys->sprint("cannot mount connection on /n/client: %r"));
	fd = nil;

	devdir := "/n/client/dev";
	if(!exists(devdir))
		devdir = "/n/client";

	peername := trim(readall(devdir + "/sysname"));
	if(peername == nil)
		peername = "pico";
	peerip := trim(readall(netdir + "/remote"));
	hasaudio := exists(devdir + "/audio");
	hasdraw := exists(devdir + "/draw/new") || exists(devdir + "/draw");

	exppgrp := 0;
	expaddr := "none";
	if(hasaudio){
		expch := chan of int;
		spawn exportsvc("/n/client", "tcp!*!17012", peername, netdir, expch);
		exppgrp = <-expch;
		if(exppgrp > 0)
			expaddr = "tcp!*!17012";
	}

	peerfile := writepeerfile(netdir, peername, peerip, hasaudio, hasdraw, expaddr);

	spidch := chan of int;
	done := chan[1] of int;
	spawn runcmd(mod, args, netdir, devdir, spidch, done);
	sesspgrp := <-spidch;

	<-done;

	if(peerfile != nil)
		sys->remove(peerfile);
	if(exppgrp > 0)
		killpgrp(exppgrp);
	killsession(netdir, sesspgrp);
	sys->fprint(stderr, "rstyxd: session ended (%s)\n", netdir);
}

exportsvc(expdir, addr, peername, netdir: string, pidch: chan of int)
{
	sys->pctl(Sys->FORKNS | Sys->FORKFD | Sys->NEWPGRP, nil);
	mypgrp := sys->pctl(0, nil);

	# Evict any stale audio exporter left behind by a hard-reset Pico W
	oldp := int trim(readall("/tmp/hal.pgrp"));
	if(oldp > 0 && oldp != mypgrp){
		killpgrp(oldp);
		sys->sleep(150);
	}

	(ok, ac) := sys->announce(addr);
	if(ok < 0){
		sys->fprint(stderr, "rstyxd: announce %s failed: %r\n", addr);
		pidch <-= 0;
		return;
	}
	pfd := sys->create("/tmp/hal.pgrp", Sys->OWRITE, 8r644);
	if(pfd != nil){
		sys->fprint(pfd, "%d\n", mypgrp);
		pfd = nil;
	}
	if(netdir != nil)
		sys->bind(netdir, TAGDIR, Sys->MAFTER);

	regfd := sys->open("/mnt/registry/new", Sys->ORDWR);
	if(regfd != nil)
		sys->fprint(regfd, "tcp!127.0.0.1!17012 resource audio sysname %q", peername);

	sys->fprint(stderr, "rstyxd: exporting %s (%s) on %s\n", peername, expdir, addr);
	pidch <-= mypgrp;

	for(;;){
		(lok, lc) := sys->listen(ac);
		if(lok < 0)
			break;
		dfd := sys->open(lc.dir + "/data", Sys->ORDWR);
		if(dfd != nil)
			sys->export(dfd, expdir, Sys->EXPASYNC);
	}
	regfd = nil;
}

writepeerfile(netdir, peername, peerip: string, hasaudio, hasdraw: int, expaddr: string): string
{
	id := "unknown";
	if(netdir != nil){
		(nil, flds) := sys->tokenize(netdir, "/");
		for(; flds != nil; flds = tl flds)
			id = hd flds;
	}
	path := sys->sprint("/tmp/peer.%s.%s", peername, id);
	fd := sys->create(path, Sys->OWRITE, 8r644);
	if(fd == nil)
		return nil;
	sys->fprint(fd, "sysname %s\nremote %s\naudio %d\ndraw %d\nexport %s\n",
		peername, peerip, hasaudio, hasdraw, expaddr);
	return path;
}

trim(s: string): string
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

loadcmd(cmd: string): Command
{
	file: string;
	if(cmd == "sh")
		file = "/dis/sh.dis";
	else if(len cmd > 4 && cmd[len cmd - 4:] == ".dis")
		file = cmd;
	else
		file = cmd + ".dis";

	mod := load Command file;
	if(mod == nil && (len file == 0 || file[0] != '/'))
		mod = load Command "/dis/" + file;
	return mod;
}

runcmd(mod: Command, args: list of string, netdir, devdir: string,
	spidch: chan of int, done: chan of int)
{
	sys->pctl(Sys->FORKNS | Sys->FORKFD | Sys->FORKENV | Sys->NEWPGRP, nil);
	spidch <-= sys->pctl(0, nil);

	if(netdir != nil)
		sys->bind(netdir, TAGDIR, Sys->MAFTER);

	if(sys->bind(devdir, "/dev", Sys->MBEFORE) < 0){
		sys->fprint(stderr, "rstyxd: cannot bind %s to /dev: %r\n", devdir);
		done <-= 1;
		return;
	}
	if(!exists("/dev/cursor"))
		sys->bind("/dev/null", "/dev/cursor", Sys->MREPL);

	cfd := sys->open("/dev/cons", Sys->OREAD);
	if(cfd == nil)
		cfd = sys->open("/dev/null", Sys->OREAD);
	if(cfd != nil)
		sys->dup(cfd.fd, 0);

	cfd = sys->open("/dev/cons", Sys->OWRITE);
	if(cfd == nil)
		cfd = sys->open("/dev/null", Sys->OWRITE);
	if(cfd != nil){
		sys->dup(cfd.fd, 1);
		sys->dup(cfd.fd, 2);
	}
	cfd = nil;

	{
		mod->init(nil, args);
	} exception {
	* =>
		;
	}
	done <-= 0;
}

#
# Extract connection directory (e.g. "/net/tcp/1") from fd 0 in /prog/<pid>/fd.
#
fd0netdir(): string
{
	pid := sys->pctl(0, nil);
	s := readall(sys->sprint("/prog/%d/fd", pid));
	if(s == nil)
		return nil;
	(nil, lines) := sys->tokenize(s, "\n");
	if(lines != nil)
		lines = tl lines;	# skip cwd line
	for(; lines != nil; lines = tl lines){
		(nil, flds) := sys->tokenize(hd lines, " \t");
		if(flds == nil || hd flds != "0")
			continue;
		last := "";
		for(; flds != nil; flds = tl flds)
			last = hd flds;
		if(len last > 5 && last[len last - 5:] == "/data")
			return last[0:len last - 5];
		return nil;
	}
	return nil;
}

killsession(tag: string, fallbackpgrp: int)
{
	if(fallbackpgrp > 0)
		killpgrp(fallbackpgrp);
	if(tag == nil)
		return;
	mypid := sys->pctl(0, nil);
	for(pass := 0; pass < 3; pass++){
		found := 0;
		pfd := sys->open("/prog", Sys->OREAD);
		if(pfd == nil)
			return;
		for(;;){
			(n, dirs) := sys->dirread(pfd);
			if(n <= 0)
				break;
			for(i := 0; i < n; i++){
				pid := int dirs[i].name;
				if(pid <= 0 || pid == mypid)
					continue;
				if(hasnstag(dirs[i].name, tag)){
					found = 1;
					writeprogctl(dirs[i].name, "killgrp");
					writeprogctl(dirs[i].name, "kill");
				}
			}
		}
		if(!found)
			break;
	}
}

hasnstag(pidstr, tag: string): int
{
	s := readall("/prog/" + pidstr + "/ns");
	if(s == nil)
		return 0;
	(nil, toks) := sys->tokenize(s, " \t\r\n");
	for(; toks != nil; toks = tl toks)
		if(hd toks == tag)
			return 1;
	return 0;
}

readall(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return nil;
	out := "";
	buf := array[4096] of byte;
	for(;;){
		n := sys->read(fd, buf, len buf);
		if(n <= 0)
			break;
		out += string buf[0:n];
	}
	return out;
}

writeprogctl(pidstr, msg: string)
{
	fd := sys->open("/prog/" + pidstr + "/ctl", Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "%s", msg);
}

killpgrp(pid: int)
{
	if(pid > 0)
		writeprogctl(string pid, "killgrp");
}

exists(path: string): int
{
	(ok, nil) := sys->stat(path);
	return ok >= 0;
}

readargs(fd: ref Sys->FD): list of string
{
	buf := array[1024] of byte;
	c := array[1] of byte;
	for(i := 0; ; i++){
		if(i >= len buf || sys->read(fd, c, 1) != 1)
			return nil;
		buf[i] = c[0];
		if(c[0] == byte '\n')
			break;
	}
	nb := int string buf[0:i];
	if(nb <= 0)
		return nil;
	args := readn(fd, nb);
	if(args == nil)
		return nil;
	return str->unquoted(string args[0:nb]);
}

readn(fd: ref Sys->FD, nb: int): array of byte
{
	buf := array[nb] of byte;
	if(sys->readn(fd, buf, nb) != nb)
		return nil;
	return buf;
}

err(s: string)
{
	sys->fprint(stderr, "rstyxd: %s\n", s);
	raise "fail:error";
}

badmod(s: string)
{
	sys->fprint(stderr, "rstyxd: can't load %s: %r\n", s);
	raise "fail:load";
}
