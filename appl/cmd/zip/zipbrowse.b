implement Zipbrowse;

#
# zipbrowse — Mount a .zip archive via zip/zipfs and open it in Inferno Filer (wm/dir).
# Wired into /lib/plumbing for seamless double-click archive browsing in Filer!
#
# Usage:
#   zipbrowse <archive.zip>
#

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "draw.m";
include "sh.m";
	sh: Sh;

Zipbrowse: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

basename(p: string): string
{
	last := -1;
	for(i := 0; i < len p; i++)
		if(p[i] == '/')
			last = i;
	b := p[last + 1:];
	out := "";
	for(i = 0; i < len b; i++) {
		c := b[i];
		if((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == '-' || c == '.')
			out[len out] = c;
		else
			out[len out] = '_';
	}
	if(out == "")
		out = "archive";
	return out;
}

init(ctxt: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	sh = load Sh Sh->PATH;
	if(len args < 2) {
		sys->fprint(sys->fildes(2), "usage: zipbrowse file.zip\n");
		raise "fail:usage";
	}
	zpath := hd tl args;
	mnt := "/n/zip/" + basename(zpath);

	# Mount zipfs on mnt (forking namespace so unmount is clean when Filer exits)
	sys->pctl(Sys->FORKNS, nil);
	cmd := sprint("load std; mkdir -p '%s'; mount -c {zip/zipfs '%s'} '%s'; wm/filer '%s'",
		mnt, zpath, mnt, mnt);
	err := sh->system(ctxt, cmd);
	if(err != nil)
		sys->fprint(sys->fildes(2), "zipbrowse: %s\n", err);
}
