implement Reasoner;

#
# reasoner — Forward-chaining RDFS + Datalog fixpoint reasoner over SQLite triple(s, p, o).
#
# Built-in RDFS entailment rules:
#   rdfs2:  (p, rdfs:domain, C) & (x, p, y)             => (x, rdf:type, C)
#   rdfs3:  (p, rdfs:range, C)  & (x, p, y)             => (y, rdf:type, C)
#   rdfs5:  (p, subPropertyOf, q) & (q, subPropertyOf, r) => (p, subPropertyOf, r)
#   rdfs7:  (p, subPropertyOf, q) & (x, p, y)           => (x, q, y)
#   rdfs9:  (C, subClassOf, D)  & (x, rdf:type, C)      => (x, rdf:type, D)
#   rdfs11: (C, subClassOf, D)  & (D, subClassOf, E)    => (C, subClassOf, E)
#
# Plus custom Datalog rules in text form:
#   (?x pred ?z) :- (?x p1 ?y), (?y p2 ?z) .
#

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "string.m";
	str: String;
include "sqlite.m";
	sqlite: Sqlite;
include "sparql11.m";
	sp: Sparql11;
include "reasoner.m";

RDF_TYPE:       con "http://www.w3.org/1999/02/22-rdf-syntax-ns#type";
RDFS_SUBCLASS:  con "http://www.w3.org/2000/01/rdf-schema#subClassOf";
RDFS_SUBPROP:   con "http://www.w3.org/2000/01/rdf-schema#subPropertyOf";
RDFS_DOMAIN:    con "http://www.w3.org/2000/01/rdf-schema#domain";
RDFS_RANGE:     con "http://www.w3.org/2000/01/rdf-schema#range";

Triple: adt {
	s, p, o: string;
};

init()
{
	if(sys != nil)
		return;
	sys = load Sys Sys->PATH;
	str = load String String->PATH;
	sqlite = load Sqlite Sqlite->PATH;
	sp = load Sparql11 Sparql11->PATH;
	sp->init();
}

apply_sql_rule(db: ref Sqlite->Conn, q: string): int
{
	(st, rc) := sqlite->prepare(db, q);
	if(rc != Sqlite->OK || st == nil)
		return 0;
	derived: list of ref Triple;
	while(sqlite->step(st) == Sqlite->ROW) {
		s := sqlite->column_text(st, 0);
		p := sqlite->column_text(st, 1);
		o := sqlite->column_text(st, 2);
		if(s != nil && p != nil && o != nil)
			derived = ref Triple(s, p, o) :: derived;
	}
	sqlite->finalize(st);
	if(derived == nil)
		return 0;
	added := 0;
	for(; derived != nil; derived = tl derived) {
		t := hd derived;
		added += sp->add_triple(db, t.s, t.p, t.o);
	}
	return added;
}

run_rdfs(db: ref Sqlite->Conn): (int, int)
{
	init();
	sp->ensure_db(db);
	total := 0;
	rounds := 0;
	for(;;) {
		rounds++;
		delta := 0;
		# rdfs11: transitive subClassOf
		delta += apply_sql_rule(db, sprint(
			"SELECT a.s, '%s', b.o FROM triple a JOIN triple b ON a.o = b.s " +
			"WHERE a.p = '%s' AND b.p = '%s' AND a.s != b.o",
			RDFS_SUBCLASS, RDFS_SUBCLASS, RDFS_SUBCLASS));
		# rdfs5: transitive subPropertyOf
		delta += apply_sql_rule(db, sprint(
			"SELECT a.s, '%s', b.o FROM triple a JOIN triple b ON a.o = b.s " +
			"WHERE a.p = '%s' AND b.p = '%s' AND a.s != b.o",
			RDFS_SUBPROP, RDFS_SUBPROP, RDFS_SUBPROP));
		# rdfs9: subClassOf inheritance of rdf:type
		delta += apply_sql_rule(db, sprint(
			"SELECT x.s, '%s', c.o FROM triple x JOIN triple c ON x.o = c.s " +
			"WHERE x.p = '%s' AND c.p = '%s'",
			RDF_TYPE, RDF_TYPE, RDFS_SUBCLASS));
		# rdfs7: subPropertyOf propagation
		delta += apply_sql_rule(db, sprint(
			"SELECT x.s, sp.o, x.o FROM triple x JOIN triple sp ON x.p = sp.s " +
			"WHERE sp.p = '%s'",
			RDFS_SUBPROP));
		# rdfs2: domain entailment
		delta += apply_sql_rule(db, sprint(
			"SELECT x.s, '%s', d.o FROM triple x JOIN triple d ON x.p = d.s " +
			"WHERE d.p = '%s'",
			RDF_TYPE, RDFS_DOMAIN));
		# rdfs3: range entailment
		delta += apply_sql_rule(db, sprint(
			"SELECT x.o, '%s', r.o FROM triple x JOIN triple r ON x.p = r.s " +
			"WHERE r.p = '%s'",
			RDF_TYPE, RDFS_RANGE));
		total += delta;
		if(delta == 0 || rounds >= 32)
			break;
	}
	return (total, rounds);
}

# Custom Datalog rule evaluator:
# Format per line:  s_head p_head o_head :- SELECT_WHERE_BODY
# Example:  ?x http://ex/related ?z :- ?x http://ex/linksTo ?y . ?y http://ex/linksTo ?z
run_rules(db: ref Sqlite->Conn, rules_text: string): (int, int)
{
	init();
	(total, rounds) := run_rdfs(db);
	if(rules_text == nil || rules_text == "")
		return (total, rounds);

	(nil, lines) := sys->tokenize(rules_text, "\n\r");
	for(rround := 0; rround < 16; rround++) {
		delta := 0;
		for(ll := lines; ll != nil; ll = tl ll) {
			ln := hd ll;
			if(len ln == 0 || ln[0] == '#')
				continue;
			(head, body) := str->splitstrl(ln, ":-");
			if(len body < 2)
				continue;
			body = body[2:];
			(nt, htoks) := sys->tokenize(head, " \t()");
			if(nt < 3)
				continue;
			hs := hd htoks;
			hp := hd tl htoks;
			ho := hd tl tl htoks;
			# Collect vars from head for SELECT
			sel := "";
			if(len hs > 1 && hs[0] == '?') sel += " " + hs;
			if(len hp > 1 && hp[0] == '?') sel += " " + hp;
			if(len ho > 1 && ho[0] == '?') sel += " " + ho;
			if(sel == "")
				continue;
			q := sprint("SELECT DISTINCT%s WHERE { %s }", sel, body);
			(res, err) := sp->exec(db, q);
			if(err != nil || res == "")
				continue;
			(nil, rlines) := sys->tokenize(res, "\n");
			if(rlines == nil)
				continue;
			(nil, hdrs) := sys->tokenize(hd rlines, "\t");
			harr := array[len hdrs] of string;
			hi := 0;
			for(; hdrs != nil; hdrs = tl hdrs)
				harr[hi++] = hd hdrs;
			for(rlines = tl rlines; rlines != nil; rlines = tl rlines) {
				(nil, vals) := sys->tokenize(hd rlines, "\t");
				varr := array[len vals] of string;
				vi := 0;
				for(; vals != nil; vals = tl vals)
					varr[vi++] = hd vals;
				sv := resolve_head(hs, harr, varr);
				pv := resolve_head(hp, harr, varr);
				ov := resolve_head(ho, harr, varr);
				if(sv != "" && pv != "" && ov != "")
					delta += sp->add_triple(db, sv, pv, ov);
			}
		}
		total += delta;
		rounds++;
		if(delta == 0)
			break;
	}
	return (total, rounds);
}

resolve_head(tok: string, hdrs, vals: array of string): string
{
	if(len tok > 1 && tok[0] == '?') {
		for(i := 0; i < len hdrs && i < len vals; i++)
			if(hdrs[i] == tok)
				return vals[i];
		return "";
	}
	if(len tok >= 2 && tok[0] == '<' && tok[len tok - 1] == '>')
		return tok[1:len tok - 1];
	return tok;
}
