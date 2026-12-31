#!/bin/sh
#
# tests/host/cpu_devices_test.sh
#
# What of the viewer's /dev a node has in a default cpu(1) or rcmd(1)
# session (#1356; lenddev(2)).  It had all of it: a program on the node
# copied the viewer's screen, read keys typed to other programs, wrote
# keys, read the snarf buffer, wrote to the host's terminal and halted
# the viewer through /dev/sysctl.
#
# One emulator is both ends, with keys made for the test; rstyxd puts the
# caller's /dev over an empty one, so what a session sees there is what it
# was lent.  tests/cpu_devices/node.rc is the node's side: the files there
# are exactly those lent, each of the others is refused, what is lent to
# be read is not written, and the console works both ways.
#
# With a display (the SDL emulator): a screen nothing else is on is lent,
# with its pointer and keyboard (REMOTE-DESKTOP 3a), and is not while a
# program draws on it: another node's desktop, or this machine's wm/wm.
#
. "$(dirname "$0")/common.sh"
set -u
[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
for f in cpu.dis rcmd.dis lib/lenddev.dis auxi/rstyxd.dis; do
	[ -f "$ROOT/dis/$f" ] || { echo "SKIP: dis/$f not built"; exit 77; }
done

W="$ROOT/tmp/cpu_devices.$$"
E=/tmp/cpu_devices.$$
mkdir -p "$W/usr"
trap 'rm -rf "$W"' EXIT HUP INT TERM
PORT=$(freeport)

cat > "$W/setup.rc" <<EOF
load std
user=\`{cat /dev/user}
mkdir -p $E/usr/\$user/keyring
bind -b $E/usr /usr
auth/createsignerkey -f /usr/\$user/keyring/signer \$user-signer
auth/mkauthinfo -k 'key=signer' \$user /usr/\$user/keyring/default
listen -R 100 'tcp!*!$PORT' auxi/rstyxd &
sleep 2
EOF

cat > "$W/console.rc" <<EOF
run $E/setup.rc
echo IN cpu
cpu 'tcp!127.0.0.1!$PORT' sh /tests/cpu_devices/node.rc
echo IN rcmd
rcmd 'tcp!127.0.0.1!$PORT' sh /tests/cpu_devices/node.rc
echo IN granted
mkdir -p $E/x/dev
bind /dev $E/x/dev
cpu -e $E/x 'tcp!127.0.0.1!$PORT' ls /dev/sysctl
sleep 2
echo IN after
ps
echo IN end
echo TEST-DONE
echo halt > /dev/sysctl
EOF

# A session writes on the viewer's console, not on cpu's output: each line
# is labelled with the session it came in ("IN name" says which begins).
label() { awk '/^IN / { k = $2 ": "; next } { print k $0 }'; }
echo typed-line > "$W/typed"

fail=0
pass() { echo "PASS: $1"; }
bad() { echo "FAIL: $1"; fail=1; }
has() { if grep -aq "^$2\$" "$W/$3"; then pass "$1"; else bad "$1"; fi; }

with_timeout 90 "$EMU" -c1 -r"$ROOT" /dis/sh.dis "$E/console.rc" 2>&1 < "$W/typed" | label > "$W/console.log"
for c in cpu rcmd; do
	n=$(grep -ac "^$c: OPEN " "$W/console.log")
	if grep -aq "^$c: NODE-DONE\$" "$W/console.log" && [ "$n" = 0 ]; then
		pass "$c: none of the viewer's other devices is reached ($(grep -ac "^$c: SHUT " "$W/console.log") tried)"
	else
		bad "$c: reached $(grep -a "^$c: OPEN " "$W/console.log" | sed 's/.*OPEN //' | tr '\n' ' ')"
	fi
	got=$(sed -n "s/^$c: DEV //p" "$W/console.log" | sort | tr '\n' ' ')
	extra=
	for d in $got; do
		case " cons consctl null time msec user hostowner sysname random notquiterandom draw pointer cursor keyboard keyboards fingers wmsize " in
		*" $d "*) ;;
		*) extra="$extra $d" ;;
		esac
	done
	case " $got" in
	*" cons "*) [ -z "$extra" ] && pass "$c: /dev is what lenddev(2) names: $got" || bad "$c: /dev has more:$extra" ;;
	*) bad "$c: /dev has no cons: $got" ;;
	esac
	has "$c: the time is read there" "$c: TIME-READ" console.log
	has "$c: a file lent to be read is not written" "$c: TIME-REFUSED" console.log
	has "$c: nor its mode changed" "$c: MODE-REFUSED" console.log
	has "$c: /dev/null takes what is written" "$c: NULL-WRITTEN" console.log
done
has "cpu: the node reads the viewer's console" "cpu: READ typed-line" console.log
has "-e still grants what is named" "granted: /dev/sysctl" console.log
if grep -aq '^after: ' "$W/console.log" && ! grep -aqi '^after: .*\(memfs\|lenddev\|cpu\[\|rcmd\)' "$W/console.log"; then
	pass "nothing of a session's tree is left running"
else
	bad "left running: $(grep -ai '^after: .*\(memfs\|lenddev\|cpu\|rcmd\)' "$W/console.log" | head -3)"
fi
if ls -d "$ROOT"/tmp/cpu-export-* "$ROOT"/tmp/rcmd-export-* "$ROOT"/tmp/lent >/dev/null 2>&1; then
	bad "a session's tree is on the host's disk"
else
	pass "a session's tree is not on the host's disk"
fi
has "the console half ran to its end" "end: TEST-DONE" console.log

#
# With a display.
#
cat > "$W/screen.rc" <<EOF
run $E/setup.rc
echo IN free
cpu 'tcp!127.0.0.1!$PORT' ls /dev
# the node's desktop on it (REMOTE-DESKTOP 3a), and meanwhile another node
cpu 'tcp!127.0.0.1!$PORT' wm/wm wm/clock &
sleep 6
echo IN drawn
ls /dev/draw
echo IN busy
cpu 'tcp!127.0.0.1!$PORT' ls /dev
echo IN end
echo TEST-DONE
echo halt > '#c/sysctl'
EOF
cat > "$W/wm.rc" <<EOF
run $E/setup.rc
echo IN wm
wm/wm sh $E/inside.rc
EOF
cat > "$W/inside.rc" <<EOF
load std
cpu 'tcp!127.0.0.1!$PORT' ls /dev > '#c/hoststdout'
echo IN end > '#c/hoststdout'
echo TEST-DONE > '#c/hoststdout'
echo halt > '#c/sysctl'
EOF
SDL_VIDEODRIVER=dummy with_timeout 90 "$EMU" -c1 -g800x600 -r"$ROOT" /dis/sh.dis "$E/screen.rc" 2>&1 < /dev/null | label > "$W/screen.log"
SDL_VIDEODRIVER=dummy with_timeout 90 "$EMU" -c1 -g800x600 -r"$ROOT" /dis/sh.dis "$E/wm.rc" 2>&1 < /dev/null | label >> "$W/screen.log"
if ! grep -aq '^end: TEST-DONE$' "$W/screen.log" && ! grep -aq '^free: /dev/draw$' "$W/screen.log"; then
	echo "SKIP: the display half: no display in this emulator"
else
	for d in draw pointer keyboard; do
		has "a screen with nothing on it is lent: $d" "free: /dev/$d" screen.log
	done
	if grep -aq '^free: /dev/\(sysctl\|kbdin\|snarf\|screen\|hoststdout\)$' "$W/screen.log"; then
		bad "and more with it"
	else
		pass "and nothing else with it"
	fi
	if grep -aq '^drawn: /dev/draw/[0-9]' "$W/screen.log"; then
		pass "the node's window manager and a program draw on it"
	else
		bad "the node's window manager does not draw on it"
	fi
	for w in "busy:while a node's desktop is on it" "wm:from a window of wm/wm"; do
		k=${w%%:*}
		if ! grep -aq "^$k: /dev/cons\$" "$W/screen.log"; then
			bad "${w#*:}: the session did not run"
		elif grep -aq "^$k: /dev/\(draw\|pointer\|keyboard\)\$" "$W/screen.log"; then
			bad "${w#*:} the whole screen is lent"
		else
			pass "${w#*:} the console is lent and the screen is not"
		fi
	done
fi
[ $fail = 0 ] || { grep -av fsqid "$W/console.log" | tail -40; grep -av fsqid "$W/screen.log" | tail -20; }
exit $fail
