Reasoner: module {
	PATH: con "/dis/sparql/reasoner.dis";

	init:       fn();
	run_rdfs:   fn(db: ref Sqlite->Conn): (int, int);
	run_rules:  fn(db: ref Sqlite->Conn, rules_text: string): (int, int);
};
