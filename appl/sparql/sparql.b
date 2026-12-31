implement Sparql;

#line	2	"/appl/sparql/sparql.y"
include "sys.m";
sys: Sys;
include "draw.m";
include "bufio.m";
bufio: Bufio;
Iobuf: import bufio;
include "regex.m";
regex: Regex;
Re: import regex;
include "string.m";
str: String;
include "triplestore.m";
triplestore: Triplestore;
Triple: import triplestore;

YYSTYPE: adt {
	s: string;
	lt: list of Triple;
	ls: list of string;
	props: list of Props;
};
YYLEX: adt {
	lval: YYSTYPE;
	lex: fn(l: self ref YYLEX): int;
	error: fn(l: self ref YYLEX, msg: string);
};
Sparql: module {

	init: fn(ctxt: ref Draw->Context, argv: list of string);
IRI: con	57346;
LDQ: con	57347;
LSQ: con	57348;
QUOT: con	57349;
PREF: con	57350;
BLANK: con	57351;
BASE: con	57352;
NAME: con	57353;
PNAME: con	57354;
BOOL: con	57355;
LANG: con	57356;
DOT: con	57357;
SELECT: con	57358;
WHERE: con	57359;
VAR1: con	57360;
VAR2: con	57361;
NUM: con	57362;

};
YYEOFCODE: con 1;
YYERRCODE: con 2;
YYMAXDEPTH: con 200;

#line	107	"/appl/sparql/sparql.y"


in: ref Iobuf;
stderr: ref Sys->FD;

tok: string;
toktyp: int;
line: string;
io: ref Iobuf;
prefixes: list of (string, string);
baseuri: string;
emptyprefix: string;
linecount := 0;
subject, predicate: list of string;  # Stack
blankcount := 0;
bpref := "_:zxcv";
DEBUG: con 0;
triples : list of ref Triple;
bgp: list of Triple;

#IRI, LDQ, LSQ, QUOT, NUM, PREF, BLANK, BASE, NAME, PNAME, BOOL, LANG, DOT: con iota;
re_list: list of (Re, int);

init(nil: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	stderr = sys->fildes(2);
	regex = load Regex Regex->PATH;
	str = load String String->PATH;
	triplestore = load Triplestore Triplestore->PATH;
	argv = tl argv;
	
	if(len argv != 2){
		sys->print("error args\n");
		exit;
	}
	triplestore->open(hd argv);
	argv = tl argv;
	in = bufio->open(hd argv, Bufio->OREAD);

	e: string;
	re: Re;
	res := list of {
		("^<[A-Za-z0-9_:%/#\\.\\-~&+=?,]+>", IRI),
		("^\"\"\"", LDQ),
		("^'''", LSQ),
		("^\"(([^\"])|(\\\"))*\"", QUOT),
		("^[0-9]+", NUM),
		("^(@prefix|PREFIX)", PREF),
		("^_:[a-z0-9]+", BLANK),
		("^(@base|BASE)", BASE),
		("^SELECT", SELECT),
		("^WHERE", WHERE),
		("^\\?[a-zA-Z0-9-]+", VAR1),
		("^\\$[a-zA-Z0-9-]+", VAR2),
		("^:[a-zA-Z0-9]*", NAME),
		("^[a-zA-Z0-9]+:[a-zA-Z0-9]*", PNAME),
		("^(true|false)", BOOL),
		("^@[a-zA-Z]+", LANG),
		("^[.;,a\\[\\](){}]", DOT),
	};
	for(l := res; l != nil; l = tl l) {
		(re, e) = regex->compile((hd l).t0, 0);
		re_list = (re, (hd l).t1) :: re_list;
	}
	# reverse the list
	rl : list of (Re, int);
	for (ll := re_list; ll != nil; ll = tl ll)	
		rl = hd ll :: rl;
	re_list = rl;
	lex := ref YYLEX;
	yyparse(lex);
}

YYLEX.error(nil: self ref YYLEX, err: string)
{
	sys->fprint(stderr, "line %d, tok %s, typ %d, %s, rest:%s\n", linecount, tok, toktyp, err, line);
}

YYLEX.lex(lx: self ref YYLEX): int
{
	lx.lval.s = advance(lx);
	if(toktyp == DOT)
		return tok[0];
	return toktyp;
}

advance(lx: ref YYLEX): string
{
	a: array of (int,int);

	if (tok == "(eof)") {
		toktyp = 0;
		return "(eof)";
	}
	line = str->drop(line, " \t\n");
	while(len line == 0) {
		if ((line = in.gets('\n')) == nil) {
			tok = "(eof)";
			toktyp = 0;
			return tok;
		}
		linecount++;
		line = str->drop(line, " \t\n");
		if (len line > 0 && line[0] == '#')
			line = "";
	}

	for(l := re_list; l != nil; l = tl l) {
		(re, typ) := hd l;
		a = regex->execute(re, line);
		if(a != nil) {
			(beg,end) := a[0];
			tok = line[beg:end];
			toktyp = typ;
			line = line[end:];
			if (len line > 0 && line[0] == '#')
				line = "";
			if(DEBUG)sys->print("advance:%d %s typ %d\n", linecount, tok, typ);
			return tok;
		}
	}
	lx.error("advance() unrecognized token: " + tok + line);
	tok = "(eof)";
	toktyp = 0;
	return tok;
}

Props: adt {
	verb: string;
	obj: list of string;
};

mktriple(sub: string, props: list of Props): list of Triple
{
	t: list of Triple;

	if(DEBUG)sys->print("mktriple %d\n", len props);
	for(p := props; p != nil; p = tl p) {
		verb := (hd p).verb;
		if(DEBUG)sys->print("mktriple nobjs %d\n", len (hd p).obj);
		for(l := (hd p).obj; l != nil; l = tl l)
			t = Triple(sub, verb, hd l) :: t;
	}
	return t;
}

prtriple(lt: list of Triple)
{
	for(l := lt; l != nil; l = tl l) {
		(s, p, o) := hd l;
		sys->print("%s %s %s\n", s, p, o);
	}
}

append(la, lb: list of Triple): list of Triple
{
	r: list of Triple;
	for(; la != nil; la = tl la)
		r = hd la :: r;
	for(; lb != nil; lb = tl lb)
		r = hd lb :: r;
	return r;
}

expand(s: string): string
{
	if(s[0] == ':') 
		s = emptyprefix + s[1:];
	else if(s[0] == '<') {
		s = s[1:len s - 1];
		if(!str->prefix("http", s)) {
			s = baseuri + s;
		}
	} else if(s[0] == '_')
		;
	else {
		(l, r) := str->splitr(s, ":");
		if(DEBUG)sys->print("iri: %s\n", tok);
		pre := find(l);
		if(pre == nil) {
			sys->fprint(stderr, "warn: prefix not found: %s\n", l);
		}
		s = pre + r;
	}
	return s;
}

find(pre: string): string
{
	for(l := prefixes; l != nil; l = tl l) {
		(p, s) := hd l;
		if(DEBUG)sys->print("%s\n", p + pre);
		if(p == pre)
			return s;
	}
	return nil;
}

query(sel: list of string, whe: list of Triple)
{
	if(DEBUG) {
		sys->print("Query\n");
		for (ls := sel; ls != nil; ls = tl ls)
			sys->print("q: %s\n", hd ls);
		sys->print("Where\n");
		prtriple(whe);
		sys->print("end where\n");
	}
	stmt := triplestore->prepare(sel, whe);
	while((result := triplestore->step(stmt)) != nil) {
		for(l := result; l != nil; l = tl l)
			sys->print("%s,", hd l); 
		sys->print("\n");
	}
}
yyexca := array[] of {-1, 1,
	1, -1,
	-2, 0,
};
YYNPROD: con 41;
YYPRIVATE: con 57344;
yytoknames: array of string;
yystates: array of string;
yydebug: con 0;
YYLAST:	con 75;
yyact := array[] of {
  51,  28,  50,  30,  43,  26,  53,  55,  40,  41,
  23,  18,  36,  49,  19,  20,  15,  39,  24,  38,
  37,  19,  20,   9,  13,  17,  19,  20,  21,  46,
  27,  47,   2,   6,  45,   5,  10,  11,  12,   4,
   3,   7,   1,  42,  16,   8,  14,  48,  27,  22,
  25,  46,  52,  47,  54,  44,  57,  56,  36,  33,
  35,  34,  29,  39,   0,  38,  37,  32,   0,   0,
   0,   0,  19,  20,  31,
};
yypact := array[] of {
  25,-1000,   7,  25,  25,  34,  12,-1000,  -1,   3,
-1000,-1000,-1000,  24,-1000, -13,  -4,-1000,-1000,-1000,
-1000,-1000,-1000,  54,-1000, -16,-1000,   8,-1000,-1000,
-1000,-1000,-1000,-1000,-1000,-1000,-1000,-1000,-1000,-1000,
-1000,  54,  -8,  54,-1000,-1000,-1000,-1000,-1000,   8,
 -20,-1000,-1000,-1000,  54,  54, -20,-1000,
};
yypgo := array[] of {
   0,   0,  62,   6,  55,  52,   1,   4,   3,  50,
  49,  46,   5,   2,  45,  44,  43,  42,  32,  41,
  40,  39,
};
yyr1 := array[] of {
   0,  17,  18,  18,  18,  20,  21,  19,  14,  14,
  15,  15,  11,  10,   9,   9,  12,  16,  16,   7,
   7,  13,  13,   1,   5,   4,   4,   8,   8,   8,
   8,   3,   3,   2,   2,   2,   2,   2,   2,   6,
   6,
};
yyr2 := array[] of {
   0,   2,   0,   2,   2,   2,   3,   2,   2,   2,
   1,   2,   2,   3,   1,   3,   2,   2,   4,   1,
   1,   1,   3,   1,   1,   1,   1,   1,   1,   1,
   1,   1,   1,   1,   1,   1,   1,   1,   1,   1,
   1,
};
yychk := array[] of {
-1000, -17, -18, -20, -21,  10,   8, -19, -14,  16,
 -18, -18,   4,  12, -11,  17, -15,  22,  -6,  18,
  19,   4, -10,  23,  -6,  -9, -12,  -3,  -6,  -2,
  -8,  20,  13,   5,   7,   6,   4,  12,  11,   9,
  24,  25, -16,  -7,  -4,  26,  -6,  -8, -12,  21,
 -13,  -1,  -5,  -3,  -7,  27, -13,  -1,
};
yydef := array[] of {
   2,  -2,   0,   2,   2,   0,   0,   1,   0,   0,
   3,   4,   5,   0,   7,   0,   8,   9,  10,  39,
  40,   6,  12,   0,  11,   0,  14,   0,  31,  32,
  33,  34,  35,  36,  37,  38,  27,  28,  29,  30,
  13,   0,  16,   0,  19,  20,  25,  26,  15,   0,
  17,  21,  23,  24,   0,   0,  18,  22,
};
yytok1 := array[] of {
   1,   3,   3,   3,   3,   3,   3,   3,   3,   3,
   3,   3,   3,   3,   3,   3,   3,   3,   3,   3,
   3,   3,   3,   3,   3,   3,   3,   3,   3,   3,
   3,   3,   3,   3,   3,   3,   3,   3,   3,   3,
   3,   3,  22,   3,  27,   3,  25,   3,   3,   3,
   3,   3,   3,   3,   3,   3,   3,   3,   3,  21,
   3,   3,   3,   3,   3,   3,   3,   3,   3,   3,
   3,   3,   3,   3,   3,   3,   3,   3,   3,   3,
   3,   3,   3,   3,   3,   3,   3,   3,   3,   3,
   3,   3,   3,   3,   3,   3,   3,  26,   3,   3,
   3,   3,   3,   3,   3,   3,   3,   3,   3,   3,
   3,   3,   3,   3,   3,   3,   3,   3,   3,   3,
   3,   3,   3,  23,   3,  24,
};
yytok2 := array[] of {
   2,   3,   4,   5,   6,   7,   8,   9,  10,  11,
  12,  13,  14,  15,  16,  17,  18,  19,  20,
};
yytok3 := array[] of {
   0
};

YYSys: module
{
	FD: adt
	{
		fd:	int;
	};
	fildes:		fn(fd: int): ref FD;
	fprint:		fn(fd: ref FD, s: string, *): int;
};

yysys: YYSys;
yystderr: ref YYSys->FD;

YYFLAG: con -1000;

# parser for yacc output

yytokname(yyc: int): string
{
	if(yyc > 0 && yyc <= len yytoknames && yytoknames[yyc-1] != nil)
		return yytoknames[yyc-1];
	return "<"+string yyc+">";
}

yystatname(yys: int): string
{
	if(yys >= 0 && yys < len yystates && yystates[yys] != nil)
		return yystates[yys];
	return "<"+string yys+">\n";
}

yylex1(yylex: ref YYLEX): int
{
	c : int;
	yychar := yylex.lex();
	if(yychar <= 0)
		c = yytok1[0];
	else if(yychar < len yytok1)
		c = yytok1[yychar];
	else if(yychar >= YYPRIVATE && yychar < YYPRIVATE+len yytok2)
		c = yytok2[yychar-YYPRIVATE];
	else{
		n := len yytok3;
		c = 0;
		for(i := 0; i < n; i+=2) {
			if(yytok3[i+0] == yychar) {
				c = yytok3[i+1];
				break;
			}
		}
		if(c == 0)
			c = yytok2[1];	# unknown char
	}
	if(yydebug >= 3)
		yysys->fprint(yystderr, "lex %.4ux %s\n", yychar, yytokname(c));
	return c;
}

YYS: adt
{
	yyv: YYSTYPE;
	yys: int;
};

yyparse(yylex: ref YYLEX): int
{
	if(yydebug >= 1 && yysys == nil) {
		yysys = load YYSys "$Sys";
		yystderr = yysys->fildes(2);
	}

	yys := array[YYMAXDEPTH] of YYS;

	yyval: YYSTYPE;
	yystate := 0;
	yychar := -1;
	yynerrs := 0;		# number of errors
	yyerrflag := 0;		# error recovery flag
	yyp := -1;
	yyn := 0;

yystack:
	for(;;){
		# put a state and value onto the stack
		if(yydebug >= 4)
			yysys->fprint(yystderr, "char %s in %s", yytokname(yychar), yystatname(yystate));

		yyp++;
		if(yyp >= len yys)
			yys = (array[len yys * 2] of YYS)[0:] = yys;
		yys[yyp].yys = yystate;
		yys[yyp].yyv = yyval;

		for(;;){
			yyn = yypact[yystate];
			if(yyn > YYFLAG) {	# simple state
				if(yychar < 0)
					yychar = yylex1(yylex);
				yyn += yychar;
				if(yyn >= 0 && yyn < YYLAST) {
					yyn = yyact[yyn];
					if(yychk[yyn] == yychar) { # valid shift
						yychar = -1;
						yyp++;
						if(yyp >= len yys)
							yys = (array[len yys * 2] of YYS)[0:] = yys;
						yystate = yyn;
						yys[yyp].yys = yystate;
						yys[yyp].yyv = yylex.lval;
						if(yyerrflag > 0)
							yyerrflag--;
						if(yydebug >= 4)
							yysys->fprint(yystderr, "char %s in %s", yytokname(yychar), yystatname(yystate));
						continue;
					}
				}
			}
		
			# default state action
			yyn = yydef[yystate];
			if(yyn == -2) {
				if(yychar < 0)
					yychar = yylex1(yylex);
		
				# look through exception table
				for(yyxi:=0;; yyxi+=2)
					if(yyexca[yyxi] == -1 && yyexca[yyxi+1] == yystate)
						break;
				for(yyxi += 2;; yyxi += 2) {
					yyn = yyexca[yyxi];
					if(yyn < 0 || yyn == yychar)
						break;
				}
				yyn = yyexca[yyxi+1];
				if(yyn < 0){
					yyn = 0;
					break yystack;
				}
			}

			if(yyn != 0)
				break;

			# error ... attempt to resume parsing
			if(yyerrflag == 0) { # brand new error
				yylex.error("syntax error");
				yynerrs++;
				if(yydebug >= 1) {
					yysys->fprint(yystderr, "%s", yystatname(yystate));
					yysys->fprint(yystderr, "saw %s\n", yytokname(yychar));
				}
			}

			if(yyerrflag != 3) { # incompletely recovered error ... try again
				yyerrflag = 3;
	
				# find a state where "error" is a legal shift action
				while(yyp >= 0) {
					yyn = yypact[yys[yyp].yys] + YYERRCODE;
					if(yyn >= 0 && yyn < YYLAST) {
						yystate = yyact[yyn];  # simulate a shift of "error"
						if(yychk[yystate] == YYERRCODE)
							continue yystack;
					}
	
					# the current yyp has no shift onn "error", pop stack
					if(yydebug >= 2)
						yysys->fprint(yystderr, "error recovery pops state %d, uncovers %d\n",
							yys[yyp].yys, yys[yyp-1].yys );
					yyp--;
				}
				# there is no state on the stack with an error shift ... abort
				yyn = 1;
				break yystack;
			}

			# no shift yet; clobber input char
			if(yydebug >= 2)
				yysys->fprint(yystderr, "error recovery discards %s\n", yytokname(yychar));
			if(yychar == YYEOFCODE) {
				yyn = 1;
				break yystack;
			}
			yychar = -1;
			# try again in the same state
		}
	
		# reduction by production yyn
		if(yydebug >= 2)
			yysys->fprint(yystderr, "reduce %d in:\n\t%s", yyn, yystatname(yystate));
	
		yypt := yyp;
		yyp -= yyr2[yyn];
#		yyval = yys[yyp+1].yyv;
		yym := yyn;
	
		# consult goto table to find next state
		yyn = yyr1[yyn];
		yyg := yypgo[yyn];
		yyj := yyg + yys[yyp].yys + 1;
	
		if(yyj >= YYLAST || yychk[yystate=yyact[yyj]] != -yyn)
			yystate = yyact[yyg];
		case yym {
			
5=>
#line	53	"/appl/sparql/sparql.y"
{baseuri = expand(yys[yypt-0].yyv.s); }
6=>
#line	55	"/appl/sparql/sparql.y"
{prefixes = (yys[yypt-1].yyv.s, expand(yys[yypt-0].yyv.s)) :: prefixes; }
7=>
#line	57	"/appl/sparql/sparql.y"
{query(yys[yypt-1].yyv.ls, yys[yypt-0].yyv.lt);}
8=>
#line	59	"/appl/sparql/sparql.y"
{yyval.ls = yys[yypt-0].yyv.ls;}
9=>
#line	60	"/appl/sparql/sparql.y"
{yyval.ls = nil;}
10=>
#line	62	"/appl/sparql/sparql.y"
{yyval.ls = yys[yypt-0].yyv.s :: yyval.ls;}
11=>
#line	63	"/appl/sparql/sparql.y"
{yyval.ls = yys[yypt-0].yyv.s :: yyval.ls;}
12=>
#line	65	"/appl/sparql/sparql.y"
{yyval.lt = yys[yypt-0].yyv.lt;}
13=>
#line	67	"/appl/sparql/sparql.y"
{yyval.lt = yys[yypt-1].yyv.lt;}
14=>
#line	69	"/appl/sparql/sparql.y"
{yyval.lt = yys[yypt-0].yyv.lt;}
15=>
#line	70	"/appl/sparql/sparql.y"
{yyval.lt = append(yys[yypt-2].yyv.lt, yys[yypt-0].yyv.lt);}
16=>
#line	72	"/appl/sparql/sparql.y"
{yyval.lt = mktriple(yys[yypt-1].yyv.s, yys[yypt-0].yyv.props); }
17=>
#line	74	"/appl/sparql/sparql.y"
{yyval.props = Props(yys[yypt-1].yyv.s, yys[yypt-0].yyv.ls) :: nil;}
18=>
#line	75	"/appl/sparql/sparql.y"
{yyval.props = Props(yys[yypt-1].yyv.s, yys[yypt-0].yyv.ls) :: yys[yypt-3].yyv.props;}
19=>
yyval.s = yys[yyp+1].yyv.s;
20=>
#line	78	"/appl/sparql/sparql.y"
{yyval.s = "http://www.w3.org/1999/02/22-rdf-syntax-ns#type";}
21=>
#line	80	"/appl/sparql/sparql.y"
{yyval.ls = yys[yypt-0].yyv.s :: nil;}
22=>
#line	81	"/appl/sparql/sparql.y"
{yyval.ls = yys[yypt-0].yyv.s :: yys[yypt-2].yyv.ls;}
23=>
#line	83	"/appl/sparql/sparql.y"
{yyval.s = yys[yypt-0].yyv.s;}
24=>
yyval.s = yys[yyp+1].yyv.s;
25=>
yyval.s = yys[yyp+1].yyv.s;
26=>
#line	88	"/appl/sparql/sparql.y"
{yyval.s = expand(yys[yypt-0].yyv.s);}
27=>
yyval.s = yys[yyp+1].yyv.s;
28=>
yyval.s = yys[yyp+1].yyv.s;
29=>
yyval.s = yys[yyp+1].yyv.s;
30=>
yyval.s = yys[yyp+1].yyv.s;
31=>
yyval.s = yys[yyp+1].yyv.s;
32=>
yyval.s = yys[yyp+1].yyv.s;
33=>
#line	98	"/appl/sparql/sparql.y"
{yyval.s = expand(yys[yypt-0].yyv.s);}
34=>
yyval.s = yys[yyp+1].yyv.s;
35=>
yyval.s = yys[yyp+1].yyv.s;
36=>
yyval.s = yys[yyp+1].yyv.s;
37=>
yyval.s = yys[yyp+1].yyv.s;
38=>
yyval.s = yys[yyp+1].yyv.s;
39=>
yyval.s = yys[yyp+1].yyv.s;
40=>
yyval.s = yys[yyp+1].yyv.s;
		}
	}

	return yyn;
}
