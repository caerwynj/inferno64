implement MkRegistryIcon;

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Image, Rect, Point: import draw;

MkRegistryIcon: module
{
	init:	fn(ctxt: ref Draw->Context, argv: list of string);
};

display: ref Display;

# 28x28 registry hub-and-spoke network icon (symmetric 4-way constellation)
# '.'=bg, 'O'=navy rim, 'L'=link, 'Y'=gold hub, 'H'=gold hi, 'W'=white glint,
# 'C'=cyan node, 'G'=green node, 'B'=blue node, 'P'=coral/magenta node
sprite := array[] of {
	"............................",
	"............................",
	"............OOOO............",
	"...........OCCCCO...........",
	"..........OCWCCCCO..........",
	"..........OCCCCCCO..........",
	"...........OCCCCO...........",
	"............OOOO............",
	"............OLLO............",
	"............OLLO............",
	"............OOOO............",
	"...OOOO...OOYYYYOO...OOOO...",
	"..OGGGGO.OYHYYYYYYO.OBBBBO..",
	".OGWGGGGOOYHHYYYYYOOBWBBBBO.",
	".OGGGGGGOLLYYYYYYLLOBBBBBBO.",
	".OGGGGGGOLLYYYYYYLLOBBBBBBO.",
	"..OGGGGOOYYYYYYYYYYOOBBBBO..",
	"...OOOO...OOYYYYOO...OOOO...",
	"............OOOO............",
	"............OLLO............",
	"............OLLO............",
	"............OOOO............",
	"...........OPPPPO...........",
	"..........OPWPPPPO..........",
	"..........OPPPPPPO..........",
	"...........OPPPPO...........",
	"............OOOO............",
	"............................",
};

init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	display = Display.allocate(nil);
	if(display == nil) {
		sys->fprint(sys->fildes(2), "mkregistryicon: no display: %r\n");
		return;
	}

	all := Rect(Point(0,0), Point(28,28));
	icon := display.newimage(all, draw->CMAP8, 0, draw->White);
	bg   := display.rgb(216, 220, 228);
	rim  := display.rgb(34, 48, 72);
	lnk  := display.rgb(110, 145, 190);
	gold := display.rgb(240, 184, 36);
	ghi  := display.rgb(255, 232, 132);
	cyan := display.rgb(40, 196, 224);
	grn  := display.rgb(52, 196, 98);
	blu  := display.rgb(68, 132, 236);
	pink := display.rgb(228, 78, 138);
	wht  := display.white;

	icon.draw(all, bg, nil, Point(0,0));

	for(y := 0; y < len sprite && y < 28; y++) {
		row := sprite[y];
		for(x := 0; x < len row && x < 28; x++) {
			col: ref Image = nil;
			case row[x] {
			'O' =>	col = rim;
			'L' =>	col = lnk;
			'Y' =>	col = gold;
			'H' =>	col = ghi;
			'C' =>	col = cyan;
			'G' =>	col = grn;
			'B' =>	col = blu;
			'P' =>	col = pink;
			'W' =>	col = wht;
			}
			if(col != nil)
				icon.draw(Rect(Point(x,y), Point(x+1,y+1)), col, nil, Point(0,0));
		}
	}

	mask := display.newimage(all, draw->GREY1, 0, draw->White);
	writeimg("/Apps/!Registry/icons/!Registry.bit",  icon);
	writeimg("/Apps/!Registry/icons/!Registry.mask", mask);
	sys->print("wrote !Registry\n");
}

writeimg(path: string, img: ref Image)
{
	fd := sys->create(path, Sys->OWRITE, 8r644);
	if(fd == nil) {
		sys->fprint(sys->fildes(2), "mkregistryicon: create %s: %r\n", path);
		return;
	}
	if(display.writeimage(fd, img) < 0)
		sys->fprint(sys->fildes(2), "mkregistryicon: writeimage %s: %r\n", path);
}
