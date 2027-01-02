#
# page.m - a web page: fetched, parsed, styled, laid out, painted.
#
# The pipeline glued together.  open() fetches a document and what it
# needs (style sheets, @imports, images), and lays it out for a
# viewport; paint() draws any part of it.  Fetching goes through
# fetch(): file: and data: URLs directly, http: and https: through
# webfs at /mnt/web, so what a page can reach is what the namespace
# has mounted there.
#
Page: module
{
	PATH:	con "/dis/lib/web/page.dis";
	WEBFS:	con "/mnt/web";
	NOCONTENT:	con "no content";	# the error of a page the server has none of (204, 205): what was shown stays

	init:	fn(d: ref Draw->Display): string;
	motion:	fn(): int;	# style->motion, of the same

	Drawn: adt {
		canvas, gen, npics:	int;
		computed:	ref Style->Computed;
		root:	ref Layout->Box;
		w, h:	int;
	};

	Got: adt {	# what was fetched
		url:	string;
		data:	array of byte;
		ctype:	string;
		err:	string;
		final:	string;	# where it came from, after redirects
	};
	Pg: adt {
		url:	string;		# where it came from, after redirects (<base> changes doc.url only)
		doc:	ref Dom->Doc;
		styles:	ref Style->Styles;
		computed:	ref Style->Computed;
		root:	ref Layout->Box;
		env:	ref Style->Env;
		title:	string;
		width, height:	int;	# viewport
		errors:	list of string;	# what could not be fetched, most recent first
		console:	list of string;	# what its scripts wrote to the console, most recent first
		objects:	list of (int, int, string);	# <object>s that render (see Layout->setobjects)
		pics:	list of ref Pic;	# the images it has, decoded
		asked:	list of string;	# images clicked for, with images click
		allimages:	int;	# every image wanted, whatever the setting
		sheetlist:	array of (string, string, string, int);	# its sheets as last read: (inline text, nil, nil, element) or (nil, url, charset, element)
		sheetkey:	string;	# what sheetlist was read by (Page's sheetkeyof): the same, and so is it
		sheetcache:	list of (string, ref Css->Sheet);	# parsed, by text or url
		# with lazy set, an <img loading=lazy> is wanted only once it is
		# near the view, whose top is at view (a browser's, not a
		# document laid out whole); sent: what has been sent for
		lazy:	int;	# 2: of none is it near (a frame that is not shown)
		view:	int;
		sent:	list of string;
		state:	array of int;	# scroll targets current and scrollers' buttons enabled, by node, as last laid out (Style->setstate)
		cqs:	array of (int, int);	# its query containers' sizes, by node, as last laid out (Style->setcontainers)
		closed:	int;	# close has been called: nothing is laid out again, and nothing of it kept
		scrolls:	list of (int, int, int);	# its scroll containers' offsets, by node, in pixels (Layout->setscrolls)
		fonts:	int;	# its set of downloaded faces (Fonts->useset)
		fontkeys:	list of string;	# the @font-face rules those are of, the last first
		sel:	array of (int, int, int);	# the text its scripts have selected: (text node, from, to), or (element, 0, 0) for an image
		pins:	list of (int, int);	# its scrollers last scrolled to show a node (Layout->setpins)
		vx, vy:	int;	# where the window has it scrolled to
		hls:	list of (string, array of (int, int, int));	# its scripts' highlights, the lowest first
		tts:	array of (int, int, int);	# the text its URL's text fragments name
		caret:	(int, int);	# where its scripts have the caret, in what is edited: (text node or element, offset); 0 none
		inframe:	int;	# it is a frame's: painted on no canvas of its own
		exts:	list of (string, string);	# what its SVG <use>s draw from other documents: by address, as markup
		bitmaps:	list of (int, ref Draw->Image);	# what its canvases show, by the number in \0bitmap (Canvas; browser.b's)

		asks:	list of ref Style->Tlask;	# its scroll-driven animations, and where they are as last laid out (Style->settimes)
		times:	list of ref Style->Tltime;
		wx, wy:	int;	# where its window shows it, as it last said
		drawn:	ref Drawn;	# a canvas's children as last laid out to be drawn on it
		timed:	int;	# its scripts keep its animations' times (Style->settimed)
		styled:	ref Style->Computed;	# computed, as last made, whatever is to be made again
		shift:	int;	# how much further down that is to be, for what is in view to stay there (Scrollanchor)
		askedst:	list of (int, ref Style->St);	# styles stylefor gave a script since the page was last styled: what a change begins from
		undrawn:	int;	# its inline svgs and filters are to be drawn, at its next paint
		animated:	int;	# styled while no script kept its animations' times, and it has some
		smilnow:	real;	# the time last told by smiltick; 0 for none
		dirs:	list of (int, int);	# which ways each scroller (a node; 0 the page) was last scrolled by an amount: sides, as Style->CSscrolled has them
		boxasked:	int;	# its styles ask what state a scroller is in (@container scroll-state())
		wheeling:	int;	# being scrolled by a person's wheel (1), or on its way to where a script has it go (2): what it is laid out again for meanwhile does not snap it
		shiftx:	int;	# as shift, across
		touched:	list of int;	# its scrollers a person or a script has scrolled (Layout->settouched)
		autos:	list of (int, int, int);	# Layout->autoscrolls, or where scrolled since
		automoved:	list of int;	# those a layout has scrolled, for its scripts to be told
		live:	int;	# its frames are pages of their own (Browser's), but for those in stills, which are pictures made here
		stills:	list of int;
		ctype:	string;	# what its server, or what made it, said it is
		owed:	list of string;	# sheets its scripts' name space was refused (bring)
		brought:	list of ref Got;	# and what the browser had of them
		bringing:	int;
		later:	int;	# its scripts run: a sheet they put in is owed, not waited for with the page held
		had:	list of string;	# the sheets its scripts have had: fetched as they are wanted all the same
		linktexts:	list of (string, array of byte, string);	# its own linked sheets, by the key of sheetcache, as they came, and the charset said
		whole:	ref Layout->Box;	# as root, with what content-visibility: hidden skips, as last asked about (unskip)
		skipped:	ref Layout->Box;	# root, while whole is in its place
		wholegen:	int;	# the document's gen whole is of
		coming:	list of string;	# sheets a script of its is fetching: not sent for again (here)

		relayout:	fn(p: self ref Pg, width, height: int);
		close:	fn(p: self ref Pg);	# done with: what it alone holds (its web fonts) is let go
		linktext:	fn(p: self ref Pg, n: int, url: string): (int, string);	# the sheet link n has brought (0: an @import's, at url), if the page may read it
		starts:	fn(p: self ref Pg): int;	# as its scripts begin: whether it is to be styled afresh
		update:	fn(p: self ref Pg);	# restyle and relayout after the document changed
		scrolled:	fn(p: self ref Pg);	# a scroller was scrolled: styled again if its state changed (:target-current)
		restyle:	fn(p: self ref Pg);	# restyle only (computed styles for a script), the layout as it was
		custom:	fn(p: self ref Pg, st: ref Style->St, name: string, what: int): string;	# its custom property's text ('t'), as registered its syntax ('s'), the names of those registered it has ('n')
		stylefor:	fn(p: self ref Pg, n: int): ref Style->St;	# element n's computed style as the document now is (its sheets read again), restyling nothing else
		moved:	fn(p: self ref Pg): list of string;	# style->moved and style->mixes, of the Style its styles are made by
		timeline:	fn(p: self ref Pg, n: int, what, range: string): string;	# layout->timelineof, as it is scrolled now
		underlying:	fn(p: self ref Pg, n: int, pse, pn: string): string;	# style->underlying
		refused:	fn(p: self ref Pg, n: int, what: string);	# a transition of n's told of that is not to be: style->refused
		mixes:	fn(p: self ref Pg, prop, a, b: string): int;
		smiltick:	fn(p: self ref Pg, now: real);	# its SVG animations' clock, in seconds (smil.js): what they animate as it then is
		lengthof:	fn(p: self ref Pg, n: int, v: string): string;	# length v of node n's in pixels, "" what is none
		pathabs:	fn(p: self ref Pg, s: string): string;	# a path's data with every place from the origin
		smilvalue:	fn(p: self ref Pg, n: int, attr: string, now: real): (int, string);	# n's attribute as its SVG animations have it at now, if any does
		transformof:	fn(p: self ref Pg, n: int): string;	# n's transform as its functions, "" for a matrix alone
		unshown:	fn(p: self ref Pg, n: int): ref Style->St;	# stylefor's, of what is in something not shown too
		unskip:	fn(p: self ref Pg, n: int): int;	# node n's place is asked for: root is whole till reskip, if n is skipped
		reskip:	fn(p: self ref Pg);
		skips:	fn(p: self ref Pg, n: int): int;	# whether it is: 1 in what is hidden, 2 in what is far from the view
		cisautos:	fn(p: self ref Pg): int;	# Style->cisautos
		density:	fn(p: self ref Pg, n: int): real;	# an img's image's pixels to the px
		sized:	fn(p: self ref Pg): int;	# whether the styles just asked for are by a container's size, which a layout is to say
		pseudoof:	fn(p: self ref Pg, n: int, which: string): ref Style->St;	# its pseudo-element's style, a box or none
		declared:	fn(p: self ref Pg, n: int, pse: string, names: list of string, inh: int): (string, string);	# style->declared, of its sheets as they are
		press:	fn(p: self ref Pg, n: int): int;	# as hover, a button held down on it (:active)
		hover:	fn(p: self ref Pg, n: int): int;	# the pointer is over node n (0: none); whether the page is to be laid out again (update) for it
		bring:	fn(p: self ref Pg): int;	# the sheets owed, fetched by who may; whether there were any
		here:	fn(p: self ref Pg, g: ref Got);	# one of them has come, or will not
		target:	fn(p: self ref Pg, fragment: string): int;	# make the element a #fragment names the :target; its y, -1 where it is nowhere
		paint:	fn(p: self ref Pg, dst: ref Draw->Image, scroll: Draw->Point);
		# its pictures that move: the elements showing one (0: as a
		# background); and those that show on one of the elements given
		# moved on to the time now: the elements whose picture changed,
		# and ms until the next does (-1: none will)
		moves:	fn(p: self ref Pg): int;	# whether it has any
		moving:	fn(p: self ref Pg): list of int;
		animate:	fn(p: self ref Pg, on: list of int, now: int): (list of int, int);
		svgbox:	fn(p: self ref Pg, n: int): array of real;	# getBBox's x, y, width, height; nil: not drawn
		svgrefbox:	fn(p: self ref Pg, n: int, st: ref Style->St): array of real;
		nodesat:	fn(p: self ref Pg, x, y: int): list of int;	# all of them there, the topmost first
		nodeat:	fn(p: self ref Pg, x, y: int): int;	# the node under a point of the page: a shape, in an inline svg
		pageheight:	fn(p: self ref Pg): int;
		pageleft:	fn(p: self ref Pg): int;	# Layout->leftof
		pagetop:	fn(p: self ref Pg): int;	# Layout->topof
		pagewidth:	fn(p: self ref Pg): (int, int);	# Layout->width
		pinned:	fn(p: self ref Pg): int;	# a box in it stays put in the window as it scrolls
		# what layout finds in the page, under the lock its layouts take
		# (Layout keeps the document it reads in a global: asked of one
		# page while another was laid out, it read the other's nodes)
		take, give:	fn(p: self ref Pg);	# that lock, for more than one question at once, and done with it
		boxat:	fn(p: self ref Pg, pt: Draw->Point): int;	# the node drawn at pt, or 0
		scrollof:	fn(p: self ref Pg, b: ref Layout->Box): (int, int, int, int, int, int);	# Layout's, of a box of this page
		scrollto:	fn(p: self ref Pg, b: ref Layout->Box, x, y: int): (int, int);
		boxes:	fn(p: self ref Pg, n: int): list of ref Layout->Box;	# node n's boxes
		# progressively: the URLs of images it shows and has not got,
		# then those that have come, laid out with them
		objstate:	fn(p: self ref Pg, n: int): int;	# an object's or embed's data: 0 awaited, 1 shown, 2 not to be, 3 a document's frame
		wanted:	fn(p: self ref Pg): list of string;
		# the size, in pixels, each of urls is shown at where the layout
		# already gives its box one (its width and height, or either):
		# the largest over its boxes; urls whose boxes have none are left out
		shown:	fn(p: self ref Pg, urls: list of string): list of (string, int, int);
		install:	fn(p: self ref Pg, pics: list of ref Pic);
		frames:	fn(p: self ref Pg);	# fetch and draw its <iframe>s
		# with images click: the URLs of the images shown where node n's
		# image is (it and any it overlays) that have not come, wanted
		# from now on; nil if n shows none to get
		want:	fn(p: self ref Pg, n: int): list of string;
		wantall:	fn(p: self ref Pg);	# every image wanted, as with images on
	};

	# The engine's settings, for everything that uses it (Charon,
	# Xenith's Render), one line each as Charon's ctl takes them:
	#	images on | click	click: an image loads when clicked; data:
	#				and file: images, which cost no fetch, always do
	#	fonts web | system	system: no @font-face fonts are fetched
	#	effects on | off	off: no shadows or filters are drawn
	#	scrollbars on | off	off: the window has no scroll bar drawn in it, whatever its page says of one (a picture of a page)
	#	scripts on | off	on: a page's scripts run, each page's in a
	#				realm confined to the network (Browser; jsdom.m)
	# The user's settings file holds the same lines.  It is read when
	# the module starts and again when it has changed, so a setting
	# saved by one program reaches the others.
	SETTINGS:	con "lib/charon/settings";	# in the user's home, /usr/<user>

	# the Layout instance pages are laid out and painted by: what is
	# where on a page (boxat, boxes) is that instance's to say
	layoutmod:	fn(): Layout;
	# Device pixels to the CSS px, for pages made from now on: on a
	# screen of two pixels to the point (Retina), 2, and pages are
	# laid out and drawn twice the size, as sharp. Whoever knows the
	# display says ($displayscale); not a setting, so not saved.
	# A browser's zoom is the same ratio, so it may be below 1
	# (0.25 to 4).
	scale:	fn(r: real);
	dpr:	fn(): real;
	setting:	fn(name: string): string;
	set:	fn(line: string): string;	# "name value"; nil, or what is wrong with it
	settings:	fn(): string;		# every setting, a line each
	save:	fn(): string;		# the settings, into the user's file

	# an image fetched and decoded; img nil and err set if it failed
	Pic: adt {
		url:	string;
		img:	ref Draw->Image;
		svg:	array of byte;	# an SVG image's source, to draw again at another size
		err:	string;
		raw:	ref Draw->Image;	# as stored, when its EXIF orientation turned img; nil if it did not (image-orientation: none)
		nw, nh:	int;		# its natural size; img may hold fewer pixels, at the size it is shown
		data:	array of byte;	# a raster image's encoded bytes, to decode again larger
		ctype:	string;
		src:	array of byte;	# an SVG image's, or some other XML's, as it was fetched
		final:	string;	# where it came from in the end, after redirects; nil: not said
		anim:	ref Animimage->Anim;	# one that moves: its frames, or nil
		frame:	int;	# the one img is
		since:	int;	# when it began (sys->millisec), on its own clock
		seen:	int;	# when it was last moved on
	};

	# Whether a page being loaded is still wanted: its loader's, who
	# clears on when another takes its place.  Loads have the layout in
	# turn, and one no longer wanted gives its up (nil: always wanted).
	# A frame's says who frames it: whose element it is (nil: no frame's),
	# the addresses of the pages it is in, its own first, and the one that
	# asks for this page.
	Want: adt {
		on:	int;
		fp:	ref Pg;
		fe:	int;
		over:	list of string;
		from:	string;
	};

	open:	fn(url: string, width, height: int): (ref Pg, string);
	# a form submission: method "GET" or "POST", body sent with ctype
	request:	fn(url, method, ctype: string, body: array of byte, width, height: int): (ref Pg, string);
	fetchwanted:	fn(p: ref Pg);	# the images it wants, fetched and shown
	mods:	fn(): (Css, Style, Layout);	# those it uses, for what lays out with them (Print)
	# the document and its style sheets, laid out with no images yet;
	# open and request are begin, every image wanted, then frames
	begin:	fn(url, method, ctype: string, body: array of byte, width, height: int): (ref Pg, string);
	# begin, for a page navigated to: what Charon does not show (a PDF)
	# is saved, in $home/Downloads (or /tmp), and plumbed to be opened;
	# the page is one saying where it went
	go:	fn(url, method, ctype: string, body: array of byte, width, height: int, want: ref Want): (ref Pg, string);
	# a document already in hand, as if fetched from url with content type ctype
	parse:	fn(data: array of byte, ctype, url: string, width, height: int): ref Pg;
	picture:	fn(url: string, data: array of byte, ctype, err: string): ref Pic;
	# the same, decoded no smaller than minw by minh where the format can
	# be decoded smaller (a JPEG); 0 by 0 is the screen's width
	picturefor:	fn(url: string, data: array of byte, ctype, err: string, minw, minh: int): ref Pic;
	fetch:	fn(url: string): (array of byte, string, string);	# (data, content type, error)
	# fetch, saying an image will do: image/webp first, as browsers do
	fetchimage:	fn(p: ref Pg, url: string): (array of byte, string, string, string);	# data, content type, error, and where it came from in the end
	# the picture img or svg image n shows, or (n 0) the one at u, for a
	# canvas: its pixels, all of them (an SVG's drawn at w by h, if they
	# are not 0); as stored, where its EXIF orientation turned it; whether
	# p's scripts may read them; and its natural size
	mayread:	fn(from, final: string): int;	# whether the scripts of a page at from may read what came from final
	picpixels:	fn(p: ref Pg, n: int, u: string, w, h, stored: int): (ref Draw->Image, ref Draw->Image, int, int, int, ref Draw->Image);
	# a canvas's text, filters and colours, as element n (0: none) has
	# them under the declarations given (font: ..., filter: ...):
	# nil when one of them is not valid
	canvastext:	fn(p: ref Pg, n: int, decls, s: string, rtl: int): (array of real, string);	# advance, ascent, descent, those of the em box, x-height, font size, then left, top, right, bottom of its ink; its glyphs, a path's d
	drawnboxes:	fn(p: ref Pg, root: ref Layout->Box, n: int): list of ref Layout->Box;	# and node n's boxes in it
	drawnroot:	fn(p: ref Pg, n: int): ref Layout->Box;	# the layout of what is in a canvas that draws elements, if n is
	drawnat:	fn(p: ref Pg, canvas, n: int): array of real;	# where n's border box is in that layout, x, y, w, h, how many of its pixels one of n's is, and the size the bitmap is shown at; nil if it has none
	drawnelement:	fn(p: ref Pg, canvas, n: int, src: array of real): (ref Draw->Image, array of real);	# n, a drawable element in a canvas, painted: what of it src covers (x, y, w, h in its CSS pixels from its border box's corner; nil: its border box, one empty: all it paints near); with its width and height in CSS pixels, how many of the picture's pixels one is, the picture's corner in those, the size the canvas's bitmap is shown at in them, and its mix-blend-mode
	nearview:	fn(p: ref Pg, y, h: int): int;	# whether what is at y, h tall, is near enough the view to be fetched (loading=lazy)
	objectframes:	fn(p: ref Pg);	# those of its objects that show documents marked as frames (Browser's)
	sizeframe:	fn(p: ref Pg, n: int, sub: ref Pg): int;	# p laid out with its frame n as tall as sub, which it shows, if both ask it; whether it was
	canvasfilter:	fn(p: ref Pg, n: int, decls: string): (string, string);	# the filter as Svgdrawn takes it, and the <filter>s it names
	canvascolour:	fn(p: ref Pg, n: int, s: string): (int, int, string);	# ok, RGBA, and as it is written if it is of no old kind
	decodeimage:	fn(data: array of byte, ctype, url: string): ref Draw->Image;
	# whether the document at from may have url loaded, or the browser
	# taken to it: one from the network may not have a file: address or
	# a bare path, which are read from the browser's own name space;
	# from nil (nobody's page asks: the user does) may have anything
	mayload:	fn(from, url: string): int;
};
