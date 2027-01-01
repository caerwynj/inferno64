implement Jq;

#
# jq — Lightweight JSON query & formatting filter for Inferno shell pipelines.
# Built on Inferno's appl/lib/json.b.
#
# Supported expressions:
#   .              identity (pretty-print or -c compact)
#   .foo.bar       nested object field lookup
#   .[0], .[-1]    array indexing
#   .[]            iterate array elements or object values
#   keys           array of object keys (or array indices)
#   length         length of string, array, or object
#   type           JSON type name
#   expr1 | expr2  pipeline composition
#
# Usage:
#   jq [-rc] [expr] [file ...]
#

include "sys.m";
	sys: Sys;
	sprint, fprint, fildes: import sys;
include "draw.m";
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "json.m";
	json: JSON;
	JValue: import json;
include "arg.m";
	arg: Arg;

Jq: module {
	init: fn(nil: ref Draw->Context, args: list of string);
};

rawflag := 0;
compactflag := 0;

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	json = load JSON JSON->PATH;
	json->init(bufio);
	arg = load Arg Arg->PATH;

	arg->init(args);
	arg->setusage("jq [-rc] [expr] [file ...]");
	while((c := arg->opt()) != 0)
		case c {
		'r' => rawflag = 1;
		'c' => compactflag = 1;
		* => arg->usage();
		}
	argv := arg->argv();
	expr := ".";
	files: list of string;
	if(argv != nil) {
		expr = hd argv;
		files = tl argv;
	}

	stages := splitpipe(expr);
	ob := bufio->fopen(fildes(1), Bufio->OWRITE);

	if(files == nil) {
		ib := bufio->fopen(fildes(0), Bufio->OREAD);
		process(ib, ob, stages);
	} else {
		for(l := files; l != nil; l = tl l) {
			ib := bufio->open(hd l, Bufio->OREAD);
			if(ib == nil) {
				fprint(fildes(2), "jq: cannot open %s: %r\n", hd l);
				raise "fail:open";
			}
			process(ib, ob, stages);
			ib.close();
		}
	}
	ob.flush();
}

process(ib, ob: ref Iobuf, stages: list of string)
{
	(val, err) := json->readjson(ib);
	if(err != nil) {
		fprint(fildes(2), "jq: parse error: %s\n", err);
		raise "fail:parse";
	}
	vals := val :: nil;
	for(s := stages; s != nil; s = tl s) {
		next: list of ref JValue;
		for(vl := vals; vl != nil; vl = tl vl) {
			res := evalstage(hd vl, trimws(hd s));
			next = appendlist(next, res);
		}
		vals = next;
	}
	for(vl := vals; vl != nil; vl = tl vl)
		emit(ob, hd vl);
}

evalstage(v: ref JValue, st: string): list of ref JValue
{
	if(st == "" || st == ".")
		return v :: nil;
	if(st == "keys")
		return evalkeys(v) :: nil;
	if(st == "length")
		return evallength(v) :: nil;
	if(st == "type")
		return json->jvstring(jtype(v)) :: nil;

	if(st[0] != '.') {
		fprint(fildes(2), "jq: unsupported filter: %s\n", st);
		raise "fail:filter";
	}

	cur := v :: nil;
	i := 0;
	n := len st;
	while(i < n) {
		if(st[i] == '.') {
			i++;
			if(i >= n)
				break;
		}
		if(st[i] == '[') {
			rb := i + 1;
			while(rb < n && st[rb] != ']')
				rb++;
			if(rb >= n) {
				fprint(fildes(2), "jq: unclosed '[' in %s\n", st);
				raise "fail:filter";
			}
			idxstr := trimws(st[i+1:rb]);
			i = rb + 1;
			next: list of ref JValue;
			for(vl := cur; vl != nil; vl = tl vl) {
				if(idxstr == "")
					next = appendlist(next, iterate(hd vl));
				else if(len idxstr >= 2 && idxstr[0] == '"' && idxstr[len idxstr - 1] == '"')
					next = appendlist(next, getfield(hd vl, idxstr[1:len idxstr - 1]));
				else
					next = appendlist(next, getindex(hd vl, int idxstr));
			}
			cur = next;
		} else {
			start := i;
			while(i < n && st[i] != '.' && st[i] != '[')
				i++;
			fld := st[start:i];
			if(fld == "")
				continue;
			next: list of ref JValue;
			for(vl := cur; vl != nil; vl = tl vl)
				next = appendlist(next, getfield(hd vl, fld));
			cur = next;
		}
	}
	return cur;
}

getfield(v: ref JValue, key: string): list of ref JValue
{
	if(v == nil)
		return json->jvnull() :: nil;
	pick o := v {
	Object =>
		r := v.get(key);
		if(r == nil)
			return json->jvnull() :: nil;
		return r :: nil;
	}
	return json->jvnull() :: nil;
}

getindex(v: ref JValue, idx: int): list of ref JValue
{
	if(v == nil)
		return json->jvnull() :: nil;
	pick a := v {
	Array =>
		n := len a.a;
		if(idx < 0)
			idx = n + idx;
		if(idx >= 0 && idx < n)
			return a.a[idx] :: nil;
	}
	return json->jvnull() :: nil;
}

iterate(v: ref JValue): list of ref JValue
{
	if(v == nil)
		return nil;
	out: list of ref JValue;
	pick x := v {
	Array =>
		for(i := len x.a - 1; i >= 0; i--)
			out = x.a[i] :: out;
	Object =>
		for(m := x.mem; m != nil; m = tl m) {
			(nil, mv) := hd m;
			out = appendlist(out, mv :: nil);
		}
	}
	return out;
}

evalkeys(v: ref JValue): ref JValue
{
	pick x := v {
	Object =>
		ks: list of ref JValue;
		for(m := x.mem; m != nil; m = tl m) {
			(k, nil) := hd m;
			ks = json->jvstring(k) :: ks;
		}
		arr := array[len ks] of ref JValue;
		i := len ks - 1;
		for(l := ks; l != nil; l = tl l)
			arr[i--] = hd l;
		return json->jvarray(arr);
	Array =>
		arr := array[len x.a] of ref JValue;
		for(i := 0; i < len x.a; i++)
			arr[i] = json->jvint(i);
		return json->jvarray(arr);
	}
	return json->jvnull();
}

evallength(v: ref JValue): ref JValue
{
	pick x := v {
	String => return json->jvint(len x.s);
	Array => return json->jvint(len x.a);
	Object => return json->jvint(len x.mem);
	Null => return json->jvint(0);
	}
	return json->jvnull();
}

jtype(v: ref JValue): string
{
	if(v == nil) return "null";
	pick x := v {
	Object => return "object";
	Array => return "array";
	String => return "string";
	Int => return "number";
	Real => return "number";
	True or False => return "boolean";
	Null => return "null";
	}
	return "null";
}

emit(ob: ref Iobuf, v: ref JValue)
{
	if(rawflag && v != nil) {
		pick s := v {
		String =>
			ob.puts(s.s + "\n");
			return;
		}
	}
	if(compactflag)
		ob.puts(v.text() + "\n");
	else
		ob.puts(pretty(v, 0) + "\n");
}

pretty(v: ref JValue, indent: int): string
{
	if(v == nil) return "null";
	pick x := v {
	Object =>
		if(x.mem == nil) return "{}";
		pad := spaces(indent + 2);
		out := "{\n";
		first := 1;
		for(m := x.mem; m != nil; m = tl m) {
			(k, mv) := hd m;
			if(!first) out += ",\n";
			first = 0;
			out += pad + json->jvstring(k).text() + ": " + pretty(mv, indent + 2);
		}
		return out + "\n" + spaces(indent) + "}";
	Array =>
		if(len x.a == 0) return "[]";
		pad := spaces(indent + 2);
		out := "[\n";
		for(i := 0; i < len x.a; i++) {
			if(i > 0) out += ",\n";
			out += pad + pretty(x.a[i], indent + 2);
		}
		return out + "\n" + spaces(indent) + "]";
	}
	return v.text();
}

spaces(n: int): string
{
	s := "";
	for(i := 0; i < n; i++)
		s[i] = ' ';
	return s;
}

splitpipe(s: string): list of string
{
	out: list of string;
	cur := "";
	inq := 0;
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(inq != 0) {
			if(c == inq) inq = 0;
			cur[len cur] = c;
			continue;
		}
		if(c == '"' || c == '\'') {
			inq = c;
			cur[len cur] = c;
			continue;
		}
		if(c == '|') {
			out = appendstr(out, cur);
			cur = "";
		} else {
			cur[len cur] = c;
		}
	}
	out = appendstr(out, cur);
	return out;
}

appendstr(l: list of string, s: string): list of string
{
	if(l == nil) return s :: nil;
	return hd l :: appendstr(tl l, s);
}

appendlist(a, b: list of ref JValue): list of ref JValue
{
	if(a == nil) return b;
	return hd a :: appendlist(tl a, b);
}

trimws(s: string): string
{
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\r' || s[i] == '\n'))
		i++;
	j := len s;
	while(j > i && (s[j-1] == ' ' || s[j-1] == '\t' || s[j-1] == '\r' || s[j-1] == '\n'))
		j--;
	return s[i:j];
}
