implement Rssfs;

#
# rssfs — Smol-Web RSS 2.0 / Atom Styx Aggregator for Inferno.
#
# Subscribes to RSS/Atom URLs (stored in `<feedsfile>`, default
# `/usr/inferno/lib/rss.feeds`, one `name url` per line) or local XML files
# (for offline/test feeds), fetches them on demand via `hget` (or direct file
# read), parses items with XML tag scanning, and serves them as a Styx tree:
#
#   /feeds                  — list of subscribed feeds (`name url`)
#   /ctl                    — write `add <name> <url>`, `del <name>`, `refresh`
#   /latest                 — aggregated Markdown digest across all feeds
#   /<feed>/index.txt       — item list for <feed>
#   /<feed>/<N>.md          — individual article in Markdown
#
# Usage:
#   rssfs [-s] [-f feedsfile] [-m mntpt]
#

include "sys.m";
	sys: Sys;
	sprint, fprint, fildes, open, create, read, write, stat, pipe, dup, pctl, mount,
	OREAD, OWRITE, DMDIR, QTDIR, QTFILE: import sys;
include "draw.m";
include "styx.m";
	styx: Styx;
	Rmsg, Tmsg: import styx;
include "styxservers.m";
	styxservers: Styxservers;
	Styxserver, Fid, Navigator, Navop, readbytes: import styxservers;
	Enotdir, Enotfound, Eperm: import Styxservers;
include "sh.m";
	sh: Sh;
include "daytime.m";
	daytime: Daytime;
include "arg.m";
	arg: Arg;

Rssfs: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

Item: adt {
	title: string;
	link: string;
	date: string;
	summary: string;
};

Feed: adt {
	name: string;
	url: string;
	updated: int;
	items: array of ref Item;
};

Kroot, Kfeeds, Kctl, Klatest, Kfeeddir, Kfeedidx, Kitem: con iota;

feedsfile := "/usr/inferno/lib/rss.feeds";
mntpt := "/n/rss";
stdioflag := 0;
feeds: array of ref Feed;
srv: ref Styxserver;
gctxt: ref Draw->Context;

mkqid(kind, fi, ii: int): big
{
	return (big kind << 40) | (big fi << 20) | big ii;
}
qkind(q: big): int { return int ((q >> 40) & big 16rFF); }
qfidx(q: big): int { return int ((q >> 20) & big 16rFFFFF); }
qiidx(q: big): int { return int (q & big 16rFFFFF); }

init(ctxt: ref Draw->Context, args: list of string)
{
	gctxt = ctxt;
	sys = load Sys Sys->PATH;
	styx = load Styx Styx->PATH;
	styx->init();
	styxservers = load Styxservers Styxservers->PATH;
	styxservers->init(styx);
	sh = load Sh Sh->PATH;
	daytime = load Daytime Daytime->PATH;
	arg = load Arg Arg->PATH;

	arg->init(args);
	arg->setusage("rssfs [-s] [-f feedsfile] [-m mntpt]");
	while((c := arg->opt()) != 0)
		case c {
		's' => stdioflag = 1;
		'f' => feedsfile = arg->earg();
		'm' => mntpt = arg->earg();
		* => arg->usage();
		}

	load_feeds();

	navops := chan of ref Navop;
	spawn navigator(navops);

	if(stdioflag) {
		tchan: chan of ref Tmsg;
		(tchan, srv) = Styxserver.new(fildes(0), Navigator.new(navops), mkqid(Kroot, 0, 0));
		serve(tchan, navops);
	} else {
		p := array[2] of ref Sys->FD;
		if(pipe(p) < 0) {
			fprint(fildes(2), "rssfs: pipe: %r\n");
			raise "fail:pipe";
		}
		sync := chan of int;
		spawn runserver(p[0], navops, sync);
		<-sync;
		p[0] = nil;
		if(mount(p[1], nil, mntpt, Sys->MREPL|Sys->MCREATE, nil) < 0) {
			fprint(fildes(2), "rssfs: mount %s: %r\n", mntpt);
			raise "fail:mount";
		}
		p[1] = nil;
	}
}

runserver(fd: ref Sys->FD, navops: chan of ref Navop, sync: chan of int)
{
	pctl(Sys->NEWPGRP, nil);
	tchan: chan of ref Tmsg;
	(tchan, srv) = Styxserver.new(fd, Navigator.new(navops), mkqid(Kroot, 0, 0));
	sync <-= 1;
	serve(tchan, navops);
}

serve(tchan: chan of ref Tmsg, navops: chan of ref Navop)
{
	while((gm := <-tchan) != nil) {
		pick m := gm {
		Readerror =>
			break;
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
			srv.reply(readbytes(m, genfile(fid.path)));
		Write =>
			(fid, err) := srv.canwrite(m);
			if(err != nil) {
				srv.reply(ref Rmsg.Error(m.tag, err));
				continue;
			}
			if(qkind(fid.path) == Kctl) {
				cerr := handle_ctl(string m.data);
				if(cerr != nil)
					srv.reply(ref Rmsg.Error(m.tag, cerr));
				else
					srv.reply(ref Rmsg.Write(m.tag, len m.data));
			} else {
				srv.reply(ref Rmsg.Error(m.tag, Eperm));
			}
		* =>
			srv.default(gm);
		}
	}
	navops <-= nil;
}

navigator(navops: chan of ref Navop)
{
	while((op := <-navops) != nil) {
		pick m := op {
		Stat => m.reply <-= statqid(m.path);
		Walk => m.reply <-= walkqid(m.path, m.name);
		Readdir => readdirqid(m);
		}
	}
}

mkdir_d(name: string, q: big): ref Sys->Dir
{
	d := ref sys->zerodir;
	d.name = name;
	d.uid = "rssfs";
	d.gid = "rssfs";
	d.qid = Sys->Qid(q, 0, QTDIR);
	d.mode = DMDIR | 8r775;
	d.mtime = daytime->now();
	return d;
}

mkfile_d(name: string, q: big, perm: int, sz: int): ref Sys->Dir
{
	d := ref sys->zerodir;
	d.name = name;
	d.uid = "rssfs";
	d.gid = "rssfs";
	d.qid = Sys->Qid(q, 0, QTFILE);
	d.mode = perm;
	d.length = big sz;
	d.mtime = daytime->now();
	return d;
}

statqid(q: big): (ref Sys->Dir, string)
{
	case qkind(q) {
	Kroot => return (mkdir_d("/", q), nil);
	Kfeeds => return (mkfile_d("feeds", q, 8r444, len genfile(q)), nil);
	Kctl => return (mkfile_d("ctl", q, 8r666, 0), nil);
	Klatest => return (mkfile_d("latest", q, 8r444, len genfile(q)), nil);
	Kfeeddir =>
		fi := qfidx(q);
		if(fi < 0 || fi >= len feeds) return (nil, Enotfound);
		return (mkdir_d(feeds[fi].name, q), nil);
	Kfeedidx =>
		fi := qfidx(q);
		if(fi < 0 || fi >= len feeds) return (nil, Enotfound);
		return (mkfile_d("index.txt", q, 8r444, len genfile(q)), nil);
	Kitem =>
		fi := qfidx(q);
		ii := qiidx(q);
		if(fi < 0 || fi >= len feeds || ii < 0 || ii >= len feeds[fi].items)
			return (nil, Enotfound);
		return (mkfile_d(sprint("%d.md", ii+1), q, 8r444, len genfile(q)), nil);
	}
	return (nil, Enotfound);
}

walkqid(q: big, name: string): (ref Sys->Dir, string)
{
	if(name == "..") {
		case qkind(q) {
		Kroot => return statqid(q);
		Kfeeddir => return statqid(mkqid(Kroot, 0, 0));
		* => return (nil, Enotdir);
		}
	}
	case qkind(q) {
	Kroot =>
		if(name == "feeds") return statqid(mkqid(Kfeeds, 0, 0));
		if(name == "ctl") return statqid(mkqid(Kctl, 0, 0));
		if(name == "latest") return statqid(mkqid(Klatest, 0, 0));
		for(i := 0; i < len feeds; i++)
			if(feeds[i].name == name)
				return statqid(mkqid(Kfeeddir, i, 0));
		return (nil, Enotfound);
	Kfeeddir =>
		fi := qfidx(q);
		if(fi < 0 || fi >= len feeds) return (nil, Enotfound);
		if(name == "index.txt") return statqid(mkqid(Kfeedidx, fi, 0));
		if(len name > 3 && name[len name - 3:] == ".md") {
			idx := int name[:len name - 3] - 1;
			if(idx >= 0 && idx < len feeds[fi].items)
				return statqid(mkqid(Kitem, fi, idx));
		}
		return (nil, Enotfound);
	}
	return (nil, Enotdir);
}

readdirqid(m: ref Navop.Readdir)
{
	ents: list of ref Sys->Dir;
	case qkind(m.path) {
	Kroot =>
		ents = mkfile_d("feeds", mkqid(Kfeeds, 0, 0), 8r444, 0) :: ents;
		ents = mkfile_d("ctl", mkqid(Kctl, 0, 0), 8r666, 0) :: ents;
		ents = mkfile_d("latest", mkqid(Klatest, 0, 0), 8r444, 0) :: ents;
		for(i := 0; i < len feeds; i++)
			ents = mkdir_d(feeds[i].name, mkqid(Kfeeddir, i, 0)) :: ents;
	Kfeeddir =>
		fi := qfidx(m.path);
		if(fi >= 0 && fi < len feeds) {
			ents = mkfile_d("index.txt", mkqid(Kfeedidx, fi, 0), 8r444, 0) :: ents;
			for(i := 0; i < len feeds[fi].items; i++)
				ents = mkfile_d(sprint("%d.md", i+1), mkqid(Kitem, fi, i), 8r444, 0) :: ents;
		}
	}
	rev: list of ref Sys->Dir;
	for(l := ents; l != nil; l = tl l)
		rev = hd l :: rev;
	idx := 0;
	sent := 0;
	for(l = rev; l != nil; l = tl l) {
		if(idx >= m.offset) {
			if(sent >= m.count) break;
			m.reply <-= (hd l, nil);
			sent++;
		}
		idx++;
	}
	m.reply <-= (nil, nil);
}

genfile(q: big): array of byte
{
	case qkind(q) {
	Kfeeds =>
		s := "";
		for(i := 0; i < len feeds; i++)
			s += sprint("%s %s (%d items)\n", feeds[i].name, feeds[i].url, len feeds[i].items);
		return array of byte s;
	Kctl =>
		return array of byte "commands: add <name> <url> | del <name> | refresh [name]\n";
	Klatest =>
		s := "# Latest RSS/Atom Digest\n\n";
		for(i := 0; i < len feeds; i++) {
			f := feeds[i];
			s += sprint("## %s (%d items)\n", f.name, len f.items);
			lim := len f.items;
			if(lim > 10) lim = 10;
			for(j := 0; j < lim; j++) {
				it := f.items[j];
				s += sprint("- [%s](%s)", it.title, it.link);
				if(it.date != "") s += " (" + it.date + ")";
				s += "\n";
			}
			s += "\n";
		}
		return array of byte s;
	Kfeedidx =>
		fi := qfidx(q);
		if(fi < 0 || fi >= len feeds) return array[0] of byte;
		s := "";
		for(j := 0; j < len feeds[fi].items; j++) {
			it := feeds[fi].items[j];
			s += sprint("%d.md\t%s\t%s\n", j+1, it.title, it.link);
		}
		return array of byte s;
	Kitem =>
		fi := qfidx(q);
		ii := qiidx(q);
		if(fi < 0 || fi >= len feeds || ii < 0 || ii >= len feeds[fi].items)
			return array[0] of byte;
		it := feeds[fi].items[ii];
		s := sprint("# %s\n\n- Feed: %s\n- Link: %s\n", it.title, feeds[fi].name, it.link);
		if(it.date != "") s += sprint("- Date: %s\n", it.date);
		s += "\n" + it.summary + "\n";
		return array of byte s;
	}
	return array[0] of byte;
}

handle_ctl(cmd: string): string
{
	(nil, lines) := sys->tokenize(cmd, "\n");
	for(l := lines; l != nil; l = tl l) {
		(nil, toks) := sys->tokenize(hd l, " \t\r");
		if(toks == nil) continue;
		case hd toks {
		"add" =>
			if(len toks < 3) return "usage: add <name> <url>";
			name := hd tl toks;
			url := hd tl tl toks;
			add_feed(name, url);
			save_feeds();
		"del" =>
			if(len toks < 2) return "usage: del <name>";
			del_feed(hd tl toks);
			save_feeds();
		"refresh" =>
			target := "";
			if(tl toks != nil) target = hd tl toks;
			for(i := 0; i < len feeds; i++) {
				if(target == "" || feeds[i].name == target)
					fetch_feed(feeds[i]);
			}
		* =>
			return "unknown ctl command: " + hd toks;
		}
	}
	return nil;
}

load_feeds()
{
	feeds = array[0] of ref Feed;
	s := readfile(feedsfile);
	if(s == "") return;
	(nil, lines) := sys->tokenize(s, "\n");
	for(l := lines; l != nil; l = tl l) {
		ln := trimws(hd l);
		if(ln == "" || ln[0] == '#') continue;
		(nil, toks) := sys->tokenize(ln, " \t");
		if(len toks >= 2)
			add_feed(hd toks, hd tl toks);
	}
}

save_feeds()
{
	s := "# rssfs feeds: name url\n";
	for(i := 0; i < len feeds; i++)
		s += sprint("%s %s\n", feeds[i].name, feeds[i].url);
	fd := create(feedsfile, OWRITE, 8r664);
	if(fd != nil) {
		b := array of byte s;
		write(fd, b, len b);
	}
}

add_feed(name, url: string)
{
	for(i := 0; i < len feeds; i++) {
		if(feeds[i].name == name) {
			feeds[i].url = url;
			fetch_feed(feeds[i]);
			return;
		}
	}
	nf := array[len feeds + 1] of ref Feed;
	nf[0:] = feeds;
	f := ref Feed(name, url, 0, array[0] of ref Item);
	nf[len feeds] = f;
	feeds = nf;
	fetch_feed(f);
}

del_feed(name: string)
{
	out: list of ref Feed;
	for(i := len feeds - 1; i >= 0; i--)
		if(feeds[i].name != name)
			out = feeds[i] :: out;
	nf := array[len out] of ref Feed;
	j := 0;
	for(l := out; l != nil; l = tl l)
		nf[j++] = hd l;
	feeds = nf;
}

fetch_feed(f: ref Feed)
{
	xml := "";
	if(len f.url > 0 && f.url[0] == '/')
		xml = readfile(f.url);
	else
		xml = fetch_url(f.url);
	if(xml != "") {
		f.items = parse_feed(xml);
		f.updated = daytime->now();
	}
}

fetch_url(url: string): string
{
	fds := array[2] of ref Sys->FD;
	if(pipe(fds) < 0)
		return "";
	spawn run_hget(url, fds[1]);
	fds[1] = nil;
	buf := array[8192] of byte;
	out := "";
	while((n := read(fds[0], buf, len buf)) > 0)
		out += string buf[:n];
	return out;
}

run_hget(url: string, wfd: ref Sys->FD)
{
	pctl(Sys->FORKFD, nil);
	dup(wfd.fd, 1);
	wfd = nil;
	sh->system(gctxt, "hget '" + url + "'");
}

# Parse both RSS 2.0 (<item>...</item>) and Atom (<entry>...</entry>)
parse_feed(xml: string): array of ref Item
{
	items: list of ref Item;
	tag := "item";
	if(findci(xml, "<item", 0) < 0 && findci(xml, "<entry", 0) >= 0)
		tag = "entry";
	open_t := "<" + tag;
	close_t := "</" + tag + ">";
	pos := 0;
	while(pos < len xml) {
		s := findci(xml, open_t, pos);
		if(s < 0) break;
		gt := findci(xml, ">", s);
		if(gt < 0) break;
		e := findci(xml, close_t, gt + 1);
		if(e < 0) break;
		blk := xml[gt+1:e];
		pos = e + len close_t;

		title := cleanxml(gettag(blk, "title"));
		link := cleanxml(gettag(blk, "link"));
		if(link == "")
			link = getattr(blk, "link", "href");
		date := cleanxml(gettag(blk, "pubDate"));
		if(date == "") date = cleanxml(gettag(blk, "updated"));
		if(date == "") date = cleanxml(gettag(blk, "published"));
		summ := cleanxml(gettag(blk, "description"));
		if(summ == "") summ = cleanxml(gettag(blk, "summary"));
		if(summ == "") summ = cleanxml(gettag(blk, "content"));
		if(title == "") title = "(untitled)";
		items = ref Item(title, link, date, summ) :: items;
	}
	# Reverse to preserve feed order
	arr := array[len items] of ref Item;
	i := len items - 1;
	for(l := items; l != nil; l = tl l)
		arr[i--] = hd l;
	return arr;
}

gettag(s, tag: string): string
{
	st := findci(s, "<" + tag, 0);
	if(st < 0) return "";
	gt := findci(s, ">", st);
	if(gt < 0) return "";
	if(gt > 0 && s[gt-1] == '/') return "";
	en := findci(s, "</" + tag + ">", gt + 1);
	if(en < 0) return "";
	return s[gt+1:en];
}

getattr(s, tag, attr: string): string
{
	st := findci(s, "<" + tag, 0);
	if(st < 0) return "";
	gt := findci(s, ">", st);
	if(gt < 0) return "";
	head := s[st:gt];
	ai := findci(head, attr + "=", 0);
	if(ai < 0) return "";
	p := ai + len attr + 1;
	if(p >= len head) return "";
	q := head[p];
	if(q == '"' || q == '\'') {
		end := findci(head, head[p:p+1], p+1);
		if(end > p) return head[p+1:end];
	}
	return "";
}

cleanxml(s: string): string
{
	s = trimws(s);
	if(len s >= 12 && s[:9] == "<![CDATA[" && s[len s - 3:] == "]]>")
		s = s[9:len s - 3];
	# Strip simple HTML tags & decode basic entities
	out := "";
	intag := 0;
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c == '<') { intag = 1; continue; }
		if(c == '>') { intag = 0; continue; }
		if(intag) continue;
		if(c == '&') {
			if(i+4 <= len s && s[i:i+4] == "&lt;") { out[len out] = '<'; i += 3; continue; }
			if(i+4 <= len s && s[i:i+4] == "&gt;") { out[len out] = '>'; i += 3; continue; }
			if(i+5 <= len s && s[i:i+5] == "&amp;") { out[len out] = '&'; i += 4; continue; }
			if(i+6 <= len s && s[i:i+6] == "&quot;") { out[len out] = '"'; i += 5; continue; }
			if(i+6 <= len s && s[i:i+6] == "&apos;") { out[len out] = '\''; i += 5; continue; }
		}
		out[len out] = c;
	}
	return trimws(out);
}

findci(s, sub: string, start: int): int
{
	ns := len s;
	nsub := len sub;
	for(i := start; i + nsub <= ns; i++) {
		ok := 1;
		for(j := 0; j < nsub; j++) {
			a := s[i+j];
			b := sub[j];
			if(a >= 'A' && a <= 'Z') a += 'a' - 'A';
			if(b >= 'A' && b <= 'Z') b += 'a' - 'A';
			if(a != b) { ok = 0; break; }
		}
		if(ok) return i;
	}
	return -1;
}

readfile(path: string): string
{
	fd := open(path, OREAD);
	if(fd == nil) return "";
	buf := array[8192] of byte;
	out := "";
	while((n := read(fd, buf, len buf)) > 0)
		out += string buf[:n];
	return out;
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
