#
# toollib - what the agent's tools and services share
#
# One copy of each, so that what decides whether a tool may write a path
# (checkreadonly, validatepath) is read, and changed, in one place.
# A tool loads it in init(), before its name space is narrowed.
#
ToolLib: module {
	PATH: con "/dis/veltro/toollib.dis";

	init:	fn();

	# text
	strip:	fn(s: string): string;		# blanks, tabs and newlines off both ends
	stripcr:	fn(s: string): string;	# and carriage returns
	hasprefix:	fn(s, prefix: string): int;
	splitfirst:	fn(s: string): (string, string);	# the first word, and the rest stripped
	spliton:	fn(s: string, c: int): (string, string);
	findstr:	fn(s, sub: string): int;	# where sub is, or -1
	stripquotes:	fn(s: string): string;	# one pair, of either kind
	unescape:	fn(s: string): string;	# \n, \t, \r, \\, \" and \'
	inlist:	fn(s: string, l: list of string): int;

	# a value for one attribute of a ctl line, or a one-line title
	safeattrtext:	fn(s: string): string;
	ctlfield:	fn(s: string): string;
	validaccount:	fn(s: string): int;	# a wallet account's name

	# paths a tool is given; nil, or why not
	validatepath:	fn(path: string): string;
	checkreadonly:	fn(path: string): string;	# asks /tool/paths
	stagednote:	fn(path: string): string;	# what to add to "written"; "" if it is where all see it

	# files
	readfile:	fn(path: string): string;	# whole; "" if it cannot be opened
	readonce:	fn(path: string): string;	# one read of up to 8192 bytes; nil if none
	readtext:	fn(path: string): (string, string);	# whole, and an error
	ensuredir:	fn(path: string);	# with its parents, 755
	storedir:	fn(path: string): string;	# with its parents, 700; an error
	toolstore:	fn(): string;	# the store this call has, or ""
};
