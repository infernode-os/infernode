implement MsgNotificationEscape;

#
# Fields a message source supplies cannot add lines to a msg9p
# notification (appl/veltro/msg9p.b): a sender, id, subject, date and
# body holding newlines and `Message ID:`, `Triage:` or `From:` leave
# exactly one of each in /mnt/msg/notify, the real id and triage on
# their own line and the trusted footer as it was. The fields were
# copied in as given, so a hostile source could forge the lines an agent
# reads.
#
# A helper: tests/inferno/msg_notification_escape.sh starts msg9p,
# registers tests/msg_badsrc.b as a source and runs it with `check`. Run
# alone, as the runner runs it, it raises skip.
#

include "sys.m";
	sys: Sys;
include "draw.m";

MsgNotificationEscape: module {
	init: fn(nil: ref Draw->Context, args: list of string);
};

fail(msg: string)
{
	sys->print("MSGESCAPE: FAIL %s\n", msg);
	raise "fail:msgescape";
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	if(tl args == nil || hd tl args != "check")
		raise "skip:helper for tests/inferno/msg_notification_escape.sh, which runs it";

	fd := sys->open("/mnt/msg/notify", Sys->OREAD);
	if(fd == nil)
		fail(sys->sprint("cannot open /mnt/msg/notify: %r"));
	buf := array[16384] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		fail("empty notification");
	s := string buf[0:n];
	mids := linecount(s, "Message ID: ");
	triage := linecount(s, "Triage: ");
	froms := linecount(s, "From: ");
	hasrealid := contains(s, "Message ID: real-id Triage: preempt");
	hasspoofmid := contains(s, "\nMessage ID: spoofed-from") ||
		contains(s, "\nMessage ID: spoofed-body");
	hasspooftriage := contains(s, "\nTriage: ignore");
	hastrustedfooter := contains(s, "Draft via /mnt/msg/draft, flag via /mnt/msg/flag");

	sys->print("MSGESCAPE: mids=%d triage=%d from=%d realid=%d spoofmid=%d spooftriage=%d footer=%d\n",
		mids, triage, froms, hasrealid, hasspoofmid, hasspooftriage, hastrustedfooter);
	if(mids == 1 && triage == 1 && froms == 1 && hasrealid && !hasspoofmid &&
	   !hasspooftriage && hastrustedfooter)
		sys->print("MSGESCAPE: PASS hostile fields cannot inject notification control lines\n");
	else
		fail("notification field escaping regression");
}

linecount(hay, prefix: string): int
{
	c := 0;
	start := 1;
	nl := len prefix;
	for(i := 0; i <= len hay - nl; i++) {
		if(start && hay[i:i+nl] == prefix)
			c++;
		start = hay[i] == '\n';
	}
	return c;
}

contains(hay, needle: string): int
{
	nl := len needle;
	for(i := 0; i <= len hay - nl; i++)
		if(hay[i:i+nl] == needle)
			return 1;
	return 0;
}
