#!/bin/sh
# pages.sh EDIT.js OUT PAGES: run.js over a list of pages, three browsers at once (EDIT.js /dev/null: Chromium's own)
D=$(dirname "$0")
for k in 0 1 2; do
	(node "$D/run.js" "$1" "$2.$k" "${U:-http://127.0.0.1:8231}" $(awk "NR%3==$k" "$3") > "$2.log$k" 2>&1) &
done
wait; cat "$2.0" "$2.1" "$2.2" > "$2"; grep -h NORESULT "$2".log?; rm -f "$2".[012] "$2".log[012]
