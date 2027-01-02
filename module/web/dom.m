#
# dom.m - the document tree.
#
# A document is an array of nodes linked by integer indices: parent,
# first and last child, next and previous sibling.  Index 0 is "none";
# the document node is index 1.  No node points at another with a
# ref, so the tree has no cycles and a walk is index arithmetic.
#
# Elements known to the HTML parser get a small-integer tag (Tdiv, ...);
# every element also keeps its lower-case name, so unknown and custom
# elements (<my-widget>) work the same way, only compared as strings.
#
# Everything that changes the tree goes through the Doc methods below.
# The parser uses nothing else, so the same interface is the DOM's
# write side for a script engine.  Each change bumps Doc.gen.
#
Dom: module
{
	PATH:	con "/dis/lib/web/dom.dis";

	# node kinds
	Document, Doctype, Element, Text, Comment: con 1+iota;

	# namespaces
	HTML, SVG, MathML, OtherNS: con iota;	# (OtherNS: any other, or none; dom.js keeps its name)

	# the attribute marking a popover its invoker has opened (:popover-open):
	# a NUL begins it, which no attribute from markup can (the parser
	# makes NUL U+FFFD)
	POPOPEN: con "\u0000popover-open";
	POPFROM: con "\u0000popover-from";	# the node of the button that did: its implicit anchor
	# and a dialog showModal opened (:modal); of either, the value is
	# when it was opened, a number: the top layer's order
	MODAL: con "\u0000modal";
	FULLSCREEN: con "\u0000fullscreen";	# likewise, by requestFullscreen: it fills the view
	# a select whose list its script or a click has dropped down (:open),
	# likewise; and what style.b found of one: 1 its appearance is
	# base-select, 2 its ::picker(select)'s is too
	SELOPEN: con "\u0000select-open";
	SELBASE: con "\u0000select-base";
	# what a control's value, checked or selected was before a person or
	# a script changed it, for the form's reset: this, then the
	# attribute's name; the value is "=" and what it was, or empty
	WAS: con "\u0000was-";
	# an XML element's namespace where it is none the parser knows
	XMLNS: con "\u0000xmlns";

	# tags known to the parser; the order matches tagnames in dom.b
	Tnone, Ta, Tabbr, Taddress, Tapplet, Tarea, Tarticle, Taside, Taudio,
	Tb, Tbase, Tbasefont, Tbdi, Tbdo, Tbgsound, Tbig, Tblockquote, Tbody,
	Tbr, Tbutton, Tcanvas, Tcaption, Tcenter, Tcite, Tcode, Tcol, Tcolgroup,
	Tdata, Tdatalist, Tdd, Tdel, Tdetails, Tdfn, Tdialog, Tdir, Tdiv, Tdl,
	Tdt, Tem, Tembed, Tfieldset, Tfigcaption, Tfigure, Tfont, Tfooter,
	Tform, Tframe, Tframeset, Th1, Th2, Th3, Th4, Th5, Th6, Thead, Theader,
	Thgroup, Thr, Thtml, Ti, Tiframe, Timage, Timg, Tinput, Tins, Tkbd,
	Tkeygen, Tlabel, Tlegend, Tli, Tlink, Tlisting, Tmain, Tmap, Tmark,
	Tmarquee, Tmenu, Tmeta, Tmeter, Tnav, Tnobr, Tnoembed, Tnoframes,
	Tnoscript, Tobject, Tol, Toptgroup, Toption, Toutput, Tp, Tparam,
	Tpicture, Tplaintext, Tpre, Tprogress, Tq, Trb, Trp, Trt, Trtc, Truby,
	Ts, Tsamp, Tscript, Tsearch, Tsection, Tselect, Tslot, Tsmall, Tsource,
	Tspan, Tstrike, Tstrong, Tstyle, Tsub, Tsummary, Tsup, Ttable, Ttbody,
	Ttd, Ttemplate, Ttextarea, Ttfoot, Tth, Tthead, Ttime, Ttitle, Ttr,
	Ttrack, Ttt, Tu, Tul, Tvar, Tvideo, Twbr, Txmp, Tsvg, Tmath, Tdesc,
	TforeignObject, Tmi, Tmo, Tmn, Tms, Tmtext, Tannotation_xml,
	Ntags: con iota;

	Node: adt {
		kind:	int;
		tag:	int;		# Tnone if not a known HTML tag
		ns:	int;
		name:	string;		# element: lower-case name (as written, for SVG);
					# doctype: its name
		parent, first, last, next, prev:	int;
		attrs:	list of (string, string);	# in source order
		text:	string;		# Text, Comment; doctype public id
		mgen:	int;		# the Doc.gen of its last change (attributes, text, children): what layout's box reuse goes by
	};

	Policy: adt {	# (csp.m)
		report:	int;	# only told of, not kept to
		from:	int;	# the <meta> it is of; 0 its server's
		own:	string;	# the address 'self' is
		text:	string;
		dirs:	list of (string, list of string);	# directives, their sources
		given:	int;	# that of the page it is in, whose scripts are held to it there
	};
	Told: adt {	# something a policy refused
		p:	ref Policy;
		what:	string;	# the directive
		blocked:	string;	# the address, or inline
		sample:	string;
		node:	int;	# the element, 0 not known
		said:	int;	# the page's scripts have been told
	};

	Doc: adt {
		nodes:	array of ref Node;
		n:	int;		# nodes[1:n] are allocated
		gen:	int;		# bumped by every change
		quirks:	int;		# 1 quirks mode, 2 limited-quirks mode (HTML §13.2.6.4.1), 0 neither
		url:	string;		# document address, for resolving references
		xml:	int;		# parsed as XML (attribute values match case-sensitively)
		charset:	string;		# the encoding it was decoded from (its stylesheets' default)
		lang:	string;		# the document's language, from <meta http-equiv=content-language>, for :lang()
		shadows:	list of (int, int);	# (host, shadow root): the root a node of kind Document
		adopted:	list of (int, array of string);	# (root, its adopted style sheets' text): 1, the document
		# what changed since whoever restyles it last took the list
		# (style->restyle): nodes whose subtrees' styles may differ;
		# nchanged -1, everything
		changed:	list of int;
		nchanged:	int;
		# and the parents whose children were added or taken away, with
		# where (the child added; the one after the child taken away, 0
		# at the end): their other children may match otherwise (+, ~,
		# :nth-child, :last-child), which restyle knows whether rules ask
		kids:	list of (int, int);
		anims:	int;	# it has had an SVG animation element
		# attributes an SVG's animations have changed: the node, the
		# attribute, and whether the page gives it one and what: that
		# is what setattr and delattr change, and own gives
		under:	list of (int, string, int, string);

		# controls holding a secret the browser put there (a saved
		# password, Browser's signin): shown masked by whatever shows
		# the document, drawn or read, whatever type their page gives
		# them afterwards.  Not for the page's scripts, which have the
		# value itself.
		secret:	list of int;
		seed:	int;	# what CSS's random() is drawn from: each document's own
		sheets:	int;	# bumped by every change that may be one of its style sheets' (a style or link element, or what holds one)
		scripted:	int;	# its scripts run: a custom element is not :defined until they define it
		policies:	list of ref Policy;	# its Content Security Policy (Csp)
		csptold:	list of ref Told;	# what they have refused, the last first
		enc:	array of int;	# by character, its code in charset (0 none); nil, UTF-8
		bodym:	array of string;	# marginwidth and marginheight of the frame it is shown in, nil if in none (HTML 15.3.2)
		src:	string;		# the markup it was parsed from, while a script of it may write into that (Html's resume); nil after
		encquery:	fn(d: self ref Doc, url: string): string;	# url, its query in charset, as an address the document gives is sent (URL 4.4)
		new:	fn(url: string): ref Doc;
		create:	fn(d: self ref Doc, kind: int, name: string, ns: int): int;
		append:	fn(d: self ref Doc, parent, child: int);
		insert:	fn(d: self ref Doc, parent, child, before: int);	# before 0 = append
		remove:	fn(d: self ref Doc, child: int);		# detach from parent
		setattr:	fn(d: self ref Doc, n: int, name, val: string);
		delattr:	fn(d: self ref Doc, n: int, name: string);
		settext:	fn(d: self ref Doc, n: int, s: string);
		attachshadow:	fn(d: self ref Doc, host, root: int);
		adopt:	fn(d: self ref Doc, root: int, sheets: array of string);
		adoptedof:	fn(d: self ref Doc, root: int): array of string;

		own:	fn(d: self ref Doc, n: int, name: string): (int, string);	# whether it has it, and its value, not as animated
		overlay:	fn(d: self ref Doc, vals: list of (int, string, string));	# the attributes that are animated, and as what
		attr:	fn(d: self ref Doc, n: int, name: string): string;	# "" if absent or empty: see hasattr
		hasattr:	fn(d: self ref Doc, n: int, name: string): int;
		root:	fn(d: self ref Doc): int;	# the html element
		find:	fn(d: self ref Doc, from, tag: int): int;	# first descendant with tag
		textof:	fn(d: self ref Doc, n: int): string;	# concatenated descendant text
		dump:	fn(d: self ref Doc): string;	# html5lib-test tree format
	};

	# The flat tree (DOM §4.2.2), as style and layout see a document with
	# shadow roots: a host's children are its shadow root's, a slot's are
	# the light children assigned to it (or its own, if none are), and a
	# host's light children no slot takes are not in it.  Selectors still
	# match the document's own tree; scope says which tree a node is in.
	Flat: adt {
		parent, first, next:	array of int;	# by node; 0 none
		scope:	array of int;	# the root of a node's tree: 1, or its shadow root
		roots:	list of (int, int);	# (host, root), as Doc.shadows
	};
	flat:	fn(d: ref Doc): ref Flat;	# nil if the document has no shadow roots
	restyle:	fn(d: ref Doc, n: int);	# n is to be styled again, though nothing of it changed
	within:	fn(d: ref Doc, n, top: int): int;	# the node after n in tree order, inside top; 0 at its end

	atom:	fn(name: string): int;		# lower-case name -> tag, or Tnone
	tagname:	fn(tag: int): string;
	# element n's state changed (:hover, :target), which is in no
	# attribute: it, and what can match by it, may style differently
	statechanged:	fn(d: ref Doc, n: int);
};
