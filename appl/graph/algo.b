implement GraphAlgo;

#
# algo — Graph analytics library over Stanford GraphBase (Graphbase->Graph):
#   - Connected components (undirected)
#   - Tarjan strongly connected components (SCC)
#   - Topological sort (Kahn)
#   - Minimum Spanning Tree (Kruskal)
#   - PageRank (power iteration)
#   - Betweenness centrality (Brandes)
#   - Unweighted shortest path (BFS)
#

include "sys.m";
	sys: Sys;
include "math.m";
	math: Math;
include "graph.m";
	gb: Graphbase;
	Graph, Vertex, Arc, Util: import gb;
include "graphalgo.m";

init()
{
	sys = load Sys Sys->PATH;
	math = load Math Math->PATH;
	gb = load Graphbase Graphbase->PATH;
}

# Stamp each vertex's u field with its 0..n-1 index for O(1) lookup,
# saving and restoring previous u values.
stamp_indices(g: ref Graph): array of ref Util
{
	n := g.n;
	saved := array[n] of ref Util;
	for(i := 0; i < n; i++) {
		saved[i] = g.vertices[i].u;
		g.vertices[i].u = ref Util.I(i);
	}
	return saved;
}

restore_indices(g: ref Graph, saved: array of ref Util)
{
	for(i := 0; i < len saved; i++)
		g.vertices[i].u = saved[i];
}

vidx(v: ref Vertex): int
{
	if(v == nil || v.u == nil)
		return -1;
	pick x := v.u {
	I =>	return x.i;
	}
	return -1;
}

vertex_index(g: ref Graph, v: ref Vertex): int
{
	for(i := 0; i < g.n; i++)
		if(g.vertices[i] == v)
			return i;
	return -1;
}

# Build undirected adjacency lists (indices)
build_undirected(g: ref Graph): array of list of int
{
	n := g.n;
	adj := array[n] of list of int;
	for(i := 0; i < n; i++) {
		for(al := g.vertices[i].arcs; al != nil; al = tl al) {
			j := vidx((hd al).tip);
			if(j >= 0 && j < n && j != i) {
				adj[i] = j :: adj[i];
				adj[j] = i :: adj[j];
			}
		}
	}
	return adj;
}

connected_components(g: ref Graph): (int, array of int)
{
	n := g.n;
	comp := array[n] of { * => -1 };
	if(n == 0)
		return (0, comp);
	saved := stamp_indices(g);
	adj := build_undirected(g);
	q := array[n] of int;
	nc := 0;
	for(s := 0; s < n; s++) {
		if(comp[s] >= 0)
			continue;
		comp[s] = nc;
		qh := 0;
		qt := 0;
		q[qt++] = s;
		while(qh < qt) {
			u := q[qh++];
			for(nl := adj[u]; nl != nil; nl = tl nl) {
				v := hd nl;
				if(comp[v] < 0) {
					comp[v] = nc;
					q[qt++] = v;
				}
			}
		}
		nc++;
	}
	restore_indices(g, saved);
	return (nc, comp);
}

# Iterative Tarjan's SCC algorithm (safe for large graphs without stack overflow)
tarjan_scc(g: ref Graph): (int, array of int)
{
	n := g.n;
	scc := array[n] of { * => -1 };
	if(n == 0)
		return (0, scc);
	saved := stamp_indices(g);

	# Build directed adjacency arrays
	adj := array[n] of array of int;
	for(i := 0; i < n; i++) {
		cnt := 0;
		for(al := g.vertices[i].arcs; al != nil; al = tl al)
			cnt++;
		arr := array[cnt] of int;
		k := 0;
		for(al = g.vertices[i].arcs; al != nil; al = tl al)
			arr[k++] = vidx((hd al).tip);
		adj[i] = arr;
	}

	disc := array[n] of { * => -1 };
	low := array[n] of { * => 0 };
	onstk := array[n] of { * => 0 };
	stk := array[n] of int;
	sp := 0;

	# DFS call stack: node and next neighbor index
	dfsn := array[n] of int;
	dfsi := array[n] of int;
	timer := 0;
	nscc := 0;

	for(start := 0; start < n; start++) {
		if(disc[start] >= 0)
			continue;
		dp := 0;
		dfsn[dp] = start;
		dfsi[dp] = 0;
		dp++;
		disc[start] = timer;
		low[start] = timer;
		timer++;
		stk[sp++] = start;
		onstk[start] = 1;

		while(dp > 0) {
			u := dfsn[dp - 1];
			idx := dfsi[dp - 1];
			nb := adj[u];
			if(idx < len nb) {
				dfsi[dp - 1] = idx + 1;
				v := nb[idx];
				if(v < 0 || v >= n)
					continue;
				if(disc[v] < 0) {
					disc[v] = timer;
					low[v] = timer;
					timer++;
					stk[sp++] = v;
					onstk[v] = 1;
					dfsn[dp] = v;
					dfsi[dp] = 0;
					dp++;
				} else if(onstk[v] && disc[v] < low[u]) {
					low[u] = disc[v];
				}
			} else {
				dp--;
				if(dp > 0) {
					p := dfsn[dp - 1];
					if(low[u] < low[p])
						low[p] = low[u];
				}
				if(low[u] == disc[u]) {
					for(;;) {
						w := stk[--sp];
						onstk[w] = 0;
						scc[w] = nscc;
						if(w == u)
							break;
					}
					nscc++;
				}
			}
		}
	}

	restore_indices(g, saved);
	return (nscc, scc);
}

toposort(g: ref Graph): (array of int, int)
{
	n := g.n;
	order := array[n] of int;
	if(n == 0)
		return (order, 1);
	saved := stamp_indices(g);
	indeg := array[n] of { * => 0 };
	for(i := 0; i < n; i++) {
		for(al := g.vertices[i].arcs; al != nil; al = tl al) {
			v := vidx((hd al).tip);
			if(v >= 0 && v < n)
				indeg[v]++;
		}
	}
	q := array[n] of int;
	qh := 0;
	qt := 0;
	for(i = 0; i < n; i++)
		if(indeg[i] == 0)
			q[qt++] = i;
	cnt := 0;
	while(qh < qt) {
		u := q[qh++];
		order[cnt++] = u;
		for(al := g.vertices[u].arcs; al != nil; al = tl al) {
			v := vidx((hd al).tip);
			if(v >= 0 && v < n) {
				indeg[v]--;
				if(indeg[v] == 0)
					q[qt++] = v;
			}
		}
	}
	restore_indices(g, saved);
	return (order[0:cnt], cnt == n);
}

uf_find(parent: array of int, x: int): int
{
	while(parent[x] != x) {
		parent[x] = parent[parent[x]];
		x = parent[x];
	}
	return x;
}

qsort_edges(e: array of Edge, lo, hi: int)
{
	if(lo >= hi)
		return;
	piv := e[(lo + hi) / 2].w;
	i := lo;
	j := hi;
	while(i <= j) {
		while(e[i].w < piv) i++;
		while(e[j].w > piv) j--;
		if(i <= j) {
			tmp := e[i];
			e[i] = e[j];
			e[j] = tmp;
			i++;
			j--;
		}
	}
	if(lo < j) qsort_edges(e, lo, j);
	if(i < hi) qsort_edges(e, i, hi);
}

mst_kruskal(g: ref Graph): (int, array of Edge)
{
	n := g.n;
	if(n <= 1)
		return (0, array[0] of Edge);
	saved := stamp_indices(g);
	elist: list of Edge;
	ecnt := 0;
	for(u := 0; u < n; u++) {
		for(al := g.vertices[u].arcs; al != nil; al = tl al) {
			a := hd al;
			v := vidx(a.tip);
			if(v >= 0 && v < n && u != v) {
				elist = Edge(u, v, a.length) :: elist;
				ecnt++;
			}
		}
	}
	restore_indices(g, saved);

	edges := array[ecnt] of Edge;
	k := 0;
	for(; elist != nil; elist = tl elist)
		edges[k++] = hd elist;
	if(ecnt > 1)
		qsort_edges(edges, 0, ecnt - 1);

	parent := array[n] of int;
	rank := array[n] of { * => 0 };
	for(i := 0; i < n; i++)
		parent[i] = i;

	mst := array[n - 1] of Edge;
	mcnt := 0;
	total := 0;
	for(i = 0; i < ecnt && mcnt < n - 1; i++) {
		ru := uf_find(parent, edges[i].u);
		rv := uf_find(parent, edges[i].v);
		if(ru != rv) {
			if(rank[ru] < rank[rv])
				parent[ru] = rv;
			else if(rank[ru] > rank[rv])
				parent[rv] = ru;
			else {
				parent[rv] = ru;
				rank[ru]++;
			}
			mst[mcnt++] = edges[i];
			total += edges[i].w;
		}
	}
	return (total, mst[0:mcnt]);
}

pagerank(g: ref Graph, damping: real, iters: int): array of real
{
	n := g.n;
	pr := array[n] of real;
	if(n == 0)
		return pr;
	saved := stamp_indices(g);

	outdeg := array[n] of { * => 0 };
	adj := array[n] of list of int;
	for(u := 0; u < n; u++) {
		for(al := g.vertices[u].arcs; al != nil; al = tl al) {
			v := vidx((hd al).tip);
			if(v >= 0 && v < n) {
				adj[u] = v :: adj[u];
				outdeg[u]++;
			}
		}
	}
	restore_indices(g, saved);

	invn := 1.0 / real n;
	for(i := 0; i < n; i++)
		pr[i] = invn;

	base := (1.0 - damping) * invn;
	for(it := 0; it < iters; it++) {
		nxt := array[n] of { * => base };
		dangling := 0.0;
		for(u := 0; u < n; u++) {
			if(outdeg[u] == 0) {
				dangling += pr[u];
			} else {
				share := damping * pr[u] / real outdeg[u];
				for(nl := adj[u]; nl != nil; nl = tl nl)
					nxt[hd nl] += share;
			}
		}
		if(dangling > 0.0) {
			dshare := damping * dangling * invn;
			for(u = 0; u < n; u++)
				nxt[u] += dshare;
		}
		pr = nxt;
	}
	return pr;
}

betweenness(g: ref Graph): array of real
{
	n := g.n;
	cb := array[n] of { * => 0.0 };
	if(n <= 2)
		return cb;
	saved := stamp_indices(g);
	adj := build_undirected(g);
	restore_indices(g, saved);

	q := array[n] of int;
	stk := array[n] of int;
	dist := array[n] of int;
	sigma := array[n] of real;
	delta := array[n] of real;
	preds := array[n] of list of int;

	for(s := 0; s < n; s++) {
		if(adj[s] == nil)
			continue;
		for(i := 0; i < n; i++) {
			dist[i] = -1;
			sigma[i] = 0.0;
			delta[i] = 0.0;
			preds[i] = nil;
		}
		dist[s] = 0;
		sigma[s] = 1.0;
		qh := 0;
		qt := 0;
		sp := 0;
		q[qt++] = s;

		while(qh < qt) {
			v := q[qh++];
			stk[sp++] = v;
			for(nl := adj[v]; nl != nil; nl = tl nl) {
				w := hd nl;
				if(dist[w] < 0) {
					dist[w] = dist[v] + 1;
					q[qt++] = w;
				}
				if(dist[w] == dist[v] + 1) {
					sigma[w] += sigma[v];
					preds[w] = v :: preds[w];
				}
			}
		}
		while(sp > 0) {
			w := stk[--sp];
			for(pl := preds[w]; pl != nil; pl = tl pl) {
				v := hd pl;
				if(sigma[w] > 0.0)
					delta[v] += (sigma[v] / sigma[w]) * (1.0 + delta[w]);
			}
			if(w != s)
				cb[w] += delta[w];
		}
	}
	# Undirected graph divides by 2
	for(i := 0; i < n; i++)
		cb[i] *= 0.5;
	return cb;
}

shortest_path(g: ref Graph, src, dst: int, undirected: int): list of int
{
	n := g.n;
	if(src < 0 || src >= n || dst < 0 || dst >= n)
		return nil;
	if(src == dst)
		return src :: nil;
	saved := stamp_indices(g);
	adj: array of list of int;
	if(undirected) {
		adj = build_undirected(g);
	} else {
		adj = array[n] of list of int;
		for(u := 0; u < n; u++)
			for(al := g.vertices[u].arcs; al != nil; al = tl al) {
				v := vidx((hd al).tip);
				if(v >= 0 && v < n)
					adj[u] = v :: adj[u];
			}
	}
	restore_indices(g, saved);

	parent := array[n] of { * => -1 };
	vis := array[n] of { * => 0 };
	q := array[n] of int;
	qh := 0;
	qt := 0;
	vis[src] = 1;
	q[qt++] = src;
	found := 0;
	while(qh < qt && !found) {
		u := q[qh++];
		for(nl := adj[u]; nl != nil; nl = tl nl) {
			v := hd nl;
			if(!vis[v]) {
				vis[v] = 1;
				parent[v] = u;
				if(v == dst) {
					found = 1;
					break;
				}
				q[qt++] = v;
			}
		}
	}
	if(!found)
		return nil;
	path: list of int;
	cur := dst;
	while(cur != -1) {
		path = cur :: path;
		cur = parent[cur];
	}
	return path;
}
