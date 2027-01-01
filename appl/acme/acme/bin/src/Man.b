implement Man;

#
# Man — Display formatted Inferno manual pages inside an Acme window.
#
# Usage (from inside Acme):
#   Man [section] topic
#

include "sys.m";
	sys: Sys;
	sprint, fprint, fildes, pipe, dup, pctl: import sys;
include "draw.m";
include "bufio.m";
	bufio: Bufio;
include "acmewin.m";
	acmewin: Acmewin;
	Win, Event: import acmewin;
include "sh.m";
	sh: Sh;
include "string.m";
	str: String;

Man: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

init(ctxt: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	acmewin = load Acmewin Acmewin->PATH;
	acmewin->init();
	sh = load Sh Sh->PATH;
	str = load String String->PATH;

	if(args != nil)
		args = tl args;
	if(args == nil) {
		fprint(fildes(2), "usage: Man [section] topic\n");
		exit;
	}

	title := "/man";
	cmd := "man";
	for(l := args; l != nil; l = tl l) {
		a := hd l;
		title += "/" + a;
		cmd += " " + quote(a);
	}

	out := runman(ctxt, cmd);
	w := Win.wnew();
	w.wname(title);
	w.wtagwrite("Look ");
	w.wwritebody(out);
	w.wselect("0");
	w.wshow();
	w.wclean();
	w.wdormant();
}

quote(s: string): string
{
	r := "'";
	for(i := 0; i < len s; i++) {
		if(s[i] == '\'')
			r += "''";
		else
			r[len r] = s[i];
	}
	return r + "'";
}

runman(ctxt: ref Draw->Context, cmd: string): string
{
	fds := array[2] of ref Sys->FD;
	if(pipe(fds) < 0)
		return sprint("Man: pipe failed: %r\n");
	spawn execman(ctxt, cmd, fds[1]);
	fds[1] = nil;
	buf := array[4096] of byte;
	out := "";
	while((n := sys->read(fds[0], buf, len buf)) > 0)
		out += string buf[:n];
	return out;
}

execman(ctxt: ref Draw->Context, cmd: string, wfd: ref Sys->FD)
{
	pctl(Sys->FORKFD, nil);
	dup(wfd.fd, 1);
	dup(wfd.fd, 2);
	wfd = nil;
	sh->system(ctxt, cmd);
}
