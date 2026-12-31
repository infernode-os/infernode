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
# (page-fuzz 864609).  The indices there are found from its keys and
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
# and the page's next load ran it again (page-fuzz 974252).  The steps
# taken are those where an index read or written is there, in the
# specification's order (a random comparison with V8, at lengths it
# finishes, agreed on 3300 splices).
# what tools/js-fuzz found, each against Node's answer: the first few
# ended the engine ("array bounds error", "mpdiv: divide by zero", no
# memory left) rather than giving one
testFuzzed(t: ref T)
{
	js := realm(t);
	t0 := sys->millisec();
	try := "(f => { try { return String(f()) } catch(e) { return e.name } })";
	cases := array[] of {
		("() => decodeURI('%E4%A')", "URIError", "an escape cut short"),
		("() => decodeURIComponent('%F0%9F%98%8')", "URIError", "one cut short further on"),
		("() => decodeURIComponent('%F0%9F%98%80') == '\\u{1f600}'", "true", "a whole one"),
		("() => new Uint8Array(4).indexOf(0, 2147483648)", "-1", "a typed array looked in from past an int"),
		("() => new Uint8Array(4).includes(0, 2147483648)", "false", "and asked"),
		("() => BigInt.asUintN(8.64e15, 5n)", "5", "more bits than there are"),
		("() => BigInt.asIntN(8.64e15, -7n)", "-7", "the same, signed"),
		("() => BigInt.asUintN(8.64e15, -1n)", "RangeError", "a number nothing holds"),
		("() => [BigInt.asUintN(64, -1n), BigInt.asIntN(8, 255n), BigInt.asIntN(8, 128n), BigInt.asIntN(8, -129n)]", "18446744073709551615,-1,-128,127", "bits that count"),
		("() => /(?:){99999999999}/.exec('ab').index", "0", "nothing, a great many times"),
		("() => /(a|){5000}b/.exec('aab')[0]", "aab", "something or nothing, many times"),
		("() => { var n = 0; function f() { n++ } try { f() = (n = 5) } catch(e) { return e.name + n } }", "ReferenceError1", "a call assigned to"),
		("() => { function f() {} for(f() of [1]); }", "ReferenceError", "and in a for"),
		("() => (function(a = function*() { yield 1 }) { return a().next().value })()", "1", "yield in a function in a parameter"),
		("() => Function('async function g(a = async () => { await 1 }) {}') && 1", "1", "await in one"),
		("() => (class A { constructor() { } m() { } }).toString()", "class A { constructor() { } m() { } }", "a class's text"),
		("() => Object.getOwnPropertyNames(new String(''))", "length", "an empty String's keys"),
		("() => [...'\\ud83d\\ude00'.matchAll()].map(m => m.index)", "0,1,2", "matchAll by units with no u"),
		("() => 1/(-0 >>> 0) + 1/[...new Set([-0])][0] + 1/new Date(-864e5).getUTCHours()", "Infinity", "no -0"),
		("() => JSON.stringify([1], null, -2147483649)", "[1]", "an indent below an int's range"),
		("() => { var v = new DataView(new ArrayBuffer(8)); v.setFloat64(0, NaN); return v.getInt32(0) }", "2146959360", "a NaN's bytes"),
		("() => [2 ** -24, 5e-324, 0.1, 1/3, 2 ** -44]", "5.960464477539063e-8,5e-324,0.1,0.3333333333333333,5.684341886080802e-14", "the fewest digits that are the number"),
		("() => new Date(0).setUTCMonth(1, 2, Symbol())", "2764800000", "arguments past the last"),
	};
	for(i := 0; i < len cases; i++) {
		(src, want, what) := cases[i];
		t.assertseq(ev(js, try + "(" + src + ")"), want, what);
	}
	ms := sys->millisec() - t0;
	t.assert(ms < 5000, sys->sprint("took %d ms", ms));
	js->shutdown();
}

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

# objects of many properties: a shape's keys are found through an index
# made as they pass a few, added to, shared by the objects that branch
# from one, and made again when a key goes; against a list kept apart
testManyKeys(t: ref T)
{
	js := realm(t);
	mk := "var K = (o, l) => { for (const k of l) if (o[k] !== 'v' + k || !(k in o)) return 'lost ' + k; for (let i = 0; i < 900; i += 7) if (!l.includes('p' + i) && ('p' + i) in o) return 'there: p' + i; return Object.keys(o).join() === l.join() ? 'ok' : 'order'; };";
	t.assertseq(ev(js, mk + "{ let o = {}, l = [], r = 'ok'; for (let i = 0; i < 700 && r === 'ok'; i++) { let k = 'p' + i; o[k] = 'v' + k; l.push(k); if (i < 80 || i % 50 === 0) r = K(o, l); } r }"),
		"ok", "seven hundred added one at a time");
	t.assertseq(ev(js, "{ let r = 'ok', B = () => { let o = {}; for (let i = 0; i < 40; i++) o['p' + i] = 'vp' + i; return o; }; for (let n = 0; n < 40 && r === 'ok'; n++) { let a = B(), b = B(), la = Object.keys(a), lb = Object.keys(b); for (let j = 0; j < 30; j++) { a['a' + n + j] = 'va' + n + j; la.push('a' + n + j); b['b' + n + j] = 'vb' + n + j; lb.push('b' + n + j); } r = K(a, la); if (r === 'ok') r = K(b, lb); if (r === 'ok' && ('b' + n + '0') in a) r = 'of the other branch'; } r }"),
		"ok", "two objects branching from one shape, forty times");
	t.assertseq(ev(js, "{ let o = {}, l = [], r = 'ok', s = 7; for (let i = 0; i < 3000 && r === 'ok'; i++) { s = (s * 1103515245 + 12345) % 2147483648; let k = 'p' + s % 120; if (s % 3 === 0 && l.includes(k)) { delete o[k]; l.splice(l.indexOf(k), 1); } else if (!l.includes(k)) { o[k] = 'v' + k; l.push(k); } if (i % 40 === 0) r = K(o, l); } r }"),
		"ok", "added and deleted at random");
	t.assertseq(ev(js, "{ let o = {}, y = []; for (let i = 0; i < 100; i++) { y.push(Symbol(i)); o[y[i]] = i; } y.every((k, i) => o[k] === i) && !(Symbol(5) in o) && Object.getOwnPropertySymbols(o).length }"),
		"100", "symbols");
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
	t.assertseq(ev(js, "{ let bad = []; for (let e = -308; e <= 308; e++) if (Math.pow(10, e) !== Number('1e' + e) || 10 ** e !== Math.pow(10, e)) bad.push(e); bad.length + ' ' + bad.slice(0, 8).join() }"),
		"69 -307,-306,-303,-278,-268,-246,-222,-207", "powers of ten as V8 gives them: 69 not the decimal's value");
	t.assertseq(ev(js, "{ [Math.pow(10, -5), 10 ** -17, 10 ** -20, 10 ** 23, 2 ** -1074, 2 ** 1023, 2 ** 1024, 2 ** -1075, 123456789 ** 2, (-10) ** -3, (-2) ** 63, 0.1 ** 3, 1.1 ** -7, 3 ** -3, 7 ** 0, (-0) ** 3, (-0) ** -3, 0 ** -2, Infinity ** -1, (-Infinity) ** 3, NaN ** 2, 1 ** Infinity, 4 ** 0.5, 2 ** 0.5 === Math.SQRT2, (-0) ** 0.5, 5e-324 ** 2, 1e200 ** 2, (-1e200) ** 3].join(' ') }"),
		"0.000009999999999999999 9.999999999999999e-18 1.0000000000000001e-20 1e+23 5e-324 8.98846567431158e+307 Infinity 0 15241578750190520 -0.001 -9223372036854776000 0.0010000000000000002 0.5131581182307065 0.037037037037037035 1 0 -Infinity Infinity 0 -Infinity NaN NaN 2 true 0 0 Infinity -Infinity", "integer powers, the ends of the range and the special values");
	t.assertseq(ev(js, "{ [1.1 ** 10, 3 ** 127, Math.log2(3), Math.log2(1024), Math.log2(0.1), Math.cbrt(27), Math.cbrt(-0.001), Math.cbrt(2), Math.pow(1, Infinity), Math.pow(-1, -Infinity), Math.cbrt(-0) === 0 && 1 / Math.cbrt(-0)].join(' ') }"),
		"2.5937424601000023 3.9300615259128614e+60 1.584962500721156 10 -3.321928094887362 3 -0.1 1.2599210498948732 NaN NaN -Infinity", "pow, log2 and cbrt bit for bit as V8 (its ieee754.cc)");
	t.assertseq(ev(js, "{ [1e-305, 1e-304, 1e-303, 1e-302, 2.2250738585072011e-308, 4.9e-324, 2e-320, Number('1e-304'), Number('9.9999999999999997e-305'), Number('1.7976931348623157e308'), Number('1.7976931348623159e308'), Number('2.4703282292062328e-324'), 1e-304 === Number('1e-304'), JSON.parse('1e-303')].join(' ') }"),
		"1e-305 1e-304 1e-303 1e-302 2.225073858507201e-308 5e-324 2e-320 1e-304 1e-304 1.7976931348623157e+308 Infinity 5e-324 true 1e-303", "decimals at the ends of the range, as literals and as strings");
}

# the paths that answer without a descriptor, a list or an argument array
# (own keys, for-in, JSON.stringify, a number's string, assignment to an
# object that is not plain, an array built by map, arguments[i], a
# native's callback) against QuickJS's answers
testFastPaths(t: ref T)
{
	js := realm(t);
	t.assertseq(ev(js, "{ function P(a, b) { this.a = a; this.b = b; } function rd(o) { return o.a; } const p1 = new P(1, 2), p2 = new P(3, 4); let s = ''; for (let i = 0; i < 3; i++) s += rd(p1) + rd(p2); delete p2.a; s += rd(p2); p2.a = 7; s += rd(p2); Object.defineProperty(p1, 'a', {get() { return 'g'; }}); s += rd(p1); const p3 = new P(8, 9); s += rd(p3); Object.defineProperty(p3, 'a', {value: 'v', writable: false}); s += rd(p3); function wr(o, v) { o.a = v; } wr(p3, 1); s += p3.a; const p4 = new P(0, 0); wr(p4, 5); s += p4.a; s }"),
		"444undefined7g8vv5", "a cached property read and write follows a delete, an accessor and a read-only property");
	t.assertseq(ev(js, "{ const o = {b: 1, 2: 0, a: 2, [Symbol.iterator]: 0, 1: 0, c: 3}; o[10] = 0; o.z = 0; const a = [5, , 7]; a.x = 1; const s = new String('ab'); s.q = 1; [Reflect.ownKeys(o).map(String).join(), Object.keys(a).join(), Reflect.ownKeys(a).join(), Reflect.ownKeys(s).join(), Object.getOwnPropertyNames(function f(a, b) {}).sort().join()].join(';') }"),
		"1,2,10,b,a,c,z,Symbol(Symbol.iterator);0,2,x;0,2,length,x;0,1,length,q;length,name,prototype", "own keys in order: indices, strings, symbols");
	t.assertseq(ev(js, "{ const base = {a: 1, b: 2, c: 3}; const mid = Object.create(base, {b: {value: 0, enumerable: false}, d: {value: 4, enumerable: true}}); const top = Object.create(mid); top.c = 9; top.e = 5; Object.defineProperty(top, 'h', {value: 0}); let s = ''; for (const k in top) s += k; for (const k in [7, 8]) s += k; for (const k in 'xy') s += k; for (const k in null) s += k; function f() { for (const k in arguments) s += k; } f(1, 2); s }"),
		"ceda010101", "for-in: enumerable keys, those up the prototypes hidden by any property below");
	t.assertseq(ev(js, "{ [JSON.stringify({a: [1, {b: null, u: undefined, f() {}}], 's': 'q\"\\\\\\n', n: 0.1, e: 1e21, z: -0}), JSON.stringify([]), JSON.stringify({}), JSON.stringify([[], {}], null, 1), JSON.stringify({a: [1, 2], b: {c: 3}}, null, '--'), JSON.stringify({a: 1, b: 2, c: {a: 3, b: 4}}, ['a', 'c']), JSON.stringify(Object.create({i: 1}, {o: {value: 2, enumerable: true}, h: {value: 3}}))].join('|') }"),
		"{\"a\":[1,{\"b\":null}],\"s\":\"q\\\"\\\\\\n\",\"n\":0.1,\"e\":1e+21,\"z\":0}|[]|{}|[\n [],\n {}\n]|{\n--\"a\": [\n----1,\n----2\n--],\n--\"b\": {\n----\"c\": 3\n--}\n}|{\"a\":1,\"c\":{\"a\":3}}|{\"o\":2}", "JSON.stringify, with and without a gap");
	t.assertseq(ev(js, "{ [0.1, 0.1 + 0.2, 1 / 3, 123.456, 1e21, 1e-7, 5e-324, 2.2250738585072014e-308, 1.7976931348623157e308, 4.35, 100.25, 0.000001, 1.0000000000000002, 9007199254740993, 123456789012345680000, 2.5e-5, 0.1234567890123456, -1.5e-10, 1.2345678901234567].join(' ') }"),
		"0.1 0.30000000000000004 0.3333333333333333 123.456 1e+21 1e-7 5e-324 2.2250738585072014e-308 1.7976931348623157e+308 4.35 100.25 0.000001 1.0000000000000002 9007199254740992 123456789012345680000 0.000025 0.1234567890123456 -1.5e-10 1.2345678901234567", "a number's shortest string");
	t.assertseq(ev(js, "{ const r = /a/g; r.lastIndex = 5; const f = function () {}; f.p = 1; f.p = 2; const d = new Date(0); d.k = 1; d.k = 3; const fr = Object.freeze(/b/g); let e = ''; try { (function () { 'use strict'; fr.lastIndex = 1; })(); } catch (x) { e = x.name; } Object.defineProperty(f, 'ro', {value: 1}); f.ro = 2; const m = new Map(); m.x = 1; m.x = 4; [r.lastIndex, f.p, d.k, e, f.ro, m.x, 'abcabc'.replace(/b/g, 'X'), /c/y.test('c')].join() }"),
		"5,2,3,TypeError,1,4,aXcaXc,true", "assignment to an own property of a regular expression, a function, a date");
	t.assertseq(ev(js, "{ const a = [1, 2, 3].map(x => x * 2); const b = Array.from({length: 3}, (v, i) => i); const fz = Object.freeze([1, 2]); let e = ''; try { fz.push(3); } catch (x) { e = x.name; } const nl = [1]; Object.defineProperty(nl, 'length', {writable: false}); let e2 = ''; try { nl.push(2); } catch (x) { e2 = x.name; } const sp = [1, , 3].map(x => x); const c = [3, 1, 2].filter(x => x > 1).concat([9]); class A extends Array {} const s = new A(1, 2, 3).map(x => x + 1); [a.join(), a.length, b.join(), e, e2, nl.length, 1 in sp, sp.length, c.join(), s instanceof A, s.length, [3, 1, 2].sort((x, y) => x - y).join(), [1, 2, 3].reduce((p, x, i, arr) => p + x * i + arr.length, 0)].join() }"),
		"2,4,6,3,0,1,2,TypeError,TypeError,1,false,3,3,2,9,true,3,1,2,3,17", "an array built an element at a time, and the arrays that refuse one");
	t.assertseq(ev(js, "{ function f(a, b) { arguments[0] = 9; b = 7; const r = [a, arguments[1], arguments.length, arguments[5]]; delete arguments[0]; arguments[0] = 1; r.push(a, arguments[0]); Object.defineProperty(arguments, 1, {get() { return 'g'; }}); r.push(arguments[1], b); return r.join(); } function g(a) { 'use strict'; arguments[0] = 2; return a + ',' + arguments[0]; } f(1, 2, 3) + ';' + g(1) }"),
		"9,7,3,,9,1,g,7;1,2", "arguments read through its map");
	t.assertseq(ev(js, "{ let s = ''; [1, 2].forEach(function (v, i, a) { s += v + i + a.length + (this === undefined ? 'u' : typeof this); }, 5); s += [1, 2, 3].map((v, i) => v * i).join() + [1, 2, 3].find((v, i, a) => v > 1 && a.length == 3) + [4, 5].findIndex(v => v == 5) + [1, 2, 3].some(v => v == 2) + [1, 2, 3].every(v => v > 1); s += 'a-b'.replace(/(\\w)-(\\w)/, (m, x, y, off, str) => y + x + off + str.length); s += [...new Set([1, 2])].length + [...new Map([[1, 2]])].join(); new Map([[1, 2]]).forEach((v, k, m) => { s += v + k + m.size; }); s += [3, 1, 2].sort((a, b) => b - a).join(''); function n() { return arguments.length; } s += [1].map(n)[0]; s }"),
		"3object5object0,2,621truefalseba0321,243213", "native callbacks get their arguments");
	t.assertseq(ev(js, "{ const z = JSON.parse('[-0, 0, -0.0, 1.5, 0.1, 123456789012345, 1234567890123456789, 0.000001, 4.35, -12.5E+3, 5e-324]'); [Object.is(z[0], -0), Object.is(z[1], 0), Object.is(z[2], -0), z.slice(3).join(), Number('00012.50'), Number('5.'), Number('.5'), Number('0.1234567890123456'), parseFloat('2.675x'), Object.is(Number('-0'), -0), 0.1 + 0.2 === Number('0.30000000000000004'), Number('1.') + Number('-.25')].join(' ') }"),
		"true true true 1.5,0.1,123456789012345,1234567890123456800,0.000001,4.35,-12500,5e-324 12.5 5 0.5 0.1234567890123456 2.675 true true 0.75", "numbers read from decimal text, the sign of zero kept");
	t.assertseq(ev(js, "{ function P() { this.a = 1; } P.prototype.z = 1; Object.defineProperty(P.prototype, 'hid', {value: 1}); const p = new P(); p.b = 2; Object.defineProperty(p, 'nh', {value: 1}); p.c = 3; let s = ''; for (const k in p) s += k; Object.prototype.oq = 1; for (const k in {m: 1}) s += k; for (const k in new Proxy({x: 1, y: 2}, {})) s += k; delete Object.prototype.oq; const q = Object.create({a: 1, nh: 2, w: 3}); Object.defineProperty(q, 'nh', {value: 0}); q.a = 0; for (const k in q) s += k; s }"),
		"abczmoqxyoqaw", "for-in over keys kept as they came, a hidden one left out");
	t.assertseq(ev(js, "{ function f(a, b) { const r = [arguments.length, Array.prototype.slice.call(arguments).join('')]; arguments[0] = 'x'; r.push(a); Array.prototype.push.call(arguments, 9); r.push(arguments.length, arguments[3]); return r.join(); } function g(...rest) { rest.push(7); return rest.join('') + arguments.length; } const o = {0: 'c', get 1() { return 'b'; }, set 1(v) { this._1 = v; }, length: 2}; [f(1, 2, 3), g(1, 2), [3, 1, 2].sort().join(''), [, 3, , 1].sort().join(), Array.prototype.sort.call(o)._1 + o[0], [5, 1, 4].toSorted((x, y) => y - x).join(''), JSON.stringify(new Proxy({x: 1, y: 2}, {})), JSON.stringify(Object.defineProperty({a: 1, b: 2, c: 3}, 'b', {enumerable: false})), /(a)(b)?/.exec('ac').length, 'a1b22'.replace(/\\d+/g, m => m.length)].join(';') }"),
		"3,123,x,4,9;1272;123;1,3,,;cb;541;{\"x\":1,\"y\":2};{\"a\":1,\"c\":3};3;a1b2", "the arguments array given to its object, sort's values, JSON's keys");
	js->shutdown();
}

# A lazy function's body is passed over by the lexer, unparsed, until
# the function is called (Jslex's Lex.skim): what the lexer finds of a
# body must be what its parse finds
skimsrc := array[] of {
	"function a(x) { 'use strict'; return x / 2 / this.y + arguments[0]; }",
	"var b = (q) => { if (q) /re}/.test(q) && this.z; return {if(x) { return this }, c: q ? {d: 1} : /}/g, e: `a${ {f: `}${q}`} }b`}; };",
	"class C extends a { static { z = 1 } m() { return super.m() / 2 } #p = 1; get q() { return this.#p } static r = () => this }",
	"function g() { label: { for (const k of /x}/g[Symbol.matchAll]('y')) { new.target; k++ / 2; } } try {} catch { w } finally { v } }",
	"function h() { 'use strict'\n var x = function () { return this } / 2, y = () => arguments;\n return x }",
	"function i() { 'not strict' + 1; return () => { 'use strict'; return this } }",
	"function j(a) { return a ? {b: /}/} : a++ / 2 > 1 ? [/[/}]/, a] : (a) / 2 / a }",
	"function k() { var of = 1, let_ = 2; for (of of [of]) for (var x in {}) ; return {of, in: 1, new: 2, function() { return this }, get default() { return 1 }, async *[of]() { yield /}/ }} }",
	"function l() { x = y => { return 1 }\n/}/.test(z); w = function () {}\n/2/1; return a\n++b }",
	"function m() { switch (a) { case /}/: { break } default: { return b ? {c} : d } } do { e } while (f) /}/.exec(g) }",
	"function n() { return `${a}}${`${b}}`}{` + '}\\'' + \"}\\\"\" + 1.5e+3 + .5 + 0x1f + 1..toString() + 1_0n /* } */ // }\n }",
	"function o() { if (a) /}/.test(b); else if (c) { d } while (e) /}/.test(f); with (g) /}/; return typeof /}/ + void /}/ in h instanceof /}/ }",
	"var p = { q() { return () => this.x + arguments[0] }, r: function () { return () => new.target }, s: () => { return this }, t: async () => { await /}/ } };",
	"function u() { return class { [a]() { return this } static #b = () => this; static c() { return #b in this } d = () => { return super.e } } }",
	"function v() { a?.b?.[c]?.(d) ?? e ?. f; g = h ? i ?. j : k ?.5 : l; return a ? b ? {c} : {d} : {e} }",
	"function w() { return function* () { yield /}/; yield\n/}/g; yield* a / 2 } }",
	"function x() { ({ a = 1, b: { c } = {} } = d); let { e, f: [g] } = h; const [{ i }] = j; return (k, { l }) => ({ m } = n) }",
	"function y() { a = b\n{ c }\nd = e => {}\n{ f }\nreturn\n{ g } }",
	"function z() { return a < b > c >> d >>> e >= f <= g == h === i != j !== k && l || m | o & p ^ q % r ** s, !t, ~u, -v, +w, --x, ++y }",
	"function aa() { return () => function () { return () => arguments.length + this.x } }",
	"async function ab() { for (;;) { /}/ } for (var a = /}/; a; a) ; for (const b of c) { } for await (const d of e) /}/; }",
	"function ac() { return a.if(b) / c.class / d.function / e.this.in.of.new.return / 1 }",
	"function ad() { return /[/]}/.source + /\\/}/.source + /=}/.source + (a /= 2) }",
	"function ae() { return \\u0061bc + d\\u{65}f + été + 中文 }",
	"function af() { 'use strict'\n in a; return 1 }",
	"function ag() { 'a'; 'b'\n 'use strict'; return 1 }",
	"function ah() { return <!-- a }\n 1 }",
	"function ai() { return a\n--> b }\n }",
	"function aj() { return async function () { for await (const a of b) await /}/; }, async (c) => await c, async d => { await d } }",
};

testSkim(t: ref T)
{
	jsparse->setlazy(0);
	jsparse->setskim(2);
	src := "";
	for(i := 0; i < len skimsrc; i++) {
		(nil, err) := jsparse->parse(skimsrc[i], 0, 0);
		if(err != nil)
			t.error(sys->sprint("%s: %s", skimsrc[i], err));
		src += skimsrc[i] + "\n";
	}
	(nok, nref, nbad, nil) := jsparse->skimstats();
	t.asserteq(nbad, 0, "bodies the lexer passed over differently from their parse");
	t.asserteq(nref, 0, "bodies the lexer would not pass over");
	t.assert(nok >= len skimsrc, sys->sprint("each body passed over (%d of %d)", nok, len skimsrc));
	# the engine's own start-up scripts, which every page runs
	for(l := "/lib/js/dom.js" :: "/lib/js/canvas.js" :: "/lib/js/intl.js" :: nil; l != nil; l = tl l) {
		fd := sys->open(hd l, Sys->OREAD);
		if(fd == nil) {
			t.error(sys->sprint("cannot open %s: %r", hd l));
			continue;
		}
		(nil, d) := sys->fstat(fd);
		buf := array[int d.length] of byte;
		n := 0;
		while(n < len buf && (m := sys->read(fd, buf[n:], len buf - n)) > 0)
			n += m;
		(nil, err) := jsparse->parse(jslex->utf16(buf[:n]), 0, 0);
		t.assertnil(err, hd l);
	}
	(nok2, nil, nbad2, nil) := jsparse->skimstats();
	t.asserteq(nbad2, 0, "bodies of the start-up scripts passed over differently");
	t.assert(nok2 > nok + 500, sys->sprint("the start-up scripts' bodies passed over (%d)", nok2 - nok));
	# a body with a direct eval is parsed where it is
	jsparse->parse("function f() { return eval('1') }", 0, 0);
	(nil, nref3, nil, nil) := jsparse->skimstats();
	t.asserteq(nref3, nref + 1, "a body with eval refused");
	jsparse->setskim(1);
	jsparse->setlazy(16 * 1024);

	# and the engine runs what it passed over
	js := realm(t);
	js->lazy(0);
	t.assertseq(ev(js, "function d(a) { return a / 2 / 1 + /}/.source.length; } var o = {v: 3, m() { return (() => this.v / 3)(); }, n: function () { return /[/}]/g.test('}') ? `${this.v}}` : '' }}; [d(8), o.m(), o.n()].join()"),
		"5,1,3}", "division, regular expressions and templates in bodies passed over");
	t.assertseq(ev(js, "function s() { 'use strict'; return this === undefined; } function ns() { return this === undefined; } function outer() { return (() => { return (() => arguments[0] + this.k)(); })(); } [s(), ns(), outer.call({k: 2}, 5)].join()"),
		"true,false,7", "use strict, this and arguments in bodies passed over");
	t.assertseq(ev(js, "class K { #p = 4; static q(o) { return #p in o; } r() { return (() => this.#p)(); } } const kk = new K(); [K.q(kk), kk.r()].join()"),
		"true,4", "private names in bodies passed over");
	# a body's errors are found when its function is called, and not before
	t.assertseq(ev(js, "function bad() { return 1 +; } var ran = 1; var caught = ''; try { bad(); } catch (e) { caught = e instanceof SyntaxError; } ran + ',' + caught"),
		"1,true", "an error in a body passed over, when the function is called");
	t.assert(len ev(js, "function bad2() { return 1 +; } }") > 6 && ev(js, "function bad2() { return 1 +; } }")[0:6] == "error:", "an error outside the body is the source's");
	js->shutdown();
}

# A script's code kept and read back (Js->pagecode): what runs is the
# kept code, a function at a time, and each is what the realm compiles.
testPageCode(t: ref T)
{
	js := realm(t);
	js->lazy(0);
	js->pagecode(3);
	src := "(function () { " +
		"function f(a, b = () => a * 2) { return a + b(); } " +
		"function g(o) { let n = 0; for (const k in o) if (typeof o[k] == 'number') n += o[k]; return `${n}:${/a+b/.test('xaab')}`; } " +
		"function h(x) { try { null.y; } catch (e) { return [x, e instanceof TypeError, typeof arguments].join(); } } " +
		"class A { #p = 3; constructor(v) { this.v = v; } get q() { return this.#p + this.v; } static s() { return 's'; } } " +
		"class B extends A { m() { return super.q + 1; } } class C extends B {} class D { z = 9; } " +
		"function* gen(n) { for (let i = 0; i < n; i++) yield i * i; } " +
		"const o = {a: 1, b: 2, ['c' + 1]: 3, m() { return this.a; }, get w() { return 7n + 1n; }}; " +
		"const r = [f(2), g(o), new C(4).m(), new D().z, [...gen(4)].join('-'), A.s(), o.m(), o.w, C.name, String(D).length]; " +
		"if (globalThis.more) r.push(h(5), (function () { return eval('f(1) + 1'); })(), (x => y => x + y)(1)(2)); " +
		"return r.join(' '); })()";
	first := "6 6:true 8 9 0-1-4-9 s 1 8 C 18";
	t.assertseq(ev(js, src), first, "a script run from its kept code, read back");
	t.assertseq(ev(js, src), first, "the script again, its code taken");
	(ns, nf, nm, nd) := js->pagecodestats();
	t.assert(ns >= 2, sys->sprint("scripts taken from what was kept: %d", ns));
	t.assert(nf > 8, sys->sprint("functions taken from what was kept: %d", nf));
	t.asserteq(nd, 0, "kept code that is not what the realm compiles");
	ev(js, "var more = 1");
	t.assertseq(ev(js, src), first + " 5,true,object 4 3", "functions no realm had called, compiled now and kept");
	(nil, nil, nm2, nd2) := js->pagecodestats();
	t.assert(nm2 > nm, sys->sprint("functions compiled for want of kept code: %d, then %d", nm, nm2));
	t.asserteq(nd2, 0, "kept code that is not what the realm compiles");
	t.assertseq(ev(js, src), first + " 5,true,object 4 3", "and taken the next time");
	(nil, nil, nm3, nil) := js->pagecodestats();
	t.asserteq(nm3, nm2, "none compiled again");
	# a module's: its imports and exports with its code, and import.meta
	# in a function compiled when first called
	msrc := "export const k = 5; export default function d() { return import.meta.url; } " +
		"function late() { return (() => import.meta.url.length)(); } globalThis.mres = [k, d(), late()].join();";
	(nil, e1) := js->evalmodule(msrc, "/m1.js");
	t.assertseq(e1, nil, "a module kept");
	t.assertseq(ev(js, "mres"), "5,/m1.js,6", "a module's functions know their module");
	js->shutdown();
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

# what tools/jsdiff found against V8 (docs/JS-ENGINE.md, "Conformance
# against V8"): each was a difference, and the first a Limbo exception
# out of the engine
testJsdiff(t: ref T)
{
	js := realm(t);
	# ToUint32 of -0 is +0: (-0) >>> 0 was -0
	t.assertseq(ev(js, "[(-0) >>> 0, (-0) >>> (2 ** 31), (-0) >>> 1, -0 >>> 32].map(x => Object.is(x, 0)).join()"), "true,true,true,true", "(-0) >>> n is +0");
	# a String object of "" has its length: own keys left it out
	t.assertseq(ev(js, "[Object.getOwnPropertyNames(Object('')).join(), Reflect.ownKeys(new String('')).join(), Object.getOwnPropertyNames(Object('ab')).join()].join(';')"), "length;length;0,1,length", "an empty String object's own keys");
	# a %XX cut short after a multi-byte lead: it read past the string
	t.assertseq(ev(js, "try { decodeURIComponent('%E0%A4%A'); 'no' } catch (e) { e.name }"), "URIError", "a cut escape is a URIError");
	t.assertseq(ev(js, "try { decodeURI('%C3%'); 'no' } catch (e) { e.name }"), "URIError", "and in decodeURI");
	t.assertseq(ev(js, "decodeURIComponent('%E0%A4%A4x')"), "\u0924x", "a whole one decoded");
	# sort deletes the places past its values without asking first
	t.assertseq(ev(js, "const l = []; const p = new Proxy([1,,3], {has(o, k) { l.push('has:' + k); return Reflect.has(o, k); }, deleteProperty(o, k) { l.push('del:' + k); return Reflect.deleteProperty(o, k); }}); Array.prototype.sort.call(p); l.join(' ')"),
		"has:0 has:1 has:2 del:2", "sort's deletes");
	# normalize was the identity
	cases := array[] of {
		("'\\u00e9'.normalize('NFD').length", "2"),
		("'e\\u0301'.normalize() === '\\u00e9'", "true"),
		("'\\ufb00'.normalize('NFKC')", "ff"),
		("'\\ufb00'.normalize('NFC')", "\ufb00"),
		("[...'\\u0130'.normalize('NFKD')].map(c => c.codePointAt(0).toString(16)).join()", "49,307"),
		("'\\u212b'.normalize('NFC') === '\\u00c5'", "true"),
		("'\\u0958'.normalize('NFC') === '\\u0915\\u093c'", "true"),
		("'\\uac01'.normalize('NFD').length", "3"),
		("'\\u1100\\u1161\\u11a8'.normalize() === '\\uac01'", "true"),
		("'a\\u0323\\u0302'.normalize() === '\\u1ead'", "true"),
		("'\\u{1d15e}'.normalize('NFC').length", "4"),
		("'\\ud800x'.normalize('NFD') === '\\ud800x'", "true"),
		("try { 'a'.normalize('nfc') } catch (e) { e.name }", "RangeError"),
	};
	for(i := 0; i < len cases; i++)
		t.assertseq(ev(js, cases[i].t0), cases[i].t1, "normalize: " + cases[i].t0);
	# BigInt: 0n shifted any way, sizes past the limit refused, toString
	# by radix (36's word of digits wrapped an int: it never returned)
	more := array[] of {
		("String(0n << 2n**64n) + String(0n >> -(2n**64n))", "00"),
		("try { 1n << 2000000n } catch (e) { e.name }", "RangeError"),
		("try { (1n << 600000n) * (1n << 600000n) } catch (e) { e.name }", "RangeError"),
		("(2n**64n).toString(36)", "3w5e11264sgsg"),
		("(-(2n**63n)).toString(2).length", "65"),
		("(123456789012345678901234567890n).toString(7)", "21653251153414601406403630240331250"),
		("(255n).toString(16) + (-255n).toString(32) + (0n).toString(2)", "ff-7v0"),
		("((1n << 4000n) - 1n).toString(16).length", "1000"),
		# NaN's bytes are V8's quiet NaN, its sign kept
		("const v = new DataView(new ArrayBuffer(8)); v.setFloat64(0, NaN); v.getUint32(0).toString(16) + ' ' + v.getUint32(4)", "7ff80000 0"),
		("const w = new DataView(new ArrayBuffer(4)); w.setFloat32(0, -NaN); w.getUint32(0).toString(16)", "ffc00000"),
	};
	for(i = 0; i < len more; i++)
		t.assertseq(ev(js, more[i].t0), more[i].t1, more[i].t0);
	# an iterator with no next is a TypeError when stepped: it was taken
	# for done everywhere, and flatMap asked its mapper for ever
	nonext := array[] of {"for (const x of bad);", "[...bad]", "const [a] = bad", "Array.from(bad)", "new Map(bad)",
		"Object.fromEntries(bad)", "Iterator.concat(bad).next()", "(function*(){ yield* bad })().next()",
		"class I extends Iterator { next() { return {done: false, value: 0} } }; new I().flatMap(x => ({})).next()"};
	for(i = 0; i < len nonext; i++)
		t.assertseq(ev(js, "{ const bad = {[Symbol.iterator]() { return {} }}; try { " + nonext[i] + "; 'no' } catch (e) { e.name } }"), "TypeError", "no next: " + nonext[i]);
	t.assertseq(ev(js, "{ let n = 0; for (const x of [1, 2, 3]) n += x; for (const [a, b] of new Map([[1, 2]])) n += a + b; const [p, ...q] = new Set([5, 6, 7]); n + p + q.length }"), "16", "iteration still ends");
	# a call as an assignment target (Annex B): called, then a
	# ReferenceError before the value (the compiler recursed for ever)
	t.assertseq(ev(js, "{ let fc = 0, gc = 0; function f() { fc++ } function g() { gc++ } try { f() = g() } catch (e) { e.name + fc + gc } }"), "ReferenceError10", "f() = g()");
	t.assertseq(ev(js, "{ function f() {} let n = 0; try { for (f() in {a: 1}) n++ } catch (e) { e.name + n } }"), "ReferenceError0", "for (f() in o)");
	t.assertseq(ev(js, "{ function f() {} try { for (f() of [1]); } catch (e) { e.name } }"), "ReferenceError", "for (f() of a)");
	# nesting past the parser's and the pattern parser's limits is a
	# SyntaxError, not the emulator's main pool spent on Dis stack; deep
	# code within them still parses
	deep := array[] of {
		("'('.repeat(100000) + '1' + ')'.repeat(100000)", "SyntaxError"),
		("'{'.repeat(100000) + '}'.repeat(100000)", "SyntaxError"),
		("'!'.repeat(100000) + '1'", "SyntaxError"),
		("'{'.repeat(3000) + '}'.repeat(3000)", "ok"),
		("'x?1:'.repeat(3000) + '0'", "ok"),
	};
	for(i = 0; i < len deep; i++)
		t.assertseq(ev(js, "{ let x = 0; try { eval(" + deep[i].t0 + "); 'ok' } catch (e) { e.name } }"), deep[i].t1, "nesting: " + deep[i].t0);
	t.assertseq(ev(js, "try { new RegExp('('.repeat(100000) + 'a' + ')'.repeat(100000)) } catch (e) { e.name }"), "SyntaxError", "nested groups");
	t.assertseq(ev(js, "try { new RegExp('['.repeat(100000) + 'a' + ']'.repeat(100000), 'v') } catch (e) { e.name }"), "SyntaxError", "nested classes");
	t.assertseq(ev(js, "new RegExp('('.repeat(1000) + 'a' + ')'.repeat(1000)).test('a')"), "true", "a thousand groups");
	# a word followed by white space beyond ASCII is still a word
	t.assertseq(ev(js, "{ var x = 0; eval('typeof\\u00a0x') + eval('void\\u2003 0') + eval('x\\ufeffinstanceof\\u00a0Object') }"), "numberundefinedfalse", "words before a no-break space");
	# typeof of an undeclared name in parentheses is "undefined"
	t.assertseq(ev(js, "(() => typeof (notdeclared) + typeof ((notdeclared)))()"), "undefinedundefined", "typeof (x)");
	# a destructuring assignment's property target is evaluated before the
	# value is taken; its key converted and the store made after
	t.assertseq(ev(js, "{ const log = []; const src = { [Symbol.iterator]() { let i = 0; return { next() { log.push('step'); return {done: i++ > 0, value: i} } } } }; const tgt = () => { log.push('target'); return { set p(v) { log.push('set') } } }; const key = () => { log.push('key'); return { toString() { log.push('str'); return 'p' } } }; [tgt()[key()]] = src; ({ a: tgt().p } = { get a() { log.push('get') } }); log.join() }"),
		"target,key,step,str,set,target,get,set", "destructuring order");
	# JSON.stringify's replacer array: the key 0, String and Number objects
	t.assertseq(ev(js, "JSON.stringify({0: 0, 1: 1, toString: 2, x: 3}, [-0, new Number(1), new String('toString')])"), "{\"0\":0,\"1\":1,\"toString\":2}", "replacer array keys");
	# each collection's methods take only their own kind
	t.assertseq(ev(js, "{ const r = []; for (const f of [() => Map.prototype.has.call(new Set(), 1), () => Set.prototype.has.call(new Map(), 1), () => WeakMap.prototype.get.call(new Map(), {}), () => Object.getOwnPropertyDescriptor(Map.prototype, 'size').get.call(new Set())]) { try { f(); r.push('no') } catch (e) { r.push(e.name) } } r.join() }"),
		"TypeError,TypeError,TypeError,TypeError", "collection brand checks");
	# a sloppy function's caller and arguments, as V8 has them
	t.assertseq(ev(js, "{ function f() { return [f.caller === g, f.arguments.length, arguments.callee.caller === g].join() } function g() { return f(1, 2, 3) } g() + '|' + f.caller + '|' + f.arguments }"), "true,3,true|null|null", "caller and arguments");
	t.assertseq(ev(js, "{ function f() { return f.caller } function s() { 'use strict'; return f() } String(s()) }"), "null", "a strict caller is null");
	t.assertseq(ev(js, "try { (function () { 'use strict' }).caller } catch (e) { e.name }"), "TypeError", "a strict function's is not there");
	# join and JSON.stringify stop at Maxnest levels, as V8 does
	t.assertseq(ev(js, "{ let x = []; for (let i = 0; i < 20000; i++) x = [x]; let r = []; for (const f of [() => JSON.stringify(x), () => String(x)]) { try { f(); r.push('ok') } catch (e) { r.push(e.name) } } r.join() }"), "RangeError,RangeError", "deep nesting refused");
	t.assertseq(ev(js, "{ let x = []; for (let i = 0; i < 1000; i++) x = [x]; JSON.stringify(x).length + String(x).length }"), "2002", "nesting within it");
	# a method's text begins at async, * or get and set, as V8's does
	t.assertseq(ev(js, "const o = { get /* a */ p() { return 1 }, async * g() {} }; Object.getOwnPropertyDescriptor(o, 'p').get + '|' + o.g"), "get /* a */ p() { return 1 }|async * g() {}", "accessor and async generator text");
	t.assertseq(ev(js, "class K { static set s(v) {} }; String(Object.getOwnPropertyDescriptor(K, 's').set)"), "set s(v) {}", "a static setter's (static is not)");
	# a class's name is bound before its static fields and blocks run,
	# and not while its computed keys are evaluated
	t.assertseq(ev(js, "class C { static #n = 1; static { C.s = C.#n + 1 } }; C.s"), "2", "static block sees its class");
	t.assertseq(ev(js, "const E = class F { static g = F.name; static { this.h = F === this } }; E.g + E.h"), "Ftrue", "and a static field");
	t.assertseq(ev(js, "try { class D { static [D] = 1 } } catch (e) { e.name }"), "ReferenceError", "a computed key does not");
	# Number toString by radix: V8's digits (V8's algorithm; Limbo's
	# int rounds where C's cast truncates), and BigInt powers of 0, 1, -1
	radix := array[] of {
		("(0.1).toString(3)", "0.0022002200220022002200220022002201"),
		("(123.456).toString(36)", "3f.gez4w97ry"),
		("(1e-7).toString(36)", "0.000061oezo085tl"),
		("(-8.57789382212775e+204).toString(7).slice(0, 24)", "-24253154425056565636000"),
		("(2**53+2).toString(3)", "1121202011211211122211100012101111"),
		("(255.255).toString(16)", "ff.4147ae147ae"),
		("String(1n ** 123456789012345678901234567890n) + String((-1n) ** (2n**64n + 1n)) + String(0n ** (2n**64n))", "1-10"),
	};
	for(i = 0; i < len radix; i++)
		t.assertseq(ev(js, radix[i].t0), radix[i].t1, radix[i].t0);
	# dates in the forms V8 reads beyond the standard's (each was NaN)
	dates := array[] of {
		("Sun, 05 Jan 2020 10:20:30 +0200", "2020-01-05T08:20:30.000Z"),
		("2020/01/05 10:20 UTC", "2020-01-05T10:20:00.000Z"),
		("01/05/2020 10:20:30 GMT", "2020-01-05T10:20:30.000Z"),
		("2020-01-05 10:20:30 UTC", "2020-01-05T10:20:30.000Z"),
		("2020-01-05 10:20 +0530", "2020-01-05T04:50:00.000Z"),
		("5 January 2020 10:20 PM GMT", "2020-01-05T22:20:00.000Z"),
		("01 Jan 70 00:00:00 GMT", "1970-01-01T00:00:00.000Z"),
		("Dec 21 2020 7:20 am EST", "2020-12-21T12:20:00.000Z"),
		("Sep 2026 GMT", "2026-09-01T00:00:00.000Z"),
		("2026/11 UTC", "2026-11-01T00:00:00.000Z"),
		("Wed Dec 31 1969 19:00:00 GMT-0500 (EST)", "1970-01-01T00:00:00.000Z"),
	};
	for(i = 0; i < len dates; i++)
		t.assertseq(ev(js, "new Date('" + dates[i].t0 + "').toISOString()"), dates[i].t1, "Date: " + dates[i].t0);
	bad := array[] of {"Mon, 32 Jan 2020 00:00:00 GMT", "Dec 04 6 PM GMT", "1/13 5:51.7888 GMT", "Sep 30 -0530"};
	for(i = 0; i < len bad; i++)
		t.assertseq(ev(js, "String(Date.parse('" + bad[i] + "'))"), "NaN", "Date: not a date: " + bad[i]);
	js->shutdown();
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
	run("ManyKeys", testManyKeys);
	run("FastPaths", testFastPaths);
	run("Pow", testPow);
	run("Lazy", testLazy);
	run("PageCode", testPageCode);
	run("Skim", testSkim);
	run("Jit", testJit);
	run("JitInline", testJitInline);
	run("JitVerify", testJitVerify);
	run("Fuzzed", testFuzzed);
	run("Errors", testErrors);
	run("Jobs", testJobs);
	run("HostFunctions", testHostFunctions);
	run("RealmsApart", testRealmsApart);
	run("Jsdiff", testJsdiff);
	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
