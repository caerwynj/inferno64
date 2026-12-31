GraphAlgo: module {
	PATH: con "/dis/graph/algo.dis";

	Edge: adt {
		u: int;
		v: int;
		w: int;
	};

	init: fn();

	# Undirected connected components: returns (num_components, comp_id_per_vertex)
	connected_components: fn(g: ref Graphbase->Graph): (int, array of int);

	# Tarjan strongly connected components: returns (num_scc, scc_id_per_vertex)
	tarjan_scc: fn(g: ref Graphbase->Graph): (int, array of int);

	# Topological sort (Kahn): returns (order, is_dag)
	toposort: fn(g: ref Graphbase->Graph): (array of int, int);

	# Kruskal minimum spanning tree: returns (total_weight, edges)
	mst_kruskal: fn(g: ref Graphbase->Graph): (int, array of Edge);

	# PageRank power iteration: returns score per vertex (sums to ~1.0)
	pagerank: fn(g: ref Graphbase->Graph, damping: real, iters: int): array of real;

	# Brandes unweighted betweenness centrality
	betweenness: fn(g: ref Graphbase->Graph): array of real;

	# Shortest unweighted path between vertex indices src and dst (nil if unreachable)
	shortest_path: fn(g: ref Graphbase->Graph, src, dst: int, undirected: int): list of int;

	# Build name->index lookup map helper
	vertex_index: fn(g: ref Graphbase->Graph, v: ref Graphbase->Vertex): int;
};
