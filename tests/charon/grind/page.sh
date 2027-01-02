#!/bin/sh
# page.sh PATH [WAIT [FRAMESCRIPTS]]: one page of serve.py's, its console and
# the faults it raises; WAIT is how long to stay, in ms (5000)
. "$(dirname "$0")/env.sh"
timeout "${T:-90}" "$ROOT/emu/$SYSHOST/o.emu" -c1 -E -pheap=1024m -pmain=1024m -pimage=512m -r"$ROOT" /dis/sh.dis -c "ndb/cs; webfs /mnt/web; /dis/tests/js/jspage.dis -f ${3:-off} -w ${2:-5000} 'http://127.0.0.1:$(cat "$G/port")/$1'" 2>&1 | sed 's/^js: http:[^ ]*: //'
