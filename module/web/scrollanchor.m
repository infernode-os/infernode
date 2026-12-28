#
# scrollanchor.m - scroll anchoring (CSS Scroll Anchoring 1): what a
# reader is looking at stays where it is as the page changes above it,
# a picture come in or a script's insertion.
#
# Before a page is laid out again, choice says for each scroller that is
# scrolled which box in its view to hold still (its anchor), from the
# last layout; after, moved says how far that box has gone from where
# it was in the view, which the scroller is then to be scrolled by.
#
# Include web/layout.m and what it needs first.
#
Scrollanchor: module
{
	PATH:	con "/dis/lib/web/scrollanchor.dis";

	Held: adt {
		scroller:	int;	# Layout->scrollkey; 0 the viewport
		node:	int;	# the anchor's element, or a line's text node
		at:	int;	# where the edge its blocks begin at was in the view
		path:	list of (int, ref Style->St);	# it, and what it is in up to the scroller, as styled then
	};

	init:	fn(l: Layout);	# the layout module whose boxes these are

	# v: what the page's window shows of it
	choice:	fn(root: ref Layout->Box, v: Draw->Rect): list of ref Held;
	# across and down
	# 0 too where the anchor is gone, or one of its path was itself
	# moved or resized by its style (2.3's suppression triggers)
	moved:	fn(root: ref Layout->Box, v: Draw->Rect, h: ref Held): (int, int);
};
