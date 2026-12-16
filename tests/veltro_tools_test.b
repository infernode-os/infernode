implement VeltroToolsTest;

#
# Tests for new Veltro tools (Phase 1c)
#
# Tests: diff, json, memory tools
# Skips: http (requires network), git (requires git), ask (requires console)
#
# To run: cd $ROOT && ./emu/MacOSX/o.emu -r. /tests/veltro_tools_test.dis
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "testing.m";
	testing: Testing;
	T: import testing;

# Tool interface (same as /appl/veltro/tool.m)
Tool: module {
	init: fn(): string;
	name: fn(): string;
	doc:  fn(): string;
	exec: fn(args: string): string;
};

VeltroToolsTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/veltro_tools_test.b";

passed := 0;
failed := 0;
skipped := 0;

run(testname: string, testfn: ref fn(t: ref T))
{
	t := testing->newTsrc(testname, SRCFILE);
	{
		testfn(t);
	} exception {
	"fail:fatal" =>
		;
	"fail:skip" =>
		;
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

# Load a tool module
loadtool(name: string): Tool
{
	path := "/dis/veltro/tools/" + name + ".dis";
	mod := load Tool path;
	if(mod != nil)
		mod->init();
	return mod;
}

# Test diff tool - basic functionality
testDiffBasic(t: ref T)
{
	# Create two test files
	file1 := "/tmp/test_diff_a.txt";
	file2 := "/tmp/test_diff_b.txt";

	# Write file1
	fd := sys->create(file1, Sys->OWRITE, 8r644);
	if(fd == nil) {
		t.fatal("cannot create test file 1");
		return;
	}
	sys->fprint(fd, "line1\nline2\nline3\n");
	fd = nil;

	# Write file2 (modified)
	fd = sys->create(file2, Sys->OWRITE, 8r644);
	if(fd == nil) {
		t.fatal("cannot create test file 2");
		return;
	}
	sys->fprint(fd, "line1\nline2modified\nline3\n");
	fd = nil;

	# Load and test diff tool
	diff := loadtool("diff");
	if(diff == nil) {
		t.skip("diff tool not available");
		return;
	}

	# Run diff
	result := diff->exec(file1 + " " + file2);
	t.log("diff result: " + result);

	# Should contain diff output (not error)
	if(len result > 5 && result[0:5] == "error") {
		t.error("diff returned error: " + result);
	}

	# Should contain +/- markers for changes
	t.assert(hassubstr(result, "line2modified") || hassubstr(result, "+line2") || hassubstr(result, "-line2"),
		"diff should show change in line2");

	# Cleanup
	sys->remove(file1);
	sys->remove(file2);
}

# Test diff tool - identical files
testDiffIdentical(t: ref T)
{
	file1 := "/tmp/test_diff_same1.txt";
	file2 := "/tmp/test_diff_same2.txt";

	# Create identical files
	content := "same\ncontent\nhere\n";
	fd := sys->create(file1, Sys->OWRITE, 8r644);
	if(fd != nil) {
		sys->fprint(fd, "%s", content);
		fd = nil;
	}
	fd = sys->create(file2, Sys->OWRITE, 8r644);
	if(fd != nil) {
		sys->fprint(fd, "%s", content);
		fd = nil;
	}

	diff := loadtool("diff");
	if(diff == nil) {
		t.skip("diff tool not available");
		return;
	}

	result := diff->exec(file1 + " " + file2);
	t.log("identical files result: " + result);

	# Should indicate files are identical
	t.assert(hassubstr(result, "identical"), "diff of identical files should say 'identical'");

	sys->remove(file1);
	sys->remove(file2);
}

# Test JSON tool - parse and query
testJsonParse(t: ref T)
{
	json := loadtool("json");
	if(json == nil) {
		t.skip("json tool not available");
		return;
	}

	# Create test JSON file
	jsonfile := "/tmp/test.json";
	fd := sys->create(jsonfile, Sys->OWRITE, 8r644);
	if(fd == nil) {
		t.fatal("cannot create test JSON file");
		return;
	}
	sys->fprint(fd, `{"name": "test", "value": 42, "nested": {"key": "val"}}`);
	fd = nil;

	# Query .name
	result := json->exec(jsonfile + " .name");
	t.log(".name result: " + result);
	if(len result > 5 && result[0:5] == "error") {
		t.error("json query failed: " + result);
	} else {
		t.assert(hassubstr(result, "test"), "should find 'test' in name query");
	}

	# Query .value
	result = json->exec(jsonfile + " .value");
	t.log(".value result: " + result);
	t.assert(hassubstr(result, "42"), "should find 42 in value query");

	# Query .nested.key
	result = json->exec(jsonfile + " .nested.key");
	t.log(".nested.key result: " + result);
	t.assert(hassubstr(result, "val"), "should find 'val' in nested key query");

	sys->remove(jsonfile);
}

# Test JSON tool - array access
testJsonArray(t: ref T)
{
	json := loadtool("json");
	if(json == nil) {
		t.skip("json tool not available");
		return;
	}

	jsonfile := "/tmp/test_array.json";
	fd := sys->create(jsonfile, Sys->OWRITE, 8r644);
	if(fd == nil) {
		t.fatal("cannot create test JSON file");
		return;
	}
	sys->fprint(fd, `{"items": ["first", "second", "third"]}`);
	fd = nil;

	# Query .items[0]
	result := json->exec(jsonfile + " .items[0]");
	t.log(".items[0] result: " + result);
	t.assert(hassubstr(result, "first"), "should find 'first' at index 0");

	# Query .items[1]
	result = json->exec(jsonfile + " .items[1]");
	t.log(".items[1] result: " + result);
	t.assert(hassubstr(result, "second"), "should find 'second' at index 1");

	sys->remove(jsonfile);
}

# Test memory tool - save and load
testMemorySaveLoad(t: ref T)
{
	mem := loadtool("memory");
	if(mem == nil) {
		t.skip("memory tool not available");
		return;
	}

	# Save a value
	result := mem->exec("save testkey testvalue123");
	t.log("save result: " + result);
	if(len result > 5 && result[0:5] == "error") {
		t.error("memory save failed: " + result);
		return;
	}

	# Load the value back
	result = mem->exec("load testkey");
	t.log("load result: " + result);
	t.assertseq(result, "testvalue123", "loaded value should match saved value");

	# Clean up
	mem->exec("delete testkey");
}

# Test memory tool - list keys
testMemoryList(t: ref T)
{
	mem := loadtool("memory");
	if(mem == nil) {
		t.skip("memory tool not available");
		return;
	}

	# Save a few values
	mem->exec("save listkey1 value1");
	mem->exec("save listkey2 value2");

	# List keys
	result := mem->exec("list");
	t.log("list result: " + result);

	t.assert(hassubstr(result, "listkey1"), "list should contain listkey1");
	t.assert(hassubstr(result, "listkey2"), "list should contain listkey2");

	# Clean up
	mem->exec("delete listkey1");
	mem->exec("delete listkey2");
}

# Test memory tool - append
testMemoryAppend(t: ref T)
{
	mem := loadtool("memory");
	if(mem == nil) {
		t.skip("memory tool not available");
		return;
	}

	# Save initial value
	mem->exec("save appendkey hello");

	# Append to it
	result := mem->exec("append appendkey world");
	t.log("append result: " + result);

	# Load and verify
	result = mem->exec("load appendkey");
	t.assertseq(result, "helloworld", "appended value should be concatenated");

	# Clean up
	mem->exec("delete appendkey");
}

# Test memory tool - delete
testMemoryDelete(t: ref T)
{
	mem := loadtool("memory");
	if(mem == nil) {
		t.skip("memory tool not available");
		return;
	}

	# Save and verify
	mem->exec("save delkey todelete");
	result := mem->exec("load delkey");
	t.assertseq(result, "todelete", "saved value should exist");

	# Delete
	result = mem->exec("delete delkey");
	t.log("delete result: " + result);

	# Verify deleted
	result = mem->exec("load delkey");
	t.assert(hassubstr(result, "error") || hassubstr(result, "not found"),
		"deleted key should not be found");
}

# Test todo tool - add and list
testTodoAddList(t: ref T)
{
	todo := loadtool("todo");
	if(todo == nil) {
		t.skip("todo tool not available");
		return;
	}

	# Start clean
	todo->exec("clear");

	# Add two items
	r1 := todo->exec("add First task");
	t.log("add result: " + r1);
	t.assert(hassubstr(r1, "added item 1"), "first add should return 'added item 1'");

	r2 := todo->exec("add Second task");
	t.log("add result: " + r2);
	t.assert(hassubstr(r2, "added item 2"), "second add should return 'added item 2'");

	# List should show both
	listed := todo->exec("list");
	t.log("list result: " + listed);
	t.assert(hassubstr(listed, "First task"), "list should contain first task");
	t.assert(hassubstr(listed, "Second task"), "list should contain second task");
	t.assert(hassubstr(listed, "pending"), "list should show pending status");

	# Clean up
	todo->exec("clear");
}

# Test todo tool - done
testTodoDone(t: ref T)
{
	todo := loadtool("todo");
	if(todo == nil) {
		t.skip("todo tool not available");
		return;
	}

	todo->exec("clear");
	todo->exec("add Task A");
	todo->exec("add Task B");

	# Mark first done
	r := todo->exec("done 1");
	t.log("done result: " + r);
	t.assert(hassubstr(r, "item 1 done"), "done should confirm item 1");
	t.assert(hassubstr(r, "Task A"), "done should show task text");

	# Status should reflect
	s := todo->exec("status");
	t.log("status: " + s);
	t.assert(hassubstr(s, "1 pending"), "status should show 1 pending");
	t.assert(hassubstr(s, "1 done"), "status should show 1 done");

	todo->exec("clear");
}

# Test todo tool - delete and clear
testTodoDeleteClear(t: ref T)
{
	todo := loadtool("todo");
	if(todo == nil) {
		t.skip("todo tool not available");
		return;
	}

	todo->exec("clear");
	todo->exec("add Alpha");
	todo->exec("add Beta");
	todo->exec("add Gamma");

	# Delete middle item
	r := todo->exec("delete 2");
	t.log("delete result: " + r);
	t.assert(hassubstr(r, "deleted item 2"), "delete should confirm item 2");
	t.assert(hassubstr(r, "Beta"), "delete should show task text");

	# List should still have Alpha and Gamma
	listed := todo->exec("list");
	t.assert(hassubstr(listed, "Alpha"), "list should still have Alpha");
	t.assert(hassubstr(listed, "Gamma"), "list should still have Gamma");
	t.assert(!hassubstr(listed, "Beta"), "list should not have Beta");

	# Clear all
	c := todo->exec("clear");
	t.log("clear result: " + c);
	t.assert(hassubstr(c, "cleared"), "clear should report cleared");

	# List should be empty
	empty := todo->exec("list");
	t.assert(hassubstr(empty, "no items") || !hassubstr(empty, "pending"),
		"list after clear should be empty");
}

# Test todo tool - status empty and error cases
testTodoStatus(t: ref T)
{
	todo := loadtool("todo");
	if(todo == nil) {
		t.skip("todo tool not available");
		return;
	}

	todo->exec("clear");

	# Status on empty list
	s := todo->exec("status");
	t.log("empty status: " + s);
	t.assert(hassubstr(s, "0 item"), "empty status should report 0 items");

	# Error on bad item number
	e := todo->exec("done 99");
	t.assert(hassubstr(e, "error") || hassubstr(e, "not found"),
		"done on missing item should error");

	# Error on missing subcommand
	e2 := todo->exec("");
	t.assert(hassubstr(e2, "error"), "empty exec should return error");
}

# Helper: check if s contains substr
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

# A file that cannot be read to its end is not "no matches": the line
# looked for may be in the part not read (agentcampaign's huge case had
# grep answer "no matches found" for a line that was there).
testGrepReadFails(t: ref T)
{
	grep := loadtool("grep");
	if(grep == nil) {
		t.skip("grep tool not available");
		return;
	}
	sys->bind("#s", "/chan", Sys->MBEFORE);
	fio := sys->file2chan("/chan", "grepfail.txt");
	if(fio == nil) {
		t.skip(sys->sprint("file2chan: %r"));
		return;
	}
	spawn failingfile(fio);
	r := grep->exec("needle /chan/grepfail.txt");
	t.log("grep: " + r);
	t.assert(r != "no matches found", "a read that fails is not no matches");
	t.assert(hasstr(r, "could not search"), "the failure said: " + r);
	t.assert(hasstr(r, "grepfail.txt"), "the file named: " + r);
}

# The mail tool checks what it is given before it writes: flags are
# seen and flagged alone (it wrote any flag, \Deleted among them, which
# removes mail on a server that expunges), a uid is digits and a box
# one name (both were pasted into a path).  An argument that does not
# pass is answered with its own refusal, before any file is opened;
# one that passes goes on to /mnt/mail, whatever is there.
testMailArgs(t: ref T)
{
	mail := loadtool("mail");
	if(mail == nil) {
		t.skip("mail tool not available");
		return;
	}
	refused := array[] of {
		"flag 12 Deleted", "flag 12 +Deleted", "flag 12 -Deleted",
		"flag 12 deleted", "flag 12 \\Deleted", "flag 12 Draft",
		"flag 12 Answered", "flag 12 seen Deleted", "flag 12 bogus",
		"flag 12 +", "flag 12 seenx",
	};
	for(i := 0; i < len refused; i++) {
		r := mail->exec(refused[i]);
		t.assert(hasstr(r, "seen and flagged only"), refused[i] + ": " + r);
	}
	baduid := array[] of {
		"flag ../../ctl seen", "flag 12/../13 seen", "flag -1 seen",
		"flag 12a seen", "flag 99999999999 seen",
		"read ../102", "read 1/2", "read .", "read 12\n13",
	};
	for(i = 0; i < len baduid; i++) {
		r := mail->exec(baduid[i]);
		t.assert(hasstr(r, "bad uid"), baduid[i] + ": " + r);
	}
	badbox := array[] of {
		"list ..", "list .", "list a/b", "list ../../ctl", "unread /",
		"read 12 ../INBOX", "read 12 a/b", "list IN\nBOX", "list a\rb",
		"list a\u007fb",
	};
	for(i = 0; i < len badbox; i++) {
		r := mail->exec(badbox[i]);
		t.assert(hasstr(r, "bad box"), badbox[i] + ": " + r);
	}
	taken := array[] of {
		"flag 12 seen", "flag 12 +Seen", "flag 12 -seen", "flag 12 Flagged",
		"flag 12 -flagged +seen", "flag 12 \\Seen", "read 12", "read 12 Archive",
		"list", "list [Gmail]:Sent Mail"[0:17], "unread INBOX",
	};
	for(i = 0; i < len taken; i++) {
		r := mail->exec(taken[i]);
		# whatever /mnt/mail holds (another test of the suite may have
		# left one), an argument that passes is not answered with a refusal
		t.assert(!hasstr(r, "seen and flagged only") && !hasstr(r, "bad uid")
			&& !hasstr(r, "bad box"), taken[i] + ": " + r);
	}
}

# Lines that are not text: NULs, bytes that are no UTF-8, terminal
# escapes, a line of 20000 characters.  read showed a line with a NUL as
# empty and joined the next to it (%s ends at a NUL); grep showed it
# empty, and matched only the first 16384 characters of a line, so a
# word further along was not found and nothing said so (agentcampaign's
# hostile: three apples of four).
testOddLines(t: ref T)
{
	grep := loadtool("grep");
	read := loadtool("read");
	if(grep == nil || read == nil) {
		t.skip("grep or read tool not available");
		return;
	}
	path := "/tmp/vtt_oddlines.txt";
	fd := sys->create(path, Sys->OWRITE, 8r644);
	if(fd == nil) {
		t.skip(sys->sprint("create %s: %r", path));
		return;
	}
	b := array of byte "apple one\n";
	sys->write(fd, b, len b);
	b = array[] of {byte 0, byte 0, byte 'b', byte 16rff, byte 16rfe, byte ' '};
	sys->write(fd, b, len b);
	b = array of byte "apple two\n\u001b[31mred\u001b[0m apple three\n";
	sys->write(fd, b, len b);
	long := array[20000] of {* => byte 'x'};
	sys->write(fd, long, len long);
	b = array of byte " apple four\npear\n";
	sys->write(fd, b, len b);
	fd = nil;

	r := read->exec(path);
	t.log("read: " + r);
	t.assert(hasstr(r, "apple two"), "read shows a line after its NULs: " + r);
	t.assert(hasstr(r, "\n    3\t"), "and the next line on a line of its own");
	t.assert(hasstr(r, "\u2400"), "a NUL shown as U+2400");

	r = grep->exec("apple " + path);
	t.log("grep: " + r);
	t.assert(hasstr(r, "4 matches"), "grep finds the four apples: " + r);
	t.assert(hasstr(r, "apple two"), "a matched line shown past its NULs");
	t.assert(hasstr(r, ":4: ...") && hasstr(r, "apple four"),
		"a match 20000 characters along a line found and shown");
	r = grep->exec("'^apple' " + path);
	t.assert(hasstr(r, "1 match") && !hasstr(r, "apple four"),
		"^ matches only a line's start, not a piece of a long line's: " + r);
	r = grep->exec("'four$' " + path);
	t.assert(hasstr(r, ":4:"), "$ matches at the end of a long line: " + r);
	sys->remove(path);
}

failingfile(fio: ref Sys->FileIO)
{
	n := 0;
	for(;;) alt {
	(nil, nil, nil, rc) := <-fio.read =>
		if(rc == nil)
			continue;
		if(n++ == 0)
			rc <-= (array of byte "a first line\nand a second\n", nil);
		else
			rc <-= (nil, "the device went away");
	(nil, nil, nil, wc) := <-fio.write =>
		if(wc != nil)
			wc <-= (0, "read only");
	}
}

hasstr(s, sub: string): int
{
	for(i := 0; i + len sub <= len s; i++)
		if(s[i:i+len sub] == sub)
			return 1;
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

	for(a := args; a != nil; a = tl a) {
		if(hd a == "-v")
			testing->verbose(1);
	}

	# Diff tests
	run("DiffBasic", testDiffBasic);
	run("DiffIdentical", testDiffIdentical);

	# JSON tests
	run("JsonParse", testJsonParse);
	run("JsonArray", testJsonArray);

	# Memory tests
	run("MemorySaveLoad", testMemorySaveLoad);
	run("MemoryList", testMemoryList);
	run("MemoryAppend", testMemoryAppend);
	run("MemoryDelete", testMemoryDelete);

	# Todo tests
	run("TodoAddList", testTodoAddList);
	run("TodoDone", testTodoDone);
	run("TodoDeleteClear", testTodoDeleteClear);
	run("TodoStatus", testTodoStatus);
	run("GrepReadFails", testGrepReadFails);
	run("OddLines", testOddLines);
	run("MailArgs", testMailArgs);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
