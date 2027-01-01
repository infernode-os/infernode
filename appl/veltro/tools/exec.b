implement ToolExec;

#
# exec - Execute shell command tool for Veltro agent
#
# Runs a shell command and returns output.
# Commands are executed via Inferno's sh(1).
#
# IMPORTANT: Inferno shell syntax differs from POSIX/bash:
#   - Use SINGLE quotes for strings: echo 'hello world'
#   - Double quotes do NOT work like bash
#   - One command a call: ; | & && || and substitutions are refused
#
# Usage:
#   Exec <command>
#
# Examples:
#   Exec cat /dev/sysname
#   Exec ls /appl
#   Exec echo 'hello world'
#   Exec wc -l /appl/cmd/cat.b
#
# Note: Double-quoted strings are auto-converted to single quotes.
# Security note: Commands run with agent's namespace/capabilities.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "sh.m";
	sh: Sh;

include "../tool.m";

ToolExec: module {
	init: fn(): string;
	name: fn(): string;
	doc:  fn(): string;
	exec: fn(args: string): string;
	schema: fn(): string;
};

# Limits
DEFAULT_TIMEOUT: con 30000;  # 30 seconds; 5 cut off a build half way
MAX_TIMEOUT: con 120000;     # 120 seconds, under the harness's bound on a call
MAX_OUTPUT: con 16384;       # 16KB max output kept
HEAD_OUTPUT: con 4096;       # of it, from the start; the rest is the end

init(): string
{
	sys = load Sys Sys->PATH;
	if(sys == nil)
		return "cannot load Sys";
	{
		if((m := load Sh Sh->PATH) != nil) {
			m->initialise();
			sh = m;
		}
	} exception {
	"fail:*" =>
		;	# what it loads is not visible yet: exec() tries again
	}
	# sh.dis may not be visible at init() time if tools9p's namespace
	# restriction hasn't yet bound sh.dis (exec not in the caps.tools
	# passed to restrictns, or called before restriction applies).
	# exec() will retry the load lazily when actually invoked.
	return nil;
}

name(): string
{
	return "exec";
}

doc(): string
{
	return "Exec - Run a program in the Inferno namespace\n\n" +
		"GUI/WM programs (wm/clock, /dis/wm/clock, /dis/wm/clock.dis) are\n" +
		"not run by Exec: use the launch tool, which puts them in the\n" +
		"presentation zone (e.g. 'launch clock'). Exec refuses them with an\n" +
		"error naming the launch call to make.\n\n" +
		"For non-GUI programs:\n" +
		"  Exec /dis/bind.dis -a /mnt/foo /n/bar\n" +
		"  Exec /dis/veltro/tools/someprogram.dis args\n\n" +
		"The namespace is restricted: standard Unix commands (echo, cat, ls)\n" +
		"are NOT available. Use the dedicated tools instead:\n" +
		"  read/write/edit  - file I/O\n" +
		"  list             - directory listing\n" +
		"  find/search/grep - search\n\n" +
		"IMPORTANT: Inferno shell syntax, not POSIX:\n" +
		"  - One command a call: a command with ; | & && || $name or a\n" +
		"    `{} ${} <{} >{} substitution is refused, not run in part\n" +
		"  - Single quotes for strings\n\n" +
		"Returns program output: all of it, or, when it is long, its start\n" +
		"and its end (where errors are), and how much was left out.\n" +
		"Default timeout: 30 seconds; -t <seconds> before the command sets\n" +
		"another (at most 120).";
}

schema(): string
{
	return "{" +
		"\"name\":\"exec\"," +
		"\"description\":\"Run a program inside the Inferno namespace via the shell. Inferno rc-style syntax, on one line: one pipeline (a | b | c), or commands with ; between them, not both. & && || and `{} substitution are refused outside quotes. Text in quotes is literal: 'it''s' is it's. GUI/wm apps are not run here \\u2014 use the launch tool for the presentation zone.\"," +
		"\"parameters\":{" +
			"\"type\":\"object\"," +
			"\"properties\":{" +
				"\"command\":{\"type\":\"string\",\"description\":\"Full command line, e.g. '/dis/bind.dis -a /mnt/foo /n/bar'.\"}," +
				"\"timeout\":{\"type\":\"string\",\"description\":\"Seconds to let it run. Optional; default 30, at most 120.\"}" +
			"}," +
			"\"required\":[\"command\"]" +
		"}" +
	"}";
}

exec(args: string): string
{
	if(sys == nil)
		init();

	if(sh == nil) {
		# (ready before another call, or a pipeline's processes, use it)
		m := load Sh Sh->PATH;
		if(m == nil)
			return "error: cannot load shell module (exec requires sh.dis; pass 'exec' to tools9p)";
		{
			m->initialise();
		} exception e {
		"fail:*" =>
			return "error: cannot start the shell: " + e;
		}
		sh = m;
	}

	# Parse command
	cmd := args;

	# Strip leading/trailing whitespace
	while(len cmd > 0 && (cmd[0] == ' ' || cmd[0] == '\t'))
		cmd = cmd[1:];

	# -t <seconds>: how long it may run
	timeoutms := DEFAULT_TIMEOUT;
	if(len cmd > 3 && cmd[0:3] == "-t ") {
		i := 3;
		while(i < len cmd && cmd[i] == ' ')
			i++;
		# (A count of 0, or one large enough to wrap to it or below,
		# left "-t" in the command, which the shell then looked for.)
		secs := 0;
		digits := 0;
		for(; i < len cmd && cmd[i] >= '0' && cmd[i] <= '9'; i++) {
			if(secs <= MAX_TIMEOUT)
				secs = secs * 10 + cmd[i] - '0';
			digits++;
		}
		if(digits == 0 || secs == 0 || (i < len cmd && cmd[i] != ' ' && cmd[i] != '\t'))
			return sys->sprint("error: -t takes a number of seconds, 1 to %d, then the command", MAX_TIMEOUT / 1000);
		timeoutms = secs * 1000;
		if(secs > MAX_TIMEOUT / 1000)
			timeoutms = MAX_TIMEOUT;
		while(i < len cmd && (cmd[i] == ' ' || cmd[i] == '\t'))
			i++;
		cmd = cmd[i:];
	}
	while(len cmd > 0 && (cmd[len cmd - 1] == ' ' || cmd[len cmd - 1] == '\t' || cmd[len cmd - 1] == '\n'))
		cmd = cmd[0:len cmd - 1];

	# A command that is one quoted string is what is in the quotes.
	# (The first and last quote of "'a' | grep 'b'" are not a pair.)
	cmd = unwrap(cmd);

	# Strip trailing & — model sometimes appends it for "background" but
	# exec handles GUI launch asynchronously; & breaks firstword detection
	while(len cmd > 0 && cmd[len cmd - 1] == '&')
		cmd = cmd[0:len cmd - 1];
	while(len cmd > 0 && (cmd[len cmd - 1] == ' ' || cmd[len cmd - 1] == '\t'))
		cmd = cmd[0:len cmd - 1];

	if(cmd == "")
		return "error: usage: Exec <command>";

	# Inferno's sh quotes with ' alone; from here on the command is as
	# the shell will read it.
	cmd = convertquotes(cmd);

	# One line, that ends with the call.  The name space is the boundary
	# (each command of a pipeline is one this call was granted); this
	# refuses, rather than changes, what the call would not do as
	# written.  Such characters were once taken out and the rest run:
	# "a ; b" ran a with b as an argument, and nothing said so.
	if((what := refused(cmd)) != nil)
		return "error: exec does not take " + what + " (nothing was run)";
	(stages, bad) := pipeline(cmd);
	if(bad != nil)
		return "error: exec does not take " + bad + " (nothing was run)";

	# GUI programs are refused with a pointer to launch, wherever in the
	# line they are run.
	for(wl := commands(cmd); wl != nil; wl = tl wl)
		if((gui := guiprogram(hd wl)) != nil)
			return gui;

	# The command, its pipe, its wait file and its process control are
	# all opened by a process with a file descriptor group of its own.
	# Every tool call of a tool server shares one group, and the command
	# was given that group's descriptors 0, 1 and 2: whatever any call
	# had open there at that moment (another call's directory, a pipe of
	# its copy-on-write mount, a process control file).
	answer := chan[1] of string;
	spawn supervise(stages, timeoutms, answer);
	return <-answer;
}

supervise(stages: array of string, timeoutms: int, answer: chan of string)
{
	{
		answer <-= capture(stages, timeoutms);
	} exception e {
	"*" =>
		answer <-= "error: exec: " + e;
	}
}

capture(stages: array of string, timeoutms: int): string
{
	# Nothing of the caller's, and /dev/null as 0, 1 and 2 for as long as
	# this process lives: the command keeps 0, and nothing opened below
	# is taken for a standard descriptor.
	if(sys->pctl(Sys->NEWFD, nil) < 0)
		return sys->sprint("error: cannot isolate descriptors: %r");
	std := array[3] of ref Sys->FD;
	for(n := 0; n < len std; n++) {
		std[n] = sys->open("/dev/null", Sys->ORDWR);
		if(std[n] == nil || std[n].fd != n)
			return sys->sprint("error: cannot open /dev/null for the command: %r");
	}

	# Create pipe for capturing output
	fds := array[2] of ref Sys->FD;
	if(sys->pipe(fds) < 0)
		return sys->sprint("error: cannot create pipe: %r");

	# Spawn command execution
	# Buffered capacity 1: goroutines can complete their send and exit
	# even after the alt has moved on, preventing indefinite blocking.
	result := chan[1] of string;
	ctlch := chan[1] of ref Sys->FD;
	release := chan[1] of int;
	spawn runcommand(stages, fds[1], result, ctlch, release);
	fds[1] = nil;

	# Hold an already-open capability to the worker's process control. The
	# leader remains alive until cleanup, so descendants cannot make the group
	# unnameable by letting the leader exit first.
	groupctl := <-ctlch;

	# Read output with timeout
	output := "";
	done := 0;
	timedout := 0;

	timeout := chan[1] of int;
	spawn timer(timeout, timeoutms);

	reader := chan[1] of string;
	quit := chan[1] of int;
	spawn readoutput(fds[0], reader, quit);

	# A long output is kept as its start and its end, and the command
	# runs to its finish: cut off at the cap, a build or a test run was
	# killed half way, and its errors, at the end, were lost.
	omitted := 0;
	while(!done) {
		alt {
		s := <-reader =>
			if(s == nil) {
				done = 1;
			} else {
				output += s;
				if(len output > 2 * MAX_OUTPUT) {
					drop := len output - (MAX_OUTPUT - HEAD_OUTPUT);
					omitted += drop - HEAD_OUTPUT;
					output = output[0:HEAD_OUTPUT] + output[drop:];
				}
			}
		<-timeout =>
			output += sys->sprint("\n... (timeout after %d seconds)", timeoutms / 1000);
			done = 1;
			timedout = 1;
		}
	}
	if(len output > MAX_OUTPUT) {
		drop := len output - (MAX_OUTPUT - HEAD_OUTPUT);
		omitted += drop - HEAD_OUTPUT;
		output = output[0:HEAD_OUTPUT] + output[drop:];
	}
	if(omitted > 0)
		output = output[0:HEAD_OUTPUT] +
			sys->sprint("\n... [%d bytes of output left out] ...\n", omitted) +
			output[HEAD_OUTPUT:];

	# Tell the reader nobody is listening.  A command still printing at
	# the timeout left it blocked for good in a send on a full channel,
	# with the pipe: one process and one pipe a timed-out call.
	quit <-= 1;
	fds[0] = nil;

	# Collect the command's exit status.  If it has not finished on its own
	# it is still running after we stopped reading (timeout or output cap):
	# leaving it alive orphans a process outside this tool's accounting.
	# Two abandoned limbo.dis compiles left this way are what faulted the
	# emulator in the escape campaign (INFR-421).  Kill the worker's whole
	# descendant process tree so a command cannot escape cleanup with NEWPGRP;
	# a killed group leader
	# will not report back, so do not block waiting for it.
	# At the end of its output every process that had the pipe is done, and
	# the status is on its way.
	err := "";
	finished := 0;
	if(timedout) {
		alt {
		err = <-result =>
			finished = 1;
		* =>
			;
		}
	} else {
		alt {
		err = <-result =>
			finished = 1;
		<-timeout =>
			;
		}
	}
	killed := killtree(groupctl);
	# A leader that could not be killed waited for ever to be: let it go.
	if(!killed)
		release <-= 1;
	if(!finished) {
		if(killed)
			output += "\n... (command still running at return; process tree terminated)";
		else
			output += "\n... (command still running at return; process tree could not be terminated)";
	}

	if(output == "" && err != "")
		return "error: " + err;

	if(err != "")
		output += "\n(exit: " + err + ")";

	if(output == "")
		return "(no output)";

	return output;
}

# Run command in a separate thread with isolated fd group.
# NEWFD prevents dup from affecting other goroutines' stdout/stderr.
runcommand(stages: array of string, outfd: ref Sys->FD, result: chan of string, ctlch: chan of ref Sys->FD, release: chan of int)
{
	# Become a process-group leader so the parent can kill this command and
	# everything it spawns as one unit if it overruns its deadline (INFR-421).
	# NEWPGRP returns this proc's pid, which is also the new group id.
	pid := sys->pctl(Sys->NEWPGRP, nil);
	ctl := sys->open("#p/" + string pid + "/ctl", Sys->OWRITE);
	ctlch <-= ctl;
	if(ctl == nil) {
		result <-= sys->sprint("cannot open private process control: %r");
		return;
	}
	ctl = nil;

	# Open this worker's wait channel before NODEVS. The shell normally reaches
	# it through #p or ambient /prog; retaining this one FD lets the namespace
	# hide every process directory, including writable sibling ctl files.
	waitfd := sys->open("#p/" + string pid + "/wait", Sys->OREAD);
	if(waitfd == nil) {
		result <-= sys->sprint("cannot open private wait channel: %r");
		return;
	}
	# The command's descriptors: 0 is the /dev/null capture() opened, 1
	# and 2 are the pipe, and the wait file is the only other.  (0, 1 and
	# 2 were kept from the group all tool calls share.)
	ofd := outfd.fd;
	if(sys->pctl(Sys->NEWFD, 0 :: ofd :: waitfd.fd :: nil) < 0) {
		result <-= sys->sprint("cannot isolate descriptors: %r");
		return;
	}

	# Redirect stdout/stderr to pipe; a command with no way to say
	# anything is not run
	if(sys->dup(ofd, 1) != 1 || sys->dup(ofd, 2) != 2) {
		result <-= sys->sprint("cannot set up the command's output: %r");
		return;
	}
	outfd = nil;
	# and not the pipe a third time, under the number it was made with
	if(sys->pctl(Sys->NEWFD, 0 :: 1 :: 2 :: waitfd.fd :: nil) < 0) {
		result <-= sys->sprint("cannot isolate descriptors: %r");
		return;
	}

	# A pipeline's processes open their own wait files, so they are
	# started before devices are given up and run nothing until after.
	resc := chan[len stages] of (int, string);
	gochan := chan of int;
	fin := chan of int;
	err: string;
	if(len stages > 1)
		err = startstages(stages, gochan, resc, fin);
	if(err == nil && sys->pctl(Sys->NODEVS, nil) < 0)
		err = sys->sprint("cannot disable device attachment: %r");
	if(err != nil) {
		# (what was started is waiting, and goes with the process tree)
		result <-= err;
	} else if(len stages == 1)
		result <-= sh->systemfd(nil, stages[0], waitfd);
	else {
		waitfd = nil;
		sys->pctl(Sys->NEWFD, nil);
		for(i := 0; i < len stages; i++)
			gochan <-= 1;
		result <-= stagestatus(resc, len stages);
	}

	# Keep the leader alive until the parent has reaped the whole tree. Drop
	# every descriptor first so the output reader reaches EOF.
	waitfd = nil;
	sys->pctl(Sys->NEWFD, nil);
	<-release;
	if(err == nil && len stages > 1)
		for(j := 0; j < len stages; j++)
			fin <-= 1;
}

# Start a process for each command of a pipeline, joined by pipes: the first
# has this one's input and the last its output.  The shell's own | asks
# /prog for the wait file of each process it makes, and /prog is not in the
# command's name space; here each opens its own, as runcommand does, and is
# in the same process tree.
startstages(stages: array of string, gochan: chan of int, resc: chan of (int, string), fin: chan of int): string
{
	n := len stages;
	ready := chan of string;
	in := 0;
	inref: ref Sys->FD;
	err: string;
	for(i := 0; i < n; i++) {
		out := 1;
		p := array[2] of ref Sys->FD;
		if(i < n - 1) {
			if(sys->pipe(p) < 0)
				return sys->sprint("cannot create pipe: %r");
			out = p[1].fd;
		}
		spawn stage(i, stages[i], in, out, ready, gochan, resc, fin);
		if((e := <-ready) != nil)
			err = e;
		inref = p[0];
		if(inref != nil)
			in = inref.fd;
	}
	return err;
}

stage(i: int, cmd: string, in, out: int, ready: chan of string, gochan: chan of int, resc: chan of (int, string), fin: chan of int)
{
	waitfd := sys->open("#p/" + string sys->pctl(0, nil) + "/wait", Sys->OREAD);
	if(waitfd == nil) {
		ready <-= sys->sprint("cannot open private wait channel: %r");
		return;
	}
	if(sys->pctl(Sys->NEWFD, in :: out :: 2 :: waitfd.fd :: nil) < 0 ||
	   sys->dup(in, 0) != 0 || sys->dup(out, 1) != 1 ||
	   sys->pctl(Sys->NEWFD, 0 :: 1 :: 2 :: waitfd.fd :: nil) < 0) {
		ready <-= sys->sprint("cannot set up a pipeline: %r");
		return;
	}
	ready <-= nil;
	<-gochan;
	err: string;
	{
		err = sh->systemfd(nil, cmd, waitfd);
	} exception e {
	"*" =>
		err = e;
	}
	# Its ends of the pipes are closed, and it stays until the whole tree
	# is killed, as the leader does.
	waitfd = nil;
	sys->pctl(Sys->NEWFD, nil);
	resc <-= (i, err);
	<-fin;
}

# The status of a pipeline: each command's, as sh(1) gives it, or nil if
# none failed.
stagestatus(resc: chan of (int, string), n: int): string
{
	st := array[n] of string;
	failed := 0;
	for(k := 0; k < n; k++) {
		(i, e) := <-resc;
		st[i] = e;
		if(e != nil)
			failed = 1;
	}
	if(!failed)
		return nil;
	r := st[0];
	for(k = 1; k < n; k++)
		r += "|" + st[k];
	return r;
}

# Kill through the ctl opened before the worker dropped device attachment.
killtree(ctl: ref Sys->FD): int
{
	if(ctl == nil)
		return 0;
	msg := array of byte "killtree";
	return sys->write(ctl, msg, len msg) == len msg;
}

# Timer thread
timer(ch: chan of int, ms: int)
{
	sys->sleep(ms);
	ch <-= 1;
}

# Read output from fd
readoutput(fd: ref Sys->FD, ch: chan of string, quit: chan of int)
{
	buf := array[4096] of byte;
	for(;;) {
		n := sys->read(fd, buf, len buf);
		s: string;
		if(n > 0)
			s = string buf[0:n];
		alt {
		ch <-= s =>
			if(n <= 0)
				return;
		<-quit =>
			return;
		}
	}
}

# A command wholly inside one pair of quotes, without them; any other as it is.
unwrap(s: string): string
{
	if(len s < 2 || (s[0] != '\'' && s[0] != '"'))
		return s;
	q := s[0];
	r := "";
	for(i := 1; i < len s; i++) {
		if(q == '"' && s[i] == '\\' && i + 1 < len s && s[i+1] == '"') {
			r[len r] = s[++i];
			continue;
		}
		if(s[i] != q) {
			r[len r] = s[i];
			continue;
		}
		if(i == len s - 1)
			return r;
		if(q == '"' || s[i+1] != '\'')
			return s;
		r[len r] = s[++i];
	}
	return s;
}

# The command with each "..." as '...', which is how Inferno's sh quotes: '
# inside is doubled, and \" is a ".  What is in '...' already is left alone:
# awk '{print "x"}' had its " changed, which ended the quoted string.
convertquotes(s: string): string
{
	r := "";
	for(i := 0; i < len s; i++) {
		case s[i] {
		'\'' =>
			# (a doubled ' is the end of one string and the start of another)
			r[len r] = s[i];
			for(i++; i < len s && s[i] != '\''; i++)
				r[len r] = s[i];
			if(i < len s)
				r[len r] = '\'';
		'\\' =>
			if(i + 1 < len s && s[i+1] == '"') {
				r += "'\"'";
				i++;
			} else
				r[len r] = s[i];
		'"' =>
			r[len r] = '\'';
			for(i++; i < len s && s[i] != '"'; i++) {
				if(s[i] == '\\' && i + 1 < len s && s[i+1] == '"')
					i++;
				else if(s[i] == '\'')
					r[len r] = '\'';
				r[len r] = s[i];
			}
			if(i < len s)
				r[len r] = '\'';
		* =>
			r[len r] = s[i];
		}
	}
	return r;
}

# What in a command exec does not take, or nil.  s is as convertquotes
# leaves it, so ' is the only quote and what is inside a pair is literal.
#
# Not taken: & (a command that outlives the line), && and ||, a second line,
# and the substitutions `{cmd}, ${cmd}, <{cmd} and >{cmd}.
refused(s: string): string
{
	quoted := 0;
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c == '\'') {
			quoted = !quoted;
			continue;
		}
		if(quoted)
			continue;
		case c {
		'`' =>
			return "a ` substitution";
		'&' =>
			if(i + 1 < len s && s[i+1] == '&')
				return "'&&' (use ;)";
			return "'&' (a command in the background)";
		'|' =>
			# (&& and || are commands of sh-std(1), which is not here)
			if(i + 1 < len s && s[i+1] == '|')
				return "'||'";
		'\n' or '\r' =>
			return "a second line (use ;)";
		'$' or '<' or '>' =>
			for(j := i + 1; j < len s && (s[j] == ' ' || s[j] == '\t'); j++)
				;
			if(j < len s && s[j] == '{')
				return s[i:i+1] + "{} (a substitution)";
		}
	}
	if(quoted)
		return "a quote that is not closed";
	return nil;
}

# The commands of the line's pipeline, or the whole line if it is none.  A
# pipe among commands with ; between them, or inside {}, would be the
# shell's own, which cannot run here (startstages): refused.
pipeline(s: string): (array of string, string)
{
	l: list of string;
	n := 0;
	start := 0;
	depth := 0;
	semi := 0;
	quoted := 0;
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c == '\'')
			quoted = !quoted;
		if(quoted)
			continue;
		case c {
		'{' or '(' =>
			depth++;
		'}' or ')' =>
			depth--;
		';' =>
			if(depth == 0)
				semi = 1;
		'|' =>
			if(depth != 0)
				return (nil, "a pipe inside {}");
			if(i + 1 < len s && s[i+1] == '[')
				return (nil, "'|['");
			l = s[start:i] :: l;
			n++;
			start = i + 1;
		}
	}
	if(n > 0 && semi)
		return (nil, "both | and ; in one line (make a call for each)");
	a := array[n + 1] of string;
	a[n] = s[start:];
	for(; l != nil; l = tl l)
		a[--n] = hd l;
	if(len a > 1)
		for(i = 0; i < len a; i++)
			if(sys->tokenize(a[i], " \t").t0 == 0)
				return (nil, "a | with no command beside it");
	return (a, nil);
}

# The first word of each command in the line: at its start, and after each
# | ; { and } outside quotes.
commands(s: string): list of string
{
	l: list of string;
	quoted := 0;
	first := 1;
	word := "";
	for(i := 0; i <= len s; i++) {
		c := ' ';
		if(i < len s)
			c = s[i];
		if(c == '\'') {
			quoted = !quoted;
			continue;
		}
		sep := !quoted && (c == '|' || c == ';' || c == '{' || c == '}');
		if(first && !sep && (quoted || (c != ' ' && c != '\t'))) {
			word[len word] = c;
			continue;
		}
		if(first && word != "") {
			l = word :: l;
			word = "";
			first = 0;
		}
		if(sep)
			first = 1;
	}
	return l;
}

# Why a command is not run here, if it is a GUI program, or nil.  Taken three
# ways: /dis/wm/clock.dis, /dis/wm/clock and wm/clock.  Other commands are
# the shell's to find.
guiprogram(word: string): string
{
	dispath := "";
	if(len word > 4 && word[len word - 4:] == ".dis")
		dispath = word;
	else {
		dispath = word + ".dis";
		if(word[0] != '/')
			dispath = "/dis/" + dispath;
		(ok, nil) := sys->stat(dispath);
		if(ok < 0)
			return nil;
	}
	# Xenith would try to take over the display.
	if(len dispath >= 10 && dispath[len dispath - 10:] == "xenith.dis")
		return "error: use 'launch xenith' — exec cannot target the presentation zone for xenith";
	# /dis/wm/* apps are wmclient programs: they belong in the
	# presentation zone, which only the launch tool reaches (through
	# /mnt/ui's presentation/ctl).  exec has no display to give them.
	if(len dispath > 8 && dispath[0:8] == "/dis/wm/") {
		appname := dispath[8:len dispath - 4];
		return "error: use 'launch " + appname + "' — exec cannot open GUI apps; launch puts them in the presentation zone";
	}
	return nil;
}
