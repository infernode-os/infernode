implement Needkeyanswer;

#
# needkeyanswer allow|deny [log] — the user, for tests: holds
# /mnt/factotum/needkey as factotum(4)'s one agent, and answers each
# request for a proto=cnsaexempt key by allowing it (the key written to
# ctl) or denying it (no key), as a prompter would on the user's word.
# Each request read is appended to the log file, if one is named, so a
# test can count the prompts.  Not a _test: tests/host/tls_cnsa_policy_test.sh
# runs it.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "string.m";
	str: String;

Needkeyanswer: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	str = load String String->PATH;
	args = tl args;
	if(args == nil || hd args != "allow" && hd args != "deny"){
		sys->fprint(sys->fildes(2), "usage: needkeyanswer allow|deny [log]\n");
		raise "fail:usage";
	}
	allow := hd args == "allow";
	logf: string;
	if(tl args != nil)
		logf = hd tl args;
	nk := sys->open("/mnt/factotum/needkey", Sys->ORDWR);
	if(nk == nil){
		sys->fprint(sys->fildes(2), "needkeyanswer: open needkey: %r\n");
		raise "fail:needkey";
	}
	buf := array[8192] of byte;
	while((n := sys->read(nk, buf, len buf)) > 0){
		req := string buf[0:n];
		if(logf != nil){
			lf := sys->open(logf, Sys->OWRITE);
			if(lf == nil)
				lf = sys->create(logf, Sys->OWRITE, 8r666);
			if(lf != nil){
				sys->seek(lf, big 0, Sys->SEEKEND);
				sys->fprint(lf, "%s\n", req);
			}
		}
		tag, server: string;
		for(fl := str->unquoted(req); fl != nil; fl = tl fl){
			(k, v) := str->splitl(hd fl, "=");
			if(v != nil)
				v = v[1:];
			case k {
			"tag" =>	tag = v;
			"server" =>	server = v;
			}
		}
		if(allow && server != nil){
			ctl := sys->open("/mnt/factotum/ctl", Sys->OWRITE);
			if(ctl == nil || sys->fprint(ctl, "key proto=cnsaexempt server=%s", server) < 0)
				sys->fprint(sys->fildes(2), "needkeyanswer: key for %s: %r\n", server);
		}
		if(sys->fprint(nk, "tag=%s", tag) < 0)
			sys->fprint(sys->fildes(2), "needkeyanswer: answer tag=%s: %r\n", tag);
	}
}
