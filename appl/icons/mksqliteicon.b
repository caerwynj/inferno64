implement MkSqliteIcon;

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Image, Rect, Point: import draw;

MkSqliteIcon: module
{
	init:	fn(ctxt: ref Draw->Context, argv: list of string);
};

display: ref Display;

# 28x28 SQLite3 3-tier database cylinder icon
# '.'=bg, 'O'=deep navy rim, 'L'=sky blue top, 'C'=mid-light cyan-blue,
# 'W'=white glint, 'H'=bright highlight, 'B'=SQLite blue body, 'D'=shaded blue
sprite := array[] of {
	"............................",
	"............................",
	"........OOOOOOOOOOOO........",
	".....OOOWWLLLLLLLLCCOOO.....",
	"....OOWWLLLLLLLLLLLLCCOO....",
	"...OOWLLLLLLLLLLLLLLLLCOO...",
	"...OLLLLLLLLLLLLLLLLLLCCO...",
	"...OOCLLLLLLLLLLLLLLCCCOO...",
	"...OBBOOCCCCCCCCCCCCOODDO...",
	"...OHBBBBOOOOOOOOOODDDDDO...",
	"...OWHBBBBBBBBBBBBDDDDDDO...",
	"...OWHBBBBBBBBBBBBDDDDDDO...",
	"...OWHBBBBBBBBBBBBDDDDDDO...",
	"...OOOBBBBBBBBBBBBDDDDOOO...",
	"...OBBOOOOOOOOOOOOOOOODDO...",
	"...OWHBBBBBBBBBBBBDDDDDDO...",
	"...OWHBBBBBBBBBBBBDDDDDDO...",
	"...OWHBBBBBBBBBBBBDDDDDDO...",
	"...OOOBBBBBBBBBBBBDDDDOOO...",
	"...OBBOOOOOOOOOOOOOOOODDO...",
	"...OWHBBBBBBBBBBBBDDDDDDO...",
	"...OWHBBBBBBBBBBBBDDDDDDO...",
	"...OWHBBBBBBBBBBBBDDDDDDO...",
	"...OOHBBBBBBBBBBBBDDDDDOO...",
	"....OOHBBBBBBBBBBBDDDDOO....",
	".....OOOBBBBBBBBDDDDOOO.....",
	"........OOOOOOOOOOOO........",
	"............................",
};

init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	display = Display.allocate(nil);
	if(display == nil) {
		sys->fprint(sys->fildes(2), "mksqliteicon: no display: %r\n");
		return;
	}

	all := Rect(Point(0,0), Point(28,28));
	icon := display.newimage(all, draw->CMAP8, 0, draw->White);
	bg   := display.rgb(216, 220, 228);
	rim  := display.rgb(16, 42, 68);
	topc := display.rgb(120, 200, 248);
	capc := display.rgb(74, 168, 228);
	hi   := display.rgb(92, 180, 236);
	body := display.rgb(34, 118, 184);
	shd  := display.rgb(22, 82, 136);
	wht  := display.rgb(224, 246, 255);

	icon.draw(all, bg, nil, Point(0,0));

	for(y := 0; y < len sprite && y < 28; y++) {
		row := sprite[y];
		for(x := 0; x < len row && x < 28; x++) {
			col: ref Image = nil;
			case row[x] {
			'O' =>	col = rim;
			'L' =>	col = topc;
			'C' =>	col = capc;
			'H' =>	col = hi;
			'B' =>	col = body;
			'D' =>	col = shd;
			'W' =>	col = wht;
			}
			if(col != nil)
				icon.draw(Rect(Point(x,y), Point(x+1,y+1)), col, nil, Point(0,0));
		}
	}

	mask := display.newimage(all, draw->GREY1, 0, draw->White);
	writeimg("/Apps/!Sqlite/icons/!Sqlite.bit",  icon);
	writeimg("/Apps/!Sqlite/icons/!Sqlite.mask", mask);
	sys->print("wrote !Sqlite\n");
}

writeimg(path: string, img: ref Image)
{
	fd := sys->create(path, Sys->OWRITE, 8r644);
	if(fd == nil) {
		sys->fprint(sys->fildes(2), "mksqliteicon: create %s: %r\n", path);
		return;
	}
	if(display.writeimage(fd, img) < 0)
		sys->fprint(sys->fildes(2), "mksqliteicon: writeimage %s: %r\n", path);
}
