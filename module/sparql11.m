Sparql11: module {
	PATH: con "/dis/sparql/sparql11.dis";

	init:       fn();
	ensure_db:  fn(db: ref Sqlite->Conn);
	add_triple: fn(db: ref Sqlite->Conn, s, p, o: string): int;
	exec:       fn(db: ref Sqlite->Conn, query: string): (string, string);
};
