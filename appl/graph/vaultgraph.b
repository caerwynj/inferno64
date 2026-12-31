implement Vaultgraph;

#
# vaultgraph — Obsidian & Knowledge Graph bridge into Stanford GraphBase (SGB).
#
# Loads obsidian.db (notes, wikilinks, topics, note_topics) into a Graphbase->Graph
# and runs GraphAlgo analytics: connected components, Tarjan SCCs, PageRank hubs,
# betweenness bridges, orphan-note reports, shortest paths between ideas, and SGB
# .gb export.
#
# Usage:
#   vaultgraph stats [-t] [dbpath]
#   vaultgraph path [-t] <src_query> <dst_query> [dbpath]
#   vaultgraph orphans [dbpath]
#   vaultgraph export [-t] <out.gb> [dbpath]
#   -t also adds topic hub vertices and note->topic edges.
#

include "sys.m";
	sys: Sys;
	print, sprint: import sys;
include "draw.m";
include "bufio.m";
	bufio: Bufio;
include "string.m";
	str: String;
include "arg.m";
	arg: Arg;
include "sqlite.m";
	sqlite: Sqlite;
include "graph.m";
	gb: Graphbase;
	Graph, Vertex, Util: import gb;
include "io.m";
	gio: GraphIO;
include "save.m";
	gsave: Save;
include "graphalgo.m";
	algo: GraphAlgo;

Vaultgraph: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

DEFAULT_DB: con "/usr/inferno/obsidian.db";

contains_ci(hay, needle: string): int
{
	h := str->tolower(hay);
	n := str->tolower(needle);
	if(len n == 0)
		return 1;
	(l, r) := str->splitstrl(h, n);
	return len r > 0 || l != h;
}

load_vault_graph(dbpath: string, include_topics: int): (ref Graph, array of int, int)
{
	(db, rc) := sqlite->open(dbpath);
	if(rc != Sqlite->OK || db == nil) {
		sys->fprint(sys->fildes(2), "vaultgraph: cannot open %s (rc=%d)\n", dbpath, rc);
		raise "fail:open";
	}

	g := gb->new_graph();
	g.id = "obsidian:" + dbpath;

	# Load notes
	(st, rc2) := sqlite->prepare(db, "SELECT id, title FROM notes ORDER BY id");
	if(rc2 != Sqlite->OK || st == nil) {
		sqlite->close(db);
		raise "fail:query";
	}
	note_ids: list of int;
	note_verts: list of ref Vertex;
	nnotes := 0;
	while(sqlite->step(st) == Sqlite->ROW) {
		nid := sqlite->column_int(st, 0);
		title := sqlite->column_text(st, 1);
		if(title == nil) title = sprint("note_%d", nid);
		v := gb->new_vert(g);
		v.name = title;
		v.w = ref Util.I(nid);
		note_ids = nid :: note_ids;
		note_verts = v :: note_verts;
		nnotes++;
	}
	sqlite->finalize(st);

	# Map note_id -> vertex index and lower(title) -> vertex index
	id_by_v := array[nnotes + 64] of { * => -1 };
	max_nid := 0;
	for(il := note_ids; il != nil; il = tl il)
		if(hd il > max_nid)
			max_nid = hd il;
	nid_to_v := array[max_nid + 1] of { * => -1 };
	for(i := 0; i < nnotes; i++) {
		v := g.vertices[i];
		pick u := v.w {
		I =>
			id_by_v[i] = u.i;
			if(u.i >= 0 && u.i <= max_nid)
				nid_to_v[u.i] = i;
		}
	}

	# Hash lowercase titles for wikilink resolution
	# Simple open-addressing hash table
	hsz := 8192;
	while(hsz < nnotes * 2) hsz *= 2;
	hkey := array[hsz] of string;
	hval := array[hsz] of { * => -1 };
	for(i = 0; i < nnotes; i++) {
		k := str->tolower(g.vertices[i].name);
		h := 0;
		for(c := 0; c < len k; c++)
			h = (h * 31 + k[c]) & (hsz - 1);
		while(hval[h] >= 0 && hkey[h] != k)
			h = (h + 1) & (hsz - 1);
		if(hval[h] < 0) {
			hkey[h] = k;
			hval[h] = i;
		}
	}

	# Add wikilink arcs
	(wst, wrc) := sqlite->prepare(db, "SELECT src_id, dst_title FROM wikilinks");
	if(wrc == Sqlite->OK && wst != nil) {
		while(sqlite->step(wst) == Sqlite->ROW) {
			sid := sqlite->column_int(wst, 0);
			dt := sqlite->column_text(wst, 1);
			if(dt == nil || sid < 0 || sid > max_nid)
				continue;
			su := nid_to_v[sid];
			if(su < 0)
				continue;
			k := str->tolower(dt);
			h := 0;
			for(c := 0; c < len k; c++)
				h = (h * 31 + k[c]) & (hsz - 1);
			while(hval[h] >= 0 && hkey[h] != k)
				h = (h + 1) & (hsz - 1);
			dv := hval[h];
			if(dv >= 0 && dv != su)
				gb->new_arc(g, g.vertices[su], g.vertices[dv], 1);
		}
		sqlite->finalize(wst);
	}

	# Optionally add topic hub vertices and note->topic arcs
	if(include_topics) {
		(tst, trc) := sqlite->prepare(db, "SELECT id, name FROM topics ORDER BY id");
		if(trc == Sqlite->OK && tst != nil) {
			topic_v := array[128] of { * => -1 };
			while(sqlite->step(tst) == Sqlite->ROW) {
				tid := sqlite->column_int(tst, 0);
				tname := sqlite->column_text(tst, 1);
				if(tname == nil) tname = sprint("topic_%d", tid);
				tv := gb->new_vert(g);
				tv.name = "[Topic] " + tname;
				tv.w = ref Util.I(-tid);
				if(tid >= 0 && tid < len topic_v)
					topic_v[tid] = g.n - 1;
			}
			sqlite->finalize(tst);

			(ntst, ntrc) := sqlite->prepare(db, "SELECT note_id, topic_id FROM note_topics WHERE is_primary = 1");
			if(ntrc == Sqlite->OK && ntst != nil) {
				while(sqlite->step(ntst) == Sqlite->ROW) {
					nid := sqlite->column_int(ntst, 0);
					tid := sqlite->column_int(ntst, 1);
					if(nid >= 0 && nid <= max_nid && tid >= 0 && tid < len topic_v) {
						su := nid_to_v[nid];
						tv := topic_v[tid];
						if(su >= 0 && tv >= 0)
							gb->new_arc(g, g.vertices[su], g.vertices[tv], 2);
					}
				}
				sqlite->finalize(ntst);
			}
		}
	}

	sqlite->close(db);
	return (g, id_by_v, nnotes);
}

top_k_indices(scores: array of real, limit: int, k: int): array of int
{
	if(limit > len scores)
		limit = len scores;
	if(k > limit)
		k = limit;
	best := array[k] of { * => -1 };
	nb := 0;
	for(i := 0; i < limit; i++) {
		s := scores[i];
		if(nb < k || s > scores[best[nb - 1]]) {
			pos := nb;
			if(pos < k) nb++;
			else pos = k - 1;
			while(pos > 0 && scores[best[pos - 1]] < s) {
				best[pos] = best[pos - 1];
				pos--;
			}
			best[pos] = i;
		}
	}
	return best[0:nb];
}

cmd_stats(dbpath: string, with_topics: int)
{
	(g, nil, nnotes) := load_vault_graph(dbpath, with_topics);
	(nc, comp) := algo->connected_components(g);
	(nscc, nil) := algo->tarjan_scc(g);
	pr := algo->pagerank(g, 0.85, 25);

	# Compute component sizes & orphan count (isolated vertices)
	csz := array[nc] of { * => 0 };
	for(i := 0; i < g.n; i++)
		csz[comp[i]]++;
	largest := 0;
	orphans := 0;
	for(i = 0; i < nc; i++) {
		if(csz[i] > largest)
			largest = csz[i];
		if(csz[i] == 1)
			orphans++;
	}

	print("Vault Graph: %s\n", dbpath);
	print("  vertices=%d (notes=%d)  arcs=%d\n", g.n, nnotes, g.m);
	print("  connected_components=%d  largest_component=%d  sccs=%d  isolated_orphans=%d\n",
		nc, largest, nscc, orphans);

	# Top-10 PageRank hubs
	top_pr := top_k_indices(pr, g.n, 10);
	print("\nTop 10 PageRank Hubs:\n");
	for(i = 0; i < len top_pr; i++) {
		vi := top_pr[i];
		print("  %.5f  %s\n", pr[vi], g.vertices[vi].name);
	}

	# Betweenness on non-isolated subgraph (only fast if non-isolated <= 400)
	noniso := g.n - orphans;
	if(noniso > 0 && noniso <= 400) {
		cb := algo->betweenness(g);
		top_cb := top_k_indices(cb, g.n, 8);
		print("\nTop Betweenness Bridges:\n");
		for(i = 0; i < len top_cb; i++) {
			vi := top_cb[i];
			if(cb[vi] <= 0.0)
				break;
			print("  %7.1f  %s\n", cb[vi], g.vertices[vi].name);
		}
	}
}

find_vertex(g: ref Graph, query: string): int
{
	ql := str->tolower(query);
	# Exact match first
	for(i := 0; i < g.n; i++)
		if(str->tolower(g.vertices[i].name) == ql)
			return i;
	# Substring match fallback
	for(i = 0; i < g.n; i++)
		if(contains_ci(g.vertices[i].name, query))
			return i;
	return -1;
}

cmd_path(dbpath: string, srcq, dstq: string, with_topics: int)
{
	(g, nil, nil) := load_vault_graph(dbpath, with_topics);
	s := find_vertex(g, srcq);
	d := find_vertex(g, dstq);
	if(s < 0) {
		print("vaultgraph: source %q not found\n", srcq);
		return;
	}
	if(d < 0) {
		print("vaultgraph: target %q not found\n", dstq);
		return;
	}
	p := algo->shortest_path(g, s, d, 1);
	if(p == nil) {
		print("No path between %q and %q (try -t to include topic bridges)\n",
			g.vertices[s].name, g.vertices[d].name);
		return;
	}
	print("Shortest path (%d hops):\n", len p - 1);
	step := 0;
	for(; p != nil; p = tl p) {
		print("  [%d] %s\n", step++, g.vertices[hd p].name);
	}
}

cmd_orphans(dbpath: string)
{
	(g, nil, nnotes) := load_vault_graph(dbpath, 0);
	indeg := array[g.n] of { * => 0 };
	outdeg := array[g.n] of { * => 0 };
	# Map vertices
	for(u := 0; u < g.n; u++) {
		for(al := g.vertices[u].arcs; al != nil; al = tl al) {
			outdeg[u]++;
			v := algo->vertex_index(g, (hd al).tip);
			if(v >= 0)
				indeg[v]++;
		}
	}
	cnt := 0;
	for(i := 0; i < nnotes; i++) {
		if(indeg[i] == 0 && outdeg[i] == 0)
			cnt++;
	}
	print("Orphan notes (no wikilinks in or out): %d / %d\n", cnt, nnotes);
	shown := 0;
	for(i = 0; i < nnotes && shown < 25; i++) {
		if(indeg[i] == 0 && outdeg[i] == 0) {
			print("  %s\n", g.vertices[i].name);
			shown++;
		}
	}
}

cmd_export(dbpath, outgb: string, with_topics: int)
{
	(g, nil, nil) := load_vault_graph(dbpath, with_topics);
	gio->init(sys, bufio);
	gsave->init(sys, gio, gb, bufio);
	rc := gsave->save_graph(g, outgb);
	if(rc != 0)
		sys->fprint(sys->fildes(2), "vaultgraph: save_graph(%s) returned %d\n", outgb, rc);
	else
		print("vaultgraph: exported %d vertices, %d arcs -> %s\n", g.n, g.m, outgb);
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	str = load String String->PATH;
	arg = load Arg Arg->PATH;
	sqlite = load Sqlite Sqlite->PATH;
	gb = load Graphbase Graphbase->PATH;
	gio = load GraphIO GraphIO->PATH;
	gsave = load Save Save->PATH;
	algo = load GraphAlgo GraphAlgo->PATH;
	if(algo == nil) {
		sys->fprint(sys->fildes(2), "vaultgraph: cannot load %s: %r\n", GraphAlgo->PATH);
		raise "fail:load";
	}
	algo->init();

	if(len args < 2) {
		sys->fprint(sys->fildes(2), "usage: vaultgraph stats|path|orphans|export [-t] ...\n");
		raise "fail:usage";
	}
	sub := hd tl args;
	subargs := sub :: tl tl args;

	with_topics := 0;
	arg->init(subargs);
	while((o := arg->opt()) != 0) {
		case o {
		't' =>	with_topics = 1;
		* =>	arg->usage();
		}
	}
	rest := arg->argv();

	case sub {
	"stats" =>
		dbp := DEFAULT_DB;
		if(rest != nil) dbp = hd rest;
		cmd_stats(dbp, with_topics);
	"orphans" =>
		dbp := DEFAULT_DB;
		if(rest != nil) dbp = hd rest;
		cmd_orphans(dbp);
	"path" =>
		if(len rest < 2) {
			sys->fprint(sys->fildes(2), "usage: vaultgraph path [-t] src dst [dbpath]\n");
			raise "fail:usage";
		}
		srcq := hd rest;
		dstq := hd tl rest;
		dbp := DEFAULT_DB;
		if(tl tl rest != nil) dbp = hd tl tl rest;
		cmd_path(dbp, srcq, dstq, with_topics);
	"export" =>
		if(rest == nil) {
			sys->fprint(sys->fildes(2), "usage: vaultgraph export [-t] out.gb [dbpath]\n");
			raise "fail:usage";
		}
		outgb := hd rest;
		dbp := DEFAULT_DB;
		if(tl rest != nil) dbp = hd tl rest;
		cmd_export(dbp, outgb, with_topics);
	* =>
		sys->fprint(sys->fildes(2), "vaultgraph: unknown subcommand %q\n", sub);
		raise "fail:usage";
	}
}
