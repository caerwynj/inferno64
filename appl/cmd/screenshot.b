implement Screenshot;

#
# screenshot — Capture the Inferno display to an Inferno .bit image or PPM (-p).
#
# Usage:
#   screenshot [-p] [-r x0,y0,x1,y1] [outfile]
#

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "draw.m";
	draw: Draw;
	Display, Image, Rect, Point: import draw;
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "arg.m";
	arg: Arg;

Screenshot: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

fail(msg: string)
{
	sys->fprint(sys->fildes(2), "screenshot: %s\n", msg);
	raise "fail:" + msg;
}

parse_rect(s: string): (Rect, int)
{
	(n, toks) := sys->tokenize(s, ", ");
	if(n != 4)
		return (Rect((0, 0), (0, 0)), 0);
	x0 := int hd toks; toks = tl toks;
	y0 := int hd toks; toks = tl toks;
	x1 := int hd toks; toks = tl toks;
	y1 := int hd toks;
	if(x1 <= x0 || y1 <= y0)
		return (Rect((0, 0), (0, 0)), 0);
	return (Rect((x0, y0), (x1, y1)), 1);
}

init(ctxt: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	if(draw == nil)
		fail(sprint("cannot load %s: %r", Draw->PATH));
	bufio = load Bufio Bufio->PATH;
	if(bufio == nil)
		fail(sprint("cannot load %s: %r", Bufio->PATH));
	arg = load Arg Arg->PATH;
	if(arg == nil)
		fail(sprint("cannot load %s: %r", Arg->PATH));

	ppm := 0;
	hasrect := 0;
	cropr := Rect((0, 0), (0, 0));

	arg->init(args);
	arg->setusage("screenshot [-p] [-r x0,y0,x1,y1] [outfile]");
	while((o := arg->opt()) != 0)
		case o {
		'p' =>
			ppm = 1;
		'r' =>
			ok: int;
			(cropr, ok) = parse_rect(arg->earg());
			if(!ok)
				arg->usage();
			hasrect = 1;
		* =>
			arg->usage();
		}
	argv := arg->argv();
	outfile := "";
	if(argv != nil) {
		outfile = hd argv;
		if(tl argv != nil)
			arg->usage();
	}

	disp: ref Display;
	if(ctxt != nil && ctxt.display != nil)
		disp = ctxt.display;
	else
		disp = Display.allocate(nil);
	if(disp == nil)
		fail(sprint("cannot allocate display: %r"));

	src := disp.image;
	if(src == nil)
		fail("display has no screen image");

	r := src.r;
	if(hasrect) {
		(ir, ok) := r.clip(cropr);
		if(!ok || ir.dx() <= 0 || ir.dy() <= 0)
			fail("crop rectangle outside display bounds");
		r = ir;
	}

	w := r.dx();
	h := r.dy();

	outfd: ref Sys->FD;
	if(outfile == "" || outfile == "-")
		outfd = sys->fildes(1);
	else {
		outfd = sys->create(outfile, Sys->OWRITE, 8r666);
		if(outfd == nil)
			fail(sprint("cannot create %s: %r", outfile));
	}

	if(!ppm) {
		cap := src;
		if(hasrect || r.min.x != 0 || r.min.y != 0) {
			cap = disp.newimage(Rect((0, 0), (w, h)), src.chans, 0, Draw->Black);
			if(cap == nil)
				fail(sprint("newimage: %r"));
			cap.draw(cap.r, src, nil, r.min);
		}
		if(disp.writeimage(outfd, cap) < 0)
			fail(sprint("writeimage: %r"));
		return;
	}

	# Convert to RGB24 for PPM P6 output
	rgb := disp.newimage(Rect((0, 0), (w, h)), Draw->RGB24, 0, Draw->Black);
	if(rgb == nil)
		fail(sprint("newimage RGB24: %r"));
	rgb.draw(rgb.r, src, nil, r.min);

	bio := bufio->fopen(outfd, Bufio->OWRITE);
	if(bio == nil)
		fail(sprint("bufio fopen: %r"));
	bio.puts(sprint("P6\n%d %d\n255\n", w, h));

	row := array[w * 3] of byte;
	for(y := 0; y < h; y++) {
		nr := rgb.readpixels(Rect((0, y), (w, y + 1)), row);
		if(nr != len row)
			fail(sprint("readpixels row %d: got %d expected %d: %r", y, nr, len row));
		# Inferno Draw->RGB24 is stored B, G, R in memory; PPM P6 expects R, G, B.
		for(x := 0; x < len row; x += 3) {
			tmp := row[x];
			row[x] = row[x + 2];
			row[x + 2] = tmp;
		}
		if(bio.write(row, len row) != len row)
			fail(sprint("write row %d: %r", y));
	}
	bio.flush();
}
