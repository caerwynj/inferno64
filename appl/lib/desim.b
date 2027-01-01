implement Desim;

#
# lib/desim — Discrete-Event Process Simulator with Gaussian handling times,
# multi-server queues, rework/defect loops, Little's Law WIP, and waste metrics.
#

include "sys.m";
	sys: Sys;
include "math.m";
	math: Math;
	log, sqrt, cos: import math;
include "desim.m";

PI2: con 6.283185307179586;

rngstate: big;

init()
{
	sys = load Sys Sys->PATH;
	math = load Math Math->PATH;
}

# Deterministic LCG uniform (0,1) so -c0 and -c1 JIT are 100% bit-exact
uniform(): real
{
	rngstate = (rngstate * big 6364136223846793005 + big 1442695040888963407) & big 16r7fffffffffffffff;
	v := real (int ((rngstate >> 33) & big 16r3fffffff) + 1) / real 1073741825.0;
	return v;
}

gaussian(mean, sd: real): real
{
	if(sd <= 0.0)
		return mean;
	u1 := uniform();
	u2 := uniform();
	z := sqrt(-2.0 * log(u1)) * cos(PI2 * u2);
	v := mean + sd * z;
	if(v < 0.01)
		v = 0.01;
	return v;
}

exponential(mean: real): real
{
	if(mean <= 0.0)
		return 0.0;
	return -mean * log(uniform());
}

run(stations: array of ref Station, arrival_mean: real, njobs: int, seed: int): ref Result
{
	rngstate = big seed;
	ns := len stations;
	# For each station, track next free time of each server
	free := array[ns] of array of real;
	busy := array[ns] of { * => 0.0 };
	for(s := 0; s < ns; s++) {
		k := stations[s].servers;
		if(k < 1) k = 1;
		free[s] = array[k] of { * => 0.0 };
	}

	t_arr := 0.0;
	tot_cycle := 0.0;
	tot_wait := 0.0;
	tot_proc := 0.0;
	reworks := 0;
	max_t := 0.0;

	for(j := 0; j < njobs; j++) {
		if(j > 0)
			t_arr += exponential(arrival_mean);
		t := t_arr;
		job_proc := 0.0;
		for(s = 0; s < ns; s++) {
			st := stations[s];
			passes := 1;
			# Optional defect/rework loop (max 3 passes to prevent infinite loops)
			while(passes <= 3) {
				# Find earliest available server at station s
				best := 0;
				best_t := free[s][0];
				for(k := 1; k < len free[s]; k++) {
					if(free[s][k] < best_t) {
						best = k;
						best_t = free[s][k];
					}
				}
				start := t;
				if(best_t > start)
					start = best_t;
				wait := start - t;
				tot_wait += wait;
				svc := gaussian(st.mean, st.stddev);
				finish := start + svc;
				free[s][best] = finish;
				busy[s] += svc;
				job_proc += svc;
				t = finish;
				if(st.defect_rate > 0.0 && uniform() < st.defect_rate) {
					reworks++;
					passes++;
				} else {
					break;
				}
			}
		}
		tot_cycle += (t - t_arr);
		tot_proc += job_proc;
		if(t > max_t)
			max_t = t;
	}

	res := ref Result;
	res.seed = seed;
	res.jobs_in = njobs;
	res.jobs_done = njobs;
	res.jobs_rework = reworks;
	res.sim_time = max_t;
	if(max_t > 0.0)
		res.throughput = real njobs / max_t;
	if(njobs > 0) {
		res.mean_cycle = tot_cycle / real njobs;
		res.mean_wait = tot_wait / real njobs;
	}
	res.mean_wip = res.throughput * res.mean_cycle;	# Little's Law
	if(tot_cycle > 0.0)
		res.waste_pct = 100.0 * (tot_cycle - tot_proc) / tot_cycle;
	res.util = array[ns] of real;
	for(s = 0; s < ns; s++) {
		cap := max_t * real len free[s];
		if(cap > 0.0)
			res.util[s] = 100.0 * busy[s] / cap;
	}
	return res;
}
