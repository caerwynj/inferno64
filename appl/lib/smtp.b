implement Smtp;
 
include "sys.m";
	sys : Sys;
include "bufio.m";
	bufio : Bufio;
include "dial.m";
	dial: Dial;
include "tls.m";
	tls: Tls;
include "encoding.m";
	base64: Encoding;
include "smtp.m";

FD: import sys;
Iobuf: import bufio;
Connection: import dial;

ibuf, obuf : ref Bufio->Iobuf;
conn : int = 0;
inited : int = 0;
ehlo_done : int = 0;
 
rpid : int = -1;
cread : chan of (int, string);

DEBUG : con 0;

modinit()
{
	if (inited)
		return;
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	dial = load Dial Dial->PATH;
	tls = load Tls Tls->PATH;
	base64 = load Encoding Encoding->BASE64PATH;
	inited = 1;
}

extract_host(server: string): string
{
	if (server == nil || server == "")
		return "localhost";
	# Strip net! prefix and !port suffix if present
	s := server;
	(a, b) := split(s, '!');
	if (b != nil) {
		(h, nil) := split(b, '!');
		if (h != nil && h != "")
			return h;
	}
	(h2, nil) := split(a, ':');
	if (h2 != nil && h2 != "")
		return h2;
	return s;
}

start_streams(fd: ref FD): string
{
	if (rpid >= 0) {
		kill(rpid);
		rpid = -1;
	}
	ibuf = bufio->fopen(fd, Bufio->OREAD);
	obuf = bufio->fopen(fd, Bufio->OWRITE);
	if (ibuf == nil || obuf == nil)
		return "failed to open bufio";
	cread = chan of (int, string);
	spawn mreader(cread);
	(rpid, nil) = <- cread;
	return nil;
}

open(server : string): (int, string)
{
	return open_tls(server, nil, TLS_NONE, nil, nil);
}

open_tls(server, host : string, tlsmode : int, user, pass : string): (int, string)
{
	s : string;
	ok : int;

	modinit();
	if (conn)
		return (-1, "connection is already open");

	defport := "25";
	if (tlsmode == TLS_STARTTLS)
		defport = "587";
	else if (tlsmode == TLS_IMPLICIT)
		defport = "465";

	if (server == nil || server == "")
		server = "$smtp";
	else
		server = dial->netmkaddr(server, "tcp", defport);

	if (host == nil || host == "")
		host = extract_host(server);

	c := dial->dial(server, nil);
	if (c == nil)
		return (-1, sys->sprint("dial %s failed: %r", server));

	fd := c.dfd;

	if (tlsmode == TLS_IMPLICIT) {
		if (tls == nil)
			return (-1, "tls module unavailable");
		tfd: ref FD;
		terr: string;
		(tfd, terr) = tls->tlsclient(fd, host);
		if (tfd == nil)
			return (-1, "tls handshake failed: " + terr);
		fd = tfd;
	}

	serr := start_streams(fd);
	if (serr != nil)
		return (-1, serr);

	(ok, s) = mread();
	if (ok < 0)
		return (-1, s);

	ehlo_done = 0;

	if (tlsmode == TLS_STARTTLS) {
		if (tls == nil)
			return (-1, "tls module unavailable");
		(ok, s) = mcmd("EHLO " + host);
		if (ok < 0)
			return (-1, s);
		(ok, s) = mcmd("STARTTLS");
		if (ok < 0)
			return (-1, s);
		kill(rpid);
		rpid = -1;
		ibuf = nil;
		obuf = nil;
		(tfd, terr) := tls->tlsclient(fd, host);
		if (tfd == nil)
			return (-1, "STARTTLS handshake failed: " + terr);
		fd = tfd;
		serr = start_streams(fd);
		if (serr != nil)
			return (-1, serr);
		(ok, s) = mcmd("EHLO " + host);
		if (ok < 0)
			return (-1, s);
		ehlo_done = 1;
	} else if (tlsmode == TLS_IMPLICIT || (user != nil && user != "")) {
		(ok, s) = mcmd("EHLO " + host);
		if (ok < 0)
			return (-1, s);
		ehlo_done = 1;
	}

	if (user != nil && user != "") {
		if (base64 == nil)
			return (-1, "base64 encoding module unavailable");
		if (pass == nil)
			pass = "";
		raw := array[1 + len user + 1 + len pass] of byte;
		k := 0;
		raw[k++] = byte 0;
		ub := array of byte user;
		raw[k:] = ub;
		k += len ub;
		raw[k++] = byte 0;
		pb := array of byte pass;
		raw[k:] = pb;
		tok := base64->enc(raw);
		# Strip any newline from base64->enc
		while (len tok > 0 && (tok[len tok - 1] == '\n' || tok[len tok - 1] == '\r'))
			tok = tok[:len tok - 1];
		(ok, s) = mcmd("AUTH PLAIN " + tok);
		if (ok < 0)
			return (-1, "smtp auth failed: " + s);
	}

	conn = 1;
	return (1, nil);
}
 
sendmail (fromwho : string, towho : list of string, cc : list of string, mlist: list of string): (int, string)
{
	ok : int;
	s, t, line : string;

	if (!conn)
		return (-1, "connection is not open");
	(ok, s) = mcmd("RSET");
	if (ok < 0)
		return (-1, s);
	(user, dom) := split(fromwho, '@');
	if (fromwho == nil || user == nil)
		return (-1, "no 'from' name");
	if (towho == nil)
		return (-1, "no 'to' name");
	if (dom == nil)
		return (-1, "no domain name");
	if (!ehlo_done) {
		(ok, s) = mcmd("HELO " + dom);
		if (ok < 0)
			return (-1, s);
	}
	(ok, s) = mcmd("MAIL FROM:<" + fromwho + ">");
	if (ok < 0)
		return (-1, s);
	all := concat(towho, cc);
	t = nil;
	for ( ; all != nil; all = tl all) {
		(ok, s) = mcmd("RCPT TO:<" + hd all + ">");
		if (ok < 0)
			t += " " + s;
	}
	if (t != nil)
		return (-1, t);
	(ok, s) = mcmd("DATA");
	if (ok < 0)
		return (-1, s);
	for ( ; mlist != nil; mlist = tl mlist) {
		for (msg := hd mlist; msg != nil; ) {
			(line, msg) = split(msg, '\n');
			if (putline(line) < 0)
				return (-1, sys->sprint("write to server failed: %r"));
		}
	}
	obuf.flush();
	(ok, s) = mcmd(".");      
	if (ok < 0)  
		return (-1, s);  
	return (1, nil);
}

putline(line: string): int
{
	ln := len line;
	if (ln > 0 && line[ln-1] == '\r')
		line = line[0:ln-1];
	if (line != nil && line[0] == '.'){
		if(obuf.putb(byte '.') < 0)
			return -1;
	}
	if(line != nil && obuf.puts(line) < 0)
		return -1;
	return obuf.puts("\r\n");
}

close(): (int, string)
{
	ok : int;
 
	if (!conn)
		return (-1, "connection is not open");
	ok = mwrite("QUIT");
	kill(rpid);
	rpid = -1;
	if (ibuf != nil) ibuf.close();
	if (obuf != nil) obuf.close();
	conn = 0;
	ehlo_done = 0;
	if (ok < 0)
		return (-1, "failed to close connection");
	return (1, nil);
}
 
SLPTIME : con 100;
MAXSLPTIME : con 15000;

mread() : (int, string)
{
	t := 0;
	while (t < MAXSLPTIME) {
		alt {
			(ok, s) := <- cread =>
				return (ok, s);
			* =>
				t += SLPTIME;
				sys->sleep(SLPTIME);
		}
	}
	kill(rpid);
	rpid = -1;
	return (-1, "smtp timed out\n");		
}

# RFC 5321 multiline-aware response reader: waits for final line where char[3] != '-'
mreader(c : chan of (int, string))
{
	c <- = (sys->pctl(0, nil), nil);
	for (;;) {
		line := ibuf.gets('\n');
		if (DEBUG)
			sys->print("mread : %s", line);
		if (line == nil) {
			c <- = (-1, "could not read response from server");
			return;
		}
		l := len line;
		if (l > 0 && line[l-1] == '\n')
			l--;
		if (l > 0 && line[l-1] == '\r')
			l--;
		if (l < 3) {
			c <- = (-1, "short response from server");
			continue;
		}
		# Skip continuation lines like "250-STARTTLS" until final "250 ..."
		if (l >= 4 && line[3] == '-')
			continue;
		if (line[0] == '1' || line[0] == '2' || line[0] == '3') {
			c <- = (1, nil);
			continue;
		}
		c <- = (-1, line[3:l]);
	}
}
 
mwrite(s : string): int
{
	s += "\r\n";
	if (DEBUG)
		sys->print("mwrite : %s", s);
	b := array of byte s;
	l := len b;
	nb := obuf.write(b, l);
	obuf.flush();
	if (nb != l)
		return -1;
	return 1;
}
 
mcmd(s : string) : (int, string)
{
	ok : int;
	r : string;

	ok = mwrite(s);
	if (ok < 0)
		return (-1, err(s) + " send failed");
	(ok, r) = mread();
	if (ok < 0)
		return (-1, err(s) + " receive failed (" + r + ")");
	return (1, nil);
}

split(s : string, c : int) : (string, string)
{
	for (i := 0; i < len s; i++)
		if (s[i] == c)
			return (s[0:i], s[i+1:]);
	return (s, nil);
}

concat(l1, l2 : list of string) : list of string
{
	ls : list of string;

	ls = nil;
	for (l := l1; l != nil; l = tl l)
		ls = hd l :: ls;
	for (l = l2; l != nil; l = tl l)
		ls = hd l :: ls;
	return ls;
}

err(s : string) : string
{
	for (i := 0; i < len s; i++)
		if (s[i] == ' ' || s[i] == ':')
			return s[0:i];
	return s;
}

kill(pid : int) : int
{
	if (pid < 0)
		return 0;
	fd := sys->open("#p/" + string pid + "/ctl", sys->OWRITE);
	if (fd == nil || sys->fprint(fd, "kill") < 0)
		return -1;
	return 0;
}
