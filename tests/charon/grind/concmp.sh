#!/bin/sh
# concmp.sh FILE.html [WAIT]: a page's console here and in Chromium, the
# lines that differ side by side: a question of what a page's script is
# told, put to both at once.  WAIT is how long to stay, in ms (3000)
. "$(dirname "$0")/env.sh"
f=$1 w=${2:-3000}
cp "$f" "$G/concmp.html"
timeout 120 "$ROOT/emu/$SYSHOST/o.emu" -c1 -pheap=1024m -pmain=1024m -r"$ROOT" /dis/sh.dis -c "/dis/tests/js/jspage.dis -f same -w $w file:///tmp/grind/concmp.html; echo halt > '#c/sysctl'" 2>&1 |
	sed -n 's/^js: [^ ]* //p' >"$G/concmp.here"
node -e '
const {chromium} = require("playwright");
(async () => {
	const b = await chromium.launch(), p = await b.newPage();
	p.on("console", (m) => console.log(m.text()));
	p.on("pageerror", (e) => console.log("ERR", e.message));
	await p.goto("file://" + process.argv[1]);
	await p.waitForTimeout(+process.argv[2]);
	await b.close();
})()' "$G/concmp.html" "$w" >"$G/concmp.chromium"
echo "lines: $(wc -l <"$G/concmp.here") here, $(wc -l <"$G/concmp.chromium") in Chromium"
diff -y -W "${COLS:-170}" --suppress-common-lines "$G/concmp.here" "$G/concmp.chromium"
