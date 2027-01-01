implement Yaml;

#
# yaml — Clean YAML subset & Obsidian frontmatter parser for Inferno.
#
# Handles:
#   - `---` ... `---` frontmatter extraction from Markdown documents
#   - Key-value scalars (`key: value`, quoted strings `"..."` / `'...'`)
#   - Block sequences (`key:\n  - item1\n  - item2`)
#   - Inline flow sequences (`tags: [a, b, c]`)
#   - Comments (`# ...`) and blank lines
#

include "sys.m";
	sys: Sys;
include "yaml.m";

init()
{
	sys = load Sys Sys->PATH;
}

frontmatter(md: string): (list of ref Prop, string)
{
	if(len md < 4)
		return (nil, md);
	(first, rest) := splitline(md);
	if(trimws(first) != "---")
		return (nil, md);
	fm := "";
	while(len rest > 0) {
		(ln, nxt) := splitline(rest);
		t := trimws(ln);
		if(t == "---" || t == "...")
			return (parse(fm), nxt);
		fm += ln + "\n";
		rest = nxt;
	}
	return (nil, md);
}

parse(text: string): list of ref Prop
{
	props: list of ref Prop;
	cur: ref Prop;
	rest := text;

	while(len rest > 0) {
		(raw, nxt) := splitline(rest);
		rest = nxt;
		line := stripcomment(raw);
		t := trimws(line);
		if(t == "" || t == "---" || t == "...")
			continue;

		# Block sequence item under current key: `  - value`
		if(cur != nil && len t >= 2 && t[0] == '-' && (t[1] == ' ' || t[1] == '\t')) {
			v := unquote(trimws(t[2:]));
			if(v != "")
				cur.vals = appendstr(cur.vals, v);
			continue;
		}

		# Top-level or indented `key: value`
		col := findcolon(line);
		if(col <= 0)
			continue;
		key := trimws(line[:col]);
		if(key == "")
			continue;
		valstr := trimws(line[col+1:]);
		cur = ref Prop(key, nil);
		if(valstr != "") {
			if(len valstr >= 2 && valstr[0] == '[' && valstr[len valstr - 1] == ']') {
				inner := valstr[1:len valstr - 1];
				cur.vals = splitflow(inner);
			} else {
				cur.vals = unquote(valstr) :: nil;
			}
		}
		props = cur :: props;
	}

	# Reverse to preserve source order
	out: list of ref Prop;
	for(l := props; l != nil; l = tl l)
		out = hd l :: out;
	return out;
}

get(props: list of ref Prop, key: string): list of string
{
	for(l := props; l != nil; l = tl l) {
		p := hd l;
		if(p.key == key)
			return p.vals;
	}
	return nil;
}

getone(props: list of ref Prop, key: string): string
{
	vs := get(props, key);
	if(vs == nil)
		return "";
	return hd vs;
}

# --- Helpers ------------------------------------------------------------

appendstr(l: list of string, v: string): list of string
{
	if(l == nil)
		return v :: nil;
	return hd l :: appendstr(tl l, v);
}

splitflow(s: string): list of string
{
	out: list of string;
	cur := "";
	inq := 0;
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(inq != 0) {
			if(c == inq) inq = 0;
			else cur[len cur] = c;
			continue;
		}
		if(c == '"' || c == '\'') {
			inq = c;
			continue;
		}
		if(c == ',') {
			v := unquote(trimws(cur));
			if(v != "")
				out = appendstr(out, v);
			cur = "";
		} else {
			cur[len cur] = c;
		}
	}
	v := unquote(trimws(cur));
	if(v != "")
		out = appendstr(out, v);
	return out;
}

findcolon(s: string): int
{
	inq := 0;
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(inq != 0) {
			if(c == inq) inq = 0;
			continue;
		}
		if(c == '"' || c == '\'') {
			inq = c;
			continue;
		}
		if(c == ':' && (i+1 == len s || s[i+1] == ' ' || s[i+1] == '\t' || s[i+1] == '\r'))
			return i;
	}
	return -1;
}

stripcomment(s: string): string
{
	inq := 0;
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(inq != 0) {
			if(c == inq) inq = 0;
			continue;
		}
		if(c == '"' || c == '\'') {
			inq = c;
			continue;
		}
		if(c == '#' && (i == 0 || s[i-1] == ' ' || s[i-1] == '\t'))
			return s[:i];
	}
	return s;
}

unquote(s: string): string
{
	n := len s;
	if(n >= 2 && ((s[0] == '"' && s[n-1] == '"') || (s[0] == '\'' && s[n-1] == '\'')))
		return s[1:n-1];
	return s;
}

splitline(s: string): (string, string)
{
	for(i := 0; i < len s; i++)
		if(s[i] == '\n') {
			ln := s[:i];
			if(len ln > 0 && ln[len ln - 1] == '\r')
				ln = ln[:len ln - 1];
			return (ln, s[i+1:]);
		}
	return (s, "");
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
