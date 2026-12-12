#
# caldav.m - the WebDAV/CalDAV text a CalDAV client sends and reads
#
# The pieces of RFC 4918 (WebDAV), RFC 4791 (CalDAV) and RFC 6578
# (collection synchronization) that a client of one calendar
# collection needs: the request bodies for PROPFIND, sync-collection
# and calendar-multiget, a reader for the 207 Multi-Status answer, and
# the href and status-line helpers around them.  No network: the
# caller sends the bodies (webclient(2)) and hands back what came.
# Consumer: caldavfs(4).
#
# Element names are matched by their local name, whatever prefix the
# server bound to DAV: or to the CalDAV namespace: the elements read
# here have one meaning in both.  Text is kept exactly as sent (line
# breaks and all, CDATA included, entities decoded), which an
# iCalendar body needs and xml(2), squashing white space, does not
# keep.
#

Caldav: module
{
	PATH: con "/dis/lib/caldav.dis";

	# One <response> of a Multi-Status.
	Resp: adt {
		href:        string;	# as sent: percent-encoded, path or URL
		status:      int;	# the response's, or its first propstat's (0: none)
		etag:        string;	# getetag, quotes kept (nil: none)
		caldata:     string;	# calendar-data (nil: none)
		displayname: string;
		ctag:        string;	# getctag
		synctoken:   string;	# the sync-token property (PROPFIND)
		collection:  int;	# resourcetype holds collection
		calendar:    int;	# resourcetype holds calendar
	};

	init: fn(): string;

	# Read a Multi-Status body: its responses in document order and
	# the top-level sync-token (a sync-collection answer's), or why
	# it is not one.
	multistatus: fn(body: string): (list of ref Resp, string, string);

	# Request bodies.
	# PROPFIND, Depth 0, of a collection: displayname, getctag,
	# sync-token, resourcetype.
	propfindcoll: fn(): string;
	# PROPFIND, Depth 1: getetag and resourcetype of each member.
	propfindmembers: fn(): string;
	# REPORT sync-collection from token (nil: the initial sync).
	synccollection: fn(token: string): string;
	# REPORT calendar-multiget of hrefs, with getetag and
	# calendar-data.
	multiget: fn(hrefs: list of string): string;

	# The status code in an HTTP status line ("HTTP/1.1 404 Not
	# Found" is 404); 0 if there is none.
	statuscode: fn(line: string): int;

	# The path of a URL ("https://h/a/b/" is "/a/b/"); a path is
	# itself.
	urlpath: fn(url: string): string;
	# The origin of a URL ("https://h:8443/a" is "https://h:8443").
	urlorigin: fn(url: string): string;
	# The host of a URL, without port.
	urlhost: fn(url: string): string;

	# The file name an href's last segment makes, decoded ("a%40b.ics"
	# is "a@b.ics"); nil if it makes none (empty, ".", "..", a "/" or a
	# control character once decoded).
	hrefname: fn(href: string): string;
	# Whether href, decoded, names a member directly inside the
	# collection whose path is collpath.
	inside: fn(href, collpath: string): int;
	# A file name percent-encoded as one path segment.
	escape: fn(name: string): string;
	# Percent-decoding (nil if malformed).
	unescape: fn(s: string): string;
};
