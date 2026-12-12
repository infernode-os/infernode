#!/bin/sh
#
# tests/host/wifijoin_restart_test.sh
#
# os/init's Wi-Fi join starts another supplicant when the last one has
# exited, held by reading the source (osinit runs only on a board).
#
# wifijoin() gives ip/wpa three tries, then waits on keyed() for good.
# wpa exits when a join is refused outright or the network is not there
# (wpa(8)), so the wait was for a supplicant that had gone:
#
#   a Pi 5, 2026-12-01   the router timed out the first auth; each of
#                        the three supplicants exited, and the board
#                        had no Wi-Fi until it was rebooted
#   a Pi 4, 2026-12-07   its card named a network that had gone:
#                        "wpa: auth: ether4330: network not found",
#                        and no wpa running at all
#
# With the restart, the same Pi 4 started a new supplicant every half
# minute or so after its three tries, and with the home network on its
# card joined at once (#1390, #1411). What is held here:
#
#   - the wait after the three tries starts wparun again when the last
#     supplicant is not running, and takes the new one's pid
#   - it looks at the pid of the last try's supplicant: the tries assign
#     the pid the wait reads (a pid declared inside the loop, as before,
#     is not the one the wait can see)
#   - it gives a supplicant three looks (30 s) before calling it gone
#   - running() asks /prog/<pid>/status
#   - #1407's stand-down, when another join has the radio, is still
#     looked at in the wait, before a restart
#
# Usage: tests/host/wifijoin_restart_test.sh [osinit.b]
# (the file defaults to the tree's os/init/osinit.b; give an older
# revision's to see it fail). Needs python3. No emulator needed.
#

. "$(dirname "$0")/common.sh"

SRC=${1:-$ROOT/os/init/osinit.b}
command -v python3 >/dev/null 2>&1 || { echo "SKIP: no python3"; exit 77; }
[ -f "$SRC" ] || { echo "FAIL: no $SRC"; exit 1; }

python3 - "$SRC" <<'EOF'
import re, sys

src = open(sys.argv[1]).read()
failed = 0
def check(ok, what):
    global failed
    print(("PASS: " if ok else "FAIL: ") + what)
    if not ok:
        failed = 1

def body(name):
    """a function's text, from its name at a line's start to the brace closing it"""
    m = re.search(r'^' + re.escape(name) + r'\(.*?\)\s*(?::[^\n{]*)?\n\{', src, re.M)
    if not m:
        return None
    i = src.index('{', m.end() - 1)
    depth = 0
    for j in range(i, len(src)):
        if src[j] == '{':
            depth += 1
        elif src[j] == '}':
            depth -= 1
            if depth == 0:
                return src[i:j + 1]
    return None

def code(t):
    """without comments"""
    return '\n'.join(l.split('#', 1)[0] for l in t.splitlines())

wj = body('wifijoin')
check(wj is not None, "wifijoin() is found in " + sys.argv[1])
if wj is None:
    sys.exit(1)
wj = code(wj)

# the tries and the wait after them
tries = re.search(r'for\s*\(\s*try\s*:=\s*0;.*?\n\t\}', wj, re.S)
check(tries is not None, "the three tries are found")
k = wj.find('did not authenticate yet')
check(k >= 0, "the wait after the three tries is found")
if tries is None or k < 0:
    sys.exit(1)
w = re.search(r'while\s*\(\s*!keyed\(\)\s*\)\s*\{(.*?)\n\t\t\}', wj[k:], re.S)
check(w is not None, "the wait is a loop on keyed() with a body")
wait = w.group(1) if w else ''

check(re.search(r'\bpid\s*=\s*<-\s*pids\s*;', tries.group(0)) is not None and
      re.search(r'\bpid\s*:=\s*<-\s*pids', tries.group(0)) is None,
      "each try's pid is assigned to the pid the wait reads (not declared inside the loop)")
check(re.search(r'\bpid\s*:=\s*0\s*;', wj[:tries.start()]) is not None,
      "that pid is declared before the tries")
r = re.search(r'if\s*\(\s*!\s*running\s*\(\s*pid\s*\)\s*&&\s*\+\+\s*gone\s*>=\s*3\s*\)\s*\{(.*?)\}', wait, re.S)
check(r is not None, "the wait looks whether the last supplicant is running, three looks before it is gone")
if r:
    restart = r.group(1)
    check('spawn wparun(' in restart, "a supplicant that has gone is started again (spawn wparun)")
    check(re.search(r'\bpid\s*=\s*<-\s*pids\s*;', restart) is not None, "and the new one's pid is the one looked at next")
    check(re.search(r'\bgone\s*=\s*0\s*;', restart) is not None, "and its looks start again from none")
check('sys->sleep(10*1000)' in wait.replace(' ', ''), "the looks are 10 s apart")
sd = wait.find('stooddown(essid)')
check(sd >= 0 and (r is None or sd < r.start()), "another join holding the radio is still stood down for, before a restart")

rn = body('running')
check(rn is not None and '"/prog/"' in rn and 'status' in rn and 'stat(' in rn,
      "running() asks /prog/<pid>/status")

print("wifijoin_restart_test: " + ("PASS" if not failed else "FAIL"))
sys.exit(failed)
EOF
