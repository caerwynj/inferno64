implement MkStoreIcon;

# Generates 28x28 CMAP8 !Store desktop icon (shopping bag / package grid motif)

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Image, Point, Rect: import draw;

MkStoreIcon: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	disp := Display.allocate(nil);
	if(disp == nil)
		raise "fail:display";

	outpath := "/Apps/!Store/icons/!Store.bit";
	if(len args >= 2)
		outpath = hd tl args;

	bg := disp.color(int 16rDDFFFFFF);	# standard icon transparent bg (cmap 221)
	bag := disp.color(int 16r2B9348FF);
	rim := disp.color(int 16r1B4332FF);
	box := disp.color(int 16rF4A261FF);
	hi := disp.color(int 16rFFFFFFFF);

	img := disp.newimage(Rect((0, 0), (28, 28)), Draw->CMAP8, 0, int 16rDDFFFFFF);
	img.draw(img.r, bg, nil, (0, 0));

	# Handle arch
	img.draw(Rect((9, 3), (19, 5)), rim, nil, (0, 0));
	img.draw(Rect((9, 4), (11, 9)), rim, nil, (0, 0));
	img.draw(Rect((17, 4), (19, 9)), rim, nil, (0, 0));

	# Bag body
	img.draw(Rect((4, 8), (24, 25)), rim, nil, (0, 0));
	img.draw(Rect((5, 9), (23, 24)), bag, nil, (0, 0));

	# 2x2 App package tiles inside bag
	img.draw(Rect((8, 12), (13, 17)), box, nil, (0, 0));
	img.draw(Rect((15, 12), (20, 17)), hi, nil, (0, 0));
	img.draw(Rect((8, 18), (13, 22)), hi, nil, (0, 0));
	img.draw(Rect((15, 18), (20, 22)), box, nil, (0, 0));

	fd := sys->create(outpath, Sys->OWRITE, 8r666);
	if(fd == nil)
		raise "fail:create";
	disp.writeimage(fd, img);
	sys->print("wrote !Store\n");
}
