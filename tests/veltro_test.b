implement VeltroTest;

#
# veltro_test.b - Tests for Veltro agent components
#
# Tests the Veltro tool modules directly by loading them and calling their
# name(), doc(), and exec() functions.
#
# To run: emu /tests/veltro_test.dis -v
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "testing.m";
	testing: Testing;
	T: import testing;

# Import the Tool interface
Tool: module {
	name: fn(): string;
	doc:  fn(): string;
	exec: fn(args: string): string;
};

VeltroTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

# Source file path for clickable error addresses
SRCFILE: con "/tests/veltro_test.b";

passed := 0;
failed := 0;
skipped := 0;

# Helper to run a test and track results
run(name: string, testfn: ref fn(t: ref T))
{
	t := testing->newTsrc(name, SRCFILE);
	{
		testfn(t);
	} exception {
	"fail:fatal" =>
		;	# already marked as failed
	"fail:skip" =>
		;	# already marked as skipped
	"*" =>
		t.failed = 1;
	}

	if(testing->done(t))
		passed++;
	else if(t.skipped)
		skipped++;
	else
		failed++;
}

# Test that Read tool loads and has correct name/doc
testReadTool(t: ref T)
{
	tool := load Tool "/dis/veltro/tools/read.dis";
	if(tool == nil) {
		t.fatal(sys->sprint("cannot load read tool: %r"));
		return;
	}

	t.assertseq(tool->name(), "read", "read tool name");

	doc := tool->doc();
	t.assert(len doc > 0, "read tool has documentation");
	t.assert(hassubstr(doc, "Read"), "doc mentions Read");
	t.assert(hassubstr(doc, "path"), "doc mentions path argument");
}

# Test that List tool loads and has correct name/doc
testListTool(t: ref T)
{
	tool := load Tool "/dis/veltro/tools/list.dis";
	if(tool == nil) {
		t.fatal(sys->sprint("cannot load list tool: %r"));
		return;
	}

	t.assertseq(tool->name(), "list", "list tool name");

	doc := tool->doc();
	t.assert(len doc > 0, "list tool has documentation");
	t.assert(hassubstr(doc, "List"), "doc mentions List");
}

# Test that Find tool loads and has correct name/doc
testFindTool(t: ref T)
{
	tool := load Tool "/dis/veltro/tools/find.dis";
	if(tool == nil) {
		t.fatal(sys->sprint("cannot load find tool: %r"));
		return;
	}

	t.assertseq(tool->name(), "find", "find tool name");

	doc := tool->doc();
	t.assert(len doc > 0, "find tool has documentation");
	t.assert(hassubstr(doc, "Find"), "doc mentions Find");
	t.assert(hassubstr(doc, "pattern"), "doc mentions pattern");
}

# Test that Search tool loads and has correct name/doc
testSearchTool(t: ref T)
{
	tool := load Tool "/dis/veltro/tools/search.dis";
	if(tool == nil) {
		t.fatal(sys->sprint("cannot load search tool: %r"));
		return;
	}

	t.assertseq(tool->name(), "search", "search tool name");

	doc := tool->doc();
	t.assert(len doc > 0, "search tool has documentation");
	t.assert(hassubstr(doc, "Search"), "doc mentions Search");
	t.assert(hassubstr(doc, "regular expression"), "doc mentions regular expression");
}

# Test that Write tool loads and has correct name/doc
testWriteTool(t: ref T)
{
	tool := load Tool "/dis/veltro/tools/write.dis";
	if(tool == nil) {
		t.fatal(sys->sprint("cannot load write tool: %r"));
		return;
	}

	t.assertseq(tool->name(), "write", "write tool name");

	doc := tool->doc();
	t.assert(len doc > 0, "write tool has documentation");
	t.assert(hassubstr(doc, "Write"), "doc mentions Write");
}

testWriteRejectsControlDelimiterPath(t: ref T)
{
	tool := load Tool "/dis/veltro/tools/write.dis";
	if(tool == nil) {
		t.skip("cannot load write tool");
		return;
	}

	result := tool->exec("/tmp/veltro/scratch/a=b content");
	t.assert(hassubstr(result, "error: invalid path") &&
		hassubstr(result, "control delimiter"),
		"write rejects '=' in path before scratch/write checks");
}

# Test that Edit tool loads and has correct name/doc
testEditTool(t: ref T)
{
	tool := load Tool "/dis/veltro/tools/edit.dis";
	if(tool == nil) {
		t.fatal(sys->sprint("cannot load edit tool: %r"));
		return;
	}

	t.assertseq(tool->name(), "edit", "edit tool name");

	doc := tool->doc();
	t.assert(len doc > 0, "edit tool has documentation");
	t.assert(hassubstr(doc, "Edit"), "doc mentions Edit");
	t.assert(hassubstr(doc, "replace"), "doc mentions replace");
}

testEditRejectsControlDelimiterPath(t: ref T)
{
	tool := load Tool "/dis/veltro/tools/edit.dis";
	if(tool == nil) {
		t.skip("cannot load edit tool");
		return;
	}

	result := tool->exec("/tmp/veltro/scratch/a=b old new");
	t.assert(hassubstr(result, "error: invalid path") &&
		hassubstr(result, "control delimiter"),
		"edit rejects '=' in path before namespace/write checks");
}

testEditorRejectsControlDelimiterPath(t: ref T)
{
	tool := load Tool "/dis/veltro/tools/editor.dis";
	if(tool == nil) {
		t.skip("cannot load editor tool");
		return;
	}

	result := tool->exec("name /tmp/veltro/scratch/a=b");
	t.assert(hassubstr(result, "error: invalid path") &&
		hassubstr(result, "control delimiter"),
		"editor name rejects '=' in path before ctl write");

	result = tool->exec("open /tmp/veltro/scratch/a=b");
	t.assert(hassubstr(result, "error: invalid path") &&
		hassubstr(result, "control delimiter"),
		"editor open rejects '=' in path before stat/ctl write");
}

# Test that Exec tool loads and has correct name/doc
testExecTool(t: ref T)
{
	tool := load Tool "/dis/veltro/tools/exec.dis";
	if(tool == nil) {
		t.fatal(sys->sprint("cannot load exec tool: %r"));
		return;
	}

	t.assertseq(tool->name(), "exec", "exec tool name");

	doc := tool->doc();
	t.assert(len doc > 0, "exec tool has documentation");
	t.assert(hassubstr(doc, "Exec"), "doc mentions Exec");
	t.assert(hassubstr(doc, "command"), "doc mentions command");
}

# Test that the agent tool loads and has correct name/doc
testAgentTool(t: ref T)
{
	tool := load Tool "/dis/veltro/tools/agent.dis";
	if(tool == nil) {
		t.fatal(sys->sprint("cannot load agent tool: %r"));
		return;
	}

	t.assertseq(tool->name(), "agent", "agent tool name");

	doc := tool->doc();
	t.assert(len doc > 0, "agent tool has documentation");
	t.assert(hassubstr(doc, "Agent"), "doc mentions Agent");
	t.assert(hassubstr(doc, "tools"), "doc mentions tools");
	t.assert(hassubstr(doc, "paths"), "doc mentions paths");
}

# Test Read tool execution with a real file
testReadExec(t: ref T)
{
	tool := load Tool "/dis/veltro/tools/read.dis";
	if(tool == nil) {
		t.skip("cannot load read tool");
		return;
	}

	# Read this test file
	result := tool->exec("/tests/veltro_test.b");
	# The whole file is read now, and it says "error:" itself: an
	# error is a result that begins so.
	t.assert(len result < 6 || result[0:6] != "error:", "read should not return error");
	t.assert(hassubstr(result, "VeltroTest"), "should read file content");
}

# Test List tool execution with a real directory
testListExec(t: ref T)
{
	tool := load Tool "/dis/veltro/tools/list.dis";
	if(tool == nil) {
		t.skip("cannot load list tool");
		return;
	}

	# List the tests directory
	result := tool->exec("/tests");
	t.assert(!hassubstr(result, "error:"), "list should not return error");
	t.assert(hassubstr(result, "entries"), "should have entries count");
}

# Test Read tool error handling
testReadError(t: ref T)
{
	tool := load Tool "/dis/veltro/tools/read.dis";
	if(tool == nil) {
		t.skip("cannot load read tool");
		return;
	}

	# Try to read a nonexistent file
	result := tool->exec("/nonexistent/file/path");
	t.assert(hassubstr(result, "error:"), "should return error for missing file");
}

# Test List tool error handling
testListError(t: ref T)
{
	tool := load Tool "/dis/veltro/tools/list.dis";
	if(tool == nil) {
		t.skip("cannot load list tool");
		return;
	}

	# Try to list a nonexistent directory
	result := tool->exec("/nonexistent/directory");
	t.assert(hassubstr(result, "error:"), "should return error for missing directory");
}

# Helper function to check if a string contains a substring
hassubstr(s, sub: string): int
{
	if(len sub > len s)
		return 0;
	for(i := 0; i <= len s - len sub; i++) {
		if(s[i:i+len sub] == sub)
			return 1;
	}
	return 0;
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;

	if(testing == nil) {
		sys->fprint(sys->fildes(2), "cannot load testing module: %r\n");
		raise "fail:cannot load testing";
	}

	testing->init();

	# Check for verbose flag
	for(a := args; a != nil; a = tl a) {
		if(hd a == "-v")
			testing->verbose(1);
	}

	# Test tool loading and documentation
	run("ReadTool", testReadTool);
	run("ListTool", testListTool);
	run("FindTool", testFindTool);
	run("SearchTool", testSearchTool);
	run("WriteTool", testWriteTool);
	run("WriteRejectsControlDelimiterPath", testWriteRejectsControlDelimiterPath);
	run("EditTool", testEditTool);
	run("EditRejectsControlDelimiterPath", testEditRejectsControlDelimiterPath);
	run("EditorRejectsControlDelimiterPath", testEditorRejectsControlDelimiterPath);
	run("ExecTool", testExecTool);
	run("AgentTool", testAgentTool);

	# Test tool execution
	run("ReadExec", testReadExec);
	run("ListExec", testListExec);
	run("ReadError", testReadError);
	run("ListError", testListError);

	# Test spawn tool functionality

	# Print summary
	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
