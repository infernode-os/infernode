implement Needkeyui;

#
# auth/needkeyui — the user, asked: factotum(4)'s needkey agent for the
# graphical interfaces.
#
#	auth/needkeyui [-m mntpt]
#		holds mntpt/needkey (/mnt/factotum by default) and asks the
#		user about each request it can: proto=cnsaexempt, a TLS server
#		that does not speak CNSA's TLS (tls(2)).  A request for any other
#		key is declined at once, as with nobody reading needkey.
#
# The question is wm/needkey's, a window with Allow and Deny, which
# writes "allow" or "deny" to a file this names; allowed, the key is
# written here to factotum's ctl.  In Lucifer it is an app in the
# presentation zone (its own tab, the Workspace opened on a phone, gone
# when answered); elsewhere (wm/wm) a window of its own.  One question at
# a time: factotum asks again for a request still waiting.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "string.m";
	str: String;

Needkeyui: module
{
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

Needkey: module
{
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

stderr: ref Sys->FD;
mnt := "/mnt/factotum";
WAIT: con 10*60*1000;	# a question unanswered this long is denied

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	str = load String String->PATH;
	stderr = sys->fildes(2);
	args = tl args;
	if(args != nil && hd args == "-m" && tl args != nil){
		mnt = hd tl args;
		args = tl tl args;
	}
	if(args != nil){
		sys->fprint(stderr, "usage: auth/needkeyui [-m mntpt]\n");
		raise "fail:usage";
	}
	agent();
}

# ── The agent: needkey held, each request answered ─────────────

agent()
{
	sys->pctl(Sys->NEWPGRP, nil);
	nk := sys->open(mnt + "/needkey", Sys->ORDWR);
	if(nk == nil){
		# no factotum, or another agent holds it: nothing to do
		sys->fprint(stderr, "needkeyui: %s/needkey: %r\n", mnt);
		return;
	}
	buf := array[8192] of byte;
	while((n := sys->read(nk, buf, len buf)) > 0){
		(tag, attrs) := parse(string buf[0:n]);
		if(tag == nil)
			continue;
		server := attr(attrs, "server");
		if(attr(attrs, "proto") == "cnsaexempt" && server != nil && hostname(server)){
			if(question(server) == "allow")
				addkey(server);
		}
		if(sys->fprint(nk, "tag=%s", tag) < 0)
			sys->fprint(stderr, "needkeyui: answer tag=%s: %r\n", tag);
	}
}

# Ask the user about server; "allow" or "deny".
question(server: string): string
{
	reply := sys->sprint("/tmp/needkeyui.%d.%d", sys->pctl(0, nil), sys->millisec());
	sys->remove(reply);
	pctl := presctl();
	if(pctl != nil){
		id := "needkey";
		# data= is split at blanks (lucifer's launchapp): a host name
		# and the reply's path have none
		if(sys->fprint(pctl, "create id=%s type=app dis=/dis/wm/needkey.dis label=Allow? data=-a %s %s",
				id, server, reply) < 0){
			sys->fprint(stderr, "needkeyui: presentation: %r\n");
			pctl = nil;
		} else
			sys->fprint(pctl, "center id=%s", id);
	}
	if(pctl == nil){
		q := load Needkey "/dis/wm/needkey.dis";
		if(q == nil){
			sys->fprint(stderr, "needkeyui: load /dis/wm/needkey.dis: %r\n");
			return "deny";
		}
		spawn q->init(nil, "wm/needkey" :: "-a" :: server :: reply :: nil);
	}
	a := waitreply(reply);
	sys->remove(reply);
	return a;
}

# The current activity's presentation ctl, when Lucifer is up.
presctl(): ref Sys->FD
{
	cur := readfile("/mnt/ui/activity/current");
	if(cur == nil)
		return nil;
	(nil, f) := sys->tokenize(cur, " \t\n");
	if(f == nil)
		return nil;
	return sys->open("/mnt/ui/activity/" + hd f + "/presentation/ctl", Sys->OWRITE);
}

waitreply(reply: string): string
{
	for(t := 0; t < WAIT; t += 250){
		a := readfile(reply);
		if(a != nil){
			if(a[len a - 1] == '\n')
				a = a[0:len a - 1];
			return a;
		}
		sys->sleep(250);
	}
	return "deny";
}

addkey(server: string)
{
	ctl := sys->open(mnt + "/ctl", Sys->OWRITE);
	if(ctl == nil || sys->fprint(ctl, "key proto=cnsaexempt server=%s", server) < 0)
		sys->fprint(stderr, "needkeyui: key for %s: %r\n", server);
}

# "needkey tag=N attr..." -> (N, attrs)
parse(req: string): (string, list of (string, string))
{
	tag: string;
	attrs: list of (string, string);
	for(fl := str->unquoted(req); fl != nil; fl = tl fl){
		(k, v) := str->splitl(hd fl, "=");
		if(v == nil)
			continue;
		v = v[1:];
		if(k == "tag")
			tag = v;
		else
			attrs = (k, v) :: attrs;
	}
	return (tag, attrs);
}

attr(attrs: list of (string, string), name: string): string
{
	for(; attrs != nil; attrs = tl attrs)
		if((hd attrs).t0 == name)
			return (hd attrs).t1;
	return nil;
}

# what proto=cnsaexempt takes as a host: nothing that is a pattern or
# another attribute
hostname(s: string): int
{
	for(i := 0; i < len s; i++){
		c := s[i];
		if(!(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' ||
		     c == '-' || c == '.' || c == ':'))
			return 0;
	}
	return s != nil;
}

readfile(f: string): string
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return nil;
	buf := array[256] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return nil;
	return string buf[0:n];
}
