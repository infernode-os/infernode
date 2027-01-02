#
# style.m - the cascade: from a document and its style sheets to a
# computed style for every element.
#
# A Styles holds the sheets that apply to a document, in cascade order,
# with their rules indexed for matching.  compute() walks the document,
# matches selectors, sorts the winning declarations by origin, layer,
# importance, specificity and order, substitutes var(), expands
# shorthands and computes values.  The result is one St per element
# (shared where elements have identical styles), plus St for the
# ::before and ::after pseudo-elements that have content.
#
# Values are computed as CSS defines it: lengths are in pixels, except
# that percentages are kept, because only layout knows what they are a
# percentage of.  A Len is px + pct% of that basis.
#
Style: module
{
	PATH:	con "/dis/lib/web/style.dis";
	UACSS:	con "/lib/web/html.css";

	# SVG path data as a computed value has it: every command from the origin
	abspath:	fn(d: string): string;
	init:	fn(): string;
	# how ex and ch are measured: (x-height, width of "0") in px
	setmetrics:	fn(f: ref fn(family: list of string, weight, italic: int, size: real): (real, real));
	setnormal:	fn(f: ref fn(family: list of string, weight, italic: int, size: real): real);
	setvch:	fn(f: ref fn(family: list of string, weight, italic: int, size: real, c: int): real);	# the vertical advance of "0" in px, -1.0 where the font has none
	setic:	fn(f: ref fn(family: list of string, weight, italic: int, size: real): real);	# the ic unit's advance in px

	# the media and environment a document is styled for
	Env: adt {
		width, height:	int;	# viewport, px
		dpr:	real;		# device pixels per CSS px
		dark:	int;		# prefers-color-scheme: dark
		print:	int;		# not 0: media type print, and what its queries take for width<<16 | height
		hover:	int;		# element under the pointer, 0 if none
		focus:	int;		# focused element
		active:	int;		# element being clicked
		target:	int;		# element named by the URL fragment
		scripting:	int;	# its scripts run (the scripting media feature: enabled)
		pse:	ref Psest;	# what the pointer and the focus are on, when it is a scroll marker or button
		devw, devh:	int;	# the screen's, for a page in a frame: 0, the viewport's
	};
	# (each its element and which pseudo-element of it: "scroll-marker",
	# "scroll-button(inline-end)"; the focus's scroller, and whether it
	# came by the keyboard)
	Psest: adt {
		hovern:	int;
		hover:	string;
		focusn:	int;
		focus:	string;
		owner:	int;
		ring:	int;
		group:	int;	# the scroller whose ::scroll-marker-group is hovered
	};

	# length kinds
	FAex, FAcap, FAch, FAicw, FAich: con iota;	# font-size-adjust's metrics
	Lpx, Lauto, Lnone, Lnormal, Lnum, Lmin, Lmax, Lfit, Lcontent, Lcalc, Lstretch: con iota;

	WTbefore, WTafter, WTinner: con 1<<iota;	# white-space-trim's discard-before, -after, -inner

	Len: adt {
		kind:	int;	# Lpx: px + pct% of the basis; Lnum: a bare number (line-height);
				# Lcalc: needs the basis to evaluate (min/max/clamp with %)
		px:	real;
		pct:	real;
		e:	ref Expr;

		resolve:	fn(l: self Len, basis: real): real;	# auto and the like resolve to 0
		isauto:	fn(l: self Len): int;
	};

	# a calc() expression kept for layout; leaves are px + pct
	Expr: adt {
		op:	int;	# '+', '-', '*', '/', 'm' (min), 'M' (max), 'c' (clamp), 'n' (leaf), 'r' (round, px its strategy), 'o' (mod), 'e' (rem), 'a' (abs), 's' (sign), 'f' (a function of numbers, px which), 'g' (an angle, px its radians), 't' (a time, px its seconds)
		px, pct:	real;
		kids:	cyclic array of ref Expr;
		s:	string;	# an anchor function's anchor, nil for the default one
	};

	# display
	Dnone, Dcontents, Dblock, Dinline, Dinlineblock, Dflowroot, Dlistitem,
	Dflex, Dinlineflex, Dgrid, Dinlinegrid, Dtable, Dinlinetable,
	Dtablerowgroup, Dtableheadergroup, Dtablefootergroup, Dtablerow,
	Dtablecell, Dtablecolumngroup, Dtablecolumn, Dtablecaption,
	Dgridlanes, Dinlinegridlanes,
	Dmath, Dinlinemath: con iota;	# (on MathML elements alone: any other's is block or inline)

	Pstatic, Prelative, Pabsolute, Pfixed, Psticky: con iota;	# position
	Fnone, Fleft, Fright: con iota;			# float
	Cnone, Cleft, Cright, Cboth: con iota;			# clear
	Bnone, Bhidden, Bsolid, Bdashed, Bdotted, Bdouble, Bgroove, Bridge, Binset, Boutset, Bauto: con iota;	# border-style
	Ovisible, Ohidden, Oclip, Oscroll, Oauto: con iota;	# overflow
	# contain
	CTpaint, CTlayout, CTsize, CTstyle, CTinlinesize: con 1 << iota;
	CTsaid:	con 16r10000;	# in St.contain: more than was said, which is that << 17 (saidcontain)
	WBbox, WBvert, WBclamp, WBclampht, WBdiscard, WBcollapse, WBclone: con 1 << iota;
	WBalign, WBpack: con 8 + 3*iota;	# (where in wbox -webkit-box-align and -pack are, three bits each: 0 unset, start, end, center, then baseline and stretch, or justify)
	CBpadding, CBcontent, CBborder: con iota;	# St.clipbox
	Vvisible, Vhidden, Vcollapse: con iota;		# visibility
	PEnone, PEauto, PEvfill, PEvstroke, PEvisible, PEpainted, PEfill, PEstroke, PEall, PEbox, PEvpainted: con iota;	# pointer-events
	Wnormal, Wpre, Wnowrap, Wprewrap, Wpreline, Wbreakspaces: con iota;	# white-space
	Astart, Aend, Aleft, Aright, Acenter, Ajustify, Aauto: con iota;	# text-align (auto: text-align-last only)
	TTnone, TTupper, TTlower, TTcap: con iota;			# text-transform's case, and its bits:
	TTfull: con 4;	# full-width
	TTkana: con 8;	# full-size-kana
	TTmath: con 16;	# math-auto
	TTcase: con 3;	# the case's bits
	TDunder, TDover, TDthrough, TDblink, TDspelling, TDgrammar: con 1<<iota;			# text-decoration-line bits
	VAbaseline, VAtop, VAmiddle, VAbottom, VAtexttop, VAtextbottom, VAsub, VAsuper, VAlen, VAbasemid: con iota;	# (VAbasemid: Blink's -webkit-baseline-middle)
	# unicode-bidi
	UBnormal, UBembed, UBisolate, UBoverride, UBisolateoverride, UBplaintext: con iota;
	FSnormal, FSitalic, FSoblique: con iota;			# font-style
	# flex/grid alignment
	ALnormal, ALstretch, ALstart, ALend, ALcenter, ALbaseline, ALbetween,
	ALaround, ALevenly, ALleft, ALright, ALauto,
	ALflowstart, ALflowend,	# grid lanes: the stacking flow's ends, which reversing swaps (Grid 3 §7)
	ALlastbaseline,
	ALanchor: con iota;	# anchor-center, of a positioned box

	# a color is 16rRRGGBBAA; Ccurrent stands for currentcolor until computed
	Ctransparent:	con 0;
	Ccurrent:	con 16r00000001;

	Shadow: adt {
		x, y, blur, spread:	real;
		color:	int;
		inset:	int;
		exact:	ref Pcol;	# the colour, where its pixel does not say it
	};

	Oinset:	con -(1<<30);	# outline-offset: inset (St.outlineoff)

	# one transform function (CSS Transforms 1 §7); for translate the
	# lengths x and y, for the rest the numbers v (angles in radians)
	TFtranslate, TFrotate, TFscale, TFskew, TFmatrix, TFrotate3d, TFmatrix3d, TFpersp, TFmix, TFmotion: con iota;	# v: translate's z, if any; rotate's radians; scale x, y and any z; skew x, y; a matrix's 6; an axis and radians; a matrix's 16 by columns; a distance (0: none)
	# filter functions (Filter Effects 1 §5)
	Fblur, Fbrightness, Fcontrast, Fgrayscale, Fhuerotate, Finvert, Fopacity, Fsaturate, Fsepia, Fshadow, Furl: con iota;
	Filt: adt {
		op:	int;
		v:	real;	# blur, drop-shadow: the standard deviation, px; hue-rotate: radians; the others: an amount, 1 = 100%
		x, y:	real;	# drop-shadow's offset
		color:	int;
		u:	string;	# url: the filter's; drop-shadow: "currentcolor" if its colour is made from it
	};

	# what else makes a box a stacking context (St.ctx)
	SCisolate, SCblend, SCclippath, SCwillchange, SCgroup, SCroot, SCcb, SCfcb, SCabs, SCzindex: con 1 << iota;	# SCfcb: SCcb of a filter's, which holds in an inline box too; SCabs: a will-change that holds absolute boxes alone; SCzindex: will-change: z-index, a context where z-index applies; SCcb: a will-change that holds fixed boxes; SCroot: a will-change that makes a backdrop root (Filter Effects 2 §2.1); SCgroup is layout's: a context painted apart, as something in it blends

	# the colour spaces colours mix in (Color 4 §12), and how a hue goes round
	CSsrgb, CSsrgblinear, CSoklab, CSoklch, CSlab, CSlch, CShsl, CShwb, CSxyz, CSxyzd50, CSp3, CSp3linear, CSa98, CSprophoto, CSrec2020: con iota;
	Hshorter, Hlonger, Hincreasing, Hdecreasing: con iota;
	Missing: con -1e30;
	Pcol: adt {	# a colour as it was written, neither rounded nor in sRGB's gamut
		space:	int;
		c:	array of real;	# its components (a hue in degrees, the rest with 1 for 100%, but for lab's and lch's), then alpha; Missing where it has none
		legacy:	int;	# an sRGB colour of the old kind
	};

	Tf: adt {
		kind:	int;
		v:	array of real;
		x, y:	Len;
		a, b:	array of ref Tf;	# a TFmix's: the matrices of a and b, v[0] of the way between (Transforms 2 §11), or b accumulated on a (two of v)
	};

	# one background layer
	Bg: adt {
		img:	ref Css->Tok;	# url(...) or a gradient function; nil for none
		rx, ry:	int;		# repeat in x, y (Rrepeat etc.)
		posx, posy:	Len;
		sizex, sizey:	Len;	# Lauto; Lcontent with px -1 = cover, -2 = contain
		clip, origin:	int;	# BOXborder etc.
		attfixed:	int;	# background-attachment: fixed
		attlocal:	int;	# background-attachment: local
		blend:	int;	# background-blend-mode (BMnormal ...)
		mode:	int;	# mask-mode (MMmatch ...)
		comp:	int;	# mask-composite: how it goes with the layers under it (MCadd ...)
		boxsaid:	int;	# a mask's origin and clip (<<4) as said where they are SVG's: 1 fill-box, 2 stroke-box, 3 view-box
	};
	MMmatch, MMalpha, MMluminance: con iota;
	MCadd, MCsubtract, MCintersect, MCexclude: con iota;
	# blend modes (Compositing 1 §10), the last mix-blend-mode's alone
	BMnormal, BMmultiply, BMscreen, BMoverlay, BMdarken, BMlighten, BMdodge, BMburn,
	BMhardlight, BMsoftlight, BMdifference, BMexclusion, BMhue, BMsaturation, BMcolor, BMluminosity, BMplus: con iota;
	Rrepeat, Rnorepeat, Rspace, Rround: con iota;

	TBset, TB3d, TBpreserve, TBhidden: con 1<<iota;	# transform given; something in tfs has depth; transform-style: preserve-3d; backface-visibility: hidden

	# a basic shape, or a box or an image as one (clip-path, shape-outside)
	SHbox, SHinset, SHrect, SHxywh, SHellipse, SHpolygon, SHpath, SHcmds, SHimage, SHurl: con iota;
	# the box it is of: none said, or
	SBnone, SBborder, SBpadding, SBcontent, SBmargin, SBfill, SBstroke, SBview, SBhalf: con iota;
	# an ellipse's radius: a length, or as far as a side or corner
	SRlen, SRclosest, SRfarthest, SRclosestcorner, SRfarthestcorner: con iota;
	Bshape: adt {
		kind:	int;	# SHbox ...
		box:	int;	# SBnone ...
		l:	array of Len;	# inset, rect: top right bottom left (rect's auto Lauto); xywh; an ellipse's rx ry cx cy; a polygon's points
		rk:	array of int;	# an ellipse's radii: SRlen ...; one of them for circle()
		round:	array of Len;	# corner radii, horizontal then vertical, from the top left; nil for none
		wind:	int;	# the fill rule, as fillpath's: ~0 nonzero, 1 evenodd
		d:	string;	# path()'s data; url()'s address; "at" where a circle() or ellipse() says its middle
		cmds:	list of ref Shcmd;	# shape()'s commands
		img:	ref Css->Tok;	# an image's
		scale:	real;	# path()'s units, in device pixels
	};
	# how long a ray()'s line is, MRnone: there is none
	MRnone, MRclosest, MRfarthest, MRclosestcorner, MRfarthestcorner, MRsides: con iota;
	MPnormal, MPauto, MPset: con iota;
	# where a box is on a path (Motion Path 1): a TFmotion in its
	# transform, worked out by the layout
	Motion: adt {
		path:	ref Bshape;	# a shape, an element's or a box; nil for none, or a ray
		ray:	int;	# MRnone ...
		angle:	real;	# the ray's, radians from up
		contain:	int;
		at:	int;	# the ray or ellipse says where it starts: atx, aty (a ray's)
		atx, aty:	Len;
		box:	int;	# SBnone ..., of its container
		dist:	Len;
		along:	int;	# offset-rotate: turned as the path goes
		turn:	real;	# and by this, radians
		anchor:	int;	# offset-anchor: ax, ay; or the transform's origin
		ax, ay:	Len;
		pos:	int;	# offset-position: MPnormal ..., px, py
		px, py:	Len;
		src:	string;	# offset-path as it was written
		own:	int;	# path() between two: from the box's own place
	};
	Shcmd: adt {
		op:	int;	# m l h v c s a z
		by:	int;	# its end is from where it starts
		l:	array of Len;	# end, then control points or radii
		from:	array of int;	# what each control point is from: 0 what the end is, 1 the start, 2 the end, 3 the box
		n:	int;	# control points
		large, sweep:	int;	# an arc's
		angle:	real;	# degrees
	};

	# border-image (Backgrounds 3 §6)
	Bimage: adt {
		src:	ref Css->Tok;	# url(...) or a gradient function; nil for none
		slice:	array of Len;	# top, right, bottom, left: Lpx numbers (pixels of the image) or percentages of it
		fill:	int;
		width:	array of Len;	# Lnum: that many border widths; Lauto: the slice's size; else a length or percentage of the border box
		outset:	array of Len;	# Lnum: that many border widths; else a length
		repx, repy:	int;	# BIstretch etc.
	};
	BIstretch, BIrepeat, BIround, BIspace: con iota;
	BOXborder, BOXpadding, BOXcontent, BOXtext, BOXborderarea, BOXareatext, BOXnone, BOXview: con iota;	# (the last: border-area text)

	# a grid line: a number, a span, or auto
	Gline: adt {
		n:	int;		# 0 = auto
		span:	int;
		name:	string;
	};

	# writing-mode
	WMhtb, WMvrl, WMvlr, WMsrl, WMslr, WMslrin: con iota;	# (WMslrin: layout's own, sideways-lr inside another vertical mode)

	# scroll-snap-type (Scroll Snap 1 §4.1)
	SNx, SNy, SNblock, SNinline, SNmandatory, SNpair: con 1 << iota;
	SNboth: con SNx|SNy;

	# gap decorations (Gaps 1): the rules of one axis's gaps.  Each of
	# width, style and colour is a list given to the gaps in turn
	Rval: adt {
		n:	int;	# this many times over; 0 for repeat(auto, ...)
		v:	array of int;	# pixels, a border style or a colour
	};
	RBnormal, RBnone, RBinter: con iota;	# *-rule-break
	RVnormal, RVall, RVaround, RVbetween: con iota;	# *-rule-visibility-items
	Grule: adt {
		w, s, c:	array of ref Rval;	# nil: medium, none, currentcolor
		brk, vis:	int;
		inset:	array of Len;	# at a cap's start and end, a junction's start and end; Lauto is overlap-join; nil: 0
	};

	St: adt {
		display:	int;
		position:	int;
		float:	int;
		clear:	int;
		borderbox:	int;	# box-sizing: border-box
		width, height, minwidth, minheight, maxwidth, maxheight:	Len;
		aspect:	real;		# aspect-ratio, 0 = auto
		mt, mr, mb, ml:	Len;	# margins
		pt, pr, pb, pl:	Len;	# padding
		bt, br, bb, bl:	int;	# border widths, px (0 when style is none)
		bst, bsr, bsb, bsl:	int;	# border styles
		bct, bcr, bcb, bcl:	int;	# border colours
		rtl, rtr, rbr, rbl:	Len;	# corner radii, horizontal
		top, right, bottom, left:	Len;	# inset
		z:	int;
		zauto:	int;
		overflowx, overflowy:	int;
		visibility:	int;
		opacity:	real;
		color:	int;
		bgcolor:	int;
		bg:	array of ref Bg;
		shadows:	array of ref Shadow;
		outlinew:	int;
		outlines:	int;
		outlinec:	int;
		outlineoff:	int;

		# text and fonts (inherited)
		family:	list of string;	# lower case; generic families as written
		fontsize:	real;	# px
		weight:	int;		# 100..900
		fontstyle:	int;
		smallcaps:	int;
		lineheight:	Len;	# Lnormal, Lnum (factor in px), or Lpx
		align:	int;
		alignlast:	int;
		indent:	Len;
		transform:	int;
		letterspacing:	real;
		lsabs:	real;	# letter-spacing's length, and its part per px of font size
		lspct:	real;	# (a percentage inherits as one)
		wordspacing:	real;
		wsabs, wspct:	real;	# word-spacing's length and its part per px of font size, as letter-spacing's
		whitespace:	int;
		breakall:	int;	# word-break: break-all
		keepall:	int;	# word-break: keep-all 1, manual 2
		anywhere:	int;	# overflow-wrap: anywhere / break-word
		ellipsis:	int;	# text-overflow: ellipsis (not inherited)
		decoration:	int;	# TDunder etc. (not inherited; propagated by layout)
		decorationcolor:	int;
		decorationstyle:	int;
		valign:	int;
		valignlen:	Len;
		textshadows:	array of ref Shadow;
		dirrtl:	int;		# direction: rtl
		tabsize:	real;

		# lists and generated content
		liststyle:	string;	# disc, decimal, ..., "none"; or a <string> marker as "\"x\""
		listinside:	int;
		listglyph:	int;	# liststyle came from an @counter-style or symbols(): a symbol is drawn as its glyph, not Blink's shape
		listimage:	ref Css->Tok;
		content:	array of ref Css->Tok;	# nil = normal/none
		quotes:	array of string;
		counterreset, counterincrement, counterset:	array of ref Css->Tok;

		# flex and grid
		flexdir:	int;	# 0 row, 1 row-reverse, 2 column, 3 column-reverse
		flexwrap:	int;	# 0 nowrap, 1 wrap, 2 wrap-reverse
		justifycontent, alignitems, alignself, aligncontent, justifyitems, justifyself:	int;
		grow, shrink:	real;
		basis:	Len;	# Lauto, Lcontent or a length
		order:	int;
		rowgap, colgap:	Len;	# Lnormal or a length
		gridcols, gridrows:	array of ref Css->Tok;	# track lists, unparsed
		gridareas:	array of string;
		autocols, autorows:	array of ref Css->Tok;
		autoflow:	int;	# 0 row, 1 column; +2 dense
		colstart, colend, rowstart, rowend:	Gline;
		gridarea:	string;	# named area, if grid-area names one

		# tables
		tablefixed:	int;
		collapse:	int;	# border-collapse: collapse
		spacingx, spacingy:	real;
		captionbottom:	int;
		hideempty:	int;

		# multi-column
		colcount:	int;	# 0 auto
		colspan:	int;	# column-span: all
		colwidth:	Len;
		rules:	array of ref Grule;	# the rules in its gaps: column-rule's, row-rule's; nil: none
		ruleover:	int;	# rule-overlap: column-over-row

		# replaced elements and the rest
		objectfit:	int;	# 0 fill, 1 contain, 2 cover, 3 none, 4 scale-down
		cursor:	string;
		pointer:	int;	# pointer-events: PEnone, ...
		appearance:	int;	# appearance not none: 1 auto, 2 a scroll button's, 3 menulist-button
		accent:	int;	# accent-color
		caret:	int;
		vars:	ref Vars;	# custom properties
		sid:	int;		# serial number, for style sharing
		nokern:	int;		# font-kerning: none (or "kern" off)
		unicodebidi:	int;	# UBnormal ...
		safe:	int;		# "safe" alignment: bit 1 align-content, 2 justify-content, 4 align-items/self, 8 justify-items/self; those bits << 4: start or end is the writing mode's; << 8: self-start or self-end; 16r1000: "unsafe" align-content
		translated:	int;	# a transform applies (a stacking context)
		tx, ty:	Len;		# when it is a translation only: by how much (percentages of the box's own size)
		tfs:	array of ref Tf;	# otherwise the functions, in order (nil when a translation only)
		tox, toy:	Len;		# transform-origin
		wasinline:	int;	# blockified from an inline-level display: the static position of an absolute is an inline one

		# grid lanes (Grid 3)
		lanesdir:	int;	# grid-lanes-direction: 0 normal, 1 row, 2 column; +4 fill-reverse, +8 track-reverse
		lanespack:	int;	# grid-lanes-pack: 1 dense
		tolerance:	Len;	# fit-tolerance (once flow-tolerance): Lnormal (1em), Lnone (infinite), or a length (% of the grid axis)
		subcols, subrows:	int;	# grid-template-columns/rows: subgrid (the tokens are then its line names)
		contain:	int;		# contain: CT bits
		aspectauto:	int;	# aspect-ratio: auto <ratio>: a replaced box's natural ratio first, else the ratio of the content box
		lbmode:	int;		# line-break: 0 auto/normal, 1 loose, 2 strict (anywhere is breakall 2)
		cisw, cish:	Len;	# contain-intrinsic-size: the explicit intrinsic width and height under size containment (Lnone: none)
		wst:	int;		# word-space-transform: 0 none, 1 space, 2 ideographic-space (what a zero-width space and a wbr become)
		cliprect:	array of Len;	# clip: rect(top, right, bottom, left) on an absolutely positioned box (Lauto: that edge); nil for auto
		margintrim:	int;	# margin-trim: 1 block-start, 2 block-end, 4 inline-start, 8 inline-end
		hyphens:	int;		# hyphens: 0 none, 1 manual, 2 auto (as manual: no dictionary yet)
		hyphenchar:	string;	# hyphenate-character, auto resolved to "-" (an empty one shows nothing)
		textjustify:	int;	# text-justify: 0 auto, 1 none, 2 inter-word, 3 inter-character
		hangpunct:	int;	# hanging-punctuation: 1 first, 2 last, 4 force-end, 8 allow-end
		textautospace:	int;	# text-autospace: 0 normal (ideograph-alpha and ideograph-numeric), 1 no-autospace
		textwrap:	int;	# text-wrap-style: 0 auto, 1 balance, 2 stable, 3 pretty
		bimage:	ref Bimage;	# border-image, nil for none
		mask:	array of ref Bg;	# mask layers (Masking 1 §6): the same shape as background layers
		svgfill, svgstroke:	string;	# fill and stroke for an inline svg (inherited): none, currentcolor, #rrggbb or url(...); nil when not set
		dark:	int;	# color-scheme comes out dark (inherited): light-dark() takes its second colour
		fontvars:	list of (string, real);	# font-variation-settings: (axis tag, value), in order; nil for normal (inherited)
		stretch:	real;	# font-stretch (font-width), a percentage (inherited)
		slant:	real;	# font-style: oblique's angle, degrees (inherited)
		synth:	int;	# font-synthesis: 1 weight, 2 style, 4 small-caps, 8 position (inherited)
		filter:	array of Filt;	# filter: its functions, in order; nil for none
		ctx:	int;	# SC bits: isolation, mix-blend-mode, clip-path, will-change making a stacking context
		objx, objy:	Len;	# object-position: px, and pct of the room left over
		imgorient:	int;	# image-orientation: 0 from-image, 1 none (inherited)
		textfill:	int;	# -webkit-text-fill-color: the glyphs' colour, Ccurrent for color's (inherited)
		kidalign:	int;	# where block children go when their margins leave room: 0, or Aleft, Acenter, Aright, by text-align -webkit-center and kin, which <center> and align= give (inherited)
		cqtype:	int;	# container-type: 0 normal, 1 inline-size, 2 size
		cqnames:	list of string;	# container-name
		# OpenType features (inherited): font-variant-ligatures, -caps,
		# -numeric, -east-asian and -position, as (tag, value); nil for normal
		fvlig, fvcaps, fvnum, fvea, fvpos:	list of (string, int);
		fvalt:	list of (string, string);	# font-variant-alternates: (function, name), "historical-forms" with no name; resolved by @font-feature-values
		ffs:	list of (string, int);	# font-feature-settings, in order; nil for normal
		langover:	string;	# font-language-override: an OpenType language system tag, four characters ("TRK "); nil for normal
		uamargin:	int;	# 1: margin-top, 2: margin-bottom is the UA style sheet's (quirks mode drops them at a body's or cell's edge)
		clamp:	int;	# line-clamp, -webkit-line-clamp: the lines kept, 0 none
		wbox:	int;	# WBbox display: -webkit-box, WBvert -webkit-box-orient: vertical, WBclamp clamp is line-clamp's, WBclampht its count is with auto (a height clamps too), WBdiscard continue: discard, WBcollapse continue: collapse, WBclone box-decoration-break: clone
		ellipsistext:	string;	# text-overflow: <string>, the ellipsis's text in its place
		clipmargin:	int;	# overflow-clip-margin: how far past its box overflow: clip clips, px
		clipbox:	int;	# overflow-clip-margin: the box that is from, CBpadding, CBcontent or CBborder
		fskw:	real;	# the font size as a multiple of medium when a keyword (or em or % of one) gave it, 0 otherwise
		wstrim:	int;	# white-space-trim: WTbefore, WTafter, WTinner
		bgexpr:	array of ref Css->Tok;	# background-color: a function of currentcolor, resolved with each element's own color (inherited as it is)
		flexlines:	int;	# flex-line-count: the least number of lines a balanced flex container makes
		flexbalance:	int;	# flex-wrap: balance, with wrap or wrap-reverse (Flexbox 2 §9.7)
		runin:	int;	# display: run-in (a block unless a block follows it: CSS 2.1 §9.2.3)
		inlineli:	int;	# display: inline list-item (or inline flow-root list-item): an inline box with a marker inside it; 2 on a list-item: flow-root list-item
		bellipsis:	string;	# block-ellipsis: the string drawn, the ellipsis for auto, nil for no-ellipsis (inherited)
		wrapavoid:	int;	# wrap-inside: avoid (not inherited)
		indenteach:	int;	# text-indent: each-line (inherited with it)
		bkeep:	array of int;	# the border widths and colours as computed (bt br bb bl bct bcr bcb bcl), where style none zeroed a width or currentcolor was resolved: what inherit takes; nil when they are the used ones
		fsadjkind:	int;	# font-size-adjust's metric: FAex, FAcap, FAch, FAicw, FAich; -1 for none (inherited)
		fsadj:	real;	# its value: the aspect wanted, or -1.0 for from-font
		framesizing:	int;	# frame-sizing: 0 auto, 1 content-width, 2 content-height (an iframe sized by its document, if it agrees); and 4, field-sizing: content (Fieldcontent)
		smgroup:	int;	# scroll-marker-group: 0 none, 1 before, 2 after
		wmode:	int;	# writing-mode (inherited): WMhtb, WMvrl, WMvlr, WMsrl, WMslr
		torient:	int;	# text-orientation (inherited): 0 mixed, 1 upright, 2 sideways
		xposed:	int;	# a copy laid out across: an orthogonal box's style as its content's horizontal layout sees it
		colfill:	int;	# column-fill: 0 balance, 1 auto (not inherited)
		stgroup:	int;	# scroll-target-group: 1 auto, its links to fragments scroll markers (not inherited)
		fitmode:	int;	# text-fit: 0 none, 1 grow, 2 shrink (not inherited)
		fitmethod:	int;	# and 0 consistent, 1 per-line, 2 per-line-all
		fitlimit:	real;	# and its percentage, as a fraction; 0.0 none
		vis:	cyclic ref St;	# a link to its own page, or inside one: the style of the visited state, whose colours it has (Selectors 4 §9.1, as Chromium has it)
		colexprs:	list of (string, array of ref Css->Tok);	# the other colour longhands that are functions of currentcolor, resolved with its own color (not inherited)
		noopsz:	int;	# font-optical-sizing: none
		pmarker:	cyclic ref St;	# a ::before's or ::after's own ::marker (::before::marker)
		brkavoid:	int;	# break-inside: avoid (avoid-column, avoid-page; page-break-inside: avoid) (not inherited)
		brkcol:	int;	# break-before (1), break-after (2): column or always, a column break forced; 4 and 8: avoid (not inherited)
		hyphlim:	array of int;	# hyphenate-limit-chars: the letters of a word, before a break, after it; 0 auto; nil all auto (inherited)
		tgalign:	int;	# text-group-align: 0 none, else 1 + Astart, Aend, Aleft, Aright or Acenter: a block's lines aligned as one group (not inherited)
		toplayer:	int;	# in the top layer (an open popover, a modal dialog; Position 4 §3): 1 + when it was put there; 0 not (not inherited)
		backdrop:	cyclic ref St;	# its ::backdrop's, then
		selst:	cyclic ref St;	# its ::selection's, or the nearest ancestor's, nil for none (Pseudo 4 §3.6)
		mathdepth:	int;	# math-depth (MathML Core §4), by which font-size: math scales
		mathcompact:	int;	# math-style: compact
		mathcramped:	int;	# math-shift: compact
		blend:	int;	# mix-blend-mode (BMnormal ...)
		fontpalette:	string;	# font-palette (inherited): nil for normal, "light", "dark" or an @font-palette-values rule's name
		snaptype:	int;	# scroll-snap-type: SNx, SNy, SNblock, SNinline or SNboth, | SNmandatory; 0 none
		snapalign:	int;	# scroll-snap-align: in the block axis, | in the inline axis << 2: 0 none, 1 start, 2 end, 3 center
		smargin:	array of int;	# scroll-margin: top, right, bottom, left; nil all 0
		spadding:	array of Len;	# scroll-padding, the same; nil all auto
		cvis:	int;	# content-visibility: 0 visible, 1 auto, 2 hidden, 3 auto and far from the view (not inherited)
		colsnap:	int;	# its ::column's scroll-snap-align (snapalign's form)

		new:	fn(): ref St;		# initial values
		authored:	int;	# the page set a background or border property: a control does not have its own look (UI 4 §7.2)
		tfown:	array of ref Tf;	# transform's own functions (tfs is what is drawn: translate, rotate, scale, then these)
		itrans, irot, iscale:	ref Tf;	# translate, rotate, scale; nil for none
		tform:	int;	# TB bits
		tbox:	int;	# transform-box: SBnone view-box (its initial), else SBcontent, SBborder, SBfill, SBstroke, SBview
		toz:	real;	# transform-origin's z
		persp:	real;	# perspective, in pixels; -1.0 for none
		perspx, perspy:	Len;	# perspective-origin
		svgp:	list of (string, string);	# SVG's other properties a style sheet gave this element (not inherited: the drawing passes them down)
		clip:	ref Bshape;	# clip-path's shape; nil for none
		shapeout:	ref Bshape;	# shape-outside; nil for none
		shapemargin:	Len;	# shape-margin
		shapethresh:	real;	# shape-image-threshold
		ry:	array of Len;	# corner radii, vertical, in that order; nil: the horizontal ones
		corner:	array of real;	# corner-shape's superellipse parameters, in that order, Square and -Square for infinities; nil: round, 1
		bshape:	array of ref Bshape;	# border-shape: the line its border is drawn along, or its outer and inner edges; nil for none
		orphans, widows:	int;	# lines kept together before and after a column's end (inherited)
		colheight:	Len;	# column-height: Lauto or a length
		colwrap:	int;	# column-wrap: 0 auto, 1 wrap, 2 nowrap
		fixedin:	int;	# a fixed box laid out as an absolutely positioned one, in an ancestor that holds fixed boxes (layout.b's setparents)
		tcombine:	int;	# text-combine-upright: all (inherited)
		td:	ref Tdeco;	# how its own decoration lines are drawn; nil: the initial values
		ruby:	int;	# display: RBruby, RBtext
		rubyp:	int;	# (inherited) ruby-position, ruby-align, ruby-overhang: RP*
		ilsize:	real;	# initial-letter: the lines it is as high as, 0 normal
		ilsink:	int;	# and those it sinks; -1 drop, -2 raise, 0 not given
		tbtrim:	int;	# text-box-trim: 1 start, 2 end
		tbedge:	int;	# (inherited) text-box-edge: 0 auto, else TEtext, TEcap or TEex (over) | TEalpha (under: alphabetic, else text)
		hls:	cyclic list of (string, ref St);	# its ::highlight(name)s' and ::target-text's, and the nearest ancestors' (a highlight's colour Ccurrent: that of what is under it)
		hlpair:	int;	# of a highlight's own style: the author gave it a colour or a background, so that neither is the system's
		cset:	int;	# 1: its color is its own, given to it, not inherited; 2: content is none; 4: a marker whose listimage is its content's
		caretshape:	int;	# caret-shape: 0 auto, 1 bar, 2 block, 3 underscore (inherited)
		viewbox:	ref Bshape;	# object-view-box: an inset, rect or xywh of the image that stands for the whole; nil: none
		behind:	array of Filt;	# backdrop-filter
		tu:	ref Tunder;	# (inherited) text-underline-* and text-emphasis-*; nil: the initial values
		imgrend:	int;	# image-rendering (inherited): 0 smooth, 1 pixelated, 2 crisp-edges
		zoom:	real;	# (inherited) what zoom and its ancestors' come to: its lengths are that much longer (Viewport 1 §3)
		zoomown:	real;	# zoom's own value
		flog:	int;	# 1: its float, 2: its clear is inline-start or inline-end, whose side is its containing block's
		unsafe:	int;	# as safe's low bits, the alignments that say unsafe
		# anchor positioning (Anchor Position 1)
		anch:	int;	# what of it a box asks for: AN* bits; 0 for nearly every one
		ancname:	list of string;	# anchor-name
		ancscope:	list of string;	# anchor-scope; "*": all
		posanchor:	string;	# position-anchor: nil for normal, "auto", "none", "match-parent" or a name
		posarea:	int;	# position-area: 0 none, else the block (or y) axis's PA* bits and << 8 the inline (or x) axis's
		posvis:	int;	# position-visibility: 0 the initial, anchors-visible; else PV* bits
		tryord:	int;	# position-try-order: TOnormal and the like
		tryf:	list of array of ref Css->Tok;	# position-try-fallbacks, as given
		tries:	cyclic array of ref St;	# its style with each of those that there is: the insets, margins, sizes, alignments, position-anchor and position-area of it count
		cqkinds:	int;	# container-type besides a size's: 2 scroll-state, 4 anchored
		sbcolor:	array of int;	# scrollbar-color (inherited): the thumb's and the track's; nil for auto
		sbwidth:	int;	# scrollbar-width: 0 auto, 1 thin, 2 none
		motion:	ref Motion;	# offset-path and what goes with it; nil for none of them
		page:	string;	# page: the named page it is on; nil for auto
		base:	int;	# a select's of appearance: base-select: 1, and 2 if its ::picker(select)'s is too; a picker's: 1
		picker:	cyclic ref St;	# its ::picker(select)'s, nil if it shows none
		pickicon:	cyclic ref St;	# a select's ::picker-icon's, an option's ::checkmark's
		pickpse:	cyclic array of ref St;	# a picker's own ::before's, ::after's, ::first-letter's and ::first-line's; nil for none of them
		tline:	ref Tldef;	# the timelines it names; nil for none
		noanchor:	int;	# overflow-anchor: none
		usersel:	int;	# user-select: 0 auto, 1 text, 2 none, 3 contain, 4 all
		carett:	string;	# caret-color's second value, what is under a block caret: nil auto, or the colour in decimal
		exact:	list of (string, ref Pcol);	# the colour longhands whose computed value a pixel does not say (Color 4 §15)
		vasaid:	Len;	# vertical-align's as computed: of a percentage, that
		kwsizes:	int;	# interpolate-size: allow-keywords (inherited)
		sizesaid:	list of (string, string);	# the sizes given as a calc-size() whose length says no longer that it was one (of any basis, a length or auto as it is): what it goes to or from by
		famsaid:	list of string;	# family as it was written, where that is not in lower case (inherited)
		aspecttext:	string;	# aspect-ratio as computed; nil: auto
		cisauto:	int;	# contain-intrinsic-size said auto: 1 for the width, 2 for the height
		unvis:	cyclic ref St;	# where vis is: this as an unvisited link's, which is what scripts are told
		bgsaid:	list of (string, array of ref Bg);	# background longhands as given, where that is more or fewer layers than there are images (by its name)
		trimspace:	int;	# text-spacing-trim: 0 normal and auto, 1 space-all, 2 space-first, 3 trim-start, 4 trim-both, 5 trim-all
		interest:	(real, real);	# interest-delay-start and -end, seconds; -1 normal
		kept:	list of (string, string);	# properties nothing here is made of, where declared or inherited: the value's text
		tftoks:	array of ref Css->Tok;	# transform's functions as they were given, or mixed
		wfrac:	real;	# font-weight: what of it weight has not (150.25)
		trysig:	string;	# what tries was made of: position-try-order and -fallbacks, with the @position-try rules they name
		smtabs:	int;	# scroll-marker-group: tabs
		snapstop:	int;	# scroll-snap-stop: always
		initarget:	int;	# scroll-initial-target: nearest
		pickshut:	cyclic ref St;	# its ::picker(select)'s where that is shown by none: what the list inherits from
	};

	# Scroll-driven animations (Scroll-driven Animations 1): the
	# timelines an element's scroll-timeline, view-timeline and
	# timeline-scope name
	TLblock, TLinline, TLx, TLy:	con iota;	# an axis
	Tldef: adt {
		sname:	list of string;	# scroll-timeline-name ("none": none), and its axes
		saxis:	list of int;
		vname:	list of string;	# view-timeline-name, and its axes and insets
		vaxis:	list of int;
		vinset:	list of (Len, Len);
		scope:	list of string;	# timeline-scope; "all"
		arange:	array of ref Css->Tok;	# animation-range, for a child that inherits it
	};
	# an animation that one drives: which, and where in it the
	# animation begins and ends
	TLnamed, TLscroll, TLview:	con iota;	# animation-timeline: a name, scroll(), view()
	TLnearest, TLroot, TLself, TLnode:	con iota;	# scroll()'s scroller; a script's element
	Tlask: adt {
		d:	ref Dom->Doc;
		n:	int;	# the element, and which pseudo-element of it, "" for none
		pse:	string;
		key:	string;	# what settimes names it by
		kind:	int;
		name:	string;
		axis:	int;
		from:	int;	# scroll()'s scroller
		el:	int;	# TLnode: the scroller or view()'s subject
		inset:	(Len, Len);
		r0, r1:	(string, Len);	# animation-range: a range's name, "" for all of the timeline, and how far along it
		offs:	list of (string, Len);	# its keyframes that are at places of a range (entry 25%)
	};
	# where it is, as the last layout has it: 0 where it begins, 1
	# where it ends; atend: 1 is the timeline's own end, at which it is
	# still active
	Tltime: adt {
		key:	string;
		n:	int;
		p:	real;
		atend:	int;	# 1: at the end of its timeline, and 2: at its start, as its range ends
		offs:	list of real;	# where the ask's offs are, the same way; nil if its range has no length
	};
	settimes:	fn(l: list of ref Tltime);
	timelineask:	fn(d: ref Dom->Doc, n: int, st: ref St, what, range: string): ref Tlask;	# what a script asks of n's: animation-timeline's text, and animation-range's
	timelinesasked:	fn(d: ref Dom->Doc): list of ref Tlask;	# those of d styled since the last call

	ANfn, ANarea, ANcenter, ANtry, ANvis: con 1<<iota;	# anchor() or anchor-size(), position-area, anchor-center, fallbacks, position-visibility
	# a position-area's axis: which, whose start its tracks are from, and them
	PAany, PAx, PAy, PAblock, PAinline: con iota;	# (& 7)
	PAphys, PAcb, PAself: con iota<<3;	# (& 24)
	PAstart, PAmid, PAend: con 32<<iota;	# (& 224)
	PVvalid, PVvisible, PVnoover, PValways: con 1<<iota;
	TOnormal, TOwidth, TOheight, TOblock, TOinline: con iota;
	# an Expr's 'A', anchor(), s the name (nil: the
	# default anchor), pct the side: these, or 1000 and a percentage; its
	# kid the fallback.  'Z', anchor-size(): pct its dimension
	ASleft, ASright, AStop, ASbottom, ASstart, ASend, ASsstart, ASsend, ASinside, ASoutside: con iota+1;
	AZauto, AZwidth, AZheight, AZblock, AZinline, AZsblock, AZsinline: con iota;
	fonttech:	fn(s: string): int;	# whether a font's tech() of that name is drawn
	noanchor:	fn(e: ref Expr): ref Expr;	# e as it is with no anchor: its fallbacks; nil if one has none
	hasanchorfn:	fn(e: ref Expr): int;
	fold:	fn(e: ref Expr): (int, real, real);	# e as px and a percentage, if it is linear
	flipside:	fn(e: ref Expr, how: int): ref Expr;	# e, its anchor sides the other way: 1 along x or y, 2 the axes exchanged
	RBruby, RBtext: con iota+1;
	RPunder, RPnohang, RPspaces: con 1<<iota;	# (over; auto)
	RPalign: con 16r70;	# ruby-align: 0 space-around, or
	RPstart, RPcenter, RPbetween: con (iota+1)<<4;

	TEtext, TEcap, TEex: con iota+1;
	TEalpha: con 4;

	# text-decoration-thickness and -inset
	Tdeco: adt {
		thick:	Len;	# Lauto; Lnormal: from-font; else a length, or a percentage of the font size
		inset:	array of Len;	# start, end; Lauto; nil: 0
	};
	UPunder, UPfromfont, UPleft, UPright: con 1<<iota;	# text-underline-position
	SKauto, SKnone, SKall: con iota;	# text-decoration-skip-ink
	SSstart, SSend, SSall: con 1<<iota;	# text-decoration-skip-spaces
	EPunder, EPleft, EPauto: con 1<<iota;	# text-emphasis-position (over right: 0)
	Tunder: adt {
		off:	Len;	# text-underline-offset: Lauto, a length, or a percentage of the font size
		pos:	int;
		ink:	int;
		sp:	int;
		mark:	string;	# text-emphasis-style's string; "": none
		shape:	int;	# 0 a string; EM* and EMopen
		ecolor:	int;	# text-emphasis-color
		epos:	int;
	};
	EMnone, EMdot, EMcircle, EMdcircle, EMtriangle, EMsesame, EMauto: con iota;	# (EMauto: circle, or sesame in vertical lines)
	EMopen: con 16;
	tunder0:	fn(): ref Tunder;	# the initial values
	Square:	con 1e6;

	# custom properties: copy on write, shared with the parent when unchanged
	Vars: adt {
		tab:	array of list of (string, array of ref Css->Tok);
		get:	fn(v: self ref Vars, name: string): array of ref Css->Tok;
	};

	# origins
	UA, User, Author: con iota;

	Styles: adt {
		sheets:	list of (ref Css->Sheet, int, string, int);	# reversed: (sheet, origin, base url, its <style> or <link>'s node or 0)
		idx:	ref Index;
		dark:	int;	# the page's own colour scheme (<meta name=color-scheme>) when last computed
		new:	fn(): ref Styles;
		add:	fn(s: self ref Styles, sh: ref Css->Sheet, origin: int, base: string, owner: int);
		faces:	fn(s: self ref Styles, env: ref Env): (int, list of (array of ref Css->Decl, string));	# whether any is in a layer, and then Index.faces
		imports:	fn(s: self ref Styles, env: ref Env): list of string;	# @import URLs not yet loaded
	};
	Index: adt {
		id, class, tag:	array of list of ref Entry;	# hashed
		attr:	array of list of ref Entry;	# by an attribute's name, lower case; ":root" for :root
		other:	list of ref Entry;
		n:	int;
		layers:	list of string;
		env:	ref Env;	# the environment whose media queries it reflects
		hashas:	int;	# a rule uses :has(), whose element's style follows its descendants
		hasanchors:	list of array of ref Css->Simple;	# what an element must match for a :has() of a rule's to be on it (its compound, less the :has)
		hasup:	int;	# a rule's subject is a :has() alone that looks down: any ancestor of a change may be its element
		sibs:	int;	# how rules depend on siblings: Sibafter, Sibnext, Sibbefore bits (restyle)
		props:	list of ref Prop;	# @property registrations, the last first
		fns:	list of ref Fn;	# @function rules, the one that wins first
		parts:	list of ref Entry;	# ::part() rules, which are for elements of other trees
		keyframes:	list of (string, list of (real, array of ref Css->Decl));	# @keyframes by name, the last first; each keyframe's offset and declarations
		hovers:	list of array of ref Css->Simple;	# what an element must match for a rule's :hover to be asked of it (its compound, less that)
		focuses:	list of array of ref Css->Simple;	# :focus and :focus-visible, the same
		withins:	list of array of ref Css->Simple;	# and :focus-within
		counters:	ref Counters;
		tryrules:	list of (string, array of ref Css->Decl);	# @position-try's, the last first
		pages:	list of ref Pagerule;	# the last first
		faces:	list of (array of ref Css->Decl, string);	# @font-face's and their sheets' URLs, the one that counts first first
	};
	# an @page rule (Paged Media 3 §4.3): the page it names, the
	# :pseudo-classes it asks of it, its declarations and its margin boxes'
	PGfirst, PGleft, PGright, PGblank: con 1<<iota;
	Pagerule: adt {
		name:	string;
		pseudo:	int;
		tier, spec, order:	int;
		decls:	array of ref Css->Decl;
		boxes:	list of (string, array of ref Css->Decl);
	};
	# what they make of one page
	# an @function rule
	Fn: adt {
		name:	string;
		params:	list of ref Fnparam;
		ret:	string;	# the type of its result, "" any
		decls:	list of (string, array of ref Css->Tok);	# its locals and result, the last first
		tier:	int;	# its cascade layer
		cqs:	list of list of (string, array of ref Css->Tok);	# the @container blocks each of decls is in; nil for none in any
	};
	Fnparam: adt {
		name, syntax:	string;
		def:	array of ref Css->Tok;
		hasdef:	int;
	};
	Paper: adt {
		st:	ref St;
		w, h:	real;		# its size (px); 0: the paper's
		turn:	int;		# 1: portrait, 2: landscape, of the paper's
		orient:	int;		# page-orientation: 1 rotate-right, -1 rotate-left
		decls:	array of ref Css->Decl;	# the least first
		boxes:	list of (string, array of ref Css->Decl, ref St);
	};
	# the @counter-style rules in force, first to last: each one's name and block
	Counters: adt {
		l:	list of (array of ref Css->Tok, array of ref Css->Tok);
	};
	Entry: adt {
		sel:	ref Css->Sel;
		decls:	array of ref Css->Decl;
		tier:	int;	# origin and layer, before importance
		order:	int;
		anc:	array of int;	# Bloom bits an element's ancestors must have
		mark:	int;	# candidate-gathering generation
		key:	string;	# the id, class or tag it is indexed by; nil if several (or none)
		cq:	list of (string, array of ref Css->Tok);	# the @container conditions it is under: (name or nil, query)
		scope:	ref Scope;	# the @scope it is under, or nil
		prox:	int;	# of one that matched (a copy): how far up its scope's root is
		start:	int;	# in an @starting-style
	};
	Prop: adt {	# a registered custom property (Properties and Values 1)
		name:	string;
		syntax:	string;
		inherits:	int;
		init:	array of ref Css->Tok;	# nil: none (the universal syntax alone)
	};
	Scope: adt {
		roots, limits:	array of ref Css->Sel;	# roots nil: owner's parent
		owner:	int;	# the sheet's element, 0 for none
		outer:	cyclic ref Scope;	# the @scope this one is in
	};

	# Computed styles for d's elements, indexed by node; before[n] and
	# after[n] are the pseudo-elements' styles where they generate boxes;
	# firstletter[n] is ::first-letter's where rules give it one.
	Computed: adt {
		st:	array of ref St;
		before, after, marker:	array of ref St;
		firstletter:	array of ref St;
		firstline:	array of ref St;	# ::first-line's, where rules give it one
		placeholder:	array of ref St;	# ::placeholder's, where rules give it one
		scrollmarker:	array of ref St;	# ::scroll-marker's, where it has content
		smgroup:	array of ref St;	# ::scroll-marker-group's, where rules give it one
		dcontent:	array of ref St;	# a details element's ::details-content
		dbefore:	array of ref St;	# its ::details-content::before
		dafter:	array of ref St;	# and ::after
		sbutton:	array of array of ref St;	# its ::scroll-button()s with content: block-start, inline-start, inline-end, block-end
		dfline:	array of ref St;	# a details element's ::details-content::first-line
		dfletter:	array of ref St;	# and ::first-letter
		colmarker:	array of array of ref St;	# its ::column::scroll-marker's, as a column's and the current column's
		counters:	ref Counters;	# the counter styles its markers and counters are in
		said:	array of string;	# by layout: what node n's ::before (2n) and ::after (2n+1) are said as, or nil where none has text
	};

	compute:	fn(d: ref Dom->Doc, s: ref Styles, env: ref Env): ref Computed;
	element:	fn(d: ref Dom->Doc, s: ref Styles, env: ref Env, n: int): ref St;	# compute's st[n], from n's ancestors alone
	unshown:	fn(d: ref Dom->Doc, s: ref Styles, env: ref Env, n: int): ref St;	# element's, of one in something with display: none too
	# of n's pseudo-element which (before, after), whether or not it has a box
	pseudoof:	fn(d: ref Dom->Doc, s: ref Styles, env: ref Env, n: int, which: string): ref St;
	# what the declarations of n (or, if inh, of what it inherits from)
	# that names name leave of a property St has no place for: the
	# declaration's name and its value, var() and lengths worked out;
	# nil if none, or if it is the initial value
	declared:	fn(d: ref Dom->Doc, s: ref Styles, env: ref Env, n: int, pse: string, names: list of string, inh: int): (string, string);
	# the elements whose styles may differ, or others' by them, once the
	# pointer is over node new and not over old (Env.hover; 0: none)
	instance:	fn(d: ref Dom->Doc, s: ref Styles, env: ref Env, c: ref Computed, n: int, up: ref St, use: int): ref Computed;	# c, with n and what is in it styled as a copy of them in a tree of its own is, in <use> use of style up (SVG 2 5.6); nil: as they are
	hovered:	fn(d: ref Dom->Doc, s: ref Styles, env: ref Env, old, new: int): list of int;
	# and the focus goes from old to new (no shadow trees in d); all of it, if that cannot be known: (1, nil)
	refocused:	fn(d: ref Dom->Doc, s: ref Styles, env: ref Env, old, new: int): (int, list of int);
	restyle:	fn(d: ref Dom->Doc, s: ref Styles, env: ref Env, prev: ref Computed): ref Computed;	# compute's, from prev and what d says changed since (Doc.changed)
	match:	fn(d: ref Dom->Doc, n: int, sel: ref Css->Sel, env: ref Env, scope: int): int;	# scope: the :scope element, or 0 for the root
	# a document shown no more: what was kept to answer about it (the
	# matcher its scripts' selectors were matched with, its transitions)
	forgetdoc:	fn(d: ref Dom->Doc);
	mediamatch:	fn(q: array of ref Css->Tok, env: ref Env): int;
	# a source size's (HTML 4.8.4.2.2): whether its media condition (no
	# media type) holds, and its length, not negative, in device pixels
	mediacond:	fn(q: array of ref Css->Tok, env: ref Env): int;
	sourcesize:	fn(t: ref Css->Tok, env: ref Env): (int, real);
	supports:	fn(cond: array of ref Css->Tok): int;
	color:	fn(v: array of ref Css->Tok): (int, int);	# (ok, RGBA)
	wholenum:	fn(v: array of ref Css->Tok): (int, int);	# (ok, an <integer>, a calculation's rounded)
	# a page whose scripts run keeps its animations' times itself
	# (lib/js/animate.js): said of d (nil: not so) before each styling,
	# with the styles it had before; then what moved since asked last,
	# whether any style here moves at all, and whether two values of a
	# property have others between them (-1: it never moves)
	settimed:	fn(d: ref Dom->Doc, prev: ref Computed, asked: list of (int, ref St));	# asked: elements' styles made since prev
	moved:	fn(d: ref Dom->Doc): list of string;
	motion:	fn(): int;
	starting:	fn(): int;	# whether any sheet has had an @starting-style rule
	playing:	fn(): int;	# whether an animation was given its time here since last asked
	beneath:	fn(d: ref Dom->Doc, n: int, pse, pn: string): string;	# what n has beneath its animations, "" when not known
	refused:	fn(d: ref Dom->Doc, n: int, what: string);	# the scripts make no transition of it: its pseudo-element's name, \u001f, the property, \u001f, to what
	unmoved:	fn(d: ref Dom->Doc);	# d is shown no more
	mixes:	fn(prop, a, b: string): int;
	moment:	fn(): (real, int);	# the time of the document it is drawn at, in seconds, and whether that is only long after
	colorin:	fn(v: array of ref Css->Tok, cur: int): (int, int);	# the same, currentcolor in a function of it cur
	# a space's and a hue method's names (-1 unknown); a colour as it was
	# written, in another space, mixed with one f of the way (a hue going
	# round as asked) and as a pixel; whether a space has a hue
	mixspace:	fn(name: string): int;
	xmllang:	fn(d: ref Dom->Doc, n: int): string;	# its xml:lang, where that names a language: not one written in HTML
	saidcontain:	fn(st: ref St): int;	# contain as declared, without what content-visibility adds
	holds:	fn(cond: string): int;	# whether a <supports-condition>, or a declaration alone, holds
	exactcolour:	fn(t: ref Css->Tok, cur: int): ref Pcol;	# nil: no colour
	fnprelude:	fn(v: array of ref Css->Tok): string;	# an @function's, "name\u0001returns\u0001a\u0001type\u0001d(default)|-..."; nil if it is none
	property:	fn(prelude, blk: array of ref Css->Tok, env: ref Env): ref Prop;	# @property's: nil if it is not a valid one
	custom:	fn(s: ref Styles, st: ref St, name: string, what: int): string;	# Pg.custom's
	exactof:	fn(st: ref St, nm: string): ref Pcol;	# nil: its pixel says it
	exacttext:	fn(p: ref Pcol): string;	# as CSSOM writes it; nil: by its pixel
	convcolour:	fn(p: ref Pcol, space: int): ref Pcol;
	mixcolours:	fn(a, b: ref Pcol, f: real, hue: int): ref Pcol;	# of one space
	pixelcolour:	fn(p: ref Pcol): int;
	huemethod:	fn(name: string): int;
	polar:	fn(space: int): int;
	inherit:	fn(p: ref St): ref St;	# a style with p's inherited properties, the others as they begin
	dump:	fn(st: ref St): string;	# "property value" lines
	# counter styles, those the page defines among them: what a token
	# names (nil for no style), a value written in one, and as a marker
	counterstyle:	fn(t: ref Css->Tok): string;
	counterrep:	fn(name: string, v: int): string;
	markertext:	fn(name: string, v: int): string;
	disclosure:	fn(name: string): int;	# whether the counter style is, or extends, a disclosure triangle
	inbase:	fn(d: ref Dom->Doc, n: int): int;	# whether select n, or what is in one, is of appearance: base-select
	usecounters:	fn(c: ref Counters);	# the page's, for those that follow (an instance of this module's own)
	# a length (or number) as an attribute of an element st styles has
	# it, in its own px; 0 for a percentage or what is none
	attrlength:	fn(v: string, st, root: ref St, env: ref Env): (int, real);
	cqfor:	fn(d: ref Dom->Doc, n: int, c: ref Computed);	# whose containers attrcalc's cq units are of; nil, 0, nil when done
	attrcalc:	fn(v: string, st, root: ref St, env: ref Env): (int, real, real);
	absurl:	fn(v: array of ref Css->Tok, base: string): array of ref Css->Tok;	# a value with its URLs whole
	resolveurl:	fn(base, rel: string): string;	# RFC 3986 reference resolution
	anon:	fn(parent: ref St, display: int): ref St;	# an anonymous box's style
	# the sheets not yet fetched that d's shadow trees link or import
	shadowimports:	fn(d: ref Dom->Doc, env: ref Env): list of string;
	addimport:	fn(url: string, sh: ref Css->Sheet);	# the sheet fetched for an @import
	# the sheet an @import rule in one at base brings in, and its URL; nil
	# if its conditions do not hold, or it has not come
	importof:	fn(r: ref Css->Rule, base: string, env: ref Env): (ref Css->Sheet, string);
	# the size of each query container (container-type) as the last
	# layout made it, by node: content width and height, -1 unknown;
	# @container conditions are of these (the viewport's until known)
	setcontainers:	fn(sizes: array of (int, int));
	setcqasked:	fn();	# as if one was (the pass before did not answer it)
	cisautos:	fn(): int;	# whether any style made has had contain-intrinsic-size: auto (1) or content-visibility: auto (2) or hidden (4)
	transformtext:	fn(st: ref St): string;	# transform's functions, lengths in px, "" where they are mixed as a matrix
	keptof:	fn(st: ref St, prop: string): string;	# one of St.kept, or its initial value
	containersasked:	fn(): int;	# whether a condition was evaluated since the last call
	# state only a layout knows, by node (Layout->scrollstate): a scroll
	# target that is current, the ways a scroller can be scrolled
	Stcurrent, Stbs, Stis, Stie, Stbe, Stbefore, Stafter:	con 1 << iota;	# (below 1 << 8: a column's number is above them)
	# a box's own, for scroll-state() and anchored(): sides (top 1, right 2,
	# bottom 4, left 8) at each of these places, the axes it is snapped on
	# (across 1, down 2), and its fallback in use, from 1
	CSstuck, CSscrollable, CSscrolled, CSsnapped, CSfallback:	con iota * 4;
	setstate:	fn(a: array of int);
	stateasked:	fn(): int;	# whether a style asked for one since the last call: 1 one of the first half, 2 one of the second (@container scroll-state())
	paper:	fn(s: ref Styles, env: ref Env, root: ref St, name: string, pseudo: int, ua: string): ref Paper;	# root: the root element's style, which it inherits; ua: declarations under them all
	tracklen:	fn(t: ref Css->Tok): (int, Len);	# a calc(), min(), max() or clamp() kept in a track list, as a Len against the grid's width
};
