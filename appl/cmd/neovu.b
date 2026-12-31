implement NeoVU;

#
# neovu: Real-time 8x8 NeoPixel audio-level visualizer driven by the
# networked camera microphone over Inferno Styx (/mnt/registry).
#
# Discovers:
#   resource=audio (preferring sysname=camera / mic=*) -> /n/audio
#   resource=neopixel                                  -> /n/neopixel
#
# Streams 16-bit PCM from /n/audio/audio and pushes 192-byte RGB frames
# directly to /n/neopixel/neopixel via single-RPC pwrite at ~40 fps.
#
# Modes (-m):
#   eq      8-band FFT spectrum level bars with peak hold (default)
#   scroll  8-column scrolling VU level waterfall
#   bar     full-width arched VU level meter with peak hold
#   pulse   concentric radial energy rings
#
# Usage:
#   neovu [-m eq|scroll|bar|pulse] [-b bright] [-s sens] [-g ingain]
#         [-a audioaddr] [-n neoaddr] [-r regaddr] [-t secs] [-cvR]
#

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "draw.m";
include "dial.m";
	dial: Dial;
include "string.m";
	str: String;
include "math.m";
	math: Math;
include "arg.m";

NeoVU: module {
	init:	fn(ctxt: ref Draw->Context, args: list of string);
};

REG_DEF: con "tcp!192.168.0.201!6675";
W: con 8;
H: con 8;
FBSZ: con W * H * 3;
FFTN: con 512;			# 512 samples @ 22050 Hz = 23.2 ms (~43 fps)

ModeEQ, ModeScroll, ModeBar, ModePulse: con iota;

stderr: ref Sys->FD;
regaddr := REG_DEF;
audoverride := "";
neooverride := "";
mode := ModeEQ;
brightness := 28;
sens := 1.0;
ingain := -1;			# -1 = leave audioctl in gain unchanged
duration := 0;			# 0 = run until killed
verbose := 0;
clearonexit := 0;
flip := 0;

# Precomputed FFT tables
hann: array of real;
cosT: array of real;
sinT: array of real;
bitrev: array of int;

# 8 log-spaced frequency bands for N=512 @ 22050 Hz (43.07 Hz / bin)
bandlo := array[8] of { 2,  4,  7, 12, 20, 34,  59, 103 };
bandhi := array[8] of { 3,  6, 11, 19, 33, 58, 102, 185 };

nomod(p: string)
{
	sys->fprint(sys->fildes(2), "neovu: cannot load %s: %r\n", p);
	raise "fail:load";
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);
	dial = load Dial Dial->PATH;
	if(dial == nil) nomod(Dial->PATH);
	str = load String String->PATH;
	if(str == nil) nomod(String->PATH);
	math = load Math Math->PATH;
	if(math == nil) nomod(Math->PATH);
	arg := load Arg Arg->PATH;
	if(arg == nil) nomod(Arg->PATH);

	arg->init(args);
	arg->setusage("neovu [-m eq|scroll|bar|pulse] [-b bright] [-s sens] [-g ingain] [-a audioaddr] [-n neoaddr] [-r regaddr] [-t secs] [-cvR]");
	while((o := arg->opt()) != 0)
		case o {
		'm' =>
			m := arg->earg();
			case m {
			"eq" or "spectrum" =>	mode = ModeEQ;
			"scroll" or "vu" =>	mode = ModeScroll;
			"bar" or "meter" =>	mode = ModeBar;
			"pulse" or "ring" =>	mode = ModePulse;
			* =>
				sys->fprint(stderr, "neovu: unknown mode '%s' (use eq, scroll, bar, pulse)\n", m);
				raise "fail:usage";
			}
		'b' =>	brightness = int arg->earg();
		's' =>	sens = real arg->earg();
		'g' =>	ingain = int arg->earg();
		'a' =>	audoverride = arg->earg();
		'n' =>	neooverride = arg->earg();
		'r' =>	regaddr = arg->earg();
		't' =>	duration = int arg->earg();
		'v' =>	verbose = 1;
		'c' =>	clearonexit = 1;
		'R' =>	flip = 1;
		* =>	arg->usage();
		}
	if(arg->argv() != nil)
		arg->usage();

	if(brightness < 1)
		brightness = 1;
	if(brightness > 255)
		brightness = 255;
	if(sens <= 0.0)
		sens = 1.0;

	sys->pctl(Sys->FORKNS | Sys->NEWPGRP, nil);

	# Discover services from /mnt/registry when not overridden
	idx := "";
	if(audoverride == "" || neooverride == ""){
		ensuremount("/mnt/registry", regaddr, "/mnt/registry/index");
		idx = readallpath("/mnt/registry/index");
		if(idx == nil){
			sys->fprint(stderr, "neovu: cannot read /mnt/registry/index (reg=%s)\n", regaddr);
			raise "fail:registry";
		}
	}

	audaddr := audoverride;
	audname := "explicit";
	if(audaddr == "")
		(audaddr, audname) = findmic(idx);
	if(audaddr == ""){
		sys->fprint(stderr, "neovu: no microphone resource=audio found in registry\n");
		raise "fail:noaudio";
	}

	neoaddr := neooverride;
	neoname := "explicit";
	if(neoaddr == "")
		(neoaddr, neoname) = findsvc(idx, "neopixel");
	if(neoaddr == ""){
		sys->fprint(stderr, "neovu: no resource=neopixel found in registry\n");
		raise "fail:noneopixel";
	}

	if(!mounttcp(audaddr, "/n/audio")){
		sys->fprint(stderr, "neovu: mount audio %s failed: %r\n", audaddr);
		raise "fail:audio";
	}
	if(!mounttcp(neoaddr, "/n/neopixel")){
		sys->fprint(stderr, "neovu: mount neopixel %s failed: %r\n", neoaddr);
		raise "fail:neopixel";
	}

	sys->print("neovu: mic -> %s (%s), neopixel -> %s (%s), mode=%s bright=%d sens=%.2f\n",
		audaddr, audname, neoaddr, neoname, modename(mode), brightness, sens);

	# Configure audio input gain if requested, and read active sample rate
	if(ingain >= 0){
		if(ingain > 100)
			ingain = 100;
		actl := sys->open("/n/audio/audioctl", Sys->OWRITE);
		if(actl != nil){
			sys->fprint(actl, "in %d\n", ingain);
			actl = nil;
		}
	}
	rate := audiorate("/n/audio/audioctl");

	# Configure NeoPixel brightness
	nctl := sys->open("/n/neopixel/neopixelctl", Sys->OWRITE);
	if(nctl != nil){
		sys->fprint(nctl, "brightness %d\n", brightness);
		nctl = nil;
	}

	afd := sys->open("/n/audio/audio", Sys->OREAD);
	if(afd == nil){
		sys->fprint(stderr, "neovu: open /n/audio/audio failed: %r\n");
		raise "fail:audioopen";
	}
	npfd := sys->open("/n/neopixel/neopixel", Sys->OWRITE);
	if(npfd == nil){
		sys->fprint(stderr, "neovu: open /n/neopixel/neopixel failed: %r\n");
		raise "fail:neoopen";
	}

	initfft();
	scalebands(rate);

	pcm := array[FFTN * 2] of byte;
	samples := array[FFTN] of real;
	re := array[FFTN] of real;
	im := array[FFTN] of real;
	fb := array[FBSZ] of byte;

	# Calibrate ambient noise floor (~0.35s of non-zero audio)
	# Use minimum observed non-zero level so a sound during startup doesn't skew the floor
	rmsfloor := 0.0;
	bandfloor := array[8] of { * => 0.0 };
	calbands := array[8] of { * => 0.0 };
	calgot := 0;
	for(c := 0; c < 40 && calgot < 12; c++){
		if(readexact(afd, pcm, len pcm) < len pcm)
			break;
		r := decodepcm(pcm, samples);
		if(r < 1.0)
			continue;		# skip ALSA zero-filled warm-up buffers
		calgot++;
		if(calgot <= 2)
			continue;		# skip first 2 settling frames
		if(rmsfloor == 0.0 || r < rmsfloor)
			rmsfloor = r;
		for(k := 0; k < 8; k++)
			calbands[k] = 0.0;
		computebands(samples, re, im, calbands, 0);
		for(k = 0; k < 8; k++)
			if(bandfloor[k] == 0.0 || calbands[k] < bandfloor[k])
				bandfloor[k] = calbands[k];
	}
	if(rmsfloor < 15.0)
		rmsfloor = 15.0;
	for(k := 0; k < 8; k++)
		if(bandfloor[k] < 10.0)
			bandfloor[k] = 10.0;

	if(verbose)
		sys->print("neovu: rate=%d Hz, ambient rms=%.1f\n", rate, rmsfloor);

	# Animation state
	cols := array[8] of { * => 0.0 };
	peaks := array[8] of { * => 0.0 };
	hold := array[8] of { * => 0 };
	bands := array[8] of { * => 0.0 };
	scrollhist := array[8] of { * => 0.0 };
	smoothlvl := 0.0;
	barpeak := 0.0;
	barhold := 0;

	t0 := sys->millisec();
	frame := 0;

	for(;;){
		if(duration > 0 && sys->millisec() - t0 >= duration * 1000)
			break;

		nr := readexact(afd, pcm, len pcm);
		if(nr < len pcm){
			sys->fprint(stderr, "neovu: audio stream ended (%d bytes)\n", nr);
			break;
		}

		rms := decodepcm(pcm, samples);

		# Slow adaptive floor tracking downward (and very gently upward when quiet)
		if(rms < rmsfloor)
			rmsfloor = rmsfloor * 0.90 + rms * 0.10;
		else if(rms < rmsfloor * 1.4)
			rmsfloor = rmsfloor * 0.995 + rms * 0.005;
		if(rmsfloor < 12.0)
			rmsfloor = 12.0;

		# Normalized broadband level 0.0 .. 8.0 on a dB scale
		lvl := leveldb(rms, rmsfloor, sens);
		if(lvl > smoothlvl)
			smoothlvl = smoothlvl * 0.35 + lvl * 0.65;
		else
			smoothlvl = smoothlvl * 0.78 + lvl * 0.22;

		clearfb(fb);

		case mode {
		ModeEQ =>
			for(k = 0; k < 8; k++)
				bands[k] = 0.0;
			computebands(samples, re, im, bands, 0);
			for(k = 0; k < 8; k++){
				if(bands[k] < bandfloor[k])
					bandfloor[k] = bandfloor[k] * 0.92 + bands[k] * 0.08;
				else if(bands[k] < bandfloor[k] * 1.4)
					bandfloor[k] = bandfloor[k] * 0.995 + bands[k] * 0.005;
				if(bandfloor[k] < 8.0)
					bandfloor[k] = 8.0;

				# Slight treble boost so upper bands feel balanced on voice/music
				bboost := sens * (1.0 + real k * 0.14);
				h := leveldb(bands[k], bandfloor[k], bboost);
				if(h > cols[k])
					cols[k] = cols[k] * 0.30 + h * 0.70;
				else
					cols[k] = cols[k] * 0.76 + h * 0.24;

				if(cols[k] >= peaks[k]){
					peaks[k] = cols[k];
					hold[k] = 8;
				}else if(hold[k] > 0){
					hold[k]--;
				}else{
					peaks[k] -= 0.16;
					if(peaks[k] < 0.0)
						peaks[k] = 0.0;
				}
				drawbar(fb, k, cols[k], peaks[k]);
			}

		ModeScroll =>
			# Shift history left every 2 frames (~46 ms/col = ~0.37s across panel)
			if((frame & 1) == 0){
				for(k = 0; k < 7; k++)
					scrollhist[k] = scrollhist[k+1];
			}
			scrollhist[7] = smoothlvl;
			for(k = 0; k < 8; k++)
				drawbar(fb, k, scrollhist[k], 0.0);

		ModeBar =>
			if(smoothlvl >= barpeak){
				barpeak = smoothlvl;
				barhold = 10;
			}else if(barhold > 0){
				barhold--;
			}else{
				barpeak -= 0.14;
				if(barpeak < 0.0)
					barpeak = 0.0;
			}
			for(k = 0; k < 8; k++){
				# Gentle center arch so the full-width meter feels alive
				dist := real k - 3.5;
				if(dist < 0.0)
					dist = -dist;
				colh := smoothlvl - dist * 0.22;
				if(colh < 0.0)
					colh = 0.0;
				drawbar(fb, k, colh, barpeak);
			}

		ModePulse =>
			drawpulse(fb, smoothlvl);
		}

		if(sys->pwrite(npfd, fb, FBSZ, big 0) < 0){
			sys->fprint(stderr, "neovu: write /n/neopixel/neopixel failed: %r\n");
			break;
		}

		if(verbose && (frame % 4) == 0){
			nb := int (smoothlvl + 0.5);
			if(nb > 8) nb = 8;
			bar := "";
			for(k = 0; k < 8; k++){
				if(k < nb)
					bar[k] = '#';
				else
					bar[k] = '.';
			}
			sys->print("\r[%s] rms=%6.1f floor=%5.1f lvl=%.1f  ", bar, rms, rmsfloor, smoothlvl);
		}
		frame++;
	}

	if(verbose)
		sys->print("\n");
	if(clearonexit){
		clearfb(fb);
		sys->pwrite(npfd, fb, FBSZ, big 0);
	}
}

# --- Audio DSP & FFT ---

decodepcm(buf: array of byte, out: array of real): real
{
	n := len out;
	sum := 0.0;
	for(i := 0; i < n; i++){
		v := int buf[i*2] | (int buf[i*2+1] << 8);
		if(v >= 32768)
			v -= 65536;
		r := real v;
		out[i] = r;
		sum += r;
	}
	mean := sum / real n;
	sq := 0.0;
	for(i = 0; i < n; i++){
		d := out[i] - mean;
		out[i] = d;
		sq += d * d;
	}
	return math->sqrt(sq / real n);
}

# Map signal energy above noise floor to 0.0 .. 8.0 rows using dB compression
leveldb(val, floor, gain: real): real
{
	ratio := (val * gain) / (floor * 1.15);
	if(ratio <= 1.0)
		return 0.0;
	db := 20.0 * math->log10(ratio);	# 0 dB at gate, ~30 dB full scale
	h := (db / 28.0) * 8.0;
	if(h < 0.0)
		h = 0.0;
	if(h > 8.0)
		h = 8.0;
	return h;
}

initfft()
{
	hann = array[FFTN] of real;
	bitrev = array[FFTN] of int;
	cosT = array[FFTN/2] of real;
	sinT = array[FFTN/2] of real;

	bits := 0;
	for(t := FFTN; t > 1; t >>= 1)
		bits++;

	for(i := 0; i < FFTN; i++){
		hann[i] = 0.5 * (1.0 - math->cos(2.0 * Math->Pi * real i / real (FFTN - 1)));
		r := 0;
		x := i;
		for(b := 0; b < bits; b++){
			r = (r << 1) | (x & 1);
			x >>= 1;
		}
		bitrev[i] = r;
	}
	for(i = 0; i < FFTN/2; i++){
		ang := -2.0 * Math->Pi * real i / real FFTN;
		cosT[i] = math->cos(ang);
		sinT[i] = math->sin(ang);
	}
}

# Adjust FFT band edges if the audio device runs at a rate other than 22050 Hz
scalebands(rate: int)
{
	if(rate <= 0 || rate == 22050)
		return;
	freqs := array[9] of { 90.0, 175.0, 310.0, 520.0, 880.0, 1480.0, 2550.0, 4400.0, 7800.0 };
	maxbin := FFTN / 2 - 1;
	for(k := 0; k < 8; k++){
		lo := int (freqs[k] * real FFTN / real rate + 0.5);
		hi := int (freqs[k+1] * real FFTN / real rate - 0.5);
		if(lo < 1) lo = 1;
		if(lo > maxbin) lo = maxbin;
		if(hi < lo) hi = lo;
		if(hi > maxbin) hi = maxbin;
		bandlo[k] = lo;
		bandhi[k] = hi;
	}
}

computebands(samples, re, im, out: array of real, accum: int)
{
	for(i := 0; i < FFTN; i++){
		j := bitrev[i];
		re[j] = samples[i] * hann[i];
		im[j] = 0.0;
	}

	# In-place Cooley-Tukey radix-2 DIT FFT
	for(size := 2; size <= FFTN; size <<= 1){
		half := size >> 1;
		step := FFTN / size;
		for(i = 0; i < FFTN; i += size){
			ti := 0;
			for(j := 0; j < half; j++){
				wr := cosT[ti];
				wi := sinT[ti];
				ti += step;
				u := i + j;
				v := u + half;
				tr := wr * re[v] - wi * im[v];
				ti2 := wr * im[v] + wi * re[v];
				re[v] = re[u] - tr;
				im[v] = im[u] - ti2;
				re[u] += tr;
				im[u] += ti2;
			}
		}
	}

	norm := 2.0 / real FFTN;
	for(k := 0; k < 8; k++){
		lo := bandlo[k];
		hi := bandhi[k];
		sum := 0.0;
		cnt := 0;
		for(b := lo; b <= hi; b++){
			sum += re[b]*re[b] + im[b]*im[b];
			cnt++;
		}
		mag := math->sqrt(sum / real cnt) * norm;
		if(accum)
			out[k] += mag;
		else
			out[k] = mag;
	}
}

# --- Rendering (8x8 RGB framebuffer) ---

clearfb(fb: array of byte)
{
	for(i := 0; i < len fb; i++)
		fb[i] = byte 0;
}

setpx(fb: array of byte, x, y, r, g, b: int)
{
	if(x < 0 || x >= W || y < 0 || y >= H)
		return;
	if(flip){
		x = W - 1 - x;
		y = H - 1 - y;
	}
	off := (y * W + x) * 3;
	fb[off] = byte clamp255(r);
	fb[off+1] = byte clamp255(g);
	fb[off+2] = byte clamp255(b);
}

clamp255(v: int): int
{
	if(v < 0) return 0;
	if(v > 255) return 255;
	return v;
}

# Classic VU color ramp from row 0 (bottom) to row 7 (top)
vucolor(row: int): (int, int, int)
{
	case row {
	0 =>	return (0, 220, 40);	# emerald green
	1 =>	return (0, 255, 10);	# bright green
	2 =>	return (60, 255, 0);	# lime
	3 =>	return (160, 240, 0);	# yellow-green
	4 =>	return (255, 210, 0);	# yellow
	5 =>	return (255, 120, 0);	# orange
	6 =>	return (255, 45, 0);	# red-orange
	* =>	return (255, 0, 15);	# hot red
	}
}

# Draw vertical bar in column x (h in 0..8, peak in 0..8)
# Row 0 is physical bottom (y = 7), row 7 is physical top (y = 0)
drawbar(fb: array of byte, x: int, h, peak: real)
{
	full := int h;
	frac := h - real full;
	if(full > H){
		full = H;
		frac = 0.0;
	}
	for(row := 0; row < full; row++){
		(r, g, b) := vucolor(row);
		setpx(fb, x, H - 1 - row, r, g, b);
	}
	if(full < H && frac > 0.08){
		(r, g, b) := vucolor(full);
		setpx(fb, x, H - 1 - full,
			int (real r * frac),
			int (real g * frac),
			int (real b * frac));
	}
	if(peak > 0.5){
		prow := int peak;
		if(prow >= H)
			prow = H - 1;
		if(prow >= full)
			setpx(fb, x, H - 1 - prow, 190, 230, 255);	# crisp ice-white peak dot
	}
}

drawpulse(fb: array of byte, lvl: real)
{
	# Center at (3.5, 3.5); max radius to corner is ~4.95
	rad := (lvl / 8.0) * 5.2;
	for(y := 0; y < H; y++){
		dy := real y - 3.5;
		for(x := 0; x < W; x++){
			dx := real x - 3.5;
			d := math->sqrt(dx*dx + dy*dy);
			if(d <= rad){
				fade := 1.0 - (d / (rad + 0.5));
				if(fade < 0.25)
					fade = 0.25;
				row := int ((d / 5.0) * 7.5);
				if(row > 7) row = 7;
				(r, g, b) := vucolor(row);
				# Shift low levels cool blue/cyan, high levels warm green->red
				if(lvl < 2.5){
					r = 0;
					g = int (120.0 * fade);
					b = int (255.0 * fade);
				}else{
					r = int (real r * fade);
					g = int (real g * fade);
					b = int (real b * fade);
				}
				setpx(fb, x, y, r, g, b);
			}
		}
	}
}

# --- Registry, Mount & IO Helpers ---

modename(m: int): string
{
	case m {
	ModeEQ =>	return "eq";
	ModeScroll =>	return "scroll";
	ModeBar =>	return "bar";
	ModePulse =>	return "pulse";
	* =>		return "eq";
	}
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

audiorate(path: string): int
{
	txt := readallpath(path);
	if(txt == nil)
		return 22050;
	(nil, lines) := sys->tokenize(txt, "\n");
	for(; lines != nil; lines = tl lines){
		(nil, f) := sys->tokenize(hd lines, " \t\r");
		if(f != nil && (hd f == "rate" || hd f == "inrate") && tl f != nil){
			r := int hd tl f;
			if(r >= 8000 && r <= 96000)
				return r;
		}
	}
	return 22050;
}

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

# Prefer camera microphone (sysname=camera or mic=*) over generic audio services
findmic(idx: string): (string, string)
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
		hasmic := 0;
		iscam := 0;
		sname := "audio";
		while(toks != nil && tl toks != nil){
			k := hd toks;
			v := hd tl toks;
			toks = tl tl toks;
			if(k == "resource" && v == "audio")
				matched = 1;
			if(k == "mic" && v != nil && v != "none")
				hasmic = 1;
			if(k == "sysname" && v != nil){
				sname = v;
				if(v == "camera")
					iscam = 1;
			}
		}
		if(!matched)
			continue;
		score := 1;
		if(hasmic)
			score += 2;
		if(iscam)
			score += 4;
		if(score > bestscore){
			bestscore = score;
			bestaddr = addr;
			bestname = sname;
		}
	}
	return (bestaddr, bestname);
}

findsvc(idx, wantres: string): (string, string)
{
	(nil, lines) := sys->tokenize(idx, "\n");
	for(; lines != nil; lines = tl lines){
		toks := str->unquoted(hd lines);
		if(toks == nil)
			continue;
		addr := hd toks;
		toks = tl toks;
		matched := 0;
		sname := wantres;
		while(toks != nil && tl toks != nil){
			k := hd toks;
			v := hd tl toks;
			toks = tl tl toks;
			if(k == "resource" && v == wantres)
				matched = 1;
			if(k == "sysname" && v != nil)
				sname = v;
		}
		if(matched)
			return (addr, sname);
	}
	return ("", "");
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
