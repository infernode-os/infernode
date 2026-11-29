'use strict';
// node --test editors/vscode/test/
// The compiler half runs only where the tree's native limbo is built
// (or LIMBO names one); it is skipped otherwise.

const test = require('node:test');
const assert = require('node:assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const limbo = require('../src/limbo');

const ROOT = path.resolve(__dirname, '..', '..', '..');

test('parseLine: plain error', () => {
	const d = limbo.parseLine("bad.b:9: type clash in 'y' of type string = 'x' of type int");
	assert.deepStrictEqual(d, {
		file: 'bad.b', line: 9, chain: [], severity: 'error',
		message: "type clash in 'y' of type string = 'x' of type int",
	});
});

test('parseLine: warning', () => {
	const d = limbo.parseLine('/a/x.b:12: warning: result of expression not used');
	assert.strictEqual(d.severity, 'warning');
	assert.strictEqual(d.file, '/a/x.b');
	assert.strictEqual(d.line, 12);
	assert.strictEqual(d.message, 'result of expression not used');
});

test('parseLine: error in an included file', () => {
	const d = limbo.parseLine('/r/module/acmewin.m:9: w.b:2: Sys is not declared');
	assert.strictEqual(d.file, '/r/module/acmewin.m');
	assert.strictEqual(d.line, 9);
	assert.deepStrictEqual(d.chain, [{ file: 'w.b', line: 2 }]);
	assert.strictEqual(d.message, 'Sys is not declared');
});

test('parseLine: a Windows path', () => {
	const d = limbo.parseLine('C:\\src\\x.b:3: near ` ; ` : syntax error');
	assert.strictEqual(d.file, 'C:\\src\\x.b');
	assert.strictEqual(d.line, 3);
});

test('parseOutput keeps what it cannot read', () => {
	const r = limbo.parseOutput('x.b:1: oops\ntoo many errors, stopping\n');
	assert.strictEqual(r.diags.length, 1);
	assert.deepStrictEqual(r.other, ['too many errors, stopping']);
});

test('columns: the token a syntax error was near', () => {
	assert.deepStrictEqual(limbo.columns('near ` ; ` : syntax error', '\tz := ;'), [6, 7]);
});

test('columns: the first quoted name, as a word', () => {
	const text = "\tsys->prnt(\"prnt\\n\");";
	assert.deepStrictEqual(limbo.columns("'prnt' is not a member of 'sys' of type Sys", text), [6, 10]);
});

test('columns: the line without indentation', () => {
	assert.deepStrictEqual(limbo.columns('something', '\t\tx = 1;  '), [2, 8]);
});

test('looksLikeLimbo', () => {
	assert.ok(limbo.looksLikeLimbo('Sys: module\n{\n\tPATH: con "$Sys";\n};\n'));
	assert.ok(limbo.looksLikeLimbo('# comment\nimplement Foo;\n'));
	assert.ok(!limbo.looksLikeLimbo('#import <Foundation/Foundation.h>\n@interface Foo : NSObject\n@end\n'));
	assert.ok(!limbo.looksLikeLimbo('function y = f(x)\n  y = x + 1;\nend\n'));
});

test('findRoot finds the tree above a file', () => {
	assert.strictEqual(limbo.findRoot(path.join(ROOT, 'appl', 'cmd', 'cat.b'), '', {}), ROOT);
	assert.strictEqual(limbo.findRoot('/nonexistent/x.b', '', {}), null);
	assert.strictEqual(limbo.findRoot('/nonexistent/x.b', '', { ROOT }), ROOT);
	assert.strictEqual(limbo.findRoot('/x.b', '/nonexistent', { ROOT }), null);
});

test('findCompiler names the host build, else limbo', () => {
	const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'limbo-root-'));
	try {
		assert.strictEqual(limbo.findCompiler(tmp, '', 'linux', 'x64'), 'limbo');
		assert.strictEqual(limbo.findCompiler(tmp, '', 'win32', 'x64'), 'limbo.exe');
		const bin = path.join(tmp, 'MacOSX', 'arm64', 'bin');
		fs.mkdirSync(bin, { recursive: true });
		fs.writeFileSync(path.join(bin, 'limbo'), '');
		assert.strictEqual(limbo.findCompiler(tmp, '', 'darwin', 'arm64'), path.join(bin, 'limbo'));
		assert.strictEqual(limbo.findCompiler(tmp, '/opt/limbo', 'darwin', 'arm64'), '/opt/limbo');
	} finally {
		fs.rmSync(tmp, { recursive: true, force: true });
	}
});

// The real compiler.
const compiler = process.env.LIMBO || limbo.findCompiler(ROOT, '');
const haveCompiler = path.isAbsolute(compiler) && fs.existsSync(compiler);
const skip = haveCompiler ? false : 'no native limbo built in this tree (set LIMBO)';

function scratch() {
	return fs.mkdtempSync(path.join(os.tmpdir(), 'limbo-vscode-test-'));
}

const GOOD = `implement Hello;
include "sys.m";
	sys: Sys;
include "draw.m";
Hello: module { init: fn(nil: ref Draw->Context, nil: list of string); };
init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	sys->print("hello\\n");
}
`;

test('check: a good file has nothing to say', { skip }, async () => {
	const dir = scratch();
	try {
		const file = path.join(dir, 'hello.b');
		const r = await limbo.check({ file, text: GOOD, compiler, root: ROOT });
		assert.deepStrictEqual(r.diags, []);
		assert.deepStrictEqual(fs.readdirSync(dir), [], 'nothing written beside the file');
	} finally {
		fs.rmSync(dir, { recursive: true, force: true });
	}
});

test('check: errors in the unsaved text, named by the real file', { skip }, async () => {
	const dir = scratch();
	try {
		const file = path.join(dir, 'hello.b');
		fs.writeFileSync(file, GOOD);
		const text = GOOD.replace('sys->print', 'sys->prnt').replace('sys = load', 'x: int = "s";\n\tsys = load');
		const r = await limbo.check({ file, text, compiler, root: ROOT });
		assert.strictEqual(r.diags.length, 2, JSON.stringify(r));
		assert.ok(r.diags.every((d) => d.file === file));
		assert.deepStrictEqual(r.diags.map((d) => d.line), [8, 10]);
		assert.match(r.diags[1].message, /'prnt' is not a member/);
	} finally {
		fs.rmSync(dir, { recursive: true, force: true });
	}
});

test('check: an error in an included file, with the include that led there', { skip }, async () => {
	const dir = scratch();
	try {
		fs.writeFileSync(path.join(dir, 'm.m'), 'M: module {\n\tf: fn(): int\n};\n');
		const file = path.join(dir, 'y.b');
		const r = await limbo.check({ file, text: 'implement Y;\ninclude "m.m";\nY: module {};\n', compiler, root: ROOT });
		assert.strictEqual(r.diags.length, 1, JSON.stringify(r));
		assert.strictEqual(r.diags[0].file, path.join(dir, 'm.m'));
		assert.strictEqual(r.diags[0].line, 3);
		assert.deepStrictEqual(r.diags[0].chain, [{ file, line: 2 }]);
	} finally {
		fs.rmSync(dir, { recursive: true, force: true });
	}
});

test('check: a module file alone, without its includer\'s modules', { skip }, async () => {
	const dir = scratch();
	try {
		const file = path.join(dir, 'w.m');
		const ok = 'W: module {\n\tPATH: con "/dis/w.dis";\n\tinit: fn(ctxt: ref Draw->Context, s: ref Sys->FD);\n};\n';
		let r = await limbo.check({ file, text: ok, compiler, root: ROOT });
		assert.deepStrictEqual(r.diags, [], 'Draw and Sys not declared is not reported');
		r = await limbo.check({ file, text: ok.replace('fn(ctxt', 'fn(: ctxt'), compiler, root: ROOT });
		assert.ok(r.diags.length >= 1, JSON.stringify(r));
		assert.ok(r.diags.every((d) => d.file === file && d.line === 3), JSON.stringify(r));
		assert.match(r.diags[0].message, /^near ` : ` : syntax error/);
	} finally {
		fs.rmSync(dir, { recursive: true, force: true });
	}
});

test('check: every module interface in the tree is clean', { skip }, async () => {
	const dir = path.join(ROOT, 'module');
	const bad = [];
	for (const f of fs.readdirSync(dir).filter((f) => f.endsWith('.m') && f !== 'runt.m')) {
		const file = path.join(dir, f);
		const r = await limbo.check({ file, text: fs.readFileSync(file, 'utf8'), compiler, root: ROOT });
		if (r.diags.some((d) => d.severity === 'error'))
			bad.push(f + ': ' + r.diags[0].message);
	}
	assert.deepStrictEqual(bad, []);
});

test('check: no compiler is said, not thrown', async () => {
	const r = await limbo.check({ file: path.join(os.tmpdir(), 'x.b'), text: GOOD, compiler: '/nonexistent/limbo', root: ROOT });
	assert.strictEqual(r.missing, true);
});
