implement SubAgent;

#
# subagent.b - Lightweight agent loop for restricted namespace execution
#
# Design:
#   - Runs inside FORKNS + bind-replace restricted namespace
#   - Uses pre-loaded tool modules directly (no tools9p)
#   - Receives system prompt as parameter (no /lib/veltro/ access)
#   - LLM access via fd opened before namespace restriction
#
# Security:
#   - Only pre-loaded tools are accessible
#   - LLM config is immutable (set by parent)
#   - Namespace IS the capability set (restricted via bind-replace)
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;

include "string.m";
	str: String;

include "auditprov.m";
	ap: AuditProv;

include "agentlib.m";
	agentlib: AgentLib;

include "tool.m";
include "subagent.m";

# Configuration
# Under /tmp/veltro — the subtree nsconstruct keeps writable post-restriction
# (plain /tmp/scratch isn't creatable in the child's restricted namespace).
SCRATCH_PATH: con "/tmp/veltro/scratch";

# Per-step truncation length for trajectory log entries. Matches veltro.b's
# LOG_PREVIEW so parent and subagent logs share one format.
LOG_PREVIEW: con 200;

# Bound each MCP /call so a hung/slow backend degrades to a tool-error (the
# reason loop treats it as a failure) instead of stalling the child. Matches
# the agent's MCP_CALL_TIMEOUT_MS.
MCP_CALL_TIMEOUT_MS: con 30000;

# Standard error as it is when a message is printed: spawn's new
# descriptor group frees a copy taken at load, and the next file the
# child opens (its model's) takes its number.
stderr(): ref Sys->FD
{
	return sys->fildes(2);
}

# Pre-loaded tool storage (set by runloop)
loadedtools: list of Tool;
loadedtoolnames: list of string;

# MCP routing maps (INFR-247), set by spawn.b via setmcp() AFTER restrictns so
# they cover only the /mnt/mcp/<server> servers this child was granted. Used by
# calltool() to route a model-emitted MCP tool name to its owning mount.
mcpmounts: list of (string, string);	# (prefix, mount)
mcptools: list of (string, string);	# (bare-tool, mount)

# LLM ask file descriptor (opened before FORKNS + bind-replace restriction)
# Session is already created and configured - just use this fd
llmaskfd: ref Sys->FD;

# Trajectory log file descriptor (opened before FORKNS, nil = no logging).
# Survives namespace restriction via the same fd-keep pattern as llmaskfd.
logfd: ref Sys->FD;

# Agent provenance (INFR-355), set by spawn.b via setprov() after restrictns.
# provid names this child in audit records; provfd0 is a dialed but
# un-handshaken content-store connection (handshake completes in runloop,
# inside the restricted namespace). Records seal through the bound
# /mnt/audit/log; with no store attached payloads degrade to
# content=unstored. provid == "" disables emission entirely.
provid := "";
provfd0: ref Sys->FD;
provrequired := 0;

init(): string
{
	sys = load Sys Sys->PATH;
	if(sys == nil)
		return "cannot load Sys";

	bufio = load Bufio Bufio->PATH;
	if(bufio == nil)
		return sys->sprint("cannot load Bufio: %r");

	str = load String String->PATH;
	if(str == nil)
		return sys->sprint("cannot load String: %r");

	# Reasoning runs on the same agentlib loop the parent agent uses
	# (harmony/JSON-aware, with retry) instead of the legacy line-parse/DONE
	# protocol. Loaded here —
	# spawn calls init() in the PARENT namespace, before restriction, so
	# /dis/veltro is reachable; the module then runs fine in the restricted child.
	agentlib = load AgentLib AgentLib->PATH;
	if(agentlib != nil)
		agentlib->init();

	# Provenance emitter (INFR-355) — loaded pre-restriction like agentlib;
	# best-effort: an install without auditing just leaves ap nil.
	ap = load AuditProv AuditProv->PATH;
	if(ap != nil && ap->init() != nil)
		ap = nil;

	return nil;
}

setprov(id: string, fd: ref Sys->FD, required: int)
{
	provid = id;
	provfd0 = fd;
	provrequired = required;
}

# Seal one provenance record; no-op unless spawn.b armed us via setprov.
# An armed required child fails closed on both sink and content-store errors.
prov(event, msg: string, payload: array of byte)
{
	if(provid == "")
		return;
	if(ap == nil) {
		if(provrequired)
			raise "fail:audit";
		return;
	}
	rc := ap->log("veltro", event, msg, payload);
	if(provrequired && rc != 0)
		raise "fail:audit";
}

joinnames(l: list of string): string
{
	s := "";
	for(; l != nil; l = tl l) {
		if(s != "")
			s += ",";
		s += hd l;
	}
	return s;
}

# Bridge MCP tools into this child (INFR-247). Set by spawn.b AFTER restrictns
# (so the maps cover only granted /mnt/mcp/<server> servers) and before runloop.
setmcp(mounts: list of (string, string), tools: list of (string, string))
{
	mcpmounts = mounts;
	mcptools = tools;
}

# Main agent loop
# Session is already created and configured by spawn.b - just use the ask fd
runloop(task: string, tools: list of Tool, toolnames: list of string,
        systemprompt: string, askfd: ref Sys->FD, lfd: ref Sys->FD, maxsteps: int): string
{
	if(sys == nil) {
		err := init();
		if(err != nil)
			return "ERROR:" + err;
	}

	# Store pre-loaded tools for calltool()
	loadedtools = tools;
	loadedtoolnames = toolnames;

	# Store LLM ask fd (survives NEWNS)
	# Session is already fresh and configured - no reset needed
	llmaskfd = askfd;

	# Store trajectory log fd (survives NEWNS). nil = no logging.
	logfd = lfd;

	if(agentlib == nil)
		return "ERROR:agentlib unavailable in subagent";
	if(provrequired && ap == nil)
		return "ERROR:required provenance module unavailable";

	# Build namespace description
	ns := discovernamespace(toolnames);

	# Assemble initial prompt
	prompt := assembleprompt(task, ns, systemprompt);

	logheader(task);

	# Provenance (INFR-355): complete the content-store handshake inside
	# the restricted namespace, then seal what this child was given.
	if(ap != nil && provid != "") {
		if(provfd0 != nil) {
			aerr := ap->attachfd(provfd0);
			provfd0 = nil;
			if(aerr != nil && provrequired)
				return "ERROR:required provenance store unavailable: " + aerr;
		}
		if(provrequired && !ap->attached())
			return "ERROR:required provenance store unavailable";
		prov("substart", "agent=" + provid + " tools=" + joinnames(toolnames),
			array of byte systemprompt);
		prov("subtask", "agent=" + provid, array of byte task);
	}

	loopstart := sys->millisec();
	nudges := 0;
	lasttext := "";		# what it last said, for a result if it says nothing more
	failseen: list of (string, int);	# a call and its failure, how often
	cuts := 0;
	partial := "";	# a reply cut off by the output limit, continued
	for(step := 0; step < maxsteps; step++) {
		# Query the LLM via agentlib (same harmony/JSON-aware path + retry as the
		# parent agent), then parse with parsellmresponse — NOT the legacy
		# line-parse/DONE protocol, which dropped gpt-oss's final-channel answer.
		response := agentlib->queryllmfd(llmaskfd, prompt);
		logllm(step + 1, len prompt, response);
		prov("subllm", sys->sprint("agent=%s step=%d", provid, step + 1),
			array of byte response);
		if(response == "") {
			logfooter("empty", step + 1, sys->millisec() - loopstart);
			prov("subdone", sys->sprint("agent=%s steps=%d status=empty", provid, step + 1), nil);
			return "ERROR:LLM returned empty response";
		}

		(stopreason, tcalls, text) := agentlib->parsellmresponse(response);

		# Cut off by the output limit: calls in the reply may be cut too,
		# so none is run (each is answered so); text alone is taken up
		# where it stopped.
		if(stopreason == "max_tokens") {
			if(tcalls != nil) {
				cut: list of (string, string);
				for(tc := tcalls; tc != nil; tc = tl tc) {
					(id, nil, nil) := hd tc;
					cut = (id, AgentLib->CUTCALL) :: cut;
				}
				prompt = agentlib->buildtoolresults(revresults(cut));
				continue;
			}
			if(cuts++ < MAXCUTS) {
				partial += text;
				prompt = AgentLib->CUTTEXT;
				continue;
			}
		}
		if(partial != "")
			text = partial + text;

		# Ended where it should not have: an empty reply, or a step
		# announced and not taken.  Told, at most MAXNUDGES times.
		if((stopreason != "tool_use" || tcalls == nil) && nudges < AgentLib->MAXNUDGES) {
			nudge := agentlib->stopnudge(text, 0);
			if(nudge != "") {
				nudges++;
				if(text != "")
					lasttext = text;
				prompt = nudge;
				continue;
			}
		}

		# Turn complete: the model's text IS the subagent's result.
		if(stopreason != "tool_use" || tcalls == nil) {
			logfooter("done", step + 1, sys->millisec() - loopstart);
			prov("subdone", sys->sprint("agent=%s steps=%d status=done", provid, step + 1),
				array of byte text);
			if(text != "")
				return text;
			if(lasttext != "")
				return lasttext;
			return "ERROR:subagent produced no answer";
		}

		# Intermediate step: dispatch the requested tool calls against the
		# pre-loaded tool modules and feed results back. (A child whose session
		# has no tools registered won't reach here — it just answers above.)
		if(text != "")
			lasttext = text;
		results: list of (string, string);
		for(tc := tcalls; tc != nil; tc = tl tc) {
			(id, name, targs) := hd tc;
			# The name is the model's.  Only one of this child's tools
			# is called, or written into a record: a name that is none
			# (or no name at all: blanks, "=", control characters) is
			# refused here, and recorded as refused with what was asked
			# as the record's content, not as a field of it.
			if(!offeredtool(name)) {
				prov("subtool", sys->sprint("agent=%s step=%d tool=(refused)", provid, step + 1),
					array of byte (name + "\n" + targs));
				refusal := sys->sprint("error: tool not available: %s", safeword(name));
				logstep(step + 1, "(refused)", safeword(name), refusal);
				results = (id, refusal) :: results;
				continue;
			}
			prov("subtool", sys->sprint("agent=%s step=%d tool=%s", provid, step + 1, safeword(name)),
				array of byte targs);
			result := boundedcall(name, targs);
			# The same call failing the same way, again: said, as the
			# parent's loop says it.
			if((why := agentlib->failureof(result)) != nil) {
				key := name + " " + targs + "\n" + why;
				n := 1;
				seen: list of (string, int);
				for(fl := failseen; fl != nil; fl = tl fl) {
					(k, c) := hd fl;
					if(k == key)
						n = c + 1;
					else
						seen = hd fl :: seen;
				}
				failseen = (key, n) :: seen;
				if(n == AgentLib->SAMEFAILURES)
					result += agentlib->samefailurenote(n);
			}
			logstep(step + 1, name, targs, result);
			prov("subtoolres", sys->sprint("agent=%s step=%d tool=%s", provid, step + 1, safeword(name)),
				array of byte result);
			if(len result > AgentLib->STREAM_THRESHOLD) {
				# The start stays inline, so the child has something to
				# act on, and it is told where the rest is: a file of
				# this call's own (two long results of one step were
				# both said to be in the one file, which held the
				# second), or, when it could not be written, that it is
				# nowhere (it was told to read "(cannot create scratch
				# file)").
				(scratchfile, werr) := writescratch(result, step, nspill++);
				if(werr != nil)
					result = firstlines(result, SPILLPREVIEW) +
						sys->sprint("\n... (%d bytes in all; the rest was not kept: %s)",
							len result, werr);
				else
					result = firstlines(result, SPILLPREVIEW) +
						sys->sprint("\n... (%d bytes in all; the whole output is in %s: read it with offset and limit)",
							len result, scratchfile);
			}
			results = (id, result) :: results;
		}
		prompt = agentlib->buildtoolresults(revresults(results));
	}

	totaltime := sys->millisec() - loopstart;
	sys->fprint(stderr(), "subagent: max steps reached after %dms\n", totaltime);
	logfooter("max-steps", maxsteps, totaltime);
	prov("subdone", sys->sprint("agent=%s steps=%d status=max-steps", provid, maxsteps), nil);
	# What it had found is the parent's to use, with the reason it stopped.
	if(lasttext != "")
		return sys->sprint("ERROR:max steps (%d) reached without completion.  It last said:\n%s",
			maxsteps, lasttext);
	return sys->sprint("ERROR:max steps (%d) reached without completion", maxsteps);
}

# A tool call, bounded: one that does not answer in TOOL_TIMEOUT is
# answered as timed out, and the child goes on.  A child had no bound, and
# one hung call held it, and its parent's spawn, until spawn's own
# timeout gave up on all of it.
TOOL_TIMEOUT: con 150000;	# as veltrosrv's

boundedcall(name, args: string): string
{
	rc := chan[1] of string;
	tc := chan[1] of int;
	spawn callworker(name, args, rc);
	spawn timer(tc, TOOL_TIMEOUT);
	alt {
	r := <-rc =>
		return r;
	<-tc =>
		return sys->sprint("error: tool '%s' timed out after %d seconds", safeword(name), TOOL_TIMEOUT / 1000);
	}
}

# A tool that raises is answered as failed.  With no handler here the
# worker died, nothing was sent, and the child waited out the whole
# timeout to be told the tool had timed out.
callworker(name, args: string, rc: chan of string)
{
	r: string;
	{
		r = calltool(name, args);
	} exception e {
	"*" =>
		r = sys->sprint("error: tool '%s' failed: %s", safeword(name), e);
	}
	rc <-= r;
}

timer(c: chan of int, ms: int)
{
	sys->sleep(ms);
	c <-= 1;
}

MAXCUTS: con 2;
SPILLPREVIEW: con 400;
nspill := 0;	# long results written to scratch, for their names

# Is name a tool this child was given: one of its modules, help, or an
# MCP tool of a server granted to it; and a name (letters, digits, "_"
# and "-")?
offeredtool(name: string): int
{
	if(name == "" || len name > 128)
		return 0;
	for(i := 0; i < len name; i++) {
		c := name[i];
		if(!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
		   (c >= '0' && c <= '9') || c == '_' || c == '-'))
			return 0;
	}
	l := str->tolower(name);
	if(l == "help")
		return 1;
	for(nl := loadedtoolnames; nl != nil; nl = tl nl)
		if(hd nl == l)
			return 1;
	if(mcpmounts != nil && agentlib != nil) {
		(mount, nil, nil) := agentlib->mcpresolve(name, mcpmounts, mcptools);
		if(mount != "")
			return 1;
	}
	return 0;
}

# A tool's name as the model gave it, for a line of the log or a field of
# an audit record: one word.  It is the model's text (a name that is no
# tool is logged too), and with a newline in it wrote lines of its own
# into the trajectory log: a forged step, a forged end.
safeword(s: string): string
{
	if(len s > 64)
		s = s[0:64];
	r := "";
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c <= ' ' || c == '=' || c == 16r7f)
			c = '_';
		r[len r] = c;
	}
	return r;
}

firstlines(s: string, n: int): string
{
	for(i := 0; i < len s; i++)
		if(s[i] == '\n' && --n <= 0)
			return s[0:i];
	return s;
}

# Reverse a (id, result) list to restore call order (results are accumulated
# head-first in the dispatch loop).
revresults(l: list of (string, string)): list of (string, string)
{
	r: list of (string, string);
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

# Replace newlines and tabs with spaces (single-line log entries).
# Matches veltro.b's collapsenl so parent and subagent logs share one format.
collapsenl(s: string): string
{
	result := "";
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c == '\n' || c == '\r' || c == '\t')
			c = ' ';
		# NB: `string c` on an int gives its DECIMAL text ("68"), not the char —
		# use %c so log lines stay human-readable.
		result += sys->sprint("%c", c);
	}
	return result;
}

# Truncate to LOG_PREVIEW chars with "..." marker (matches veltro.b).
preview(s: string): string
{
	if(len s <= LOG_PREVIEW)
		return s;
	return s[0:LOG_PREVIEW] + "...";
}

logheader(task: string)
{
	if(logfd == nil)
		return;
	line := sys->sprint("# subagent task=%s\n", collapsenl(preview(task)));
	data := array of byte line;
	sys->write(logfd, data, len data);
}

# Log the raw LLM exchange (prompt size + response preview) so the empty/short
# response failure mode is diagnosable from the trajectory log.
logllm(step, promptlen: int, response: string)
{
	if(logfd == nil)
		return;
	line := sys->sprint("llm %d: prompt=%db resp=%db :: %s\n",
		step, promptlen, len array of byte response, collapsenl(preview(response)));
	data := array of byte line;
	sys->write(logfd, data, len data);
}

logstep(step: int, tool, toolargs, result: string)
{
	if(logfd == nil)
		return;
	line := sys->sprint("step %d: %s %s -> %s\n",
		step, safeword(tool), collapsenl(preview(toolargs)), collapsenl(preview(result)));
	data := array of byte line;
	sys->write(logfd, data, len data);
}

logfooter(status: string, steps, totalms: int)
{
	if(logfd == nil)
		return;
	line := sys->sprint("# end status=%s steps=%d total_ms=%d\n", status, steps, totalms);
	data := array of byte line;
	sys->write(logfd, data, len data);
}

# Discover namespace - list available tools
discovernamespace(toolnames: list of string): string
{
	result := "TOOLS:\n";
	for(t := toolnames; t != nil; t = tl t) {
		if(result != "TOOLS:\n")
			result += "\n";
		result += hd t;
	}

	result += "\n\nPATHS:\n";
	paths := array[] of {"/", "/tmp"};
	for(i := 0; i < len paths; i++) {
		if(pathexists(paths[i]))
			result += paths[i] + "\n";
	}

	return result;
}

# Assemble system prompt with namespace and task
assembleprompt(task, ns, systemprompt: string): string
{
	# A system prompt given is the session's own (spawn wrote it): sent
	# again here, the child had it twice.  Without one, the default is
	# the head of the task's message.
	head := "";
	if(systemprompt == "")
		head = defaultsystemprompt() + "\n\n";

	# Get tool documentation — read txt files directly (upfront composition,
	# no on-demand help). Falls back to module doc() if no txt file exists.
	tooldocs := "";
	namelist := loadedtoolnames;
	modlist := loadedtools;
	while(namelist != nil && modlist != nil) {
		toolname := hd namelist;
		doc := readfile("/lib/veltro/tools/" + toolname + ".txt");
		if(doc == "")
			doc = (hd modlist)->doc();
		if(doc != "" && !hasprefix(doc, "error:"))
			tooldocs += "\n### " + toolname + "\n" + doc + "\n";
		namelist = tl namelist;
		modlist = tl modlist;
	}

	prompt := head + "== Your Namespace ==\n" + ns +
		"\n\n== Tool Documentation ==\n" + tooldocs +
		"\n\n== Task ==\n" + task +
		"\n\nComplete the task and provide your final answer directly.";

	return prompt;
}

# Default system prompt
defaultsystemprompt(): string
{
	# Reasoning now runs on the agentlib loop (harmony/JSON tool-use), NOT the old
	# line-parse/DONE protocol. The prompt must NOT tell the model "first word =
	# tool name / emit a tool invocation / say DONE" — under harmony that drove the
	# model to emit a tool call into a discarded channel, leaving an empty final
	# channel (empty /ask response). Just ask for the answer directly; tool calls,
	# if the session has tools, happen via the native harmony tool format.
	return "You are a focused sub-agent running in an isolated sandbox. You have " +
		"one self-contained task. Work it through with your own reasoning (and any " +
		"tools available to you), then respond with your result DIRECTLY as plain " +
		"text — the complete work product the caller needs, concise and finished. " +
		"Do not ask questions, do not narrate your process, do not emit status " +
		"markers like 'DONE' — output only the answer itself.";
}

# Query LLM via passed ask file descriptor
# Uses same fd for both write and pread (clone-based session)
queryllm(prompt: string): string
{
	# Use the ask fd passed from parent (survives NEWNS)
	if(llmaskfd == nil) {
		sys->fprint(stderr(), "subagent: llmaskfd is nil\n");
		return "";
	}

	# Write prompt - this blocks until LLM responds
	data := array of byte prompt;
	n := sys->write(llmaskfd, data, len data);
	if(n != len data) {
		sys->fprint(stderr(), "subagent: LLM write failed: wrote %d of %d: %r\n", n, len data);
		return "";
	}

	# Read response using pread with explicit offset 0
	result := "";
	buf := array[8192] of byte;
	part := 0;	# bytes of a character that a read's end cut
	offset := big 0;
	for(;;) {
		n = sys->pread(llmaskfd, buf[part:], len buf - part, offset);
		if(n <= 0)
			break;
		whole := sys->utfbytes(buf, part + n);
		result += string buf[0:whole];
		buf[0:] = buf[whole:part + n];
		part += n - whole;
		offset += big n;
	}
	return result;
}

# Parse tool invocation from LLM response
# Supports heredoc syntax for multi-line content
parseaction(response: string): (string, string)
{
	# Split into lines
	(nil, lines) := sys->tokenize(response, "\n");

	# Look for tool invocation
	for(; lines != nil; lines = tl lines) {
		line := hd lines;

		# Skip empty lines
		line = str->drop(line, " \t");
		if(line == "")
			continue;

		# Strip [Veltro] prefix if present (from prefill)
		if(hasprefix(line, "[Veltro]"))
			line = line[8:];
		line = str->drop(line, " \t");
		if(line == "")
			continue;

		# Check for DONE
		if(str->tolower(line) == "done" || hasprefix(str->tolower(line), "done"))
			return ("DONE", "");

		# Check if line starts with a known tool name
		(first, rest) := splitfirst(line);
		tool := str->tolower(first);

		# Match against loaded tools
		for(t := loadedtoolnames; t != nil; t = tl t) {
			if(tool == hd t) {
				args := str->drop(rest, " \t");
				# Check for heredoc syntax
				(args, lines) = parseheredoc(args, tl lines);
				return (first, args);
			}
		}

	}

	return ("", "");
}

# Parse heredoc content if present in args
parseheredoc(args: string, lines: list of string): (string, list of string)
{
	# Find heredoc marker <<
	markerpos := findheredoc(args);
	if(markerpos < 0)
		return (args, lines);

	# Extract delimiter (word after <<)
	aftermarker := args[markerpos + 2:];
	aftermarker = str->drop(aftermarker, " \t");
	delim := splitfirst(aftermarker).t0;
	if(delim == "")
		delim = "EOF";

	# Args before the heredoc marker
	argsbefore := "";
	if(markerpos > 0)
		argsbefore = strip(args[0:markerpos]);

	# Collect heredoc content from remaining lines
	content := "";
	for(; lines != nil; lines = tl lines) {
		line := hd lines;
		# Check for end delimiter (must be alone on line, stripped)
		if(strip(line) == delim) {
			lines = tl lines;
			break;
		}
		if(content != "")
			content += "\n";
		content += line;
	}

	# Combine: args_before + heredoc_content
	result := argsbefore;
	if(result != "" && content != "")
		result += " ";
	result += content;

	return (result, lines);
}

# Find heredoc marker << in string, returns position or -1
findheredoc(s: string): int
{
	if(len s < 2)
		return -1;
	for(i := 0; i < len s - 1; i++) {
		if(s[i] == '<' && s[i+1] == '<') {
			# Make sure it's not <<< (which would be different)
			if(i + 2 >= len s || s[i+2] != '<')
				return i;
		}
	}
	return -1;
}

# Strip leading/trailing whitespace
strip(s: string): string
{
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n'))
		i++;
	j := len s;
	while(j > i && (s[j-1] == ' ' || s[j-1] == '\t' || s[j-1] == '\n'))
		j--;
	if(i >= j)
		return "";
	return s[i:j];
}

# Strip action line from response
stripaction(response: string): string
{
	result := "";
	(nil, lines) := sys->tokenize(response, "\n");
	for(; lines != nil; lines = tl lines) {
		line := hd lines;
		lower := str->tolower(str->drop(line, " \t"));
		if(lower == "done" || hasprefix(lower, "done"))
			continue;
		if(result != "")
			result += "\n";
		result += line;
	}
	return result;
}

# Call tool using pre-loaded modules
calltool(tool, args: string): string
{
	ltool := str->tolower(tool);

	# Handle "help" specially
	if(ltool == "help") {
		# Find tool and return its doc
		namelist := loadedtoolnames;
		modlist := loadedtools;
		while(namelist != nil && modlist != nil) {
			if(hd namelist == args)
				return (hd modlist)->doc();
			namelist = tl namelist;
			modlist = tl modlist;
		}
		return sys->sprint("error: unknown tool: %s", args);
	}

	# Find pre-loaded tool module
	namelist := loadedtoolnames;
	modlist := loadedtools;
	while(namelist != nil && modlist != nil) {
		if(hd namelist == ltool)
			return (hd modlist)->exec(agentlib->toolargs(ltool, args));
		namelist = tl namelist;
		modlist = tl modlist;
	}

	# MCP fallback (INFR-247): not a pre-loaded native module — try the MCP
	# servers granted to this child. The model emits the registered name
	# (e.g. "osm_geocode_address"); route it (case-sensitive, prefix-tolerant)
	# to its owning /mnt/mcp/<server>/tools/<bare>/call. Only if no MCP match
	# do we fall through to the not-available error.
	if(mcpmounts != nil) {
		(mount, bare, nil) := agentlib->mcpresolve(tool, mcpmounts, mcptools);
		if(mount != "") {
			path := mount + "/tools/" + bare + "/call";
			return agentlib->mcpcall(path, args, MCP_CALL_TIMEOUT_MS);
		}
	}

	return sys->sprint("error: tool not available: %s", ltool);
}

# Write large result to scratch file
writescratch(content: string, step, n: int): (string, string)
{
	ensuredir(SCRATCH_PATH);
	path := sys->sprint("%s/step%d-%d.txt", SCRATCH_PATH, step, n);

	fd := sys->create(path, Sys->OWRITE, 8r644);
	if(fd == nil)
		return (nil, sys->sprint("cannot create %s: %r", path));

	data := array of byte content;
	if(sys->write(fd, data, len data) != len data)
		return (nil, sys->sprint("cannot write %s: %r", path));
	return (path, nil);
}

# Helper functions
readfile(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return "";

	result := "";
	buf := array[8192] of byte;
	part := 0;	# bytes of a character that a read's end cut
	for(;;) {
		n := sys->read(fd, buf[part:], len buf - part);
		if(n <= 0)
			break;
		whole := sys->utfbytes(buf, part + n);
		result += string buf[0:whole];
		buf[0:] = buf[whole:part + n];
		part += n - whole;
	}
	return result;
}

pathexists(path: string): int
{
	(ok, nil) := sys->stat(path);
	return ok >= 0;
}

ensuredir(path: string)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd != nil)
		return;

	# Ensure parent
	for(i := len path - 1; i > 0; i--) {
		if(path[i] == '/') {
			ensuredir(path[0:i]);
			break;
		}
	}

	sys->create(path, Sys->OREAD, Sys->DMDIR | 8r755);
}

hasprefix(s, prefix: string): int
{
	return len s >= len prefix && s[0:len prefix] == prefix;
}

splitfirst(s: string): (string, string)
{
	for(i := 0; i < len s; i++) {
		if(s[i] == ' ' || s[i] == '\t')
			return (s[0:i], s[i:]);
	}
	return (s, "");
}
