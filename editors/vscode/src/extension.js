'use strict';
// Limbo for VS Code, from the InferNode project (https://infernode.io).
// Checks each Limbo file with the native compiler as it is edited and
// saved, and compiles a file to the path its module declares.

const vscode = require('vscode');
const path = require('path');
const fs = require('fs');
const limbo = require('./limbo');

let collection;
let output;
// For each checked document, the diagnostics it produced, by the file
// they belong to: a check of a.b can report errors in an included b.m.
const produced = new Map();   // source uri string -> Map(target uri string -> Diagnostic[])
const timers = new Map();
const running = new Map();    // source uri string -> generation
let warnedMissing = false;
let warnedRoot = false;

function config(uri) {
	return vscode.workspace.getConfiguration('limbo', uri);
}

function expand(p, uri) {
	if (!p)
		return p;
	const folder = uri && vscode.workspace.getWorkspaceFolder(uri);
	return p.replace(/\$\{workspaceFolder\}/g, folder ? folder.uri.fsPath : '')
		.replace(/^~(?=$|[\\/])/, require('os').homedir());
}

function settings(doc) {
	const c = config(doc.uri);
	const root = limbo.findRoot(doc.fileName, expand(c.get('root'), doc.uri), process.env);
	return {
		root,
		compiler: limbo.findCompiler(root, expand(c.get('compilerPath'), doc.uri)),
		includes: (c.get('includePaths') || []).map((p) => expand(p, doc.uri)),
		warnings: c.get('warnings'),
	};
}

function isLimbo(doc) {
	return doc.languageId === 'limbo' && doc.uri.scheme === 'file';
}

// .m is Objective-C, MATLAB and Mathematica too; take a .m file only
// when its text is Limbo.
async function sniff(doc) {
	if (doc.languageId === 'limbo' || doc.uri.scheme !== 'file')
		return;
	if (!/\.[bm]$/.test(doc.fileName))
		return;
	if (limbo.looksLikeLimbo(doc.getText()))
		await vscode.languages.setTextDocumentLanguage(doc, 'limbo');
}

function publish(source, byTarget) {
	const key = source.toString();
	const before = produced.get(key);
	if (byTarget)
		produced.set(key, byTarget);
	else
		produced.delete(key);
	const targets = new Set([...(before ? before.keys() : []), ...(byTarget ? byTarget.keys() : [])]);
	for (const t of targets) {
		const all = [];
		for (const m of produced.values())
			if (m.has(t))
				all.push(...m.get(t));
		collection.set(vscode.Uri.parse(t), all);
	}
}

function lineRange(lines, n, message) {
	const i = Math.max(0, Math.min(n - 1, lines.length - 1));
	const text = lines[i] || '';
	const [a, b] = limbo.columns(message, text);
	return new vscode.Range(i, a, i, b);
}

function linesOf(file, doc) {
	if (doc && path.resolve(file) === path.resolve(doc.fileName))
		return doc.getText().split(/\r?\n/);
	const open = vscode.workspace.textDocuments.find((d) => path.resolve(d.fileName) === path.resolve(file));
	if (open)
		return open.getText().split(/\r?\n/);
	try {
		return fs.readFileSync(file, 'utf8').split(/\r?\n/);
	} catch (e) {
		return [];
	}
}

async function check(doc) {
	if (!isLimbo(doc))
		return;
	const key = doc.uri.toString();
	const gen = (running.get(key) || 0) + 1;
	running.set(key, gen);
	const s = settings(doc);
	if (!s.root && !warnedRoot && !config(doc.uri).get('root')) {
		warnedRoot = true;
		output.appendLine('No Inferno root found above ' + doc.fileName +
			' (a directory holding module/sys.m); system includes such as "sys.m" will not be found. Set limbo.root.');
	}
	const r = await limbo.check({
		file: doc.fileName, text: doc.getText(), compiler: s.compiler,
		root: s.root, includes: s.includes, warnings: s.warnings,
	});
	if (running.get(key) !== gen || doc.isClosed)
		return;
	if (r.missing) {
		publish(doc.uri, null);
		if (!warnedMissing) {
			warnedMissing = true;
			const pick = await vscode.window.showWarningMessage(
				'Limbo: no compiler found (' + s.compiler + '). Build InferNode\'s native tools, or set limbo.compilerPath.',
				'Open Settings', 'How to build');
			if (pick === 'Open Settings')
				vscode.commands.executeCommand('workbench.action.openSettings', 'limbo.compilerPath');
			else if (pick === 'How to build')
				vscode.env.openExternal(vscode.Uri.parse('https://github.com/infernode-os/infernode/blob/master/QUICKSTART.md'));
		}
		return;
	}
	for (const l of r.other)
		output.appendLine(l);
	if (r.killed)
		output.appendLine('limbo timed out on ' + doc.fileName);

	const byTarget = new Map();
	const add = (file, diag) => {
		const t = vscode.Uri.file(file).toString();
		if (!byTarget.has(t))
			byTarget.set(t, []);
		byTarget.get(t).push(diag);
	};
	const self = path.resolve(doc.fileName);
	for (const d of r.diags) {
		const sev = d.severity === 'warning' ? vscode.DiagnosticSeverity.Warning : vscode.DiagnosticSeverity.Error;
		const where = new vscode.Diagnostic(lineRange(linesOf(d.file, doc), d.line, d.message), d.message, sev);
		where.source = 'limbo';
		add(d.file, where);
		if (path.resolve(d.file) !== self) {
			// An error in an included file: say so at the include in this one.
			const inc = d.chain.find((c) => path.resolve(c.file) === self);
			const line = inc ? inc.line : 1;
			const here = new vscode.Diagnostic(
				lineRange(linesOf(self, doc), line, ''),
				'in ' + path.basename(d.file) + ':' + d.line + ': ' + d.message, sev);
			here.source = 'limbo';
			here.relatedInformation = [new vscode.DiagnosticRelatedInformation(
				new vscode.Location(vscode.Uri.file(d.file), where.range), d.message)];
			add(self, here);
		}
	}
	if (!byTarget.has(doc.uri.toString()))
		byTarget.set(doc.uri.toString(), []);
	publish(doc.uri, byTarget);
}

function schedule(doc, delay) {
	if (!isLimbo(doc))
		return;
	const key = doc.uri.toString();
	clearTimeout(timers.get(key));
	timers.set(key, setTimeout(() => {
		timers.delete(key);
		check(doc).catch((e) => output.appendLine(String(e && e.stack || e)));
	}, delay));
}

// Compile the file to the path its module's PATH constant names, as
// tools/compile-limbo.sh does, in a task whose errors land in Problems.
async function compileInstall() {
	const ed = vscode.window.activeTextEditor;
	if (!ed || !isLimbo(ed.document)) {
		vscode.window.showInformationMessage('Limbo: open a .b file first.');
		return;
	}
	const doc = ed.document;
	if (doc.isDirty)
		await doc.save();
	const s = settings(doc);
	if (!s.root) {
		vscode.window.showWarningMessage('Limbo: no Inferno root found; set limbo.root.');
		return;
	}
	const script = path.join(s.root, 'tools', 'compile-limbo.sh');
	if (!fs.existsSync(script)) {
		vscode.window.showWarningMessage('Limbo: ' + script + ' not found; this command needs an InferNode tree.');
		return;
	}
	const rel = path.relative(s.root, doc.fileName);
	const task = new vscode.Task(
		{ type: 'limbo', command: 'install', file: rel },
		vscode.workspace.getWorkspaceFolder(doc.uri) || vscode.TaskScope.Workspace,
		'install ' + path.basename(doc.fileName), 'limbo',
		new vscode.ProcessExecution('bash', [script, rel], { cwd: s.root, env: { ROOT: s.root } }),
		['$limbo']);
	vscode.tasks.executeTask(task);
}

function activate(context) {
	collection = vscode.languages.createDiagnosticCollection('limbo');
	output = vscode.window.createOutputChannel('Limbo');
	context.subscriptions.push(collection, output);

	const delay = () => config().get('checkDelay');
	context.subscriptions.push(
		vscode.workspace.onDidOpenTextDocument(async (doc) => {
			await sniff(doc);
			if (config(doc.uri).get('check') !== 'off')
				schedule(doc, 0);
		}),
		vscode.workspace.onDidChangeTextDocument((e) => {
			if (config(e.document.uri).get('check') === 'onType')
				schedule(e.document, delay());
		}),
		vscode.workspace.onDidSaveTextDocument((doc) => {
			if (config(doc.uri).get('check') !== 'off')
				schedule(doc, 0);
		}),
		vscode.workspace.onDidCloseTextDocument((doc) => {
			const key = doc.uri.toString();
			clearTimeout(timers.get(key));
			timers.delete(key);
			running.delete(key);
			publish(doc.uri, null);
		}),
		vscode.workspace.onDidChangeConfiguration((e) => {
			if (e.affectsConfiguration('limbo')) {
				warnedMissing = false;
				vscode.workspace.textDocuments.forEach((d) => schedule(d, 0));
			}
		}),
		vscode.commands.registerCommand('limbo.check', () => {
			const ed = vscode.window.activeTextEditor;
			if (ed)
				schedule(ed.document, 0);
		}),
		vscode.commands.registerCommand('limbo.compileInstall', compileInstall),
		vscode.commands.registerCommand('limbo.showOutput', () => output.show()),
	);

	for (const doc of vscode.workspace.textDocuments) {
		sniff(doc).then(() => {
			if (config(doc.uri).get('check') !== 'off')
				schedule(doc, 0);
		});
	}
}

function deactivate() {
	for (const t of timers.values())
		clearTimeout(t);
}

module.exports = { activate, deactivate };
