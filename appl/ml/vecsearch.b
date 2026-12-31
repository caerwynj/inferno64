implement Vecsearch;

#
# vecsearch — Vector similarity & SQLite float32 BLOB semantic memory search.
#
# Stores L2-normalized float32 embeddings as SQLite BLOBs (compatible with
# obsidian.db `notes` and claw.db `turns`) and performs fast cosine top-K search
# using Inferno's native $Math (export_real32, import_real32, dot, norm2).
#
# Usage:
#   vecsearch test
#   vecsearch index [-d dim] <dbpath>
#   vecsearch search [-k topk] [-d dim] <dbpath> <query...>
#

include "sys.m";
	sys: Sys;
	sprint, print: import sys;
include "draw.m";
include "math.m";
	math: Math;
include "string.m";
	str: String;
include "arg.m";
	arg: Arg;
include "sqlite.m";
	sqlite: Sqlite;

Vecsearch: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

DEFAULT_DIM: con 128;

Hit: adt {
	id:    int;
	score: real;
	title: string;
	extra: string;
};

l2_normalize(v: array of real): array of real
{
	n := math->norm2(v);
	out := array[len v] of real;
	if(n <= 1e-12) {
		for(i := 0; i < len v; i++)
			out[i] = 0.0;
		return out;
	}
	inv := 1.0 / n;
	for(i := 0; i < len v; i++)
		out[i] = v[i] * inv;
	return out;
}

cosine(a, b: array of real): real
{
	if(len a != len b || len a == 0)
		return 0.0;
	na := math->norm2(a);
	nb := math->norm2(b);
	if(na <= 1e-12 || nb <= 1e-12)
		return 0.0;
	return math->dot(a, b) / (na * nb);
}

vec_to_blob(v: array of real): array of byte
{
	b := array[len v * 4] of byte;
	math->export_real32(b, v);
	return b;
}

blob_to_vec(b: array of byte): array of real
{
	if(b == nil || len b < 4)
		return array[0] of real;
	v := array[len b / 4] of real;
	math->import_real32(b, v);
	return v;
}

hexchars := "0123456789ABCDEF";

blob_to_hex(b: array of byte): string
{
	out := array[len b * 2] of byte;
	for(i := 0; i < len b; i++) {
		v := int b[i];
		out[2*i] = byte hexchars[(v >> 4) & 16rF];
		out[2*i + 1] = byte hexchars[v & 16rF];
	}
	return string out;
}

hexval(c: int): int
{
	if(c >= '0' && c <= '9') return c - '0';
	if(c >= 'A' && c <= 'F') return c - 'A' + 10;
	if(c >= 'a' && c <= 'f') return c - 'a' + 10;
	return 0;
}

hex_to_blob(s: string): array of byte
{
	if(s == nil || len s < 2)
		return array[0] of byte;
	n := len s / 2;
	b := array[n] of byte;
	for(i := 0; i < n; i++)
		b[i] = byte ((hexval(s[2*i]) << 4) | hexval(s[2*i + 1]));
	return b;
}

fnv1a(s: string): int
{
	h := big 2166136261;
	for(i := 0; i < len s; i++) {
		h ^= big s[i];
		h *= big 16777619;
	}
	return int (h & big 16r7fffffff);
}

# Deterministic signed feature-hashing embedding over lowercase words + char 3-grams.
# L2-normalized so dot product equals exact cosine similarity.
embed_text(text: string, dim: int): array of real
{
	v := array[dim] of { * => 0.0 };
	if(text == nil || text == "")
		return v;
	s := str->tolower(text);
	# Word tokens (weighted higher than char trigrams)
	(nil, words) := sys->tokenize(s, " \t\n\r.,;:!?()[]{}\"'`~@#$%^&*+=/\\|<>-");
	for(; words != nil; words = tl words) {
		w := hd words;
		if(len w < 2)
			continue;
		h := fnv1a("w:" + w);
		idx := (h & 16r7fffffff) % dim;
		sgn := 1.0;
		if((h & 1) != 0)
			sgn = -1.0;
		v[idx] += 2.0 * sgn;
		# Character 3-grams inside words for morphological/fuzzy recall
		if(len w >= 3) {
			for(i := 0; i + 3 <= len w; i++) {
				g := w[i:i+3];
				gh := fnv1a("g:" + g);
				gidx := (gh & 16r7fffffff) % dim;
				gsgn := 1.0;
				if((gh & 1) != 0)
					gsgn = -1.0;
				v[gidx] += 0.5 * gsgn;
			}
		}
	}
	return l2_normalize(v);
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

has_table(db: ref Sqlite->Conn, name: string): int
{
	(st, rc) := sqlite->prepare(db, "SELECT name FROM sqlite_master WHERE type='table' AND name=?");
	if(rc != Sqlite->OK || st == nil)
		return 0;
	sqlite->bind_text(st, 1, name);
	ok := 0;
	if(sqlite->step(st) == Sqlite->ROW)
		ok = 1;
	sqlite->finalize(st);
	return ok;
}

cmd_test()
{
	a := array[] of { 3.0, 4.0, 0.0, 0.0 };
	na := l2_normalize(a);
	if(math->fabs(math->norm2(na) - 1.0) > 1e-6) {
		print("FAIL l2_normalize\n");
		raise "fail:test";
	}
	b := vec_to_blob(na);
	ra := blob_to_vec(b);
	if(len ra != len na || math->fabs(ra[0] - 0.6) > 1e-5 || math->fabs(ra[1] - 0.8) > 1e-5) {
		print("FAIL float32 blob roundtrip\n");
		raise "fail:test";
	}
	e1 := embed_text("Inferno OS Plan 9 Styx namespace protocol", DEFAULT_DIM);
	e2 := embed_text("Plan 9 and Inferno Styx filesystem namespaces", DEFAULT_DIM);
	e3 := embed_text("chocolate cake baking recipe butter sugar", DEFAULT_DIM);
	c12 := cosine(e1, e2);
	c13 := cosine(e1, e3);
	print("vecsearch test: norm=%.6f blob_bytes=%d cos(related)=%.4f cos(unrelated)=%.4f\n",
		math->norm2(na), len b, c12, c13);
	if(c12 <= c13 || c12 < 0.2) {
		print("FAIL cosine ordering\n");
		raise "fail:test";
	}
	print("PASS vecsearch\n");
}

cmd_index(dbpath: string, dim: int)
{
	(db, rc) := sqlite->open(dbpath);
	if(rc != Sqlite->OK || db == nil) {
		sys->fprint(sys->fildes(2), "vecsearch: cannot open %s (rc=%d)\n", dbpath, rc);
		raise "fail:open";
	}

	is_notes := has_table(db, "notes");
	is_turns := has_table(db, "turns");
	if(!is_notes && !is_turns) {
		sys->fprint(sys->fildes(2), "vecsearch: %s has neither notes nor turns table\n", dbpath);
		sqlite->close(db);
		raise "fail:schema";
	}

	tbl := "note_embeddings";
	src_sql := "SELECT id, title, tags, body FROM notes ORDER BY id";
	if(!is_notes) {
		tbl = "turn_embeddings";
		src_sql = "SELECT id, role, '', content FROM turns ORDER BY id";
	}

	exec_sql(db, sprint("CREATE TABLE IF NOT EXISTS %s (doc_id INTEGER PRIMARY KEY, dim INTEGER NOT NULL, vec BLOB NOT NULL)", tbl));
	exec_sql(db, "BEGIN");

	(st, rc2) := sqlite->prepare(db, src_sql);
	if(rc2 != Sqlite->OK || st == nil) {
		exec_sql(db, "ROLLBACK");
		sqlite->close(db);
		raise "fail:query";
	}
	cnt := 0;
	while(sqlite->step(st) == Sqlite->ROW) {
		id := sqlite->column_int(st, 0);
		t := sqlite->column_text(st, 1);
		tags := sqlite->column_text(st, 2);
		body := sqlite->column_text(st, 3);
		if(t == nil) t = "";
		if(tags == nil) tags = "";
		if(body == nil) body = "";
		# Weight title twice for strong topical alignment
		v := embed_text(t + " " + t + " " + tags + " " + body, dim);
		hex := blob_to_hex(vec_to_blob(v));
		ins := sprint("INSERT OR REPLACE INTO %s (doc_id, dim, vec) VALUES (%d, %d, X'%s')", tbl, id, dim, hex);
		exec_sql(db, ins);
		cnt++;
	}
	sqlite->finalize(st);
	exec_sql(db, "COMMIT");
	sqlite->close(db);
	print("vecsearch: indexed %d rows into %s.%s (dim=%d, float32 BLOB)\n", cnt, dbpath, tbl, dim);
}

cmd_search(dbpath: string, query: string, topk, dim: int)
{
	(db, rc) := sqlite->open(dbpath);
	if(rc != Sqlite->OK || db == nil) {
		sys->fprint(sys->fildes(2), "vecsearch: cannot open %s (rc=%d)\n", dbpath, rc);
		raise "fail:open";
	}

	is_notes := has_table(db, "note_embeddings") && has_table(db, "notes");
	qsql := "SELECT e.doc_id, hex(e.vec), n.title, n.folder FROM note_embeddings e JOIN notes n ON n.id = e.doc_id";
	if(!is_notes) {
		if(!has_table(db, "turn_embeddings")) {
			sys->fprint(sys->fildes(2), "vecsearch: no embeddings table found; run 'vecsearch index %s' first\n", dbpath);
			sqlite->close(db);
			raise "fail:noindex";
		}
		qsql = "SELECT e.doc_id, hex(e.vec), t.role, substr(t.content, 1, 80) FROM turn_embeddings e JOIN turns t ON t.id = e.doc_id";
	}

	qv := embed_text(query, dim);
	top := array[topk] of ref Hit;
	ntop := 0;

	(st, rc2) := sqlite->prepare(db, qsql);
	if(rc2 != Sqlite->OK || st == nil) {
		sqlite->close(db);
		raise "fail:query";
	}
	while(sqlite->step(st) == Sqlite->ROW) {
		id := sqlite->column_int(st, 0);
		hexv := sqlite->column_text(st, 1);
		title := sqlite->column_text(st, 2);
		extra := sqlite->column_text(st, 3);
		if(title == nil) title = "";
		if(extra == nil) extra = "";
		dv := blob_to_vec(hex_to_blob(hexv));
		if(len dv != len qv)
			continue;
		sc := math->dot(qv, dv);
		if(ntop < topk || sc > top[ntop - 1].score) {
			pos := ntop;
			if(pos < topk)
				ntop++;
			else
				pos = topk - 1;
			while(pos > 0 && top[pos - 1].score < sc) {
				top[pos] = top[pos - 1];
				pos--;
			}
			top[pos] = ref Hit(id, sc, title, extra);
		}
	}
	sqlite->finalize(st);
	sqlite->close(db);

	for(i := 0; i < ntop; i++)
		print("%.4f\t%d\t%s\t%s\n", top[i].score, top[i].id, top[i].title, top[i].extra);
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	math = load Math Math->PATH;
	str = load String String->PATH;
	arg = load Arg Arg->PATH;
	sqlite = load Sqlite Sqlite->PATH;

	if(len args < 2) {
		sys->fprint(sys->fildes(2), "usage: vecsearch test | index [-d dim] db | search [-k topk] [-d dim] db query...\n");
		raise "fail:usage";
	}
	sub := hd tl args;
	subargs := sub :: tl tl args;

	topk := 10;
	dim := DEFAULT_DIM;
	arg->init(subargs);
	while((o := arg->opt()) != 0) {
		case o {
		'k' =>	topk = int arg->earg();
		'd' =>	dim = int arg->earg();
		* =>	arg->usage();
		}
	}
	rest := arg->argv();

	case sub {
	"test" =>
		cmd_test();
	"index" =>
		if(rest == nil) {
			sys->fprint(sys->fildes(2), "usage: vecsearch index [-d dim] dbpath\n");
			raise "fail:usage";
		}
		cmd_index(hd rest, dim);
	"search" =>
		if(len rest < 2) {
			sys->fprint(sys->fildes(2), "usage: vecsearch search [-k topk] [-d dim] dbpath query...\n");
			raise "fail:usage";
		}
		dbp := hd rest;
		q := "";
		for(ql := tl rest; ql != nil; ql = tl ql) {
			if(q != "") q += " ";
			q += hd ql;
		}
		cmd_search(dbp, q, topk, dim);
	* =>
		sys->fprint(sys->fildes(2), "vecsearch: unknown subcommand %q\n", sub);
		raise "fail:usage";
	}
}
