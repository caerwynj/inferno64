Desim: module
{
	PATH: con "/dis/lib/desim.dis";

	Station: adt {
		name: string;
		servers: int;
		mean: real;
		stddev: real;
		defect_rate: real;
	};

	Result: adt {
		seed: int;
		jobs_in: int;
		jobs_done: int;
		jobs_rework: int;
		sim_time: real;
		throughput: real;
		mean_cycle: real;
		mean_wait: real;
		mean_wip: real;
		waste_pct: real;
		util: array of real;
	};

	init: fn();
	run: fn(stations: array of ref Station, arrival_mean: real, njobs: int, seed: int): ref Result;
};
