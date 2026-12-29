# print.m - a page as paper has it: its document laid out again for
# print (the print media type, the sheets' @page rules: CSS Paged
# Media 3), a picture a page.
#
# The document is one multi-column flow, a page's area to a column, far
# enough apart that nothing of one is seen on another; each page is a
# column's picture in its page box, with the box's border and
# background, and its margin boxes.

Print: module
{
	PATH:	con "/dis/lib/web/print.dis";

	init:	fn(page: Page): string;
	# p's pages, for paper w by h (CSS px) with margins of m where its
	# sheets do not say; at most max of them.  p is as it was after.
	pages:	fn(p: ref Page->Pg, w, h, m: real, max: int): list of ref Draw->Image;
};
