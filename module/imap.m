#
# IMAP4rev1 client module
#
# Connects to IMAP servers over TLS (port 993) or STARTTLS (port 143).
# Uses webclient->tlsdial() for TLS, factotum for credentials.
#
# Keeps mail on server; supports folders, flags, search, and IDLE push.
#

Imap: module
{
	PATH: con "/dis/lib/imap.dis";

	# Connection modes
	IMPLICIT_TLS: con 0;	# port 993, TLS from start
	STARTTLS: con 1;	# port 143, upgrade with STARTTLS

	# Message flags (bitmask)
	FSEEN:		con 1;
	FANSWERED:	con 2;
	FFLAGGED:	con 4;
	FDELETED:	con 8;
	FDRAFT:		con 16;

	# Envelope: parsed RFC 2822 header fields
	Envelope: adt {
		date:		string;
		subject:	string;
		sender:		string;		# From: header
		recipient:	string;		# To: header
		cc:		string;
		replyto:	string;
		messageid:	string;
		# The From and Reply-To addresses as the server gave them, one
		# "mailbox@host" each.  sender and replyto are for showing (a
		# display name is the sender's text and may hold anything); a
		# reply is addressed from these.
		fromaddrs:	list of string;
		replytoaddrs:	list of string;
	};

	# Msg: per-message metadata from FETCH
	Msg: adt {
		seq:		int;		# sequence number
		uid:		int;		# unique identifier: 32 bits unsigned (uidstr prints it)
		flags:		int;		# FSEEN|FANSWERED|...
		size:		int;		# RFC822.SIZE
		envelope:	ref Envelope;
	};

	# Mailbox: status from SELECT
	Mailbox: adt {
		name:		string;
		exists:		int;		# total messages
		recent:		int;		# recent messages
		unseen:		int;		# first unseen seq
		uidnext:	int;
		# an unsigned 32-bit number (RFC 3501 2.3.1.1), so a big:
		# as an int every value from 2^31 up was the largest int,
		# and a change among them was no change.  0 if none came.
		uidvalidity:	big;
	};

	# Connect, authenticate, return error string or nil
	open:		fn(user, password, server: string, mode: int): string;
	# The same signed in with an OAuth 2.0 access token (XOAUTH2); with
	# none given, factotum's proto=oauth key for the host gives one
	openbearer:	fn(user, token, server: string, mode: int): string;

	# Every operation ends by a deadline: ms without a byte from the
	# server (30 seconds unless set here), twenty times that for one
	# command in all.  After it, as after any failure of the connection
	# or an answer past the limits (a line of 1MB, a literal of 64MB,
	# 128MB for one command), the connection is closed: isup is 0 and
	# open starts again.
	timeout:	fn(ms: int);
	isup:		fn(): int;

	# List all mailbox names
	folders:	fn(): (list of string, string);

	# SELECT a mailbox, return status
	select:		fn(mailbox: string): (ref Mailbox, string);

	# FETCH envelope/flags/size for sequence range first:last
	msglist:	fn(first, last: int): (list of ref Msg, string);

	# SEARCH with IMAP criteria string, return matching sequence numbers
	search:		fn(criteria: string): (list of int, string);

	# FETCH full RFC822 message text
	fetch:		fn(seq: int): (string, string);

	# FETCH headers only (BODY[HEADER])
	fetchhdr:	fn(seq: int): (string, string);

	# STORE flags: if add != 0, add flags; else remove flags
	store:		fn(seq, flags, add: int): string;

	# COPY messages to another mailbox
	copy:		fn(seqs: string, dest: string): string;

	# The same by UID (UID SEARCH, UID FETCH, UID STORE, UID COPY).  A
	# sequence number is the message's place in the mailbox, which moves
	# when any client expunges; a UID stays the message's.  uidfetch
	# gives only the text of the message with that UID.
	uidsearch:	fn(criteria: string): (list of int, string);
	uidfetch:	fn(uid: int): (string, string);
	uidstore:	fn(uid, flags, add: int): string;
	uidcopy:	fn(uid: int, dest: string): string;
	uidstr:		fn(uid: int): string;

	# IDLE: pushes untagged EXISTS/EXPUNGE lines to updates channel.
	# Send anything on stop channel to end IDLE: idle returns once the
	# server has answered DONE, and the connection is the caller's again.
	# If the connection fails first, nil is sent on updates and idle
	# returns the error.
	idle:		fn(updates: chan of string, stop: chan of int): string;

	# Clean disconnect
	logout:		fn(): string;
	# Hang up with nothing said: the connection and its processes go
	hangup:		fn();

	# Parsing helpers (exported for testing)
	parseflags:	fn(s: string): int;
	flagstostring:	fn(flags: int): string;
	parsefetchline:	fn(line: string): ref Msg;
	uidvalidityof:	fn(line: string): big;	# of "* OK [UIDVALIDITY n] ..."; 0 if it is none
	checkliteral:	fn(line: string): int;
	parselistname:	fn(line: string): string;
	hasprefix:	fn(s, prefix: string): int;
	hassuffix:	fn(s, suffix: string): int;
	strindex:	fn(s, sub: string): int;
	quote:		fn(s: string): string;
};
