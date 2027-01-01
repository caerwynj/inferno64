implement Wikifs;

#
# wikifs — Markdown-native Wiki Styx filesystem for Inferno.
#
# Stores pages directly as `<dir>/<Slug>.md` (interoperable with Obsidian,
# Brutus, and standard editors) while archiving revisions in
# `<dir>/.history/<Slug>/<timestamp>.md`.
#
# Exposes a Plan 9 wikifs-compatible Styx tree:
#   /map                   — `num slug title\n` index of all pages
#   /index.html            — HTML directory of all wiki pages
#   /new                   — Plan 9 Wiki commit endpoint (compatible with Acme Wiki)
#   /<slug>/ (and /<num>/) — page directory:
#       current            — Plan 9 Wiki format (`Title\nD<mtime>\n#<line>\n...`)
#       index.md           — raw Markdown (readable AND writable!)
#       index.txt          — plain text
#       index.html         — HTML rendered from Markdown (with [[wikilinks]])
#       history.txt        — revision list
#       history.html       — HTML revision list
#       <timestamp>/       — archived revision directory (index.md, index.html)
#
# Usage:
#   wikifs [-s] [-d wikidir] [-m mntpt]
#     -s        serve Styx on stdin/stdout (for `mount -A -c {wikifs -s ...}`)
#     -d dir    backing directory of .md files (default /usr/inferno/wiki)
#     -m mntpt  mountpoint when not using -s (default /n/wiki)
#

include "sys.m";
	sys: Sys;
	sprint, fprint, fildes, open, create, read, write, stat, pipe, mount,
	OREAD, OWRITE, ORDWR, DMDIR, QTDIR, QTFILE: import sys;
include "draw.m";
include "styx.m";
	styx: Styx;
	Rmsg, Tmsg: import styx;
include "styxservers.m";
	styxservers: Styxservers;
	Styxserver, Fid, Navigator, Navop, readbytes: import styxservers;
	Enotdir, Enotfound, Eperm: import Styxservers;
include "readdir.m";
	readdir: Readdir;
include "daytime.m";
	daytime: Daytime;
include "string.m";
	str: String;
include "arg.m";
	arg: Arg;

Wikifs: module {
	init: fn(nil: ref Draw->Context, args: list of string);
};

Page: adt {
	num: int;
	slug: string;
	title: string;
	mtime: int;
};

# Qid encoding: (kind << 48) | (page_num << 24) | (rev_idx << 8) | file_id
Kroot, Kmap, Kindex, Knew, Kpagedir, Kpagefile, Krevdir, Krevfile: con iota;

Fcurrent, Fmd, Ftxt, Fhtml, Fhisttxt, Fhisthtml: con iota;

pfiles := array[] of {
	"current",
	"index.md",
	"index.txt",
	"index.html",
	"history.txt",
	"history.html",
};

rfiles := array[] of {
	"index.md",
	"index.html",
};

wikidir := "/usr/inferno/wiki";
mntpt := "/n/wiki";
stdioflag := 0;

pages: array of ref Page;
srv: ref Styxserver;

mkqid(kind, pnum, rev, fid: int): big
{
	return (big kind << 48) | (big pnum << 24) | (big rev << 8) | big fid;
}
qkind(q: big): int { return int ((q >> 48) & big 16rFF); }
qpnum(q: big): int { return int ((q >> 24) & big 16rFFFFFF); }
qrev(q: big): int  { return int ((q >> 8) & big 16rFFFF); }
qfid(q: big): int  { return int (q & big 16rFF); }

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	styx = load Styx Styx->PATH;
	styx->init();
	styxservers = load Styxservers Styxservers->PATH;
	styxservers->init(styx);
	readdir = load Readdir Readdir->PATH;
	daytime = load Daytime Daytime->PATH;
	str = load String String->PATH;
	arg = load Arg Arg->PATH;

	arg->init(args);
	arg->setusage("wikifs [-s] [-d wikidir] [-m mntpt]");
	while((c := arg->opt()) != 0)
		case c {
		's' => stdioflag = 1;
		'd' => wikidir = arg->earg();
		'm' => mntpt = arg->earg();
		* => arg->usage();
		}

	ensuredir(wikidir);
	ensuredir(wikidir + "/.history");
	refresh_pages();

	navops := chan of ref Navop;
	spawn navigator(navops);

	if(stdioflag) {
		tchan: chan of ref Tmsg;
		(tchan, srv) = Styxserver.new(fildes(0), Navigator.new(navops), mkqid(Kroot, 0, 0, 0));
		serve(tchan, navops);
	} else {
		p := array[2] of ref Sys->FD;
		if(pipe(p) < 0) {
			fprint(fildes(2), "wikifs: pipe: %r\n");
			raise "fail:pipe";
		}
		sync := chan of int;
		spawn runserver(p[0], navops, sync);
		<-sync;
		p[0] = nil;
		if(mount(p[1], nil, mntpt, Sys->MREPL|Sys->MCREATE, nil) < 0) {
			fprint(fildes(2), "wikifs: mount %s: %r\n", mntpt);
			raise "fail:mount";
		}
		p[1] = nil;
	}
}

runserver(fd: ref Sys->FD, navops: chan of ref Navop, sync: chan of int)
{
	sys->pctl(Sys->NEWPGRP, nil);
	tchan: chan of ref Tmsg;
	(tchan, srv) = Styxserver.new(fd, Navigator.new(navops), mkqid(Kroot, 0, 0, 0));
	sync <-= 1;
	serve(tchan, navops);
}

serve(tchan: chan of ref Tmsg, navops: chan of ref Navop)
{
	while((gm := <-tchan) != nil) {
		pick m := gm {
		Readerror =>
			break;
		Create =>
			# Allow `> /n/wiki/<slug>/index.md` (which shell opens via Tcreate)
			c := srv.getfid(m.fid);
			if(c != nil && qkind(c.path) == Kpagedir && m.name == "index.md") {
				q := mkqid(Kpagefile, qpnum(c.path), 0, Fmd);
				(d, err) := statqid(q);
				if(err != nil)
					srv.reply(ref Rmsg.Error(m.tag, err));
				else {
					c.open(m.mode, d.qid);
					c.path = q;
					c.data = nil;
					srv.reply(ref Rmsg.Create(m.tag, d.qid, srv.iounit()));
				}
			} else {
				srv.reply(ref Rmsg.Error(m.tag, Eperm));
			}
		Open =>
			(fid, mode, d, err) := srv.canopen(m);
			if(err != nil) {
				srv.reply(ref Rmsg.Error(m.tag, err));
				continue;
			}
			fid.open(mode, d.qid);
			fid.data = nil;
			srv.reply(ref Rmsg.Open(m.tag, d.qid, srv.iounit()));
		Read =>
			(fid, err) := srv.canread(m);
			if(err != nil) {
				srv.reply(ref Rmsg.Error(m.tag, err));
				continue;
			}
			if(fid.qtype & QTDIR) {
				srv.read(m);
				continue;
			}
			k := qkind(fid.path);
			if(k == Knew) {
				if(fid.data == nil)
					srv.reply(readbytes(m, array[0] of byte));
				else
					srv.reply(readbytes(m, fid.data));
			} else {
				data := genfile(fid.path);
				srv.reply(readbytes(m, data));
			}
		Write =>
			(fid, err) := srv.canwrite(m);
			if(err != nil) {
				srv.reply(ref Rmsg.Error(m.tag, err));
				continue;
			}
			k := qkind(fid.path);
			if(k == Knew) {
				if(len m.data > 0) {
					fid.data = appendbytes(fid.data, m.data);
					srv.reply(ref Rmsg.Write(m.tag, len m.data));
				} else {
					# Zero-byte commit (Plan 9 wikifs / Acme Wiki protocol)
					(slug, cerr) := commit_new(string fid.data);
					if(cerr != nil) {
						fid.data = nil;
						srv.reply(ref Rmsg.Error(m.tag, cerr));
					} else {
						fid.data = array of byte slug;
						srv.reply(ref Rmsg.Write(m.tag, 0));
					}
				}
			} else if(k == Kpagefile && qfid(fid.path) == Fmd) {
				if(m.offset == big 0)
					fid.data = m.data;
				else
					fid.data = appendbytes(fid.data, m.data);
				pg := findpage_num(qpnum(fid.path));
				if(pg != nil)
					save_markdown(pg.slug, string fid.data);
				srv.reply(ref Rmsg.Write(m.tag, len m.data));
			} else {
				srv.reply(ref Rmsg.Error(m.tag, Eperm));
			}
		Clunk =>
			fid := srv.getfid(m.fid);
			if(fid != nil && qkind(fid.path) == Knew && fid.isopen && len fid.data > 0) {
				# Allow simple `cat page > /n/wiki/new` without explicit 0-byte write
				s := string fid.data;
				if(hasnl(s))
					commit_new(s);
			}
			srv.default(gm);
		* =>
			srv.default(gm);
		}
	}
	navops <-= nil;
}

navigator(navops: chan of ref Navop)
{
	while((op := <-navops) != nil) {
		refresh_pages();
		pick m := op {
		Stat =>
			m.reply <-= statqid(m.path);
		Walk =>
			m.reply <-= walkqid(m.path, m.name);
		Readdir =>
			readdirqid(m);
		}
	}
}

mkdir_dir(name: string, qid: big, mtime: int): ref Sys->Dir
{
	d := ref sys->zerodir;
	d.name = name;
	d.uid = "wikifs";
	d.gid = "wikifs";
	d.muid = "wikifs";
	d.qid = Sys->Qid(qid, 0, QTDIR);
	d.mode = DMDIR | 8r775;
	d.mtime = mtime;
	d.atime = mtime;
	return d;
}

mkfile_dir(name: string, qid: big, perm: int, length: big, mtime: int): ref Sys->Dir
{
	d := ref sys->zerodir;
	d.name = name;
	d.uid = "wikifs";
	d.gid = "wikifs";
	d.muid = "wikifs";
	d.qid = Sys->Qid(qid, 0, QTFILE);
	d.mode = perm;
	d.length = length;
	d.mtime = mtime;
	d.atime = mtime;
	return d;
}

statqid(q: big): (ref Sys->Dir, string)
{
	now := daytime->now();
	case qkind(q) {
	Kroot =>
		return (mkdir_dir("/", q, now), nil);
	Kmap =>
		b := genfile(q);
		return (mkfile_dir("map", q, 8r444, big len b, now), nil);
	Kindex =>
		b := genfile(q);
		return (mkfile_dir("index.html", q, 8r444, big len b, now), nil);
	Knew =>
		return (mkfile_dir("new", q, 8r666, big 0, now), nil);
	Kpagedir =>
		pg := findpage_num(qpnum(q));
		if(pg == nil)
			return (nil, Enotfound);
		return (mkdir_dir(pg.slug, q, pg.mtime), nil);
	Kpagefile =>
		pg := findpage_num(qpnum(q));
		f := qfid(q);
		if(pg == nil || f < 0 || f >= len pfiles)
			return (nil, Enotfound);
		perm := 8r444;
		if(f == Fmd)
			perm = 8r666;
		b := genfile(q);
		return (mkfile_dir(pfiles[f], q, perm, big len b, pg.mtime), nil);
	Krevdir =>
		pg := findpage_num(qpnum(q));
		if(pg == nil)
			return (nil, Enotfound);
		revs := list_revs(pg.slug);
		r := qrev(q);
		if(r < 0 || r >= len revs)
			return (nil, Enotfound);
		return (mkdir_dir(revs[r], q, int revs[r]), nil);
	Krevfile =>
		pg := findpage_num(qpnum(q));
		f := qfid(q);
		if(pg == nil || f < 0 || f >= len rfiles)
			return (nil, Enotfound);
		b := genfile(q);
		return (mkfile_dir(rfiles[f], q, 8r444, big len b, pg.mtime), nil);
	}
	return (nil, Enotfound);
}

walkqid(q: big, name: string): (ref Sys->Dir, string)
{
	if(name == "..") {
		case qkind(q) {
		Kroot => return statqid(q);
		Kpagedir => return statqid(mkqid(Kroot, 0, 0, 0));
		Krevdir => return statqid(mkqid(Kpagedir, qpnum(q), 0, 0));
		* => return (nil, Enotdir);
		}
	}
	case qkind(q) {
	Kroot =>
		if(name == "map") return statqid(mkqid(Kmap, 0, 0, 0));
		if(name == "index.html") return statqid(mkqid(Kindex, 0, 0, 0));
		if(name == "new") return statqid(mkqid(Knew, 0, 0, 0));
		pg := findpage_name(name);
		if(pg != nil)
			return statqid(mkqid(Kpagedir, pg.num, 0, 0));
		return (nil, Enotfound);
	Kpagedir =>
		pg := findpage_num(qpnum(q));
		if(pg == nil)
			return (nil, Enotfound);
		for(i := 0; i < len pfiles; i++)
			if(pfiles[i] == name)
				return statqid(mkqid(Kpagefile, pg.num, 0, i));
		revs := list_revs(pg.slug);
		for(i = 0; i < len revs; i++)
			if(revs[i] == name)
				return statqid(mkqid(Krevdir, pg.num, i, 0));
		return (nil, Enotfound);
	Krevdir =>
		for(i := 0; i < len rfiles; i++)
			if(rfiles[i] == name)
				return statqid(mkqid(Krevfile, qpnum(q), qrev(q), i));
		return (nil, Enotfound);
	}
	return (nil, Enotdir);
}

readdirqid(m: ref Navop.Readdir)
{
	ents: list of ref Sys->Dir;
	now := daytime->now();
	case qkind(m.path) {
	Kroot =>
		ents = mkfile_dir("map", mkqid(Kmap, 0, 0, 0), 8r444, big 0, now) :: ents;
		ents = mkfile_dir("index.html", mkqid(Kindex, 0, 0, 0), 8r444, big 0, now) :: ents;
		ents = mkfile_dir("new", mkqid(Knew, 0, 0, 0), 8r666, big 0, now) :: ents;
		for(i := 0; i < len pages; i++)
			ents = mkdir_dir(pages[i].slug, mkqid(Kpagedir, pages[i].num, 0, 0), pages[i].mtime) :: ents;
	Kpagedir =>
		pg := findpage_num(qpnum(m.path));
		if(pg != nil) {
			for(i := 0; i < len pfiles; i++) {
				perm := 8r444;
				if(i == Fmd) perm = 8r666;
				ents = mkfile_dir(pfiles[i], mkqid(Kpagefile, pg.num, 0, i), perm, big 0, pg.mtime) :: ents;
			}
			revs := list_revs(pg.slug);
			for(i = 0; i < len revs; i++)
				ents = mkdir_dir(revs[i], mkqid(Krevdir, pg.num, i, 0), int revs[i]) :: ents;
		}
	Krevdir =>
		pg := findpage_num(qpnum(m.path));
		if(pg != nil) {
			for(i := 0; i < len rfiles; i++)
				ents = mkfile_dir(rfiles[i], mkqid(Krevfile, pg.num, qrev(m.path), i), 8r444, big 0, pg.mtime) :: ents;
		}
	}
	# Reverse to preserve order
	rev: list of ref Sys->Dir;
	for(l := ents; l != nil; l = tl l)
		rev = hd l :: rev;

	idx := 0;
	sent := 0;
	for(l = rev; l != nil; l = tl l) {
		if(idx >= m.offset) {
			if(sent >= m.count)
				break;
			m.reply <-= (hd l, nil);
			sent++;
		}
		idx++;
	}
	m.reply <-= (nil, nil);
}

# --- Page Indexing & Storage --------------------------------------------

refresh_pages()
{
	(dirs, n) := readdir->init(wikidir, Readdir->NAME);
	plist: list of ref Page;
	home: ref Page;
	for(i := 0; i < n; i++) {
		name := dirs[i].name;
		if(len name > 3 && name[len name - 3:] == ".md") {
			slug := name[:len name - 3];
			title := slug_to_title(slug);
			pg := ref Page(0, slug, title, dirs[i].mtime);
			if(tolower(slug) == "home" && home == nil)
				home = pg;
			else
				plist = pg :: plist;
		}
	}
	# Reverse plist so alphabetical
	ordered: list of ref Page;
	for(l := plist; l != nil; l = tl l)
		ordered = hd l :: ordered;
	if(home != nil)
		ordered = home :: ordered;

	pages = array[len ordered] of ref Page;
	idx := 0;
	for(l = ordered; l != nil; l = tl l) {
		p := hd l;
		p.num = idx + 1;
		pages[idx++] = p;
	}
}

findpage_num(num: int): ref Page
{
	if(num >= 1 && num <= len pages)
		return pages[num - 1];
	return nil;
}

findpage_name(name: string): ref Page
{
	# Numeric alias? (e.g. "1" -> Home)
	if(isdigits(name)) {
		n := int name;
		return findpage_num(n);
	}
	low := tolower(slugify(name));
	for(i := 0; i < len pages; i++) {
		if(pages[i].slug == name || tolower(pages[i].slug) == low)
			return pages[i];
	}
	return nil;
}

list_revs(slug: string): array of string
{
	hdir := wikidir + "/.history/" + slug;
	(dirs, n) := readdir->init(hdir, Readdir->NAME);
	if(n <= 0)
		return array[0] of string;
	out: list of string;
	for(i := 0; i < n; i++) {
		nm := dirs[i].name;
		if(len nm > 3 && nm[len nm - 3:] == ".md")
			out = nm[:len nm - 3] :: out;
	}
	arr := array[len out] of string;
	j := 0;
	for(l := out; l != nil; l = tl l)
		arr[j++] = hd l;
	return arr;
}

# --- Commit & Persistence -----------------------------------------------

commit_new(raw: string): (string, string)
{
	if(len raw == 0)
		return ("", "empty wiki submission");
	# Line 1: title
	(title, rest) := splitline(raw);
	title = trimws(title);
	if(title == "")
		return ("", "missing page title");
	slug := slugify(title);
	if(slug == "")
		return ("", "invalid page title");

	# Skip Plan 9 wikifs header lines (D..., A..., C...) and leading blank lines
	while(len rest > 0) {
		(ln, nxt) := splitline(rest);
		if(ln == "") {
			rest = nxt;
			continue;
		}
		if(len ln >= 1 && (ln[0] == 'D' || ln[0] == 'A' || ln[0] == 'C')) {
			if(ln[0] == 'D' && len ln > 1 && isdigits(ln[1:])) {
				rest = nxt;
				continue;
			}
			if(ln[0] == 'A' || ln[0] == 'C') {
				rest = nxt;
				continue;
			}
		}
		break;
	}

	if(save_markdown(slug, rest) < 0)
		return ("", sprint("save %s: %r", slug));
	refresh_pages();
	return (slug, nil);
}

save_markdown(slug, body: string): int
{
	path := wikidir + "/" + slug + ".md";
	(ok, d) := stat(path);
	if(ok >= 0) {
		# Archive previous revision
		old := readfile(path);
		hdir := wikidir + "/.history/" + slug;
		ensuredir(hdir);
		ts := d.mtime;
		if(ts <= 0)
			ts = daytime->now();
		writefile(sprint("%s/%d.md", hdir, ts), old);
	}
	return writefile(path, body);
}

# --- File Generators & Markdown-to-HTML ---------------------------------

genfile(q: big): array of byte
{
	case qkind(q) {
	Kmap =>
		s := "";
		for(i := 0; i < len pages; i++)
			s += sprint("%d %s %s\n", pages[i].num, pages[i].slug, pages[i].title);
		return array of byte s;
	Kindex =>
		s := "<!doctype html><html><head><meta charset=\"utf-8\"><title>Inferno Wiki</title>" +
			"<style>body{font-family:sans-serif;max-width:48em;margin:2em auto;padding:0 1em;line-height:1.5;}</style></head><body>\n" +
			"<h1>Inferno Wiki</h1><ul>\n";
		for(i := 0; i < len pages; i++)
			s += sprint("<li><a href=\"/%s/index.html\">%s</a></li>\n", pages[i].slug, html_esc(pages[i].title));
		s += "</ul></body></html>\n";
		return array of byte s;
	Kpagefile =>
		pg := findpage_num(qpnum(q));
		if(pg == nil)
			return array[0] of byte;
		md := readfile(wikidir + "/" + pg.slug + ".md");
		case qfid(q) {
		Fcurrent =>
			out := sprint("%s\nD%d\n", pg.title, pg.mtime);
			rest := md;
			while(len rest > 0) {
				(ln, nxt) := splitline(rest);
				out += "#" + ln + "\n";
				rest = nxt;
			}
			return array of byte out;
		Fmd =>
			return array of byte md;
		Ftxt =>
			return array of byte (pg.title + "\n" + md);
		Fhtml =>
			return array of byte md_to_html(pg.title, md);
		Fhisttxt =>
			revs := list_revs(pg.slug);
			s := sprint("History for %s (%d saved revisions)\n", pg.title, len revs);
			for(i := 0; i < len revs; i++)
				s += sprint("%s  %s\n", revs[i], daytime->text(daytime->local(int revs[i])));
			return array of byte s;
		Fhisthtml =>
			revs := list_revs(pg.slug);
			s := sprint("<!doctype html><html><head><title>History: %s</title></head><body><h1>History: %s</h1><ul>\n",
				html_esc(pg.title), html_esc(pg.title));
			for(i := 0; i < len revs; i++)
				s += sprint("<li><a href=\"/%s/%s/index.html\">%s</a> (%s)</li>\n",
					pg.slug, revs[i], revs[i], html_esc(daytime->text(daytime->local(int revs[i]))));
			s += "</ul></body></html>\n";
			return array of byte s;
		}
	Krevfile =>
		pg := findpage_num(qpnum(q));
		if(pg == nil)
			return array[0] of byte;
		revs := list_revs(pg.slug);
		r := qrev(q);
		if(r < 0 || r >= len revs)
			return array[0] of byte;
		md := readfile(sprint("%s/.history/%s/%s.md", wikidir, pg.slug, revs[r]));
		if(qfid(q) == 0)
			return array of byte md;
		return array of byte md_to_html(pg.title + " (" + revs[r] + ")", md);
	}
	return array[0] of byte;
}

md_to_html(title, md: string): string
{
	out := "<!doctype html><html><head><meta charset=\"utf-8\"><title>" + html_esc(title) +
		"</title><style>body{font-family:sans-serif;max-width:48em;margin:2em auto;padding:0 1em;line-height:1.55;}" +
		"pre{background:#f4f4f4;padding:0.8em;overflow-x:auto;}code{background:#f4f4f4;padding:0.1em 0.3em;}" +
		"nav{border-bottom:1px solid #ccc;padding-bottom:0.5em;margin-bottom:1em;}</style></head><body>\n" +
		"<nav><a href=\"/index.html\">All Pages</a> | <a href=\"/Home/index.html\">Home</a> | <a href=\"history.html\">History</a> | <a href=\"index.md\">Raw Markdown</a></nav>\n";

	inpre := 0;
	inul := 0;
	rest := md;
	while(len rest > 0) {
		(ln, nxt) := splitline(rest);
		rest = nxt;
		if(len ln >= 3 && ln[:3] == "```") {
			if(inul) { out += "</ul>\n"; inul = 0; }
			if(!inpre) { out += "<pre><code>"; inpre = 1; }
			else { out += "</code></pre>\n"; inpre = 0; }
			continue;
		}
		if(inpre) {
			out += html_esc(ln) + "\n";
			continue;
		}
		if(trimws(ln) == "") {
			if(inul) { out += "</ul>\n"; inul = 0; }
			continue;
		}
		# Headings
		h := 0;
		while(h < len ln && h < 6 && ln[h] == '#')
			h++;
		if(h > 0 && h < len ln && ln[h] == ' ') {
			if(inul) { out += "</ul>\n"; inul = 0; }
			out += sprint("<h%d>%s</h%d>\n", h, inline_md(ln[h+1:]), h);
			continue;
		}
		# Bullet list
		t := triml(ln);
		if(len t >= 2 && (t[0] == '-' || t[0] == '*') && t[1] == ' ') {
			if(!inul) { out += "<ul>\n"; inul = 1; }
			out += "<li>" + inline_md(t[2:]) + "</li>\n";
			continue;
		}
		if(inul) { out += "</ul>\n"; inul = 0; }
		out += "<p>" + inline_md(ln) + "</p>\n";
	}
	if(inul) out += "</ul>\n";
	if(inpre) out += "</code></pre>\n";
	out += "</body></html>\n";
	return out;
}

inline_md(s: string): string
{
	out := "";
	i := 0;
	n := len s;
	while(i < n) {
		# [[WikiLink]] or [[WikiLink|label]]
		if(i+1 < n && s[i] == '[' && s[i+1] == '[') {
			end := findstr(s, "]]", i+2);
			if(end > i+2) {
				inner := s[i+2:end];
				target := inner;
				label := inner;
				bar := findstr(inner, "|", 0);
				if(bar >= 0) {
					target = inner[:bar];
					label = inner[bar+1:];
				}
				out += sprint("<a href=\"/%s/index.html\">%s</a>", slugify(target), html_esc(label));
				i = end + 2;
				continue;
			}
		}
		# [label](url)
		if(s[i] == '[') {
			rb := findstr(s, "](", i+1);
			if(rb > i+1) {
				rp := findstr(s, ")", rb+2);
				if(rp > rb+2) {
					label := s[i+1:rb];
					url := s[rb+2:rp];
					out += sprint("<a href=\"%s\">%s</a>", html_esc(url), html_esc(label));
					i = rp + 1;
					continue;
				}
			}
		}
		# `code`
		if(s[i] == '`') {
			end := findstr(s, "`", i+1);
			if(end > i+1) {
				out += "<code>" + html_esc(s[i+1:end]) + "</code>";
				i = end + 1;
				continue;
			}
		}
		# **bold**
		if(i+1 < n && s[i] == '*' && s[i+1] == '*') {
			end := findstr(s, "**", i+2);
			if(end > i+2) {
				out += "<strong>" + html_esc(s[i+2:end]) + "</strong>";
				i = end + 2;
				continue;
			}
		}
		out += html_char(s[i]);
		i++;
	}
	return out;
}

# --- Helpers ------------------------------------------------------------

html_char(c: int): string
{
	case c {
	'&' => return "&amp;";
	'<' => return "&lt;";
	'>' => return "&gt;";
	'"' => return "&quot;";
	}
	r := "";
	r[0] = c;
	return r;
}

html_esc(s: string): string
{
	out := "";
	for(i := 0; i < len s; i++)
		out += html_char(s[i]);
	return out;
}

findstr(s, sub: string, start: int): int
{
	ns := len s;
	nsub := len sub;
	for(i := start; i + nsub <= ns; i++)
		if(s[i:i+nsub] == sub)
			return i;
	return -1;
}

slugify(s: string): string
{
	s = trimws(s);
	out := "";
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c == ' ' || c == '\t')
			out[len out] = '_';
		else if((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
			(c >= '0' && c <= '9') || c == '_' || c == '-')
			out[len out] = c;
	}
	return out;
}

slug_to_title(slug: string): string
{
	out := "";
	for(i := 0; i < len slug; i++) {
		if(slug[i] == '_')
			out[len out] = ' ';
		else
			out[len out] = slug[i];
	}
	return out;
}

tolower(s: string): string
{
	out := "";
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c >= 'A' && c <= 'Z')
			c += 'a' - 'A';
		out[len out] = c;
	}
	return out;
}

isdigits(s: string): int
{
	if(len s == 0) return 0;
	for(i := 0; i < len s; i++)
		if(s[i] < '0' || s[i] > '9')
			return 0;
	return 1;
}

hasnl(s: string): int
{
	for(i := 0; i < len s; i++)
		if(s[i] == '\n')
			return 1;
	return 0;
}

splitline(s: string): (string, string)
{
	for(i := 0; i < len s; i++)
		if(s[i] == '\n') {
			ln := s[:i];
			if(len ln > 0 && ln[len ln - 1] == '\r')
				ln = ln[:len ln - 1];
			return (ln, s[i+1:]);
		}
	return (s, "");
}

triml(s: string): string
{
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t'))
		i++;
	return s[i:];
}

trimws(s: string): string
{
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\r' || s[i] == '\n'))
		i++;
	j := len s;
	while(j > i && (s[j-1] == ' ' || s[j-1] == '\t' || s[j-1] == '\r' || s[j-1] == '\n'))
		j--;
	return s[i:j];
}

ensuredir(path: string)
{
	(ok, nil) := stat(path);
	if(ok < 0)
		create(path, OREAD, DMDIR | 8r775);
}

readfile(path: string): string
{
	fd := open(path, OREAD);
	if(fd == nil)
		return "";
	buf := array[8192] of byte;
	out := "";
	while((n := read(fd, buf, len buf)) > 0)
		out += string buf[:n];
	return out;
}

writefile(path, s: string): int
{
	fd := create(path, OWRITE, 8r664);
	if(fd == nil)
		return -1;
	b := array of byte s;
	if(len b == 0)
		return 0;
	if(write(fd, b, len b) != len b)
		return -1;
	return 0;
}

appendbytes(a, b: array of byte): array of byte
{
	na := len a;
	nb := len b;
	c := array[na + nb] of byte;
	if(na > 0)
		c[0:] = a;
	if(nb > 0)
		c[na:] = b;
	return c;
}
