implement Manindex;

#
# manindex: Build a SQLite3 FTS5 index of all Inferno manual pages under /man
# using Inferno's builtin $Sqlite module and Parseman.
#
# Usage: manindex [-o dbpath] [-m mandir]
# Defaults: -o /man/man.db -m /man
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "readdir.m";
	readdir: Readdir;
include "man.m";
	parseman: Parseman;
include "sqlite.m";
	sqlite: Sqlite;

Manindex: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

W: adt {
	textwidth: fn(w: self ref W, text: Parseman->Text): int;
};

W.textwidth(nil: self ref W, text: Parseman->Text): int
{
	return len text.text;
}

exec(db: ref Sqlite->Conn, sql: string): int
{
	(stmt, rc) := sqlite->prepare(db, sql);
	if(rc != Sqlite->OK || stmt == nil){
		sys->fprint(sys->fildes(2), "manindex: prepare failed (%d): %s\n", rc, sql);
		return rc;
	}
	src := sqlite->step(stmt);
	sqlite->finalize(stmt);
	if(src != Sqlite->DONE && src != Sqlite->ROW){
		sys->fprint(sys->fildes(2), "manindex: step failed (%d): %s\n", src, sql);
		return src;
	}
	return Sqlite->OK;
}

render_man(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return nil;

	m := Parseman->Metrics(78, 1, 1, 1, 1, 5, 2);
	datachan := chan of list of (int, Parseman->Text);
	w: ref W;
	spawn parseman->parseman(fd, m, 1, w, datachan);

	out := "";
	for(;;){
		line := <-datachan;
		if(line == nil)
			break;
		offset := 0;
		lbuf := "";
		for(; line != nil; line = tl line){
			(indent, txt) := hd line;
			while(offset < indent){
				lbuf += " ";
				offset++;
			}
			lbuf += txt.text;
			offset += len txt.text;
		}
		out += lbuf + "\n";
	}
	return out;
}

extract_name(rendered: string): string
{
	(nil, lines) := sys->tokenize(rendered, "\n");
	inname := 0;
	res := "";
	for(; lines != nil; lines = tl lines){
		ln := hd lines;
		if(!inname){
			if(ln == "NAME")
				inname = 1;
			continue;
		}
		if(len ln > 0 && ln[0] != ' ' && ln[0] != '\t')
			break;
		i := 0;
		while(i < len ln && (ln[i] == ' ' || ln[i] == '\t'))
			i++;
		part := ln[i:];
		if(len part > 0){
			if(len res > 0)
				res += " ";
			res += part;
		}
	}
	return res;
}

is_section_dir(name: string): int
{
	if(len name == 0)
		return 0;
	for(i := 0; i < len name; i++)
		if(name[i] < '0' || name[i] > '9')
			return 0;
	return 1;
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	readdir = load Readdir Readdir->PATH;
	parseman = load Parseman Parseman->PATH;
	sqlite = load Sqlite Sqlite->PATH;

	if(parseman == nil || sqlite == nil || readdir == nil){
		sys->fprint(sys->fildes(2), "manindex: failed to load required modules: %r\n");
		raise "fail:load";
	}
	parseman->init();

	dbpath := "/man/man.db";
	mandir := "/man";

	if(args != nil)
		args = tl args;
	while(args != nil){
		a := hd args;
		args = tl args;
		if(a == "-o" && args != nil){
			dbpath = hd args;
			args = tl args;
		} else if(a == "-m" && args != nil){
			mandir = hd args;
			args = tl args;
		} else {
			sys->fprint(sys->fildes(2), "usage: manindex [-o dbpath] [-m mandir]\n");
			raise "fail:usage";
		}
	}

	sys->remove(dbpath);

	(db, rc) := sqlite->open(dbpath);
	if(rc != Sqlite->OK || db == nil){
		sys->fprint(sys->fildes(2), "manindex: cannot open %s (rc=%d)\n", dbpath, rc);
		raise "fail:open";
	}

	exec(db, "PRAGMA synchronous = OFF;");
	exec(db, "PRAGMA journal_mode = MEMORY;");

	if(exec(db,
		"CREATE TABLE manpages (" +
		"  id INTEGER PRIMARY KEY," +
		"  section TEXT NOT NULL," +
		"  page TEXT NOT NULL," +
		"  path TEXT NOT NULL UNIQUE," +
		"  name TEXT NOT NULL," +
		"  body TEXT NOT NULL" +
		");") != Sqlite->OK)
		raise "fail:schema";

	if(exec(db,
		"CREATE VIRTUAL TABLE manpages_fts USING fts5(" +
		"  section," +
		"  page," +
		"  name," +
		"  body," +
		"  content='manpages'," +
		"  content_rowid='id'," +
		"  tokenize='porter unicode61'" +
		");") != Sqlite->OK)
		raise "fail:fts5";

	exec(db,
		"CREATE TRIGGER manpages_ai AFTER INSERT ON manpages BEGIN " +
		"  INSERT INTO manpages_fts(rowid, section, page, name, body) " +
		"  VALUES (new.id, new.section, new.page, new.name, new.body); " +
		"END;");
	exec(db,
		"CREATE TRIGGER manpages_ad AFTER DELETE ON manpages BEGIN " +
		"  INSERT INTO manpages_fts(manpages_fts, rowid, section, page, name, body) " +
		"  VALUES ('delete', old.id, old.section, old.page, old.name, old.body); " +
		"END;");
	exec(db,
		"CREATE TRIGGER manpages_au AFTER UPDATE ON manpages BEGIN " +
		"  INSERT INTO manpages_fts(manpages_fts, rowid, section, page, name, body) " +
		"  VALUES ('delete', old.id, old.section, old.page, old.name, old.body); " +
		"  INSERT INTO manpages_fts(rowid, section, page, name, body) " +
		"  VALUES (new.id, new.section, new.page, new.name, new.body); " +
		"END;");

	exec(db, "BEGIN TRANSACTION;");

	(dirs, ndirs) := readdir->init(mandir, Readdir->NAME);
	total := 0;
	errors := 0;

	for(i := 0; i < ndirs; i++){
		d := dirs[i];
		if((d.mode & Sys->DMDIR) == 0 || !is_section_dir(d.name))
			continue;
		sec := d.name;
		secdir := mandir + "/" + sec;
		(files, nfiles) := readdir->init(secdir, Readdir->NAME);
		sec_count := 0;
		for(j := 0; j < nfiles; j++){
			f := files[j];
			if((f.mode & Sys->DMDIR) != 0)
				continue;
			if(f.name == "INDEX")
				continue;
			path := secdir + "/" + f.name;
			body := render_man(path);
			if(body == nil){
				sys->fprint(sys->fildes(2), "manindex: failed to render %s\n", path);
				errors++;
				continue;
			}
			name := extract_name(body);

			(st, prc) := sqlite->prepare(db,
				"INSERT INTO manpages(section, page, path, name, body) VALUES (?1, ?2, ?3, ?4, ?5);");
			if(prc != Sqlite->OK || st == nil){
				sys->fprint(sys->fildes(2), "manindex: prepare failed for %s (%d)\n", path, prc);
				errors++;
				continue;
			}
			sqlite->bind_text(st, 1, sec);
			sqlite->bind_text(st, 2, f.name);
			sqlite->bind_text(st, 3, path);
			sqlite->bind_text(st, 4, name);
			sqlite->bind_text(st, 5, body);
			src := sqlite->step(st);
			sqlite->finalize(st);
			if(src != Sqlite->DONE){
				sys->fprint(sys->fildes(2), "manindex: insert failed for %s (%d)\n", path, src);
				errors++;
				continue;
			}
			total++;
			sec_count++;
		}
		sys->print("section %s: %d pages\n", sec, sec_count);
	}

	exec(db, "COMMIT;");
	exec(db, "INSERT INTO manpages_fts(manpages_fts) VALUES('optimize');");
	sqlite->close(db);

	sys->print("indexed %d man pages (%d errors) into %s\n", total, errors, dbpath);
}
