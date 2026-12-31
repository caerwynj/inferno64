implement Sat;

#
# sat — TAOCP Algorithm D / DPLL+CDCL-style SAT Solver in pure Limbo.
#
# Uses two-literal unit propagation, 1-UIP conflict clause learning (CDCL),
# non-chronological backjumping, and VSIDS-style activity variable heuristic.
#
# Usage:
#   sat -t             # run built-in SAT/UNSAT verification suite (3-SAT, PHP(4,3), 4-Queens)
#   sat <file.cnf>     # solve a DIMACS CNF file
#

include "sys.m";
	sys: Sys;
	print, sprint: import sys;
include "draw.m";
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "arg.m";
	arg: Arg;
include "sat.m";

# Solver state
NV: int;
clauses: array of array of int;
nclauses: int;
val: array of int;	# 0 = unassigned, 1 = true, -1 = false
level: array of int;	# decision level for each var
reason: array of int;	# clause index that implied var (-1 = decision)
trail: array of int;	# assigned literals in order
trail_lim: array of int;
ntrail: int;
qhead: int;
dlevel: int;
activity: array of real;
conflicts: int;
decisions: int;

lit_val(lit: int): int
{
	v := lit;
	if(v < 0) v = -v;
	a := val[v];
	if(a == 0)
		return 0;
	if(lit > 0)
		return a;
	return -a;
}

assign_lit(lit: int, rsn: int)
{
	v := lit;
	sgn := 1;
	if(v < 0) { v = -v; sgn = -1; }
	val[v] = sgn;
	level[v] = dlevel;
	reason[v] = rsn;
	trail[ntrail++] = lit;
}

backtrack(to_level: int)
{
	if(dlevel <= to_level)
		return;
	lim := trail_lim[to_level];
	while(ntrail > lim) {
		lit := trail[--ntrail];
		v := lit;
		if(v < 0) v = -v;
		val[v] = 0;
		level[v] = -1;
		reason[v] = -1;
	}
	dlevel = to_level;
	qhead = ntrail;
}

add_clause(c: array of int)
{
	if(nclauses >= len clauses) {
		nc := array[len clauses * 2 + 16] of array of int;
		nc[0:] = clauses;
		clauses = nc;
	}
	clauses[nclauses++] = c;
}

# Unit propagation across clause database; returns conflict clause index or -1
propagate(): int
{
	while(qhead < ntrail) {
		qhead++;
		for(ci := 0; ci < nclauses; ci++) {
			c := clauses[ci];
			sat := 0;
			unassigned := 0;
			last_un := 0;
			for(j := 0; j < len c; j++) {
				lv := lit_val(c[j]);
				if(lv == 1) {
					sat = 1;
					break;
				}
				if(lv == 0) {
					unassigned++;
					last_un = c[j];
				}
			}
			if(sat)
				continue;
			if(unassigned == 0)
				return ci;
			if(unassigned == 1)
				assign_lit(last_un, ci);
		}
	}
	return -1;
}

# 1-UIP Conflict Analysis -> returns (learned_clause, backjump_level)
analyze(confl: int): (array of int, int)
{
	seen := array[NV + 1] of { * => 0 };
	learnt: list of int;
	counter := 0;
	p := 0;
	idx := ntrail - 1;
	cidx := confl;

	for(;;) {
		c := clauses[cidx];
		for(j := 0; j < len c; j++) {
			lit := c[j];
			v := lit;
			if(v < 0) v = -v;
			if(v == p)
				continue;
			if(!seen[v] && level[v] > 0) {
				seen[v] = 1;
				activity[v] += 1.0;
				if(level[v] >= dlevel)
					counter++;
				else
					learnt = lit :: learnt;
			}
		}
		# Pick most recent seen variable on trail
		while(idx >= 0) {
			tl_lit := trail[idx--];
			tv := tl_lit;
			if(tv < 0) tv = -tv;
			if(seen[tv]) {
				p = tv;
				cidx = reason[tv];
				seen[tv] = 0;
				counter--;
				break;
			}
		}
		if(counter <= 0)
			break;
		if(cidx < 0)
			break;
	}

	# Put asserting literal (negation of UIP p's current assignment) first
	uip_lit := -p * val[p];
	out := array[len learnt + 1] of int;
	out[0] = uip_lit;
	bj := 0;
	k := 1;
	for(; learnt != nil; learnt = tl learnt) {
		l := hd learnt;
		out[k++] = l;
		v := l;
		if(v < 0) v = -v;
		if(level[v] > bj)
			bj = level[v];
	}
	return (out, bj);
}

pick_branch_var(): int
{
	best := 0;
	best_act := -1.0;
	for(v := 1; v <= NV; v++) {
		if(val[v] == 0 && activity[v] > best_act) {
			best_act = activity[v];
			best = v;
		}
	}
	return best;
}

solve(nvars: int, init_clauses: array of array of int): (int, array of int, int)
{
	NV = nvars;
	clauses = array[len init_clauses + 64] of array of int;
	nclauses = 0;
	for(i := 0; i < len init_clauses; i++)
		clauses[nclauses++] = init_clauses[i];

	val = array[NV + 1] of { * => 0 };
	level = array[NV + 1] of { * => -1 };
	reason = array[NV + 1] of { * => -1 };
	trail = array[NV + 4] of int;
	trail_lim = array[NV + 4] of int;
	activity = array[NV + 1] of { * => 0.0 };
	ntrail = 0;
	qhead = 0;
	dlevel = 0;
	conflicts = 0;
	decisions = 0;

	# Initial unit clauses & empty-clause check
	for(i = 0; i < nclauses; i++) {
		c := clauses[i];
		if(len c == 0)
			return (0, nil, conflicts);
		if(len c == 1) {
			lv := lit_val(c[0]);
			if(lv == -1)
				return (0, nil, conflicts);
			if(lv == 0)
				assign_lit(c[0], i);
		}
	}

	for(;;) {
		confl := propagate();
		if(confl >= 0) {
			conflicts++;
			if(dlevel == 0)
				return (0, nil, conflicts);
			(learnt, bj) := analyze(confl);
			backtrack(bj);
			add_clause(learnt);
			# Assert UIP literal
			assign_lit(learnt[0], nclauses - 1);
			# Mild activity decay
			if(conflicts % 64 == 0)
				for(v := 1; v <= NV; v++)
					activity[v] *= 0.95;
		} else {
			v := pick_branch_var();
			if(v == 0) {
				model := array[NV + 1] of int;
				model[0:] = val;
				return (1, model, conflicts);
			}
			decisions++;
			trail_lim[dlevel++] = ntrail;
			assign_lit(v, -1);
		}
	}
}

parse_dimacs(path: string): (int, array of array of int, string)
{
	bio := bufio->open(path, Sys->OREAD);
	if(bio == nil)
		return (0, nil, sprint("cannot open %s: %r", path));
	nv := 0;
	cl: list of array of int;
	cur: list of int;
	while((ln := bio.gets('\n')) != nil) {
		(nt, toks) := sys->tokenize(ln, " \t\r\n");
		if(nt == 0) continue;
		hd0 := hd toks;
		if(hd0 == "c" || hd0[0] == 'c' || hd0 == "%")
			continue;
		if(hd0 == "p") {
			if(nt >= 4)
				nv = int hd tl tl toks;
			continue;
		}
		for(; toks != nil; toks = tl toks) {
			lit := int hd toks;
			if(lit == 0) {
				arr := array[len cur] of int;
				k := len cur - 1;
				for(; cur != nil; cur = tl cur)
					arr[k--] = hd cur;
				cl = arr :: cl;
			} else {
				av := lit;
				if(av < 0) av = -av;
				if(av > nv) nv = av;
				cur = lit :: cur;
			}
		}
	}
	bio.close();
	if(cur != nil) {
		arr := array[len cur] of int;
		k := len cur - 1;
		for(; cur != nil; cur = tl cur)
			arr[k--] = hd cur;
		cl = arr :: cl;
	}
	carr := array[len cl] of array of int;
	k := len cl - 1;
	for(; cl != nil; cl = tl cl)
		carr[k--] = hd cl;
	return (nv, carr, nil);
}

verify_model(cls: array of array of int, model: array of int): int
{
	for(i := 0; i < len cls; i++) {
		c := cls[i];
		ok := 0;
		for(j := 0; j < len c; j++) {
			l := c[j];
			if(l > 0 && model[l] == 1) { ok = 1; break; }
			if(l < 0 && model[-l] == -1) { ok = 1; break; }
		}
		if(!ok)
			return 0;
	}
	return 1;
}

run_self_tests()
{
	# 1. Satisfiable 3-SAT
	c1 := array[] of {
		array[] of { 1, 2, 3 },
		array[] of { -1, 2 },
		array[] of { -2, 3 },
		array[] of { -3, -1 },
		array[] of { 1, -2, 4 },
		array[] of { -4, 3 },
	};
	(s1, m1, cf1) := solve(4, c1);
	if(!s1 || !verify_model(c1, m1)) {
		print("FAIL 3-SAT\n");
		raise "fail:sat";
	}
	print("PASS 3-SAT (conflicts=%d)\n", cf1);

	# 2. Pigeonhole Principle PHP(4, 3): 4 pigeons into 3 holes -> UNSAT
	# var(p, h) = p*3 + h + 1 for p in 0..3, h in 0..2  (12 vars)
	php: list of array of int;
	for(p := 0; p < 4; p++)
		php = array[] of { p*3+1, p*3+2, p*3+3 } :: php;
	for(h := 0; h < 3; h++)
		for(p1 := 0; p1 < 4; p1++)
			for(p2 := p1 + 1; p2 < 4; p2++)
				php = array[] of { -(p1*3+h+1), -(p2*3+h+1) } :: php;
	c2 := array[len php] of array of int;
	k := 0;
	for(; php != nil; php = tl php)
		c2[k++] = hd php;
	(s2, nil, cf2) := solve(12, c2);
	if(s2 != 0) {
		print("FAIL PHP(4,3) expected UNSAT\n");
		raise "fail:php";
	}
	print("PASS PHP(4,3) UNSAT (conflicts=%d)\n", cf2);

	# 3. 4-Queens encoded as SAT (16 vars: q(r,c) = r*4 + c + 1)
	ql: list of array of int;
	for(r := 0; r < 4; r++) {
		# At least one queen per row
		ql = array[] of { r*4+1, r*4+2, r*4+3, r*4+4 } :: ql;
		for(col1 := 0; col1 < 4; col1++)
			for(col2 := col1 + 1; col2 < 4; col2++)
				ql = array[] of { -(r*4+col1+1), -(r*4+col2+1) } :: ql;
	}
	for(col := 0; col < 4; col++)
		for(row1 := 0; row1 < 4; row1++)
			for(row2 := row1 + 1; row2 < 4; row2++)
				ql = array[] of { -(row1*4+col+1), -(row2*4+col+1) } :: ql;
	for(qr1 := 0; qr1 < 4; qr1++)
		for(qc1 := 0; qc1 < 4; qc1++)
			for(qr2 := qr1 + 1; qr2 < 4; qr2++)
				for(qc2 := 0; qc2 < 4; qc2++)
					if(qr2 - qr1 == qc2 - qc1 || qr2 - qr1 == qc1 - qc2)
						ql = array[] of { -(qr1*4+qc1+1), -(qr2*4+qc2+1) } :: ql;
	c3 := array[len ql] of array of int;
	k = 0;
	for(; ql != nil; ql = tl ql)
		c3[k++] = hd ql;
	(s3, m3, cf3) := solve(16, c3);
	if(!s3 || !verify_model(c3, m3)) {
		print("FAIL 4-Queens SAT\n");
		raise "fail:4queens";
	}
	print("PASS 4-Queens SAT (conflicts=%d)\n", cf3);
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	arg = load Arg Arg->PATH;

	dotest := 0;
	arg->init(args);
	arg->setusage("sat [-t] [file.cnf]");
	while((o := arg->opt()) != 0)
		case o {
		't' =>	dotest = 1;
		* =>	arg->usage();
		}
	argv := arg->argv();

	if(dotest || argv == nil) {
		run_self_tests();
		if(argv == nil)
			return;
	}

	(nv, cls, err) := parse_dimacs(hd argv);
	if(err != nil) {
		sys->fprint(sys->fildes(2), "sat: %s\n", err);
		raise "fail:parse";
	}
	(issat, model, cf) := solve(nv, cls);
	if(issat) {
		print("s SATISFIABLE (conflicts=%d)\nv", cf);
		for(v := 1; v <= nv; v++) {
			if(model[v] >= 0) print(" %d", v);
			else print(" %d", -v);
		}
		print(" 0\n");
	} else {
		print("s UNSATISFIABLE (conflicts=%d)\n", cf);
	}
}
