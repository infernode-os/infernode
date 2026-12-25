implement AgentlibTest;

#
# agentlib_test.b - Tests for agentlib response parsing
#
# Covers parseaction() and stripaction() including the DONE+text case
# fixed in the old repl.b (text before DONE must be displayed, not discarded).
#
# To run: emu -r. /tests/agentlib_test.dis [-v]
#
# Note: tests that depend on tool discovery (/tool/tools) are skipped
# when tools9p is not mounted.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "testing.m";
	testing: Testing;
	T: import testing;

include "agentlib.m";
	agentlib: AgentLib;

AgentlibTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/agentlib_test.b";

passed := 0;
failed := 0;
skipped := 0;

run(name: string, testfn: ref fn(t: ref T))
{
	t := testing->newTsrc(name, SRCFILE);
	{
		testfn(t);
	} exception {
	"fail:fatal" =>
		;
	"fail:skip" =>
		;
	* =>
		t.failed = 1;
	}

	if(testing->done(t))
		passed++;
	else if(t.skipped)
		skipped++;
	else
		failed++;
}

# Check if tools9p is available (toollist non-empty).
# Must test non-emptiness, not mere existence: a bare `emu -r.` run with
# no tools9p mounted leaves a stray empty /tool/tools (the repo's
# gitignored tool/ stub, or a file a prior test created), which a
# pathexists/stat check mistakes for a live mount — turning these skips
# into false failures (INFR-312; same fix as veltro_cc_alignment_test).
hastoolfs(): int
{
	return len agentlib->readfile("/tool/tools") > 0;
}

# ---- parseaction tests (DONE handling — no toollist needed) ----

# Bare DONE returns ("DONE", "")
testParseDone(t: ref T)
{
	(tool, args) := agentlib->parseaction("DONE");
	t.assertseq(tool, "DONE", "bare DONE returns DONE tool");
	t.assertseq(args, "", "bare DONE has empty args");
}

# Lowercase done is recognized
testParseDoneLower(t: ref T)
{
	(tool, args) := agentlib->parseaction("done");
	t.assertseq(tool, "DONE", "lowercase done recognized");
	t.assertseq(args, "", "lowercase done has empty args");
}

# DONE with markdown noise is recognized
testParseDoneMarkdown(t: ref T)
{
	(tool, args) := agentlib->parseaction("**DONE**");
	t.assertseq(tool, "DONE", "markdown DONE recognized");
	t.assertseq(args, "", "markdown DONE has empty args");
}

# Text before DONE — the bug case fixed in the old repl.b.
# parseaction must return DONE (not lose it due to text on prior lines).
testParseDoneWithText(t: ref T)
{
	resp := "[Veltro]Hello! I'm Veltro, running on Inferno OS. What can I help you with?\n\nDONE";
	(tool, args) := agentlib->parseaction(resp);
	t.assertseq(tool, "DONE", "text+DONE: DONE recognized");
	t.assertseq(args, "", "text+DONE: empty args");
}

# Empty response returns ("", "")
testParseEmpty(t: ref T)
{
	(tool, args) := agentlib->parseaction("");
	t.assertseq(tool, "", "empty response: empty tool");
	t.assertseq(args, "", "empty response: empty args");
}

# ---- parseaction tests (tool parsing — requires tools9p) ----

# say tool is parsed correctly
testParseSay(t: ref T)
{
	if(!hastoolfs()) {
		t.skip("/tool not mounted — skipping say parse test");
		return;
	}
	(tool, args) := agentlib->parseaction("say Hello there!");
	t.assertseq(tool, "say", "say tool parsed");
	t.assertseq(args, "Hello there!", "say args captured");
}

# Tool invocation: read
testParseReadTool(t: ref T)
{
	if(!hastoolfs()) {
		t.skip("/tool not mounted — skipping read parse test");
		return;
	}
	(tool, args) := agentlib->parseaction("read /appl/veltro/repl.b");
	t.assertseq(tool, "read", "read tool parsed");
	t.assertseq(args, "/appl/veltro/repl.b", "read args captured");
}

# Tool name returned in canonical (lowercase) form even when the model
# Title-Cases it. Devstral fine-tunes occasionally emit "Read",
# "Write", "List" etc. — tools9p file paths are case-sensitive at 9P,
# so dispatch must use the registry's canonical casing.
testParseToolCaseNormalized(t: ref T)
{
	if(!hastoolfs()) {
		t.skip("/tool not mounted — skipping case-normalize test");
		return;
	}
	(tool, args) := agentlib->parseaction("Read /tool/editor/doc");
	t.assertseq(tool, "read", "Title-Case Read normalized to lowercase read");
	t.assertseq(args, "/tool/editor/doc", "args preserved through case fix");

	(tool2, nil) := agentlib->parseaction("LIST /tool");
	t.assertseq(tool2, "list", "all-caps LIST normalized to lowercase list");
}

# Same canonicalisation in the multi-action parser.
testParseActionsCaseNormalized(t: ref T)
{
	if(!hastoolfs()) {
		t.skip("/tool not mounted — skipping case-normalize actions test");
		return;
	}
	actions := agentlib->parseactions("Read /tool/a\nWrite /tool/b\n");
	t.assert(listlen(actions) == 2, "two tools picked up");
	(tool0, nil) := hd actions;
	(tool1, nil) := hd tl actions;
	t.assertseq(tool0, "read", "first tool normalized");
	t.assertseq(tool1, "write", "second tool normalized");
}

# say before DONE: say is picked, not DONE (say comes first)
testParseSayBeforeDone(t: ref T)
{
	if(!hastoolfs()) {
		t.skip("/tool not mounted — skipping say-before-DONE test");
		return;
	}
	resp := "say Hello world!\nDONE";
	(tool, args) := agentlib->parseaction(resp);
	t.assertseq(tool, "say", "say before DONE: say picked");
	t.assert(agentlib->contains(args, "Hello world"), "say args captured");
}

# say with heredoc multi-line content
testParseSayHeredoc(t: ref T)
{
	if(!hastoolfs()) {
		t.skip("/tool not mounted — skipping say heredoc test");
		return;
	}
	resp := "say <<EOF\nLine one.\nLine two.\nEOF\n";
	(tool, args) := agentlib->parseaction(resp);
	t.assertseq(tool, "say", "say with heredoc parsed");
	t.assert(agentlib->contains(args, "Line one"), "heredoc line one in args");
	t.assert(agentlib->contains(args, "Line two"), "heredoc line two in args");
}

# ---- parseactions tests ----

listlen(l: list of (string, string)): int
{
	n := 0;
	for(; l != nil; l = tl l)
		n++;
	return n;
}

# Empty response → nil
testParseActionsEmpty(t: ref T)
{
	actions := agentlib->parseactions("");
	t.assert(actions == nil, "empty response → nil");
}

# Bare DONE → ("DONE", "") :: nil
testParseActionsDone(t: ref T)
{
	actions := agentlib->parseactions("DONE");
	t.assert(actions != nil, "DONE → non-nil list");
	t.asserteq(listlen(actions), 1, "DONE list has 1 element");
	(tool, args) := hd actions;
	t.assertseq(tool, "DONE", "DONE tool recognized");
	t.assertseq(args, "", "DONE has empty args");
}

# Preamble text then DONE → ("DONE", "") :: nil
testParseActionsTextThenDone(t: ref T)
{
	resp := "Here is my answer.\nDONE";
	actions := agentlib->parseactions(resp);
	t.assert(actions != nil, "text+DONE → non-nil list");
	(tool, nil) := hd actions;
	t.assertseq(tool, "DONE", "text+DONE: DONE recognized");
}

# Two consecutive tool lines (requires /tool)
testParseActionsMultiple(t: ref T)
{
	if(!hastoolfs()) {
		t.skip("/tool not mounted — skipping multi-tool test");
		return;
	}
	resp := "read /file1\nread /file2\n";
	actions := agentlib->parseactions(resp);
	t.assert(actions != nil, "two tools: non-nil list");
	t.asserteq(listlen(actions), 2, "two tools: list has 2 elements");
	(t1, a1) := hd actions;
	(t2, a2) := hd tl actions;
	t.assertseq(t1, "read", "first tool name");
	t.assertseq(a1, "/file1", "first tool args");
	t.assertseq(t2, "read", "second tool name");
	t.assertseq(a2, "/file2", "second tool args");
}

# Tool then DONE → only the tool (DONE stops, not added when prior tools found)
testParseActionsToolThenDone(t: ref T)
{
	if(!hastoolfs()) {
		t.skip("/tool not mounted — skipping tool-then-DONE test");
		return;
	}
	resp := "read /file1\nDONE\n";
	actions := agentlib->parseactions(resp);
	t.assert(actions != nil, "tool+DONE: non-nil list");
	t.asserteq(listlen(actions), 1, "tool+DONE: exactly 1 tool (no DONE entry)");
	(t1, a1) := hd actions;
	t.assertseq(t1, "read", "tool name correct");
	t.assertseq(a1, "/file1", "tool args correct");
}

# ---- stripaction tests (pure string — no toollist needed) ----

# Strips [Veltro] prefix and DONE line, returns text
testStripBasic(t: ref T)
{
	resp := "[Veltro]Hello! Good to have you here.\n\nDONE";
	result := agentlib->stripaction(resp);
	t.assertseq(result, "Hello! Good to have you here.", "strips prefix and DONE");
}

# Pure DONE returns empty string
testStripDoneOnly(t: ref T)
{
	result := agentlib->stripaction("DONE");
	t.assertseq(result, "", "pure DONE → empty");
}

# Multi-line text before DONE: all lines preserved, DONE removed
testStripMultiLine(t: ref T)
{
	resp := "Line one.\nLine two.\nDONE";
	result := agentlib->stripaction(resp);
	t.assert(agentlib->contains(result, "Line one"), "first line preserved");
	t.assert(agentlib->contains(result, "Line two"), "second line preserved");
	t.assert(!agentlib->contains(result, "DONE"), "DONE removed");
}

# [Veltro] prefix stripped, text preserved
testStripVeltroPrefix(t: ref T)
{
	resp := "[Veltro]Hello! I'm Veltro.\n\nDONE";
	result := agentlib->stripaction(resp);
	t.assert(!agentlib->hasprefix(result, "[Veltro]"), "Veltro prefix stripped");
	t.assert(agentlib->contains(result, "Hello"), "text content preserved");
}

# Empty input returns empty output
testStripEmpty(t: ref T)
{
	result := agentlib->stripaction("");
	t.assertseq(result, "", "empty input → empty output");
}

# Only blank lines + DONE returns empty
testStripBlankPlusDone(t: ref T)
{
	result := agentlib->stripaction("\n\n\nDONE\n");
	t.assertseq(result, "", "blank lines + DONE → empty");
}

# Regression: the exact pattern from the hello-Veltro bug
testStripHelloVeltroBugPattern(t: ref T)
{
	# This is the exact response pattern that triggered the bug where
	# the old repl.b discarded text before DONE
	resp := "[Veltro]Hello! I'm Veltro, running on Inferno OS. What can I help you with?\n\nDONE";
	result := agentlib->stripaction(resp);
	t.assert(len result > 0, "regression: greeting text not empty");
	t.assert(agentlib->contains(result, "Hello"), "regression: greeting preserved");
	t.assert(!agentlib->contains(result, "DONE"), "regression: DONE stripped");
	t.assert(!agentlib->contains(result, "[Veltro]"), "regression: prefix stripped");
}

# ---- parsellmresponse tests (native tool_use protocol) ----

llmlistlen(l: list of (string, string, string)): int
{
	n := 0;
	for(; l != nil; l = tl l)
		n++;
	return n;
}

# Plain text (no STOP: prefix) → backward-compat mode
testParseLLMPlainText(t: ref T)
{
	(stopreason, tools, text) := agentlib->parsellmresponse("Hello world");
	t.assertseq(stopreason, "", "plain text: empty stopreason");
	t.assert(tools == nil, "plain text: no tools");
	t.assertseq(text, "Hello world", "plain text: text preserved");
}

# end_turn with text
testParseLLMEndTurn(t: ref T)
{
	resp := "STOP:end_turn\nHere is my response.";
	(stopreason, tools, text) := agentlib->parsellmresponse(resp);
	t.assertseq(stopreason, "end_turn", "end_turn: stopreason");
	t.assert(tools == nil, "end_turn: no tools");
	t.assertseq(text, "Here is my response.", "end_turn: text content");
}

# end_turn with no text
testParseLLMEndTurnNoText(t: ref T)
{
	resp := "STOP:end_turn\n";
	(stopreason, tools, text) := agentlib->parsellmresponse(resp);
	t.assertseq(stopreason, "end_turn", "end_turn notext: stopreason");
	t.assert(tools == nil, "end_turn notext: no tools");
	t.assertseq(text, "", "end_turn notext: empty text");
}

# tool_use with one tool
testParseLLMOneTool(t: ref T)
{
	resp := "STOP:tool_use\nTOOL:toolu_abc:read:/appl/veltro/repl.b\n";
	(stopreason, tools, text) := agentlib->parsellmresponse(resp);
	t.assertseq(stopreason, "tool_use", "one tool: stopreason");
	t.assert(tools != nil, "one tool: tools non-nil");
	t.asserteq(llmlistlen(tools), 1, "one tool: one entry");
	(id, name, args) := hd tools;
	t.assertseq(id, "toolu_abc", "one tool: id");
	t.assertseq(name, "read", "one tool: name");
	t.assertseq(args, "/appl/veltro/repl.b", "one tool: args");
	t.assertseq(text, "", "one tool: no text");
}

# tool_use with two tools
testParseLLMTwoTools(t: ref T)
{
	resp := "STOP:tool_use\nTOOL:id1:read:/file1\nTOOL:id2:grep:pattern\n";
	(stopreason, tools, nil) := agentlib->parsellmresponse(resp);
	t.assertseq(stopreason, "tool_use", "two tools: stopreason");
	t.asserteq(llmlistlen(tools), 2, "two tools: two entries");
	(id1, name1, args1) := hd tools;
	(id2, name2, args2) := hd tl tools;
	t.assertseq(id1, "id1", "tool1: id");
	t.assertseq(name1, "read", "tool1: name");
	t.assertseq(args1, "/file1", "tool1: args");
	t.assertseq(id2, "id2", "tool2: id");
	t.assertseq(name2, "grep", "tool2: name");
	t.assertseq(args2, "pattern", "tool2: args");
}

# tool_use with escaped newline in args
testParseLLMEscapedNewline(t: ref T)
{
	resp := "STOP:tool_use\nTOOL:tid:write:line1\\nline2\n";
	(nil, tools, nil) := agentlib->parsellmresponse(resp);
	t.assert(tools != nil, "escaped nl: tools non-nil");
	(nil, nil, args) := hd tools;
	t.assert(agentlib->contains(args, "line1"), "escaped nl: line1 in args");
	t.assert(agentlib->contains(args, "line2"), "escaped nl: line2 in args");
	# The \n should be unescaped to actual newline — check args contains newline
	found := 0;
	for(i := 0; i < len args; i++) {
		if(args[i] == '\n')
			found = 1;
	}
	t.assert(found, "escaped nl: actual newline present in args");
}

# tool_use with text after tools
testParseLLMToolWithText(t: ref T)
{
	resp := "STOP:tool_use\nTOOL:tid:read:/f\nI will read the file.";
	(stopreason, tools, text) := agentlib->parsellmresponse(resp);
	t.assertseq(stopreason, "tool_use", "tool+text: stopreason");
	t.assert(tools != nil, "tool+text: tools non-nil");
	t.assertseq(text, "I will read the file.", "tool+text: text captured");
}

# ---- buildtoolresults tests ----

# Single result
testBuildToolResultsOne(t: ref T)
{
	results := ("toolu_abc", "file content here") :: nil;
	wire := agentlib->buildtoolresults(results);
	t.assert(agentlib->hasprefix(wire, "TOOL_RESULTS\n"), "one result: TOOL_RESULTS header");
	t.assert(agentlib->contains(wire, "toolu_abc"), "one result: id present");
	t.assert(agentlib->contains(wire, "file content here"), "one result: content present");
	t.assert(agentlib->contains(wire, "---"), "one result: separator present");
}

# Two results
testBuildToolResultsTwo(t: ref T)
{
	results := ("id1", "result one") :: ("id2", "result two") :: nil;
	wire := agentlib->buildtoolresults(results);
	t.assert(agentlib->contains(wire, "id1"), "two results: first id");
	t.assert(agentlib->contains(wire, "result one"), "two results: first content");
	t.assert(agentlib->contains(wire, "id2"), "two results: second id");
	t.assert(agentlib->contains(wire, "result two"), "two results: second content");
}

# ---- buildtooldefs tests ----

# Single tool generates valid JSON structure.
# Post-INFR-126: buildtooldefs reads each tool's published schema from
# /tool/<name>/schema and uses the OpenAI shape with "parameters". The
# legacy "input_schema" + single "args" property is only emitted when
# the tool has not published its own schema (and tools9p is unmounted
# in this test environment, so the test asserts the LEGACY fallback
# applies for an unmounted /tool).
testBuildToolDefsOne(t: ref T)
{
	toollist := "read" :: nil;
	json := agentlib->buildtooldefs(toollist);
	t.assert(agentlib->hasprefix(json, "["), "one def: starts with [");
	t.assert(agentlib->contains(json, "\"name\":\"read\""), "one def: name field");
	t.assert(agentlib->contains(json, "\"description\":"), "one def: description field");
	# Either the OpenAI-shaped "parameters" (when /tool/read/schema is
	# served) or the legacy "args" fallback is acceptable. Both reflect
	# a buildtooldefs implementation that produced a tool definition
	# block; only an empty result would be a real regression.
	t.assert(
		agentlib->contains(json, "\"parameters\"") ||
		agentlib->contains(json, "\"input_schema\""),
		"one def: parameters or input_schema field");
}

# Two tools: both present and separated by comma
testBuildToolDefsTwo(t: ref T)
{
	toollist := "read" :: "write" :: nil;
	json := agentlib->buildtooldefs(toollist);
	t.assert(agentlib->contains(json, "\"name\":\"read\""), "two defs: read present");
	t.assert(agentlib->contains(json, "\"name\":\"write\""), "two defs: write present");
	t.assert(agentlib->contains(json, ","), "two defs: comma separator");
}

# Empty list produces "[]"
testBuildToolDefsEmpty(t: ref T)
{
	json := agentlib->buildtooldefs(nil);
	t.assertseq(json, "[]", "empty list → []");
}

# A native call carrying the text protocol's heredoc: the markers are
# unwrapped, as parseaction does, not handed to the tool as content.
testToolArgsHeredoc(t: ref T)
{
	args := agentlib->toolargs("xenith", "{\"command\":\"write\",\"args\":\"4 body <<EOF\\n# Title\\n\\n- one\\n- two\\nEOF\"}");
	t.assertseq(args, "write 4 body # Title\n\n- one\n- two", "heredoc: markers unwrapped");
}

# A heredoc with no closing delimiter is left as it came.
testToolArgsHeredocOpen(t: ref T)
{
	args := agentlib->toolargs("xenith", "{\"command\":\"append\",\"args\":\"4 <<EOF\\nline\"}");
	t.assertseq(args, "append 4 <<EOF\nline", "open heredoc: unchanged");
}

# Shell commands keep their heredocs.
testToolArgsHeredocExec(t: ref T)
{
	args := agentlib->toolargs("exec", "{\"command\":\"cat <<EOF\\nhi\\nEOF\"}");
	t.assertseq(args, "cat <<EOF\nhi\nEOF", "exec heredoc: unchanged");
}

# A repeated read-only call: said to be the same only when its result is
# (it was not made, and "nothing has changed" said of a file a job, the
# user or another agent had changed since).
testReadCache(t: ref T)
{
	long := "";
	for(i := 0; i < 40; i++)
		long += "a line of the file\n";
	agentlib->dedupreset();
	t.assertseq(agentlib->dedupresult("read", "/x", long), "", "a first read is given");
	t.assertsne(agentlib->dedupresult("read", "/x", long), "", "the same again is said to be");
	t.assertseq(agentlib->dedupresult("read", "/x", long + "more\n"), "", "changed since, it is given");
	t.assertsne(agentlib->dedupresult("read", "/x", long + "more\n"), "", "and that again is the same");
	t.assertseq(agentlib->dedupresult("read", "/x", long), "", "changed back, it is given");
	t.assertseq(agentlib->dedupresult("read", "/y", long), "", "another file is its own");
	t.assertseq(agentlib->dedupresult("read", "/s", "running"), "", "a short one is given");
	t.assertseq(agentlib->dedupresult("read", "/s", "running"), "", "and again: the note is longer");
	t.assertseq(agentlib->dedupresult("write", "/z a", "ok"), "", "a write is given");
	t.assertseq(agentlib->dedupresult("read", "/x", long), "", "and what was read before it is again");
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;

	if(testing == nil) {
		sys->fprint(sys->fildes(2), "cannot load testing module: %r\n");
		raise "fail:cannot load testing";
	}

	agentlib = load AgentLib AgentLib->PATH;
	if(agentlib == nil) {
		sys->fprint(sys->fildes(2), "cannot load agentlib: %r\n");
		raise "fail:cannot load agentlib";
	}
	agentlib->init();

	testing->init();

	for(a := args; a != nil; a = tl a) {
		if(hd a == "-v")
			testing->verbose(1);
	}

	# parseaction — DONE handling (no /tool needed)
	run("ReadCache", testReadCache);
	run("ParseDone", testParseDone);
	run("ParseDoneLower", testParseDoneLower);
	run("ParseDoneMarkdown", testParseDoneMarkdown);
	run("ParseDoneWithText", testParseDoneWithText);
	run("ParseEmpty", testParseEmpty);

	# parseaction — tool parsing (skipped without /tool)
	run("ParseSay", testParseSay);
	run("ParseReadTool", testParseReadTool);
	run("ParseToolCaseNormalized", testParseToolCaseNormalized);
	run("ParseActionsCaseNormalized", testParseActionsCaseNormalized);
	run("ParseSayBeforeDone", testParseSayBeforeDone);
	run("ParseSayHeredoc", testParseSayHeredoc);

	# parseactions — DONE handling (no /tool needed)
	run("ParseActionsEmpty", testParseActionsEmpty);
	run("ParseActionsDone", testParseActionsDone);
	run("ParseActionsTextThenDone", testParseActionsTextThenDone);

	# parseactions — multi-tool (skipped without /tool)
	run("ParseActionsMultiple", testParseActionsMultiple);
	run("ParseActionsToolThenDone", testParseActionsToolThenDone);

	# stripaction — pure string (no /tool needed)
	run("StripBasic", testStripBasic);
	run("StripDoneOnly", testStripDoneOnly);
	run("StripMultiLine", testStripMultiLine);
	run("StripVeltroPrefix", testStripVeltroPrefix);
	run("StripEmpty", testStripEmpty);
	run("StripBlankPlusDone", testStripBlankPlusDone);
	run("StripHelloVeltroBugPattern", testStripHelloVeltroBugPattern);

	# parsellmresponse — native tool_use protocol (no /tool needed)
	run("ParseLLMPlainText", testParseLLMPlainText);
	run("ParseLLMEndTurn", testParseLLMEndTurn);
	run("ParseLLMEndTurnNoText", testParseLLMEndTurnNoText);
	run("ParseLLMOneTool", testParseLLMOneTool);
	run("ParseLLMTwoTools", testParseLLMTwoTools);
	run("ParseLLMEscapedNewline", testParseLLMEscapedNewline);
	run("ParseLLMToolWithText", testParseLLMToolWithText);
	run("ToolArgsHeredoc", testToolArgsHeredoc);
	run("ToolArgsHeredocOpen", testToolArgsHeredocOpen);
	run("ToolArgsHeredocExec", testToolArgsHeredocExec);

	# buildtoolresults
	run("BuildToolResultsOne", testBuildToolResultsOne);
	run("BuildToolResultsTwo", testBuildToolResultsTwo);

	# buildtooldefs
	run("BuildToolDefsOne", testBuildToolDefsOne);
	run("BuildToolDefsTwo", testBuildToolDefsTwo);
	run("BuildToolDefsEmpty", testBuildToolDefsEmpty);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
