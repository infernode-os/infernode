#
# layout.m - boxes: from a styled document to geometry, and painting.
#
# build() makes the box tree (CSS Display 3): elements generate block,
# inline or atomic boxes according to their display, text generates text
# runs, ::before/::after and list markers generate their boxes, and
# anonymous blocks wrap inline content that sits beside blocks.
#
# lay() gives every box its geometry (CSS 2.2 §9-§10): block formatting
# with margin collapsing, inline formatting into line boxes, and the
# other formatting contexts as they are implemented.  Coordinates are
# relative: a box's x, y are its border box's offset from its parent
# box's border box; a line's and a fragment's are from the box whose
# content they are.
#
# paint() draws a laid-out tree; boxat() finds what is under a point.
#
Layout: module
{
	PATH:	con "/dis/lib/web/layout.dis";

	init:	fn(d: ref Draw->Display): string;
	setmetrics:	fn(m: ref fn(family: list of string, weight, italic: int, size: real): (real, real), normal, ic: ref fn(family: list of string, weight, italic: int, size: real): real);	# style(2)'s, for the lengths in attributes
	fontmod:	fn(): Fonts;	# the Fonts instance layout measures with, for @font-face
	# What each <object>'s data turned out to be, told to build before
	# it runs: (node, Oimage, Osvg or Odoc, url).  An <object> not listed shows
	# its contents instead (its fallback).
	# (node, Osized, height) is an <iframe> with frame-sizing whose
	# document asked to be sized by its content: its natural height in
	# pixels, as decimal text.
	# (0, Obroken, url) is a picture that cannot be shown: an <img> of
	# it is its alt text, inline.
	Oimage, Odoc, Osized, Obroken, Osvg: con 1+iota;
	objectplace:	fn(b: ref Box): (int, int, int, int);	# where in its content box what b shows is, and its size (object-fit)
	setobjects:	fn(objs: list of (int, int, string));
	setenv:	fn(env: ref Style->Env);	# the viewport <picture>'s sources' media queries are matched against
	# background and list-style images: what a style asks for, and the
	# decoded images to paint, by absolute URL
	bgurl:	fn(t: ref Css->Tok): string;	# a url token's address, nil for another
	hlcolours:	fn(st: ref Style->St, nm: string): (int, int, ref Style->St);	# highlight nm's background, colour (Ccurrent: the text's) and style
	imgstyles:	fn(d: ref Dom->Doc, c: ref Style->Computed);	# d's styles, by which imgsrc has the width of an img of sizes=auto
	imgchosen:	fn(d: ref Dom->Doc, n: int, env: ref Style->Env): string;	# the address of the image the img n shows, as written
	videourl:	fn(d: ref Dom->Doc, n: int): string;	# the address of the video n shows, nil if none it can
	imgdensity:	fn(d: ref Dom->Doc, n: int): real;	# of imgsrc's image: its pixels to the px
	# s set in st's face, for an svg's text: its width, and its glyphs
	# as path data through m (Fonts->pathdata); the face's ascent,
	# descent and x-height: all in device pixels
	svgmoved:	fn(d: ref Dom->Doc, st: ref Style->St, tfs: array of ref Style->Tf, x, y, w, h, ox, oy: real): array of ref Style->Tf;	# tfs with offset-path's move worked out, for an SVG element with that reference box and origin
	combining:	fn(c: int): int;	# a combining mark
	alienin:	fn(b: ref Box): int;	# whether it shows a frame of another origin
	textcase:	fn(st: ref Style->St, s: string, first: int, lang: string): string;	# s as its text-transform has it; first: a word begins at its start
	textwidth:	fn(st: ref Style->St, s: string): real;
	textpath:	fn(st: ref Style->St, s: string, m: array of real, rtl: int): string;
	textmetrics:	fn(st: ref Style->St): (real, real, real);
	baselines:	fn(st: ref Style->St): (real, real);	# where the hanging and ideographic ones are above the alphabetic
	canvasdim:	fn(d: ref Dom->Doc, n: int, a: string, dflt: int): int;	# a canvas's width or height attribute
	drawnbuild:	fn(d: ref Dom->Doc, c: ref Style->Computed, canvas, w, h: int): ref Box;	# a canvas's children, to be drawn on it by a script; foreignlay lays them out
	drawnbox:	fn(root: ref Box, n: int): (int, Draw->Rect);	# where element n of it is
	drawnpaint:	fn(root: ref Box, n: int, r: Draw->Rect): ref Draw->Image;	# it alone, with what is in it but the drawable ones: r of it, from its corner
	foreignbuild:	fn(d: ref Dom->Doc, c: ref Style->Computed, n, w, h: int): ref Box;	# an svg foreignObject's content, a tree of its own
	foreignlay:	fn(root: ref Box, w, h: int);
	foreignpaint:	fn(root: ref Box, r: Draw->Rect): ref Draw->Image;
	svgmask:	fn(st: ref Style->St, f, s, v: array of real, masks: list of (string, ref Draw->Image)): (ref Draw->Image, Draw->Point);	# an SVG element's image masks
	maskbounds:	fn(b: ref Box): Draw->Rect;	# what b paints, about its border box's corner, no further than is worth masking
	bgurls:	fn(st: ref Style->St): list of string;
	listurl:	fn(st: ref Style->St): string;	# its list-style-image's URL, nil for none
	shapeurl:	fn(st: ref Style->St): string;	# its shape-outside's image
	setbgimage:	fn(url: string, img: ref Draw->Image);
	filterurls:	fn(st: ref Style->St): list of string;
	setbgsvg:	fn(url: string, data: array of byte);	# an SVG's source: drawn again at each size it is shown
	clearbgimages:	fn();
	# an SVG's root element resized to w by h; its intrinsic width and
	# height (-1 when it has none) and ratio (0 when none) (SVG 2 §8.6)
	svgresize:	fn(data: array of byte, w, h: int): array of byte;
	svgstrokes:	fn(data: array of byte, zoom: real): (array of byte, int);	# its non-scaling strokes told the zoom it is drawn at; whether it has any
	darksvg:	fn(data: array of byte): array of byte;	# as a dark box shows it; nil: the same
	svgroot:	fn(s: string): (int, int);	# where its root's tag begins and its attributes end
	dropattr:	fn(tag, nm: string): (string, string);	# a tag less an attribute, and its value
	svgintrinsic:	fn(data: array of byte): (int, int, real, real, real);	# width, height, ratio, percentage width, percentage height
	# a replaced box's image's size in its content box, by object-fit
	objectbox:	fn(b: ref Box): (int, int);
	# the boxes inside b, each once, as painting finds them: what is
	# placed in its lines (or its kids, where it has none), the floats
	# among them, and the positioned boxes it contains; a walk of the
	# tree by kids, lines and pos together reaches an absolutely
	# positioned box twice and an inline-block twice, twice as many at
	# each level nested
	inner:	fn(b: ref Box): list of ref Box;
	# how far past its content box, each side, an inline svg is drawn
	svgext:	fn(b: ref Box): (int, int);
	# src drawn at w by h, as a replaced element's image is (nearest
	# neighbour); not kept
	imgsrc:	fn(d: ref Dom->Doc, n: int): string;	# the URL an <img> shows, as the document has it
	scaleimage:	fn(src: ref Draw->Image, w, h: int): ref Draw->Image;
	# forget the scalings of src painting has kept: it is no longer shown
	unscale:	fn(src: ref Draw->Image);
	# whether shadows and filters are drawn (Page's effects setting)
	seteffects:	fn(on: int);

	# box kinds (the formatting a box establishes or takes part in)
	Kblock, Kinline, Ktext, Kbr, Kreplaced, Kflex, Kgrid, Ktable, Krow, Kcell, Kmarker: con iota;

	# the gaps of a grid, flex or multicol container, for the rules in
	# them (Gaps 1): places in its border box
	Gseg: adt {	# a gap segment: the gap between two junctions
		a, b:	real;	# where it begins and ends, along the gap
		cov:	int;	# 1: an item lies across the gap here; 2: and at the junction after it
		occ:	int;	# items beside it: 1 before the gap, 2 after, 4 a lane past its last, 8 one that is across it
		flank:	int;	# the junction after it lies between two items that span it; -1, it ends with a column of an outer container
		ja, jb:	cyclic ref Gjn;	# the junctions it is between, nil at the gap's ends
		wa, wb:	real;	# how wide each is, along the gap
		on:	int;	# painted (paintrules)
	};
	Gjn: adt {
		segs:	cyclic list of ref Gseg;	# that touch it
		cross:	cyclic array of ref Gline;	# a gap of each axis through it: a column's, a row's
		dup:	cyclic ref Gjn;	# (while they are copied)
	};
	Gline: adt {	# a gap
		c, w:	real;	# its centre line, and how wide it is
		i, n:	int;	# which of how many, for the lists of values
		segs:	cyclic array of ref Gseg;
	};
	Garea: adt {
		box:	cyclic ref Box;
		r0, r1:	int;	# the rows it is in, from r0 to before r1, those collapsed not counted
	};
	Gdec: adt {
		lines:	array of array of ref Gline;	# the gaps between columns, and between rows
		back:	array of int;	# a column rule's start is the bottom, a row rule's the right
		kind:	int;	# Dgrid, Dflex, Dcols
		area:	cyclic array of ref Garea;	# Dgrid: its items'
		rows:	array of (int, int);	# and where its rows begin and end
		still:	array of int;	# those that are no taller for what is in them
	};
	Dgrid, Dflex, Dcols, Dlanes, Drowlanes: con iota;	# (lanes of columns, whose rows are stacked, and of rows)

	Box: adt {
		kind:	int;
		inl:	int;		# inline-level (atomic inlines are Kblock etc. with inl set)
		node:	int;		# generating node, 0 if anonymous
		st:	ref Style->St;
		x, y, w, h:	int;	# border box
		mt, mr, mb, ml:	int;	# used margins
		bt, br, bb, bl:	int;	# used borders
		pt, pr, pb, pl:	int;	# used padding
		base:	int;		# atomic inline: baseline offset from the margin-box top
		kids:	cyclic array of ref Box;
		text:	string;		# Ktext, Kmarker
		lines:	cyclic array of ref Line;	# a block container with inline content
		iw, ih:	int;		# replaced: intrinsic size (0 if unknown)
		svg:	int;		# replaced: the intrinsic size is an SVG root's (SVG 2 §8.6): iw, ih 0 where it has none and -1 where it is 0, iratio its ratio (0 none), ipw, iph percentage dimensions (0 none)
		iratio:	real;
		ipw, iph:	real;
		img:	ref Draw->Image;	# replaced: content, set by whoever loads url
		url:	string;		# replaced: what to load (absolute)
		parent:	cyclic ref Box;
		pos:	cyclic list of ref Box;	# absolutely positioned boxes this one contains
		hint:	int;		# replaced: text is a placeholder, drawn dimmed
		imn, imx:	int;	# min- and max-content widths, cached during one layout
		iex:	int;		# the horizontal edges they include
		igen:	int;		# the layout they were measured in (0: none)
		fmx:	real;		# its inline content's max-content width unrounded, when measured in layout fgen: a box as wide as it rounded fits it on one line (layout.b's own)
		fgen:	int;
		pfx:	real;		# the fraction of a pixel its text's glyphs go past where it is: a cell's after rounded columns, a float's beside one, a box at its container's end (layout.b's own)
		hf:	real;		# its true height less h: what its content's fractions of a pixel came to (layout.b's own)
		seq:	int;		# position in tree order once laid out, for painting
		# a subgrid: the tracks, line names and gap of its parent's axis it spans, set by the parent each layout
		subcw, subrh:	array of int;
		subcnames, subrnames:	array of list of string;
		subcgap, subrgap:	int;
		subcrev:	int;	# a subgrid whose direction is not its parent's: its columns the parent's reversed
		doc:	ref Dom->Doc;	# the root box's document (nil elsewhere)
		tb:	ref Tb;		# a table's collapsed borders, once laid out
		clip:	int;		# content clipped to the border box (a cell crossing a collapsed column)
		fl:	ref Style->St;	# ::first-line's style, if rules give the element one
		memo:	int;		# its last layout's record, for laying it out again the same way (layout.b's own)
		orth:	cyclic ref Box;	# a shell (Kreplaced) for an element in another block flow direction than its parent: the element's own box, laid out in its writing mode, painted turned
		orthcb:	int;	# an orthogonal shell's inner box made positioned by the shell, not by its element: the containing block its absolutely positioned descendants have is really outside it
		subbase:	array of int;	# a subgrid: its parent's column baselines, from each of its own columns' start (2*c) and end (2*c+1), -1 none (layout.b's own)
		subbown:	array of int;	# and whether an item with a baseline of its own is among them
		gbase:	cyclic ref Box;	# a grid or flex container: the item its first baseline is its, nil for none (layout.b's own)
		icbsplit:	cyclic ref Box;	# a block-level box a positioned inline box held, split out of it: that box is its descendants' containing block (layout.b's own)
		subcn:	int;	# a subgrid written across its parent: how many of its rows it spans, its columns before those are sized
		shell:	cyclic ref Box;	# the box orth is of: an orthogonal shell's inner box's
		absof:	cyclic ref Box;	# an absolutely positioned box stretched across its containing block: that box (layout.b's own)
		pse:	int;		# which of node's pseudo-elements' box it is: 0 its own, 1 ::before, 2 ::after, 3 ::scroll-marker-group, 4 another's
		inend:	int;	# a scroll container of blocks: where its in-flow content ends, down, the last margin in it (layout.b's own)
		masks:	list of (string, ref Draw->Image);	# what the document's <mask>s and <clipPath>s its style names give over its border box, by url, set by whoever has the document
		gd:	ref Gdec;	# the gaps between its items, if rules are drawn in them
		fcol:	int;	# not to be broken, and taller than its column has room for: that column + 1, which it is drawn past the end of; else 0
		cellfill:	int;	# a table cell's content in a writing mode across the table's, which fills the cell; 2: text-combine-upright's em square
		idec:	cyclic list of ref Deco;	# the decorations of the inline boxes a block was taken out of
		ruby:	int;	# a column, its annotation and its base its kids (1), or that base (2)
		rup, rdown:	real;	# how far a column reaches above and below its baseline (rup of the annotation: its extent)
		keptsp:	int;	# text whose first character was white space, kept (rubyspaces)
		filters:	list of (string, array of byte);	# what its filter's urls name, by url: an SVG document that holds it; set as masks is
		dens:	real;	# an img's candidate's pixels to the px (srcset)
		fset:	int;	# a fieldset's: a formatting context, asked of every block
		ast:	ref Style->St;	# an anchor-positioned box's own style; st is it resolved for where the box is
		inpar:	cyclic ref Box;	# an absolutely positioned box's parent as built: parent is its containing block once laid out
		pctb:	int;	# a shell's: what the percentages of its padding and margins are of, when last known
		alien:	int;	# a frame that shows a page of another origin
		math:	ref Mbox;	# a MathML element's, laid out by its own rules (kind Kflex)
		lbase:	cyclic ref Box;	# a grid or flex container: the item its last baseline is its
		zw, zh:	real;	# the border box calc-size() last came to, unrounded
		ogen:	int;	# a shell's inner box: which layout laid it out (layout.b's own)
		tried:	int;	# which of its position-try-fallbacks it was placed by, from 1; 0, none
		cbarea:	ref Draw->Rect;	# an absolutely positioned box's containing block that is no box's: a grid area or an inline box's fragments, in parent's coordinates
		insplit:	list of int;	# the inline elements it was split out of, or is a piece of, innermost first
	};

	# what a formula's box is besides its children
	Mbox: adt {
		asc:	int;	# its baseline, from its border box's top
		ital:	real;	# an operator's italic correction
		props, up:	int;	# an operator's: Mathml->Stretchy ..., and whether it stretches up and down
		lspace, rspace:	real;
		want:	int;	# it is to be as tall as wasc and wdesc (1), or as wide as wasc (2)
		wasc, wdesc:	real;
		inka, inkd:	real;	# how far what is seen of it goes above and below its baseline
		rule:	array of real;	# a fraction's bar or a radical's: left, top, width, height, in its border box
		g:	list of (int, real, real);	# an operator's or radical sign's glyphs, from gx, gy; an operator's in place of its text
		face:	ref OutlineFont->Face;
		size, gx, gy:	real;
		flip:	int;	# turned round, left to right
	};

	# one border of a table's collapsed model: what won at a grid
	# line segment (CSS 2.2 §17.6.2)
	Bd: adt {
		w:	int;
		style:	int;
		color:	int;
		origin:	int;	# 0 cell, 1 row, 2 row group, 3 column, 4 column group, 5 table
	};

	# a table's collapsed borders: the grid lines' positions in its
	# border box and the border at each segment of them
	Tb: adt {
		ncols, nrows:	int;
		cols, rows:	array of int;	# ncols+1, nrows+1 line positions
		v:	array of ref Bd;	# vertical segments: row r, line c at r*(ncols+1) + c
		h:	array of ref Bd;	# horizontal segments: line r, column c at r*ncols + c
		rtl:	int;		# the columns run right to left: logical column c is the (ncols-1-c)th from the left
	};

	Line: adt {
		y, h, base:	int;	# relative to the containing box's border box
		frags:	cyclic array of ref Frag;
		fl:	ref Style->St;	# the ::first-line style that applies to it, if any
		right:	int;	# where it ends at right, the floats beside it taken off, in the border box
		fcol:	int;	# as Box.fcol
		cutend:	int;	# where its content ended before text-overflow cut it, 0 if it did not: still scrollable overflow
		under:	int;	# what ruby annotations under it need below its bottom, where the block ends with it
		br:	cyclic ref Box;	# the <br> that ends it, or nil
	};

	# a text decoration of the text it was propagated to
	Deco: adt {
		st:	ref Style->St;	# as the decorating box has it
		box:	cyclic ref Box;	# that box
		blk:	int;	# 1: a block container's, drawn at its lines' baselines; 2: scaled with the text (text-fit)
	};

	# fragment kinds
	Ftext, Fatomic, Fspan: con iota;

	Frag: adt {
		kind:	int;
		x, y, w, h:	int;	# relative to the containing box's border box
		base:	int;		# Ftext: baseline y
		box:	cyclic ref Box;	# the text run, atomic box, or (Fspan) inline box
		text:	string;
		face:	ref Fonts->Typeface;
		first, last:	int;	# Fspan: this is the box's first/last fragment
		deco:	cyclic list of ref Deco;	# Ftext: its text decorations, the outermost box's first
		level:	int;		# bidi embedding level (odd: right to left)
		tls:	int;		# Ftext: the letter spacing after its last character, trimmed at a line's end
		hang:	int;		# Ftext: hanging punctuation, 1 an opening mark at the first line's start, 2 a closing one at the last line's end
		fx:	real;		# Ftext, Fatomic: where on the line it starts less x, a fraction of a pixel
		wfx:	real;		# Ftext, Fatomic: the same of where the line's run of glyphs begins: its glyphs (an atomic's text) go fx-wfx past x, rounded once (fonts' drawat)
		fw:	real;		# Ftext: its width unrounded, as w was when set
		jx:	int;		# how far justification moved it, in 1/1024 px (a block ellipsis takes it back)
		hy:	int;		# Ftext: the hyphen of a word broken here, no character of the text
	};

	build:	fn(d: ref Dom->Doc, c: ref Style->Computed): ref Box;
	lay:	fn(root: ref Box, width, height: int);
	# paint draws no canvas: what is behind shows (a frame's document)
	onnothing:	fn(yes: int);
	# the window's scrollbars, if root's style is given them: the page
	# scrolled to at in dst, which is all of the window
	viewbars:	fn(root: ref Box, c: ref Style->Computed, dst: ref Draw->Image, at: Draw->Point);
	paint:	fn(root: ref Box, dst: ref Draw->Image, origin: Draw->Point, clip: Draw->Rect);
	height:	fn(root: ref Box): int;		# the page's height, for scrolling
	leftof:	fn(root: ref Box): int;	# and how far to the left of where it starts (0 or less): a right-to-left page's
	topof:	fn(root: ref Box): int;	# and up, where its lines begin at the bottom
	width:	fn(root: ref Box): (int, int);	# how far it reaches across, and whether the user may scroll there (overflow-x: hidden on the root: only its scripts)
	pinned:	fn(root: ref Box): int;		# 1 if a box stays where it is in the window as the page scrolls (fixed, sticky)
	# the viewport's sticky boxes where the page scrolled to x, y shows them,
	# for measuring; and put back as laid out
	stickscroll:	fn(x, y: int);
	unstick:	fn();
	# text by its nodes, (text node, from, to) or (element, 0, 0) for a
	# replaced one: where it is drawn, a rectangle a line; and painted
	# selected by the next paint (nil: none)
	slideto:	fn(b: ref Box, x: int): string;	# the value of the slider b at x in its border box
	listrows:	fn(d: ref Dom->Doc, n: int): int;	# the rows of a select shown as a list box, 0 for one that drops down
	transform:	fn(s: string, t: int, first: int, lang: string): string;	# text-transform t of s, first: its first letter begins a word
	brrect:	fn(b: ref Box): (int, Draw->Rect);	# where a <br> is in its line, 0 where it ends none
	textrects:	fn(root: ref Box, d: ref Dom->Doc, l: array of (int, int, int)): list of Draw->Rect;
	caretat:	fn(root: ref Box, d: ref Dom->Doc, st: ref Style->St, n, o: int): (int, Draw->Rect);	# where the caret of what is edited is drawn, before offset o of text node n (or before or in element n): 0 nowhere; 1 the character there highlighted ("caret"); 2 the rectangle, in caretcolour
	caretpaint:	fn(dst: ref Draw->Image, r: Draw->Rect, st: ref Style->St);
	setsel:	fn(root: ref Box, d: ref Dom->Doc, l: list of (string, array of (int, int, int)));	# what is highlighted, the lowest first: "highlight(name)", "target-text", "selection", each with its text
	scrolledto:	fn(p: Draw->Point, w, h: int);	# where the document is scrolled to and how much shows, for boxat, until it is next painted
	boxat:	fn(root: ref Box, p: Draw->Point): (int, ref Box);	# node and box under p
	passhit:	fn(on: int);	# boxat passes over what it last gave, and what it was told to before (0: over nothing)
	hitoff:	fn(): Draw->Point;	# where the last replaced box boxat found has the point, from its border box's corner
	boxes:	fn(root: ref Box, n: int): list of ref Box;	# the boxes node n generated
	scrollkey:	fn(b: ref Box): int;	# what setscrolls names b by: its node, or below 0 for a pseudo-element's
	# the axes (1 across, 2 down) on which n, fixed, moves with the page for its anchor's sake
	pagefollows:	fn(n: int): int;
	incolumns:	fn(b: ref Box, r: Draw->Rect): list of Draw->Rect;	# where r of b's (in the flow: the sums of the boxes' places) is shown by the columns b is in, a piece a column
	discard:	fn(old, new: ref Box);	# the tree a build replaced (new: what replaced it, nil for none), cut loose so that it is freed now
	forgetdoc:	fn(d: ref Dom->Doc);	# a document shown no more: what was kept of it (its boxes for reuse, its words) let go
	dump:	fn(root: ref Box): string;
	# scroll containers' offsets: (node, x, y) for the next lay(), kept
	# by the page; scrollto moves one now, clamped (-1s: not a scroll
	# container); scrollof says where one is (x, y), its client size and
	# its scroll size (CSSOM View's scrollWidth and scrollHeight)
	setscrolls:	fn(l: list of (int, int, int));
	setcolstate:	fn(a: array of int);	# scrollstate's last answer: whether a column's marker or an element's is a group's current one
	# for print (Print): the trees built from now on are for pages with
	# areas w wide and hs high, the last of hs for all after (nil: for a
	# window); where page k's area is then, and the name of the page each is
	paged:	fn(w, first: int, hs: array of int);
	pageat:	fn(root: ref Box, k: int): Draw->Point;
	pagepart:	fn(on: int, at: Draw->Point);	# while on, the canvas's background images are placed as if the root were at at, not where paint is told; 2: nothing but the canvas's background is painted
	pagenames:	fn(root: ref Box): array of string;
	canvas:	fn(w, h: int): ref Draw->Image;	# a picture with nothing on it
	setpins:	fn(l: list of (int, int));	# scrollers (scrollkey; 0 the viewport) last scrolled to show a node, or column -1-n: its marker is the current one
	colfirst:	fn(root: ref Box, n, i: int): int;	# the first element that begins in column i of n's box, or after it
	markeract:	fn(root: ref Box, c: ref Style->Computed, b: ref Box, vx, vy: int): (int, ref Box, int, int, int);	# what a click on b does, if it is a scroll marker or a scroll button (1): scrolls box (nil: the page) to x, y, for setpins' node (0: a button)
	scrollto:	fn(b: ref Box, x, y: int): (int, int);
	fsaspect:	fn(st: ref Style->St): real;	# font-size-adjust's number, of its font where it is from-font
	anchframe:	fn();	# a frame has been shown: the fallbacks its boxes fitted by are the ones they keep to (Anchor Position 1)
	anchtries:	fn(): int;	# whether any box of the last layout has fallbacks
	isfixedcb:	fn(st: ref Style->St): int;	# whether a box of it holds the fixed boxes in it
	markersize:	fn(b: ref Box): (int, int);	# what an outside marker takes, -1 where it is nothing
	widthfrac:	fn(b: ref Box): real;	# the fraction of a pixel b's width was rounded by
	areaof:	fn(b: ref Box): (int, int, int, int);	# any box's client size (its padding box) and scroll size (that and what overflows it)
	pagematrix:	fn(b: ref Box): array of real;	# from b's border box to the page as the transforms on it and around it have it: a b c d e f, or nil
	interrect:	fn(b: ref Box, given: ref Draw->Rect, root: ref Box, m, sm: array of real): (int, Draw->Rect, Draw->Rect, Draw->Rect);	# what an intersection observer sees of b's border box (or of given, in it) from root's (nil: the page): 1, it is not clipped away, and 2, root is round it; the box; what is not clipped; root's rectangle.  m and sm: root's margins and its scrollers' inside, pixels and percent of each side, from the top round
	splits:	fn(root: ref Box, n: int): list of ref Box;	# an inline element with blocks in it: its pieces and those blocks, in order; nil for any other
	seenrect:	fn(b: ref Box): (int, Draw->Rect);	# b's border box on the page as the transforms on it and around it show it; 0: there are none
	clockwise:	fn(b: ref Box): int;	# whether b, a vertical flow's own box (orth), is painted turned clockwise (all but sideways-lr's)
	toframe:	fn(b: ref Box, x, y, back: int): (int, int);	# a scroll offset on the page as b's frame has it (a vertical flow's is turned); back: the other way
	scrollof:	fn(b: ref Box): (int, int, int, int, int, int);
	# state only a layout knows, by node, for Style->setstate: current
	# scroll targets, the ways a scroller with buttons can be scrolled
	snapping:	fn(on: int);	# whether a layout leaves its scrollers at their snap positions: not one made while they are being scrolled
	snapto:	fn(b: ref Box, x, y, dx, dy: int): (int, int);	# where a scroller scrolled to x, y comes to rest (Scroll Snap 1): scrolled there; dx, dy the way a person was scrolling it, 0 for none
	settouched:	fn(l: list of int);	# the scrollers (their keys, 0 the page) a person or a script has scrolled: not taken to their scroll-initial-target
	autoscrolls:	fn(): list of (int, int, int);	# where the last layout left those it scrolls itself, to snap or to a scroll-initial-target, by key; (0, x, y), first if any, the page's target
	anchused:	fn(d: ref Dom->Doc): list of int;	# the elements layouts of it have placed others by
	snappaging:	fn(on: int);	# scrolled by a page: to the last snap position no further than that, if there is one
	snapdest:	fn(b, k: ref Box, x, y, dx, dy: int): (int, int);	# where snapfor would have it, left where it is
	snapview:	fn(root: ref Box, x, y, dx, dy, w, h, stay: int): (int, int);	# where the window, w by h, scrolled to x, y comes to rest; stay: it was there, and goes with what it was snapped to
	snaptargets:	fn(d: ref Dom->Doc): list of (int, int, int);	# what each scroller of d's is snapped to, across and down: scrollkeys, 0 the viewport or nothing
	snapfor:	fn(b, k: ref Box, x, y, dx, dy: int): (int, int);	# the same, scrolled to show k, which it snaps to if k has a snap position
	scrollmargins:	fn(b: ref Box): (int, int, int, int);	# scroll-margin: top, right, bottom, left
	scrollpads:	fn(st: ref Style->St, w, h: int): (int, int, int, int);	# scroll-padding of a scrollport w by h, the same
	# where the scroll-driven animations that asked are, the page
	# scrolled to vx, vy in the window: those whose timeline is active
	# the timeline an ask names: scroll or view, its scroller's node (0: the
	# viewport) and axis, its subject's node, its insets, where it is (0 to 1, ""
	# if nowhere), the range asked for in it, and the subject's offsets
	timelineof:	fn(root: ref Box, ask: ref Style->Tlask, vx, vy: int): string;
	timelines:	fn(root: ref Box, asks: list of ref Style->Tlask, vx, vy: int): list of ref Style->Tltime;
	scrollstate:	fn(root: ref Box, c: ref Style->Computed, vx, vy: int): array of int;	# the page scrolled to vx, vy in the window: by node, then again by node what @container asks of a box (Style->CSstuck ...)
	# a grid's grid-template-columns (cols) or -rows as getComputedStyle
	# gives it, in CSS px at dpr device px each; nil for no grid laid out
	gridlisting:	fn(b: ref Box, cols: int, dpr: real): string;
	# whether build gives back boxes kept from the last build of the same
	# document where nothing under them changed (on unless set off)
	setunskip:	fn(on: int);	# whether build makes the boxes content-visibility: hidden skips too, for a script that asks where they would be
	setreuse:	fn(on: int);	# "kind node x y w h" per box, indented
};
