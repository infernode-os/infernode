'use strict';
// The parts of the extension that do not need VS Code: finding the
// tree and its compiler, running the compiler, and reading what it says.
// test/limbo.test.js runs them under plain node.

const fs = require('fs');
const os = require('os');
const path = require('path');
const cp = require('child_process');

// Directory names the build uses for the host ($SYSHOST/$OBJTYPE in mkconfig).
const HOSTDIR = {
	darwin: 'MacOSX', linux: 'Linux', win32: 'Nt', freebsd: 'FreeBSD',
	openbsd: 'OpenBSD', netbsd: 'NetBSD', sunos: 'Solaris',
};
const ARCHDIR = { x64: 'amd64', arm64: 'arm64', riscv64: 'riscv64', ia32: '386' };

function isRoot(dir) {
	return dir && fs.existsSync(path.join(dir, 'module', 'sys.m'));
}

// The Inferno root: the setting, else $ROOT, else the nearest directory
// above the file that holds module/sys.m.
function findRoot(file, setting, env) {
	if (setting)
		return isRoot(setting) ? path.resolve(setting) : null;
	if (env && env.ROOT && isRoot(env.ROOT))
		return path.resolve(env.ROOT);
	if (!file)
		return null;
	let dir = path.dirname(path.resolve(file));
	for (;;) {
		if (isRoot(dir))
			return dir;
		const up = path.dirname(dir);
		if (up === dir)
			return null;
		dir = up;
	}
}

// The native compiler: the setting, else the one the tree's build made
// for this host, else `limbo` on PATH. Never dis/limbo.dis (see CLAUDE.md).
function findCompiler(root, setting, platform, arch) {
	if (setting)
		return setting;
	platform = platform || process.platform;
	arch = arch || process.arch;
	const exe = platform === 'win32' ? 'limbo.exe' : 'limbo';
	if (root && HOSTDIR[platform] && ARCHDIR[arch]) {
		const p = path.join(root, HOSTDIR[platform], ARCHDIR[arch], 'bin', exe);
		if (fs.existsSync(p))
			return p;
	}
	return exe;
}

// Does this text look like Limbo? Used for .m files, which other
// languages claim too.
function looksLikeLimbo(text) {
	const head = text.slice(0, 8192);
	return /^\s*implement\s+[A-Za-z_]\w*\s*;/m.test(head) ||
		/^\s*[A-Za-z_]\w*\s*:\s*module\b/m.test(head);
}

const LOCATION = /^(.+?):(\d+)(?: \[ [^\]]* \])?: /;
const CHAINED = /^([^\s:]+\.[bm]):(\d+)(?: \[ [^\]]* \])?: /;

// One line of the compiler's stderr: "file:line: message",
// "file:line: warning: message", or for an error in an included file
// "inc.m:3: main.b:2: message" (where, then the include that led there).
function parseLine(line) {
	const m = LOCATION.exec(line);
	if (!m)
		return null;
	const d = { file: m[1], line: parseInt(m[2], 10), chain: [], severity: 'error' };
	let rest = line.slice(m[0].length);
	let c;
	while ((c = CHAINED.exec(rest)) !== null) {
		d.chain.push({ file: c[1], line: parseInt(c[2], 10) });
		rest = rest.slice(c[0].length);
	}
	if (rest.startsWith('warning: ')) {
		d.severity = 'warning';
		rest = rest.slice('warning: '.length);
	}
	d.message = rest;
	return d;
}

function parseOutput(text) {
	const diags = [];
	const other = [];
	for (const line of text.split(/\r?\n/)) {
		if (line === '')
			continue;
		const d = parseLine(line);
		if (d)
			diags.push(d);
		else
			other.push(line);
	}
	return { diags, other };
}

// The columns a diagnostic should underline on its line: the token a
// syntax error was "near", else the first name it quotes, else the line
// without its indentation.
function columns(message, text) {
	let m = /^near ` (.*?) ` :/.exec(message);
	if (m && m[1] !== 'EOF') {
		const i = text.indexOf(m[1]);
		if (i >= 0)
			return [i, i + m[1].length];
	}
	const re = /'([^']+)'/g;
	while ((m = re.exec(message)) !== null) {
		const i = wordIndex(text, m[1]);
		if (i >= 0)
			return [i, i + m[1].length];
	}
	const start = text.length - text.trimStart().length;
	const end = text.trimEnd().length;
	return end > start ? [start, end] : [0, text.length];
}

function wordIndex(text, word) {
	const esc = word.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
	const m = new RegExp('(^|[^A-Za-z0-9_])(' + esc + ')(?![A-Za-z0-9_])').exec(text);
	return m ? m.index + m[1].length : text.indexOf(word);
}

// Compile `text` as if it were `file`, without touching the file or
// writing a .dis anywhere the runtime looks. Resolves with the parsed
// diagnostics, each with `file` mapped back to a real path.
//
// A .m file is compiled through a wrapper that includes it. On its own
// it has no implementation module, and it may name modules its includer
// is expected to have included first, so "X is not declared" is not
// reported for it.
function check(opts) {
	const { file, text, compiler, root, includes = [], warnings = true, timeout = 20000 } = opts;
	const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'limbo-check-'));
	const base = path.basename(file);
	const src = path.join(tmp, base);
	fs.writeFileSync(src, text);
	const isModule = /\.m$/.test(base);
	let target = src;
	if (isModule) {
		target = path.join(tmp, 'LimboCheck_.b');
		fs.writeFileSync(target, 'implement LimboCheck_;\ninclude "' + src.replace(/\\/g, '/') + '";\nLimboCheck_: module {};\n');
	}
	const dir = path.dirname(path.resolve(file));
	const args = ['-e'];
	if (warnings)
		args.push('-w');
	args.push('-I' + dir);
	for (const inc of includes)
		args.push('-I' + inc);
	if (root)
		args.push('-I' + path.join(root, 'module'));
	args.push('-o', path.join(tmp, 'out.dis'), target);

	return new Promise((resolve) => {
		const child = cp.execFile(compiler, args, { cwd: dir, timeout, windowsHide: true },
			(err, stdout, stderr) => {
				fs.rmSync(tmp, { recursive: true, force: true });
				if (err && err.code === 'ENOENT') {
					resolve({ missing: true, diags: [], other: [] });
					return;
				}
				const out = parseOutput(String(stderr) + String(stdout));
				const searched = [dir, ...includes, ...(root ? [path.join(root, 'module')] : [])];
				const real = (f) => {
					if (f === src || f === target || path.basename(f) === base && path.dirname(f) === tmp)
						return path.resolve(file);
					if (path.isAbsolute(f))
						return f;
					for (const d of searched) {
						const p = path.join(d, f);
						if (fs.existsSync(p))
							return p;
					}
					return path.join(dir, f);
				};
				const diags = [];
				for (const d of out.diags) {
					d.file = real(d.file);
					d.chain = d.chain.map((c) => ({ file: real(c.file), line: c.line }))
						.filter((c) => !(isModule && c.file === real(target)));
					if (isModule && /\bis not declared$/.test(d.message))
						continue;
					diags.push(d);
				}
				resolve({
					diags, other: out.other,
					killed: Boolean(err && err.killed),
					status: err ? err.code : 0,
				});
			});
		child.on('error', () => {});
	});
}

module.exports = {
	findRoot, findCompiler, looksLikeLimbo, parseLine, parseOutput, columns, check,
	HOSTDIR, ARCHDIR,
};
