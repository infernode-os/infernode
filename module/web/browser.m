#
# browser.m - a browsing session: the page being shown, how it got
# there, and what can be done to it.
#
# A Session is what a browser window is, without the window: history,
# navigation, form state, and the views of the page that a reader who
# is not looking at pixels wants (its text, links and form fields).
# The Tk front end and /mnt/charon (charonfs) are both clients of one.
#
# Navigation is asynchronous: open() starts a load and returns, and
# the session announces "loading <url>", then "shown <url>" once the
# document is laid out, "update <got> <of>" as its images arrive and
# it is laid out again with them, and "done <url>" (or "error <msg>")
# to its listeners.  A page with scripts says "loaded" once they have
# run and its window's load event has been dispatched; a change they
# make after says "update".  A newer navigation supersedes one still
# loading.
#
# Form state is the document: setting a field changes its value,
# checked or selected attribute (or a textarea's text), and the page
# restyles and relays out.
#
Browser: module
{
	PATH:	con "/dis/lib/web/browser.dis";

	init:	fn(d: ref Draw->Display): string;
	maxtask:	int;	# how long a task of a page's scripts may run, in ms (0: half a minute)
	pagemod:	fn(): Page;	# the Page its sessions' pages are of, for Print
	# what this process spawns from here on is refused memory past seven
	# eighths of a pool (prog(3))
	markrestricted:	fn();

	Link: adt {
		node:	int;
		url:	string;	# absolute
		text:	string;
	};

	Field: adt {
		form:	int;	# 1.. in document order; 0 for a control in no form
		node:	int;
		kind:	string;	# text, password, checkbox, radio, submit, select, textarea, ...
		name:	string;
		value:	string;
		checked:	int;	# checkbox, radio
		options:	list of (string, string, int);	# select: (value, label, selected)
		disabled:	int;	# it, or a fieldset it is in: not focused, set or submitted
		readonly:	int;	# a text field shown, not typed into
		multiple:	int;	# a select that takes several choices (its kind shown select-multiple)
		label:	string;	# its name as a person reads it: its label, aria-label, title or placeholder
		secret:	int;	# signin filled it: its value is shown masked, whatever its kind now is
	};

	Finger: adt {	# a finger on the page
		id:	int;	# the caller's number for it
		s:	ref Session;	# the page it came down on, s or a frame's in it
		node:	int;
		dx, dy:	int;	# from a place in the view to one in that page's own view
		x, y:	int;	# where it came down in the view, and where what it scrolls was last brought up to
		lx, ly:	int;
		strayed:	int;	# too far for a tap
	};
	Grip: adt {	# an element held by its resize corner
		pg:	ref Page->Pg;
		node:	int;
		x, y:	int;	# where it was taken
		w, h:	int;	# what its width and height were then
		ways:	int;	# 1 across, 2 down
		style:	string;	# its style attribute then
		moved:	int;
	};

	# One of a page's frames, a session of its own within the page's
	Frame: adt {
		node:	int;	# its element
		s:	ref Session;
		src:	string;	# what the element said it shows when it was last sent there
		img:	ref Draw->Image;	# what it shows
		dirty:	int;	# it has changed since
		x, y:	int;	# where on the page, as last painted
		blank:	int;	# its page is its parent's scripts': made with nothing in it
		id:	int;	# its number for them (hframe), and whether they hold it for this task
		held:	int;
		gen:	int;	# its document's then
		lazy:	int;	# loading=lazy, and not come near the view: not sent there yet
		nothing:	int;	# what it was last sent to had no page (Page->NOCONTENT)
	};

	Session: adt {
		pg:	ref Page->Pg;	# nil until something has loaded
		url:	string;
		title:	string;
		status:	string;	# "", "loading <url>", "loading images <url>", "done", "error <msg>"
		back, fwd:	list of (string, Draw->Point, int, string);	# the pages before and after, each with where its view was, its document and its script's state
		width, height:	int;
		scroll:	int;	# where the last navigation asks the view to be (a #fragment, or where Back left it)
		scrollx:	int;	# and across
		at:	Draw->Point;	# where the view shows the page from (viewing)
		gen:	int;
		want:	ref Page->Want;	# the load under way's
		lk:	chan of int;
		listeners:	list of chan of string;
		over:	int;	# close has been called: it shows no page again
		lkpid:	int;	# the process holding lk (one that died holding it is taken back from)
		hops:	int;	# how many pages Back or Fwd goes (gohistory)
		gate:	int;	# a form posted only with an approval (gateon)
		gatekey:	array of byte;	# the approvals' HMAC key, the session's own
		issued:	list of string;	# approvals given and not yet used
		approvals:	list of (int, string, int);
		filled:	list of int;	# controls signin filled with a secret, on filledpg
		filledpg:	ref Page->Pg;
		filledhost:	string;	# the host whose key it was
		chosen:	list of (int, string);	# file inputs set to a file of Uploads (node, name), on chosenpg
		chosenpg:	ref Page->Pg;
		fetching:	int;	# image fetches under way (a load waits for them)
		wheeled:	int;	# wheel turns so far; the last box they scrolled, and from where: it snaps once they stop
		wheelbox:	(int, int, int);
		pressed:	int;	# the select press dropped the list of, the click of it still to come
		held:	ref Grip;	# the resize corner the button went down on, until it comes up
		clicked:	ref Draw->Point;	# where on the page the click under way is; nil: the node's own corner
		docid:	int;	# the document shown, in back and fwd; what its scripts left with its entry, and how far they had counted (Js's history)
		state:	string;
		hseq:	int;
		manual:	int;	# scrollRestoration
		frames:	list of ref Frame;	# its page's
		parent:	ref Session;	# a frame's: the session of the page it is in, and its element there
		pnode:	int;
		srcdoc:	string;	# what about:srcdoc is
		hoverf:	ref Session;	# the frame the pointer is in, the one the button went down in, and the one keys go to
		pressf:	ref Session;
		keyf:	ref Session;
		navat:	int;	# when it last went somewhere, among the window's
		made:	ref Page->Pg;	# a frame's, that one of its page's own words (srcdoc, about:blank)
		box:	string;	# a frame's sandbox as it was sent to what it shows: its words, " " first; nil: none
		nextbox:	string;	# and to what it is being sent to
		runs:	ref Page->Pg;	# a frame's page whose scripts its page's run
		fingers:	list of ref Finger;	# on it now
		placed:	int;	# a script's move within the page: the view is there already
	# what each process's command carries while it runs: pid, approval, the person's own act

		new:	fn(width, height: int): ref Session;
		open:	fn(s: self ref Session, url: string);
		# data as the page at url, now: an editor's preview of a
		# file, or a document a program made.  No history is kept
		# for a page shown again at the same URL, and the view stays
		# where it was (scroll is not reset).
		show:	fn(s: self ref Session, data: array of byte, ctype, url: string): string;
		goback:	fn(s: self ref Session): string;
		goforward:	fn(s: self ref Session): string;
		# n pages back (n < 0) or forward (n > 0) in one step: only
		# the page gone to is loaded, as a history menu wants
		gohistory:	fn(s: self ref Session, n: int): string;
		reload:	fn(s: self ref Session);
		stop:	fn(s: self ref Session);
		letgo:	fn(s: self ref Session);	# for a caller that catches what one of these raised
		close:	fn(s: self ref Session);	# stopped, and its page let go: done with
		# show the page from y down: the view a window has follows
		# (its listeners hear "scroll y", "scroll y x" if x is not 0)
		scrollto:	fn(s: self ref Session, x, y: int);
		# the view shows the page from y down: kept with the page when
		# it is left, so Back and Fwd come back to it there
		viewing:	fn(s: self ref Session, x, y: int);
		resize:	fn(s: self ref Session, width, height: int);
		zoom:	fn(s: self ref Session, dpr: real): real;	# device pixels to the CSS px, this page and the next: the ratio taken (0 or less: asked, not changed)
		listen:	fn(s: self ref Session): chan of string;
		unlisten:	fn(s: self ref Session, c: chan of string);

		text:	fn(s: self ref Session): string;	# one block per line: what a person sees
		# the text on the page that is not seen, a block a line:
		# why, a tab, the text.  Why is "visibility", "opacity 0",
		# "clipped" (to a pixel), "off the page", "no size",
		# "transparent" or "background colour"
		hidden:	fn(s: self ref Session): string;
		links:	fn(s: self ref Session): array of ref Link;
		fields:	fn(s: self ref Session): array of ref Field;
		find:	fn(s: self ref Session, what: string): string;	# lines of text() containing it
		set:	fn(s: self ref Session, node: int, value: string): string;
		submit:	fn(s: self ref Session, form, submitter: int): string;
		# What a command ("submit form [node]" or "click node") would
		# send by POST, a line each: the method and URL, the encoding,
		# each field (a password's value masked), then "approval T".
		# "" when it would post nothing.  Once gated (gateon, which is
		# not undone), a form is posted only by the command whose
		# approval names that request exactly, once (approve).
		request:	fn(s: self ref Session, cmd: string): string;
		gateon:	fn(s: self ref Session);
		approve:	fn(s: self ref Session, approval: string);	# this process's command's (nil: it is done)
		byperson:	fn(s: self ref Session);
		# Fill a sign-in form from factotum: the key proto=pass
		# service=web dom=<the page's host> (and user=, if given),
		# its user into the field before the password, if there is
		# one, and its password.  Only on an https page whose form
		# posts over https to the same host; a form holding the
		# password is then sent only so.  The files never show it.
		signin:	fn(s: self ref Session, form: int, user: string): string;	# this process's command is the person's, at the window: no approval asked
		follow:	fn(s: self ref Session, n: int): string;	# links()[n-1]
		click:	fn(s: self ref Session, node: int): string;	# a link, button or control; an image not yet loaded (Page's images click)
		images:	fn(s: self ref Session);	# load every image the page has, whatever the setting
		# change one of the engine's settings ("images click"), and the
		# page with it: images on loads what it lacks, fonts loads it
		# again, effects draws it again
		configure:	fn(s: self ref Session, line: string): string;
		press:	fn(s: self ref Session, x, y: int);	# a button went down there (x below 0: came up): the page's :active rules, and a select of the page's own look drops its list down; clickat does the rest
		oncorner:	fn(s: self ref Session, x, y: int): int;	# whether that is the corner an element is resized by
		drag:	fn(s: self ref Session, x, y: int): int;	# the pointer is there, the button down since press: 1 if it went down on the corner of an element with resize, which is as large as that now
		hover:	fn(s: self ref Session, x, y: int);	# the pointer is there on the page (x below 0: off it): its :hover rules and its scripts' mouse events; "update" if it is to be drawn again
		# finger id (any number of the caller's) at a point of the page:
		# how 0 it came down, 1 it moved, 2 it was lifted, 3 it was
		# taken away.  The page's scripts have it as a pointer and as
		# a touch; one they do not take for themselves scrolls the
		# page as it moves and, lifted where it came down, clicks
		touch:	fn(s: self ref Session, how, id, x, y: int);
		# another button of the mouse (1 the middle one, 2 the right)
		# went down there (how 1) or came up (0): its scripts' alone.  1
		# if the page has it for its own (a menu in place of the browser's)
		button:	fn(s: self ref Session, how, button, x, y: int): int;
		wheel:	fn(s: self ref Session, x, y, dx, dy: int): int;	# scroll by dx, dy what scrolls at a point of the page (a box with overflow: auto or scroll, and room that way): 1, or 0 if it is for the page
		nodeat:	fn(s: self ref Session, x, y: int): int;	# page coordinates
		# the page at a point of the page, a frame's within it or its
		# own, and where that page's 0, 0 is on this one
		within:	fn(s: self ref Session, x, y: int): (ref Session, Draw->Point);
		clickat:	fn(s: self ref Session, x, y: int): string;	# click what is there: a ::scroll-marker or ::scroll-button, or as click does the node
		key:	fn(s: self ref Session, k, how: int): int;	# key k (a character, or a rune of keyboard.h's) typed at what has the page's focus, where its scripts are on: it types, edits, moves the caret and the focus (js(2)'s Key has how); 1 if it was taken
		escape:	fn(s: self ref Session): int;	# an element of the page's that has the whole view gives it back: 1, or 0 if there is none
		# the viewport drawn into dst; 0, dst untouched, when a page's
		# script holds the page (the window keeps what it shows: the
		# session says "update" when the script is done)
		paint:	fn(s: self ref Session, dst: ref Draw->Image, scroll: Draw->Point): int;
		# the pictures that move, in the part of the page view shows,
		# brought up to now: what of view is to be painted again, and
		# how many ms until some of it is next (-1: nothing moves)
		advance:	fn(s: self ref Session, view: Draw->Rect): (Draw->Rect, int);
		boxof:	fn(s: self ref Session, n: int): (int, Draw->Rect);	# node n's first border box, page coordinates
		boxes:	fn(s: self ref Session, n: int): list of ref Layout->Box;	# node n's boxes: the engine's own Layout asked, under its lock (another instance of it has another's)
		linkat:	fn(s: self ref Session, x, y: int): string;	# the URL of the link under a point
		findat:	fn(s: self ref Session, what: string, after: int): (int, Draw->Rect);	# next text match below y=after
		# the page's text from p0 to p1 (page coordinates, either order)
		# and the rectangles it is drawn in, for a highlight; words, whole
		# words at either end (p0 == p1: the word at it); every: all of it
		selection:	fn(s: self ref Session, p0, p1: Draw->Point, words, every: int): (string, list of Draw->Rect);
		pageheight:	fn(s: self ref Session): int;
		# how wide the page is, for a view to scroll across it: the
		# session's own width where nothing is past that, or the page
		# keeps the user from it (overflow-x: hidden)
		pagetop:	fn(s: self ref Session): int;	# how far above where it starts one goes whose lines begin at the bottom (0 or less)
		pageleft:	fn(s: self ref Session): int;	# how far left of where it starts a right-to-left page goes (0 or less)
		pagewidth:	fn(s: self ref Session): int;
		pinned:	fn(s: self ref Session): int;	# a box of the page stays put in the window as it scrolls
		dom:	fn(s: self ref Session, n: int, what: string): (string, string);	# tag attrs text style box children
	};

	# device pixels to the CSS px, for pages made from now on
	# (Page->scale): what scripts see of the page is in CSS px still
	scale:	fn(r: real);

	# the engine's settings (Page->setting and the rest, for the page
	# module this one uses)
	setting:	fn(name: string): string;
	settings:	fn(): string;
	savesettings:	fn(): string;

	resolve:	fn(base, rel: string): string;
	linkstext:	fn(l: array of ref Link): string;	# "n url text" lines; url "-" for a control only a script acts on
	fieldstext:	fn(f: array of ref Field): string;	# "form node kind name value [checked]" lines
};
