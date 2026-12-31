implement XccSplit;

#
# xcc_split — Knuth Algorithm C (XCC) tree splitter & prefix-subtree solver
# for distributed Owen compute grid jobs (appl/cmd/owen/xccgen.b).
#
# Usage:
#   xcc_split -d <depth> <file.dlx>              # emit prefix work units at depth d
#   xcc_split -s [-q] [-p r1,r2,...] <file.dlx>  # solve subtree under fixed prefix
#

include "sys.m";
	sys: Sys;
	print, sprint: import sys;
include "draw.m";
include "arg.m";
	arg: Arg;
include "xcc.m";
	xccm: Xcc;
	Item, Node: import xccm;

XccSplit: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

items: array of Item;
nodes: array of Node;
X: array of int;
nsols := 0;
nsplits := 0;
quiet := 0;
maxsol := 0;

cover(i: int)
{
	p := nodes[i].DLINK;
	while(p != i) {
		hide(p);
		p = nodes[p].DLINK;
	}
	ll := items[i].LLINK;
	rl := items[i].RLINK;
	items[ll].RLINK = rl;
	items[rl].LLINK = ll;
}

hide(p: int)
{
	q := p + 1;
	while(q != p) {
		x := nodes[q].TOP;
		u := nodes[q].ULINK;
		d := nodes[q].DLINK;
		if(x <= 0)
			q = u;
		else if(nodes[q].COLOR == -1)
			q++;
		else {
			nodes[u].DLINK = d;
			nodes[d].ULINK = u;
			nodes[x].LEN--;
			q++;
		}
	}
}

uncover(i: int)
{
	ll := items[i].LLINK;
	rl := items[i].RLINK;
	items[ll].RLINK = i;
	items[rl].LLINK = i;
	p := nodes[i].ULINK;
	while(p != i) {
		unhide(p);
		p = nodes[p].ULINK;
	}
}

unhide(p: int)
{
	q := p - 1;
	while(q != p) {
		x := nodes[q].TOP;
		u := nodes[q].ULINK;
		d := nodes[q].DLINK;
		if(x <= 0)
			q = d;
		else if(nodes[q].COLOR == -1)
			q--;
		else {
			nodes[u].DLINK = q;
			nodes[d].ULINK = q;
			nodes[x].LEN++;
			q--;
		}
	}
}

purify(p: int)
{
	c := nodes[p].COLOR;
	i := nodes[p].TOP;
	q := nodes[i].DLINK;
	while(q != i) {
		if(nodes[q].COLOR == c)
			nodes[q].COLOR = -1;
		else
			hide(q);
		q = nodes[q].DLINK;
	}
}

unpurify(p: int)
{
	c := nodes[p].COLOR;
	i := nodes[p].TOP;
	q := nodes[i].ULINK;
	while(q != i) {
		if(nodes[q].COLOR < 0)
			nodes[q].COLOR = c;
		else
			unhide(q);
		q = nodes[q].ULINK;
	}
}

commit(p, j: int)
{
	if(nodes[p].COLOR == 0)
		cover(j);
	if(nodes[p].COLOR > 0)
		purify(p);
}

uncommit(p, j: int)
{
	if(nodes[p].COLOR == 0)
		uncover(j);
	if(nodes[p].COLOR > 0)
		unpurify(p);
}

# Minimum remaining values (MRV) item selection
choose_item(): int
{
	best := items[0].RLINK;
	minlen := nodes[best].LEN;
	p := items[best].RLINK;
	while(p != 0) {
		if(nodes[p].LEN < minlen) {
			minlen = nodes[p].LEN;
			best = p;
			if(minlen == 0)
				break;
		}
		p = items[p].RLINK;
	}
	return best;
}

format_option(p: int): string
{
	# Walk back to spacer before this option
	q := p;
	while(nodes[q].TOP > 0)
		q--;
	q++;
	s := "";
	while(nodes[q].TOP > 0) {
		if(s != "") s += " ";
		s += items[nodes[q].TOP].NAME;
		if(nodes[q].COLOR > 0)
			s += sprint(":%c", nodes[q].COLOR);
		q++;
	}
	return s;
}

emit_solution(depth: int)
{
	nsols++;
	if(quiet)
		return;
	s := "SOL:";
	for(k := 0; k < depth; k++) {
		if(k > 0) s += " |";
		s += " " + format_option(X[k]);
	}
	print("%s\n", s);
}

emit_prefix(depth: int)
{
	nsplits++;
	s := "";
	for(k := 0; k < depth; k++) {
		if(k > 0) s += ",";
		s += string X[k];
	}
	print("%s\n", s);
}

# Recursive XCC search: if split_depth > 0, emit prefixes at split_depth instead of recursing further.
search(level, split_depth: int)
{
	if(maxsol > 0 && nsols >= maxsol)
		return;
	if(items[0].RLINK == 0) {
		emit_solution(level);
		return;
	}
	if(split_depth > 0 && level == split_depth) {
		emit_prefix(level);
		return;
	}
	i := choose_item();
	if(nodes[i].LEN == 0)
		return;
	cover(i);
	for(r := nodes[i].DLINK; r != i; r = nodes[r].DLINK) {
		X[level] = r;
		p := r + 1;
		while(p != r) {
			j := nodes[p].TOP;
			if(j <= 0)
				p = nodes[p].ULINK;
			else {
				commit(p, j);
				p++;
			}
		}
		search(level + 1, split_depth);
		p = r - 1;
		while(p != r) {
			j := nodes[p].TOP;
			if(j <= 0)
				p = nodes[p].DLINK;
			else {
				uncommit(p, j);
				p--;
			}
		}
		if(maxsol > 0 && nsols >= maxsol)
			break;
	}
	uncover(i);
}

# Solve subtree after applying exact node-index prefix choices p0,p1,...
solve_with_prefix(level: int, pfx: array of int)
{
	if(level >= len pfx) {
		search(level, 0);
		return;
	}
	if(items[0].RLINK == 0)
		return;
	i := choose_item();
	if(nodes[i].LEN == 0)
		return;
	target := pfx[level];
	# Verify target is currently in item i's active column
	found := 0;
	for(r := nodes[i].DLINK; r != i; r = nodes[r].DLINK) {
		if(r == target) {
			found = 1;
			break;
		}
	}
	if(!found)
		return;
	cover(i);
	X[level] = target;
	p := target + 1;
	while(p != target) {
		j := nodes[p].TOP;
		if(j <= 0)
			p = nodes[p].ULINK;
		else {
			commit(p, j);
			p++;
		}
	}
	solve_with_prefix(level + 1, pfx);
	p = target - 1;
	while(p != target) {
		j := nodes[p].TOP;
		if(j <= 0)
			p = nodes[p].DLINK;
		else {
			uncommit(p, j);
			p--;
		}
	}
	uncover(i);
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	arg = load Arg Arg->PATH;
	xccm = load Xcc "/dis/taocp/xccm.dis";
	if(xccm == nil) {
		sys->fprint(sys->fildes(2), "xcc_split: cannot load /dis/taocp/xccm.dis: %r\n");
		raise "fail:load";
	}
	xccm->init();

	split_depth := 0;
	solve_mode := 0;
	pfx_str := "";

	arg->init(args);
	arg->setusage("xcc_split [-d depth | -s [-q] [-m maxsol] [-p p1,p2,...]] file.dlx");
	while((o := arg->opt()) != 0)
		case o {
		'd' =>	split_depth = int arg->earg();
		's' =>	solve_mode = 1;
		'q' =>	quiet = 1;
		'm' =>	maxsol = int arg->earg();
		'p' =>	pfx_str = arg->earg();
		* =>	arg->usage();
		}
	argv := arg->argv();
	if(argv == nil)
		arg->usage();

	dlxfile := hd argv;
	(items, nodes) = xccm->read_input(dlxfile);
	X = array[len items + 64] of int;

	if(split_depth > 0 && !solve_mode) {
		search(0, split_depth);
		if(nsplits == 0 && nsols == 0)
			print("NONE\n");
		return;
	}

	pfx := array[0] of int;
	if(pfx_str != "" && pfx_str != "NONE") {
		(nt, toks) := sys->tokenize(pfx_str, ",");
		pfx = array[nt] of int;
		k := 0;
		for(; toks != nil; toks = tl toks)
			pfx[k++] = int hd toks;
	}
	solve_with_prefix(0, pfx);
	print("# SOLVED file=%s prefix=%s solutions=%d\n", dlxfile, pfx_str, nsols);
}
