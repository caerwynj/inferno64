implement MkLobbyIcon;

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Image, Rect, Point: import draw;

MkLobbyIcon: module
{
	init:	fn(ctxt: ref Draw->Context, argv: list of string);
};

display: ref Display;

# 28x28 Spree Agent Lobby icon:
# Gold Principal hub at top delegating to 3 color-coded Subordinate nodes below
# '.'=bg, 'O'=navy outline, 'Y'=gold principal, 'H'=gold hi, 'W'=white glint,
# 'L'=steel link, 'G'=local green sub, 'C'=cyan sub, 'B'=blue sub
sprite := array[] of {
	"............................",
	"............................",
	"..........OOOOOOOO..........",
	".........OYYHYYYYYO.........",
	"........OYWHHYYYYYYO........",
	"........OYYYYYYYYYYO........",
	"........OYYYYYYYYYYO........",
	".........OYYYYYYYYO.........",
	"..........OOOOOOOO..........",
	"............OLLO............",
	"............OLLO............",
	"........OOOOOLLO.OOO........",
	"......OOLLLLLLLLLLLOO.......",
	".....OLLOOOOLLLLOOOOLLO.....",
	".....OLLO..OLLO....OLLO.....",
	".....OLLO..OLLO....OLLO.....",
	"....OOOOO..OOOOO...OOOOO....",
	"...OGGGGO.OCCCCO..OBBBBBO...",
	"..OGWGGGGOOCWCCCO.OBWBBBBO..",
	"..OGGGGGGOOCCCCCO.OBBBBBBO..",
	"..OGGGGGGOOCCCCCO.OBBBBBBO..",
	"...OGGGGO.OCCCCO..OBBBBBO...",
	"....OOOO...OOOO....OOOOO....",
	"............................",
	".....OOOOOOOOOOOOOOOOOO.....",
	".....OLLLLLLLLLLLLLLLLO.....",
	".....OOOOOOOOOOOOOOOOOO.....",
	"............................",
};

init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	display = Display.allocate(nil);
	if(display == nil) {
		sys->fprint(sys->fildes(2), "mklobbyicon: no display: %r\n");
		return;
	}

	all := Rect(Point(0,0), Point(28,28));
	icon := display.newimage(all, draw->CMAP8, 0, draw->White);
	bg   := display.rgb(216, 220, 228);
	rim  := display.rgb(24, 38, 62);
	lnk  := display.rgb(104, 138, 184);
	gold := display.rgb(242, 182, 34);
	ghi  := display.rgb(255, 232, 132);
	grn  := display.rgb(44, 192, 96);
	cyan := display.rgb(38, 188, 218);
	blu  := display.rgb(66, 128, 232);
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
			'G' =>	col = grn;
			'C' =>	col = cyan;
			'B' =>	col = blu;
			'W' =>	col = wht;
			}
			if(col != nil)
				icon.draw(Rect(Point(x,y), Point(x+1,y+1)), col, nil, Point(0,0));
		}
	}

	mask := display.newimage(all, draw->GREY1, 0, draw->White);
	writeimg("/Apps/!Lobby/icons/!Lobby.bit",  icon);
	writeimg("/Apps/!Lobby/icons/!Lobby.mask", mask);
	sys->print("wrote !Lobby\n");
}

writeimg(path: string, img: ref Image)
{
	fd := sys->create(path, Sys->OWRITE, 8r644);
	if(fd == nil) {
		sys->fprint(sys->fildes(2), "mklobbyicon: create %s: %r\n", path);
		return;
	}
	if(display.writeimage(fd, img) < 0)
		sys->fprint(sys->fildes(2), "mklobbyicon: writeimage %s: %r\n", path);
}
