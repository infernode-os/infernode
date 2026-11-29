#!/bin/sh
#
# vscode_limbo_test.sh -- the VS Code extension (editors/vscode) against
# the tree's own compiler
#
# The extension's VS Code-free half (src/limbo.js) under node's test
# runner: the compiler's output read (plain, warnings, an error in an
# included file, a Windows path), the columns an error underlines, .m
# files told apart from Objective-C and MATLAB, the root and compiler
# found; and with the native limbo built, unsaved text checked and its
# errors named by the real file with nothing written beside it, an
# included file's error with the include that led there, a .m file
# checked alone, and every module interface in module/ clean. The grammar
# is JSON that parses. No emulator needed; skips without node.
#
set -u
ROOT="${ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}"
ROOT="$(cd "$ROOT" && pwd)"
E="$ROOT/editors/vscode"
command -v node >/dev/null 2>&1 || { echo "vscode_limbo_test: SKIP (no node)"; exit 77; }

fails=0
for f in package.json language-configuration.json syntaxes/limbo.tmLanguage.json snippets/limbo.json; do
	if node -e 'JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"))' "$E/$f"; then
		echo "PASS: $f parses"
	else
		echo "FAIL: $f does not parse"; fails=$((fails+1))
	fi
done

if (cd "$E" && ROOT="$ROOT" node --test test/*.test.js); then
	echo "PASS: node --test"
else
	echo "FAIL: node --test"; fails=$((fails+1))
fi

[ "$fails" -eq 0 ] || { echo "vscode_limbo_test: $fails failed"; exit 1; }
echo "vscode_limbo_test: ok"
