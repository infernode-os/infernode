implement ToolLimbo;

#
# limbo - Author Limbo source code via the dedicated Limbo-trained
# model (devstral-limbo-v3:latest). Routes the request to that
# model's /mnt/llm session, returns the fenced source.
#
# Why this exists: gpt-oss/low is the action-loop orchestrator
# (fast, no chat-template leakage) but cannot author Limbo —
# 0/10 compile-pass on standard scenarios because the base has
# no Limbo training. devstral-limbo-v3 is the dedicated Limbo
# author (10/10 compile-pass on the same scenarios). This tool
# gives the orchestrator a way to delegate Limbo authoring
# without polluting its own dispatch flow.
#
# v0 ships routing only. Follow-ups (tracked in IOL/INFR Jira):
#   - compile-gate-in-the-loop: pipe response through
#     tools/compile_gate/local.sh, return error if non-compiling
#     so the orchestrator can re-prompt with the gate's stderr.
#   - per-request budget guard against runaway re-prompt loops.
#   - session reuse across multiple calls in same Veltro request.
#
# See docs/LLM-AS-TOOL.md and docs/V4-LEARNINGS.md (in the
# infernode-os-llm repo) for the full design rationale.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "string.m";
	str: String;

include "../tool.m";

ToolLimbo: module {
	init: fn(): string;
	name: fn(): string;
	doc:  fn(): string;
	exec: fn(args: string): string;
	schema: fn(): string;
};

# Hosted Limbo compiler is a Command-style module loaded dynamically in gate().
Command: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

# Configuration. LIMBO_MODEL_DEFAULT is the Ollama tag of the dedicated
# Limbo-author LoRA when one is installed. Anyone running InferNode without
# that specific model (the common case for end users) gets the override
# from /lib/veltro/limbo-model, or - if that file is absent or empty -
# the tool falls back to the main session model (we just don't write
# /model on the new session, leaving llmsrv on its configured default).
LIMBO_MODEL_DEFAULT: con "devstral-limbo-v3:latest";
LIMBO_MODEL_FILE:    con "/lib/veltro/limbo-model";
GATEDIR:             con "/tmp/veltro/scratch";	# the tool's workspace: its namespace's writable /tmp
LIMBO_SYSTEM:   con "You are an expert Limbo programmer for the Inferno operating system. When given a description, respond with one complete, compilable Limbo source file inside a single ```limbo code fence. Do not add explanation outside the code fence.";

# With no Limbo-trained author, the session's own model writes the file, and
# told only the line above, gpt-oss wrote Go (import "fmt", main(), do ... od):
# none of six compiled.  With the rules below and one whole program, five of
# six did.  The trained author is given the line it was trained on.
LIMBO_PRIMER: con "\n\nLimbo is not Go, C or Python. Its rules:\n" +
	"- A file begins `implement Name;`, includes the modules it uses (`include \"sys.m\"; sys: Sys;`, `include \"draw.m\";`), and declares itself: `Name: module { init: fn(ctxt: ref Draw->Context, argv: list of string); };`\n" +
	"- Execution starts in init; modules are loaded there: `sys = load Sys Sys->PATH;`\n" +
	"- Print with sys->print(\"%d\\n\", x) (-> calls a module's function). There is no fmt, no import of packages, no main.\n" +
	"- Declarations: `x := 0;` declares and assigns; `x: int;` declares; `x = 1;` assigns. Statements end with ;\n" +
	"- Loops and conditions are C-like with parentheses and braces: for(i := 0; i < n; i++) { ... }  if(x > 0) { ... } else { ... }\n" +
	"- Comments begin with # and run to the end of the line.\n" +
	"- Command-line arguments: argv is a list of string; tl argv skips the program name, hd gives the first; int s converts a string.\n" +
	"- big is a 64-bit integer: a := big 0; printed with %bd.\n\n" +
	"A complete example:\n```limbo\nimplement Count;\n\ninclude \"sys.m\";\n\tsys: Sys;\ninclude \"draw.m\";\n\n" +
	"Count: module\n{\n\tinit: fn(ctxt: ref Draw->Context, argv: list of string);\n};\n\n" +
	"# Print 1..n, n from the first argument (default 5).\n" +
	"init(nil: ref Draw->Context, argv: list of string)\n{\n\tsys = load Sys Sys->PATH;\n\tn := 5;\n" +
	"\tif(argv != nil && tl argv != nil)\n\t\tn = int hd tl argv;\n" +
	"\tfor(i := 1; i <= n; i++)\n\t\tsys->print(\"%d\\n\", i);\n}\n```";

LLMROOT: con "/mnt/llm";
MAX_RESPONSE: con 65536;

init(): string
{
	sys = load Sys Sys->PATH;
	if(sys == nil)
		return "cannot load Sys";
	str = load String String->PATH;
	if(str == nil)
		return "cannot load String";
	return nil;
}

name(): string
{
	return "limbo";
}

doc(): string
{
	return "limbo - Author a complete, compilable Limbo source file.\n\n" +
		"Args: a natural-language description of what the program should do.\n" +
		"Returns: the source code in a ```limbo code fence.\n\n" +
		"Use this whenever the user asks for Limbo, .b files, Inferno modules, " +
		"or any code that needs to run on Inferno.\n\n" +
		"A new file is written by a Limbo-trained model when one is " +
		"configured (/lib/veltro/limbo-model), else by the session's model " +
		"with Limbo's rules in hand, and is compiled before it is returned. " +
		"A file you have may be edited directly; limbo compile checks it.\n\n" +
		"Example:\n" +
		"  limbo a Cat command that copies stdin to stdout if argv is " +
		"empty, or concatenates each named file to stdout otherwise\n\n" +
		"To check a Limbo file you have (written, edited, been given):\n" +
		"  limbo compile /tmp/veltro/scratch/cat.b\n" +
		"reports whether it compiles, with the compiler's errors.";
}

# Returns a non-empty token-name if the description looks like code
# the orchestrator wrote itself rather than a natural-language request.
# Empty return = looks like a description, OK to pass through.
# Detection is heuristic (tokens that are unambiguously code-shaped);
# the false-positive cost is low (orchestrator gets a clear error and
# re-prompts), the false-negative cost is high (devstral gets garbage).
codeshape(s: string): string
{
	# Multi-char language-marker tokens. Order matters: longer first.
	patterns := array[] of {
		"package main", "func main(", "func main {", "import \"",
		"#include", "include \"sys.m\"", "implement ", "<?php",
		"def main", "public static void", "console.log",
		"fmt.Println",
	};
	for(i := 0; i < len patterns; i++) {
		if(strstr(s, patterns[i]) >= 0)
			return patterns[i];
	}
	# Single-char tokens: braces and semicolons are decisive in this
	# arg context (no description should contain them). Allow common
	# punctuation: . , ' " - / etc.
	for(j := 0; j < len s; j++) {
		c := s[j];
		if(c == '{' || c == '}')
			return "{ or } (curly brace — code shape)";
		if(c == ';')
			return "; (semicolon — code shape)";
	}
	return "";
}

# strstr — substring search; returns first index or -1.
strstr(s, sub: string): int
{
	if(len sub == 0)
		return 0;
	for(i := 0; i + len sub <= len s; i++) {
		if(s[i:i+len sub] == sub)
			return i;
	}
	return -1;
}

# Write `data` to the file at `path`, replacing existing contents.
writefile(path: string, data: string): string
{
	fd := sys->open(path, Sys->OWRITE);
	if(fd == nil)
		return sys->sprint("error: cannot open %s for write: %r", path);
	buf := array of byte data;
	n := sys->write(fd, buf, len buf);
	if(n != len buf)
		return sys->sprint("error: short write to %s (%d of %d)", path, n, len buf);
	return nil;
}

# Read the Limbo author override model name from /lib/veltro/limbo-model.
# Returns the tag (stripped) if the file exists and is non-empty;
# returns "" if the file is missing or empty - the caller leaves the
# llmsrv session on its default model in that case.
readlimbomodel(): string
{
	(s, err) := readfile(LIMBO_MODEL_FILE);
	if(err != nil)
		return "";
	# Strip whitespace; reject obvious junk.
	while(len s > 0 && (s[0] == ' ' || s[0] == '\t' || s[0] == '\n' || s[0] == '\r'))
		s = s[1:];
	while(len s > 0 && (s[len s - 1] == ' ' || s[len s - 1] == '\t' || s[len s - 1] == '\n' || s[len s - 1] == '\r'))
		s = s[:len s - 1];
	return s;
}

# Read `path` fully (handles synthetic 9P files with length=0).
readfile(path: string): (string, string)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return ("", sys->sprint("error: cannot open %s: %r", path));
	CHUNK: con 8192;
	buf := array[CHUNK] of byte;
	total := 0;
	for(;;) {
		if(total >= len buf) {
			nb := array[len buf * 2] of byte;
			nb[0:] = buf;
			buf = nb;
		}
		if(total >= MAX_RESPONSE)
			break;
		n := sys->read(fd, buf[total:], len buf - total);
		# (a read the server refused was taken for the end of the
		# file: "cannot allocate session" came back as an empty id)
		if(n < 0)
			return ("", sys->sprint("error: cannot read %s: %r", path));
		if(n == 0)
			break;
		total += n;
	}
	return (string buf[0:total], nil);
}

schema(): string
{
	return "{" +
		"\"name\":\"limbo\"," +
		"\"description\":\"Write a new Limbo source file from a description (it is compiled before it is returned), or check that a Limbo file compiles: compile <path>. Use it for new Limbo, .b files and Inferno modules; a file you have may be edited directly, then compiled with this tool.\"," +
		"\"parameters\":{" +
			"\"type\":\"object\"," +
			"\"properties\":{" +
				"\"description\":{\"type\":\"string\",\"description\":\"Natural-language description of the program: what it should do, command-line arguments, and any specific module dependencies. Or, to check a Limbo file you already have: compile <absolute path of the .b file>, which reports whether it compiles, with the compiler's errors.\"}," +
				"\"path\":{\"type\":\"string\",\"description\":\"Where to save the new file, e.g. /tmp/veltro/scratch/fib.b: in the workspace or a folder granted read-write, as for the write tool. Without it the source is only returned, not saved anywhere.\"}" +
			"}," +
			"\"required\":[\"description\"]" +
		"}" +
	"}";
}

exec(args: string): string
{
	if(sys == nil) {
		err := init();
		if(err != nil)
			return "error: " + err;
	}

	desc := args;
	while(len desc > 0 && (desc[0] == ' ' || desc[0] == '\t' || desc[0] == '\n'))
		desc = desc[1:];
	while(len desc > 0 && (desc[len desc - 1] == ' ' || desc[len desc - 1] == '\t' || desc[len desc - 1] == '\n'))
		desc = desc[:len desc - 1];

	if(desc == "")
		return "error: usage: limbo [-o <file.b>] <description-of-what-to-write> | limbo compile <file.b>";

	# -o <file.b>: save what is written there.  Asked to "save it as
	# fib.b", the tool returned the source and saved nothing; gpt-oss took
	# the file to exist, wrote nothing itself, and told the user it did.
	outpath := "";
	if(len desc > 3 && desc[0:3] == "-o ") {
		rest := desc[3:];
		for(k := 0; k < len rest && rest[k] != ' '; k++)
			;
		outpath = rest[0:k];
		desc = rest[k:];
		while(len desc > 0 && desc[0] == ' ')
			desc = desc[1:];
		if(desc == "")
			return "error: usage: limbo -o <file.b> <description-of-what-to-write>";
		# Where the source is saved is held to what write and edit are:
		# the workspace or the most specific rw grant.  It was any path
		# the name space let be created, so a directory granted
		# read-only inside one granted read-write was written to.
		# Asked before the model is, so nothing is written for nothing.
		if(len outpath < 3 || outpath[len outpath - 2:] != ".b")
			return "error: the path to save to must be an absolute path ending in .b (" + outpath + ")";
		if((gerr := checkreadonly(outpath)) != nil)
			return gerr + "; nothing written";
	}

	# compile <path>: check a Limbo source file the agent has (written,
	# edited, been given) with the hosted compiler.  The way to know code
	# compiles without a shell: no command runs but the compiler.
	if(len desc > 8 && desc[0:8] == "compile ") {
		path := desc[8:];
		while(len path > 0 && (path[0] == ' ' || path[0] == '\t'))
			path = path[1:];
		return compilefile(path);
	}

	# 0. Args validation — orchestrators trained for code generation
	#    sometimes pass their own (wrong-language) source as args
	#    instead of a description. Catch the obvious cases and return
	#    a structured error so the orchestrator can re-prompt with
	#    a real description. Verified V4-PLAN finding: gpt-oss/low
	#    passed `args="package main\nimport \"fmt\"\nfunc main(){...}"`
	#    when asked for Limbo hello-world; devstral got Go-as-prompt
	#    and produced unrelated Limbo. (See INFR-2 v0 e2e findings.)
	bad := codeshape(desc);
	if(bad != "") {
		return "error: limbo tool received code-shaped input as args (token: " + bad + ").\n" +
			"Args must be a natural-language DESCRIPTION of what the program should do, " +
			"not source code. Re-call with a description.\n" +
			"Example: \"write a Limbo hello-world that prints 'hello, limbo'\"\n" +
			"Not:     \"package main; func main() {...}\"\n" +
			"If you have source in another language and want it ported, frame args as: " +
			"\"port this Python <description>: <source>\".";
	}

	# 1. Create a fresh session via /mnt/llm/new
	(idstr, rerr) := readfile(LLMROOT + "/new");
	if(rerr != nil)
		return "error: cannot create session (is /mnt/llm mounted? is serve-llm running?): " + rerr;
	# str->drop only strips LEADING chars; trim both ends manually so a
	# trailing newline doesn't end up in the session-dir path.
	while(len idstr > 0 && (idstr[0] == ' ' || idstr[0] == '\t' || idstr[0] == '\n' || idstr[0] == '\r'))
		idstr = idstr[1:];
	while(len idstr > 0 && (idstr[len idstr - 1] == ' ' || idstr[len idstr - 1] == '\t' || idstr[len idstr - 1] == '\n' || idstr[len idstr - 1] == '\r'))
		idstr = idstr[:len idstr - 1];
	if(idstr == "")
		return "error: /mnt/llm/new returned empty session id";

	sessdir := sys->sprint("%s/%s", LLMROOT, idstr);
	# The session is the tool's for this call alone: closed after, on every
	# way out.  Left open, each call kept one, and on a gateway shared by
	# many clients they reached its limit (128) and every agent after was
	# refused a session ("cannot allocate session").
	r := author(sessdir, idstr, desc, outpath);
	writefile(sessdir + "/ctl", "close");
	return r;
}

author(sessdir, idstr, desc, outpath: string): string
{

	# 2. Optionally override the session model. If the user has configured
	#    a dedicated Limbo author at /lib/veltro/limbo-model, use it.
	#    Otherwise (the common case for fresh installs), leave the session
	#    on the main /lib/ndb/llm model - quality is lower but the tool at
	#    least returns a response instead of "model not found".
	limbomodel := readlimbomodel();
	werr: string;
	if(limbomodel != "") {
		werr = writefile(sessdir + "/model", limbomodel);
		if(werr != nil)
			return werr;
	}

	# 2a. Clear reasoning_effort. The serve-llm daemon default is "low"
	#     (set via -r flag) for the gpt-oss orchestrator's benefit, but
	#     devstral-limbo-v3 (and most local models) don't support
	#     reasoning_effort and Ollama returns 500 if it's set. Per-session
	#     writable file added in llmsrv (Qreasoning) for exactly this case.
	werr = writefile(sessdir + "/reasoning", "");
	if(werr != nil)
		return werr;

	# 3. Set the focused system prompt for code authoring.
	system := LIMBO_SYSTEM;
	if(limbomodel == "")
		system += LIMBO_PRIMER;
	werr = writefile(sessdir + "/system", system);
	if(werr != nil)
		return werr;

	# 4. Send the prompt. Writing to /ask triggers generation; reading
	#    /ask afterwards blocks until generation completes and returns
	#    the lastresponse (set by llmsrv's askprompt path).
	werr = writefile(sessdir + "/ask", desc);
	if(werr != nil)
		return werr;

	(resp, rerr2) := readfile(sessdir + "/ask");
	if(rerr2 != nil)
		return rerr2;

	if(resp == "") {
		modelname := limbomodel;
		if(modelname == "")
			modelname = "the configured main model";
		return "error: empty response from " + modelname +
			" (is the model loaded on the configured serve-llm?)";
	}

	# 5. Compile-gate-in-loop. Extract the first ```limbo block and run
	#    the hosted Limbo compiler against it. On compile-pass: return
	#    the response verbatim (orchestrator sees the source). On fail:
	#    append a structured <gate> diagnostic so the orchestrator can
	#    re-call /tool/limbo with a refined description that addresses
	#    the error. v1 is single-shot per call; internal retry is a v2
	#    follow-up (would require pushing failure context into the same
	#    /mnt/llm/<sid> conversation rather than re-entering at the tool
	#    boundary).
	return resp + "\n\n" + gate(resp, idstr) + save(resp, outpath);
}

# Save the source written, or say it was not.
save(resp, outpath: string): string
{
	if(outpath == "")
		return "\nNot saved: this source is only in this reply. Save it with the write tool, or call limbo again with a path to have it saved.";
	code := extractblock(resp);
	if(code == "")
		return "\nNot saved to " + outpath + ": there was no ```limbo block to save.";
	if(outpath[0] != '/' || len outpath < 3 || outpath[len outpath - 2:] != ".b")
		return "\nNot saved: the path must be an absolute path ending in .b (" + outpath + ").";
	if(checkreadonly(outpath) != nil)
		return "\nNot saved to " + outpath + ": it is not a path this tool may write.";
	fd := sys->create(outpath, Sys->OWRITE, 8r644);
	if(fd == nil)
		return sys->sprint("\nNot saved to %s: %r", outpath);
	b := array of byte code;
	# (a file that was there is cut short by now: say so)
	if(sys->write(fd, b, len b) != len b)
		return sys->sprint("\nNot saved to %s: the write failed (%r), and the file now holds only part of the source.", outpath);
	return "\nSaved to " + outpath + " (change it with edit, check it with limbo compile " + outpath + ").";
}

# Extract the first ```limbo ... ``` block from a model response.
# Returns "" if no fenced block is found (caller treats as gate-skip).
# Accepts ```limbo, ```b, or bare ``` as the opening fence — devstral
# is consistent with ```limbo but be liberal in what we accept.
extractblock(s: string): string
{
	(start, fencelen) := (-1, 0);
	tags := array[] of {"```limbo", "```b\n", "```b\r", "```\n"};
	taglens := array[] of {8, 5, 5, 4};
	for(i := 0; i < len tags; i++) {
		p := strstr(s, tags[i]);
		if(p >= 0 && (start < 0 || p < start)) {
			start = p;
			fencelen = taglens[i];
		}
	}
	if(start < 0)
		return "";
	body := start + fencelen;
	# tag list above already swallows the trailing \n where applicable;
	# for ```limbo we still need to skip an immediately-following \n.
	if(body < len s && s[body] == '\n')
		body++;
	for(end := body; end + 3 <= len s; end++) {
		if(s[end:end+3] == "```")
			return s[body:end];
	}
	return "";
}

# Compile-gate the response with the hosted compiler (/dis/limbo.dis), and
# say what happened, always: compiled, failed with the compiler's errors,
# or not checked and why.  A pass and a skip used to look the same (the
# source, and nothing else), and the gate wrote under /tmp, which a tool's
# namespace does not have: it never ran, and an agent asked for code that
# compiles went looking for a compiler it could not reach.
gate(resp: string, sid: string): string
{
	code := extractblock(resp);
	if(code == "")
		return gatenote("not compiled: no ```limbo block in the response");

	srcpath := sys->sprint("%s/limbo-gate-%s.b", GATEDIR, sid);
	fd := sys->create(srcpath, Sys->OWRITE, 8r644);
	if(fd == nil || sys->write(fd, b := array of byte code, len b) != len b)
		return gatenote(sys->sprint("not compiled: cannot write %s: %r", srcpath));
	fd = nil;
	r := compileat(srcpath, sid, "The source above compiles.",
		"The emitted Limbo did not compile. Re-call /tool/limbo with a description that avoids the above errors, or quote the failing line back to the user if the error is unfixable.");
	sys->remove(srcpath);
	return r;
}

# Compile the Limbo source at srcpath with the hosted compiler, into a
# scratch .dis that is removed after, and say what happened.
compileat(srcpath, sid, passmsg, failmsg: string): string
{
	dispath := sys->sprint("%s/limbo-gate-%s.dis", GATEDIR, sid);
	incdir := "/";
	for(k := len srcpath - 1; k > 0; k--)
		if(srcpath[k] == '/') {
			incdir = srcpath[0:k];
			break;
		}

	# A .dis left under this name by an earlier compile is not this one's
	# (the verdict below is whether the compiler made the file).
	sys->remove(dispath);

	# The compiler runs in a process of its own, with a descriptor group
	# and a name space of its own.  It ran in the call's thread with
	# descriptors 1 and 2 of the group every tool call shares turned to a
	# pipe and turned back after: two compiles at once each saved the
	# other's pipe as the standard output to put back, and waited for
	# ever for an end of file that could not come; and each compile left
	# its two saved descriptors open in that group.
	diag := chan[1] of string;
	res := chan[1] of string;
	spawn compiler(srcpath, dispath, incdir, sid, diag, res);
	errtxt := <-diag;
	raised := "";
	alt {
	raised = <-res =>
		;
	* =>
		;	# it ended without saying: the .dis below decides
	}
	sys->remove(sys->sprint("%s/limbo-gate-%s.empty", GATEDIR, sid));
	if(len raised > 12 && raised[0:12] == "not compiled")
		return gatenote(raised);
	ok := raised == "";

	(stok, nil) := sys->stat(dispath);
	if(stok < 0)
		ok = 0;
	sys->remove(dispath);
	if(errtxt == "" && raised != "")
		errtxt = raised + "\n";

	if(ok)
		return "<gate>\nstatus: compiled\ncompiler: hosted limbo (/dis/limbo.dis)\n</gate>\n" + passmsg;
	return "<gate>\n" +
		"status: failed\n" +
		"compiler: hosted limbo (/dis/limbo.dis)\n" +
		"stderr:\n" + errtxt + srchints(srcpath) +
		"</gate>\n" + failmsg;
}

# What a model writing Limbo from other languages gets wrong that the
# compiler's "near ` / ` : syntax error" does not say.  A task wrote a
# comment as // and then as /* */, compiled sixteen times, failed each
# time, and told the user it compiled.
srchints(srcpath: string): string
{
	fd := sys->open(srcpath, Sys->OREAD);
	if(fd == nil)
		return "";
	src := "";
	buf := array[8192] of byte;
	part := 0;	# bytes of a character that a read's end cut
	while((n := sys->read(fd, buf[part:], len buf - part)) > 0) {
		whole := sys->utfbytes(buf, part + n);
		src += string buf[0:whole];
		buf[0:] = buf[whole:part + n];
		part += n - whole;
	}
	(nil, lines) := sys->tokenize(src, "\n");
	for(; lines != nil; lines = tl lines) {
		l := hd lines;
		i := 0;
		while(i < len l && (l[i] == ' ' || l[i] == '\t'))
			i++;
		if(i + 1 < len l && l[i] == '/' && (l[i+1] == '/' || l[i+1] == '*'))
			return "hint: Limbo comments begin with # and run to the end of the line; " +
				"// and /* */ are not comments in Limbo.\n";
	}
	return "";
}

# Run by compileat in a process of its own.  What the compiler prints goes
# to a pipe that drain() empties as it comes and gives to diag when the
# pipe's writers are gone, which is when this process is done, however it
# ends; res gets nil, or what the compiler raised, or why it was not run.
compiler(srcpath, dispath, incdir, sid: string, diag: chan of string, res: chan of string)
{
	limbo := load Command "/dis/limbo.dis";
	if(limbo == nil) {
		res <-= sys->sprint("not compiled: cannot load /dis/limbo.dis: %r");
		diag <-= "";
		return;
	}

	# Nothing of the caller's descriptors; /dev/null as 0, 1 and 2 until
	# the pipe takes 1 and 2.
	sys->pctl(Sys->NEWFD, nil);
	std := array[3] of ref Sys->FD;
	for(n := 0; n < len std; n++)
		std[n] = sys->open("/dev/null", Sys->ORDWR);
	p := array[2] of ref Sys->FD;
	if(std[2] == nil || std[2].fd != 2 || sys->pipe(p) < 0) {
		res <-= sys->sprint("not compiled: cannot capture the compiler's errors: %r");
		diag <-= "";
		return;
	}
	spawn drain(p[0], diag);
	p[0] = nil;

	# The compiler opens what a source's include lines name, whatever
	# they name, so it is given a name space without what is not source:
	# the services (this tool's own /mnt/llm among them, where reading
	# "new" makes a session each time), devices, processes, the network
	# and the tool server's own files.  A file including "/mnt/llm/new",
	# compiled again and again, took every session the model server had.
	if((herr := hide(sid)) != nil) {
		res <-= "not compiled: " + herr;
		return;
	}

	# The pipe as 1 and 2, in a group this process alone is in: when it
	# is done, or dies, the pipe's writers are gone and drain sees its end.
	if(sys->dup(p[1].fd, 1) != 1 || sys->dup(p[1].fd, 2) != 2 ||
	   sys->pctl(Sys->NEWFD, 0 :: 1 :: 2 :: nil) < 0) {
		res <-= sys->sprint("not compiled: cannot capture the compiler's errors: %r");
		return;
	}
	p[1] = nil;
	std = nil;

	raised := "";
	{
		limbo->init(nil, "limbo" :: "-I" :: "/module" :: "-I" :: incdir :: "-o" :: dispath :: srcpath :: nil);
	} exception e {
	"*" =>
		raised = e;
		if(raised == "")
			raised = "the compiler failed";
	}
	limbo = nil;
	res <-= raised;
	sys->pctl(Sys->NEWFD, nil);
}

# In a copy of the name space, put an empty directory over each place that
# is not source files.
hide(sid: string): string
{
	if(sys->pctl(Sys->FORKNS, nil) < 0)
		return sys->sprint("cannot fork the name space: %r");
	empty := sys->sprint("%s/limbo-gate-%s.empty", GATEDIR, sid);
	sys->create(empty, Sys->OREAD, Sys->DMDIR | 8r700);
	(ok, d) := sys->stat(empty);
	if(ok < 0 || !(d.mode & Sys->DMDIR))
		return "cannot make a directory in " + GATEDIR;
	places := array[] of {"/mnt", "/dev", "/prog", "/net", "/net.alt", "/env", "/chan", "/tool", "/srv", "/fd"};
	err: string;
	for(i := 0; i < len places && err == nil; i++) {
		(pok, nil) := sys->stat(places[i]);
		if(pok >= 0 && sys->bind(empty, places[i], Sys->MREPL) < 0)
			err = sys->sprint("cannot hide %s from the compiler: %r", places[i]);
	}
	return err;
}

# Permit the private workspace or the most-specific explicit rw grant, as
# the write and edit tools do (the same rule, from the same file).
validatepath(path: string): string
{
	if(path == nil || len path == 0)
		return "empty path";
	if(path[0] != '/')
		return "path must be absolute";
	for(i := 0; i < len path; i++)
		if(path[i] == ' ' || path[i] == '\n' || path[i] == '\r' ||
		   path[i] == '\t' || path[i] == ',' || path[i] == '=')
			return "path contains control delimiter";
	start := 1;
	for(i = 1; i <= len path; i++) {
		if(i == len path || path[i] == '/') {
			comp := path[start:i];
			if(comp == "")
				return "empty path component";
			if(comp == "." || comp == "..")
				return "dot path component";
			start = i + 1;
		}
	}
	return nil;
}

checkreadonly(path: string): string
{
	perr := validatepath(path);
	if(perr != nil)
		return "error: invalid path: " + perr;

	tmp := "/tmp/veltro/scratch";
	if(len path >= len tmp && path[0:len tmp] == tmp &&
	   (len path == len tmp || path[len tmp] == '/'))
		return nil;

	fd := sys->open("/tool/paths", Sys->OREAD);
	if(fd == nil)
		return "error: cannot verify writable path grants";
	buf := array[65536] of byte;
	n := sys->read(fd, buf, len buf);
	if(n < 0)
		return "error: cannot read writable path grants";
	if(n == len buf)
		return "error: writable path grants exceed limit";
	raw := string buf[0:n];

	bestlen := -1;
	bestperm := "";
	i := 0;
	while(i < len raw) {
		j := i;
		while(j < len raw && raw[j] != '\n')
			j++;
		line := raw[i:j];
		i = j + 1;
		if(line == "")
			continue;

		sp := -1;
		for(k := len line - 1; k > 0; k--)
			if(line[k] == ' ') { sp = k; break; }
		if(sp < 0)
			continue;
		bpath := line[0:sp];
		perm := line[sp+1:];
		if((perm == "ro" || perm == "rw") && len bpath > bestlen &&
		   len path >= len bpath && path[0:len bpath] == bpath &&
		   (len path == len bpath || path[len bpath] == '/')) {
			bestlen = len bpath;
			bestperm = perm;
		}
	}
	if(bestperm == "rw")
		return nil;
	if(bestperm == "ro")
		return sys->sprint("error: %s is read-only", path);
	return sys->sprint("error: %s is not covered by an rw path grant", path);
}

compilefile(path: string): string
{
	if(path == "" || path[0] != '/' || len path < 3 || path[len path - 2:] != ".b")
		return "error: limbo compile takes the absolute path of a .b file";
	(ok, d) := sys->stat(path);
	if(ok < 0)
		return sys->sprint("error: cannot compile %s: %r", path);
	if(d.mode & Sys->DMDIR)
		return "error: " + path + " is a directory";
	return compileat(path, sys->sprint("c%d", sys->pctl(0, nil)),
		path + " compiles.",
		path + " does not compile: fix the lines named above and compile it again.");
}

drain(fd: ref Sys->FD, out: chan of string)
{
	s := "";
	buf := array[8192] of byte;
	part := 0;	# bytes of a character that a read's end cut
	while((n := sys->read(fd, buf[part:], len buf - part)) > 0) {
		whole := sys->utfbytes(buf, part + n);
		if(len s < 16384)
			s += string buf[0:whole];
		buf[0:] = buf[whole:part + n];
		part += n - whole;
	}
	out <-= s;
}

gatenote(why: string): string
{
	return "<gate>\nstatus: " + why + "\n</gate>\n" +
		"Whether the source above compiles is unknown.";
}
