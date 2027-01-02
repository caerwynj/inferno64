implement Mlgen, Taskgenerator, Simplegen;

#
# mlgen — Owen Taskgenerator that fans out inferno-ml training runs and
# hyperparameter sweeps across Owen workers and aggregates metrics.
#
# Usage (scheduler admin):
#   load mlgen [-kv] [-o resultfile] <sweepfile> [ml]
#
# Each non-empty, non-# line in <sweepfile> is one experiment command/spec
# sent to a worker (e.g. "mlp -e 200 -lr 0.05 -h 16").
#

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "attributes.m";
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "taskgenerator.m";
include "tgsimple.m";
include "arg.m";

Mlgen: module {
};

sweepfile: string;
resultfile: string;
resultf: ref Iobuf;
specs: array of string;
ntasks := 0;
nstarted := 0;
ndone := 0;

init(root, work: string, state: string, kick: chan of int, argv: list of string): (chan of ref Taskgenreq, string)
{
	sys = load Sys Sys->PATH;
	tgsimple := load TGsimple TGsimple->PATH;
	if(tgsimple == nil)
		return (nil, sprint("cannot load %q: %r", TGsimple->PATH));
	bufio = load Bufio Bufio->PATH;
	if(bufio == nil)
		return (nil, sprint("cannot load %q: %r", Bufio->PATH));
	gen := load Simplegen "$self";
	if(gen == nil)
		return (nil, sprint("cannot load self as Simplegen: %r"));

	arg := load Arg Arg->PATH;
	arg->init(argv);
	USAGE: con "mlgen [-kv] [-o resultfile] sweepfile [jobtype]";

	params := TGsimple->Defaultparams;
	params.keepall = 1;
	while((opt := arg->opt()) != 0) {
		case opt {
		'k' =>
			params.keepfailed = 1;
		'v' =>
			params.verbose = 1;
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
	sweepfile = hd argv;
	argv = tl argv;
	if(argv == nil)
		argv = "ml" :: nil;
	if(resultfile == nil)
		resultfile = work + "/results.txt";
	return tgsimple->init(params, argv, root, work, state, kick, gen);
}

load_specs(path: string): (array of string, string)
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
	(arr, err) := load_specs(sweepfile);
	if(err != nil)
		return (-1, err);
	specs = arr;
	ntasks = len specs;
	if(state == nil) {
		resultf = bufio->create(resultfile, Sys->OWRITE, 8r666);
		if(resultf == nil)
			return (-1, sprint("cannot create %q: %r", resultfile));
		resultf.puts(sprint("# inferno-ml sweep results for %s (%d configs)\n", sweepfile, ntasks));
		resultf.flush();
	} else {
		(nil, toks) := sys->tokenize(state, " ");
		if(toks != nil) {
			nstarted = int hd toks;
			if(tl toks != nil)
				ndone = int hd tl toks;
		}
		resultf = bufio->open(resultfile, Sys->OWRITE);
		if(resultf == nil)
			return (-1, sprint("cannot reopen %q: %r", resultfile));
		resultf.seek(big 0, Sys->SEEKEND);
	}
	return (ntasks, nil);
}

state(): string
{
	return sprint("%d %d", nstarted, ndone);
}

get(fd: ref Sys->FD): int
{
	if(nstarted >= ntasks)
		return -1;
	idx := nstarted++;
	rec := sprint("%d\t%s\n", idx, specs[idx]);
	d := array of byte rec;
	if(sys->write(fd, d, len d) != len d)
		return -1;
	stat := Sys->nulldir;
	stat.name = "param";
	if(sys->fwstat(fd, stat) == -1)
		return -1;
	return 0;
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
	resultf.puts(sprint("=== config %d: %s ===\n", n, specs[n]));
	while((ln := bio.gets('\n')) != nil)
		resultf.puts(ln);
	resultf.flush();
	ndone++;
}

complete()
{
	if(resultf != nil) {
		resultf.puts(sprint("# COMPLETE %d/%d configs\n", ndone, ntasks));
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
