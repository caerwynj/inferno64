Sat: module {
	PATH: con "/dis/taocp/sat.dis";

	init:  fn(ctxt: ref Draw->Context, args: list of string);
	solve: fn(nvars: int, clauses: array of array of int): (int, array of int, int);
};
