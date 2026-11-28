implement AwkTest;

#
# awk_test - Test the awk command
#
# Tests awk by loading it as a module and invoking init()
# with various programs and inputs.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;

include "testing.m";
	testing: Testing;
	T: import testing;

AwkTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

Cmd: module
{
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

passed := 0;
failed := 0;
skipped := 0;

SRCFILE: con "/tests/awk_test.b";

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

# Helper: write content to a temp file and return path
writetemp(content: string, suffix: string): string
{
	path := sys->sprint("/tmp/awk_test_%s", suffix);
	fd := sys->create(path, Sys->OWRITE, 8r644);
	if(fd == nil)
		return nil;
	data := array of byte content;
	sys->write(fd, data, len data);
	return path;
}

# Helper: run awk command with given args and input, return stdout
runawk(args: list of string, input: string): string
{
	# Write input to temp file
	inpath := writetemp(input, "in");
	if(inpath == nil)
		return nil;

	# Build full args: awk <args> <inpath>
	rargs: list of string;
	for(a := args; a != nil; a = tl a)
		rargs = hd a :: rargs;
	rargs = inpath :: rargs;

	# Reverse
	fargs: list of string;
	for(; rargs != nil; rargs = tl rargs)
		fargs = hd rargs :: fargs;

	# Use pipe to capture output
	p := array[2] of ref Sys->FD;
	if(sys->pipe(p) < 0)
		return nil;

	done := chan of int;
	spawn runawkproc(fargs, p[1], done);

	p[1] = nil;
	outbuf := array[8192] of byte;
	total := 0;
	for(;;) {
		n := sys->read(p[0], outbuf[total:], len outbuf - total);
		if(n <= 0)
			break;
		total += n;
	}
	p[0] = nil;

	<-done;
	sys->remove(inpath);

	if(total == 0)
		return "";
	return string outbuf[:total];
}

runawkproc(args: list of string, stdout: ref Sys->FD, done: chan of int)
{
	# Save the real stdout: the fd table is shared across spawn, so
	# parking /dev/null in slot 1 (the previous EOF fix here) silenced
	# every test-result line printed after the first runawk call.
	origout := sys->fildes(1);
	sys->dup(stdout.fd, 1);
	stdout = nil;

	{
		awk := load Cmd "/dis/awk.dis";
		if(awk != nil)
			awk->init(nil, "awk" :: args);
	} exception {
	"*" =>
		;
	}
	# Restore fd 1 so the pipe's write end closes (parent's read EOFs)
	sys->dup(origout.fd, 1);
	done <-= 1;
}

# Test basic print
testPrintAll(t: ref T)
{
	result := runawk("{print}" :: nil, "hello\nworld\n");
	if(result == nil) {
		t.skip("cannot run awk");
		return;
	}
	t.assertseq(result, "hello\nworld\n", "print all lines");
}

# Test field extraction
testFieldExtract(t: ref T)
{
	result := runawk("{print $2}" :: nil, "one two three\nfour five six\n");
	if(result == nil) {
		t.skip("cannot run awk");
		return;
	}
	t.assertseq(result, "two\nfive\n", "print field 2");
}

# Test custom field separator
testFieldSep(t: ref T)
{
	result := runawk("-F" :: ":" :: "{print $2}" :: nil, "a:b:c\nd:e:f\n");
	if(result == nil) {
		t.skip("cannot run awk");
		return;
	}
	t.assertseq(result, "b\ne\n", "custom field separator");
}

# Test pattern matching
testPattern(t: ref T)
{
	result := runawk("/two/{print}" :: nil, "one\ntwo\nthree\n");
	if(result == nil) {
		t.skip("cannot run awk");
		return;
	}
	t.assertseq(result, "two\n", "regex pattern match");
}

# Test BEGIN block
testBegin(t: ref T)
{
	result := runawk("BEGIN{print \"hello\"}" :: nil, "");
	if(result == nil) {
		t.skip("cannot run awk");
		return;
	}
	t.assertseq(result, "hello\n", "BEGIN block");
}

# Test END block with NR
testEndNR(t: ref T)
{
	result := runawk("END{print NR}" :: nil, "a\nb\nc\n");
	if(result == nil) {
		t.skip("cannot run awk");
		return;
	}
	t.assertseq(result, "3\n", "END block with NR");
}

# Test arithmetic
testArithmetic(t: ref T)
{
	result := runawk("{s+=$1} END{print s}" :: nil, "10\n20\n30\n");
	if(result == nil) {
		t.skip("cannot run awk");
		return;
	}
	t.assertseq(result, "60\n", "sum of field 1");
}

# Test NF (number of fields)
testNF(t: ref T)
{
	result := runawk("{print NF}" :: nil, "a b c\nd e\nf\n");
	if(result == nil) {
		t.skip("cannot run awk");
		return;
	}
	t.assertseq(result, "3\n2\n1\n", "NF counts fields");
}

# Test variable assignment with -v
testVarAssign(t: ref T)
{
	result := runawk("-v" :: "x=42" :: "{print x}" :: nil, "line\n");
	if(result == nil) {
		t.skip("cannot run awk");
		return;
	}
	t.assertseq(result, "42\n", "-v variable assignment");
}

# Test if/else
testIfElse(t: ref T)
{
	result := runawk("{if($1>2) print \"big\"; else print \"small\"}" :: nil, "1\n3\n");
	if(result == nil) {
		t.skip("cannot run awk");
		return;
	}
	t.assertseq(result, "small\nbig\n", "if/else control flow");
}

# Test for loop
testForLoop(t: ref T)
{
	result := runawk("BEGIN{for(i=1;i<=3;i++) print i}" :: nil, "");
	if(result == nil) {
		t.skip("cannot run awk");
		return;
	}
	t.assertseq(result, "1\n2\n3\n", "for loop");
}

# Test string concatenation
testStringConcat(t: ref T)
{
	result := runawk("{print $1 \"-\" $2}" :: nil, "hello world\n");
	if(result == nil) {
		t.skip("cannot run awk");
		return;
	}
	t.assertseq(result, "hello-world\n", "string concatenation");
}

# Test length function
testLength(t: ref T)
{
	result := runawk("{print length($0)}" :: nil, "hello\n");
	if(result == nil) {
		t.skip("cannot run awk");
		return;
	}
	t.assertseq(result, "5\n", "length function");
}

# Test substr function
testSubstr(t: ref T)
{
	result := runawk("{print substr($0,2,3)}" :: nil, "abcdef\n");
	if(result == nil) {
		t.skip("cannot run awk");
		return;
	}
	t.assertseq(result, "bcd\n", "substr function");
}

# Test index function
testIndex(t: ref T)
{
	result := runawk("{print index($0,\"cd\")}" :: nil, "abcdef\n");
	if(result == nil) {
		t.skip("cannot run awk");
		return;
	}
	t.assertseq(result, "3\n", "index function");
}

# Test associative arrays
testArrays(t: ref T)
{
	input := "a 1\nb 2\na 3\nb 4\n";
	result := runawk("{s[$1]+=$2} END{print s[\"a\"], s[\"b\"]}" :: nil, input);
	if(result == nil) {
		t.skip("cannot run awk");
		return;
	}
	t.assertseq(result, "4 6\n", "associative arrays");
}

# Test printf
testPrintf(t: ref T)
{
	result := runawk("BEGIN{printf \"%d %s\\n\", 42, \"hello\"}" :: nil, "");
	if(result == nil) {
		t.skip("cannot run awk");
		return;
	}
	t.assertseq(result, "42 hello\n", "printf formatting");
}

# Test OFS
testOFS(t: ref T)
{
	result := runawk("BEGIN{OFS=\",\"} {print $1,$2}" :: nil, "a b\n");
	if(result == nil) {
		t.skip("cannot run awk");
		return;
	}
	t.assertseq(result, "a,b\n", "OFS output field separator");
}

# Test comparison expression as pattern
testComparisonPattern(t: ref T)
{
	result := runawk("$1 > 5" :: nil, "3\n7\n1\n9\n");
	if(result == nil) {
		t.skip("cannot run awk");
		return;
	}
	t.assertseq(result, "7\n9\n", "comparison as pattern");
}

# Test user-defined function
testUserFunction(t: ref T)
{
	prog := "function double(x) { return x*2 } { print double($1) }";
	result := runawk(prog :: nil, "5\n10\n");
	if(result == nil) {
		t.skip("cannot run awk");
		return;
	}
	t.assertseq(result, "10\n20\n", "user-defined function");
}

# $0 must keep the input text verbatim; it is rebuilt with OFS only
# when a field is assigned.  (Reading $0 used to rejoin the fields
# with OFS, turning tabs into spaces.)
testRecordVerbatim(t: ref T)
{
	prog := "{ print index($0, \"\\t\"), length($0), split($0, f, \"\\t\"), NF }";
	result := runawk(prog :: nil, "a\tb\tc\n");
	if(result == nil) {
		t.skip("cannot run awk");
		return;
	}
	t.assertseq(result, "2 5 3 3\n", "$0 keeps tabs");

	result = runawk("{ print }" :: nil, "  a   b  \n");
	t.assertseq(result, "  a   b  \n", "$0 keeps whitespace runs");

	result = runawk("{ s = $0; n = gsub(/\\t/, \"|\", s); print n, s }" :: nil, "a\tb\tc\n");
	t.assertseq(result, "2 a|b|c\n", "gsub /\\t/ on copy of $0");
}

# Assigning a field (or NF) rebuilds $0 with OFS
testFieldAssignRebuild(t: ref T)
{
	result := runawk("{ $2 = \"X\"; print }" :: nil, "a b c\n");
	if(result == nil) {
		t.skip("cannot run awk");
		return;
	}
	t.assertseq(result, "a X c\n", "field assign rebuilds $0");

	result = runawk("{ $2 = \"X\"; print }" :: nil, "a\tb\tc\n");
	t.assertseq(result, "a X c\n", "field assign rebuilds tab record with OFS");

	result = runawk("BEGIN { OFS = \"-\" } { $5 = \"e\"; print; print NF }" :: nil, "a b c\n");
	t.assertseq(result, "a-b-c--e\n5\n", "assign past NF extends record");

	result = runawk("{ NF = 2; print; print $1 }" :: nil, "a b c\n");
	t.assertseq(result, "a b\na\n", "NF assign truncates, $1 intact");
}

# FS = "\t" splits on tabs and keeps empty fields
testTabFS(t: ref T)
{
	result := runawk("BEGIN { FS = \"\\t\" } { print NF, $2; print }" :: nil, "a b\t\tc\n");
	if(result == nil) {
		t.skip("cannot run awk");
		return;
	}
	t.assertseq(result, "3 \na b\t\tc\n", "FS tab split");
}

# break/continue in every loop kind, including for-in, inside if,
# and in nested loops (break used to escape as an uncaught exception)
testBreakContinue(t: ref T)
{
	# probe with a trivial program: a broken break yields no output at all
	if(runawk("BEGIN { print 1 }" :: nil, "") == nil) {
		t.skip("cannot run awk");
		return;
	}

	prog := "{ a[$0] = 1 } END { for (k in a) { print \"k\"; break }; print \"survived\" }";
	result := runawk(prog :: nil, "x\ny\n");
	t.assertseq(result, "k\nsurvived\n", "break in for-in");

	prog = "{ a[$0] = 1 } END { for (k in a) { n++; if (1) continue; print \"bad\" }; print n }";
	result = runawk(prog :: nil, "x\ny\n");
	t.assertseq(result, "2\n", "continue in for-in");

	result = runawk("BEGIN { for (i = 0; i < 5; i++) { if (i == 2) break; print i } }" :: nil, "");
	t.assertseq(result, "0\n1\n", "break in if in for");

	result = runawk("BEGIN { for (i = 0; i < 4; i++) { if (i == 1) continue; print i } }" :: nil, "");
	t.assertseq(result, "0\n2\n3\n", "continue in if in for");

	prog = "BEGIN { while (1) { i++; if (i > 3) break; if (i == 2) continue; print i } }";
	result = runawk(prog :: nil, "");
	t.assertseq(result, "1\n3\n", "break/continue in while");

	result = runawk("BEGIN { do { i++; if (i == 2) break } while (i < 10); print i }" :: nil, "");
	t.assertseq(result, "2\n", "break in do-while");

	prog = "BEGIN { for (i = 0; i < 2; i++) for (j = 0; j < 3; j++) { if (j == 1) break; print i, j } }";
	result = runawk(prog :: nil, "");
	t.assertseq(result, "0 0\n1 0\n", "break leaves inner loop only");
}


# Regression tests for the POSIX semantics put right in November 2026
Regcase: adt {
	name, prog, input, want, msg: string;
};

regcases := array[] of {
	Regcase("Strnum",
		"$1 >= 10",
		"9\n10\n100\nabc\n1e1\n 3 \n", "10\n100\nabc\n1e1\n",
		"fields compare as numbers when both look like numbers"),
	Regcase("NumPrefix",
		"{print $1+0}",
		"1e1\n 3 f\n4x\n.5\n", "10\n3\n4\n0.5\n",
		"a string's leading number, exponent included"),
	Regcase("Uninit",
		"BEGIN{print x \"|\" x+0; if (x == 0 && x == \"\") print \"both\"}",
		"", "|0\nboth\n",
		"an unset variable is \"\" and 0"),
	Regcase("StringZeroTrue",
		"BEGIN{x = \"0\"; if (x) print \"t\"; else print \"f\"}",
		"", "t\n",
		"a string constant \"0\" is true"),
	Regcase("FieldZeroFalse",
		"{if ($1) print \"t\"; else print \"f\"}",
		"0\n0.0\nx\n", "f\nf\nt\n",
		"a field that is the number 0 is false"),
	Regcase("IntegerOutput",
		"BEGIN{print 1e10, 2^53, 0.1, 100/3, -0}",
		"", "10000000000 9007199254740992 0.1 33.3333 -0\n",
		"integral values print as integers"),
	Regcase("Convfmt",
		"BEGIN{CONVFMT = \"%.2g\"; x = 3.14159 \"\"; print x; OFMT = \"%.3f\"; print 3.14159}",
		"", "3.1\n3.142\n",
		"CONVFMT converts, OFMT prints"),
	Regcase("ModReal",
		"BEGIN{print 7.5 % 2, -7 % 3, 2**3, -2^2, 2^3^2, 2^-1}",
		"", "1.5 -1 8 -4 512 0.5\n",
		"% of reals, ** and the power's precedence"),
	Regcase("BareLength",
		"{print length, length()}",
		"abc\n\n", "3 3\n0 0\n",
		"length with no parentheses"),
	Regcase("PrintRedirect",
		"BEGIN{print \"a\" > \"/tmp/awk_test_out\"; close(\"/tmp/awk_test_out\"); getline l < \"/tmp/awk_test_out\"; print l, (1 > 0)}",
		"", "a 1\n",
		"> in print is a redirection, in parentheses a comparison"),
	Regcase("Subscripts",
		"BEGIN{a[1,2] = 3; print ((1,2) in a), ((2,1) in a); for (k in a) {split(k, p, SUBSEP); print p[1], p[2]}}",
		"", "1 0\n1 2\n",
		"multiple subscripts and (i,j) in a"),
	Regcase("ArrayCreate",
		"{a[$1]} END{for (k in a) n++; print n, (\"z\" in a), n}",
		"x\ny\nx\n", "2 0 2\n",
		"a reference makes an element, in does not"),
	Regcase("HashScale",
		"BEGIN{for (i = 0; i < 50000; i++) a[i] = i; for (k in a) n += a[k]; print n}",
		"", "1249975000\n",
		"50000 elements"),
	Regcase("Getline",
		"NR==1{getline; print $0, NR}",
		"a\nb\nc\n", "b 2\n",
		"getline reads the next record"),
	Regcase("GetlineVar",
		"NR==1{getline x; print x, $0, NR}",
		"a\nb\nc\n", "b a 2\n",
		"getline var sets var and NR"),
	Regcase("GetlineBegin",
		"BEGIN{getline; print \"first\", $0}",
		"a\nb\n", "first a\n",
		"getline in BEGIN reads the first file"),
	Regcase("CmdGetline",
		"BEGIN{\"echo hi there\" | getline v; print v; while ((\"echo a; echo b\" | getline w) > 0) n++; print n}",
		"", "hi there\n2\n",
		"cmd | getline"),
	Regcase("System",
		"BEGIN{printf \"x\"; r = system(\"echo y\"); print r; print system(\"\")}",
		"", "xy\n0\n0\n",
		"system runs sh, after what was printed"),
	Regcase("PrintPipe",
		"BEGIN{print \"b\" | \"sort\"; print \"a\" | \"sort\"; close(\"sort\"); print \"z\"}",
		"", "a\nb\nz\n",
		"print | cmd, close waits for it"),
	Regcase("FuncArrayRef",
		"function g(arr) {arr[\"x\"] = 1} BEGIN{g(A); print A[\"x\"]}",
		"", "1\n",
		"an unset variable passed as an array"),
	Regcase("FuncLocals",
		"function h(a,   loc) {loc = a; return loc * 2} function f(n) {return n <= 1 ? 1 : n * f(n-1)} BEGIN{loc = \"g\"; print h(2), loc, f(10)}",
		"", "4 g 3628800\n",
		"parameters are local; recursion"),
	Regcase("ReturnType",
		"function n() {return \"10\"} BEGIN{if (n() < 9) print \"string\"; else print \"number\"}",
		"", "string\n",
		"a returned string stays a string"),
	Regcase("Paragraphs",
		"BEGIN{RS = \"\"} {print NR \": \" $1 \"|\" NF}",
		"a b\nc\n\n\nd\n", "1: a|3\n2: d|1\n",
		"RS empty: paragraphs, newline a field separator"),
	Regcase("ExitBegin",
		"BEGIN{exit} END{print \"end\"}",
		"a\n", "end\n",
		"exit in BEGIN runs END"),
	Regcase("GsubAnchor",
		"BEGIN{s = \"aaa\"; gsub(/^a/, \"x\", s); t = \"abc\"; gsub(/b*/, \"-\", t); print s, t}",
		"", "xaa -a-c-\n",
		"^ anchors at the start only; no empty match after a match"),
	Regcase("SplitChars",
		"BEGIN{n = split(\"abc\", q, \"\"); print n, q[1], q[3]; n = split(\"\", r); print n}",
		"", "3 a c\n0\n",
		"split on the empty string"),
	Regcase("SubstrEdges",
		"BEGIN{print substr(\"hello\", 0, 2) \"|\" substr(\"hello\", -1) \"|\" substr(\"hello\", 2.7, 1.6) \"|\" substr(\"hello\", 9) \"|\"}",
		"", "h|hello|e||\n",
		"substr covers the positions asked for"),
};

regtest: Regcase;

testReg(t: ref T)
{
	result := runawk(regtest.prog :: nil, regtest.input);
	if(result == nil) {
		t.skip("cannot run awk");
		return;
	}
	t.assertseq(result, regtest.want, regtest.msg);
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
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

	# Skip all tests if awk.dis is not available
	{
		awk := load Cmd "/dis/awk.dis";
		if(awk == nil) {
			sys->fprint(sys->fildes(2), "SKIP: awk.dis not found — skipping awk tests\n");
			return;
		}
	} exception {
	"*" =>
		sys->fprint(sys->fildes(2), "SKIP: awk.dis not loadable — skipping awk tests\n");
		return;
	}

	run("PrintAll", testPrintAll);
	run("FieldExtract", testFieldExtract);
	run("FieldSep", testFieldSep);
	run("Pattern", testPattern);
	run("Begin", testBegin);
	run("EndNR", testEndNR);
	run("Arithmetic", testArithmetic);
	run("NF", testNF);
	run("VarAssign", testVarAssign);
	run("IfElse", testIfElse);
	run("ForLoop", testForLoop);
	run("StringConcat", testStringConcat);
	run("Length", testLength);
	run("Substr", testSubstr);
	run("Index", testIndex);
	run("Arrays", testArrays);
	run("Printf", testPrintf);
	run("OFS", testOFS);
	run("ComparisonPattern", testComparisonPattern);
	run("UserFunction", testUserFunction);
	run("RecordVerbatim", testRecordVerbatim);
	run("FieldAssignRebuild", testFieldAssignRebuild);
	run("TabFS", testTabFS);
	run("BreakContinue", testBreakContinue);
	for(i := 0; i < len regcases; i++) {
		regtest = regcases[i];
		run(regtest.name, testReg);
	}

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
