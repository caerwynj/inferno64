implement MkNsIcon;

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Image, Rect, Point: import draw;

MkNsIcon: module
{
	init:	fn(ctxt: ref Draw->Context, argv: list of string);
};

display: ref Display;

# 28x28 Namespace / Mount Tree icon
# Root "/" node at top branching into 3 mounted directory/service nodes
# '.'=bg, 'O'=navy outline, 'B'=cobalt root, 'H'=light blue hi, 'W'=white,
# 'L'=trunk/branch, 'G'=emerald mount, 'Y'=gold mount, 'C'=cyan mount
sprite := array[] of {
	"............................",
	"............................",
	".........OOOOOOOOOO.........",
	"........OBHHBBBBBBBO........",
	"........OBBWWBBBBBB0........",
	"........OBBBWWBBBBBO........",
	"........OBBBBWWBBBBO........",
	"........OBBBBBBBBBBO........",
	".........OOOOOOOOOO.........",
	"............OLLO............",
	"............OLLO............",
	".....OOOOOOOOOOOOOOOOOO.....",
	".....OLLLLLLLLLLLLLLLLO.....",
	".....OLLO...OLLO...OLLO.....",
	".....OLLO...OLLO...OLLO.....",
	"...OOOOOO..OOOOOO..OOOOOO...",
	"..OGGGGGGOOYYYYYYOOCCCCCCO..",
	"..OGWGGGGOOYWYYYYOOCWCCCCO..",
	"..OGGGGGGOOYYYYYYOOCCCCCCO..",
	"..OGGGGGGOOYYYYYYOOCCCCCCO..",
	"..OGGGGGGOOYYYYYYOOCCCCCCO..",
	"...OOOOOO..OOOOOO..OOOOOO...",
	"............................",
	"....OOOOOOOOOOOOOOOOOOOO....",
	"....OLLLLLLLLLLLLLLLLLLO....",
	"....OOOOOOOOOOOOOOOOOOOO....",
	"............................",
	"............................",
};

init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	display = Display.allocate(nil);
	if(display == nil) {
		sys->fprint(sys->fildes(2), "mknsicon: no display: %r\n");
		return;
	}

	all := Rect(Point(0,0), Point(28,28));
	icon := display.newimage(all, draw->CMAP8, 0, draw->White);
	bg   := display.rgb(216, 220, 228);
	rim  := display.rgb(22, 38, 64);
	lnk  := display.rgb(98, 134, 178);
	blu  := display.rgb(42, 112, 204);
	hi   := display.rgb(112, 182, 244);
	grn  := display.rgb(44, 186, 104);
	gold := display.rgb(236, 182, 44);
	cyan := display.rgb(38, 188, 218);
	wht  := display.white;

	icon.draw(all, bg, nil, Point(0,0));

	for(y := 0; y < len sprite && y < 28; y++) {
		row := sprite[y];
		for(x := 0; x < len row && x < 28; x++) {
			col: ref Image = nil;
			case row[x] {
			'O' or '0' => col = rim;
			'L' => col = lnk;
			'B' => col = blu;
			'H' => col = hi;
			'G' => col = grn;
			'Y' => col = gold;
			'C' => col = cyan;
			'W' => col = wht;
			}
			if(col != nil)
				icon.draw(Rect(Point(x,y), Point(x+1,y+1)), col, nil, Point(0,0));
		}
	}

	mask := display.newimage(all, draw->GREY1, 0, draw->White);
	writeimg("/Apps/!Namespace/icons/!Namespace.bit",  icon);
	writeimg("/Apps/!Namespace/icons/!Namespace.mask", mask);
	sys->print("wrote !Namespace\n");
}

writeimg(path: string, img: ref Image)
{
	fd := sys->create(path, Sys->OWRITE, 8r644);
	if(fd == nil) {
		sys->fprint(sys->fildes(2), "mknsicon: create %s: %r\n", path);
		return;
	}
	if(display.writeimage(fd, img) < 0)
		sys->fprint(sys->fildes(2), "mknsicon: writeimage %s: %r\n", path);
}
