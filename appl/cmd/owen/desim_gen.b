implement DesimGen;

#
# owen/desim_gen — Owen Compute Grid parameter-sweep generator for desim.
#
# Generates independent Monte Carlo simulation tasks (`desim -n N -a A -s SEED`)
# across arrival rates and seeds for distribution onto Owen worker nodes.
#
# Usage:
#   owen/desim_gen [-n jobs] [-r seeds_per_rate] [arrival1 arrival2 ...]
#

include "sys.m";
	sys: Sys;
	print, sprint: import sys;
include "draw.m";
include "arg.m";
	arg: Arg;
include "desim.m";
	desim: Desim;
	Station: import desim;

DesimGen: module {
	init: fn(nil: ref Draw->Context, args: list of string);
};

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	arg = load Arg Arg->PATH;
	desim = load Desim Desim->PATH;
	desim->init();

	njobs := 1000;
	nseeds := 4;
	execmode := 0;

	arg->init(args);
	arg->setusage("owen/desim_gen [-x] [-n jobs] [-r seeds] [arrival_rate ...]");
	while((c := arg->opt()) != 0)
		case c {
		'n' => njobs = int arg->earg();
		'r' => nseeds = int arg->earg();
		'x' => execmode = 1;	# execute locally (for worker or smoke test)
		* => arg->usage();
		}
	rates := arg->argv();
	if(rates == nil)
		rates = "4.2" :: "4.6" :: "5.0" :: "5.5" :: "6.0" :: nil;

	stations := array[] of {
		ref Station("Intake", 1, 4.0, 0.8, 0.02),
		ref Station("Build",  2, 8.5, 1.5, 0.05),
		ref Station("QA",     1, 3.8, 0.7, 0.04),
	};

	taskid := 1;
	for(l := rates; l != nil; l = tl l) {
		rate := hd l;
		for(s := 1; s <= nseeds; s++) {
			seed := taskid * 101 + s;
			if(!execmode) {
				print("task %d: desim -n %d -a %s -s %d\n", taskid, njobs, rate, seed);
			} else {
				res := desim->run(stations, real rate, njobs, seed);
				print("task %d arrival=%s seed=%d tp=%.4f cycle=%.2f wip=%.2f waste=%.1f%%\n",
					taskid, rate, seed, res.throughput, res.mean_cycle, res.mean_wip, res.waste_pct);
			}
			taskid++;
		}
	}
}
