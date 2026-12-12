implement JsEngineTest;

#
# The JavaScript engine through its host interface (module/js.m):
# scripts and their values, errors, modules, the host's functions and
# calls back into the realm, realms kept apart.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "testing.m";
	testing: Testing;
	T: import testing;
include "jslex.m";
	jslex: Jslex;
include "jsparse.m";
	jsparse: Jsparse;
include "web/dom.m";
include "js.m";

JsEngineTest: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/js_engine_test.b";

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

realm(t: ref T): Js
{
	js := load Js Js->PATH;
	if(js == nil)
		t.fatal(sys->sprint("cannot load %s: %r", Js->PATH));
	if((err := js->init()) != nil)
		t.fatal(err);
	return js;
}

ev(js: Js, src: string): string
{
	(r, e) := js->evalscript(src, "test");
	if(e != nil)
		return "error: " + e;
	return r;
}

testValues(t: ref T)
{
	js := realm(t);
	t.assertseq(ev(js, "1 + 2"), "3", "arithmetic");
	t.assertseq(ev(js, "'a' + 'b'"), "ab", "strings");
	t.assertseq(ev(js, "[1, 2, 3].map(x => x * 2).join()"), "2,4,6", "arrays and arrows");
	t.assertseq(ev(js, "class A { #x = 1; get x() { return this.#x; } }; new A().x"), "1", "classes");
	t.assertseq(ev(js, "JSON.stringify({a: [1, {b: null}]})"), "{\"a\":[1,{\"b\":null}]}", "JSON");
	t.assertseq(ev(js, "/(\\d+)-(\\d+)/.exec('10-20')[2]"), "20", "regular expressions");
	t.assertseq(ev(js, "let n = 0; for (const k of new Map([[1, 2], [3, 4]]).keys()) n += k; n"), "4", "iteration");
	t.assertseq(ev(js, "typeof (10n ** 20n)"), "bigint", "BigInt");
	js->shutdown();
}

# A sort of a long array with few elements: [3, 1, 2] given a length of
# 2^32-1 was asked after each of four billion indices, before and after
# sorting, and ran until the browser's watchdog ended the page's scripts
# (charon-fuzz 864609).  The indices there are found from its keys and
# its prototypes', and what the specification says comes out.
testSparseSort(t: ref T)
{
	js := realm(t);
	t0 := sys->millisec();
	t.assertseq(ev(js, "{ let a = [3, 1, 2]; a.length = 2**32-1; a.sort(); [a[0], a[1], a[2], a.length, 3 in a].join() }"),
		"1,2,3,4294967295,false", "a long array of three sorted");
	t.assertseq(ev(js, "{ let a = []; a[4294967290] = 'z'; a[5] = 'b'; a[0] = 'c'; a.sort(); [a[0], a[1], a[2], 5 in a, 4294967290 in a, a.length].join() }"),
		"b,c,z,false,false,4294967291", "holes and an index past an int's keys");
	t.assertseq(ev(js, "{ let o = {length: 2**32-1, 0: 'b', 9: 'a'}; Object.setPrototypeOf(o, {3: 'c'}); Array.prototype.sort.call(o); [o[0], o[1], o[2], o.hasOwnProperty(3), o[3], 9 in o].join() }"),
		"a,b,c,false,c,false", "an array-like with an index on its prototype");
	t.assertseq(ev(js, "{ let a = [5, , 1, undefined, 3]; a.length = 70000; a.sort((x, y) => y - x); [a.slice(0, 6).join('|'), 3 in a, 4 in a].join() }"),
		"5|3|1|||,true,false", "a comparator, undefined last, holes after");
	ms := sys->millisec() - t0;
	t.assert(ms < 3000, sys->sprint("took %d ms", ms));
	js->shutdown();
}

# A splice of a long array with few elements: [1, 2, 3, 4, 5] given a
# length of 2^32-1 and spliced from 0 copied, then moved, each of four
# billion indices, until the browser's watchdog ended the page's scripts,
# and the page's next load ran it again (charon-fuzz 974252).  The steps
# taken are those where an index read or written is there, in the
# specification's order (a random comparison with V8, at lengths it
# finishes, agreed on 3300 splices).
testSparseSplice(t: ref T)
{
	js := realm(t);
	t0 := sys->millisec();
	t.assertseq(ev(js, "{ let a = [1, 2, 3, 4, 5]; a.length = 2**32-1; let r = a.splice(NaN, Infinity); [r.length, Object.keys(r).join('|'), r[4], a.length].join() }"),
		"4294967295,0|1|2|3|4,5,0", "all of a long array of five taken");
	t.assertseq(ev(js, "{ let a = ['a', 'b', 'c']; a.length = 2**32-1; a[4294967290] = 'z'; let r = a.splice(1, 1); [r.join(), a[0], a[1], a[2], a[4294967289], 4294967290 in a, a.length].join() }"),
		"b,a,c,,z,false,4294967294", "one taken from a long array, its last index moved down");
	t.assertseq(ev(js, "{ let a = ['a', 'b', 'c']; a.length = 2**32-3; a[4294967290] = 'z'; let r = a.splice(1, 0, 'x', 'y'); [r.length, a.slice(0, 5).join('|'), a[4294967292], 4294967290 in a, a.length].join() }"),
		"0,a|x|y|b|c,z,false,4294967295", "two put into a long array, its last index moved up");
	t.assertseq(ev(js, "{ let o = {length: 2**32-1, 0: 'b', 9: 'a', 70000: 'e'}; Object.setPrototypeOf(o, {3: 'c'}); let r = Array.prototype.splice.call(o, 2, 5); [r.length, Object.keys(r).join('|'), Object.keys(o).join('|'), o.length].join() }"),
		"5,1,0|4|69995|length,4294967290", "an array-like with an index on its prototype");
	t.assertseq(ev(js, "{ var a = ['x'.repeat(5), () => 1, {}, 4, '<b>']; a.length = 2**32-1; a.sort((x, y) => 1); a.splice(new Date(NaN), Infinity).length }"),
		"4294967295", "the fuzzed page's splice");
	t.assertseq(ev(js, "{ let o = {length: 2**53-1, 9007199254740989: 'a', 9007199254740990: 'b', 5: 'c'}; let r = Array.prototype.splice.call(o, 9007199254740989, 2**53); [r.length, r.join(), Object.keys(o).join('|'), o.length].join() }"),
		"2,a,b,5|length,9007199254740989", "an array-like's indices past 2^32, which are plain keys");
	ms := sys->millisec() - t0;
	t.assert(ms < 3000, sys->sprint("took %d ms", ms));
	js->shutdown();
}

testControl(t: ref T)
{
	js := realm(t);
	t.assertseq(ev(js, "let i = 0; for (;;) { i++; switch (i) { case 1: continue; case 2: break; } if (i == 2) break; } i"), "2", "continue in a switch goes to the loop");
	t.assertseq(ev(js, "let j = 0; for (;;) try { j++; switch (j) { case 1: continue; default: break; } break; } catch (e) {} j"), "2", "and from inside a try");
	t.assertseq(ev(js, "let k = 0; out: for (;;) { switch (k++) { case 0: continue out; case 1: break out; } } k"), "2", "labelled");
	t.assertseq(ev(js, "let s = ''; for (const c of 'abc') { switch (c) { case 'b': continue; } s += c; } s"), "ac", "in a for-of");
	t.assertseq(ev(js, "(function e(t) { for (let e of [1, 2]) {} return typeof e; })(0)"), "function", "a function expression's own name");
	t.assertseq(ev(js, "(function e() { e = 1; return typeof e; })()"), "function", "assigned in sloppy code");
	js->shutdown();
}

# Math.pow and ** with an integer exponent are the nearest real (fdlibm's
# pow is a unit in the last place off for some: 10**-5 was
# 0.000009999999999999999), and decimals at the ends of the range are
# read as the nearest real (those below 1e-300 were rounded twice).
testPow(t: ref T)
{
	js := realm(t);
	t.assertseq(ev(js, "{ let bad = []; for (let e = -308; e <= 308; e++) if (Math.pow(10, e) !== Number('1e' + e) || 10 ** e !== Math.pow(10, e)) bad.push(e); bad.join() }"),
		"", "every power of ten is the decimal's value");
	t.assertseq(ev(js, "{ [Math.pow(10, -5), 10 ** -17, 10 ** -20, 10 ** 23, 2 ** -1074, 2 ** 1023, 2 ** 1024, 2 ** -1075, 123456789 ** 2, (-10) ** -3, (-2) ** 63, 0.1 ** 3, 1.1 ** -7, 3 ** -3, 7 ** 0, (-0) ** 3, (-0) ** -3, 0 ** -2, Infinity ** -1, (-Infinity) ** 3, NaN ** 2, 1 ** Infinity, 4 ** 0.5, 2 ** 0.5 === Math.SQRT2, (-0) ** 0.5, 5e-324 ** 2, 1e200 ** 2, (-1e200) ** 3].join(' ') }"),
		"0.00001 1e-17 1e-20 1e+23 5e-324 8.98846567431158e+307 Infinity 0 15241578750190520 -0.001 -9223372036854776000 0.0010000000000000002 0.5131581182307065 0.037037037037037035 1 0 -Infinity Infinity 0 -Infinity NaN NaN 2 true 0 0 Infinity -Infinity", "integer powers, the ends of the range and the special values");
	t.assertseq(ev(js, "{ [1e-305, 1e-304, 1e-303, 1e-302, 2.2250738585072011e-308, 4.9e-324, 2e-320, Number('1e-304'), Number('9.9999999999999997e-305'), Number('1.7976931348623157e308'), Number('1.7976931348623159e308'), Number('2.4703282292062328e-324'), 1e-304 === Number('1e-304'), JSON.parse('1e-303')].join(' ') }"),
		"1e-305 1e-304 1e-303 1e-302 2.225073858507201e-308 5e-324 2e-320 1e-304 1e-304 1.7976931348623157e+308 Infinity 5e-324 true 1e-303", "decimals at the ends of the range, as literals and as strings");
}

# every function compiled when first called, as a large script's are
testLazy(t: ref T)
{
	js := realm(t);
	js->lazy(0);
	t.assertseq(ev(js, "(function () { function m(f) { return function () { return f.apply(this, arguments); }; } function bz() { return 1; } function bj() { return m(function () { return (function () { return (function () { return bz(arguments); })(); })(); }).apply(null, arguments); } return bj(); })()"), "1", "a function's own arguments, inside one whose arguments are used");
	t.assertseq(ev(js, "function g() { var arguments = 5; return (() => (() => arguments)())(); } g(1)"), "5", "a variable named arguments, through arrows");
	t.assertseq(ev(js, "function h() { return (function () { return (() => arguments[0])(); })(9) + arguments[0]; } h(1)"), "10", "an arrow's arguments are its function's");
	t.assertseq(ev(js, "class A { constructor() {} }; const B = class { static name = 'own' }; A.name + B.name"), "Aown", "class names");
	t.assertseq(ev(js, "function rq(e, t, i = (x) => x * 2, j = function () { return t; }) { return i(e) + j(); } let k = 5; function cap(a = () => k) { k++; return a(); } rq(3, 4) + ',' + cap()"),
		"10,6", "functions in a lazy function's default values");
	t.assertseq(ev(js, "function P(x) { this.x = x; this.y = x + 1; } const a = new P(1); " +
		"Object.defineProperty(P.prototype, 'y', {set(v) { this._y = v * 10; }, get() { return this._y; }, configurable: true}); " +
		"const b = new P(2); Object.freeze(P.prototype); const c = new P(3); " +
		"const p2 = {}; Object.defineProperty(p2, 'x', {value: 9, writable: false}); function Q() { this.x = 5; } Q.prototype = p2; const q = new Q(); " +
		"[a.y, b.y, c.y, Object.keys(a), Object.keys(b), q.x, Object.keys(q).length].join(';')"), "2;30;40;x,y;x,_y;9;0",
		"adding properties, cached, follows changes to the prototypes");
	t.assertseq(ev(js, "(() => { function A() {} A.prototype.m = function () { return 'A'; }; function B() {} B.prototype = Object.create(A.prototype); " +
		"const b = new B(); const out = []; for (let i = 0; i < 12; i++) { if (i == 3) B.prototype.m = function () { return 'B'; }; " +
		"if (i == 5) delete B.prototype.m; if (i == 7) Object.setPrototypeOf(b, {m() { return 'C'; }}); " +
		"if (i == 9) Object.defineProperty(Object.getPrototypeOf(b), 'm', {get() { return () => 'G'; }}); if (i == 11) b.m = () => 'own'; out.push(b.m()); } return out.join(''); })()"),
		"AAABBAACCGGG", "a property found on a prototype, cached, follows changes to the chain");
	js->shutdown();
}

# loops compiled to Dis from their first iteration, against what the
# interpreter makes of them
testJit(t: ref T)
{
	src := array[] of {
		"let s = 0; for (let i = 0; i < 100; i++) s = s + i * 2; s",
		"let t = 0; for (let k = 0; k < 4; k++) { let x = -k; if (!(x < 0)) t = t + 1; else t = t - x; } t",
		"let a = 1.5; for (let i = 0; i < 200; i++) a = a / 1.001 - 0.0001; a.toFixed(9)",
		"let c = 0; for (let i = 0; i < 10; i++) { c = c + (NaN < i) + (i <= NaN) + (i >= 5); } c",
		"let s = ''; for (let i = 0; i < 5; i++) s = s + i; s",
		"let o = 0; for (let i = 0; i < 6; i = i + 1.5) o = o - i; o",
		"let n = 0, u; for (let i = 0; i < 3; i++) { u = i > 1 ? undefined : i; n = n + (u === undefined); } n",
		"const p = {x: 1, y: 2}; let s = 0; for (let i = 0; i < 50; i++) { p.x = p.x + p.y; s = s + p.x; } s",
		"const a = [{v: 1}, {w: 2, v: 3}]; let s = 0; for (let i = 0; i < 40; i++) { const o = a[i & 1]; s = s + o.v; } s",
		"const q = {g: 1}; let s = 0; for (let i = 0; i < 30; i++) { if (i == 10) delete q.g; if (i == 20) q.g = 5; s = s + (q.g || 0); } s",
		"let s = 0; for (let i = 0; i < 30; i++) { const o = i < 15 ? {k: i} : {get k() { return 2; }}; s = s + o.k; } s",
		"const xs = [0, 1, -1, 7, -7, 3.5, 2147483647, -2147483648, 2147483648, 4294967295, NaN, Infinity, -0, 1e20, 0.5]; const out = []; " +
			"for (let i = 0; i < xs.length; i++) for (let j = 0; j < xs.length; j++) { const a = xs[i], b = xs[j]; " +
			"out.push(a % b, a & b, a | b, a ^ b, a >> b, a === b, a !== b, Object.is(a % b, -0), a < b, a >= b, a * b, a - b); } out.join()",
		"const a = []; for (let i = 0; i < 20; i++) a.push(i); a[25] = 1; let s = 0; for (let k = 0; k < 3; k++) for (let i = -1; i < 30; i++) { if (i < 20) a[i] = (a[i] | 0) + 1; s = s + (a[i] === undefined ? 1000 : a[i]); } s",
		"let c = 0; const f = () => { for (let i = 0; i < 50; i++) c = c + 1; }; f(); f(); c",
		"const args = (function () { return arguments; })(1, 2, 3); let s = 0; for (let i = 0; i < 9; i++) s = s + args[i % 3]; s",
		"const o = {a: 1}; const arr = ['x', 'y', o, o, 'x']; let n = 0; for (let i = 0; i < 5; i++) for (let j = 0; j < 5; j++) n = n + (arr[i] === arr[j]); n",
	};
	for(i := 0; i < len src; i++) {
		js := realm(t);
		js->jit(-1);
		want := ev(js, src[i]);
		js->shutdown();
		js = realm(t);
		js->jit(0);
		t.assertseq(ev(js, src[i]), want, "compiled as interpreted: " + src[i]);
		js->shutdown();
	}
}

# calls compiled with the function in line (compiled after two
# iterations, so the interpreter has seen what each call calls): two
# methods on one object's caches, a callee leaving midway (an operand of
# another type) and going on in a frame of its own, sloppy this given a
# primitive, too few arguments, a return in the middle, closures, and
# the function called changed in the loop
testJitInline(t: ref T)
{
	src := array[] of {
		"const o = {a: 1, b: 10, ga() { return this.a; }, gb() { return this.b; }}; let s = 0; for (let i = 0; i < 40; i++) s = s + o.ga() * 3 + o.gb(); s",
		"function add(x, y) { return x + y; } let s = 0; for (let i = 0; i < 40; i++) s = add(s, i == 30 ? 'z' : i); s",
		"function th() { return this === undefined ? 'u' : typeof this; } let r = ''; for (let i = 0; i < 6; i++) r = r + th() + th.call(i) + th.call({}); r",
		"'use strict'; function th() { return this === undefined ? 'u' : typeof this; } let r = ''; for (let i = 0; i < 6; i++) r = r + th() + th.call(i); r",
		"function m(x, y) { return y === undefined ? x : x - y; } let s = 0; for (let i = 0; i < 30; i++) s = s + m(i) + m(i, 1); s",
		"function ab(x) { if (x < 0) return -x; return x * 2; } let s = 0; for (let i = -20; i < 20; i++) s = s + ab(i); s",
		"let c = 0; const inc = (d) => { c = c + d; return c; }; let s = 0; for (let i = 0; i < 30; i++) s = s + inc(i & 3); s + c",
		"let f = function (x) { return x + 1; }; let s = 0; for (let i = 0; i < 40; i++) { if (i == 20) f = function (x) { return x * 2; }; s = s + f(i); } s",
		"function g(o) { return o.k; } const a = [{k: 1}, {j: 0, k: 2}, {k: 's'}]; let s = ''; for (let i = 0; i < 30; i++) s = s + g(a[i % 3]); s",
		"function setx(o, v) { o.x = v; return v; } const p = {x: 0}; let s = 0; for (let i = 0; i < 30; i++) s = s + setx(p, i) + p.x; s",
	};
	for(i := 0; i < len src; i++) {
		js := realm(t);
		js->jit(-1);
		want := ev(js, src[i]);
		js->shutdown();
		js = realm(t);
		js->jit(2);
		t.assertseq(ev(js, src[i]), want, "inlined as interpreted: " + src[i]);
		js->shutdown();
	}
}

# the verifier refuses a module made wrong (a test spoils each one so), and
# the code runs as interpreted
testJitVerify(t: ref T)
{
	src := "let s = 0; const o = {x: 1}; for (let i = 0; i < 50; i++) { s = s + i * 2; o.x = o.x + 1; } s + o.x";
	js := realm(t);
	js->jit(0);
	want := ev(js, src);
	(nc, nr) := js->jitstats();
	t.assert(nc > 0 && nr == 0, sys->sprint("compiled and passed: %d, %d", nc, nr));
	js->shutdown();
	# a generator's parameters run with its operations patched (runto):
	# it is not compiled then
	js = realm(t);
	js->jit(0);
	t.assertseq(ev(js, "function* g([...[, a]]) { let s = 0; for (let i = 0; i < 9; i++) s = s + i; yield s + a; } g([1, 2, 3]).next().value"), "38", "a generator's patterned parameters");
	(nc, nr) = js->jitstats();
	t.assert(nr == 0, sys->sprint("none refused: %d", nr));
	js->shutdown();
	for(l := "reg" :: "op" :: "jump" :: "deref" :: nil; l != nil; l = tl l) {
		fd := sys->create("/env/jsjitcorrupt", Sys->OWRITE, 8r644);
		sys->fprint(fd, "%s", hd l);
		fd = nil;
		js = realm(t);
		js->jit(0);
		t.assertseq(ev(js, src), want, hd l + ": the same, interpreted");
		(nc, nr) = js->jitstats();
		t.assert(nr > 0 && nc == 0, sys->sprint("%s: refused (%d compiled, %d refused)", hd l, nc, nr));
		js->shutdown();
	}
	sys->remove("/env/jsjitcorrupt");
}

testErrors(t: ref T)
{
	js := realm(t);
	t.assertseq(ev(js, "null.x"), "error: TypeError: cannot read properties of null (reading 'x')", "a TypeError");
	t.assertseq(ev(js, "throw new RangeError('r')"), "error: RangeError: r", "thrown");
	(nil, e) := js->evalscript("1 +", "bad.js");
	t.assert(e != nil && len e > 11 && e[0:11] == "SyntaxError", "a syntax error: " + e);
	t.assertseq(ev(js, "'still alive'"), "still alive", "the realm survives");
	js->shutdown();
}

testJobs(t: ref T)
{
	js := realm(t);
	t.assertseq(ev(js, "var log = []; Promise.resolve(1).then(v => log.push(v)); (async () => { await null; log.push(2); })(); log.length"), "0", "jobs wait");
	t.assertseq(ev(js, "log.join()"), "1,2", "jobs ran after the script");
	js->shutdown();
}

calls: list of string;

hostecho(a: array of string): string
{
	s := "";
	for(i := 0; i < len a; i++) {
		if(i > 0)
			s += "|";
		s += a[i];
	}
	calls = s :: calls;
	return "<" + s + ">";
}

testHostFunctions(t: ref T)
{
	js := realm(t);
	js->deffn("echo", hostecho);
	js->deffn("Host.sub.echo", hostecho);
	t.assertseq(ev(js, "echo('a', 2, true)"), "<a|2|true>", "a host function");
	t.assertseq(ev(js, "Host.sub.echo('x')"), "<x>", "one on an object made for it");
	t.assertseq(ev(js, "[...echo('\\u{1F600}')].map(c => c.codePointAt(0).toString(16)).join()"), "3c,1f600,3e", "characters past the BMP both ways");
	t.asserteq(len calls, 3, "calls made");
	ev(js, "var Win = {onexec(cmd, arg) { return cmd === 'Go' ? 'took ' + arg : false; }}");
	(r, e) := js->callfn("Win.onexec", array[] of {"Go", "there"});
	t.assertseq(r, "took there", "a call into the realm");
	t.assertnil(e, "no error");
	(r, e) = js->callfn("Win.onexec", array[] of {"Stop", ""});
	t.assertseq(r, "false", "its value");
	(r, e) = js->callfn("Win.nothing", nil);
	t.assert(r == nil && e == nil, "no function there");
	ev(js, "Win.bad = () => { throw new Error('no') }");
	(r, e) = js->callfn("Win.bad", nil);
	t.assertseq(e, "Error: no", "its exception");
	js->shutdown();
}

testRealmsApart(t: ref T)
{
	a := realm(t);
	b := realm(t);
	ev(a, "globalThis.x = 'a'; Array.prototype.mine = 1");
	t.assertseq(ev(b, "typeof x"), "undefined", "globals are a realm's own");
	t.assertseq(ev(b, "[].mine"), "undefined", "and so are the intrinsics");
	t.assertseq(ev(a, "x"), "a", "the other keeps its own");
	a->shutdown();
	b->shutdown();
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	jslex = load Jslex Jslex->PATH;
	jsparse = load Jsparse Jsparse->PATH;
	if(testing == nil || jslex == nil || jsparse == nil) {
		sys->fprint(sys->fildes(2), "js_engine_test: cannot load modules: %r\n");
		raise "fail:load";
	}
	testing->init();
	jslex->init();
	jsparse->init();
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);
	run("Values", testValues);
	run("Control", testControl);
	run("SparseSort", testSparseSort);
	run("SparseSplice", testSparseSplice);
	run("Pow", testPow);
	run("Lazy", testLazy);
	run("Jit", testJit);
	run("JitInline", testJitInline);
	run("JitVerify", testJitVerify);
	run("Errors", testErrors);
	run("Jobs", testJobs);
	run("HostFunctions", testHostFunctions);
	run("RealmsApart", testRealmsApart);
	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
