#
# innertext.m - the text of an element as it is shown: what innerText
# gives (HTML, "the rendered text collection steps").  White space is
# collapsed as the styles have it, a block begins a line, a paragraph
# leaves one empty, cells are parted by tabs, and what is not shown is
# left out.
#
Innertext: module
{
	PATH:	con "/dis/lib/web/innertext.dis";

	init:	fn(dom: Dom, transform: ref fn(s: string, t: int, first: int, lang: string): string);

	# of element n, in the styles cs; an element that is not shown
	# gives all its text as it stands
	lang:	fn(d: ref Dom->Doc, n: int): string;	# the language of n's text, "" where none is said
	text:	fn(d: ref Dom->Doc, cs: ref Style->Computed, n: int): string;

	# of a part of what is in n, as it is copied: the nodes of it that
	# have nothing in them, and of a text node from which character to
	# which; less what may not be selected (user-select: none)
	part:	fn(d: ref Dom->Doc, cs: ref Style->Computed, n: int, l: list of (int, int, int)): string;
};
