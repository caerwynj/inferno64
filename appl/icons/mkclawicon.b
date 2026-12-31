implement MkClawIcon;

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Image, Rect, Point: import draw;

MkClawIcon: module
{
	init:	fn(ctxt: ref Draw->Context, argv: list of string);
};

display: ref Display;

# 28x28 lobster claw sprite ('.'=bg, 'O'=rim, 'R'=red, 'H'=highlight, 'D'=shadow)
sprite := array[] of {
	"............................",
	"............................",
	"............OOOOOO..........",
	".........OOORRRRRROOO.......",
	".......OORHHRRRRRRRRROO.....",
	"......ORHHHRRRRRRRRRRRRO....",
	".....ORHHRRRRRRROOORRRRRO...",
	"....ORHHRRRRRRO....OORRRRO..",
	"....ORHRRRRRRO.......OORRO..",
	"...ORHHRRRRRO..........OO...",
	"...ORHRRRRRRO...............",
	"...ORRRRRRRRO.........OOO...",
	"...ORRRRRRRRRO......OORRRO..",
	"...ORRRRRRRRRRO...OORRRRRO..",
	"...ORRRRRRRRRRROOORRRRRRRO..",
	"....ORRRRRRRRRRRRRRRRRRRO...",
	"....ORRRRRRRRRRRRRRRRRRO....",
	".....ORRRRRDDDRRRRRRRRO.....",
	".....OORRRDDDDDRRRRRRO......",
	"......OORDDDDDDDRRRRO.......",
	".....OORRRDDDDDRRROO........",
	"....ORRRRRDDDDDOOO..........",
	"...ORRRRRDDOOOO.............",
	"...ORRRDDDO.................",
	"....OODDOO..................",
	".....OOOO...................",
	"............................",
	"............................",
};

init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	display = Display.allocate(nil);
	if(display == nil) {
		sys->fprint(sys->fildes(2), "mkclawicon: no display: %r\n");
		return;
	}

	all := Rect(Point(0,0), Point(28,28));
	icon := display.newimage(all, draw->CMAP8, 0, draw->White);
	bg   := display.rgb(216, 220, 228);
	rim  := display.rgb(110, 18, 16);
	red  := display.rgb(224, 46, 36);
	dark := display.rgb(165, 26, 22);
	hi   := display.rgb(255, 146, 118);

	icon.draw(all, bg, nil, Point(0,0));

	for(y := 0; y < len sprite && y < 28; y++) {
		row := sprite[y];
		for(x := 0; x < len row && x < 28; x++) {
			col: ref Image = nil;
			case row[x] {
			'O' =>	col = rim;
			'R' =>	col = red;
			'H' =>	col = hi;
			'D' =>	col = dark;
			}
			if(col != nil)
				icon.draw(Rect(Point(x,y), Point(x+1,y+1)), col, nil, Point(0,0));
		}
	}

	mask := display.newimage(all, draw->GREY1, 0, draw->White);
	writeimg("/Apps/!Claw/icons/!Claw.bit",  icon);
	writeimg("/Apps/!Claw/icons/!Claw.mask", mask);
	sys->print("wrote !Claw\n");
}

writeimg(path: string, img: ref Image)
{
	fd := sys->create(path, Sys->OWRITE, 8r644);
	if(fd == nil) {
		sys->fprint(sys->fildes(2), "mkclawicon: create %s: %r\n", path);
		return;
	}
	if(display.writeimage(fd, img) < 0)
		sys->fprint(sys->fildes(2), "mkclawicon: writeimage %s: %r\n", path);
}
