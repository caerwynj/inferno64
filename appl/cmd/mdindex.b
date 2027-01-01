implement Mdindex;

#
# mdindex: Build or incrementally update a SQLite3 FTS5 + wikilinks index of
# Markdown files (e.g. an Obsidian vault) using Inferno's builtin $Sqlite module.
#
# Usage:
#   mdindex [-i] [-w] [-o dbpath] [-r rootdir] [-p pathprefix]
#
# Flags:
#   -i   Incremental update (preserves existing note IDs, topics, note_topics,
#        and categorization_runs; only updates changed/new files)
#   -w   Rebuild wikilinks table in-place from existing notes table (no disk scan)
#   -o   SQLite database path (default: /usr/inferno/obsidian.db)
#   -r   Markdown vault root directory (default: /tmp/obsidian_sync)
#   -p   Recorded path prefix (optional)
#

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "draw.m";
include "readdir.m";
	readdir: Readdir;
include "sqlite.m";
	sqlite: Sqlite;
include "yaml.m";
	yaml: Yaml;
	Prop: import yaml;

Mdindex: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

added := 0;
updated := 0;
skipped := 0;
linkcount := 0;
propcount := 0;
errors := 0;
incremental := 0;
pathprefix := "";

exec(db: ref Sqlite->Conn, sql: string): int
{
	(stmt, rc) := sqlite->prepare(db, sql);
	if(rc != Sqlite->OK || stmt == nil){
		sys->fprint(sys->fildes(2), "mdindex: prepare failed (%d): %s\n", rc, sql);
		return rc;
	}
	src := sqlite->step(stmt);
	sqlite->finalize(stmt);
	if(src != Sqlite->DONE && src != Sqlite->ROW){
		sys->fprint(sys->fildes(2), "mdindex: step failed (%d): %s\n", src, sql);
		return src;
	}
	return Sqlite->OK;
}

has_md_ext(name: string): int
{
	n := len name;
	if(n < 4)
		return 0;
	ext := name[n-3:];
	return ext == ".md" || ext == ".MD" || ext == ".Md";
}

strip_md_ext(name: string): string
{
	if(has_md_ext(name))
		return name[0:len name - 3];
	return name;
}

read_all(path: string): (string, int)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return (nil, -1);

	chunks: list of array of byte;
	totalbytes := 0;
	for(;;){
		buf := array[16384] of byte;
		n := sys->read(fd, buf, len buf);
		if(n < 0)
			return (nil, -1);
		if(n == 0)
			break;
		chunks = buf[0:n] :: chunks;
		totalbytes += n;
	}
	if(totalbytes == 0)
		return ("", 0);

	rev: list of array of byte;
	for(; chunks != nil; chunks = tl chunks)
		rev = hd chunks :: rev;

	all := array[totalbytes] of byte;
	pos := 0;
	for(; rev != nil; rev = tl rev){
		c := hd rev;
		all[pos:] = c;
		pos += len c;
	}
	return (string all, 0);
}

trim(s: string): string
{
	i := 0;
	j := len s;
	while(i < j && (s[i] == ' ' || s[i] == '\t' || s[i] == '\r' || s[i] == '\n'))
		i++;
	while(j > i && (s[j-1] == ' ' || s[j-1] == '\t' || s[j-1] == '\r' || s[j-1] == '\n'))
		j--;
	return s[i:j];
}

extract_tags(content: string): string
{
	tags := "";
	(nil, lines) := sys->tokenize(content, "\n");
	if(lines == nil)
		return "";

	first := trim(hd lines);
	if(first == "---"){
		lines = tl lines;
		in_tags := 0;
		for(; lines != nil; lines = tl lines){
			ln := trim(hd lines);
			if(ln == "---" || ln == "..."){
				lines = tl lines;
				break;
			}
			if(len ln >= 5 && ln[0:5] == "tags:"){
				in_tags = 1;
				rest := trim(ln[5:]);
				if(len rest > 0){
					if(len rest >= 2 && rest[0] == '[' && rest[len rest - 1] == ']')
						rest = rest[1:len rest - 1];
					(nil, parts) := sys->tokenize(rest, ", \t");
					for(; parts != nil; parts = tl parts){
						t := trim(hd parts);
						if(len t > 0){
							if(len tags > 0)
								tags += " ";
							tags += t;
						}
					}
					in_tags = 0;
				}
				continue;
			}
			if(in_tags){
				if(len ln >= 2 && ln[0] == '-' && (ln[1] == ' ' || ln[1] == '\t')){
					t := trim(ln[2:]);
					if(len t > 0){
						if(len tags > 0)
							tags += " ";
						tags += t;
					}
				} else if(len ln > 0) {
					in_tags = 0;
				}
			}
		}
	}
	return tags;
}

# Extract Obsidian [[target]] / [[target|alias]] / [[target#heading]] wikilinks
index_wikilinks(db: ref Sqlite->Conn, src_id: int, body: string)
{
	(dst, drc) := sqlite->prepare(db, "DELETE FROM wikilinks WHERE src_id = ?1;");
	if(drc == Sqlite->OK && dst != nil){
		sqlite->bind_int(dst, 1, src_id);
		sqlite->step(dst);
		sqlite->finalize(dst);
	}
	if(body == nil || len body < 4)
		return;

	n := len body;
	for(i := 0; i + 3 < n; i++){
		if(body[i] == '[' && body[i+1] == '['){
			start := i + 2;
			j := start;
			while(j + 1 < n && !(body[j] == ']' && body[j+1] == ']') && body[j] != '\n')
				j++;
			if(j + 1 < n && body[j] == ']' && body[j+1] == ']'){
				raw := body[start:j];
				# Strip |alias or #heading
				end := len raw;
				for(k := 0; k < end; k++){
					if(raw[k] == '|' || raw[k] == '#'){
						end = k;
						break;
					}
				}
				target := trim(raw[0:end]);
				if(len target > 0){
					(ist, irc) := sqlite->prepare(db,
						"INSERT OR IGNORE INTO wikilinks(src_id, dst_title) VALUES (?1, ?2);");
					if(irc == Sqlite->OK && ist != nil){
						sqlite->bind_int(ist, 1, src_id);
						sqlite->bind_text(ist, 2, target);
						if(sqlite->step(ist) == Sqlite->DONE)
							linkcount++;
						sqlite->finalize(ist);
					}
				}
				i = j + 1;
			}
		}
	}
}

# Extract YAML frontmatter properties into note_props(note_id, key, val)
index_props(db: ref Sqlite->Conn, nid: int, body: string)
{
	(dst, drc) := sqlite->prepare(db, "DELETE FROM note_props WHERE note_id = ?1;");
	if(drc == Sqlite->OK && dst != nil){
		sqlite->bind_int(dst, 1, nid);
		sqlite->step(dst);
		sqlite->finalize(dst);
	}
	if(body == nil || len body < 4)
		return;
	(props, nil) := yaml->frontmatter(body);
	for(pl := props; pl != nil; pl = tl pl){
		p := hd pl;
		for(vl := p.vals; vl != nil; vl = tl vl){
			v := hd vl;
			if(len v == 0) continue;
			(ist, irc) := sqlite->prepare(db,
				"INSERT OR IGNORE INTO note_props(note_id, key, val) VALUES (?1, ?2, ?3);");
			if(irc == Sqlite->OK && ist != nil){
				sqlite->bind_int(ist, 1, nid);
				sqlite->bind_text(ist, 2, p.key);
				sqlite->bind_text(ist, 3, v);
				if(sqlite->step(ist) == Sqlite->DONE)
					propcount++;
				sqlite->finalize(ist);
			}
		}
	}
}

lookup_note(db: ref Sqlite->Conn, recpath: string): (int, int, big)
{
	(st, rc) := sqlite->prepare(db, "SELECT id, mtime, size FROM notes WHERE path = ?1;");
	if(rc != Sqlite->OK || st == nil)
		return (-1, 0, big 0);
	sqlite->bind_text(st, 1, recpath);
	id := -1;
	mt := 0;
	sz := big 0;
	if(sqlite->step(st) == Sqlite->ROW){
		id = sqlite->column_int(st, 0);
		mt = sqlite->column_int(st, 1);
		sz = sqlite->column_big(st, 2);
	}
	sqlite->finalize(st);
	return (id, mt, sz);
}

last_insert_id(db: ref Sqlite->Conn): int
{
	(st, rc) := sqlite->prepare(db, "SELECT last_insert_rowid();");
	if(rc != Sqlite->OK || st == nil)
		return -1;
	id := -1;
	if(sqlite->step(st) == Sqlite->ROW)
		id = sqlite->column_int(st, 0);
	sqlite->finalize(st);
	return id;
}

walk(db: ref Sqlite->Conn, root: string, rel: string)
{
	dir := root;
	if(len rel > 0)
		dir = root + "/" + rel;

	(entries, n) := readdir->init(dir, Readdir->NAME);
	if(n < 0){
		sys->fprint(sys->fildes(2), "mdindex: readdir %s failed: %r\n", dir);
		errors++;
		return;
	}

	for(i := 0; i < n; i++){
		e := entries[i];
		if(len e.name == 0 || e.name[0] == '.')
			continue;
		erel := e.name;
		if(len rel > 0)
			erel = rel + "/" + e.name;
		full := root + "/" + erel;

		if((e.mode & Sys->DMDIR) != 0){
			walk(db, root, erel);
			continue;
		}
		if(!has_md_ext(e.name))
			continue;

		recpath := erel;
		if(len pathprefix > 0)
			recpath = pathprefix + "/" + erel;

		old_id := -1;
		if(incremental){
			(oid, omt, osz) := lookup_note(db, recpath);
			if(oid > 0 && omt == e.mtime && osz == e.length){
				skipped++;
				continue;
			}
			old_id = oid;
		}

		(body, rrc) := read_all(full);
		if(rrc < 0){
			sys->fprint(sys->fildes(2), "mdindex: read %s failed: %r\n", full);
			errors++;
			continue;
		}

		title := strip_md_ext(e.name);
		tags := extract_tags(body);

		if(old_id > 0){
			(st, prc) := sqlite->prepare(db,
				"UPDATE notes SET folder=?1, title=?2, tags=?3, mtime=?4, size=?5, body=?6 WHERE id=?7;");
			if(prc != Sqlite->OK || st == nil){
				sys->fprint(sys->fildes(2), "mdindex: update prepare failed for %s (%d)\n", erel, prc);
				errors++;
				continue;
			}
			sqlite->bind_text(st, 1, rel);
			sqlite->bind_text(st, 2, title);
			sqlite->bind_text(st, 3, tags);
			sqlite->bind_int(st, 4, e.mtime);
			sqlite->bind_big(st, 5, e.length);
			sqlite->bind_text(st, 6, body);
			sqlite->bind_int(st, 7, old_id);
			src := sqlite->step(st);
			sqlite->finalize(st);
			if(src != Sqlite->DONE){
				sys->fprint(sys->fildes(2), "mdindex: update failed for %s (%d)\n", erel, src);
				errors++;
				continue;
			}
			index_wikilinks(db, old_id, body);
			index_props(db, old_id, body);
			updated++;
		} else {
			(st, prc) := sqlite->prepare(db,
				"INSERT INTO notes(folder, title, path, tags, mtime, size, body) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7);");
			if(prc != Sqlite->OK || st == nil){
				sys->fprint(sys->fildes(2), "mdindex: prepare failed for %s (%d)\n", erel, prc);
				errors++;
				continue;
			}
			sqlite->bind_text(st, 1, rel);
			sqlite->bind_text(st, 2, title);
			sqlite->bind_text(st, 3, recpath);
			sqlite->bind_text(st, 4, tags);
			sqlite->bind_int(st, 5, e.mtime);
			sqlite->bind_big(st, 6, e.length);
			sqlite->bind_text(st, 7, body);
			src := sqlite->step(st);
			sqlite->finalize(st);
			if(src != Sqlite->DONE){
				sys->fprint(sys->fildes(2), "mdindex: insert failed for %s (%d)\n", erel, src);
				errors++;
				continue;
			}
			nid := last_insert_id(db);
			if(nid > 0){
				index_wikilinks(db, nid, body);
				index_props(db, nid, body);
			}
			added++;
		}
	}
}

rebuild_wikilinks(db: ref Sqlite->Conn)
{
	exec(db, "DELETE FROM wikilinks;");
	(st, rc) := sqlite->prepare(db, "SELECT id, body FROM notes ORDER BY id;");
	if(rc != Sqlite->OK || st == nil)
		return;
	ids := array[256] of int;
	bodies := array[256] of string;
	n := 0;
	for(;;){
		src := sqlite->step(st);
		if(src != Sqlite->ROW)
			break;
		if(n >= len ids){
			ni := array[len ids * 2] of int;
			ni[0:] = ids;
			ids = ni;
			nb := array[len bodies * 2] of string;
			nb[0:] = bodies;
			bodies = nb;
		}
		ids[n] = sqlite->column_int(st, 0);
		bodies[n] = sqlite->column_text(st, 1);
		n++;
	}
	sqlite->finalize(st);

	for(i := 0; i < n; i++){
		index_wikilinks(db, ids[i], bodies[i]);
		index_props(db, ids[i], bodies[i]);
	}
	sys->print("rebuilt wikilinks & YAML props across %d notes: %d links, %d props\n", n, linkcount, propcount);
}

ensure_schema(db: ref Sqlite->Conn)
{
	if(exec(db,
		"CREATE TABLE IF NOT EXISTS notes (" +
		"  id INTEGER PRIMARY KEY," +
		"  folder TEXT NOT NULL," +
		"  title TEXT NOT NULL," +
		"  path TEXT NOT NULL UNIQUE," +
		"  tags TEXT NOT NULL," +
		"  mtime INTEGER NOT NULL," +
		"  size INTEGER NOT NULL," +
		"  body TEXT NOT NULL" +
		");") != Sqlite->OK)
		raise "fail:schema";

	if(exec(db,
		"CREATE VIRTUAL TABLE IF NOT EXISTS notes_fts USING fts5(" +
		"  folder," +
		"  title," +
		"  tags," +
		"  body," +
		"  content='notes'," +
		"  content_rowid='id'," +
		"  tokenize='porter unicode61'" +
		");") != Sqlite->OK)
		raise "fail:fts5";

	exec(db,
		"CREATE TRIGGER IF NOT EXISTS notes_ai AFTER INSERT ON notes BEGIN " +
		"  INSERT INTO notes_fts(rowid, folder, title, tags, body) " +
		"  VALUES (new.id, new.folder, new.title, new.tags, new.body); " +
		"END;");
	exec(db,
		"CREATE TRIGGER IF NOT EXISTS notes_ad AFTER DELETE ON notes BEGIN " +
		"  INSERT INTO notes_fts(notes_fts, rowid, folder, title, tags, body) " +
		"  VALUES ('delete', old.id, old.folder, old.title, old.tags, old.body); " +
		"END;");
	exec(db,
		"CREATE TRIGGER IF NOT EXISTS notes_au AFTER UPDATE ON notes BEGIN " +
		"  INSERT INTO notes_fts(notes_fts, rowid, folder, title, tags, body) " +
		"  VALUES ('delete', old.id, old.folder, old.title, old.tags, old.body); " +
		"  INSERT INTO notes_fts(rowid, folder, title, tags, body) " +
		"  VALUES (new.id, new.folder, new.title, new.tags, new.body); " +
		"END;");

	exec(db,
		"CREATE TABLE IF NOT EXISTS wikilinks (" +
		"  src_id INTEGER NOT NULL," +
		"  dst_title TEXT NOT NULL," +
		"  PRIMARY KEY (src_id, dst_title)" +
		");");
	exec(db, "CREATE INDEX IF NOT EXISTS idx_wikilinks_dst ON wikilinks(dst_title);");
	exec(db,
		"CREATE TABLE IF NOT EXISTS note_props (" +
		"  note_id INTEGER NOT NULL," +
		"  key TEXT NOT NULL," +
		"  val TEXT NOT NULL," +
		"  PRIMARY KEY (note_id, key, val)" +
		");");
	exec(db, "CREATE INDEX IF NOT EXISTS idx_note_props_kv ON note_props(key, val);");
	exec(db, "CREATE INDEX IF NOT EXISTS idx_note_props_note ON note_props(note_id);");
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	readdir = load Readdir Readdir->PATH;
	sqlite = load Sqlite Sqlite->PATH;
	yaml = load Yaml Yaml->PATH;
	if(yaml != nil)
		yaml->init();

	if(readdir == nil || sqlite == nil || yaml == nil){
		sys->fprint(sys->fildes(2), "mdindex: failed to load modules: %r\n");
		raise "fail:load";
	}

	dbpath := "/usr/inferno/obsidian.db";
	rootdir := "/tmp/obsidian_sync";
	wikionly := 0;
	incremental = 0;
	pathprefix = "";

	if(args != nil)
		args = tl args;
	while(args != nil){
		a := hd args;
		args = tl args;
		if(a == "-i"){
			incremental = 1;
		} else if(a == "-w"){
			wikionly = 1;
			incremental = 1;
		} else if(a == "-o" && args != nil){
			dbpath = hd args;
			args = tl args;
		} else if(a == "-r" && args != nil){
			rootdir = hd args;
			args = tl args;
		} else if(a == "-p" && args != nil){
			pathprefix = hd args;
			args = tl args;
		} else {
			sys->fprint(sys->fildes(2), "usage: mdindex [-i] [-w] [-o dbpath] [-r rootdir] [-p pathprefix]\n");
			raise "fail:usage";
		}
	}

	if(!incremental && !wikionly)
		sys->remove(dbpath);

	(db, rc) := sqlite->open(dbpath);
	if(rc != Sqlite->OK || db == nil){
		sys->fprint(sys->fildes(2), "mdindex: cannot open %s (rc=%d)\n", dbpath, rc);
		raise "fail:open";
	}

	exec(db, "PRAGMA synchronous = OFF;");
	exec(db, "PRAGMA journal_mode = MEMORY;");
	ensure_schema(db);

	exec(db, "BEGIN TRANSACTION;");
	if(wikionly){
		rebuild_wikilinks(db);
	} else {
		walk(db, rootdir, "");
	}
	exec(db, "COMMIT;");
	if(!wikionly)
		exec(db, "INSERT INTO notes_fts(notes_fts) VALUES('optimize');");
	sqlite->close(db);

	if(!wikionly)
		sys->print("mdindex %s: +%d added, ~%d updated, =%d unchanged, %d wikilinks (%d errors)\n",
			dbpath, added, updated, skipped, linkcount, errors);
}
