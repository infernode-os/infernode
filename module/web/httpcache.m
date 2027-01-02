Httpcache: module
{
	PATH:	con "/dis/lib/web/httpcache.dis";

	# Answers to GETs kept while they may be used again (RFC 9111), in
	# memory and no more than Most bytes of them: the least lately used
	# go first.  One's keeper decides who may have what: a key names a
	# URL and whoever's request it was.

	Most:	con 8 * 1024 * 1024;
	Mostone:	con 1024 * 1024;

	Entry:	adt {
		key:	string;
		vary:	list of (string, string);	# the request headers its answer says it is for, and what they were
		status:	string;	# as its keeper has them
		ctype:	string;
		header:	string;	# "Name: value" lines
		body:	array of byte;
		until:	int;	# when it is no longer fresh, in seconds since 1970
		used:	int;	# which use was its last
	};

	init:	fn(): string;
	# what is kept for key and a request with the headers asked ("Name:
	# value"), fresh or not; nil if nothing is
	find:	fn(key: string, asked: list of string): ref Entry;
	fresh:	fn(e: ref Entry): int;
	validators:	fn(e: ref Entry): list of string;	# the headers that ask whether it is still so
	# an answer kept, if it may be and there is a use for it: fresh for a
	# while, or with what asks whether it is still so
	keep:	fn(key: string, asked: list of string, status, ctype, header: string, body: array of byte): int;
	renew:	fn(e: ref Entry, header: string);	# a 304 says it is still so
	forget:	fn(key: string);
};
