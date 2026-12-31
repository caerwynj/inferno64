# HouseQuest - Legend of Zelda style 2D dungeon explorer mapped to the
# real house floor plan for HouseBoy (220x176 landscape LCD, D-pad + A/B/Start/Select).
# Each room includes interactive home-automation Device hooks ready to bind to
# Inferno 9P / Styx house automation control files.
implement HouseQuest;

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Image, Font, Point, Rect: import draw;
include "keyboard.m";
	Up, Down, Left, Right, Esc: import Keyboard;
include "hbgame.m";

HouseQuest: module
{
	init:	fn(ctxt: ref Draw->Context, argv: list of string);
	run:	fn(d: ref Draw->Display, f: ref Draw->Font, pal: array of ref Draw->Image, keyc: chan of int);
};

# Screen layout (220x176)
HUDH: con 28;
TILE: con 12;
COLS: con 18;		# 18*12 = 216 px
ROWS: con 12;		# 12*12 = 144 px
OX: con 2;
OY: con 30;
STEP: con 6;		# half-tile movement step

# Directions
DIR_N, DIR_S, DIR_W, DIR_E: con iota;

# Room IDs matching floorplan.png
R_FAMILY, R_MUD, R_GARAGE, R_LAUNDRY, R_OFFICE, R_KITCHEN,
R_HALFBATH, R_LIVING, R_DINING, R_HALL, R_NBED, R_HBATH,
R_SWBED, R_SEBED, R_MASTER, R_MBATH, NROOMS: con iota;

# Floor styles
FL_WOOD, FL_TILE, FL_STONE, FL_CONCRETE: con iota;

# Tile types
T_FLOOR, T_WALL, T_DOOR, T_WINDOW, T_RUG, T_TABLE, T_STOOL,
T_BED, T_CRATE, T_COUNTER, T_STOVE, T_SINK, T_TUB, T_TOILET,
T_SOFA, T_BOOKSHELF, T_DESK, T_CAR, T_STAIRS, T_FIREPLACE,
T_WASHER, T_LAMP, T_GARAGEDOOR, T_THERMO: con iota;

# Device kinds (for future Inferno house automation hooks)
DEV_LAMP, DEV_FIRE, DEV_STOVE, DEV_GARAGE, DEV_APPL, DEV_TERM, DEV_THERMO: con iota;

Door: adt {
	side:	int;	# DIR_N, DIR_S, DIR_W, DIR_E
	pos:	int;	# tile index along wall (col for N/S, row for E/W)
	width:	int;	# 2 tiles wide (pos, pos+1)
	dest:	int;	# destination Room ID
	dtx:	int;	# spawn tile x in dest room
	dty:	int;	# spawn tile y in dest room
};

Device: adt {
	name:	string;
	kind:	int;
	path:	string;	# optional Inferno 9P device ctl path (e.g. /n/house/living/lamp)
	tx, ty:	int;
	state:	int;	# 0 = off/closed, 1 = on/open
};

Room: adt {
	id:		int;
	name:		string;
	short:		string;
	mx, my:		int;	# minimap grid coordinates (0..6, 0..3)
	floor:		int;
	visited:	int;
	tiles:		array of array of int;
	doors:		array of Door;
	devs:		array of ref Device;
};

# Color palette indices
C_HUD, C_HUDLINE, C_TEXT, C_HI, C_DIM, C_HEART,
C_WALLOUT, C_WALLMID, C_WALLIN, C_WALLDARK, C_WINDOW,
C_WOOD1, C_WOOD2, C_TILE1, C_TILE2, C_CONC1, C_CONC2,
C_RUG1, C_RUG2, C_FURN1, C_FURN2, C_BED, C_PILLOW,
C_PORC, C_METAL, C_CAR, C_FIRE1, C_FIRE2,
C_HERO_CAP, C_HERO_TUNIC, C_HERO_SKIN, C_HERO_BOOT, C_SWORD,
C_MAPVIS, C_MAPCUR, C_MAPUNV, C_ON, C_OFF, NCOLS: con iota;

disp: ref Display;
img: ref Image;
font: ref Font;
cols: array of ref Image;

rooms: array of ref Room;
curroom: int;
px, py: int;		# hero pixel coordinates inside room (0..COLS*TILE-1, 0..ROWS*TILE-1)
facing: int;
walkframe: int;
swinging: int;
mapopen: int;
statusmsg: string;
nearDev: ref Device;

init(ctxt: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	if(draw == nil){
		sys->fprint(sys->fildes(2), "housequest: cannot load Draw: %r\n");
		return;
	}

	d: ref Display;
	if(ctxt != nil && ctxt.display != nil)
		d = ctxt.display;
	else {
		d = Display.allocate(nil);
		if(d == nil)
			d = Display.allocate("/mnt/term/dev");
	}
	if(d == nil){
		sys->fprint(sys->fildes(2), "housequest: Display.allocate failed: %r\n");
		return;
	}
	f := Font.open(d, "*default*");
	if(f == nil){
		sys->fprint(sys->fildes(2), "housequest: Font.open failed: %r\n");
		return;
	}
	kfd := openkbd();
	if(kfd == nil)
		return;
	keyc := chan of int;
	kpidc := chan of int;
	spawn kbdreader(kfd, keyc, kpidc);
	kbdpid := <-kpidc;

	run(d, f, nil, keyc);

	killpid(kbdpid);
}

run(d: ref Draw->Display, f: ref Draw->Font, pal: array of ref Draw->Image, keyc: chan of int)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	if(d == nil || f == nil || draw == nil)
		return;

	disp = d;
	font = f;
	img = disp.image;
	img.flush(Draw->Flushoff);
	initcolors(pal);
	buildhouse();

	# Start in the Living Room (center of the house, on the green rug)
	curroom = R_LIVING;
	rooms[curroom].visited = 1;
	px = 8 * TILE;
	py = 4 * TILE;
	facing = DIR_N;
	walkframe = 0;
	swinging = 0;
	mapopen = 0;
	statusmsg = "A:Use B:Swd St:Map";
	nearDev = findneardevice();

	drawall();

	for(;;){
		ch := <-keyc;
		if(ch < 0 || ch == '\t' || ch == 'q' || ch == Esc)
			break;

		if(mapopen){
			if(ch == '\n' || ch == '\r' || ch == 'b' || ch == 'a' || ch == ' '){
				mapopen = 0;
				drawall();
			}
			continue;
		}

		case ch {
		Up or 'w' or 'k' =>
			trywalk(DIR_N, 0, -STEP);
		Down or 's' or 'j' =>
			trywalk(DIR_S, 0, STEP);
		Left or 'h' =>
			trywalk(DIR_W, -STEP, 0);
		Right or 'l' =>
			trywalk(DIR_E, STEP, 0);
		'a' or ' ' =>
			interact();
		'b' =>
			dosword();
		'\n' or '\r' =>
			mapopen = 1;
			drawmapoverlay();
		}
	}

	cleanup();
}

cleanup()
{
	if(img != nil)
		img.flush(Draw->Flushon);
	cols = nil;
	font = nil;
	img = nil;
	disp = nil;
}

initcolors(pal: array of ref Image)
{
	if(pal == nil){
		rgba := array[Hbgame->NPAL] of {
			Hbgame->P_BLACK		=> int 16r0A0E14FF,
			Hbgame->P_DARKBG	=> int 16r161E28FF,
			Hbgame->P_HUD		=> int 16r1A1820FF,
			Hbgame->P_SLATE		=> int 16r384858FF,
			Hbgame->P_STEEL		=> int 16r687C8CFF,
			Hbgame->P_SILVER	=> int 16rA8B8C4FF,
			Hbgame->P_WHITE		=> int 16rF0F4F8FF,
			Hbgame->P_RED		=> int 16rEE3333FF,
			Hbgame->P_CRIMSON	=> int 16rB83844FF,
			Hbgame->P_ORANGE	=> int 16rFF8822FF,
			Hbgame->P_YELLOW	=> int 16rFFEE38FF,
			Hbgame->P_GOLD		=> int 16rD4B878FF,
			Hbgame->P_TAN		=> int 16rA88450FF,
			Hbgame->P_WOOD		=> int 16r7C5430FF,
			Hbgame->P_BROWN		=> int 16r4E3018FF,
			Hbgame->P_SKIN		=> int 16rF8C890FF,
			Hbgame->P_LIME		=> int 16r60FF78FF,
			Hbgame->P_GREEN		=> int 16r28C048FF,
			Hbgame->P_FOREST	=> int 16r386830FF,
			Hbgame->P_CYAN		=> int 16r38E8F8FF,
			Hbgame->P_SKY		=> int 16r60B4F0FF,
			Hbgame->P_BLUE		=> int 16r3070D8FF,
			Hbgame->P_NAVY		=> int 16r183454FF,
			Hbgame->P_VIOLET	=> int 16rCC66FFFF,
		};
		pal = array[Hbgame->NPAL] of ref Image;
		r := Rect((0, 0), (1, 1));
		for(i := 0; i < Hbgame->NPAL; i++)
			pal[i] = disp.newimage(r, disp.image.chans, 1, rgba[i]);
	}

	cols = array[NCOLS] of ref Image;
	cols[C_HUD]        = pal[Hbgame->P_HUD];
	cols[C_HUDLINE]    = pal[Hbgame->P_BROWN];
	cols[C_TEXT]       = pal[Hbgame->P_WHITE];
	cols[C_HI]         = pal[Hbgame->P_YELLOW];
	cols[C_DIM]        = pal[Hbgame->P_SILVER];
	cols[C_HEART]      = pal[Hbgame->P_RED];

	# Link's House (ALttP) warm sandstone + wood trim palette
	cols[C_WALLOUT]    = pal[Hbgame->P_GOLD];
	cols[C_WALLMID]    = pal[Hbgame->P_TAN];
	cols[C_WALLIN]     = pal[Hbgame->P_WOOD];
	cols[C_WALLDARK]   = pal[Hbgame->P_BROWN];
	cols[C_WINDOW]     = pal[Hbgame->P_SKY];

	cols[C_WOOD1]      = pal[Hbgame->P_WOOD];
	cols[C_WOOD2]      = pal[Hbgame->P_BROWN];
	cols[C_TILE1]      = pal[Hbgame->P_SILVER];
	cols[C_TILE2]      = pal[Hbgame->P_STEEL];
	cols[C_CONC1]      = pal[Hbgame->P_STEEL];
	cols[C_CONC2]      = pal[Hbgame->P_SLATE];

	cols[C_RUG1]       = pal[Hbgame->P_FOREST];
	cols[C_RUG2]       = pal[Hbgame->P_GOLD];
	cols[C_FURN1]      = pal[Hbgame->P_TAN];
	cols[C_FURN2]      = pal[Hbgame->P_BROWN];
	cols[C_BED]        = pal[Hbgame->P_CRIMSON];
	cols[C_PILLOW]     = pal[Hbgame->P_WHITE];
	cols[C_PORC]       = pal[Hbgame->P_WHITE];
	cols[C_METAL]      = pal[Hbgame->P_SILVER];
	cols[C_CAR]        = pal[Hbgame->P_BLUE];
	cols[C_FIRE1]      = pal[Hbgame->P_ORANGE];
	cols[C_FIRE2]      = pal[Hbgame->P_YELLOW];

	cols[C_HERO_CAP]   = pal[Hbgame->P_FOREST];
	cols[C_HERO_TUNIC] = pal[Hbgame->P_GREEN];
	cols[C_HERO_SKIN]  = pal[Hbgame->P_SKIN];
	cols[C_HERO_BOOT]  = pal[Hbgame->P_WOOD];
	cols[C_SWORD]      = pal[Hbgame->P_WHITE];

	cols[C_MAPVIS]     = pal[Hbgame->P_SKY];
	cols[C_MAPCUR]     = pal[Hbgame->P_YELLOW];
	cols[C_MAPUNV]     = pal[Hbgame->P_SLATE];
	cols[C_ON]         = pal[Hbgame->P_LIME];
	cols[C_OFF]        = pal[Hbgame->P_CRIMSON];
}

# Build all 16 rooms faithfully matching floorplan.png
buildhouse()
{
	rooms = array[NROOMS] of ref Room;

	rooms[R_FAMILY]   = mkroom(R_FAMILY,   "FAMILY ROOM", "Fam",   0, 0, FL_WOOD);
	rooms[R_MUD]      = mkroom(R_MUD,      "MUD ROOM",    "Mud",   0, 1, FL_TILE);
	rooms[R_GARAGE]   = mkroom(R_GARAGE,   "GARAGE",      "Gar",   0, 2, FL_CONCRETE);
	rooms[R_LAUNDRY]  = mkroom(R_LAUNDRY,  "LAUNDRY",     "Lnd",   1, 1, FL_TILE);
	rooms[R_OFFICE]   = mkroom(R_OFFICE,   "OFFICE",      "Off",   1, 2, FL_WOOD);
	rooms[R_KITCHEN]  = mkroom(R_KITCHEN,  "KITCHEN",     "Kit",   2, 1, FL_TILE);
	rooms[R_HALFBATH] = mkroom(R_HALFBATH, "HALF BATH",   "1/2",   2, 0, FL_TILE);
	rooms[R_LIVING]   = mkroom(R_LIVING,   "LIVING ROOM", "Liv",   2, 2, FL_WOOD);
	rooms[R_DINING]   = mkroom(R_DINING,   "DINING ROOM", "Din",   3, 1, FL_WOOD);
	rooms[R_HALL]     = mkroom(R_HALL,     "HALLWAY",     "Hal",   4, 2, FL_WOOD);
	rooms[R_NBED]     = mkroom(R_NBED,     "N BEDROOM",   "Nbd",   4, 1, FL_WOOD);
	rooms[R_HBATH]    = mkroom(R_HBATH,    "HALL BATH",   "Bth",   5, 1, FL_TILE);
	rooms[R_SWBED]    = mkroom(R_SWBED,    "SW BEDROOM",  "SWb",   4, 3, FL_WOOD);
	rooms[R_SEBED]    = mkroom(R_SEBED,    "SE BEDROOM",  "SEb",   5, 3, FL_WOOD);
	rooms[R_MASTER]   = mkroom(R_MASTER,   "MASTER BED",  "Mst",   6, 1, FL_WOOD);
	rooms[R_MBATH]    = mkroom(R_MBATH,    "MASTER BATH", "MBt",   6, 2, FL_TILE);

	# --- FAMILY ROOM (far NW, north of Mud Room) ---
	r := rooms[R_FAMILY];
	addwin(r, DIR_N, 4, 3); addwin(r, DIR_N, 11, 3);
	addwin(r, DIR_W, 4, 3);
	fillrect(r, 5, 3, 12, 7, T_RUG);
	fillrect(r, 6, 2, 11, 2, T_BOOKSHELF);
	fillrect(r, 5, 8, 10, 8, T_SOFA);
	settile(r, 13, 2, T_LAMP);
	r.doors = array[] of {
		Door(DIR_S, 10, 2, R_MUD, 10, 1),
	};
	r.devs = array[] of {
		ref Device("Fam Lamp", DEV_LAMP, "/n/house/family/lamp", 13, 2, 1),
	};

	# --- MUD ROOM (south of Family Room, north of Garage, west of Laundry & Office) ---
	r = rooms[R_MUD];
	addwin(r, DIR_W, 5, 2);
	settile(r, 2, 2, T_CRATE); settile(r, 3, 2, T_CRATE); settile(r, 2, 3, T_CRATE);
	settile(r, 5, 2, T_CRATE);
	settile(r, 7, 2, T_THERMO);
	settile(r, 15, 2, T_LAMP);
	r.doors = array[] of {
		Door(DIR_N, 10, 2, R_FAMILY, 10, 10),
		Door(DIR_S, 6, 2, R_GARAGE, 6, 1),
		Door(DIR_E, 3, 2, R_LAUNDRY, 1, 5),
		Door(DIR_E, 8, 2, R_OFFICE, 1, 2),
	};
	r.devs = array[] of {
		ref Device("Mud Light", DEV_LAMP, "/n/house/mud/lamp", 15, 2, 1),
		ref Device("Thermostat", DEV_THERMO, "/n/house/mud/thermo", 7, 2, 1),
	};

	# --- GARAGE (far SW, south of Mud Room) ---
	r = rooms[R_GARAGE];
	addwin(r, DIR_W, 4, 2);
	fillrect(r, 5, 4, 12, 7, T_CAR);
	settile(r, 2, 2, T_CRATE); settile(r, 3, 2, T_CRATE);
	fillrect(r, 14, 2, 16, 2, T_COUNTER);
	fillrect(r, 4, 11, 13, 11, T_GARAGEDOOR);
	settile(r, 15, 9, T_LAMP);
	r.doors = array[] of {
		Door(DIR_N, 6, 2, R_MUD, 6, 10),
	};
	r.devs = array[] of {
		ref Device("Garage Door", DEV_GARAGE, "/n/house/garage/door", 9, 10, 0),
		ref Device("Shop Light", DEV_LAMP, "/n/house/garage/lamp", 15, 9, 1),
	};

	# --- LAUNDRY ROOM (east of Mud Room) ---
	r = rooms[R_LAUNDRY];
	addwin(r, DIR_N, 7, 3);
	settile(r, 14, 3, T_WASHER); settile(r, 15, 3, T_WASHER);
	settile(r, 14, 6, T_WASHER); settile(r, 15, 6, T_WASHER);
	fillrect(r, 5, 2, 10, 2, T_COUNTER);
	settile(r, 11, 2, T_LAMP);
	r.doors = array[] of {
		Door(DIR_W, 5, 2, R_MUD, 16, 3),
	};
	r.devs = array[] of {
		ref Device("Washer", DEV_APPL, "/n/house/laundry/washer", 14, 3, 0),
		ref Device("Dryer", DEV_APPL, "/n/house/laundry/dryer", 14, 6, 0),
		ref Device("Lndry Light", DEV_LAMP, "/n/house/laundry/lamp", 11, 2, 1),
	};

	# --- OFFICE (east of Garage, south-east of Mud Room, west of Living Room) ---
	r = rooms[R_OFFICE];
	addwin(r, DIR_S, 6, 5);
	fillrect(r, 3, 2, 7, 2, T_BOOKSHELF);
	fillrect(r, 4, 5, 7, 6, T_DESK);
	fillrect(r, 9, 4, 14, 8, T_RUG);
	settile(r, 16, 7, T_FIREPLACE); settile(r, 16, 8, T_FIREPLACE);
	settile(r, 3, 5, T_LAMP);
	r.doors = array[] of {
		Door(DIR_W, 2, 2, R_MUD, 16, 8),
		Door(DIR_N, 12, 2, R_KITCHEN, 3, 10),
		Door(DIR_E, 3, 2, R_LIVING, 1, 3),
	};
	r.devs = array[] of {
		ref Device("Inferno PC", DEV_TERM, "/n/house/office/term", 5, 5, 1),
		ref Device("Desk Lamp", DEV_LAMP, "/n/house/office/lamp", 3, 5, 1),
	};

	# --- KITCHEN (north-center, east of Laundry/Office, west of Dining) ---
	r = rooms[R_KITCHEN];
	addwin(r, DIR_N, 6, 4);
	fillrect(r, 2, 1, 14, 1, T_COUNTER);
	settile(r, 7, 1, T_SINK); settile(r, 8, 1, T_SINK);
	settile(r, 12, 1, T_STOVE); settile(r, 13, 1, T_STOVE);
	fillrect(r, 6, 5, 11, 6, T_TABLE);
	fillrect(r, 8, 10, 14, 10, T_COUNTER);
	settile(r, 15, 2, T_LAMP);
	r.doors = array[] of {
		Door(DIR_S, 3, 2, R_OFFICE, 12, 1),
		Door(DIR_S, 6, 2, R_HALFBATH, 8, 1),
		Door(DIR_E, 4, 3, R_DINING, 1, 5),
	};
	r.devs = array[] of {
		ref Device("Stove", DEV_STOVE, "/n/house/kitchen/stove", 12, 2, 0),
		ref Device("Kitchen Lt", DEV_LAMP, "/n/house/kitchen/lamp", 15, 2, 1),
	};

	# --- HALF BATH (tucked under Kitchen / beside Stairs) ---
	r = rooms[R_HALFBATH];
	settile(r, 4, 2, T_SINK);
	settile(r, 12, 2, T_TOILET);
	settile(r, 14, 2, T_LAMP);
	r.doors = array[] of {
		Door(DIR_N, 8, 2, R_KITCHEN, 6, 10),
	};
	r.devs = array[] of {
		ref Device("Bath Light", DEV_LAMP, "/n/house/halfbath/lamp", 14, 2, 0),
	};

	# --- LIVING ROOM (large center-south room with Fireplace & Stairs!) ---
	r = rooms[R_LIVING];
	addwin(r, DIR_S, 4, 4); addwin(r, DIR_S, 10, 3);
	fillrect(r, 5, 1, 10, 2, T_STAIRS);
	settile(r, 1, 6, T_FIREPLACE); settile(r, 1, 7, T_FIREPLACE);
	fillrect(r, 5, 4, 12, 8, T_RUG);
	fillrect(r, 6, 9, 11, 9, T_SOFA);
	fillrect(r, 7, 6, 10, 6, T_TABLE);
	settile(r, 13, 4, T_LAMP);
	r.doors = array[] of {
		Door(DIR_W, 3, 2, R_OFFICE, 16, 3),
		Door(DIR_N, 12, 3, R_DINING, 8, 10),
		Door(DIR_E, 5, 2, R_HALL, 1, 5),
	};
	r.devs = array[] of {
		ref Device("Fireplace", DEV_FIRE, "/n/house/living/fire", 2, 6, 1),
		ref Device("Floor Lamp", DEV_LAMP, "/n/house/living/lamp", 13, 4, 1),
	};

	# --- DINING ROOM (east of Kitchen, north of Living Room, west of Hallway) ---
	r = rooms[R_DINING];
	addwin(r, DIR_N, 6, 5);
	fillrect(r, 5, 3, 12, 7, T_RUG);
	fillrect(r, 7, 4, 10, 6, T_TABLE);
	settile(r, 7, 3, T_STOOL); settile(r, 10, 3, T_STOOL);
	settile(r, 7, 7, T_STOOL); settile(r, 10, 7, T_STOOL);
	settile(r, 14, 2, T_LAMP);
	r.doors = array[] of {
		Door(DIR_W, 4, 3, R_KITCHEN, 16, 5),
		Door(DIR_S, 8, 3, R_LIVING, 12, 1),
		Door(DIR_E, 7, 2, R_HALL, 1, 3),
	};
	r.devs = array[] of {
		ref Device("Chandelier", DEV_LAMP, "/n/house/dining/lamp", 14, 2, 1),
	};

	# --- HALLWAY (connects Dining/Living to all 4 Bedrooms & Hall Bath!) ---
	r = rooms[R_HALL];
	fillrect(r, 2, 4, 15, 7, T_RUG);
	settile(r, 7, 2, T_THERMO);
	settile(r, 16, 5, T_LAMP);
	r.doors = array[] of {
		Door(DIR_W, 3, 2, R_DINING, 16, 7),
		Door(DIR_W, 5, 2, R_LIVING, 16, 5),
		Door(DIR_N, 3, 2, R_NBED, 8, 10),
		Door(DIR_N, 9, 2, R_HBATH, 8, 10),
		Door(DIR_N, 14, 2, R_MASTER, 3, 10),
		Door(DIR_S, 4, 2, R_SWBED, 8, 1),
		Door(DIR_S, 12, 2, R_SEBED, 8, 1),
	};
	r.devs = array[] of {
		ref Device("Hall Light", DEV_LAMP, "/n/house/hall/lamp", 16, 5, 1),
		ref Device("Main Thermo", DEV_THERMO, "/n/house/hall/thermo", 7, 2, 1),
	};

	# --- NORTH BEDROOM (east of Dining Room, north of Hallway) ---
	r = rooms[R_NBED];
	addwin(r, DIR_N, 6, 4);
	fillrect(r, 3, 2, 5, 4, T_BED);
	fillrect(r, 8, 4, 14, 8, T_RUG);
	fillrect(r, 12, 2, 15, 2, T_BOOKSHELF);
	settile(r, 6, 2, T_LAMP);
	r.doors = array[] of {
		Door(DIR_S, 8, 2, R_HALL, 3, 1),
	};
	r.devs = array[] of {
		ref Device("N Bed Lamp", DEV_LAMP, "/n/house/nbed/lamp", 6, 2, 0),
	};

	# --- HALL BATH (between N Bedroom and Master Bedroom) ---
	r = rooms[R_HBATH];
	addwin(r, DIR_N, 8, 2);
	fillrect(r, 2, 2, 4, 5, T_TUB);
	settile(r, 12, 2, T_TOILET);
	fillrect(r, 14, 4, 15, 6, T_SINK);
	settile(r, 14, 2, T_LAMP);
	r.doors = array[] of {
		Door(DIR_S, 8, 2, R_HALL, 9, 1),
	};
	r.devs = array[] of {
		ref Device("Bath Fan/Lt", DEV_LAMP, "/n/house/hbath/lamp", 14, 2, 0),
	};

	# --- SW BEDROOM (south of Hallway, east of Living Room) ---
	r = rooms[R_SWBED];
	addwin(r, DIR_S, 6, 5);
	fillrect(r, 12, 5, 14, 7, T_BED);
	fillrect(r, 4, 4, 10, 8, T_RUG);
	fillrect(r, 2, 2, 5, 2, T_DESK);
	settile(r, 11, 5, T_LAMP);
	r.doors = array[] of {
		Door(DIR_N, 8, 2, R_HALL, 4, 10),
	};
	r.devs = array[] of {
		ref Device("SW Bed Lamp", DEV_LAMP, "/n/house/swbed/lamp", 11, 5, 0),
	};

	# --- SE BEDROOM (far SE, south of Master Bath) ---
	r = rooms[R_SEBED];
	addwin(r, DIR_S, 6, 5);
	addwin(r, DIR_E, 4, 3);
	fillrect(r, 12, 5, 14, 7, T_BED);
	fillrect(r, 4, 4, 10, 8, T_RUG);
	fillrect(r, 2, 8, 4, 9, T_CRATE);
	settile(r, 11, 5, T_LAMP);
	r.doors = array[] of {
		Door(DIR_N, 8, 2, R_HALL, 12, 10),
	};
	r.devs = array[] of {
		ref Device("SE Bed Lamp", DEV_LAMP, "/n/house/sebed/lamp", 11, 5, 0),
	};

	# --- MASTER BEDROOM (far NE, connects to Hallway & Master Bath) ---
	r = rooms[R_MASTER];
	addwin(r, DIR_N, 5, 4); addwin(r, DIR_N, 11, 3);
	addwin(r, DIR_E, 4, 3);
	fillrect(r, 11, 3, 14, 5, T_BED);
	fillrect(r, 4, 4, 9, 8, T_RUG);
	fillrect(r, 2, 2, 5, 2, T_BOOKSHELF);
	settile(r, 10, 3, T_LAMP);
	settile(r, 15, 3, T_LAMP);
	r.doors = array[] of {
		Door(DIR_S, 3, 2, R_HALL, 14, 1),
		Door(DIR_S, 10, 2, R_MBATH, 8, 1),
	};
	r.devs = array[] of {
		ref Device("Left Lamp", DEV_LAMP, "/n/house/master/lamp1", 10, 3, 1),
		ref Device("Right Lamp", DEV_LAMP, "/n/house/master/lamp2", 15, 3, 0),
	};

	# --- MASTER BATH (south of Master Bedroom) ---
	r = rooms[R_MBATH];
	addwin(r, DIR_E, 5, 2);
	fillrect(r, 2, 3, 5, 6, T_TUB);
	settile(r, 14, 2, T_TOILET);
	fillrect(r, 9, 8, 13, 9, T_SINK);
	settile(r, 15, 8, T_LAMP);
	r.doors = array[] of {
		Door(DIR_N, 8, 2, R_MASTER, 10, 10),
	};
	r.devs = array[] of {
		ref Device("Vanity Lt", DEV_LAMP, "/n/house/mbath/lamp", 15, 8, 1),
	};

	# Carve all doorways into each room's perimeter wall
	(hasauto, nil) := sys->stat("/n/house");
	for(i := 0; i < NROOMS; i++){
		rm := rooms[i];
		for(j := 0; j < len rm.doors; j++){
			d := rm.doors[j];
			for(k := 0; k < d.width; k++){
				case d.side {
				DIR_N => rm.tiles[0][d.pos + k] = T_DOOR;
				DIR_S => rm.tiles[ROWS-1][d.pos + k] = T_DOOR;
				DIR_W => rm.tiles[d.pos + k][0] = T_DOOR;
				DIR_E => rm.tiles[d.pos + k][COLS-1] = T_DOOR;
				}
			}
		}
		# Attempt initial sync from mounted automation ctl files if any
		if(hasauto >= 0){
			for(j = 0; j < len rm.devs; j++)
				readdevstate(rm.devs[j]);
		}
	}
}

mkroom(id: int, name, short: string, mx, my, fl: int): ref Room
{
	t := array[ROWS] of array of int;
	for(y := 0; y < ROWS; y++){
		t[y] = array[COLS] of int;
		for(x := 0; x < COLS; x++){
			if(x == 0 || x == COLS-1 || y == 0 || y == ROWS-1)
				t[y][x] = T_WALL;
			else
				t[y][x] = T_FLOOR;
		}
	}
	return ref Room(id, name, short, mx, my, fl, 0, t, nil, nil);
}

settile(r: ref Room, x, y, t: int)
{
	if(x >= 0 && x < COLS && y >= 0 && y < ROWS)
		r.tiles[y][x] = t;
}

fillrect(r: ref Room, x0, y0, x1, y1, t: int)
{
	for(y := y0; y <= y1; y++)
		for(x := x0; x <= x1; x++)
			settile(r, x, y, t);
}

addwin(r: ref Room, side, pos, w: int)
{
	for(k := 0; k < w; k++){
		case side {
		DIR_N => settile(r, pos+k, 0, T_WINDOW);
		DIR_S => settile(r, pos+k, ROWS-1, T_WINDOW);
		DIR_W => settile(r, 0, pos+k, T_WINDOW);
		DIR_E => settile(r, COLS-1, pos+k, T_WINDOW);
		}
	}
}

# --- Home Automation Device Hooks (9P-ready) ---

readdevstate(dev: ref Device)
{
	if(dev == nil || dev.path == nil)
		return;
	fd := sys->open(dev.path, Sys->OREAD);
	if(fd == nil)
		return;
	b := array[32] of byte;
	n := sys->read(fd, b, len b);
	if(n > 0){
		s := string b[0:n];
		if((len s >= 2 && s[0:2] == "on") || (len s >= 1 && s[0:1] == "1"))
			dev.state = 1;
		else if((len s >= 3 && s[0:3] == "off") || (len s >= 1 && s[0:1] == "0"))
			dev.state = 0;
	}
}

writedevstate(dev: ref Device)
{
	if(dev == nil || dev.path == nil)
		return;
	fd := sys->open(dev.path, Sys->OWRITE);
	if(fd == nil)
		return;
	if(dev.state)
		sys->fprint(fd, "on\n");
	else
		sys->fprint(fd, "off\n");
}

findneardevice(): ref Device
{
	rm := rooms[curroom];
	if(rm.devs == nil)
		return nil;
	htx := (px + TILE/2) / TILE;
	hty := (py + TILE/2) / TILE;
	best: ref Device;
	bestd := 999;
	for(i := 0; i < len rm.devs; i++){
		d := rm.devs[i];
		dx := d.tx - htx; if(dx < 0) dx = -dx;
		dy := d.ty - hty; if(dy < 0) dy = -dy;
		dist := dx + dy;
		if(dist <= 2 && dist < bestd){
			bestd = dist;
			best = d;
		}
	}
	return best;
}

countactivedevs(): (int, int)
{
	on := 0; tot := 0;
	for(i := 0; i < NROOMS; i++){
		rm := rooms[i];
		for(j := 0; j < len rm.devs; j++){
			tot++;
			if(rm.devs[j].state)
				on++;
		}
	}
	return (on, tot);
}

interact()
{
	d := findneardevice();
	if(d == nil){
		statusmsg = "Nothing here";
		drawhud();
		img.flush(Draw->Flushnow);
		return;
	}
	d.state = !d.state;
	writedevstate(d);
	if(d.kind == DEV_GARAGE){
		if(d.state) statusmsg = d.name + ": OPEN";
		else statusmsg = d.name + ": SHUT";
	} else {
		if(d.state) statusmsg = d.name + ": ON";
		else statusmsg = d.name + ": OFF";
	}
	# Redraw affected device tile(s) + hero + HUD
	drawtile(rooms[curroom], d.tx, d.ty);
	if(d.kind == DEV_FIRE)
		drawtile(rooms[curroom], d.tx-1, d.ty);
	if(d.kind == DEV_FIRE)
		drawtile(rooms[curroom], d.tx-1, d.ty+1);
	if(d.kind == DEV_STOVE){
		drawtile(rooms[curroom], d.tx, d.ty-1);
		drawtile(rooms[curroom], d.tx+1, d.ty-1);
	}
	if(d.kind == DEV_GARAGE){
		for(gx := 4; gx <= 13; gx++)
			drawtile(rooms[curroom], gx, ROWS-1);
	}
	drawhero();
	drawhud();
	img.flush(Draw->Flushnow);
}

dosword()
{
	swinging = 1;
	drawhero();
	drawsword();
	img.flush(Draw->Flushnow);
	sys->sleep(90);
	swinging = 0;
	redrawregion(px - TILE, py - TILE, px + 2*TILE, py + 2*TILE);
	drawhero();
	img.flush(Draw->Flushnow);
}

# --- Movement & Room Transitions ---

iswalkable(t: int): int
{
	return t == T_FLOOR || t == T_RUG || t == T_DOOR || t == T_STAIRS;
}

trywalk(dir, dx, dy: int)
{
	facing = dir;
	walkframe = !walkframe;
	nx := px + dx;
	ny := py + dy;

	# Check doorway transition at perimeter
	rm := rooms[curroom];
	for(i := 0; i < len rm.doors; i++){
		d := rm.doors[i];
		if(d.side == DIR_N && dir == DIR_N && ny < TILE){
			cx := (nx + TILE/2) / TILE;
			if(cx >= d.pos && cx < d.pos + d.width){
				enterroom(d.dest, d.dtx, d.dty);
				return;
			}
		}
		if(d.side == DIR_S && dir == DIR_S && ny + TILE > (ROWS-1)*TILE){
			cx := (nx + TILE/2) / TILE;
			if(cx >= d.pos && cx < d.pos + d.width){
				enterroom(d.dest, d.dtx, d.dty);
				return;
			}
		}
		if(d.side == DIR_W && dir == DIR_W && nx < TILE){
			cy := (ny + TILE/2) / TILE;
			if(cy >= d.pos && cy < d.pos + d.width){
				enterroom(d.dest, d.dtx, d.dty);
				return;
			}
		}
		if(d.side == DIR_E && dir == DIR_E && nx + TILE > (COLS-1)*TILE){
			cy := (ny + TILE/2) / TILE;
			if(cy >= d.pos && cy < d.pos + d.width){
				enterroom(d.dest, d.dtx, d.dty);
				return;
			}
		}
	}

	# Bounding-box collision with slight 2px forgiveness for smooth doorway entry
	x0 := (nx + 2) / TILE;
	y0 := (ny + 2) / TILE;
	x1 := (nx + TILE - 3) / TILE;
	y1 := (ny + TILE - 3) / TILE;
	if(x0 < 0 || x1 >= COLS || y0 < 0 || y1 >= ROWS)
		return;
	if(!iswalkable(rm.tiles[y0][x0]) || !iswalkable(rm.tiles[y0][x1]) ||
	   !iswalkable(rm.tiles[y1][x0]) || !iswalkable(rm.tiles[y1][x1])){
		# Still turn hero in place
		redrawregion(px, py, px + TILE, py + TILE);
		drawhero();
		img.flush(Draw->Flushnow);
		return;
	}

	ox := px;
	oy := py;
	px = nx;
	py = ny;

	# Incremental redraw: erase old hero tiles, draw hero at new pos
	redrawregion(ox, oy, ox + TILE, oy + TILE);
	drawhero();

	nd := findneardevice();
	if(nd != nearDev){
		nearDev = nd;
		if(nearDev != nil){
			st := "OFF";
			if(nearDev.kind == DEV_GARAGE){
				if(nearDev.state) st = "OPEN"; else st = "SHUT";
			} else if(nearDev.state)
				st = "ON";
			statusmsg = nearDev.name + ":" + st + " [A]";
		} else {
			statusmsg = "A:Use B:Swd St:Map";
		}
		drawhud();
	}
	img.flush(Draw->Flushnow);
}

enterroom(dest, dtx, dty: int)
{
	curroom = dest;
	rooms[curroom].visited = 1;
	px = dtx * TILE;
	py = dty * TILE;
	nearDev = findneardevice();
	if(nearDev != nil)
		statusmsg = nearDev.name + " [A]";
	else
		statusmsg = "A:Use B:Swd St:Map";
	drawall();
}

# --- Rendering ---

drawall()
{
	img.draw(img.r, cols[C_HUD], nil, (0, 0));
	drawhud();
	rm := rooms[curroom];
	for(y := 0; y < ROWS; y++)
		for(x := 0; x < COLS; x++)
			drawtile(rm, x, y);
	drawhero();
	img.flush(Draw->Flushnow);
}

redrawregion(x0, y0, x1, y1: int)
{
	rm := rooms[curroom];
	tx0 := x0 / TILE;
	ty0 := y0 / TILE;
	tx1 := (x1 - 1) / TILE;
	ty1 := (y1 - 1) / TILE;
	if(tx0 < 0) tx0 = 0;
	if(ty0 < 0) ty0 = 0;
	if(tx1 >= COLS) tx1 = COLS - 1;
	if(ty1 >= ROWS) ty1 = ROWS - 1;
	for(y := ty0; y <= ty1; y++)
		for(x := tx0; x <= tx1; x++)
			drawtile(rm, x, y);
}

drawhud()
{
	img.draw(Rect((0, 0), (220, HUDH)), cols[C_HUD], nil, (0, 0));
	img.draw(Rect((0, HUDH-1), (220, HUDH)), cols[C_HUDLINE], nil, (0, 0));

	# Left: House floorplan minimap (7x4 cells, 9x5 px each)
	img.draw(Rect((2, 2), (69, 25)), cols[C_WALLDARK], nil, (0, 0));
	for(i := 0; i < NROOMS; i++){
		rm := rooms[i];
		rx := 4 + rm.mx * 9;
		ry := 4 + rm.my * 5;
		ci := C_MAPUNV;
		if(i == curroom)
			ci = C_MAPCUR;
		else if(rm.visited)
			ci = C_MAPVIS;
		img.draw(Rect((rx, ry), (rx + 8, ry + 4)), cols[ci], nil, (0, 0));
	}

	# Center: Room name & device/control status
	img.text((73, 1), cols[C_HI], (0, 0), font, rooms[curroom].name);
	img.text((73, 14), cols[C_TEXT], (0, 0), font, statusmsg);

	# Top-right: 3 Zelda pixel hearts + active device badge
	for(h := 0; h < 3; h++){
		hx := 184 + h * 11;
		hy := 3;
		img.draw(Rect((hx+1, hy), (hx+4, hy+2)), cols[C_HEART], nil, (0, 0));
		img.draw(Rect((hx+5, hy), (hx+8, hy+2)), cols[C_HEART], nil, (0, 0));
		img.draw(Rect((hx, hy+2), (hx+9, hy+5)), cols[C_HEART], nil, (0, 0));
		img.draw(Rect((hx+1, hy+5), (hx+8, hy+7)), cols[C_HEART], nil, (0, 0));
		img.draw(Rect((hx+3, hy+7), (hx+6, hy+9)), cols[C_HEART], nil, (0, 0));
	}
}

devstateat(rm: ref Room, kind: int): int
{
	for(i := 0; i < len rm.devs; i++)
		if(rm.devs[i].kind == kind && rm.devs[i].state)
			return 1;
	return 0;
}

devstatexy(rm: ref Room, tx, ty: int): int
{
	for(i := 0; i < len rm.devs; i++)
		if(rm.devs[i].tx == tx && rm.devs[i].ty == ty)
			return rm.devs[i].state;
	return 0;
}

drawfloor(rm: ref Room, x, y, px0, py0: int)
{
	r := Rect((px0, py0), (px0+TILE, py0+TILE));
	case rm.floor {
	FL_WOOD =>
		img.draw(r, cols[C_WOOD1], nil, (0, 0));
		img.draw(Rect((px0, py0+5), (px0+TILE, py0+6)), cols[C_WOOD2], nil, (0, 0));
		img.draw(Rect((px0, py0+11), (px0+TILE, py0+12)), cols[C_WOOD2], nil, (0, 0));
		if((x + y) % 2 == 0)
			img.draw(Rect((px0+5, py0), (px0+6, py0+6)), cols[C_WOOD2], nil, (0, 0));
		else
			img.draw(Rect((px0+8, py0+6), (px0+9, py0+12)), cols[C_WOOD2], nil, (0, 0));
	FL_TILE =>
		if((x + y) % 2 == 0)
			img.draw(r, cols[C_TILE1], nil, (0, 0));
		else
			img.draw(r, cols[C_TILE2], nil, (0, 0));
	FL_CONCRETE =>
		img.draw(r, cols[C_CONC1], nil, (0, 0));
		if((x % 3) == 0)
			img.draw(Rect((px0, py0), (px0+1, py0+TILE)), cols[C_CONC2], nil, (0, 0));
		if((y % 3) == 0)
			img.draw(Rect((px0, py0), (px0+TILE, py0+1)), cols[C_CONC2], nil, (0, 0));
	* =>
		img.draw(r, cols[C_WOOD1], nil, (0, 0));
	}
}

drawtile(rm: ref Room, x, y: int)
{
	t := rm.tiles[y][x];
	px0 := OX + x * TILE;
	py0 := OY + y * TILE;
	r := Rect((px0, py0), (px0+TILE, py0+TILE));

	if(t == T_WALL){
		img.draw(r, cols[C_WALLOUT], nil, (0, 0));
		img.draw(Rect((px0+1, py0+1), (px0+TILE-1, py0+TILE-1)), cols[C_WALLMID], nil, (0, 0));
		img.draw(Rect((px0+3, py0+3), (px0+TILE-3, py0+TILE-3)), cols[C_WALLIN], nil, (0, 0));
		img.draw(Rect((px0, py0+TILE-1), (px0+TILE, py0+TILE)), cols[C_WALLDARK], nil, (0, 0));
		return;
	}
	if(t == T_WINDOW){
		img.draw(r, cols[C_WALLOUT], nil, (0, 0));
		img.draw(Rect((px0+1, py0+3), (px0+TILE-1, py0+TILE-3)), cols[C_WINDOW], nil, (0, 0));
		img.draw(Rect((px0+5, py0+3), (px0+7, py0+TILE-3)), cols[C_WALLDARK], nil, (0, 0));
		return;
	}
	if(t == T_DOOR){
		img.draw(r, cols[C_WALLDARK], nil, (0, 0));
		img.draw(Rect((px0+1, py0+1), (px0+TILE-1, py0+TILE-1)), cols[C_WALLOUT], nil, (0, 0));
		img.draw(Rect((px0+2, py0+2), (px0+TILE-2, py0+TILE-2)), cols[C_WOOD2], nil, (0, 0));
		return;
	}
	if(t == T_GARAGEDOOR){
		open := devstateat(rm, DEV_GARAGE);
		if(open){
			img.draw(r, cols[C_CONC2], nil, (0, 0));
			img.draw(Rect((px0, py0+9), (px0+TILE, py0+11)), cols[C_HI], nil, (0, 0));
		} else {
			img.draw(r, cols[C_METAL], nil, (0, 0));
			img.draw(Rect((px0+1, py0+2), (px0+TILE-1, py0+5)), cols[C_PORC], nil, (0, 0));
			img.draw(Rect((px0+1, py0+7), (px0+TILE-1, py0+10)), cols[C_PORC], nil, (0, 0));
		}
		return;
	}

	drawfloor(rm, x, y, px0, py0);

	case t {
	T_RUG =>
		img.draw(r, cols[C_RUG1], nil, (0, 0));
		if(rm.tiles[y-1][x] != T_RUG)
			img.draw(Rect((px0, py0), (px0+TILE, py0+2)), cols[C_RUG2], nil, (0, 0));
		if(rm.tiles[y+1][x] != T_RUG)
			img.draw(Rect((px0, py0+TILE-2), (px0+TILE, py0+TILE)), cols[C_RUG2], nil, (0, 0));
		if(rm.tiles[y][x-1] != T_RUG)
			img.draw(Rect((px0, py0), (px0+2, py0+TILE)), cols[C_RUG2], nil, (0, 0));
		if(rm.tiles[y][x+1] != T_RUG)
			img.draw(Rect((px0+TILE-2, py0), (px0+TILE, py0+TILE)), cols[C_RUG2], nil, (0, 0));
		img.draw(Rect((px0+5, py0+5), (px0+7, py0+7)), cols[C_RUG2], nil, (0, 0));
	T_TABLE =>
		img.draw(Rect((px0, py0+1), (px0+TILE, py0+TILE-1)), cols[C_FURN2], nil, (0, 0));
		img.draw(Rect((px0+1, py0+2), (px0+TILE-1, py0+TILE-2)), cols[C_FURN1], nil, (0, 0));
	T_STOOL =>
		img.draw(Rect((px0+2, py0+2), (px0+TILE-2, py0+TILE-2)), cols[C_FURN2], nil, (0, 0));
		img.draw(Rect((px0+3, py0+3), (px0+TILE-3, py0+TILE-3)), cols[C_FURN1], nil, (0, 0));
	T_BED =>
		img.draw(r, cols[C_FURN2], nil, (0, 0));
		img.draw(Rect((px0+1, py0+1), (px0+TILE-1, py0+TILE-1)), cols[C_BED], nil, (0, 0));
		if(rm.tiles[y-1][x] != T_BED)
			img.draw(Rect((px0+2, py0+2), (px0+TILE-2, py0+6)), cols[C_PILLOW], nil, (0, 0));
	T_CRATE =>
		img.draw(Rect((px0+1, py0+1), (px0+TILE-1, py0+TILE-1)), cols[C_FURN2], nil, (0, 0));
		img.draw(Rect((px0+2, py0+2), (px0+TILE-2, py0+TILE-2)), cols[C_FURN1], nil, (0, 0));
		img.draw(Rect((px0+2, py0+5), (px0+TILE-2, py0+7)), cols[C_FURN2], nil, (0, 0));
	T_COUNTER =>
		img.draw(r, cols[C_FURN2], nil, (0, 0));
		img.draw(Rect((px0+1, py0+1), (px0+TILE-1, py0+TILE-2)), cols[C_PORC], nil, (0, 0));
	T_STOVE =>
		img.draw(r, cols[C_METAL], nil, (0, 0));
		bc := C_WALLDARK;
		if(devstateat(rm, DEV_STOVE))
			bc = C_FIRE1;
		img.draw(Rect((px0+2, py0+2), (px0+5, py0+5)), cols[bc], nil, (0, 0));
		img.draw(Rect((px0+7, py0+2), (px0+10, py0+5)), cols[bc], nil, (0, 0));
		img.draw(Rect((px0+2, py0+7), (px0+5, py0+10)), cols[bc], nil, (0, 0));
		img.draw(Rect((px0+7, py0+7), (px0+10, py0+10)), cols[bc], nil, (0, 0));
	T_SINK =>
		img.draw(r, cols[C_PORC], nil, (0, 0));
		img.draw(Rect((px0+2, py0+2), (px0+TILE-2, py0+TILE-2)), cols[C_WINDOW], nil, (0, 0));
	T_TUB =>
		img.draw(r, cols[C_PORC], nil, (0, 0));
		img.draw(Rect((px0+2, py0+2), (px0+TILE-2, py0+TILE-2)), cols[C_TILE1], nil, (0, 0));
	T_TOILET =>
		img.draw(Rect((px0+2, py0+1), (px0+TILE-2, py0+5)), cols[C_PORC], nil, (0, 0));
		img.draw(Rect((px0+3, py0+5), (px0+TILE-3, py0+TILE-1)), cols[C_PORC], nil, (0, 0));
	T_SOFA =>
		img.draw(Rect((px0, py0+1), (px0+TILE, py0+TILE-1)), cols[C_BED], nil, (0, 0));
		img.draw(Rect((px0+1, py0+2), (px0+TILE-1, py0+6)), cols[C_FURN1], nil, (0, 0));
	T_BOOKSHELF =>
		img.draw(r, cols[C_FURN2], nil, (0, 0));
		img.draw(Rect((px0+1, py0+2), (px0+4, py0+5)), cols[C_HEART], nil, (0, 0));
		img.draw(Rect((px0+5, py0+2), (px0+8, py0+5)), cols[C_CAR], nil, (0, 0));
		img.draw(Rect((px0+8, py0+2), (px0+11, py0+5)), cols[C_RUG2], nil, (0, 0));
		img.draw(Rect((px0+1, py0+7), (px0+5, py0+10)), cols[C_HERO_CAP], nil, (0, 0));
		img.draw(Rect((px0+6, py0+7), (px0+11, py0+10)), cols[C_FURN1], nil, (0, 0));
	T_DESK =>
		img.draw(r, cols[C_FURN2], nil, (0, 0));
		img.draw(Rect((px0+1, py0+1), (px0+TILE-1, py0+TILE-1)), cols[C_FURN1], nil, (0, 0));
		if(x == 5 && y == 5){
			mc := C_WALLDARK;
			if(devstateat(rm, DEV_TERM))
				mc = C_ON;
			img.draw(Rect((px0+2, py0+2), (px0+TILE-2, py0+8)), cols[mc], nil, (0, 0));
		}
	T_CAR =>
		img.draw(r, cols[C_CAR], nil, (0, 0));
		if(x == 6 || x == 11)
			img.draw(Rect((px0+2, py0+2), (px0+TILE-2, py0+TILE-2)), cols[C_WINDOW], nil, (0, 0));
	T_STAIRS =>
		img.draw(r, cols[C_FURN2], nil, (0, 0));
		for(sy := 1; sy < TILE; sy += 3)
			img.draw(Rect((px0+1, py0+sy), (px0+TILE-1, py0+sy+2)), cols[C_WALLOUT], nil, (0, 0));
	T_FIREPLACE =>
		img.draw(r, cols[C_CONC2], nil, (0, 0));
		img.draw(Rect((px0+2, py0+2), (px0+TILE-2, py0+TILE-2)), cols[C_WALLDARK], nil, (0, 0));
		if(devstateat(rm, DEV_FIRE)){
			img.draw(Rect((px0+3, py0+3), (px0+TILE-3, py0+TILE-3)), cols[C_FIRE1], nil, (0, 0));
			img.draw(Rect((px0+4, py0+4), (px0+TILE-4, py0+TILE-4)), cols[C_FIRE2], nil, (0, 0));
		}
	T_WASHER =>
		img.draw(Rect((px0+1, py0+1), (px0+TILE-1, py0+TILE-1)), cols[C_PORC], nil, (0, 0));
		wc := C_METAL;
		if(devstatexy(rm, x, y))
			wc = C_WINDOW;
		img.draw(Rect((px0+3, py0+3), (px0+TILE-3, py0+TILE-3)), cols[wc], nil, (0, 0));
	T_LAMP =>
		img.draw(Rect((px0+4, py0+7), (px0+8, py0+11)), cols[C_FURN2], nil, (0, 0));
		lc := C_OFF;
		if(devstatexy(rm, x, y))
			lc = C_FIRE2;
		img.draw(Rect((px0+2, py0+2), (px0+10, py0+7)), cols[lc], nil, (0, 0));
	T_THERMO =>
		img.draw(Rect((px0+2, py0+2), (px0+10, py0+10)), cols[C_PORC], nil, (0, 0));
		tc := C_OFF;
		if(devstatexy(rm, x, y))
			tc = C_ON;
		img.draw(Rect((px0+4, py0+4), (px0+8, py0+8)), cols[tc], nil, (0, 0));
	}
}

drawhero()
{
	hx := OX + px;
	hy := OY + py;

	# Boots (alternating step animation)
	lb := 0; rb := 0;
	if(walkframe) lb = 1; else rb = 1;
	img.draw(Rect((hx+2, hy+9+lb), (hx+5, hy+11+lb)), cols[C_HERO_BOOT], nil, (0, 0));
	img.draw(Rect((hx+7, hy+9+rb), (hx+10, hy+11+rb)), cols[C_HERO_BOOT], nil, (0, 0));

	# Green tunic + belt
	img.draw(Rect((hx+2, hy+5), (hx+10, hy+10)), cols[C_HERO_TUNIC], nil, (0, 0));
	img.draw(Rect((hx+2, hy+8), (hx+10, hy+9)), cols[C_HERO_BOOT], nil, (0, 0));

	# Head & Link pointed cap
	img.draw(Rect((hx+3, hy+2), (hx+9, hy+6)), cols[C_HERO_SKIN], nil, (0, 0));
	img.draw(Rect((hx+2, hy), (hx+10, hy+3)), cols[C_HERO_CAP], nil, (0, 0));
	if(facing == DIR_W)
		img.draw(Rect((hx+9, hy+1), (hx+12, hy+4)), cols[C_HERO_CAP], nil, (0, 0));
	else if(facing == DIR_E)
		img.draw(Rect((hx, hy+1), (hx+3, hy+4)), cols[C_HERO_CAP], nil, (0, 0));
	else if(facing == DIR_N)
		img.draw(Rect((hx+3, hy+2), (hx+9, hy+6)), cols[C_HERO_CAP], nil, (0, 0));

	# Eyes when facing south/east/west
	if(facing == DIR_S){
		img.draw(Rect((hx+4, hy+4), (hx+5, hy+5)), cols[C_WALLDARK], nil, (0, 0));
		img.draw(Rect((hx+7, hy+4), (hx+8, hy+5)), cols[C_WALLDARK], nil, (0, 0));
	} else if(facing == DIR_E){
		img.draw(Rect((hx+7, hy+4), (hx+8, hy+5)), cols[C_WALLDARK], nil, (0, 0));
	} else if(facing == DIR_W){
		img.draw(Rect((hx+4, hy+4), (hx+5, hy+5)), cols[C_WALLDARK], nil, (0, 0));
	}
}

drawsword()
{
	hx := OX + px;
	hy := OY + py;
	case facing {
	DIR_N =>
		img.draw(Rect((hx+5, hy-9), (hx+7, hy)), cols[C_SWORD], nil, (0, 0));
		img.draw(Rect((hx+3, hy-2), (hx+9, hy)), cols[C_HI], nil, (0, 0));
	DIR_S =>
		img.draw(Rect((hx+5, hy+TILE), (hx+7, hy+TILE+9)), cols[C_SWORD], nil, (0, 0));
		img.draw(Rect((hx+3, hy+TILE), (hx+9, hy+TILE+2)), cols[C_HI], nil, (0, 0));
	DIR_W =>
		img.draw(Rect((hx-9, hy+5), (hx, hy+7)), cols[C_SWORD], nil, (0, 0));
		img.draw(Rect((hx-2, hy+3), (hx, hy+9)), cols[C_HI], nil, (0, 0));
	DIR_E =>
		img.draw(Rect((hx+TILE, hy+5), (hx+TILE+9, hy+7)), cols[C_SWORD], nil, (0, 0));
		img.draw(Rect((hx+TILE, hy+3), (hx+TILE+2, hy+9)), cols[C_HI], nil, (0, 0));
	}
}

drawmapoverlay()
{
	img.draw(img.r, cols[C_HUD], nil, (0, 0));
	(on, tot) := countactivedevs();
	img.text((6, 4), cols[C_HI], (0, 0), font, "HOUSE FLOORPLAN MAP");
	img.text((146, 4), cols[C_ON], (0, 0), font, sys->sprint("Dev:%d/%d", on, tot));

	# Draw 7x4 floorplan map boxes (29x28 px each)
	for(i := 0; i < NROOMS; i++){
		rm := rooms[i];
		rx := 6 + rm.mx * 30;
		ry := 24 + rm.my * 32;
		bg := C_MAPUNV;
		if(i == curroom)
			bg = C_MAPCUR;
		else if(rm.visited)
			bg = C_MAPVIS;
		img.draw(Rect((rx, ry), (rx+28, ry+28)), cols[C_WALLOUT], nil, (0, 0));
		img.draw(Rect((rx+1, ry+1), (rx+27, ry+27)), cols[bg], nil, (0, 0));
		tc := C_TEXT;
		if(i == curroom)
			tc = C_HUD;
		img.text((rx+3, ry+7), cols[tc], (0, 0), font, rm.short);
	}

	img.text((6, 158), cols[C_TEXT], (0, 0), font, "Now: " + rooms[curroom].name);
	img.text((144, 158), cols[C_DIM], (0, 0), font, "St/B:Back");
	img.flush(Draw->Flushnow);
}

openkbd(): ref Sys->FD
{
	fd := sys->open("/dev/keyboard", Sys->OREAD);
	if(fd == nil)
		fd = sys->open("/mnt/term/dev/keyboard", Sys->OREAD);
	if(fd == nil)
		fd = sys->open("/dev/cons", Sys->OREAD);
	return fd;
}

kbdreader(fd: ref Sys->FD, keyc, pidc: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	buf := array[32] of byte;
	i := 0;
	for(;;){
		n := sys->read(fd, buf[i:], len buf - i);
		if(n <= 0){
			keyc <-= -1;
			return;
		}
		i += n;
		while(i > 0 && (nutf := sys->utfbytes(buf, i)) > 0){
			s := string buf[0:nutf];
			keyc <-= int s[0];
			buf[0:] = buf[nutf:i];
			i -= nutf;
		}
	}
}

killpid(pid: int)
{
	if(pid <= 0)
		return;
	fd := sys->open(sys->sprint("/prog/%d/ctl", pid), Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "kill");
}
