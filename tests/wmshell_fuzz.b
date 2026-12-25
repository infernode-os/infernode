implement WmshellFuzz;

#
# Random use of a wm/shell window, held to a model of it.  Run in the
# window (wm/shell -c 'wmshell_fuzz ... /tmp/out'), so that its /dev/cons
# is the window's: it types through /dev/keyboard, reads what the window
# makes of it a few bytes at a time, and prints, its writes cut anywhere.
# The window's text (#sshell/fs: body, input) and the bytes read must be
# the model's.  tests/host/wmshell_fuzz_test.sh runs it.
#
#	wmshell_fuzz [-r] [-s seed] [-n ops] out
#
# With -r what is read alone is looked at, for wm/sh, which serves no
# files, keeps no history and has no ^C.
#
# out is given "fuzz: ok", or "fuzz: FAIL" and what was done.
#

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "draw.m";
include "rand.m";
	rand: Rand;

WmshellFuzz: module {
	init: fn(nil: ref Draw->Context, args: list of string);
};

MNT: con "/tmp/shfs";
WAIT: con 6000;

out, kbd, ctl: ref Sys->FD;
seed := 1;
did: list of string;

# the model
body: string;		# the text up to outpoint
input: string;		# typed, not yet read
want: string;		# what has been read, or should have been
raw, holding: int;
readonly := 0;
hist: list of string;	# the last line sent first
back := -1;		# how far ^P has gone in it

got: array of byte;
ngot := 0;

EOT: con 4;

r(n: int): int
{
	return rand->rand(n);
}

fail(s: string)
{
	sys->fprint(out, "fuzz: FAIL seed %d: %s\n", seed, s);
	l: list of string;
	for(i := 0; did != nil && i < 40; i++){
		l = hd did :: l;
		did = tl did;
	}
	for(; l != nil; l = tl l)
		sys->fprint(out, "  %s\n", hd l);
	sys->fprint(sys->open("/prog/" + string sys->pctl(0, nil) + "/ctl", Sys->OWRITE), "killgrp");
	raise "fail:fuzz";
}

readf(f: string): string
{
	fd := sys->open(MNT + "/" + f, Sys->OREAD);
	if(fd == nil)
		fail(sprint("open %s: %r", f));
	d := array[0] of byte;
	buf := array[8192] of byte;
	while((n := sys->read(fd, buf, len buf)) > 0){
		e := array[len d + n] of byte;
		e[0:] = d;
		e[len d:] = buf[0:n];
		d = e;
	}
	if(n < 0)
		fail(sprint("read %s: %r", f));
	return string d;
}

reader(pid: chan of int, started: int)
{
	pid <-= started;
	fd := sys->open("/dev/cons", Sys->OREAD);
	buf := array[64] of byte;
	for(;;){
		n := sys->read(fd, buf, 1 + ngot*7%23);
		if(n < 0)
			return;
		if(ngot + n > len got){
			g := array[2*len got + n] of byte;
			g[0:] = got[0:ngot];
			got = g;
		}
		got[ngot:] = buf[0:n];
		ngot += n;
	}
}

sync()
{
	b, i, g: string;
	if(readonly)
		sys->sleep(150);	# what is typed taken
	for(t := 0; t < WAIT; t += 20){
		(b, i) = (body, input);
		if(!readonly){
			b = readf("body");
			i = readf("input");
		}
		g = string got[0:ngot];
		if(b == body && i == input && g == want)
			return;
		sys->sleep(20);
	}
	if(b != body)
		differ("text", b, body);
	if(i != input)
		differ("input", i, input);
	differ("text read", g, want);
}

# fail, with where the two part
differ(what, s, m: string)
{
	for(i := 0; i < len s && i < len m && s[i] == m[i]; i++)
		;
	fail(sprint("the %s has %q at %d after %q, not %q", what,
		shown(some(s, i, i+40)), i, shown(some(m, i-40, i)), shown(some(m, i, i+40))));
}

some(s: string, i, j: int): string
{
	if(i < 0)
		i = 0;
	if(j > len s)
		j = len s;
	return s[i:j];
}

key(c: int)
{
	sys->fprint(kbd, "%c", c);
}

# what is typed and ended is read
taken()
{
	if(holding)
		return;
	for(i := len input; i > 0; i--)
		if(input[i-1] == '\n' || input[i-1] == EOT)
			break;
	for(j := 0; j < i; j++)
		if(input[j] != EOT)
			want[len want] = input[j];
	body += input[0:i];
	input = input[i:];
}

line(): int
{
	for(i := len input; i > 0 && input[i-1] != '\n'; i--)
		;
	return i;
}

nth(l: list of string, n: int): string
{
	for(; n > 0; n--)
		l = tl l;
	return hd l;
}

typed(c: int)
{
	key(c);
	if(raw){
		want[len want] = c;
		return;
	}
	if(c == '\n'){
		s := input[line():];
		back = -1;
		if(s != "" && (hist == nil || hd hist != s))
			hist = s :: hist;
	}
	input[len input] = c;
	if(c == '\n' || c == EOT)
		taken();
}

# a program's write, as the window shows it
printed(d: array of byte, s: string)
{
	if(sys->write(sys->fildes(1), d, len d) != len d)
		fail(sprint("write: %r"));
	o := "";
	for(i := 0; i < len s; i++)
		case s[i] {
		'\b' =>
			if(o != ""){
				if(o[len o - 1] != '\n')
					o = o[0:len o - 1];
			}else if(body != "" && body[len body - 1] != '\n')
				body = body[0:len body - 1];
		'\r' =>
			if(i+1 < len s && s[i+1] == '\n')
				;
			else if(o != "" && o[len o - 1] == '\n')
				;
			else
				o += "\n";
		0 =>
			o += "\ufffd";
		* =>
			o[len o] = s[i];
		}
	body += o;
}

chars := array[] of {'a', 'b', 'z', ' ', '{', '}', '\\', '"', '\'', '[', '$', ';', '%', 'é', '日', 16r1f680, '\t'};
outs := array[] of {"a", "word ", "\n", "\n", "\r\n", "\n\r", "\r", "\b", "\b\b", "é", "日本", "🚀", "{", "}", "\\", "[x]", "'", "%s", "\0", "\t"};

op(): string
{
	case r(15) {
	0 to 4 =>
		s := "";
		for(i := r(6); i >= 0; i--){
			c := chars[r(len chars)];
			typed(c);
			s[len s] = c;
		}
		return sprint("type %q", s);
	5 or 6 =>
		typed('\n');
		return "newline";
	7 =>
		if(raw)
			return nil;
		typed(EOT);
		sync();	# until it is read, the line it is in goes on
		return "^D";
	8 =>
		if(raw)
			return nil;
		sync();	# an ended line is being read
		key('\b');
		if(input != "")
			input = input[0:len input - 1];
		return "backspace";
	9 =>
		if(raw || line() == len input)
			return nil;
		sync();	# an ended line is being read
		key(21);
		input = input[0:line()];
		return "^U";
	10 =>
		if(raw)
			return nil;
		sync();
		if(!readonly && r(3) == 0){
			key(3);
			input = "";
			back = -1;
			return "^C";
		}
		key(27);
		holding = !holding;
		taken();
		return "escape";
	11 =>
		n := len hist;
		if(raw || n == 0 || readonly)
			return nil;
		sync();
		if(r(2)){
			key(16);
			if(back < n-1)
				input = input[0:line()] + nth(hist, ++back);
			return "^P";
		}
		key(14);
		if(back >= 0){
			s := "";
			if(--back >= 0)
				s = nth(hist, back);
			input = input[0:line()] + s;
		}
		return "^N";
	12 =>
		sync();
		if(raw)
			sys->fprint(ctl, "rawoff");
		else{
			if(holding)
				return nil;
			sys->fprint(ctl, "rawon");
			body += input;
			input = "";
		}
		raw = !raw;
		return sprint("raw %d", raw);
	* =>
		sync();
		s := "";
		for(i := r(8); i >= 0; i--)
			s += outs[r(len outs)];
		# in one write or two, the cut anywhere in a character
		d := array of byte s;
		for(i = r(len s); i < len s && special(s[i]); i++)
			;
		if(i < len s && i > 0 && !special(s[i-1])){
			n := len array of byte s[0:i];
			w := len array of byte s[i:i+1];
			k := r(w);
			if(k > 0){
				# the character cut is the second write's
				printed(d[0:n+k], s[0:i]);
				printed(d[n+k:], s[i:]);
				return sprint("print %q, cut at byte %d", shown(s), n+k);
			}
		}
		printed(d, s);
		return sprint("print %q", shown(s));
	}
	return nil;
}

shown(s: string): string
{
	t := "";
	for(i := 0; i < len s; i++)
		case s[i] {
		'\b' =>	t += "\\b";
		'\r' =>	t += "\\r";
		'\n' =>	t += "\\n";
		0 =>	t += "\\0";
		EOT =>	t += "^D";
		* =>	t[len t] = s[i];
		}
	return t;
}

special(c: int): int
{
	return c == '\b' || c == '\r' || c == '\n';
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	rand = load Rand Rand->PATH;
	ops := 400;
	args = tl args;
	while(args != nil && (hd args)[0] == '-'){
		case hd args {
		"-r" =>	readonly = 1;
		"-s" =>	args = tl args; seed = int hd args;
		"-n" =>	args = tl args; ops = int hd args;
		}
		args = tl args;
	}
	sys->pctl(Sys->NEWPGRP, nil);
	out = sys->create(hd args, Sys->OWRITE, 8r666);
	kbd = sys->open("/dev/keyboard", Sys->OWRITE);
	ctl = sys->open("/dev/consctl", Sys->OWRITE);
	if(kbd == nil || ctl == nil)
		fail(sprint("cannot start: %r"));
	if(!readonly){
		fd := sys->open("#sshell/fs", Sys->ORDWR);
		sys->create(MNT, Sys->OREAD, Sys->DMDIR|8r777);
		if(fd == nil || sys->mount(fd, nil, MNT, Sys->MREPL, nil) < 0)
			fail(sprint("cannot mount the window's files: %r"));
	}
	got = array[1024] of byte;
	pid := chan of int;
	spawn reader(pid, 1);
	<-pid;
	rand->init(seed);
	if(!readonly)
		body = readf("body");
	for(i := 0; i < ops; i++){
		if((s := op()) != nil)
			did = s :: did;
		if(r(3) == 0)
			sync();
	}
	sync();
	sys->fprint(out, "fuzz: ok\n");
	sys->fprint(sys->open("/prog/" + string sys->pctl(0, nil) + "/ctl", Sys->OWRITE), "killgrp");
}
