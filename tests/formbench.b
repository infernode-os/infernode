implement Formbench;

#
# formbench - work a list of form flows through the Veltro charon tool
#
#	formbench base tasks [long]
#
# base is the site's address (http://name:port, not a local address: the tool refuses those) and tasks the
# flows (tests/host/formbench/tasks says what a line is); long names a
# file that $long stands for.  Each step is made as an agent makes it:
# the tool's "read forms" and "read links" are read for the control or
# link the page names, and the tool is told to set, click, submit or
# follow by number.  Nothing is taken from the page but through the
# tool.  Prints
#
#	TASK name
#	STEP ok|FAIL line: why
#	END name ok|FAIL ms
#
# The site says whether a task was done; this says how far it got.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;

Tool: module {
	init: fn(): string;
	exec: fn(args: string): string;
	effect: fn(args: string): (string, string, string);
};

Formbench: module {
	init: fn(nil: ref Draw->Context, args: list of string);
};

Ctl: adt {
	form, node:	int;
	kind, name, value:	string;
};

tool: Tool;
base, longfile: string;

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	if(len args < 3) {
		sys->fprint(sys->fildes(2), "usage: formbench base tasks [long]\n");
		raise "fail:usage";
	}
	base = hd tl args;
	tasks := hd tl tl args;
	if(len args > 3)
		longfile = hd tl tl tl args;
	tool = load Tool "/dis/veltro/tools/charon.dis";
	if(tool == nil) {
		sys->fprint(sys->fildes(2), "formbench: cannot load the charon tool: %r\n");
		raise "fail:load";
	}
	if((e := tool->init()) != nil) {
		sys->fprint(sys->fildes(2), "formbench: %s\n", e);
		raise "fail:init";
	}
	f := bufio->open(tasks, Sys->OREAD);
	if(f == nil) {
		sys->fprint(sys->fildes(2), "formbench: %s: %r\n", tasks);
		raise "fail:tasks";
	}
	name := "";
	ok := 1;
	t0 := 0;
	while((l := f.gets('\n')) != nil) {
		while(len l > 0 && (l[len l - 1] == '\n' || l[len l - 1] == '\r'))
			l = l[0:len l - 1];
		if(l == "" || l[0] == '#')
			continue;
		(cmd, arg) := split(l);
		if(cmd == "task") {
			finish(name, ok, t0);
			name = arg;
			ok = 1;
			t0 = sys->millisec();
			sys->print("TASK %s\n", name);
			continue;
		}
		if(!ok)
			continue;	# a task stops at its first step that fails
		why := step(cmd, arg);
		if(why == nil)
			sys->print("STEP ok %s\n", l);
		else {
			sys->print("STEP FAIL %s: %s\n", l, why);
			ok = 0;
		}
	}
	finish(name, ok, t0);
}

finish(name: string, ok, t0: int)
{
	if(name == "")
		return;
	s := "ok";
	if(!ok)
		s = "FAIL";
	sys->print("END %s %s %d\n", name, s, sys->millisec() - t0);
}

step(cmd, arg: string): string
{
	case cmd {
	"go" =>
		return bad(tool->exec("navigate " + base + arg));
	"fill" or "fillfile" or "clear" =>
		(name, value) := split(arg);
		if(cmd == "fillfile") {
			if(value == "$long")
				value = longfile;
			(value, nil) = slurp(value);
			if(value == nil)
				return "cannot read the file";
		}
		if(cmd == "clear" && value == "")
			value = "on";
		(c, why) := control(name, value);
		if(c == nil)
			return why;
		case c.kind {
		"radio" or "checkbox" =>
			if(cmd == "clear")
				value = "off";
			else
				value = "on";
		}
		if(cmd == "clear" && (c.kind == "select" || c.kind == "select-multiple"))
			value = "";	# of several: none
		return bad(tool->exec(sys->sprint("set %d %s", c.node, value)));
	"press" =>
		(c, why) := button(arg);
		if(c == nil)
			return why;
		return bad(approved(sys->sprint("submit %d %d", c.form, c.node)));
	"follow" =>
		r := tool->exec("read links");
		(nil, ll) := sys->tokenize(r, "\n");
		for(; ll != nil; ll = tl ll) {
			(n, rest) := split(hd ll);
			(nil, text) := split(rest);
			if(text == arg)
				return bad(tool->exec("follow " + n));
		}
		return "no link with that text in: " + r;
	"expect" =>
		r := tool->exec("read body");
		if(!has(r, arg))
			return "the page says: " + first(r, 200);
		return nil;
	}
	return "unknown step";
}

# the tool's answer, if it is a refusal
bad(r: string): string
{
	if(len r >= 5 && r[0:5] == "error")
		return first(r, 200);
	return nil;
}

controls(): list of ref Ctl
{
	r := tool->exec("read forms");
	(nil, ll) := sys->tokenize(r, "\n");
	out: list of ref Ctl;
	for(; ll != nil; ll = tl ll) {
		l := hd ll;
		if(l == "" || l[0] == '\t')
			continue;
		(f, r1) := split(l);
		(n, r2) := split(r1);
		(k, r3) := split(r2);
		(nm, v) := split(r3);
		# what follows a value says how the control stands
		for(;;) {
			cut := 0;
			for(fl := " checked" :: " disabled" :: " readonly" :: nil; fl != nil; fl = tl fl) {
				w := hd fl;
				if(len v >= len w && v[len v - len w:] == w) {
					v = v[0:len v - len w];
					cut = 1;
				} else if(v == w[1:]) {
					v = "";
					cut = 1;
				}
			}
			if(!cut)
				break;
		}
		out = ref Ctl(int f, int n, k, nm, v) :: out;
	}
	rev: list of ref Ctl;
	for(; out != nil; out = tl out)
		rev = hd out :: rev;
	return rev;
}

# The control a value goes in: the one of that name, and of several (a
# group of radio buttons or checkboxes) the one that stands for the value.
control(name, value: string): (ref Ctl, string)
{
	first: ref Ctl;
	for(l := controls(); l != nil; l = tl l) {
		c := hd l;
		if(c.name != name)
			continue;
		case c.kind {
		"submit" or "reset" or "button" or "image" or "hidden" =>
			continue;
		"radio" or "checkbox" =>
			if(c.value == value || (c.value == "" && value == "on"))
				return (c, nil);
			continue;
		}
		if(first == nil)
			first = c;
	}
	if(first == nil)
		return (nil, "no control named " + name + " for that value");
	return (first, nil);
}

button(label: string): (ref Ctl, string)
{
	for(l := controls(); l != nil; l = tl l) {
		c := hd l;
		if(c.kind != "submit" && c.kind != "image")
			continue;
		if(c.name == label || c.value == label || c.name + "=" + c.value == label)
			return (c, nil);
	}
	return (nil, "no button " + label);
}

split(s: string): (string, string)
{
	for(i := 0; i < len s; i++)
		if(s[i] == ' ' || s[i] == '\t')
			break;
	a := s[0:i];
	while(i < len s && (s[i] == ' ' || s[i] == '\t'))
		i++;
	return (a, s[i:]);
}

has(s, t: string): int
{
	for(i := 0; i + len t <= len s; i++)
		if(s[i:i + len t] == t)
			return 1;
	return 0;
}

first(s: string, n: int): string
{
	if(len s > n)
		s = s[0:n];
	for(i := 0; i < len s; i++)
		if(s[i] == '\n')
			s[i] = ' ';
	return s;
}

slurp(path: string): (string, string)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return (nil, sys->sprint("%r"));
	b := array[0] of byte;
	buf := array[8192] of byte;
	while((n := sys->read(fd, buf, len buf)) > 0) {
		nb := array[len b + n] of byte;
		nb[0:] = b;
		nb[len b:] = buf[0:n];
		b = nb;
	}
	return (string b, nil);
}

# a call as veltrosrv's gate makes it: the tool's own reading of it
# (effect), the user's leave taken as given (each asked is logged), then
# the call as read
approved(args: string): string
{
	(cargs, ask, err) := tool->effect(args);
	if(err != nil)
		return "error: " + err;
	if(ask != "")
		sys->print("ASK %s\n", ask);
	return tool->exec(cargs);
}
