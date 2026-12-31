implement MkVaultIcon;

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Image, Rect, Point: import draw;

MkVaultIcon: module
{
	init:	fn(ctxt: ref Draw->Context, argv: list of string);
};

display: ref Display;

# 28x28 Obsidian Memory Palace crystal gem icon
# '.'=bg, 'O'=deep indigo rim, 'L'=lavender highlight, 'P'=purple facet,
# 'V'=vivid violet facet, 'D'=deep shadow facet, 'W'=white specular glint
sprite := array[] of {
	"............................",
	"............................",
	"............OOOO............",
	"...........OLWWLO...........",
	"..........OLLWVVVO..........",
	".........OLLLVVVVVO.........",
	"........OLLLLVVVVVVO........",
	".......OLLLLOVVVVVVVO.......",
	"......OLLLLOVVVVVVVVDO......",
	".....OLLLLOPPPVVVVVVDDO.....",
	"....OLLLLOPPPPPVVVVVDDDO....",
	"....OPLLOPPPPPPPVVVVDDDO....",
	"...OPPPOPPPPPPPPPVVVDDDDO...",
	"...OPPOPPPPPPPPPPPVVDDDDO...",
	"...OPOPPPPPPPPPPPPPDDDDDO...",
	"...OOPPPPPPPPPPPPPODDDDDO...",
	"....OPPPPPPPPPPPPOODDDDO....",
	"....OPPPPPPPPPPPODDDDDDO....",
	".....OPPPPPPPPPODDDDDDO.....",
	"......OPPPPPPPODDDDDDO......",
	".......OPPPPPODDDDDDO.......",
	"........OPPPODDDDDDO........",
	".........OPODDDDDDO.........",
	"..........OODDDDDO..........",
	"...........ODDDDO...........",
	"............OOOO............",
	"............................",
	"............................",
};

init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	display = Display.allocate(nil);
	if(display == nil) {
		sys->fprint(sys->fildes(2), "mkvaulticon: no display: %r\n");
		return;
	}

	all := Rect(Point(0,0), Point(28,28));
	icon := display.newimage(all, draw->CMAP8, 0, draw->White);
	bg   := display.rgb(216, 220, 228);
	rim  := display.rgb(34, 18, 58);
	lav  := display.rgb(196, 152, 252);
	vio  := display.rgb(148, 86, 232);
	pur  := display.rgb(112, 56, 196);
	shd  := display.rgb(66, 30, 124);
	wht  := display.rgb(244, 236, 255);

	icon.draw(all, bg, nil, Point(0,0));

	for(y := 0; y < len sprite && y < 28; y++) {
		row := sprite[y];
		for(x := 0; x < len row && x < 28; x++) {
			col: ref Image = nil;
			case row[x] {
			'O' =>	col = rim;
			'L' =>	col = lav;
			'V' =>	col = vio;
			'P' =>	col = pur;
			'D' =>	col = shd;
			'W' =>	col = wht;
			}
			if(col != nil)
				icon.draw(Rect(Point(x,y), Point(x+1,y+1)), col, nil, Point(0,0));
		}
	}

	mask := display.newimage(all, draw->GREY1, 0, draw->White);
	writeimg("/Apps/!Vault/icons/!Vault.bit",  icon);
	writeimg("/Apps/!Vault/icons/!Vault.mask", mask);
	sys->print("wrote !Vault\n");
}

writeimg(path: string, img: ref Image)
{
	fd := sys->create(path, Sys->OWRITE, 8r644);
	if(fd == nil) {
		sys->fprint(sys->fildes(2), "mkvaulticon: create %s: %r\n", path);
		return;
	}
	if(display.writeimage(fd, img) < 0)
		sys->fprint(sys->fildes(2), "mkvaulticon: writeimage %s: %r\n", path);
}
