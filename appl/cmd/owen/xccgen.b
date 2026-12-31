implement Xccgen, Taskgenerator, Simplegen;

#
# xccgen — Owen Taskgenerator that splits a Knuth XCC (.dlx) search tree
# at depth d into independent subproblem tasks and aggregates solutions.
#
# Usage (scheduler admin):
#   load xccgen [-kv] [-d depth] [-o resultfile] <dlxfile> [xcc]
#

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "attributes.m";
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "string.m";
	str: String;
include "draw.m";
include "sh.m";
	sh: Sh;
include "taskgenerator.m";
include "tgsimple.m";
include "arg.m";

Xccgen: module {
};

dlxfile: string;
resultfile: string;
splitfile: string;
depth := 1;
resultf: ref Iobuf;
tasks: array of string;
ntasks := 0;
nstarted := 0;
nsolutions := 0;

init(root, work: string, state: string, kick: chan of int, argv: list of string): (chan of ref Taskgenreq, string)
{
	sys = load Sys Sys->PATH;
	tgsimple := load TGsimple TGsimple->PATH;
	if(tgsimple == nil)
		return (nil, sprint("cannot load %q: %r", TGsimple->PATH));
	bufio = load Bufio Bufio->PATH;
	if(bufio == nil)
		return (nil, sprint("cannot load %q: %r", Bufio->PATH));
	str = load String String->PATH;
	if(str == nil)
		return (nil, sprint("cannot load %q: %r", String->PATH));
	sh = load Sh Sh->PATH;
	gen := load Simplegen "$self";
	if(gen == nil)
		return (nil, sprint("cannot load self as Simplegen: %r"));

	arg := load Arg Arg->PATH;
	arg->init(argv);
	USAGE: con "xccgen [-kv] [-d depth] [-o resultfile] dlxfile [jobtype]";

	params := TGsimple->Defaultparams;
	while((opt := arg->opt()) != 0) {
		case opt {
		'k' =>
			params.keepfailed = 1;
		'v' =>
			params.verbose = 1;
		'd' =>
			s := arg->arg();
			if(s == nil)
				return (nil, USAGE);
			depth = int s;
			if(depth < 1)
				depth = 1;
		'o' =>
			if((resultfile = arg->arg()) == nil)
				return (nil, USAGE);
		* =>
			return (nil, USAGE);
		}
	}
	argv = arg->argv();
	if(len argv < 1)
		return (nil, USAGE);
	dlxfile = hd argv;
	argv = tl argv;
	if(argv == nil)
		argv = "xcc" :: nil;
	if(resultfile == nil)
		resultfile = dlxfile + ".solutions";
	splitfile = work + "/xcc_splits.txt";
	return tgsimple->init(params, argv, root, work, state, kick, gen);
}

load_splits(path: string): (array of string, string)
{
	bio := bufio->open(path, Sys->OREAD);
	if(bio == nil)
		return (nil, sprint("cannot open %q: %r", path));
	lines: list of string;
	cnt := 0;
	while((ln := bio.gets('\n')) != nil) {
		while(len ln > 0 && (ln[len ln - 1] == '\n' || ln[len ln - 1] == '\r'))
			ln = ln[:len ln - 1];
		if(ln == "" || ln[0] == '#')
			continue;
		lines = ln :: lines;
		cnt++;
	}
	bio.close();
	arr := array[cnt] of string;
	for(i := cnt - 1; i >= 0; i--) {
		arr[i] = hd lines;
		lines = tl lines;
	}
	return (arr, nil);
}

simpleinit(nil, nil, state: string): (int, string)
{
	# Generate prefix split records using /dis/taocp/xcc_split.dis if not yet generated
	if(state == nil) {
		if(sh != nil) {
			cmd := sprint("/dis/taocp/xcc_split.dis -d %d %s > %s", depth, dlxfile, splitfile);
			err := sh->system(nil, cmd);
			if(err != nil)
				return (-1, sprint("xcc_split failed: %s", err));
		} else {
			return (-1, "sh module unavailable");
		}
		resultf = bufio->create(resultfile, Sys->OWRITE, 8r666);
		if(resultf == nil)
			return (-1, sprint("cannot create %q: %r", resultfile));
		resultf.puts(sprint("# XCC solutions for %s (depth=%d)\n", dlxfile, depth));
		resultf.flush();
	} else {
		(nil, toks) := sys->tokenize(state, " ");
		if(toks != nil) {
			nstarted = int hd toks;
			if(tl toks != nil)
				nsolutions = int hd tl toks;
		}
		resultf = bufio->open(resultfile, Sys->OWRITE);
		if(resultf == nil)
			return (-1, sprint("cannot reopen %q: %r", resultfile));
		resultf.seek(big 0, Sys->SEEKEND);
	}
	(arr, serr) := load_splits(splitfile);
	if(serr != nil)
		return (-1, serr);
	tasks = arr;
	ntasks = len tasks;
	return (ntasks, nil);
}

state(): string
{
	return sprint("%d %d", nstarted, nsolutions);
}

get(fd: ref Sys->FD): int
{
	if(nstarted >= ntasks)
		return -1;
	idx := nstarted++;
	rec := sprint("%d\t%s\t%s\n", idx, dlxfile, tasks[idx]);
	d := array of byte rec;
	if(sys->write(fd, d, len d) != len d)
		return -1;
	return idx;
}

verify(nil: int, nil: ref Sys->FD): string
{
	return nil;
}

put(n: int, fd: ref Sys->FD)
{
	bio := bufio->fopen(fd, Sys->OREAD);
	if(bio == nil)
		return;
	while((ln := bio.gets('\n')) != nil) {
		resultf.puts(sprint("[task %d] %s", n, ln));
		if(len ln >= 4 && ln[:4] == "SOL:")
			nsolutions++;
	}
	resultf.flush();
}

complete()
{
	if(resultf != nil) {
		resultf.puts(sprint("# COMPLETE tasks=%d solutions=%d\n", ntasks, nsolutions));
		resultf.close();
		resultf = nil;
	}
}

quit()
{
	if(resultf != nil) {
		resultf.close();
		resultf = nil;
	}
}

opendata(nil: string, nil: int,
	nil: chan of Taskgenerator->Readreq,
	nil: chan of Taskgenerator->Writereq,
	nil: chan of int): string
{
	return "permission denied";
}
