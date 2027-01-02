#
# css.m - CSS syntax: tokens, rules, declarations, selectors.
#
# This module knows the grammar and nothing about documents: it turns
# style sheet text into rules whose values are component values (tokens,
# with functions and blocks holding their contents) and whose selectors
# are compiled.  Matching, the cascade and value computation are in
# style.m.  CSS Syntax 3, Selectors 4, CSS Nesting 1.
#
# Nested style rules are flattened as they are parsed: a nested rule's
# selector has its '&' (explicit or implied) replaced by :is(parent), so
# every Style rule in a Sheet is a plain selector list and declarations.
#
Css: module
{
	PATH:	con "/dis/lib/web/css.dis";

	init:	fn();

	# token kinds (CSS Syntax 3 §4)
	Kident, Kfunction, Katkeyword, Khash, Kstring, Kbadstring, Kurl, Kbadurl,
	Kdelim, Knumber, Kpercent, Kdimension, Kws, Kcdo, Kcdc, Kcolon,
	Ksemicolon, Kcomma, Klbracket, Krbracket, Klparen, Krparen, Klbrace,
	Krbrace, Keof,
	# component-value blocks: [...], (...), {...}; contents in kids
	Kblock: con iota;

	Tok: adt {
		kind:	int;
		s:	string;		# ident, function or at-keyword name, hash, string,
					# url, delim character, dimension unit (lower case);
					# for Kblock the opening bracket
		n:	real;		# Knumber, Kpercent, Kdimension
		flag:	int;		# number: 1 integer-valued, 2 written with "+"; hash: valid as an id
		kids:	cyclic array of ref Tok;	# Kfunction arguments, Kblock contents
		raw:	string;	# in a custom property's value: how it was written (a function or block: as far as it opens), with the comments before it, where that is not how tostring has it
	};

	Decl: adt {
		name:	string;		# lower case, except custom properties (--x)
		val:	array of ref Tok;	# component values, whitespace trimmed
		important:	int;
		ok:	int;	# style(2)'s: 0 not looked at, 1 a value of the property, 2 none
	};

	# simple selector kinds
	Attrns: con 100;	# an Sattr's a: 0 an attribute in no namespace, 1 in any, else Attrns and the number of its (a Node's ns)
	Stype, Suniversal, Sid, Sclass, Sattr, Spseudo, Spseudoel: con iota;
	# attribute operators
	Aexists, Aequals, Aword, Adash, Aprefix, Asuffix, Asubstr: con iota;

	Simple: adt {
		kind:	int;
		name:	string;		# type, id, class, attribute or pseudo name
		op:	int;		# attribute operator
		val:	string;		# attribute value; pseudo: argument text
		icase:	int;		# attribute: [... i]
		a, b:	int;		# :nth-*(an+b)
		sub:	cyclic array of ref Sel;	# :is :where :not :has, :nth-*(... of S)
		asis:	string;		# attribute: its name as written, for what is not HTML; nil where name is that
	};

	# A complex selector: compounds left to right, with the combinator
	# before each (' ', '>', '+', '~'; combs[0] is the leading combinator
	# of a relative selector, as in :has(> p), else 0).  Two more join a
	# pseudo-element's element to the one its rule names: 'S', from
	# ::slotted(B)'s B to its slot; 'P', from an element with the part
	# names of ::part(...) to its tree's host.
	Sel: adt {
		parts:	array of array of ref Simple;
		combs:	array of int;
		spec:	int;		# specificity, (a<<20)|(b<<10)|c
		pseudo:	string;		# pseudo-element of the subject ("before"), or nil
		masks:	array of big;	# style's, by compound: bits of the tag, id and classes a node must have (nil until wanted)
	};

	Rule: adt {
		pick {
		Style =>
			sels:	array of ref Sel;
			decls:	array of ref Decl;
		Media =>
			cond:	array of ref Tok;	# the query list, unevaluated
			rules:	cyclic array of ref Rule;
		Supports =>
			cond:	array of ref Tok;
			rules:	cyclic array of ref Rule;
		Layer =>
			names:	list of string;	# @layer a, b; (rules nil) or @layer a {...}
			rules:	cyclic array of ref Rule;
		Container =>
			cond:	array of ref Tok;
			rules:	cyclic array of ref Rule;
		Scope =>	# @scope (CSS Cascade 6 §2.5)
			roots:	array of ref Sel;	# nil: the parent of the sheet's element
			limits:	array of ref Sel;	# or nil
			rules:	cyclic array of ref Rule;
		Starting =>	# @starting-style: what an element first shown goes from (Transitions 2 3.3)
			rules:	cyclic array of ref Rule;
		Import =>
			url:	string;
			cond:	array of ref Tok;	# media
			layer:	string;		# nil, or the layer (possibly "" for anonymous)
			sup:	array of ref Tok;	# a supports() condition's insides, or nil
		Fontface =>
			decls:	array of ref Decl;
		Other =>
			name:	string;		# @keyframes, @page, ...: kept, not used
			prelude:	array of ref Tok;
			block:	array of ref Tok;
		}
	};

	Sheet: adt {
		rules:	array of ref Rule;
		quirk:	int;	# quirksheet has had it
	};

	parse:	fn(s: string): ref Sheet;
	parsedecls:	fn(s: string): array of ref Decl;	# a style="" attribute
	# as a document in quirks mode has them (CSS Values 5.2, Color 4 5.6):
	# lengths with no unit are px, colours need no '#', of the properties
	# that ever took them; the sheet's own changed, once
	quirkdecls:	fn(d: array of ref Decl);
	quirksheet:	fn(sh: ref Sheet);
	validvars:	fn(v: array of ref Tok): int;	# the var() references in a value are well formed
	nsof:	fn(uri: string): int;	# a namespace's number, as a Node's ns (-1: none)
	parsesels:	fn(s: string): array of ref Sel;	# nil if invalid
	tokenize:	fn(s: string): array of ref Tok;	# component values
	tostring:	fn(v: array of ref Tok): string;
	aswritten:	fn(v: array of ref Tok): string;	# a custom property's value as its sheet had it
	# v, property nm's value, with what each random() in it is shared by
	# said in full (Values 5 §9.2: element-scoped ua-width-1); inif: in if()s alone
	rekey:	fn(nm: string, v: array of ref Tok, inif: int): array of ref Tok;
	# a url()'s request modifiers (Values 5 §4.5.2: cross-origin(),
	# integrity(), referrer-policy()) after its string, as the text
	# put after the URL it fetches: "\x01cors=anonymous\x01..." or ""
	reqmods:	fn(v: array of ref Tok): string;
	seltostring:	fn(s: ref Sel): string;	# as it was compiled
	# CSSOM's text of a selector list (nsrules: the @namespace rules it is
	# under; nested: 1 in a style rule, 2 in @scope), nil if it is none
	selectortext:	fn(s, nsrules: string, nested: int): string;
	mediatext:	fn(s: string): string;	# of a media query list, what is no query "not all"
	gradienttext:	fn(s: string): string;	# a gradient's arguments, what goes without saying in how it mixes colours left out
};
