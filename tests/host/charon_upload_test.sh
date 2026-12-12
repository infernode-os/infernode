#!/bin/sh
#
# charon_upload_test.sh - a file input given a file in charon(1)'s
# files: the person lends files at /n/upload in the browser's name
# space, and a file input is set to one by its name there and nothing
# else (tests/host/charon_upload/site.py saves each part it is sent).
#
# Refused, each saying why: a name with a slash (../x, a/b), .., a
# #-name, a directory, a file that is not there.  Taken: a file of all
# 256 byte values, listed in forms by its name, shown in the approval
# request as from /n/upload, and sent byte for byte with its name and a
# type by its extension; the other field beside it.  A file chosen and
# then removed: the form is not sent, saying why.  The choice goes with
# the page: after another page is opened and the form opened again, the
# input is empty.
#
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: emu not found at $EMU"; exit 77; }
[ -f "$ROOT/dis/wm/charon.dis" ] || { echo "SKIP: dis/wm/charon.dis not built"; exit 77; }
command -v python3 >/dev/null || { echo "SKIP: no python3"; exit 77; }

NAME="charon_upload.$$"
W="$ROOT/tmp/$NAME"
T=/tmp/$NAME
mkdir -p "$W/n/upload/sub" "$W/out" || exit 1
epid= spid=
cleanup() {
	[ -n "$epid" ] && { kill -9 "$epid" 2>/dev/null; wait "$epid" 2>/dev/null; }
	[ -n "$spid" ] && kill "$spid" 2>/dev/null
	[ -n "${KEEP:-}" ] || rm -rf "$W"
}
trap cleanup EXIT INT TERM

python3 -c 'import sys; sys.stdout.buffer.write(bytes(range(256)) * 3)' > "$W/n/upload/all.png"
echo gone > "$W/n/upload/gone.txt"
PORT=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
python3 -I "$ROOT/tests/host/charon_upload/site.py" "$PORT" "$W/out" &
spid=$!
i=0; until python3 -c "import socket; socket.create_connection(('127.0.0.1', $PORT), 1)" 2>/dev/null; do
	sleep 0.2; i=$((i+1)); [ $i -gt 50 ] && { echo "FAIL: the site did not start"; exit 1; }
done

U=http://127.0.0.1:$PORT/
cat > "$W/run.sh" <<INFERNO
load std
bind -a '#I' /net
ndb/cs
bind -b $T/n /n
wm/charon -h $U >[2] $T/charon.err &
for i in 1 2 3 4 5 6 7 8 9 10 { if {! ftest -e '#scharon/fs'} { sleep 1 } }
mount -A '#scharon/fs' /mnt/charon
for i in 1 2 3 4 5 6 7 8 9 10 { if {! grep -s ' file ' /mnt/charon/forms} { sleep 1 } }
f = \`{grep ' file ' /mnt/charon/forms}
n = \${index 2 \$f}
c = \`{grep ' text ' /mnt/charon/forms}
c = \${index 2 \$c}
for v in ../$NAME/x a/b .. '#U' sub missing.txt {
	echo '>' \$v >> $T/sets
	echo set \$n \$v > /mnt/charon/ctl >>[2] $T/sets
}
echo set \$c Receipt > /mnt/charon/ctl
echo set \$n all.png > /mnt/charon/ctl >>[2] $T/sets
cat /mnt/charon/forms > $T/forms
{echo submit 1 >[1=0]; cat} <> /mnt/charon/request > $T/request
echo submit 1 > /mnt/charon/ctl
for i in 1 2 3 4 5 6 7 8 9 10 { if {! grep -s sent /mnt/charon/title} { sleep 1 } }
cat /mnt/charon/title > $T/title
echo open $U > /mnt/charon/ctl
for i in 1 2 3 4 5 6 7 8 9 10 { if {! grep -s ' file ' /mnt/charon/forms} { sleep 1 } }
cat /mnt/charon/forms > $T/forms2
echo set \$n gone.txt > /mnt/charon/ctl
rm /n/upload/gone.txt
echo submit 1 > /mnt/charon/ctl >[2] $T/gone
touch $T/done
INFERNO

SDL_VIDEODRIVER=dummy "$EMU" -c1 -pheap=512m -pmain=512m -pimage=512m -r"$ROOT" sh "$T/run.sh" </dev/null >"$W/log" 2>&1 &
epid=$!
i=0; while [ ! -e "$W/done" ] && [ $i -lt 60 ]; do sleep 1; i=$((i+1)); done

fails=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; fails=$((fails+1)); }
[ -e "$W/done" ] || fail "the session did not finish in 60 s"

refused() {	# value, reason
	r=$(awk -v v="$1" '$1 == ">" {p = ($2 == v); next} p' "$W/sets" 2>/dev/null)
	case "$r" in
	*"$2"*) pass "$1 refused: $2" ;;
	*) fail "$1: '$r'" ;;
	esac
}
refused "../$NAME/x" "a file is named by its name in /n/upload alone"
refused a/b "a file is named by its name in /n/upload alone"
refused .. "a file is named by its name in /n/upload alone"
refused '#U' "a file is named by its name in /n/upload alone"
refused sub "sub is a directory"
refused missing.txt "no file missing.txt in /n/upload"
[ -z "$(awk '$1 == ">" {p = ($2 == "all.png"); next} p' "$W/sets")" ] && pass "all.png taken" || fail "all.png: $(cat "$W/sets")"
grep -q '^1 [0-9]* file doc all.png$' "$W/forms" && pass "forms lists the file by its name" || fail "forms: $(cat "$W/forms")"
grep -q '^field doc file all.png from /n/upload$' "$W/request" && pass "the approval request names the file and where it is from" ||
	fail "request: $(cat "$W/request")"
grep -qx sent "$W/title" && pass "the form was sent" || fail "title: $(cat "$W/title" 2>/dev/null)"
cmp -s "$W/out/doc" "$W/n/upload/all.png" && pass "the file arrived byte for byte (768 bytes, every value)" ||
	fail "the file sent: $(wc -c < "$W/out/doc" 2>/dev/null) bytes"
[ "$(cat "$W/out/doc.meta" 2>/dev/null)" = "all.png image/png" ] && pass "its name and type sent" || fail "meta: $(cat "$W/out/doc.meta" 2>/dev/null)"
[ "$(cat "$W/out/caption" 2>/dev/null)" = Receipt ] && pass "the other field sent beside it" || fail "caption: $(cat "$W/out/caption" 2>/dev/null)"
grep -q '^1 [0-9]* file doc $' "$W/forms2" && pass "another page: no file chosen" || fail "forms2: $(cat "$W/forms2")"
grep -q "form not sent: cannot open gone.txt" "$W/gone" && pass "a file removed after it was chosen: not sent, saying why" ||
	fail "gone: $(cat "$W/gone" 2>/dev/null)"

if [ $fails -eq 0 ]; then echo "charon_upload_test: all passed"; exit 0; fi
echo "charon_upload_test: $fails failed"
for f in sets log charon.err; do [ -s "$W/$f" ] && { echo "--- $f"; head -30 "$W/$f"; }; done
exit 1
