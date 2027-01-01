implement Sensorfs;

#
# sensorfs — Styx/9P Home Sense Fabric (#S-compatible) sensor server for hosted Inferno.
#
# Exposes the exact same file interface as inferno-pico's RP2040 #S kernel driver:
#   /temp         R: temperature in deg C (reads Pi thermal zone if available, else configurable)
#   /door         R: "open\n" or "closed\n"
#   /motion       R: "<0|1> <count>\n"
#   /button       R: "<pressed|released> <count>\n"
#   /sensorevent  R: combined key=value snapshot line
#   /sensorctl    R/W: temp <val> | door open|closed | motion 0|1 | button pressed|released | reset
#
# Usage:
#   sensorfs [-D] [-m mntpt] [-n nodename]
#

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "draw.m";
include "styx.m";
	styx: Styx;
	Tmsg, Rmsg: import styx;
include "styxservers.m";
	styxservers: Styxservers;
	Styxserver, Navigator, Navop: import styxservers;
	Enotfound, Eperm: import styxservers;
include "arg.m";

Sensorfs: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

Qroot, Qtemp, Qdoor, Qmotion, Qbutton, Qevent, Qctl: con iota;

user := "sensorfs";
nodename := "host";
temp_c := 23.50;
temp_override := 0;
door_open := 0;
motion_val := 0;
motion_cnt := 0;
button_val := 0;
button_cnt := 0;

read_host_temp(): real
{
	if(temp_override)
		return temp_c;
	fd := sys->open("/sys/class/thermal/thermal_zone0/temp", Sys->OREAD);
	if(fd == nil)
		return temp_c;
	buf := array[32] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return temp_c;
	mc := int string buf[0:n];
	if(mc > 1000)
		return real mc / 1000.0;
	return temp_c;
}

mkdir(qid: Sys->Qid, name: string, perm: int): ref Sys->Dir
{
	d := ref sys->zerodir;
	d.qid = qid;
	if(qid.qtype & Sys->QTDIR)
		perm |= Sys->DMDIR;
	d.mode = perm;
	d.name = name;
	d.uid = user;
	d.gid = user;
	return d;
}

rootfiles := array[] of {
	(Qtemp,   "temp",        8r444),
	(Qdoor,   "door",        8r444),
	(Qmotion, "motion",      8r444),
	(Qbutton, "button",      8r444),
	(Qevent,  "sensorevent", 8r444),
	(Qctl,    "sensorctl",   8r666),
};

dirgen(p: big): (ref Sys->Dir, string)
{
	case int p {
	Qroot =>   return (mkdir(Sys->Qid(p, 0, Sys->QTDIR), ".", 8r555), nil);
	Qtemp =>   return (mkdir(Sys->Qid(p, 0, Sys->QTFILE), "temp", 8r444), nil);
	Qdoor =>   return (mkdir(Sys->Qid(p, 0, Sys->QTFILE), "door", 8r444), nil);
	Qmotion => return (mkdir(Sys->Qid(p, 0, Sys->QTFILE), "motion", 8r444), nil);
	Qbutton => return (mkdir(Sys->Qid(p, 0, Sys->QTFILE), "button", 8r444), nil);
	Qevent =>  return (mkdir(Sys->Qid(p, 0, Sys->QTFILE), "sensorevent", 8r444), nil);
	Qctl =>    return (mkdir(Sys->Qid(p, 0, Sys->QTFILE), "sensorctl", 8r666), nil);
	}
	return (nil, Enotfound);
}

navigator(navops: chan of ref Navop)
{
	while((m := <-navops) != nil) {
	Pick:
		pick n := m {
		Stat =>
			n.reply <-= dirgen(n.path);
		Walk =>
			if(int n.path == Qroot) {
				if(n.name == "..") {
					n.reply <-= dirgen(big Qroot);
					break;
				}
				for(i := 0; i < len rootfiles; i++) {
					(qt, nm, nil) := rootfiles[i];
					if(n.name == nm) {
						n.reply <-= dirgen(big qt);
						break Pick;
					}
				}
			}
			n.reply <-= (nil, Enotfound);
		Readdir =>
			if(int n.path == Qroot) {
				cnt := n.count;
				for(i := n.offset; cnt > 0 && i < len rootfiles; i++) {
					(qt, nil, nil) := rootfiles[i];
					n.reply <-= dirgen(big qt);
					cnt--;
				}
			}
			n.reply <-= (nil, nil);
		}
	}
}

serveloop(tchan: chan of ref Tmsg, srv: ref Styxserver, pidc: chan of int, navops: chan of ref Navop)
{
	if(pidc != nil)
		pidc <-= sys->pctl(0, nil);

	for(;;) {
		gm := <-tchan;
		if(gm == nil) {
			navops <-= nil;
			return;
		}
		pick m := gm {
		Read =>
			(c, err) := srv.canread(m);
			if(c == nil) {
				srv.reply(ref Rmsg.Error(m.tag, err));
				break;
			}
			if(c.qtype & Sys->QTDIR) {
				srv.read(m);
				break;
			}
			tc := read_host_temp();
			ds := "closed";
			if(door_open) ds = "open";
			bs := "released";
			if(button_val) bs = "pressed";
			case int c.path {
			Qtemp =>   srv.reply(styxservers->readstr(m, sprint("%.2f\n", tc)));
			Qdoor =>   srv.reply(styxservers->readstr(m, ds + "\n"));
			Qmotion => srv.reply(styxservers->readstr(m, sprint("%d %d\n", motion_val, motion_cnt)));
			Qbutton => srv.reply(styxservers->readstr(m, sprint("%s %d\n", bs, button_cnt)));
			Qevent =>  srv.reply(styxservers->readstr(m, sprint(
				"node=%s temp=%.2f door=%s motion=%d motion_count=%d button=%s button_count=%d\n",
				nodename, tc, ds, motion_val, motion_cnt, bs, button_cnt)));
			Qctl =>    srv.reply(styxservers->readstr(m, sprint(
				"node %s\ntemp %.2f\ndoor %s\nmotion %d\nmotion_count %d\nbutton %s\nbutton_count %d\n",
				nodename, tc, ds, motion_val, motion_cnt, bs, button_cnt)));
			* =>       srv.reply(ref Rmsg.Error(m.tag, Eperm));
			}
		Write =>
			(c, err) := srv.canwrite(m);
			if(c == nil) {
				srv.reply(ref Rmsg.Error(m.tag, err));
				break;
			}
			if(int c.path != Qctl) {
				srv.reply(ref Rmsg.Error(m.tag, Eperm));
				break;
			}
			(nt, toks) := sys->tokenize(string m.data, " \t\n\r");
			if(nt >= 1) {
				case hd toks {
				"temp" =>
					if(nt >= 2) {
						temp_c = real hd tl toks;
						temp_override = 1;
					}
				"door" =>
					if(nt >= 2)
						door_open = (hd tl toks == "open" || hd tl toks == "1");
				"motion" =>
					if(nt >= 2) {
						nv := int hd tl toks;
						if(nv && !motion_val) motion_cnt++;
						motion_val = nv;
					}
				"button" =>
					if(nt >= 2) {
						nb := (hd tl toks == "pressed" || hd tl toks == "1");
						if(nb && !button_val) button_cnt++;
						button_val = nb;
					}
				"reset" =>
					motion_cnt = 0;
					button_cnt = 0;
					temp_override = 0;
				}
			}
			srv.reply(ref Rmsg.Write(m.tag, len m.data));
		* =>
			srv.default(gm);
		}
	}
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	sys->pctl(Sys->NEWPGRP, nil);
	styx = load Styx Styx->PATH;
	styxservers = load Styxservers Styxservers->PATH;
	arg := load Arg Arg->PATH;
	styx->init();
	styxservers->init(styx);

	mntpt := "";
	arg->init(args);
	arg->setusage("sensorfs [-D] [-m mntpt] [-n nodename]");
	while((o := arg->opt()) != 0)
		case o {
		'D' =>	styxservers->traceset(1);
		'm' =>	mntpt = arg->earg();
		'n' =>	nodename = arg->earg();
		* =>	arg->usage();
		}

	navops := chan of ref Navop;
	spawn navigator(navops);

	if(mntpt != "") {
		fds := array[2] of ref Sys->FD;
		if(sys->pipe(fds) < 0)
			raise "fail:pipe";
		(tchan, srv) := Styxserver.new(fds[0], Navigator.new(navops), big Qroot);
		fds[0] = nil;
		pidc := chan of int;
		spawn serveloop(tchan, srv, pidc, navops);
		<-pidc;
		if(sys->mount(fds[1], nil, mntpt, Sys->MREPL|Sys->MCREATE, nil) < 0)
			raise "fail:mount";
	} else {
		(tchan, srv) := Styxserver.new(sys->fildes(0), Navigator.new(navops), big Qroot);
		serveloop(tchan, srv, nil, navops);
	}
}
