implement Voice;

#
# voice: Native Inferno/Limbo embodied voice agent over Styx/9P.
#
# Uses ZERO host commands directly — talks exclusively to Styx filesystems
# discovered from /mnt/registry:
#   /n/audio     resource=audio (speaker=*)   Pico W speaker + INMP441 mic
#   /n/tts       resource=tts                 ttsfs (Piper)
#   /n/stt       resource=stt                 sttfs (whisper.cpp)
#   /n/llm       resource=llm                 llmfs (OpenRouter)
#   /n/worktop   resource=projector           worktopfs
#   /n/camera    resource=camera              camfs
#
# Runs `claw -q` in the same Inferno namespace so spoken commands can
# inspect /mnt/registry, project onto /n/worktop, read /n/camera, etc.
#
# Usage:
#   voice [-1] [-g gain] [-v vol] [-r regaddr] [-s "text to speak"]
#

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "draw.m";
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "dial.m";
	dial: Dial;
include "string.m";
	str: String;
include "math.m";
	math: Math;
include "arg.m";
include "sh.m";

Voice: module {
	init:	fn(ctxt: ref Draw->Context, args: list of string);
};

REG_DEF: con "tcp!192.168.0.201!6675";

stderr: ref Sys->FD;
gain := 48;
vol := 80;
once := 0;
speaktext := "";
regaddr := REG_DEF;
audoverride := "";

nomod(p: string)
{
	sys->fprint(sys->fildes(2), "voice: cannot load %s: %r\n", p);
	raise "fail:load";
}

init(ctxt: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);
	bufio = load Bufio Bufio->PATH;
	if(bufio == nil) nomod(Bufio->PATH);
	dial = load Dial Dial->PATH;
	if(dial == nil) nomod(Dial->PATH);
	str = load String String->PATH;
	if(str == nil) nomod(String->PATH);
	math = load Math Math->PATH;
	if(math == nil) nomod(Math->PATH);
	arg := load Arg Arg->PATH;
	if(arg == nil) nomod(Arg->PATH);

	arg->init(args);
	arg->setusage("voice [-1] [-a audaddr|local] [-g gain] [-v vol] [-r regaddr] [-s text]");
	while((o := arg->opt()) != 0)
		case o {
		'1' =>	once = 1;
		'a' =>	audoverride = arg->earg();
		'g' =>	gain = int arg->earg();
		'v' =>	vol = int arg->earg();
		'r' =>	regaddr = arg->earg();
		's' =>	speaktext = arg->earg();
		* =>	arg->usage();
		}
	if(arg->argv() != nil)
		arg->usage();

	# Fork our own namespace so mounts stay clean and scoped to this agent
	sys->pctl(Sys->FORKNS | Sys->NEWPGRP, nil);

	ensuremount("/mnt/registry", regaddr, "/mnt/registry/index");
	idx := readallpath("/mnt/registry/index");
	if(idx == nil){
		sys->fprint(stderr, "voice: cannot read /mnt/registry/index (reg=%s)\n", regaddr);
		raise "fail:registry";
	}

	# Discover and mount Styx services from the registry
	audaddr := "";
	audname := "";
	if(audoverride == "local"){
		ensuredir("/n/audio");
		if(sys->bind("#A", "/n/audio", Sys->MREPL) < 0){
			sys->fprint(stderr, "voice: bind #A /n/audio failed: %r\n");
			raise "fail:audio";
		}
		sys->print("[voice] audio -> local #A at /n/audio\n");
	}else{
		if(audoverride != ""){
			audaddr = audoverride;
			audname = "explicit";
		}else{
			(audaddr, audname) = findsvc(idx, "audio", "speaker");
		}
		if(audaddr == ""){
			sys->fprint(stderr, "voice: no speaker-capable resource=audio service in registry (mic-only nodes skipped; power on Pico W or use -a addr|local)\n");
			raise "fail:noaudio";
		}
		if(!mounttcp(audaddr, "/n/audio")){
			sys->fprint(stderr, "voice: mount audio %s failed: %r\n", audaddr);
			raise "fail:audio";
		}
		sys->print("[voice] audio -> %s (%s) at /n/audio\n", audaddr, audname);
	}
	(ttsaddr, nil) := findsvc(idx, "tts", nil);
	(sttaddr, nil) := findsvc(idx, "stt", nil);
	(llmaddr, nil) := findsvc(idx, "llm", nil);
	(clawaddr, nil) := findsvc(idx, "claw", nil);
	(wtaddr, nil) := findsvc(idx, "projector", nil);
	(camaddr, nil) := findsvc(idx, "camera", nil);

	# Mount ttsfs (from registry or local fallback)
	if(ttsaddr != "" && mounttcp(ttsaddr, "/n/tts"))
		sys->print("[voice] tts -> %s at /n/tts\n", ttsaddr);
	else if(sys->stat("/n/tts/text").t0 < 0){
		if(!startlocalfs("/dis/ttsfs.dis", "/n/tts")){
			sys->fprint(stderr, "voice: no ttsfs available\n");
			raise "fail:notts";
		}
		sys->print("[voice] tts -> local ttsfs at /n/tts\n");
	}

	# Handle one-shot --speak mode right away
	if(speaktext != ""){
		err := speak(speaktext);
		if(err != nil){
			sys->fprint(stderr, "voice: speak failed: %s\n", err);
			raise "fail:speak";
		}
		return;
	}

	# Mount sttfs (from registry or local fallback)
	if(sttaddr != "" && mounttcp(sttaddr, "/n/stt"))
		sys->print("[voice] stt -> %s at /n/stt\n", sttaddr);
	else if(sys->stat("/n/stt/audio").t0 < 0){
		if(!startlocalfs("/dis/sttfs.dis", "/n/stt")){
			sys->fprint(stderr, "voice: no sttfs available\n");
			raise "fail:nostt";
		}
		sys->print("[voice] stt -> local sttfs at /n/stt\n");
	}

	# Mount optional embodied services so claw sees them immediately
	if(wtaddr != "" && mounttcp(wtaddr, "/n/worktop"))
		sys->print("[voice] worktop -> %s at /n/worktop\n", wtaddr);
	if(camaddr != "" && mounttcp(camaddr, "/n/camera"))
		sys->print("[voice] camera -> %s at /n/camera\n", camaddr);

	# Mount clawfs if registered so voice shares the persistent Claw brain
	if(clawaddr != "" && mounttcp(clawaddr, "/n/claw"))
		sys->print("[voice] claw -> %s at /n/claw\n", clawaddr);

	# Mount llmfs if not already present at /n/llm (fallback if no clawfs)
	if(sys->stat("/n/llm/clone").t0 < 0){
		if(llmaddr != "" && mounttcp(llmaddr, "/n/llm"))
			sys->print("[voice] llm -> %s at /n/llm\n", llmaddr);
		else if(sys->stat("/n/claw/clone").t0 < 0){
			sys->fprint(stderr, "voice: neither /n/claw nor /n/llm available in registry\n");
			raise "fail:nollm";
		}
	}else
		sys->print("[voice] llm -> existing /n/llm\n");

	# Start persistent claw -q child in our shared namespace
	(toclaw, fromclaw) := startclaw(ctxt);
	if(toclaw == nil || fromclaw == nil){
		sys->fprint(stderr, "voice: failed to start claw -q\n");
		raise "fail:claw";
	}

	speak("Voice agent online. I am listening.");

	for(;;){
		maxwait := 0;
		if(once)
			maxwait = 15000;
		pcm := listenutterance(maxwait);
		if(pcm == nil){
			if(once){
				sys->print("[mic] no speech detected within timeout\n");
				break;
			}
			sys->sleep(1000);
			continue;
		}

		transcript := runstt(pcm);
		sys->print("[heard] %s\n", transcript);
		if(len transcript < 3 || transcript[0] == '[' || transcript[0] == '('){
			if(once)
				break;
			continue;
		}

		reply := askclaw(toclaw, fromclaw, transcript);
		clean := cleanspeech(reply);
		sys->print("[claw] %s\n", clean);
		if(clean != "")
			speak(clean);
		if(once)
			break;
	}

	# Clean exit of claw child
	if(toclaw != nil)
		sys->fprint(toclaw, "quit\n");
}

# --- Registry & Mount helpers ---

ensuredir(p: string)
{
	if(sys->stat(p).t0 >= 0)
		return;
	sys->create(p, Sys->OREAD, Sys->DMDIR | 8r755);
}

ensuremount(mntpt, addr, probe: string)
{
	if(sys->stat(probe).t0 >= 0)
		return;
	mounttcp(addr, mntpt);
}

mounttcp(addr, mntpt: string): int
{
	ensuredir(mntpt);
	c := dial->dial(addr, nil);
	if(c == nil)
		return 0;
	if(sys->mount(c.dfd, nil, mntpt, Sys->MREPL | Sys->MCREATE, "") < 0)
		return 0;
	return 1;
}

startlocalfs(dispath, mntpt: string): int
{
	ensuredir(mntpt);
	mod := load Command dispath;
	if(mod == nil)
		return 0;
	{
		mod->init(nil, dispath :: "-m" :: mntpt :: nil);
	} exception {
	"*" =>
		return 0;
	}
	return sys->stat(mntpt + "/ctl").t0 >= 0;
}

findsvc(idx, wantres, prefattr: string): (string, string)
{
	bestaddr := "";
	bestname := "";
	bestscore := 0;
	(nil, lines) := sys->tokenize(idx, "\n");
	for(; lines != nil; lines = tl lines){
		toks := str->unquoted(hd lines);
		if(toks == nil)
			continue;
		addr := hd toks;
		toks = tl toks;
		matched := 0;
		haspref := 0;
		hasmic := 0;
		sname := wantres;
		while(toks != nil && tl toks != nil){
			k := hd toks;
			v := hd tl toks;
			toks = tl tl toks;
			if(k == "resource" && v == wantres)
				matched = 1;
			if(prefattr != nil && k == prefattr && v != nil && v != "none")
				haspref = 1;
			if(k == "mic")
				hasmic = 1;
			if(k == "sysname" && v != nil)
				sname = v;
		}
		if(!matched)
			continue;
		# Never pick a mic-only audio node when a speaker is required
		if(prefattr == "speaker" && !haspref && hasmic)
			continue;
		score := 1;
		if(haspref)
			score = 3;
		else if(prefattr != nil && !hasmic)
			score = 2;
		if(score > bestscore){
			bestscore = score;
			bestaddr = addr;
			bestname = sname;
		}
	}
	return (bestaddr, bestname);
}

# --- TTS (via /n/tts -> /n/audio) ---

speak(text: string): string
{
	if(text == nil || text == "")
		return nil;

	# Write text to /n/tts/text
	tfd := sys->open("/n/tts/text", Sys->OWRITE | Sys->OTRUNC);
	if(tfd == nil)
		return sprint("open /n/tts/text: %r");
	tb := array of byte text;
	if(sys->write(tfd, tb, len tb) < 0)
		return sprint("write /n/tts/text: %r");
	tfd = nil;

	# Configure speaker audioctl
	ctl := sys->open("/n/audio/audioctl", Sys->OWRITE);
	if(ctl != nil){
		sys->fprint(ctl, "rate 22050\n");
		sys->fprint(ctl, "chans 1\n");
		sys->fprint(ctl, "vol %d\n", vol);
		ctl = nil;
	}

	in := sys->open("/n/tts/audio", Sys->OREAD);
	if(in == nil)
		return sprint("open /n/tts/audio: %r");
	out := sys->open("/n/audio/audio", Sys->OWRITE);
	if(out == nil)
		return sprint("open /n/audio/audio: %r");

	buf := array[2048] of byte;
	for(;;){
		nr := sys->read(in, buf, len buf);
		if(nr <= 0)
			break;
		if(sys->write(out, buf, nr) < 0)
			return sprint("write /n/audio/audio: %r");
	}
	out = nil;
	return nil;
}

# --- Mic Capture + RMS VAD (directly on /n/audio/audio) ---

chunkrms(b: array of byte, n: int): real
{
	nsamp := n / 2;
	if(nsamp <= 0)
		return 0.0;
	sum := 0.0;
	for(i := 0; i < nsamp; i++){
		v := int b[i*2] | (int b[i*2+1] << 8);
		if(v >= 32768)
			v -= 65536;
		sum += real v;
	}
	mean := sum / real nsamp;
	sq := 0.0;
	for(i = 0; i < nsamp; i++){
		v := int b[i*2] | (int b[i*2+1] << 8);
		if(v >= 32768)
			v -= 65536;
		d := real v - mean;
		sq += d * d;
	}
	return math->sqrt(sq / real nsamp);
}

readexact(fd: ref Sys->FD, buf: array of byte, n: int): int
{
	got := 0;
	while(got < n){
		nr := sys->read(fd, buf[got:n], n - got);
		if(nr <= 0)
			return got;
		got += nr;
	}
	return got;
}

listenutterance(maxwaitms: int): array of byte
{
	ctl := sys->open("/n/audio/audioctl", Sys->OWRITE);
	if(ctl != nil){
		sys->fprint(ctl, "inrate 16000\n");
		sys->fprint(ctl, "inchans 1\n");
		sys->fprint(ctl, "micgain %d\n", gain);
		ctl = nil;
	}

	fd := sys->open("/n/audio/audio", Sys->OREAD);
	if(fd == nil){
		sys->fprint(stderr, "[mic] open /n/audio/audio failed: %r\n");
		return nil;
	}

	chunkbytes := 3200;	# 100 ms @ 16 kHz mono s16le
	tmp := array[chunkbytes] of byte;

	# Discard 0.5s settling (5 chunks)
	for(i := 0; i < 5; i++){
		if(readexact(fd, tmp, chunkbytes) < chunkbytes)
			return nil;
	}

	# Calibrate ambient noise floor over 0.4s (4 chunks)
	floor := array[4] of real;
	for(i = 0; i < 4; i++){
		if(readexact(fd, tmp, chunkbytes) < chunkbytes)
			return nil;
		floor[i] = chunkrms(tmp, chunkbytes);
	}
	# Sort 4 elements for median
	for(i = 0; i < 4; i++)
		for(j := i + 1; j < 4; j++)
			if(floor[j] < floor[i]){
				t := floor[i]; floor[i] = floor[j]; floor[j] = t;
			}
	ambient := (floor[1] + floor[2]) / 2.0;
	thresh := ambient * 2.0;
	if(thresh < 700.0)
		thresh = 700.0;
	sys->print("[mic] listening (gain=%d, ambient rms=%.0f, trigger=%.0f)...\n",
		gain, ambient, thresh);

	# Pre-roll ring of 3 chunks (300 ms)
	preroll := array[3] of array of byte;
	prcnt := 0;
	pridx := 0;

	# Utterance buffer (up to 7s = 70 chunks = 224 KB)
	maxchunks := 70;
	utt := array[maxchunks * chunkbytes] of byte;
	uttlen := 0;
	speaking := 0;
	silchunks := 0;
	t0 := sys->millisec();

	for(;;){
		nr := readexact(fd, tmp, chunkbytes);
		if(nr < chunkbytes)
			break;
		rms := chunkrms(tmp, nr);
		if(!speaking){
			cp := array[nr] of byte;
			cp[0:] = tmp[0:nr];
			preroll[pridx] = cp;
			pridx = (pridx + 1) % 3;
			if(prcnt < 3)
				prcnt++;
			if(rms >= thresh){
				speaking = 1;
				silchunks = 0;
				sys->print("[mic] speech detected (rms=%.0f)...\n", rms);
				start := 0;
				if(prcnt == 3)
					start = pridx;
				for(k := 0; k < prcnt; k++){
					c := preroll[(start + k) % 3];
					if(uttlen + len c <= len utt){
						utt[uttlen:] = c;
						uttlen += len c;
					}
				}
			}else if(maxwaitms > 0 && sys->millisec() - t0 > maxwaitms){
				return nil;
			}
		}else{
			if(uttlen + nr <= len utt){
				utt[uttlen:] = tmp[0:nr];
				uttlen += nr;
			}
			if(rms < thresh * 0.75)
				silchunks++;
			else
				silchunks = 0;
			if(silchunks >= 12 || uttlen >= maxchunks * chunkbytes)
				break;
		}
	}
	fd = nil;
	if(uttlen == 0)
		return nil;
	return utt[0:uttlen];
}

# --- STT (via /n/stt) ---

runstt(pcm: array of byte): string
{
	afd := sys->open("/n/stt/audio", Sys->OWRITE | Sys->OTRUNC);
	if(afd == nil){
		sys->fprint(stderr, "[stt] open /n/stt/audio failed: %r\n");
		return "";
	}
	off := 0;
	while(off < len pcm){
		chunk := len pcm - off;
		if(chunk > 8192)
			chunk = 8192;
		nw := sys->write(afd, pcm[off:off+chunk], chunk);
		if(nw <= 0)
			break;
		off += nw;
	}
	afd = nil;

	return trimstr(readallpath("/n/stt/text"));
}

# --- Persistent Claw Child Process (shared Inferno namespace) ---

startclaw(ctxt: ref Draw->Context): (ref Sys->FD, ref Iobuf)
{
	clawmod := load Command "/dis/claw.dis";
	if(clawmod == nil){
		sys->fprint(stderr, "voice: cannot load /dis/claw.dis: %r\n");
		return (nil, nil);
	}
	inpipe := array[2] of ref Sys->FD;
	outpipe := array[2] of ref Sys->FD;
	if(sys->pipe(inpipe) < 0 || sys->pipe(outpipe) < 0)
		return (nil, nil);

	sync := chan of int;
	spawn clawproc(ctxt, clawmod, inpipe[0], outpipe[1], sync);
	<-sync;
	inpipe[0] = nil;
	outpipe[1] = nil;
	return (inpipe[1], bufio->fopen(outpipe[0], Sys->OREAD));
}

clawproc(ctxt: ref Draw->Context, mod: Command, rfd, wfd: ref Sys->FD, sync: chan of int)
{
	# Share namespace (do NOT FORKNS) so claw sees /mnt/registry, /n/worktop, etc.
	sys->pctl(Sys->FORKFD, nil);
	sys->dup(rfd.fd, 0);
	sys->dup(wfd.fd, 1);
	rfd = nil;
	wfd = nil;
	sync <-= 1;
	mod->init(ctxt, "claw" :: "-q" :: nil);
}

askclaw(toclaw: ref Sys->FD, fromclaw: ref Iobuf, prompt: string): string
{
	if(sys->fprint(toclaw, "%s\n", prompt) < 0)
		return "";
	reply := "";
	for(;;){
		line := fromclaw.gets('\n');
		if(line == nil)
			break;
		if(trimstr(line) == "<<<CLAW_END>>>")
			break;
		reply += line;
	}
	return trimstr(reply);
}

# --- String helpers ---

cleanspeech(s: string): string
{
	out := "";
	prevsp := 1;
	for(i := 0; i < len s; i++){
		c := s[i];
		if(c == '*' || c == '#' || c == '`' || c == '_')
			continue;
		if(c == '\r' || c == '\n' || c == '\t' || c == ' '){
			if(!prevsp){
				out[len out] = ' ';
				prevsp = 1;
			}
			continue;
		}
		out[len out] = c;
		prevsp = 0;
	}
	return trimstr(out);
}

trimstr(s: string): string
{
	if(s == nil)
		return "";
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r'))
		i++;
	j := len s;
	while(j > i && (s[j-1] == ' ' || s[j-1] == '\t' || s[j-1] == '\n' || s[j-1] == '\r'))
		j--;
	return s[i:j];
}

readallpath(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return nil;
	out := "";
	buf := array[2048] of byte;
	for(;;){
		n := sys->read(fd, buf, len buf);
		if(n <= 0)
			break;
		out += string buf[0:n];
	}
	return out;
}
