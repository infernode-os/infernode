#!/bin/sh
#
# profile_venti_test.sh -- the login profile's venti stores: the audit
# log's and the snapshots', each on without the other.
#
# The profile is booted with neither, either and both turned on, twice on
# one home.  Each store answers where its feature is on and nowhere else;
# the first boot of a day makes the snapshot and the second none; with
# both on, the audit log has a record of it (the log is mounted first).
# The ports are fixed, so each boot has a network of its own.
#
set -e
. "$(dirname "$0")/common.sh"
set -u
cd "$ROOT"

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
for f in vacput ventisrv auditfs; do
	[ -f "dis/$f.dis" ] || { echo "SKIP: dis/$f.dis not built"; exit 77; }
done
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
cat > "$W/loup.py" <<'PY'
import fcntl, os, socket, struct, sys
s = socket.socket()
fcntl.ioctl(s, 0x8914, struct.pack('16sh14x', b'lo', 0x41))	# SIOCSIFFLAGS: up, running
s.close()
os.execvp(sys.argv[1], sys.argv[1:])
PY
NET=
for n in "unshare -n" "unshare -rn"; do
	if $n python3 "$W/loup.py" true 2>/dev/null; then NET="$n python3 $W/loup.py"; break; fi
done
[ -n "$NET" ] || { echo "SKIP: no network of its own to be had"; exit 77; }

cat > "$W/look.sh" <<'RC'
load std
a=/usr/inferno/audit; s=/usr/inferno/snapshots
fn up {vacput -a tcp!127.0.0.1!$1 /usr/inferno/lib >[2] /dev/null | grep -s '^vac:'}
fn await {	# port marker: up to 20 s where it should come
	n=0
	while {if {ftest -f $2} {if {up $1} {~ no yes} {! ~ $n 20}} {~ no yes}} {sleep 1; n=`{echo $n | awk '{print $1+1}'}}
}
await 17040 $a/on
await 17034 $s/on
n=0
while {if {ftest -f $s/on} {if {grep -s '^ok' $s/status >[2] /dev/null} {~ no yes} {! ~ $n 20}} {~ no yes}} {sleep 1; n=`{echo $n | awk '{print $1+1}'}}
sleep 1
for p in 17034 17040 {if {up $p} {echo R $p up} {echo R $p down}}
if {ftest -f $s/log} {echo R snapshots `{wc -l < $s/log}} {echo R snapshots none}
if {ftest -f $a/log} {echo R records `{grep 'snapshot archive .*trees=/usr,/lib/lucifer/theme,/lib/veltro score=vac:' $a/log | wc -l}} {echo R records none}
echo halt > '#c/sysctl'
RC

boots() {	# name marker...
	h=$W/$1; shift
	mkdir -p "$h/.infernode/usr/inferno"
	cp "$W/look.sh" "$h/look.sh"
	for m; do mkdir -p "$h/.infernode/usr/inferno/$m"; : > "$h/.infernode/usr/inferno/$m/on"; done
	for b in 1 2; do
		HOME=$h with_timeout 90 $NET "$EMU" -c1 -r"$ROOT" /dis/sh.dis -l -c "sh /n/local$h/look.sh" \
			</dev/null >"$h/log$b" 2>&1 || true
	done
}
boots none & boots audit audit & boots snap snapshots & boots both audit snapshots &
wait

rc=0
check() {	# what home expected
	for b in 1 2; do
		got=$(sed -n 's/^R //p' "$W/$2/log$b" | tr '\n' ' ')
		if [ "$got" = "$3 " ]; then echo "PASS: $1, boot $b"
		else echo "FAIL: $1, boot $b: $got"; cat "$W/$2/log$b"; rc=1; fi
	done
}
check "neither" none "17034 down 17040 down snapshots none records none"
check "the audit log alone" audit "17034 down 17040 up snapshots none records 0"
check "the snapshots alone" snap "17034 up 17040 down snapshots 1 records none"
check "both, and a record of the snapshot" both "17034 up 17040 up snapshots 1 records 1"
exit $rc
