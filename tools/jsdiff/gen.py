#!/usr/bin/env python3
# gen.py - random JavaScript programs whose output the standard fixes,
# for jsdiff: the same program run by InferNode's engine and by V8 must
# print the same lines.
#
#	gen.py SEED	writes one program to standard output
#
# A program is a prelude (show, a printer written in JavaScript, so both
# engines format values with the same code) and statements, each in a
# try whose catch prints the error's constructor's name: messages are
# the implementation's, names are the standard's.
#
# What is left out because the standard leaves it to the implementation:
# error messages, Function.prototype.toString of built-ins, Math's
# approximated functions (sin, exp, pow of non-integers...), local time
# and locales, Math.random and the clock, the order of an
# implementation's own properties beyond what the standard orders, and
# anything with timers.  Promise jobs are in: their order is the
# standard's.

import random, sys

PRELUDE = r'''
const __p = typeof print === 'function' ? print : (s) => console.log(s);
function show(v, d = 0) {
	if (v === null) return 'null';
	switch (typeof v) {
	case 'undefined': return 'undefined';
	case 'number': return Object.is(v, -0) ? '-0' : String(v);
	case 'bigint': return v + 'n';
	case 'string': return JSON.stringify(v);
	case 'boolean': return String(v);
	case 'symbol': return 'Symbol(' + (v.description ?? '') + ')';
	case 'function': return 'function ' + v.name + '/' + v.length;
	}
	if (d > 3) return '...';
	if (v instanceof Error) return 'Error ' + v.name;
	if (Array.isArray(v)) {
		const a = [];
		for (let i = 0; i < v.length && i < 40; i++)
			a.push(i in v ? show(v[i], d + 1) : '<hole>');
		return '[' + a.join(',') + (v.length > 40 ? ',...' + v.length : '') + ']';
	}
	if (ArrayBuffer.isView(v) && !(v instanceof DataView))
		return v.constructor.name + '[' + Array.from(v, (x) => show(x, d + 1)).join(',') + ']';
	if (v instanceof Map)
		return 'Map{' + [...v].map(([k, x]) => show(k, d + 1) + '=>' + show(x, d + 1)).join(',') + '}';
	if (v instanceof Set)
		return 'Set{' + [...v].map((x) => show(x, d + 1)).join(',') + '}';
	if (v instanceof RegExp) return 'RegExp ' + v.source + '/' + v.flags + ' ' + v.lastIndex;
	if (v instanceof Date) return 'Date ' + (isNaN(v) ? 'invalid' : v.toISOString());
	if (v instanceof Promise) return 'Promise';
	const ks = Reflect.ownKeys(v).filter((k) => typeof k === 'string');
	return '{' + ks.slice(0, 30).map((k) => {
		const p = Object.getOwnPropertyDescriptor(v, k);
		return k + ':' + ('value' in p ? show(p.value, d + 1) : 'accessor');
	}).join(',') + '}';
}
const out = (x) => __p(show(x));
const log = [];
function t(f) {
	try { out(f()); } catch (e) {
		__p('throw ' + (e !== null && typeof e === 'object' && e.constructor ? e.constructor.name : show(e)));
	}
}
function traced(target) {
	const l = [];
	const h = {};
	for (const k of ['get', 'set', 'has', 'deleteProperty', 'ownKeys', 'getOwnPropertyDescriptor', 'defineProperty'])
		h[k] = (...a) => { l.push(k + ':' + (typeof a[1] === 'symbol' ? 'sym' : String(a[1]))); return Reflect[k](...a); };
	return [new Proxy(target, h), l];
}
'''

R = random.Random()

NUMS = ['0', '-0', '1', '-1', '2', '3', '7', '10', '1.5', '-2.5', '0.1', '0.5', '255', '256',
	'NaN', 'Infinity', '-Infinity', '2**31', '2**31-1', '-(2**31)', '2**32', '2**32+1', '2**53',
	'2**53+2', '-(2**53)', '1e21', '1e-7', '123.456', '0.000001', '5e-324', '1.7976931348623157e308',
	'0x7f', '0o17', '0b101', '1_000_000', '9007199254740993']
STRS = ['""', '"abc"', '"a,b,,c"', '" 12 "', '"0x1f"', '"1e3"', '"é"', '"\\u00e9"', '"e\\u0301"',
	'"😀x"', '"aBc DeF"', '"\\uD800"', '"x".repeat(5)', '"Infinity"', '"-0"', '"  \\t\\n"',
	'"a-b_c"', '"\\u0130"', '"ß"', '"ﬀ"', '"10"', '"9"', '"true"', '"null"', '"[1,2]"', '"{\\"a\\":1}"']
BIGS = ['0n', '1n', '-1n', '7n', '2n**64n', '-(2n**63n)', '123456789012345678901234567890n', '255n']
MISC = ['true', 'false', 'null', 'undefined', '[]', '{}', '[1,2,3]', '[3,1,2]', '[1,,3]', '["b","a","c"]',
	'[0,-0,NaN]', '{a:1,b:2}', '{b:1,a:2,1:3,0:4}', '[[1,2],[3,[4,5]]]', 'Symbol("s")', 'new Map([[1,2]])',
	'new Set([1,1,2])', '[10,9,1,100,25]', '"x"', 'Object.create(null)', '[undefined,null]']

def num(): return '(' + R.choice(NUMS) + ')'
def small(): return str(R.choice([0, 1, 2, 3, -1, -2, 5, 10, 100, -100]))
def s(): return R.choice(STRS)

def val(d):
	return '(' + val1(d) + ')'

def val1(d):
	k = R.random()
	if k < .3: return num()
	if k < .55: return s()
	if k < .62: return R.choice(BIGS)
	if k < .8 or d <= 0: return R.choice(MISC)
	return expr(d - 1)

BIN = ['+', '-', '*', '/', '%', '**', '&', '|', '^', '<<', '>>', '>>>', '==', '===', '!=', '<', '<=', '>',
	'>=', '&&', '||', '??']

def strexpr(d):
	recv = R.choice([s(), s(), 'String(' + val(d) + ')'])
	m = R.choice([
		lambda: 'slice(%s,%s)' % (small(), small()),
		lambda: 'substring(%s,%s)' % (small(), small()),
		lambda: 'substr(%s,%s)' % (small(), small()),
		lambda: 'padStart(%s,%s)' % (small(), s()),
		lambda: 'padEnd(%s,%s)' % (small(), s()),
		lambda: 'split(%s)' % R.choice([s(), '""', '","', '/,/', '/(,)/', '/(?:)/u', 'undefined']),
		lambda: 'split(%s,%s)' % (s(), small()),
		lambda: 'indexOf(%s,%s)' % (s(), small()),
		lambda: 'lastIndexOf(%s)' % s(),
		lambda: 'includes(%s)' % s(),
		lambda: 'startsWith(%s,%s)' % (s(), small()),
		lambda: 'endsWith(%s)' % s(),
		lambda: 'at(%s)' % small(),
		lambda: 'charAt(%s)' % small(),
		lambda: 'charCodeAt(%s)' % small(),
		lambda: 'codePointAt(%s)' % small(),
		lambda: 'normalize(%s)' % R.choice(['"NFC"', '"NFD"', '"NFKC"', '"NFKD"', '']),
		lambda: R.choice(['trim()', 'trimStart()', 'trimEnd()', 'toUpperCase()', 'toLowerCase()',
			'isWellFormed()', 'toWellFormed()', 'toString()']),
		lambda: 'repeat(%s)' % R.choice(['0', '1', '3', '-1', 'Infinity']),
		lambda: 'replace(%s,%s)' % (regex(), R.choice([s(), '"$&$1$$"', '"$<n>"', '(m,...a)=>show(a.slice(0,-2))'])),
		lambda: 'replaceAll(%s,%s)' % (R.choice([s(), '/a/g', '/(?:)/g']), s()),
		lambda: 'match(%s)' % regex(),
		lambda: 'search(%s)' % regex(),
		lambda: 'concat(%s,%s)' % (val(d), val(d)),
		lambda: 'localeCompare(%s)' % s() if False else 'valueOf()',
	])()
	e = '(%s).%s' % (recv, m)
	if 'matchAll' == 0: pass
	if R.random() < .1:
		e = '[...(%s).matchAll(%s)].map(m=>[m[0],m.index])' % (s(), R.choice(['/a/g', '/(.)\\1?/gu', '/./gsu', '/b|$/g']))
	return e

def regex():
	body = R.choice(['a', 'b+', '(a)(b)?', '(?<n>\\w)', '\\d+', '^.', '.$', '[a-c]', '(?=b)', '(?<=a)b',
		'(?<!a)b', '\\bx', '(a|ab)(c|bcd)', '\\p{L}', '\\u{1F600}', '.', '(?:)', '[^]', '\\s', 'x*?', '(\\w)\\1'])
	flags = ''.join(f for f in 'gimsuy' if R.random() < .25)
	if '\\p' in body or '\\u{' in body:
		if 'u' not in flags: flags += 'u'
	if 'u' in flags and R.random() < .3:
		flags = flags.replace('u', 'v')
	return '/%s/%s' % (body, flags)

def arr(d):
	return R.choice(['[1,2,3]', '[3,1,2]', '[1,,3]', '["b","a","c"]', '[0,-0,NaN,1]', '[10,9,1,100,25]',
		'[[1,2],[3,[4,[5]]]]', '[]', '[undefined,null,0,""]', 'Array(3)', 'Array.from("abc")',
		'[1,2,3,4,5,6]', '[{k:2},{k:1},{k:2,j:1}]', '["10","9","1"]', '[' + val(d) + ',' + val(d) + ']'])

FNS = ['x=>x*2', 'x=>x', '(x,i)=>i', 'x=>[x,x]', 'x=>typeof x', '(a,b)=>a-b', '(a,b)=>b-a',
	'(a,b)=>String(a)<String(b)?-1:1', 'x=>x>1', 'x=>!x', '(a,b)=>a+b', 'x=>x?.k', '(a,b)=>(a?.k??0)-(b?.k??0)']

def arrexpr(d):
	a = arr(d)
	m = R.choice([
		lambda: 'map(%s)' % R.choice(FNS), lambda: 'filter(%s)' % R.choice(FNS),
		lambda: 'reduce(%s)' % R.choice(['(a,b)=>a+b', '(a,b)=>[a,b]']),
		lambda: 'reduce(%s,%s)' % ('(a,b)=>a+String(b)', s()),
		lambda: 'reduceRight((a,b)=>[a,b])',
		lambda: 'slice(%s,%s)' % (small(), small()), lambda: 'splice(%s,%s,%s)' % (small(), small(), val(d)),
		lambda: 'concat(%s,%s)' % (val(d), arr(d)), lambda: 'flat(%s)' % R.choice(['', '1', 'Infinity', '0']),
		lambda: 'flatMap(%s)' % R.choice(FNS), lambda: 'includes(%s)' % val(d), lambda: 'indexOf(%s)' % val(d),
		lambda: 'lastIndexOf(%s)' % val(d), lambda: 'join(%s)' % R.choice(['', s()]),
		lambda: 'reverse()', lambda: 'sort()', lambda: 'sort(%s)' % R.choice(FNS[5:8] + [FNS[12]]),
		lambda: 'fill(%s,%s)' % (val(d), small()), lambda: 'copyWithin(%s,%s,%s)' % (small(), small(), small()),
		lambda: 'at(%s)' % small(), lambda: 'find(%s)' % R.choice(FNS), lambda: 'findLast(%s)' % R.choice(FNS),
		lambda: 'findIndex(%s)' % R.choice(FNS), lambda: 'findLastIndex(%s)' % R.choice(FNS),
		lambda: 'some(%s)' % R.choice(FNS), lambda: 'every(%s)' % R.choice(FNS),
		lambda: 'with(%s,%s)' % (small(), val(d)), lambda: 'toSorted()', lambda: 'toReversed()',
		lambda: 'toSpliced(%s,%s)' % (small(), small()), lambda: 'keys().toArray?.() ?? 0',
		lambda: 'entries().next()', lambda: 'toString()', lambda: 'push(%s)' % val(d),
		lambda: 'unshift(%s,%s)' % (val(d), val(d)), lambda: 'shift()', lambda: 'pop()',
	])()
	e = '(%s).%s' % (a, m)
	if R.random() < .2:
		e = R.choice(['Array.from(%s)' % R.choice([s(), '{length:3,0:"a",2:"c"}', 'new Set([3,3,1])', a]),
			'Array.of(%s,%s)' % (val(d), val(d)), 'Array.from({length:%s},(_,i)=>i*i)' % R.choice(['3', '0', '"2"']),
			'Object.groupBy(%s,x=>typeof x)' % a, 'Array.isArray(%s)' % val(d), '[...%s]' % R.choice([s(), a, 'new Map([[1,2]])'])])
	return e

def numexpr(d):
	n = '(' + num() + ')'
	return R.choice([
		lambda: '%s.toFixed(%s)' % (n, R.choice(['0', '2', '5', '20', '100', '101', '-1'])),
		lambda: '%s.toPrecision(%s)' % (n, R.choice(['1', '3', '10', '21', '100', '0', 'undefined'])),
		lambda: '%s.toExponential(%s)' % (n, R.choice(['', '0', '3', '20', '100'])),
		lambda: '%s.toString(%s)' % (n, R.choice(['2', '16', '36', '7', '10', '1', '37'])),
		lambda: 'Number(%s)' % val(d), lambda: 'parseInt(%s,%s)' % (s(), R.choice(['', '16', '2', '36', '0', '1'])),
		lambda: 'parseFloat(%s)' % s(), lambda: 'Number.isInteger(%s)' % val(d),
		lambda: 'Number.isSafeInteger(%s)' % val(d), lambda: 'Number.isNaN(%s)' % val(d), lambda: 'isNaN(%s)' % val(d),
		lambda: 'Math.%s(%s)' % (R.choice(['abs', 'floor', 'ceil', 'round', 'trunc', 'sign', 'sqrt', 'fround', 'clz32']), num()),
		lambda: 'Math.%s(%s,%s)' % (R.choice(['max', 'min', 'imul']), num(), num()),
		lambda: 'Math.max(...%s)' % arr(d),
		lambda: '%s %s %s' % (num(), R.choice(BIN), num()),
		lambda: '(%s) %s (%s)' % (R.choice(BIGS), R.choice(['+', '-', '*', '/', '%', '**', '&', '|', '^', '<<', '>>', '<', '==', '===']), R.choice(BIGS)),
		lambda: 'BigInt.asIntN(%s,%s)' % (R.choice(['0', '1', '8', '64', '65']), R.choice(BIGS)),
		lambda: 'BigInt.asUintN(%s,%s)' % (R.choice(['0', '8', '64']), R.choice(BIGS)),
		lambda: 'BigInt(%s)' % R.choice([num(), s(), 'true']),
		lambda: '(%s).toString(%s)' % (R.choice(BIGS), R.choice(['', '2', '16', '36'])),
		lambda: 'Number.parseFloat(%s)' % num(),
	])()

def objexpr(d):
	o = R.choice(['{a:1,b:2}', '{b:1,a:2,1:3,0:4,"-1":5,[Symbol.iterator]:6}', '{x:{y:[1]}}', '[3,4]',
		'{get g(){return 7}, s:1}', 'Object.create({p:1},{o:{value:2,enumerable:true}})', '"ab"', '{__proto__:null,z:1}'])
	return R.choice([
		lambda: 'Object.keys(%s)' % o, lambda: 'Object.values(%s)' % o, lambda: 'Object.entries(%s)' % o,
		lambda: 'Object.assign({}, %s, %s)' % (o, o), lambda: '({...%s, ...%s})' % (o, val(d)),
		lambda: 'Object.fromEntries(%s)' % R.choice(['[["a",1],["b",2]]', 'new Map([[1,2]])', 'Object.entries(%s)' % o]),
		lambda: 'Object.getOwnPropertyNames(%s)' % o, lambda: 'Object.freeze(%s)' % o,
		lambda: 'Object.isFrozen(Object.freeze(%s))' % o,
		lambda: 'JSON.stringify(%s)' % val(d), lambda: 'JSON.stringify(%s,null,%s)' % (o, R.choice(['2', '"--"', '20', '0'])),
		lambda: 'JSON.stringify(%s,%s)' % (o, R.choice(['["a"]', '(k,v)=>typeof v==="number"?v*2:v', '[1]'])),
		lambda: 'JSON.parse(%s)' % R.choice(['"[1,2,{\\"a\\":null}]"', '"1e400"', '"-0"', '"\\"\\\\u0041\\""', '"{\\"a\\":1,\\"a\\":2}"',
			'"[1,]"', '" 1 "', '"01"', '"{\\"__proto__\\":1}"', '"\\"\\\\ud800\\""']),
		lambda: 'JSON.parse(%s,(k,v)=>Array.isArray(v)?v.length:v)' % '"[[1],[2,3]]"',
		lambda: 'JSON.stringify(%s)' % R.choice(['"\\ud800"', '[undefined,()=>1,Symbol()]', '{a:undefined}', 'new Date(0)', '[NaN,-0,Infinity]', '{toJSON(){return 5}}']),
		lambda: 'Object.getOwnPropertyDescriptor(%s,%s)' % (o, R.choice(['"a"', '"g"', '"length"', '0'])),
		lambda: 'Reflect.ownKeys(%s).map(String)' % o,
		lambda: '%s in %s' % (R.choice(['"a"', '0', '"length"', '"p"']), R.choice(['{a:1}', '[1]', 'Object.create({p:1})'])),
		lambda: 'structuredCloneless(%s)' % o if False else 'Object.is(%s,%s)' % (val(d), val(d)),
	])()

def miscexpr(d):
	return R.choice([
		lambda: 'typeof %s' % val(d), lambda: 'String(%s)' % val(d), lambda: '`a${%s}b${%s}`' % (val(d), val(d)),
		lambda: '%s ? %s : %s' % (val(d), val(d), val(d)), lambda: '(%s)?.%s' % (val(d), R.choice(['a', 'length', 'k?.j'])),
		lambda: '[%s].map(x=>x+"")' % ','.join(val(d) for _ in range(3)),
		lambda: '%s.exec(%s)' % (regex(), s()), lambda: '%s.test(%s)' % (regex(), s()),
		lambda: '(()=>{const r=%s;r.exec(%s);return r.lastIndex})()' % (regex(), s()),
		lambda: '%s.flags' % regex(), lambda: 'new RegExp(%s,%s).source' % (s(), R.choice(['""', '"g"', '"q"'])),
		lambda: 'new Date(%s).toISOString()' % R.choice(['0', '8.64e15', '8.64e15+1', '-1', '1e12', '"2020-02-30"', '"2020-01-01T00:00:00Z"', '"2020-01-01T00:00:00.123+05:30"']),
		lambda: 'Date.UTC(%s,%s,%s)' % (R.choice(['2020', '99', '-1', '275760']), small(), small()),
		lambda: 'new Date(Date.UTC(2020,0,31)).%s' % R.choice(['getUTCDay()', 'getUTCMonth()', 'toJSON()', 'valueOf()']),
		lambda: 'new %s(%s)' % (R.choice(['Uint8Array', 'Int8Array', 'Uint8ClampedArray', 'Int16Array', 'Uint32Array', 'Float32Array', 'Float64Array', 'BigInt64Array']),
			R.choice(['[1,-1,256,1.5,300,-0.5]', '3', '[NaN,Infinity]', '"2"']) if 'Big' not in '' else '2'),
		lambda: 'new Uint8Array([5,1,4]).%s' % R.choice(['sort()', 'reverse()', 'subarray(1)', 'slice(-2)', 'map(x=>x*100)', 'join("-")', 'toReversed()', 'with(0,7)', 'at(-1)', 'findLast(x=>x<5)']),
		lambda: '(()=>{const v=new DataView(new ArrayBuffer(8));v.setFloat64(0,%s);return [v.getUint8(0),v.getInt32(4,true)]})()' % num(),
		lambda: 'new Map([[%s,1],[%s,2]]).size' % (val(d), val(d)),
		lambda: 'new Set(%s).size' % arr(d),
		lambda: '[...new Set([NaN,NaN,0,-0])]',
		lambda: 'Symbol.for("k") === Symbol.for("k")', lambda: 'Symbol("d").toString()',
		lambda: '(function(){return arguments.length})(%s,%s)' % (val(d), val(d)),
		lambda: '(function(a,b=2,...c){return [a,b,c]})(%s)' % ','.join(val(d) for _ in range(R.randint(0, 4))),
		lambda: '(({a,b:[c,,d]=[1,2,3],...r})=>[a,c,d,r])(%s)' % R.choice(['{a:1,x:2}', '{b:[4,5,6],a:0}', '{a:1,b:"xyz",y:3}']),
		lambda: '[...function*(){yield 1; yield* [2,3]; return 4}()]',
		lambda: '(()=>{const g=function*(){const x=yield 1; try{yield x}finally{yield 9}}(); return [g.next(), g.next(5), g.return(7), g.next()]})()',
		lambda: '(()=>{let s=0; outer: for (let i=0;i<5;i++) for (let j=0;j<5;j++){ if(j==%s) continue outer; if(i==%s) break outer; s+=i*10+j } return s})()' % (small(), small()),
		lambda: '(()=>{const f=[]; for (let i=0;i<3;i++) f.push(()=>i); return f.map(g=>g())})()',
		lambda: '(()=>{const f=[]; for (var i=0;i<3;i++) f.push(()=>i); return f.map(g=>g())})()',
		lambda: 'String.raw`a\\n${%s}b`' % val(d),
		lambda: '(()=>{class A{#p=%s; static s=2; get p(){return this.#p} m(){return "A"}} class B extends A{m(){return super.m()+"B"}} const b=new B(); return [b.p, b.m(), B.s, Object.keys(b), #p in b]})()' % val(d) if False else
			'(()=>{class A{#p=%s; static s=2; get p(){return this.#p} m(){return "A"} static has(o){return #p in o}} class B extends A{m(){return super.m()+"B"}} const b=new B(); return [b.p, b.m(), B.s, Object.keys(b), A.has(b), A.has({})]})()' % val(d),
		lambda: '[%s].sort()' % ','.join(val(0) for _ in range(5)),
		lambda: '[%s].map(String)' % ','.join(val(0) for _ in range(3)),
		lambda: '%s + %s' % (val(d), val(d)), lambda: '%s - %s' % (val(d), val(d)),
		lambda: '%s == %s' % (val(d), val(d)), lambda: '%s < %s' % (val(d), val(d)),
		lambda: 'void %s' % val(d), lambda: '-(%s)' % val(d), lambda: '~(%s)' % val(d), lambda: '!(%s)' % val(d),
		lambda: '+(%s)' % val(d),
		lambda: 'encodeURIComponent(%s)' % s(), lambda: 'decodeURIComponent(%s)' % R.choice(['"%41%e9"', '"%C3%A9"', '"%"', '"%E0%A4%A"']),
		lambda: 'encodeURI(%s)' % s(), lambda: 'escape(%s)' % s(), lambda: 'unescape("%%u0041%%41%%")',
	])()

def traceexpr(d):
	tgt = R.choice(['[1,2,3]', '{a:1,b:2}', '[1,,3]', '{length:2,0:"x",1:"y"}'])
	op = R.choice(['Object.keys(p)', 'Object.assign({},p)', '({...p})', 'JSON.stringify(p)', 'Array.prototype.slice.call(p,1)',
		'Array.prototype.reverse.call(p)', 'Array.prototype.includes.call(p,2)', 'Object.entries(p)', 'Array.from(p)',
		'Array.prototype.join.call(p)', '"a" in p', 'delete p.a', 'Object.freeze(p)', 'Array.prototype.splice.call(p,0,1)',
		'Object.getOwnPropertyNames(p)', 'Array.prototype.sort.call(p)', 'Array.prototype.indexOf.call(p,3)', '[...Object.values(p)]',
		'Array.prototype.copyWithin.call(p,0,1)', 'Array.prototype.fill.call(p,0)', 'Array.prototype.at.call(p,-1)'])
	return '(()=>{const [p,l]=traced(%s); let r; try{ r=%s } catch(e){ r="throw "+e.constructor.name } return [r,l.join(" ")]})()' % (tgt, op)

def semexpr(d):
	return R.choice([
		# conversions and their order
		lambda: '(()=>{const l=[]; const o={valueOf(){l.push("v");return %s}, toString(){l.push("s");return %s}, [Symbol.toPrimitive]:%s}; let r; try{ r=[o %s %s, `${o}`, String(o)] }catch(e){ r=e.constructor.name } return [r,l.join("")]})()' % (num(), s(), R.choice(['undefined', '(h)=>{l.push(h);return h==="number"?7:"p"}']), R.choice(BIN), val(0)),
		lambda: '(()=>{const o={}; o[%s]=1; o.b=2; o[%s]=3; o[1]=4; o["01"]=5; o[-1]=6; o[2**32]=7; o[2**32-2]=8; return Object.keys(o)})()' % (val(0), val(0)),
		lambda: '(function(a,b){ arguments[0]=%s; b=%s; return [a, arguments[1], arguments.length] })(%s)' % (val(0), val(0), ','.join(val(0) for _ in range(R.randint(0, 3)))),
		lambda: '(function(a,b){ "use strict"; arguments[0]=%s; return [a, arguments.length] })(%s)' % (val(0), val(0)),
		lambda: '(()=>{function f(a,b,c){return [this?.k, a, b, c]} const g=f.bind(%s, %s); return [g.name, g.length, g(%s, %s)]})()' % (R.choice(['{k:1}', 'null', '5']), val(0), val(0), val(0)),
		lambda: '(()=>{class C{ static #n=0; #x=%s; static { C.s=C.#n+1 } #m(){return this.#x} get v(){return this.#m()} set v(z){this.#x=z} static make(){return new C()} } const c=C.make(); c.v=%s; return [c.v, C.s, Object.getOwnPropertyNames(C.prototype)]})()' % (val(0), val(0)),
		lambda: '(()=>{const g=(function*(){ try { yield 1; yield 2 } catch(e) { yield "c"+e } finally { yield "f" } })(); return [g.next(), g.%s, g.next(), g.next(), g.next()]})()' % R.choice(['throw(%s)' % val(0), 'return(%s)' % val(0), 'next(%s)' % val(0)]),
		lambda: '%s.split(%s)' % (s(), R.choice(['/(a)|b/', '/(?<x>,)/', '/\\s*/', '/(?:)/u', '/$/', '/^/m'])),
		lambda: '%s.replace(%s, "[$<g>|$1|$`|$\'|$&]")' % (s(), R.choice(['/(?<g>[a-c])/g', '/(?<g>x)?(b)/', '/(?<g>)/g'])),
		lambda: '(()=>{const r=/a|(?<z>b)/dg; const m=r.exec(%s); return m && [m.indices[0], m.indices.groups?.z, r.lastIndex]})()' % s(),
		lambda: '(()=>{const r=/b/y; r.lastIndex=%s; return [r.test("abba"), r.lastIndex]})()' % small(),
		lambda: '[...new Uint8ClampedArray([%s, %s, 254.5, 1.5, 0.5, -0])]' % (num(), num()),
		lambda: '[...new Int16Array([%s, 70000, -32769, 1e10])]' % num(),
		lambda: '[...new Float32Array([%s, 1e40, 1.1])]' % num(),
		lambda: 'Number(%s)' % R.choice(['"0b101"', '"0o17"', '"  0x1F  "', '"1_000"', '"1e1000"', '"-Infinity"', '".5"', '"5."', '"+.5e-2"', '"0x"', '"1n"', '"\\u00a0 12 \\u2028"']),
		lambda: '(()=>{const e=new Error("m", {cause: %s}); return ["cause" in e, e.cause, Object.keys(e)]})()' % val(0),
		lambda: '(()=>{const a=[1,,3]; const r=[]; a.forEach((x,i)=>r.push(i)); return [r, a.flat(), Object.keys(a), a.indexOf(undefined), a.includes(undefined)]})()',
		lambda: '"a😀b".%s' % R.choice(['at(1)', 'at(-2)', 'codePointAt(1)', 'codePointAt(2)', 'length', 'split("")', 'slice(1,2)', 'normalize()', 'toUpperCase()']),
		lambda: '(()=>{let s=""; for (const k in %s) s+=k+","; return s})()' % R.choice(['{b:1,a:2,1:3}', '[3,4]', '"ab"', 'Object.create({p:1},{q:{value:1,enumerable:true}})']),
		lambda: '(()=>{const o={a:1,get b(){delete this.c; return 2},c:3,d:4}; return JSON.stringify(o)})()',
		lambda: 'Array.prototype.concat.call(%s, %s)' % (val(0), arr(0)),
		lambda: '(()=>{const m=new Map(); m.set(NaN,1).set(-0,2).set(0,3); return [m.get(NaN), m.get(0), [...m.keys()].map(k=>Object.is(k,-0))]})()',
		lambda: 'typeof (%s)' % R.choice(['null', 'function(){}', 'class{}', 'Symbol()', '1n', 'document', 'undefined', '[]']),
		lambda: '(()=>{ try { null.x } catch(e) { return e.constructor.name } })()',
		lambda: '(()=>{ try { undefinedVariable } catch(e) { return e.constructor.name } })()',
		lambda: '(()=>{ try { (void 0)() } catch(e) { return e.constructor.name } })()',
		lambda: '(()=>{ "use strict"; try { Object.freeze([1]).push(2) } catch(e) { return e.constructor.name } })()',
		lambda: '[%s].map(x => x?.toString?.())' % ','.join(val(0) for _ in range(3)),
		lambda: '%s ?? %s' % (R.choice(['null', 'undefined', '0', '""', 'false']), val(0)),
		lambda: '(()=>{let a = %s; a ||= %s; let b = %s; b &&= %s; let c = %s; c ??= %s; return [a,b,c]})()' % tuple(val(0) for _ in range(6)),
	])()

def expr(d):
	return R.choice([strexpr, strexpr, arrexpr, arrexpr, numexpr, numexpr, objexpr, miscexpr, miscexpr, miscexpr, traceexpr, semexpr, semexpr, semexpr])(d)

def asyncblock():
	steps = []
	for i in range(R.randint(2, 5)):
		steps.append(R.choice([
			'Promise.resolve(%d).then(v=>__p("then "+v))' % i,
			'(async()=>{ __p("a%d"); await null; __p("b%d"); await Promise.resolve(); __p("c%d") })()' % (i, i, i),
			'Promise.reject(%d).catch(v=>__p("catch "+v)).finally(()=>__p("fin %d"))' % (i, i),
			'Promise.resolve().then(()=>__p("mt %d"))' % i,
			'Promise.all([1,Promise.resolve(%d)]).then(v=>__p("all "+show(v)))' % i,
			'Promise.allSettled([Promise.reject(1),%d]).then(v=>__p("settled "+show(v)))' % i,
			'Promise.any([Promise.reject(1),Promise.resolve(%d)]).then(v=>__p("any "+v))' % i,
			'Promise.race([new Promise(()=>{}),Promise.resolve(%d)]).then(v=>__p("race "+v))' % i,
			'(async function*(){ yield %d; yield %d })().next().then(r=>__p("ag "+show(r)))' % (i, i + 1),
			'new Promise(r=>{ __p("ex %d"); r({then(f){ __p("thenable"); f(%d) }}) }).then(v=>__p("tv "+v))' % (i, i),
		]))
	return ';\n'.join(steps) + ';\n__p("sync end");'

def program(seed):
	R.seed(seed)
	lines = [PRELUDE]
	for i in range(R.randint(10, 25)):
		lines.append('t(() => %s);' % expr(2))
	if R.random() < .5:
		lines.append(asyncblock())
	return '\n'.join(lines) + '\n'

if __name__ == '__main__':
	sys.stdout.write(program(int(sys.argv[1])))
