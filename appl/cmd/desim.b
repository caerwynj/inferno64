implement DesimCmd;

#
# desim — Discrete-Event Process Simulator CLI (Gaussian handling times & waste metrics).
#
# Usage:
#   desim [-n jobs] [-a arrival_mean] [-s seed] [-r runs] [-f specfile]
#
# Specfile format (one station per line):
#   name servers mean stddev [defect_rate]
#
# Default pipeline (if no -f):
#   Intake 1 4.0 0.8 0.02
#   Build  2 8.5 1.5 0.05
#   QA     1 3.8 0.7 0.04
#

include "sys.m";
	sys: Sys;
	print, sprint, fprint, fildes, open, read, OREAD: import sys;
include "draw.m";
include "arg.m";
	arg: Arg;
include "desim.m";
	desim: Desim;
	Station, Result: import desim;

DesimCmd: module {
	init: fn(nil: ref Draw->Context, args: list of string);
};

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	arg = load Arg Arg->PATH;
	desim = load Desim Desim->PATH;
	desim->init();

	njobs := 1000;
	arr := 5.0;
	seed := 42;
	runs := 1;
	specfile := "";

	arg->init(args);
	arg->setusage("desim [-n jobs] [-a arrival_mean] [-s seed] [-r runs] [-f specfile]");
	while((c := arg->opt()) != 0)
		case c {
		'n' => njobs = int arg->earg();
		'a' => arr = real arg->earg();
		's' => seed = int arg->earg();
		'r' => runs = int arg->earg();
		'f' => specfile = arg->earg();
		* => arg->usage();
		}

	stations: array of ref Station;
	if(specfile != "")
		stations = load_spec(specfile);
	else
		stations = array[] of {
			ref Station("Intake", 1, 4.0, 0.8, 0.02),
			ref Station("Build",  2, 8.5, 1.5, 0.05),
			ref Station("QA",     1, 3.8, 0.7, 0.04),
		};

	if(len stations == 0) {
		fprint(fildes(2), "desim: no stations configured\n");
		raise "fail:spec";
	}

	sum_tp := 0.0;
	sum_ct := 0.0;
	sum_wt := 0.0;
	sum_wp := 0.0;
	sum_ws := 0.0;
	for(r := 0; r < runs; r++) {
		res := desim->run(stations, arr, njobs, seed + r);
		sum_tp += res.throughput;
		sum_ct += res.mean_cycle;
		sum_wt += res.mean_wait;
		sum_wp += res.mean_wip;
		sum_ws += res.waste_pct;
		if(runs == 1) {
			print("desim: jobs=%d arrival=%.2f seed=%d sim_time=%.2f\n",
				res.jobs_done, arr, res.seed, res.sim_time);
			print("  throughput=%.4f/t  mean_cycle=%.3f  mean_wait=%.3f  WIP=%.2f  waste=%.2f%%  reworks=%d\n",
				res.throughput, res.mean_cycle, res.mean_wait, res.mean_wip, res.waste_pct, res.jobs_rework);
			for(i := 0; i < len stations; i++)
				print("  station %-10s servers=%d mean=%.2f sd=%.2f util=%.1f%%\n",
					stations[i].name, stations[i].servers, stations[i].mean, stations[i].stddev, res.util[i]);
		}
	}
	if(runs > 1) {
		fr := real runs;
		print("desim sweep (%d runs x %d jobs, arrival=%.2f):\n", runs, njobs, arr);
		print("  avg_throughput=%.4f/t  avg_cycle=%.3f  avg_wait=%.3f  avg_WIP=%.2f  avg_waste=%.2f%%\n",
			sum_tp/fr, sum_ct/fr, sum_wt/fr, sum_wp/fr, sum_ws/fr);
	}
}

load_spec(path: string): array of ref Station
{
	fd := open(path, OREAD);
	if(fd == nil) return array[0] of ref Station;
	buf := array[8192] of byte;
	s := "";
	while((n := read(fd, buf, len buf)) > 0)
		s += string buf[:n];
	(nil, lines) := sys->tokenize(s, "\n");
	sts: list of ref Station;
	for(l := lines; l != nil; l = tl l) {
		(nil, f) := sys->tokenize(hd l, " \t\r");
		if(len f < 4 || (hd f)[0] == '#') continue;
		nm := hd f; f = tl f;
		sv := int hd f; f = tl f;
		mn := real hd f; f = tl f;
		sd := real hd f; f = tl f;
		dr := 0.0;
		if(f != nil) dr = real hd f;
		sts = ref Station(nm, sv, mn, sd, dr) :: sts;
	}
	arr := array[len sts] of ref Station;
	i := len sts - 1;
	for(sl := sts; sl != nil; sl = tl sl)
		arr[i--] = hd sl;
	return arr;
}
