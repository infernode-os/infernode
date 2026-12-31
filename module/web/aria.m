#
# aria.m - what an element is to someone who does not see it: its role
# (WAI-ARIA, and HTML's own semantics, HTML-AAM) and its accessible name
# (Accessible Name and Description Computation).
#
Aria: module
{
	PATH:	con "/dis/lib/web/aria.dis";

	# as: text n holds, as its styles show it (text-transform)
	init:	fn(dom: Dom, as: ref fn(d: ref Dom->Doc, st: ref Style->St, n: int, s: string): string);

	# of element n, in the styles cs; "none" for one that is not shown
	role:	fn(d: ref Dom->Doc, cs: ref Style->Computed, n: int): string;
	name:	fn(d: ref Dom->Doc, cs: ref Style->Computed, n: int): string;
};
