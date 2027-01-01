implement Ltags;

#
# ltags — Pure-Limbo tag generator for Inferno (.b and .m) source files.
# Produces Exuberant-ctags format (`symbol\tpath\tlineno;"\tkind`) compatible
# with Acme Ctag and Assist.
#
# Usage:
#   ltags [-r] [-o tags] [file|dir ...]
#

include "sys.m";
	sys: Sys;
	sprint, fprint, fildes: import sys;
include "draw.m";
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "readdir.m";
	readdir: Readdir;
include "string.m";
	str: String;
include "arg.m";
	arg: Arg;

Ltags: module {
	init: fn(nil: ref Draw->Context, args: list of string);
};

Tag: adt {
	sym: string;
	file: string;
	line: int;
	kind: string;
};

recurse := 0;
outfile := "tags";
tags: list of ref Tag;

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	readdir = load Readdir Readdir->PATH;
	str = load String String->PATH;
	arg = load Arg Arg->PATH;

	arg->init(args);
	arg->setusage("ltags [-r] [-o tags] [file|dir ...]");
	while((c := arg->opt()) != 0)
		case c {
		'r' or 'R' =>
			recurse = 1;
		'o' =>
			outfile = arg->earg();
		* =>
			arg->usage();
		}
	paths := arg->argv();
	if(paths == nil) {
		recurse = 1;
		paths = "." :: nil;
	}

	for(p := paths; p != nil; p = tl p)
		scanpath(hd p);

	# Convert to array and sort by symbol name, then file, then line
	n := len tags;
	arr := array[n] of ref Tag;
	i := 0;
	for(l := tags; l != nil; l = tl l)
		arr[i++] = hd l;
	sorttags(arr);

	ob: ref Iobuf;
	if(outfile == "-")
		ob = bufio->fopen(fildes(1), Bufio->OWRITE);
	else
		ob = bufio->create(outfile, Bufio->OWRITE, 8r664);
	if(ob == nil) {
		fprint(fildes(2), "ltags: cannot create %s: %r\n", outfile);
		raise "fail:create";
	}
	ob.puts("!_TAG_FILE_FORMAT\t2\t/extended format/\n");
	ob.puts("!_TAG_FILE_SORTED\t1\t/0=unsorted, 1=sorted/\n");
	ob.puts("!_TAG_PROGRAM_NAME\tltags\t/Inferno Limbo tag generator/\n");
	for(i = 0; i < n; i++) {
		t := arr[i];
		ob.puts(sprint("%s\t%s\t%d;\"\t%s\n", t.sym, t.file, t.line, t.kind));
	}
	ob.flush();
}

scanpath(path: string)
{
	(ok, d) := sys->stat(path);
	if(ok < 0)
		return;
	if(d.mode & Sys->DMDIR) {
		if(!recurse)
			return;
		(dirs, nd) := readdir->init(path, Readdir->NAME);
		for(i := 0; i < nd; i++) {
			name := dirs[i].name;
			if(name == "." || name == ".." || name == ".git")
				continue;
			sub := name;
			if(path != ".")
				sub = path + "/" + name;
			if(dirs[i].mode & Sys->DMDIR)
				scanpath(sub);
			else if(islimbo(name))
				scanfile(sub);
		}
	} else if(islimbo(path)) {
		scanfile(path);
	}
}

islimbo(name: string): int
{
	n := len name;
	if(n < 3)
		return 0;
	suf := name[n-2:];
	return suf == ".b" || suf == ".m";
}

isidentstart(c: int): int
{
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_';
}

isident(c: int): int
{
	return isidentstart(c) || (c >= '0' && c <= '9');
}

isspace(c: int): int
{
	return c == ' ' || c == '\t' || c == '\r' || c == '\n';
}

stripcomment(s: string): string
{
	inq := 0;
	esc := 0;
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(esc) {
			esc = 0;
			continue;
		}
		if(c == '\\' && inq != 0) {
			esc = 1;
			continue;
		}
		if(inq != 0) {
			if(c == inq)
				inq = 0;
			continue;
		}
		if(c == '"' || c == '\'')
			inq = c;
		else if(c == '#')
			return s[:i];
	}
	return s;
}

scanfile(path: string)
{
	ib := bufio->open(path, Bufio->OREAD);
	if(ib == nil)
		return;
	lineno := 0;
	while((raw := ib.gets('\n')) != nil) {
		lineno++;
		line := stripcomment(raw);
		if(len line == 0)
			continue;
		indented := isspace(line[0]);
		trimmed := triml(line);
		if(len trimmed == 0)
			continue;

		# Top-level function definition: ident( or Adt.method(
		if(!indented && isidentstart(trimmed[0])) {
			i := 0;
			while(i < len trimmed && (isident(trimmed[i]) || trimmed[i] == '.'))
				i++;
			j := i;
			while(j < len trimmed && isspace(trimmed[j]))
				j++;
			if(j < len trimmed && trimmed[j] == '(') {
				sym := trimmed[:i];
				if(!iskeyword(sym)) {
					addtag(sym, path, lineno, "f");
					# Also index bare method name after '.'
					for(k := 0; k < len sym; k++) {
						if(sym[k] == '.' && k+1 < len sym) {
							addtag(sym[k+1:], path, lineno, "m");
							break;
						}
					}
					continue;
				}
			}
		}

		# Declarations: `Name: module`, `Name: adt`, `Name: fn(`, `Name: con`, `Name, Name2: con`
		col := findcolon(trimmed);
		if(col > 0 && (col+1 >= len trimmed || trimmed[col+1] != '=')) {
			lhs := trimr(trimmed[:col]);
			rhs := triml(trimmed[col+1:]);
			kind := "";
			if(hasword(rhs, "module"))
				kind = "c";
			else if(hasword(rhs, "adt"))
				kind = "t";
			else if(hasword(rhs, "fn"))
				kind = "f";
			else if(hasword(rhs, "con"))
				kind = "d";
			if(kind != "") {
				# May be comma-separated list of constants/fields
				(nil, parts) := sys->tokenize(lhs, ", \t");
				for(pl := parts; pl != nil; pl = tl pl) {
					s := hd pl;
					if(len s > 0 && isidentstart(s[0]) && allident(s) && !iskeyword(s))
						addtag(s, path, lineno, kind);
				}
			}
		}
	}
}

addtag(sym, file: string, line: int, kind: string)
{
	tags = ref Tag(sym, file, line, kind) :: tags;
}

findcolon(s: string): int
{
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c == ':')
			return i;
		if(c == '(' || c == '=' || c == '{' || c == ';')
			return -1;
	}
	return -1;
}

hasword(s, w: string): int
{
	if(len s < len w)
		return 0;
	if(s[:len w] != w)
		return 0;
	if(len s == len w)
		return 1;
	return !isident(s[len w]);
}

allident(s: string): int
{
	for(i := 0; i < len s; i++)
		if(!isident(s[i]))
			return 0;
	return 1;
}

iskeyword(s: string): int
{
	case s {
	"if" or "else" or "while" or "for" or "do" or "case" or "alt" or "pick" or
	"return" or "break" or "continue" or "exit" or "raise" or "spawn" or
	"include" or "implement" or "import" or "load" or "type" or "con" or
	"adt" or "module" or "fn" or "ref" or "array" or "list" or "chan" or
	"of" or "int" or "big" or "real" or "byte" or "string" or "nil" =>
		return 1;
	}
	return 0;
}

triml(s: string): string
{
	i := 0;
	while(i < len s && isspace(s[i]))
		i++;
	return s[i:];
}

trimr(s: string): string
{
	i := len s;
	while(i > 0 && isspace(s[i-1]))
		i--;
	return s[:i];
}

tagcmp(a, b: ref Tag): int
{
	if(a.sym < b.sym) return -1;
	if(a.sym > b.sym) return 1;
	if(a.file < b.file) return -1;
	if(a.file > b.file) return 1;
	return a.line - b.line;
}

sorttags(a: array of ref Tag)
{
	n := len a;
	if(n <= 1)
		return;
	quicksort(a, 0, n-1);
}

quicksort(a: array of ref Tag, lo, hi: int)
{
	if(lo >= hi)
		return;
	piv := a[(lo+hi)/2];
	i := lo;
	j := hi;
	while(i <= j) {
		while(tagcmp(a[i], piv) < 0) i++;
		while(tagcmp(a[j], piv) > 0) j--;
		if(i <= j) {
			t := a[i]; a[i] = a[j]; a[j] = t;
			i++; j--;
		}
	}
	if(lo < j) quicksort(a, lo, j);
	if(i < hi) quicksort(a, i, hi);
}
