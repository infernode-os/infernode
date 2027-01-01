#
# js.m - a JavaScript realm.
#
# Each loaded instance of the module is one realm: its global object,
# built-ins, heap and job queue live in the instance's globals, so a
# host makes another realm by loading the module again.  A realm runs
# on one thread at a time.
#
# A host that shows web pages runs each page's realm with page()
# (which needs web/dom.m included first).  page() runs the realm and returns when the page is closed.  It first
# confines its process (§6.1): a new process group, a namespace that
# holds nothing but the grants, no file descriptors but standard error,
# and no devices.  What the page's scripts can reach is what is granted
# there: /mnt/web, the network, normally.  The document itself is
# shared with the host, which lays it out and draws it; the host's
# functions in Host run on the realm's thread, so they must not need a
# file the confined namespace lacks.
#
# Each task (a script, a timer, an event) runs with the host's lock
# held, so that the host never lays out a document half changed.
#
Js: module
{
	PATH:	con "/dis/lib/js/js.dis";

	# make the realm; nil, or why it could not be made
	init:	fn(): string;

	# run a script, then its jobs: (the completion value shown as
	# a string, nil) or (nil, the uncaught exception shown as a string)
	evalscript:	fn(src, name: string): (string, string);

	# run a module (and those it imports), then the jobs: as evalscript
	evalmodule:	fn(src, url: string): (string, string);

	# how modules are found: from a referrer's URL and a specifier, the
	# module's URL and source, or an error (the default: files)
	setloader:	fn(l: ref fn(referrer, specifier: string): (string, string, string));

	# where print and console output go (the default: standard output)
	setoutput:	fn(out: ref fn(s: string));

	# a host's function, given to the realm's scripts at path from the
	# global object ("print", "System.readUrl"; objects are made as
	# needed): it gets its arguments as strings and returns a string
	deffn:	fn(path: string, f: ref fn(args: array of string): string);

	# call the function path names, with string arguments, then run
	# the jobs: (its value shown as evalscript shows it, nil), or (nil,
	# the exception); (nil, nil) if there is no function there
	callfn:	fn(path: string, args: array of string): (string, string);

	# collect the realm's garbage after every n objects or strings made
	# (0: as usual), to find a value the collector cannot see
	stress:	fn(n: int);

	# sample where the realm is every ms milliseconds (0: stop), and the
	# places most often found, a line each: "count place [native]"
	profile:	fn(ms: int);
	profiled:	fn(n: int): string;

	# a source this long or longer has its nested functions compiled when
	# first called (and their trees let go once parsed); 0: every source
	lazy:	fn(minlen: int);
	# whether a lazy function's body is passed over unparsed until it is
	# called (Jsparse->setskim): 0 no, 1 yes (the default)
	skim:	fn(mode: int);
	# Compile a function to Dis after n calls and loop iterations; -1
	# (as it starts) never.  For scripts trusted as a Limbo program is:
	# it loads the code generator (jsjit.dis), which the engine otherwise
	# has none of.  An engine with a DOM ignores it: a page's scripts are
	# only ever interpreted.
	jit:	fn(n: int);
	# Keeping scripts' code for later realms (Pagecode): 0 not kept,
	# 1 kept (as a page's realm starts, when its host has a Shared),
	# 2 kept, and each function taken from it compiled here too and
	# compared, 3 as 2 for every script of this realm whatever its
	# length, kept by the realm itself (to test with one realm)
	pagecode:	fn(mode: int);
	# scripts and functions taken from what was kept, functions the
	# realm compiled for want of one kept, and (modes 2 and 3)
	# functions whose kept code was not what the realm compiles
	pagecodestats:	fn(): (int, int, int, int);
	jitstats:	fn(): (int, int);	# functions compiled, and made but refused by the verifier

	# give the realm test262's host object, $262
	test262:	fn();

	# a web page's realm: run until the page is closed; nil, or why it failed
	page:	fn(h: ref Host): string;

	Host: adt {
		id:	int;		# the host's name for the page, given to each function
		stress:	int;		# collect after every stress allocations (0: as usual), to test the engine
		profile:	int;	# sample every profile ms and say where the time went (0: no)
		doc:	ref Dom->Doc;
		url:	string;		# the document's address
		events:	chan of ref Event;	# from the host; Quit ends the page
		# (where in the realm's namespace, what is bound there, writable)
		grants:	list of (string, string, int);
		# the directory the realm's namespace is made in: it makes it,
		# and the host removes it when the page is gone.  No other realm
		# has it, another emulator's of the same /tmp included.
		tree:	string;
		# around each task
		lock:	ref fn(id: int);
		unlock:	ref fn(id: int);
		# after a task that changed the document (called unlocked)
		changed:	ref fn(id: int);
		# called with the lock held: the document laid out as it now is
		box:	ref fn(id, n: int): (int, int, int, int, int);	# (shown, x, y, width, height), page coordinates
		computed:	ref fn(id, n: int, prop: string): string;	# a property's computed value
		media:	ref fn(id: int, query: string): int;	# a media query matches
		# selectors: whether node n matches (-1: not a valid selector);
		# the elements under root that match, in document order (one if not all)
		match:	ref fn(id, n: int, sel: string, scope: int): int;	# scope: what :scope is, 0 the root
		select:	ref fn(id, root: int, sel: string, all: int): (int, list of int);
		# markup parsed as the body of a document of its own
		parse:	ref fn(id: int, markup: string, whole: int): ref Dom->Doc;	# whole: a document (2: XML, 3: HTML that runs no scripts), not a body's content (4: of such a document)
		# the page's parse gone on with as a script n writes (html.m's
		# resume): Lresume, and then the others, each answering as it does
		live:	ref fn(id, op, n: int, s: string): int;
		viewport:	ref fn(id: int): (int, int, int, int);	# width, height, scroll x, scroll y
		# element n's scroll container: where it is scrolled to, its
		# client and scroll sizes (x, y, cw, ch, sw, sh); with set, scrolled
		# to x, y first (clamped); -1s when it is not one
		elscroll:	ref fn(id, n, x, y, set: int): (int, int, int, int, int, int);
		# called unlocked
		navigate:	ref fn(id: int, url: string, replace: int, method, ctype: string, body: array of byte);	# method "GET" or "POST" (a form's, with its body)
		scroll:	ref fn(id, x, y: int);	# (this one with the lock held: the view is there when it returns)
		console:	ref fn(id: int, s: string);	# console output, a line at a time
		loaded:	ref fn(id: int);	# the document's scripts run and the window's load event dispatched
		# called with the lock held: element n has the focus (0: none), for :focus and :focus-within
		focus:	ref fn(id, n: int);
		# called with the lock held: element n's image, as the page has
		# it: (0 not come yet, 1 here, 2 failed; its natural width and
		# height in CSS px).  An img's complete, naturalWidth and
		# naturalHeight, and when its load or error event is due.
		image:	ref fn(id, n: int): (int, int, int);
		# called with the lock held: where text is drawn, sel naming it
		# as "node from to ..." (an element with nothing in it, "node 0
		# 0"): x, y, width and height of each piece of a line, page
		# coordinates.  With show, it is the page's selection, drawn as
		# one from now on
		textrects:	ref fn(id: int, sel: string, show: int): array of int;
		# called with the lock held: the element at a point of the page (0 none)
		nodeat:	ref fn(id, x, y: int): int;
		# called with the lock held: element n's border boxes, an
		# inline one's a line each, as box has them: x, y, width, height
		rects:	ref fn(id, n: int): array of int;
		# svg element n's bounding box in its own units, x, y, width
		# and height; nil if it is not drawn
		bbox:	ref fn(id, n: int): array of real;
		# called with the lock held: something of the bitmaps its
		# canvases draw on, by the browser, which has them, says what
		# may be read of them, and has the page's fonts and pictures.
		# (0: it may not be), then what the operation gives: numbers,
		# strings, bytes (browser.b's canvasop)
		canvas:	ref fn(id: int, op: string, a: array of real, s: string, d: array of byte): (int, array of real, array of string, array of byte);
		# the page's workers, each a realm: "new", one for the script at
		# s, its number (0: it may not); "post", s to worker n of this
		# one's, or to what made it (0), an Event.Message there; "end"
		worker:	ref fn(id: int, op: string, n: int, s: string): int;
		inworker:	int;	# this realm is a worker's
		# The scripts every page's realm starts with, compiled: made
		# by the first realm given it (the host makes it empty, once,
		# and gives the same one to every page's realm), and used by
		# the rest in place of parsing and compiling them again.  nil:
		# each realm compiles its own.
		shared:	ref Shared;
		# called unlocked, before a script's request (fetch, an
		# XMLHttpRequest, sendBeacon) that is not a GET or HEAD is
		# sent: nil, or why the host refuses it (a session whose posts
		# wait for approval).  nil function: all are sent.
		maysend:	ref fn(id: int, method, url: string): string;
		# The session's history, called unlocked.  op "": where in it the
		# page is, of how many, and the state it left there.  "push" and
		# "replace": an entry of this document at url with state, n the
		# realm's count of what it has said; "go": n entries on (0: the
		# page again); "manual" and "auto": whether the view stays where
		# it is as entries of the document are gone between
		history:	ref fn(id: int, op, url, state: string, n: int): (int, int, string);
		# a host's name as the DNS has it (idna(2)), nil if none has it:
		# the host's, whose tables are read once and not by each realm,
		# which cannot load what reads them
		idna:	ref fn(host: string): string;
		# A frame of the page's, element n, and its document: of the
		# page's own origin alone, and whether it is is the host's to
		# say, each time it is asked.  "load": the page it has loaded,
		# (1, its document, its address, type, charset and mode a
		# line each), or (0, nil, why not).  "open": the frame's
		# number, which the functions above then take in the page's
		# place, held as the page is until "done", and its document as
		# it is; arg "blank", made with nothing in it if the frame
		# shows no page yet ("new" as the string).  "go": sent to arg,
		# or by POST to its first line, with its second as type and
		# the rest as body.
		# "blank": given such a page in the place of the one it has.
		# "done": all of them let go, n nothing.
		frame:	ref fn(id, n: int, op, arg: string): (int, ref Dom->Doc, string);
		# markup as the content of an element of that name and
		# namespace, under the document's html element (html.m's
		# parsefragment, and its flags)
		fragment:	ref fn(id: int, markup, name: string, ns, flags: int, enc: string): ref Dom->Doc;
	};

	Shared: adt {
		code:	ref Image;	# nil until a realm has made it
		pages:	ref Pagecode;	# the pages' own scripts, compiled: nil until a realm has one to keep
		# How full the emulator's heap is, kept by the host: 0, there
		# is room; 1, it is tight, and realms collect sooner; 2, it is
		# nearly full: a realm that holds much of it collects, and if
		# it is still so afterwards ends (its page stays), before the
		# rest of the system has nothing left; 3, there is almost
		# none: such a realm ends at its next allocation.
		lowmem:	int;
		memfree:	big;	# the bytes left of it when last looked at; 0 before
		starts:	chan of int;	# one in it for each worker's realm that is starting, and no more than it holds
	};

	# The code of scripts the session's pages ran, kept for its later
	# pages of the same origin that are sent the same text (a site's
	# bundles, on each of its pages): they are not parsed and not
	# compiled again.  A script's functions are added as realms first
	# call them.  A function's code is made whole before it is put
	# where another realm finds it, never changed after, and copied by
	# the realm that takes it.
	Fncode: adt {
		ints:	array of int;
		strs:	array of string;
		reals:	array of real;
		kids:	array of ref Fnslot;	# the functions written in it
	};
	Fnslot: adt {
		code:	ref Fncode;	# nil until a realm has compiled it
		# what the parse that met the function found in passing over
		# its body (nil: it did not pass over it): a realm that must
		# parse the script for itself does not read the body to find it
		skim:	ref Fnskim;
	};
	Fnskim: adt {
		bodypos, end:	int;
		flags:	int;	# what it takes from around it (Jsparse's Sthis...), and Kstrict...
		names:	list of string;
	};
	Kstrict, Ksawstrict, Kexpr, Kskimmed: con 16 << iota;
	Pagescript: adt {
		origin:	string;	# of the pages it is kept for
		src:	string;
		hash:	int;
		root:	ref Fnslot;
		# a module's imports and exports as its loader keeps them
		# (set before root's code is); nil: a script
		mod:	array of string;
	};
	Pagecode: adt {
		base:	int;	# the atoms a page's realm starts with, and their sum
		sum:	int;
		cur:	array of list of ref Pagescript;	# the scripts met lately
		old:	array of list of ref Pagescript;	# and those before, dropped when cur is full
		chars:	int;	# characters of source in cur
		words:	int;	# integers, strings and reals of code kept since the session began (for reports)
	};

	# Compiled code as plain values, which hold nothing of the realm
	# that made them.  A realm makes one whole before any other sees
	# it, and none changes it after.
	Image: adt {
		ints:	array of int;
		strs:	array of string;
		reals:	array of real;
		hash:	array of int;	# of its atoms, the first of strs
	};

	Event: adt {
		pick {
		Click =>		# button 1 on node n; the reply is 1 if a handler prevented the default action
			node:	int;
			x, y:	int;	# page coordinates
			only:	int;	# 1: the click alone, its button's going down and up told before, or none (a label's control)
			reply:	chan of int;
		Press =>		# button 1 went down on node n; came up (node 0, x < 0), with no click
			node:	int;
			x, y:	int;	# page coordinates
			reply:	chan of int;
		Wheel =>		# scrolled with the wheel over node n, by dx, dy; reply as Click
			node:	int;
			x, y:	int;	# page coordinates
			dx, dy:	int;
			reply:	chan of int;
		Touch =>		# a finger: how it is (0 down, 1 moved, 2 lifted, 3 taken away, 4: the click it made is done), and which
			node:	int;
			x, y:	int;	# page coordinates
			how:	int;
			id:	int;
			reply:	chan of int;	# what to do: 1 click there, 4 scroll across by it, 8 down
		Button =>		# another button of the mouse (1 the middle one, 2 the right) went down (how 1) or came up (0); reply as Click, of the menu it is to show
			node:	int;
			x, y:	int;	# page coordinates
			how:	int;
			button:	int;
			reply:	chan of int;
		Input =>		# a form control's value was changed by the user (the document has the new value)
			node:	int;
			reply:	chan of int;
		Submit =>		# form submitted, by submitter (0 for none); reply as Click
			form:	int;
			submitter:	int;
			reply:	chan of int;
		Key =>		# a key typed into node n (0: the document)
			node:	int;
			key:	int;	# a character, or a rune of the keyboard's
			how:	int;	# what is held: 1 shift, 2 control, 4 alt, 8 meta; 16 it only goes down, 32 only comes up
			reply:	chan of int;
		Move =>		# the pointer moved, with no button held, to node n (0: off the page)
			node:	int;
			x, y:	int;	# page coordinates
		Resize =>
		Scroll =>
			node:	int;	# what scrolled (0: the page)
		History =>	# Back or Fwd came to another entry of this document
			url, state:	string;
			pos, length:	int;	# which entry of the session's it is, of how many
			seq:	int;	# the last the realm had said of its own then
		Message =>		# from a worker of this realm's, or (0) what made this one
			from:	int;
			data:	string;
		Frame =>		# the frame that is element node has loaded, or failed to
			node:	int;
		Framed =>	# e, of node nodes of the page that the frame that is element node shows (its scripts run here)
			node:	int;
			e:	ref Event;
		Quit =>
		}
	};

	# end the realm, freeing what it holds (its functions refer back to
	# the module instance, so it would otherwise wait for the collector)
	shutdown:	fn();
};
