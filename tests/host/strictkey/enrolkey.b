implement Enrolkey;
# settings_strict_test.sh: an account given the test's security key
include "sys.m";
	sys: Sys;
include "draw.m";
include "dial.m";
include "secstore.m";
include "twofaslot.m";
Enrolkey: module { init: fn(nil: ref Draw->Context, args: list of string); };
init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	t := load Twofaslot Twofaslot->PATH;
	t->init();
	e := t->enroll(hd tl args, hd tl tl args, "a recovery phrase", ("key", "c0ffee", "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff") :: nil, "1234");
	if(e != nil)
		sys->print("R enrol %s\n", e);
	else
		sys->print("R enrolled\n");
}
