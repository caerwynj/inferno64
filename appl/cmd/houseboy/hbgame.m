# Shared HouseBoy game interface & 24-color palette.
# hbmenu allocates Display, Font, 24-color CMAP8-native palette, and a single
# persistent /dev/keyboard reader ONCE for the session and passes them into
# every game's run() entrypoint. This avoids:
#  - killing/reopening /dev/keyboard (no "rread fdtochan failed: interrupted")
#  - duplicate Font.open("*default*") cacheimage allocations on HouseBoy's SRAM
#  - per-game disp.color() leaks on HouseBoy's 264KB RP2040 SRAM
Hbgame: module
{
	P_BLACK,
	P_DARKBG,
	P_HUD,
	P_SLATE,
	P_STEEL,
	P_SILVER,
	P_WHITE,

	P_RED,
	P_CRIMSON,
	P_ORANGE,
	P_YELLOW,
	P_GOLD,
	P_TAN,
	P_WOOD,
	P_BROWN,
	P_SKIN,

	P_LIME,
	P_GREEN,
	P_FOREST,
	P_CYAN,
	P_SKY,
	P_BLUE,
	P_NAVY,
	P_VIOLET,
	NPAL: con iota;

	run:	fn(disp: ref Draw->Display, font: ref Draw->Font, pal: array of ref Draw->Image, keyc: chan of int);
};
