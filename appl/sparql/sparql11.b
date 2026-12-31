implement Sparql11;

#
# sparql11 — SPARQL 1.1 subset engine backed by SQLite3 ($Sqlite) triple(s, p, o).
#
# Supports:
#   - PREFIX pfx: <iri>
#   - INSERT DATA { s p o . ... }
#   - SELECT [DISTINCT] ?vars | * | (COUNT(?v) AS ?alias)
#   - WHERE { triple patterns ... OPTIONAL { ... } FILTER (...) }
#   - FILTER: =, !=, <, <=, >, >=, CONTAINS(?x, "sub"), REGEX(?x, "pat")
#   - GROUP BY ?var
#   - ORDER BY [ASC|DESC](?var)
#   - LIMIT <n>
#
# Can be used both as a Limbo library (Sparql11->exec) and CLI:
#   sparql11 <dbpath> <query-or-file>
#

include "sys.m";
	sys: Sys;
	print, sprint: import sys;
include "draw.m";
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "string.m";
	str: String;
include "regex.m";
	regex: Regex;
include "sqlite.m";
	sqlite: Sqlite;
include "sparql11.m";

RDF_TYPE: con "http://www.w3.org/1999/02/22-rdf-syntax-ns#type";

Prefix: adt {
	name: string;
	iri:  string;
};

Pat: adt {
	s, p, o: string;
};

Filter: adt {
	kind: string;	# "=", "!=", "<", "<=", ">", ">=", "contains", "regex"
	lhs:  string;
	rhs:  string;
};

ProjItem: adt {
	var:    string;	# "?x" or "*"
	alias:  string;
	is_cnt: int;
};

Row: adt {
	keys: array of string;
	vals: array of string;
};

init()
{
	if(sys != nil)
		return;
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	str = load String String->PATH;
	regex = load Regex Regex->PATH;
	sqlite = load Sqlite Sqlite->PATH;
}

exec_sql(db: ref Sqlite->Conn, q: string): int
{
	(st, rc) := sqlite->prepare(db, q);
	if(rc != Sqlite->OK || st == nil)
		return rc;
	rc = sqlite->step(st);
	sqlite->finalize(st);
	return rc;
}

ensure_db(db: ref Sqlite->Conn)
{
	init();
	exec_sql(db, "CREATE TABLE IF NOT EXISTS triple (s TEXT, p TEXT, o TEXT)");
	exec_sql(db, "CREATE INDEX IF NOT EXISTS sidx ON triple(s)");
	exec_sql(db, "CREATE INDEX IF NOT EXISTS pidx ON triple(p)");
	exec_sql(db, "CREATE INDEX IF NOT EXISTS oidx ON triple(o)");
}

add_triple(db: ref Sqlite->Conn, s, p, o: string): int
{
	init();
	# Deduplicate before insert
	(chk, rc) := sqlite->prepare(db, "SELECT 1 FROM triple WHERE s=? AND p=? AND o=? LIMIT 1");
	if(rc == Sqlite->OK && chk != nil) {
		sqlite->bind_text(chk, 1, s);
		sqlite->bind_text(chk, 2, p);
		sqlite->bind_text(chk, 3, o);
		exists := (sqlite->step(chk) == Sqlite->ROW);
		sqlite->finalize(chk);
		if(exists)
			return 0;
	}
	(st, rc2) := sqlite->prepare(db, "INSERT INTO triple (s, p, o) VALUES (?, ?, ?)");
	if(rc2 != Sqlite->OK || st == nil)
		return 0;
	sqlite->bind_text(st, 1, s);
	sqlite->bind_text(st, 2, p);
	sqlite->bind_text(st, 3, o);
	sqlite->step(st);
	sqlite->finalize(st);
	return 1;
}

# --- Tokenizer ----------------------------------------------------------

is_ws(c: int): int
{
	return c == ' ' || c == '\t' || c == '\n' || c == '\r';
}

tokenize_sparql(src: string): array of string
{
	toks: list of string;
	n := len src;
	i := 0;
	while(i < n) {
		c := src[i];
		if(is_ws(c)) {
			i++;
			continue;
		}
		# Comment to end of line
		if(c == '#') {
			while(i < n && src[i] != '\n') i++;
			continue;
		}
		# IRI <...>
		if(c == '<') {
			# Check if '<=' or '<' comparison operator (whitespace or digit/var after)
			if(i + 1 < n && src[i + 1] == '=') {
				toks = "<=" :: toks;
				i += 2;
				continue;
			}
			# Look ahead for closing '>' without whitespace
			j := i + 1;
			is_iri := 0;
			while(j < n && !is_ws(src[j]) && src[j] != '>')
				j++;
			if(j < n && src[j] == '>' && j > i + 1)
				is_iri = 1;
			if(is_iri) {
				toks = src[i:j+1] :: toks;
				i = j + 1;
				continue;
			}
			toks = "<" :: toks;
			i++;
			continue;
		}
		if(c == '>') {
			if(i + 1 < n && src[i + 1] == '=') {
				toks = ">=" :: toks;
				i += 2;
			} else {
				toks = ">" :: toks;
				i++;
			}
			continue;
		}
		if(c == '!' && i + 1 < n && src[i + 1] == '=') {
			toks = "!=" :: toks;
			i += 2;
			continue;
		}
		# Quoted string literal "..." or '...'
		if(c == '"' || c == '\'') {
			q := c;
			j := i + 1;
			s := "";
			s[0] = q;
			while(j < n && src[j] != q) {
				if(src[j] == '\\' && j + 1 < n) {
					j++;
					case src[j] {
					'n' =>	s[len s] = '\n';
					't' =>	s[len s] = '\t';
					* =>	s[len s] = src[j];
					}
				} else {
					s[len s] = src[j];
				}
				j++;
			}
			s[len s] = q;
			if(j < n) j++;
			toks = s :: toks;
			i = j;
			continue;
		}
		# Single-char punctuation
		if(c == '{' || c == '}' || c == '(' || c == ')' || c == ',' || c == ';' || c == '=' || c == '*') {
			toks = src[i:i+1] :: toks;
			i++;
			continue;
		}
		# Standalone '.' separator (only when followed by ws, EOF, or '}')
		if(c == '.' && (i + 1 >= n || is_ws(src[i + 1]) || src[i + 1] == '}' || src[i + 1] == ';')) {
			toks = "." :: toks;
			i++;
			continue;
		}
		# Word / variable / prefixed name / number
		j := i;
		while(j < n && !is_ws(src[j]) &&
			src[j] != '{' && src[j] != '}' && src[j] != '(' && src[j] != ')' &&
			src[j] != ',' && src[j] != ';' && src[j] != '=' && src[j] != '<' && src[j] != '>') {
			if(src[j] == '.' && (j + 1 >= n || is_ws(src[j + 1]) || src[j + 1] == '}' || src[j + 1] == ';'))
				break;
			j++;
		}
		toks = src[i:j] :: toks;
		i = j;
	}
	arr := array[len toks] of string;
	for(k := len toks - 1; k >= 0; k--) {
		arr[k] = hd toks;
		toks = tl toks;
	}
	return arr;
}

is_var(t: string): int
{
	return len t > 1 && (t[0] == '?' || t[0] == '$');
}

expand_term(t: string, pfxs: list of ref Prefix): string
{
	if(t == "a")
		return RDF_TYPE;
	if(len t >= 2 && t[0] == '<' && t[len t - 1] == '>')
		return t[1:len t - 1];
	if(len t >= 2 && ((t[0] == '"' && t[len t - 1] == '"') || (t[0] == '\'' && t[len t - 1] == '\'')))
		return t[1:len t - 1];
	if(is_var(t))
		return t;
	# Prefixed name pfx:local
	(pre, rest) := str->splitstrl(t, ":");
	if(len rest > 0 && rest[0] == ':') {
		local := rest[1:];
		for(pl := pfxs; pl != nil; pl = tl pl) {
			if((hd pl).name == pre)
				return (hd pl).iri + local;
		}
	}
	return t;
}

default_prefixes(): list of ref Prefix
{
	return ref Prefix("rdf", "http://www.w3.org/1999/02/22-rdf-syntax-ns#") ::
		ref Prefix("rdfs", "http://www.w3.org/2000/01/rdf-schema#") ::
		ref Prefix("owl", "http://www.w3.org/2002/07/owl#") ::
		ref Prefix("vault", "http://inferno.local/vault#") ::
		ref Prefix("ex", "http://example.org/") :: nil;
}

# --- Row Binding Helpers ------------------------------------------------

row_get(r: ref Row, k: string): (string, int)
{
	for(i := 0; i < len r.keys; i++)
		if(r.keys[i] == k)
			return (r.vals[i], 1);
	return ("", 0);
}

row_extend(r: ref Row, k, v: string): ref Row
{
	(cur, ok) := row_get(r, k);
	if(ok) {
		if(cur == v)
			return r;
		return nil;
	}
	n := len r.keys;
	nk := array[n + 1] of string;
	nv := array[n + 1] of string;
	nk[0:] = r.keys;
	nv[0:] = r.vals;
	nk[n] = k;
	nv[n] = v;
	return ref Row(nk, nv);
}

empty_row(): ref Row
{
	return ref Row(array[0] of string, array[0] of string);
}

# Match one triple pattern against SQLite given an existing binding row
match_pattern(db: ref Sqlite->Conn, p: ref Pat, r: ref Row): list of ref Row
{
	s := p.s;
	pr := p.p;
	o := p.o;
	s_bound := !is_var(s);
	p_bound := !is_var(pr);
	o_bound := !is_var(o);

	if(!s_bound) {
		(sv, ok) := row_get(r, s);
		if(ok) { s = sv; s_bound = 1; }
	}
	if(!p_bound) {
		(pv, ok) := row_get(r, pr);
		if(ok) { pr = pv; p_bound = 1; }
	}
	if(!o_bound) {
		(ov, ok) := row_get(r, o);
		if(ok) { o = ov; o_bound = 1; }
	}

	sql := "SELECT s, p, o FROM triple";
	conds := "";
	bvals: list of string;
	if(s_bound) {
		conds = "s=?";
		bvals = s :: bvals;
	}
	if(p_bound) {
		if(conds != "") conds += " AND ";
		conds += "p=?";
		bvals = pr :: bvals;
	}
	if(o_bound) {
		if(conds != "") conds += " AND ";
		conds += "o=?";
		bvals = o :: bvals;
	}
	if(conds != "")
		sql += " WHERE " + conds;

	(st, rc) := sqlite->prepare(db, sql);
	if(rc != Sqlite->OK || st == nil)
		return nil;

	# Reverse bvals to bind in 1..N order
	rev: list of string;
	for(; bvals != nil; bvals = tl bvals)
		rev = hd bvals :: rev;
	bi := 1;
	for(; rev != nil; rev = tl rev)
		sqlite->bind_text(st, bi++, hd rev);

	out: list of ref Row;
	while(sqlite->step(st) == Sqlite->ROW) {
		sv := sqlite->column_text(st, 0);
		pv := sqlite->column_text(st, 1);
		ov := sqlite->column_text(st, 2);
		if(sv == nil) sv = "";
		if(pv == nil) pv = "";
		if(ov == nil) ov = "";
		nr := r;
		if(is_var(p.s))
			nr = row_extend(nr, p.s, sv);
		if(nr != nil && is_var(p.p))
			nr = row_extend(nr, p.p, pv);
		if(nr != nil && is_var(p.o))
			nr = row_extend(nr, p.o, ov);
		if(nr != nil)
			out = nr :: out;
	}
	sqlite->finalize(st);
	return out;
}

join_patterns(db: ref Sqlite->Conn, rows: list of ref Row, pats: list of ref Pat): list of ref Row
{
	cur := rows;
	for(; pats != nil; pats = tl pats) {
		pat := hd pats;
		nxt: list of ref Row;
		for(rl := cur; rl != nil; rl = tl rl) {
			ms := match_pattern(db, pat, hd rl);
			for(; ms != nil; ms = tl ms)
				nxt = hd ms :: nxt;
		}
		cur = nxt;
		if(cur == nil)
			break;
	}
	return cur;
}

eval_val(r: ref Row, tok: string, pfxs: list of ref Prefix): string
{
	if(is_var(tok)) {
		(v, nil) := row_get(r, tok);
		return v;
	}
	return expand_term(tok, pfxs);
}

is_num(s: string): int
{
	if(len s == 0)
		return 0;
	i := 0;
	if(s[0] == '-' || s[0] == '+') i++;
	if(i >= len s) return 0;
	dots := 0;
	for(; i < len s; i++) {
		if(s[i] == '.') {
			dots++;
			if(dots > 1) return 0;
		} else if(s[i] < '0' || s[i] > '9') {
			return 0;
		}
	}
	return 1;
}

eval_filter(f: ref Filter, r: ref Row, pfxs: list of ref Prefix): int
{
	lv := eval_val(r, f.lhs, pfxs);
	rv := eval_val(r, f.rhs, pfxs);
	case f.kind {
	"=" =>
		if(is_num(lv) && is_num(rv)) return real lv == real rv;
		return lv == rv;
	"!=" =>
		if(is_num(lv) && is_num(rv)) return real lv != real rv;
		return lv != rv;
	"<" =>
		if(is_num(lv) && is_num(rv)) return real lv < real rv;
		return lv < rv;
	"<=" =>
		if(is_num(lv) && is_num(rv)) return real lv <= real rv;
		return lv <= rv;
	">" =>
		if(is_num(lv) && is_num(rv)) return real lv > real rv;
		return lv > rv;
	">=" =>
		if(is_num(lv) && is_num(rv)) return real lv >= real rv;
		return lv >= rv;
	"contains" =>
		ll := str->tolower(lv);
		rl := str->tolower(rv);
		(l, rr) := str->splitstrl(ll, rl);
		return len rr > 0 || l != ll;
	"regex" =>
		(re, err) := regex->compile(rv, 0);
		if(err != nil || re == nil)
			return 0;
		return regex->execute(re, lv) != nil;
	}
	return 1;
}

# Parse triple patterns up to '}'
parse_triples(toks: array of string, pos: int, pfxs: list of ref Prefix): (list of ref Pat, int, string)
{
	pats: list of ref Pat;
	n := len toks;
	while(pos < n && toks[pos] != "}") {
		up := str->toupper(toks[pos]);
		if(up == "OPTIONAL" || up == "FILTER")
			break;
		if(pos + 2 >= n)
			return (nil, pos, "incomplete triple pattern");
		s := expand_term(toks[pos], pfxs);
		p := expand_term(toks[pos + 1], pfxs);
		o := expand_term(toks[pos + 2], pfxs);
		pos += 3;
		pats = ref Pat(s, p, o) :: pats;
		# Handle ';' (same subject) and ',' (same subject+predicate) and '.'
		while(pos < n && (toks[pos] == ";" || toks[pos] == ",")) {
			sep := toks[pos++];
			if(pos >= n || toks[pos] == "}" || toks[pos] == ".")
				break;
			if(sep == ";") {
				if(pos + 1 >= n)
					return (nil, pos, "incomplete ';' triple");
				p = expand_term(toks[pos], pfxs);
				o = expand_term(toks[pos + 1], pfxs);
				pos += 2;
				pats = ref Pat(s, p, o) :: pats;
			} else {
				o = expand_term(toks[pos++], pfxs);
				pats = ref Pat(s, p, o) :: pats;
			}
		}
		if(pos < n && toks[pos] == ".")
			pos++;
	}
	rev: list of ref Pat;
	for(; pats != nil; pats = tl pats)
		rev = hd pats :: rev;
	return (rev, pos, nil);
}

exec(db: ref Sqlite->Conn, query: string): (string, string)
{
	init();
	ensure_db(db);
	toks := tokenize_sparql(query);
	n := len toks;
	if(n == 0)
		return ("", "empty query");

	pfxs := default_prefixes();
	pos := 0;

	# 1. Parse PREFIX declarations
	while(pos < n && str->toupper(toks[pos]) == "PREFIX") {
		if(pos + 2 >= n)
			return ("", "bad PREFIX");
		pnm := toks[pos + 1];
		if(len pnm > 0 && pnm[len pnm - 1] == ':')
			pnm = pnm[:len pnm - 1];
		iri := expand_term(toks[pos + 2], nil);
		pfxs = ref Prefix(pnm, iri) :: pfxs;
		pos += 3;
	}
	if(pos >= n)
		return ("", "missing query verb");

	verb := str->toupper(toks[pos++]);

	# 2. INSERT DATA { ... }
	if(verb == "INSERT") {
		if(pos < n && str->toupper(toks[pos]) == "DATA")
			pos++;
		if(pos >= n || toks[pos] != "{")
			return ("", "INSERT DATA expects '{'");
		pos++;
		(pats, npos, perr) := parse_triples(toks, pos, pfxs);
		if(perr != nil)
			return ("", perr);
		pos = npos;
		exec_sql(db, "BEGIN");
		added := 0;
		for(; pats != nil; pats = tl pats) {
			pt := hd pats;
			added += add_triple(db, pt.s, pt.p, pt.o);
		}
		exec_sql(db, "COMMIT");
		return (sprint("inserted %d triples\n", added), nil);
	}

	if(verb != "SELECT")
		return ("", "unsupported SPARQL verb: " + verb);

	# 3. SELECT [DISTINCT] projection list
	distinct := 0;
	if(pos < n && str->toupper(toks[pos]) == "DISTINCT") {
		distinct = 1;
		pos++;
	}
	projs: list of ref ProjItem;
	while(pos < n && str->toupper(toks[pos]) != "WHERE" && toks[pos] != "{") {
		if(toks[pos] == "*") {
			projs = ref ProjItem("*", "*", 0) :: projs;
			pos++;
		} else if(toks[pos] == "(") {
			# (COUNT(?x) AS ?c)
			pos++;
			if(pos < n && str->toupper(toks[pos]) == "COUNT") {
				pos++;
				if(pos < n && toks[pos] == "(") pos++;
				v := "*";
				if(pos < n && toks[pos] != ")") v = toks[pos++];
				if(pos < n && toks[pos] == ")") pos++;
				al := "?count";
				if(pos + 1 < n && str->toupper(toks[pos]) == "AS") {
					pos++;
					al = toks[pos++];
				}
				if(pos < n && toks[pos] == ")") pos++;
				projs = ref ProjItem(v, al, 1) :: projs;
			} else {
				while(pos < n && toks[pos] != ")") pos++;
				if(pos < n) pos++;
			}
		} else if(is_var(toks[pos])) {
			projs = ref ProjItem(toks[pos], toks[pos], 0) :: projs;
			pos++;
		} else {
			pos++;
		}
	}
	revp: list of ref ProjItem;
	for(; projs != nil; projs = tl projs)
		revp = hd projs :: revp;
	projs = revp;
	if(projs == nil)
		projs = ref ProjItem("*", "*", 0) :: nil;

	if(pos < n && str->toupper(toks[pos]) == "WHERE")
		pos++;
	if(pos >= n || toks[pos] != "{")
		return ("", "expected '{' after WHERE");
	pos++;

	# 4. Parse WHERE body: triple patterns, OPTIONAL { ... }, FILTER (...)
	main_pats: list of ref Pat;
	opt_blocks: list of list of ref Pat;
	filters: list of ref Filter;

	while(pos < n && toks[pos] != "}") {
		up := str->toupper(toks[pos]);
		if(up == "OPTIONAL") {
			pos++;
			if(pos >= n || toks[pos] != "{")
				return ("", "expected '{' after OPTIONAL");
			pos++;
			(opats, npos, oerr) := parse_triples(toks, pos, pfxs);
			if(oerr != nil)
				return ("", oerr);
			pos = npos;
			if(pos < n && toks[pos] == "}")
				pos++;
			if(pos < n && toks[pos] == ".")
				pos++;
			opt_blocks = opats :: opt_blocks;
		} else if(up == "FILTER") {
			pos++;
			if(pos < n && toks[pos] == "(") pos++;
			if(pos < n && (str->toupper(toks[pos]) == "REGEX" || str->toupper(toks[pos]) == "CONTAINS")) {
				fnm := str->tolower(toks[pos++]);
				if(pos < n && toks[pos] == "(") pos++;
				lhs := "";
				rhs := "";
				if(pos < n) lhs = toks[pos++];
				if(pos < n && toks[pos] == ",") pos++;
				if(pos < n) rhs = toks[pos++];
				if(pos < n && toks[pos] == ")") pos++;
				filters = ref Filter(fnm, lhs, rhs) :: filters;
			} else if(pos + 2 < n) {
				lhs := toks[pos++];
				op := toks[pos++];
				rhs := toks[pos++];
				filters = ref Filter(op, lhs, rhs) :: filters;
			}
			if(pos < n && toks[pos] == ")") pos++;
			if(pos < n && toks[pos] == ".") pos++;
		} else {
			(tpats, npos, terr) := parse_triples(toks, pos, pfxs);
			if(terr != nil)
				return ("", terr);
			pos = npos;
			for(; tpats != nil; tpats = tl tpats)
				main_pats = hd tpats :: main_pats;
		}
	}
	if(pos < n && toks[pos] == "}")
		pos++;

	# Reverse main_pats, opt_blocks, filters
	rmp: list of ref Pat;
	for(; main_pats != nil; main_pats = tl main_pats)
		rmp = hd main_pats :: rmp;
	main_pats = rmp;

	rob: list of list of ref Pat;
	for(; opt_blocks != nil; opt_blocks = tl opt_blocks)
		rob = hd opt_blocks :: rob;
	opt_blocks = rob;

	# 5. Parse modifiers: GROUP BY, ORDER BY, LIMIT
	groupby := "";
	orderby := "";
	orderdesc := 0;
	limit := -1;

	while(pos < n) {
		up := str->toupper(toks[pos++]);
		if(up == "GROUP") {
			if(pos < n && str->toupper(toks[pos]) == "BY") pos++;
			if(pos < n) groupby = toks[pos++];
		} else if(up == "ORDER") {
			if(pos < n && str->toupper(toks[pos]) == "BY") pos++;
			if(pos < n) {
				ou := str->toupper(toks[pos]);
				if(ou == "DESC" || ou == "ASC") {
					orderdesc = (ou == "DESC");
					pos++;
					if(pos < n && toks[pos] == "(") pos++;
					if(pos < n) orderby = toks[pos++];
					if(pos < n && toks[pos] == ")") pos++;
				} else {
					orderby = toks[pos++];
				}
			}
		} else if(up == "LIMIT") {
			if(pos < n) limit = int toks[pos++];
		}
	}

	# 6. Execute joins
	rows := join_patterns(db, empty_row() :: nil, main_pats);

	# Apply OPTIONAL blocks (left outer join)
	for(ob := opt_blocks; ob != nil; ob = tl ob) {
		opats := hd ob;
		nxt: list of ref Row;
		for(rl := rows; rl != nil; rl = tl rl) {
			r := hd rl;
			ms := join_patterns(db, r :: nil, opats);
			if(ms == nil)
				nxt = r :: nxt;
			else
				for(; ms != nil; ms = tl ms)
					nxt = hd ms :: nxt;
		}
		rows = nxt;
	}

	# Apply FILTERs
	if(filters != nil) {
		kept: list of ref Row;
		for(rl := rows; rl != nil; rl = tl rl) {
			r := hd rl;
			ok := 1;
			for(fl := filters; fl != nil; fl = tl fl) {
				if(!eval_filter(hd fl, r, pfxs)) {
					ok = 0;
					break;
				}
			}
			if(ok)
				kept = r :: kept;
		}
		rows = kept;
	}

	# 7. GROUP BY / COUNT aggregation if requested
	has_agg := 0;
	for(pl := projs; pl != nil; pl = tl pl)
		if((hd pl).is_cnt)
			has_agg = 1;

	if(has_agg || groupby != "") {
		# Group rows by groupby value (or single group "" if no GROUP BY)
		gkeys: array of string = array[64] of string;
		gcnts: array of int = array[64] of int;
		ng := 0;
		for(rl := rows; rl != nil; rl = tl rl) {
			gk := "";
			if(groupby != "")
				(gk, nil) = row_get(hd rl, groupby);
			found := -1;
			for(i := 0; i < ng; i++)
				if(gkeys[i] == gk) {
					found = i;
					break;
				}
			if(found < 0) {
				if(ng >= len gkeys) {
					nk := array[len gkeys * 2] of string;
					nc := array[len gcnts * 2] of int;
					nk[0:] = gkeys;
					nc[0:] = gcnts;
					gkeys = nk;
					gcnts = nc;
				}
				found = ng++;
				gkeys[found] = gk;
				gcnts[found] = 0;
			}
			gcnts[found]++;
		}
		# Rebuild rows with grouped key + count alias
		nrows: list of ref Row;
		for(i := 0; i < ng; i++) {
			nr := empty_row();
			if(groupby != "")
				nr = row_extend(nr, groupby, gkeys[i]);
			for(pl = projs; pl != nil; pl = tl pl)
				if((hd pl).is_cnt)
					nr = row_extend(nr, (hd pl).alias, string gcnts[i]);
			nrows = nr :: nrows;
		}
		rows = nrows;
	}

	# 8. Resolve '*' projection into concrete columns
	cols: list of string;
	if((hd projs).var == "*") {
		if(rows != nil) {
			r0 := hd rows;
			for(i := 0; i < len r0.keys; i++)
				cols = r0.keys[i] :: cols;
			rc: list of string;
			for(; cols != nil; cols = tl cols)
				rc = hd cols :: rc;
			cols = rc;
		}
	} else {
		for(pl2 := projs; pl2 != nil; pl2 = tl pl2)
			cols = (hd pl2).alias :: cols;
		rc: list of string;
		for(; cols != nil; cols = tl cols)
			rc = hd cols :: rc;
		cols = rc;
	}

	# Convert rows to array for ORDER BY / DISTINCT / LIMIT
	rarr := array[len rows] of ref Row;
	ri := 0;
	for(rl := rows; rl != nil; rl = tl rl)
		rarr[ri++] = hd rl;

	if(orderby != "" && len rarr > 1) {
		# Insertion sort by orderby
		for(i := 1; i < len rarr; i++) {
			cur := rarr[i];
			(cv, nil) := row_get(cur, orderby);
			j := i - 1;
			while(j >= 0) {
				(jv, nil) := row_get(rarr[j], orderby);
				cmp := 0;
				if(is_num(jv) && is_num(cv)) {
					if(real jv > real cv) cmp = 1;
					else if(real jv < real cv) cmp = -1;
				} else {
					if(jv > cv) cmp = 1;
					else if(jv < cv) cmp = -1;
				}
				if((!orderdesc && cmp > 0) || (orderdesc && cmp < 0)) {
					rarr[j + 1] = rarr[j];
					j--;
				} else {
					break;
				}
			}
			rarr[j + 1] = cur;
		}
	}

	# Format TSV output with header
	out := "";
	hdr := "";
	for(cl := cols; cl != nil; cl = tl cl) {
		if(hdr != "") hdr += "\t";
		hdr += hd cl;
	}
	if(hdr != "")
		out += hdr + "\n";

	seen: list of string;
	emitted := 0;
	for(i := 0; i < len rarr; i++) {
		if(limit >= 0 && emitted >= limit)
			break;
		line := "";
		first := 1;
		for(cl2 := cols; cl2 != nil; cl2 = tl cl2) {
			if(!first) line += "\t";
			first = 0;
			(v, nil) := row_get(rarr[i], hd cl2);
			line += v;
		}
		if(distinct) {
			dup := 0;
			for(sl := seen; sl != nil; sl = tl sl)
				if(hd sl == line) { dup = 1; break; }
			if(dup)
				continue;
			seen = line :: seen;
		}
		out += line + "\n";
		emitted++;
	}
	return (out, nil);
}
