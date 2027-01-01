implement Arch2ttl;

#
# arch2ttl — Extract Limbo/C repository dependencies OR YAML C4/Roadmap models
# into RDF Turtle triples for kgfs (/n/kg) and wm/graphview.
#
# Usage:
#   arch2ttl [-o outfile] [-r] [dir-or-file ...]
#
# Scans:
#   - .b / .m files: emits arch:Module, arch:implements, arch:includes, arch:definesAdt
#   - .c / .h files: emits arch:CFile, arch:includes
#   - .yaml / .yml files: emits arch:Entity properties (for C4/SysML/roadmap models)
#

include "sys.m";
	sys: Sys;
	sprint, fprint, fildes, stat, open, create, OREAD, OWRITE: import sys;
include "draw.m";
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "readdir.m";
	readdir: Readdir;
include "yaml.m";
	yaml: Yaml;
	Prop: import yaml;
include "arg.m";
	arg: Arg;

Arch2ttl: module {
	init: fn(nil: ref Draw->Context, args: list of string);
};

recurse := 1;
ob: ref Iobuf;
ntriples := 0;

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	readdir = load Readdir Readdir->PATH;
	yaml = load Yaml Yaml->PATH;
	yaml->init();
	arg = load Arg Arg->PATH;

	outfile := "";
	arg->init(args);
	arg->setusage("arch2ttl [-o outfile] [dir-or-file ...]");
	while((c := arg->opt()) != 0)
		case c {
		'o' => outfile = arg->earg();
		* => arg->usage();
		}
	paths := arg->argv();
	if(paths == nil)
		paths = "." :: nil;

	if(outfile == "" || outfile == "-")
		ob = bufio->fopen(fildes(1), Bufio->OWRITE);
	else {
		ob = bufio->create(outfile, Bufio->OWRITE, 8r664);
		if(ob == nil) {
			fprint(fildes(2), "arch2ttl: cannot create %s: %r\n", outfile);
			raise "fail:create";
		}
	}

	ob.puts("@prefix arch: <http://inferno64.org/arch#> .\n");
	ob.puts("@prefix rdf:  <http://www.w3.org/1999/02/22-rdf-syntax-ns#> .\n");
	ob.puts("@prefix rdfs: <http://www.w3.org/2000/01/rdf-schema#> .\n\n");

	for(l := paths; l != nil; l = tl l)
		scanpath(hd l);

	ob.flush();
	fprint(fildes(2), "arch2ttl: emitted %d triples\n", ntriples);
}

emit(s, p, o: string)
{
	ob.puts(sprint("%s %s %s .\n", s, p, o));
	ntriples++;
}

iri(name: string): string
{
	out := "arch:";
	for(i := 0; i < len name; i++) {
		c := name[i];
		if((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
		   (c >= '0' && c <= '9') || c == '_' || c == '-')
			out[len out] = c;
		else
			out[len out] = '_';
	}
	return out;
}

lit(s: string): string
{
	out := "\"";
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c == '"' || c == '\\')
			out += "\\";
		if(c == '\n' || c == '\r')
			out += " ";
		else
			out[len out] = c;
	}
	return out + "\"";
}

scanpath(path: string)
{
	(ok, d) := stat(path);
	if(ok < 0) return;
	if(d.mode & Sys->DMDIR) {
		(dirs, nd) := readdir->init(path, Readdir->NAME);
		for(i := 0; i < nd; i++) {
			nm := dirs[i].name;
			if(nm == "." || nm == ".." || nm == ".git") continue;
			sub := nm;
			if(path != ".") sub = path + "/" + nm;
			if(dirs[i].mode & Sys->DMDIR) scanpath(sub);
			else scanfile(sub);
		}
	} else {
		scanfile(path);
	}
}

scanfile(path: string)
{
	if(endswith(path, ".b") || endswith(path, ".m"))
		scan_limbo(path);
	else if(endswith(path, ".c") || endswith(path, ".h"))
		scan_c(path);
	else if(endswith(path, ".yaml") || endswith(path, ".yml"))
		scan_yaml(path);
}

scan_limbo(path: string)
{
	ib := bufio->open(path, Bufio->OREAD);
	if(ib == nil) return;
	subj := iri(path);
	if(endswith(path, ".b"))
		emit(subj, "rdf:type", "arch:LimboImpl");
	else
		emit(subj, "rdf:type", "arch:LimboModule");
	emit(subj, "rdfs:label", lit(path));

	while((ln := ib.gets('\n')) != nil) {
		t := trimws(ln);
		if(len t == 0 || t[0] == '#') continue;
		if(startswith(t, "implement ")) {
			rest := trimws(t[10:]);
			mod := stripsemi(rest);
			if(mod != "")
				emit(subj, "arch:implements", iri(mod));
		} else if(startswith(t, "include ")) {
			inc := extract_quoted(t[8:]);
			if(inc != "")
				emit(subj, "arch:includes", iri(inc));
		} else {
			col := findchar(t, ':');
			if(col > 0 && col + 1 < len t && t[col+1] != '=') {
				lhs := trimws(t[:col]);
				rhs := trimws(t[col+1:]);
				if(startswith(rhs, "adt") && isident(lhs))
					emit(subj, "arch:definesAdt", iri(lhs));
				else if(startswith(rhs, "module") && isident(lhs))
					emit(subj, "arch:definesModule", iri(lhs));
			}
		}
	}
	ib.close();
}

scan_c(path: string)
{
	ib := bufio->open(path, Bufio->OREAD);
	if(ib == nil) return;
	subj := iri(path);
	emit(subj, "rdf:type", "arch:CSource");
	emit(subj, "rdfs:label", lit(path));
	while((ln := ib.gets('\n')) != nil) {
		t := trimws(ln);
		if(startswith(t, "#include")) {
			inc := extract_quoted(t[8:]);
			if(inc != "")
				emit(subj, "arch:includes", iri(inc));
		}
	}
	ib.close();
}

scan_yaml(path: string)
{
	fd := open(path, OREAD);
	if(fd == nil) return;
	buf := array[16384] of byte;
	txt := "";
	while((n := sys->read(fd, buf, len buf)) > 0)
		txt += string buf[:n];
	props := yaml->parse(txt);
	if(props == nil) return;
	name := yaml->getone(props, "id");
	if(name == "") name = yaml->getone(props, "name");
	if(name == "") name = path;
	subj := iri(name);
	kind := yaml->getone(props, "type");
	if(kind == "") kind = "ArchModel";
	emit(subj, "rdf:type", iri(kind));
	emit(subj, "rdfs:label", lit(name));
	for(l := props; l != nil; l = tl l) {
		p := hd l;
		if(p.key == "id" || p.key == "name" || p.key == "type") continue;
		pred := iri(p.key);
		for(vl := p.vals; vl != nil; vl = tl vl) {
			v := hd vl;
			if(p.key == "depends_on" || p.key == "uses" || p.key == "impacts" || p.key == "owner" || p.key == "parent")
				emit(subj, pred, iri(v));
			else
				emit(subj, pred, lit(v));
		}
	}
}

endswith(s, suf: string): int
{
	return len s >= len suf && s[len s - len suf:] == suf;
}

startswith(s, pre: string): int
{
	return len s >= len pre && s[:len pre] == pre;
}

stripsemi(s: string): string
{
	for(i := 0; i < len s; i++)
		if(s[i] == ';' || s[i] == ',' || s[i] == ' ' || s[i] == '\t')
			return s[:i];
	return s;
}

extract_quoted(s: string): string
{
	for(i := 0; i < len s; i++) {
		if(s[i] == '"' || s[i] == '<') {
			endc := '"';
			if(s[i] == '<') endc = '>';
			for(j := i + 1; j < len s; j++)
				if(s[j] == endc)
					return s[i+1:j];
		}
	}
	return "";
}

findchar(s: string, ch: int): int
{
	for(i := 0; i < len s; i++)
		if(s[i] == ch) return i;
	return -1;
}

isident(s: string): int
{
	if(len s == 0) return 0;
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_'))
			return 0;
	}
	return 1;
}

trimws(s: string): string
{
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\r' || s[i] == '\n')) i++;
	j := len s;
	while(j > i && (s[j-1] == ' ' || s[j-1] == '\t' || s[j-1] == '\r' || s[j-1] == '\n')) j--;
	return s[i:j];
}
