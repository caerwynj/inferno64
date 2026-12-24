implement Sql;

#
# sql / sqlite3: Minimal SQLite3 CLI for Inferno using builtin $Sqlite.
# Usage: sql dbfile 'SQL statement'
#        sqlite3 dbfile 'SQL statement'
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "sqlite.m";
	sqlite: Sqlite;

Sql: module {
	init: fn(nil: ref Draw->Context, args: list of string);
};

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	sqlite = load Sqlite Sqlite->PATH;
	if(sqlite == nil){
		sys->fprint(sys->fildes(2), "sql: cannot load $Sqlite: %r\n");
		raise "fail:load";
	}

	if(args != nil)
		args = tl args;
	# Skip common sqlite3 CLI flags if a caller passes them
	while(args != nil && len hd args > 1 && (hd args)[0] == '-')
		args = tl args;
	if(args == nil || tl args == nil){
		sys->fprint(sys->fildes(2), "usage: sql dbfile query\n");
		raise "fail:usage";
	}
	dbpath := hd args;
	query := hd tl args;
	for(rest := tl tl args; rest != nil; rest = tl rest)
		query += " " + hd rest;

	# Strip matching outer double quotes (Inferno sh treats " as literal)
	if(len query >= 2 && query[0] == '"' && query[len query - 1] == '"')
		query = query[1:len query - 1];

	(db, rc) := sqlite->open(dbpath);
	if(rc != Sqlite->OK || db == nil){
		sys->fprint(sys->fildes(2), "sql: open %s failed (rc=%d)\n", dbpath, rc);
		raise "fail:open";
	}

	(stmt, prc) := sqlite->prepare(db, query);
	if(prc != Sqlite->OK || stmt == nil){
		sys->fprint(sys->fildes(2), "sql: prepare failed (rc=%d): %s\n", prc, query);
		sqlite->close(db);
		raise "fail:prepare";
	}

	ncols := sqlite->column_count(stmt);
	for(;;){
		src := sqlite->step(stmt);
		if(src == Sqlite->ROW){
			line := "";
			for(i := 0; i < ncols; i++){
				if(i > 0)
					line += "\t";
				v := sqlite->column_text(stmt, i);
				if(v == nil)
					v = "NULL";
				line += v;
			}
			sys->print("%s\n", line);
		} else if(src == Sqlite->DONE) {
			break;
		} else {
			sys->fprint(sys->fildes(2), "sql: step failed (rc=%d)\n", src);
			sqlite->finalize(stmt);
			sqlite->close(db);
			raise "fail:step";
		}
	}

	sqlite->finalize(stmt);
	sqlite->close(db);
}
