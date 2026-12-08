#!/bin/bash
#
# tests/host/charon_isolated_test.sh
#
# Charon network-isolated by its name space: what it can reach is what is
# bound when it starts, and a process that has given up its devices
# (pctl nodevs) cannot bind more.  The isolation is
#
#	pctl forkns
#	unmount /net		# the IP stack (#I), and cs with it
#	unmount /mnt/web	# a webfs started outside has the network
#	bind -b '#i' /dev	# the draw device: granted, not taken
#	pctl nodevs
#
# Not an air gap: the host keeps its network, and so does every other
# name space on it.  The isolation is logical, one name space's.
#
# The outside world is tests/host/charon_isolated/listener.py, an HTTP
# server on the host's loopback that records every connection.  One
# page, from this machine's disk, asks for it every way it can: a
# style sheet, a script, an image, a frame, fetch, XMLHttpRequest, a
# beacon (scripts on), and a refresh to it.  tests/charonisolated.b runs
# Charon's engine (browser.dis, with webfs started as wm/charon starts
# it) on the page and prints its title, text, errors and console.
#
#   1. No isolation: the page reaches the listener (the page would leak).
#   2. An isolation that removes /net but keeps a webfs mounted outside it:
#      it still reaches the listener, through that webfs.
#   3. The isolation: nothing reaches the listener; the page is shown, with
#      each outside request an error saying /net/tcp does not exist;
#      a file of this machine (a file2chan, so its read is seen) is
#      read; its scripts run and their requests fail; the refresh
#      ends on Charon's error page.  Inside it, binding #I, #C, #U*,
#      #scs and #scharon, and opening /net/tcp/clone, are refused.
#      wm/charon -h itself in the isolation: nothing reaches the listener,
#      the local file is read, and it says it could not post its files
#      (#scharon is refused there as #scs is, so an isolated Charon is
#      driven from inside its isolation, not through /mnt/charon).
#   4. One grant: a second emulator (another machine) exports a
#      site; it is mounted before the isolation closes.  In the isolation the site
#      is browsed through that one 9P conversation, nothing reaches
#      the listener, and a new mount of the same address is refused.
#
# The isolated page is saved as $ROOT/tmp/charon_isolated.png (and the
# remote site's as charon_isolated_remote.png) to look at.
#
# Run from project root: ./tests/host/charon_isolated_test.sh
#

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: emu not found at $EMU"; exit 77; }
# The SDL emulator needs a display for #i: SDL's dummy driver (a headless emu ignores it).
export SDL_VIDEODRIVER=dummy
for f in dis/wm/charon.dis dis/webfs.dis dis/tests/charonisolated.dis dis/lib/web/browser.dis dis/topng.dis dis/listen.dis dis/export.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done
command -v python3 >/dev/null 2>&1 || { echo "SKIP: no python3"; exit 77; }

NAME="charon_isolated.$$"
W="$ROOT/tmp/$NAME"		# the emus see it as /tmp/$NAME
T=/tmp/$NAME
mkdir -p "$W/pages" "$W/remote" || exit 1
pids=
cleanup() {
	for p in $pids; do kill -9 "$p" 2>/dev/null; done
	wait 2>/dev/null
	rm -rf "$W"
}
trap cleanup EXIT INT TERM

PORT=$((20000 + $$ % 20000))
RPORT=$((PORT + 1))
L="$W/listen.log"

# the page, once for each run: each run's requests begin /<run>-
page() {
	local run=$1 U="http://127.0.0.1:$PORT/$1"
	cat <<EOF
<html><head><title>Network-isolated Charon ($run)</title>
<link rel="stylesheet" href="$U-style.css">
<script src="$U-script.js"></script>
<style>
body { font-family: sans-serif; margin: 2em; background: #f4f4f0 }
h1 { color: #223 }
.box { border: 2px solid #446; padding: 0.6em 1em; margin: 0.8em 0; background: white }
</style>
</head><body>
<h1>This page cannot leave the machine</h1>
<div class="box">Read from this machine's disk. Each line below asks for something from outside it.</div>
<div class="box">Style sheet, script: <code>$U-style.css</code>, <code>$U-script.js</code></div>
<div class="box">Image: <img src="$U-img.png" alt="[outside image]" width="64" height="24"></div>
<div class="box">A file of this machine: <img src="file://$T/probe/$run-local.gif" alt="[local file]"></div>
<div class="box">Frame: <iframe src="$U-frame" width="300" height="40"></iframe></div>
<div class="box">Link: <a href="$U-link">$U-link</a></div>
<script>
console.log("inline script ran");
try { fetch("$U-fetch").then(function(r) { console.log("fetch answered " + r.status); }, function(e) { console.log("fetch failed"); }); } catch(e) { console.log("fetch threw " + e); }
try { var x = new XMLHttpRequest(); x.onload = function() { console.log("xhr answered"); }; x.onerror = function() { console.log("xhr failed"); }; x.open("GET", "$U-xhr"); x.send(); } catch(e) { console.log("xhr threw " + e); }
try { new Image().src = "$U-beacon"; console.log("beacon set"); } catch(e) { console.log("beacon threw " + e); }
</script>
</body></html>
EOF
}
for r in ctl leaky iso charon; do
	page $r > "$W/pages/$r.html"
	printf '<html><head><title>nav %s</title><meta http-equiv="refresh" content="1; url=http://127.0.0.1:%s/%s-refresh"></head><body>going</body></html>\n' $r $PORT $r > "$W/pages/$r-nav.html"
done
# the other machine's site
mkdir -p "$W/remote/site"
cat > "$W/remote/site/index.html" <<EOF
<html><head><title>A site on another machine</title>
<link rel="stylesheet" href="style.css">
<link rel="stylesheet" href="http://127.0.0.1:$PORT/remote-style.css">
</head><body>
<h1>Served by the machine across the isolation</h1>
<p class="note">Fetched through one 9P conversation, mounted before the isolation closed.</p>
<p><a href="guide.html">the guide</a> <img src="http://127.0.0.1:$PORT/remote-img.png" alt="[outside image]"></p>
</body></html>
EOF
printf 'body { font-family: sans-serif; margin: 2em; background: #eef4ee }\n.note { border-left: 4px solid #484; padding-left: 0.6em }\n' > "$W/remote/site/style.css"
printf '<html><head><title>The guide</title></head><body><p>the second page of the remote site</p></body></html>\n' > "$W/remote/site/guide.html"

ISO='pctl forkns; unmount /net; unmount /mnt/web; bind -b '"'"'#i'"'"' /dev; pctl nodevs'
cat > "$W/a.sh" <<EOF
load std file2chan
# files of this machine whose reads are seen: a page's local image
mkdir -p $T/probe
bind '#s' $T/probe
for r in ctl leaky iso charon {
	file2chan $T/probe/\$r^-local.gif {rreadone GIF89a; echo \$r >> $T/probe.log} {}
}
ndb/cs
webfs
mkdir -p /n/remote
mount -A tcp!127.0.0.1!$RPORT /n/remote >[2] $T/mount.err
fn look {
	/dis/tests/charonisolated.dis -c 'scripts on' \$1 $T/\$2.img 4 > $T/\$2.out >[2] $T/\$2.err
}
# 1. no isolation
@{ look file://$T/pages/ctl.html ctl; look file://$T/pages/ctl-nav.html ctlnav }
# 2. /net gone, the webfs mounted outside kept
@{
	pctl forkns; unmount /net; bind -b '#i' /dev; pctl nodevs
	look file://$T/pages/leaky.html leaky
}
# 3. the isolation
@{
	$ISO
	ns > $T/iso.ns
	{bind -a '#I' /net} > $T/esc.txt >[2=1]
	{bind '#C' /n/cmd} >> $T/esc.txt >[2=1]
	{ls '#U*'} >> $T/esc.txt >[2=1]
	{ls '#scs'} >> $T/esc.txt >[2=1]
	{ls '#scharon'} >> $T/esc.txt >[2=1]
	{cat /net/tcp/clone} >> $T/esc.txt >[2=1]
	{mount -A tcp!127.0.0.1!$RPORT /n/remote2} >> $T/esc.txt >[2=1]
	echo end >> $T/esc.txt
	look file://$T/pages/iso.html iso
	topng < $T/iso.img > $T/iso.png
	look file://$T/pages/iso-nav.html isonav
	# Charon itself
	wm/charon -h file://$T/pages/charon.html >[2] $T/wmcharon.err &
	cpid=\$apid
	sleep 10
	echo killgrp > /prog/\$cpid/ctl
}
# 4. one grant: the other machine's site
@{
	$ISO
	look file:///n/remote/site/index.html remote
	topng < $T/remote.img > $T/remote.png
	{mount -A tcp!127.0.0.1!$RPORT /n/remote2} > $T/remount.txt >[2=1]
}
echo finished > $T/finished
EOF
cat > "$W/b.sh" <<EOF
load std
listen -A tcp!127.0.0.1!$RPORT {export $T/remote} &
echo up > $T/b.up
while {! ftest -e $T/finished} {sleep 1}
EOF

python3 -I "$ROOT/tests/host/charon_isolated/listener.py" $PORT "$L" &
pids="$pids $!"
"$EMU" -c1 -r"$ROOT" sh "$T/b.sh" </dev/null >"$W/b.log" 2>&1 &
pids="$pids $!"
for i in $(seq 30); do [ -f "$W/b.up" ] && grep -q LISTENING "$L" 2>/dev/null && break; sleep 1; done
sleep 1
"$EMU" -c1 -pheap=512m -pmain=512m -pimage=512m -r"$ROOT" sh "$T/a.sh" </dev/null >"$W/a.log" 2>&1 &
apid=$!
pids="$pids $apid"
for i in $(seq 240); do [ -f "$W/finished" ] && break; kill -0 $apid 2>/dev/null || break; sleep 1; done

fails=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; fails=$((fails+1)); }
req() { grep "^REQ GET /$1-" "$L" | awk '{print $3}' | sed "s|^/$1-||" | sort -u | tr '\n' ' '; }
block() { awk -v f="$1" '$0=="BEGIN " f {p=1; next} $0=="END " f {p=0} p' "$W/$2.out"; }
field() { sed -n "s/^$1 //p" "$W/$2.out"; }

[ -f "$W/finished" ] || fail "the isolated emu did not finish (a.log: $(tail -3 "$W/a.log" | tr '\n' ' '))"

# 1
c=$(req ctl)
case "$c" in *style.css*) ;; *) c="";; esac
[ -n "$c" ] && echo "$c" | grep -q img.png && echo "$c" | grep -q frame &&
	pass "no isolation: the page reaches the outside ($c)" || fail "no isolation: the listener saw only: $c"
[ "$(field TITLE ctlnav)" = outside ] && pass "no isolation: the refresh goes outside" || fail "no isolation: refresh: $(field TITLE ctlnav)"
block console ctl | grep -q "inline script ran" && pass "scripts run ($(block console ctl | tr '\n' ';'))" || fail "scripts: $(block console ctl)"
# 2
lk=$(req leaky)
[ -n "$lk" ] && pass "an isolation that keeps an outside webfs still leaks: $lk" || fail "leaky isolation: nothing reached the listener"
# 3
g=$(req iso)
[ -z "$g" ] && pass "isolated: nothing reaches the outside" || fail "isolated: the listener saw: $g"
[ "$(field TITLE iso)" = "Network-isolated Charon (iso)" ] && [ "$(field STATUS iso)" = done ] &&
	pass "isolated: the page is shown (title, done)" || fail "isolated: $(field STATUS iso) / $(field TITLE iso)"
block text iso | grep -q "cannot leave the machine" && pass "isolated: its text" || fail "isolated text: $(block text iso | head -3)"
n=$(block errors iso | grep -c "'/net/tcp' does not exist")
[ "$n" -ge 3 ] && pass "isolated: each outside fetch an error, /net/tcp does not exist ($n)" || fail "isolated errors: $(block errors iso)"
grep -qx iso "$W/probe.log" 2>/dev/null && pass "isolated: a file of this machine is read" || fail "isolated: the local file was not read"
block console iso | grep -q "inline script ran" && pass "isolated: its scripts run ($(block console iso | tr '\n' ';'))" || fail "isolated console: $(block console iso)"
field STATUS isonav | grep -q "'/net/tcp' does not exist" && pass "isolated: the refresh ends on Charon's error page" || fail "isolated refresh: $(field STATUS isonav)"
for e in '#I' '#C' '#U\*' '#scs' '#scharon'; do
	grep "$e" "$W/esc.txt" | grep -q "disallowed" && pass "isolated: $e refused" || fail "isolated: $e: $(grep "$e" "$W/esc.txt")"
done
grep -q "/net/tcp' does not exist" "$W/esc.txt" && pass "isolated: /net/tcp/clone not there" || fail "isolated: /net/tcp/clone: $(cat "$W/esc.txt")"
# the mount of the other machine names its conversation (/net/tcp/n/data): its source, not a binding
grep -E -q "'#I'| /net$| /mnt/web$" "$W/iso.ns" && fail "isolated: its name space has the network: $(grep -E "'#I'| /net$| /mnt/web$" "$W/iso.ns")" || pass "isolated: its name space (ns) binds no #I, /net or /mnt/web"
ch=$(req charon)
[ -z "$ch" ] && pass "isolated: wm/charon -h reaches nothing outside" || fail "isolated: wm/charon -h reached: $ch"
grep -qx charon "$W/probe.log" 2>/dev/null && pass "isolated: wm/charon -h shows the page (reads its local file)" || fail "isolated: wm/charon -h did not read the local file"
grep -q "post: file2chan: mount/attach disallowed" "$W/wmcharon.err" && pass "isolated: wm/charon -h cannot post its files (#scharon refused)" || fail "isolated: wm/charon post: $(cat "$W/wmcharon.err")"
# 4
[ ! -s "$W/mount.err" ] || fail "the other machine's export did not mount: $(cat "$W/mount.err")"
[ "$(field TITLE remote)" = "A site on another machine" ] && [ "$(field STATUS remote)" = done ] &&
	pass "one grant: the other machine's site is browsed in the isolation" || fail "remote: $(field STATUS remote) / $(field TITLE remote) / $(cat "$W/remote.err")"
block errors remote | grep -q "remote-style.css: .*'/net/tcp' does not exist" && ! block errors remote | grep -q "/n/remote" && pass "one grant: its own style sheet fetched, the outside one refused" || fail "remote errors: $(block errors remote)"
r=$(req remote)
[ -z "$r" ] && pass "one grant: nothing reaches the outside" || fail "one grant: the listener saw: $r"
grep -q "/net/" "$W/remount.txt" && pass "one grant: a new connection to the same machine is refused ($(head -1 "$W/remount.txt"))" || fail "remount: $(cat "$W/remount.txt")"

[ -s "$W/iso.png" ] && cp "$W/iso.png" "$ROOT/tmp/charon_isolated.png" && echo "page: $ROOT/tmp/charon_isolated.png"
[ -s "$W/remote.png" ] && cp "$W/remote.png" "$ROOT/tmp/charon_isolated_remote.png" && echo "page: $ROOT/tmp/charon_isolated_remote.png"
if grep -qiE 'panic|SYS: process|sanitizer|fault' "$W/a.log" "$W/b.log"; then
	fail "emu reported a fault: $(grep -iE 'panic|SYS: process|sanitizer|fault' "$W/a.log" "$W/b.log" | head -3)"
fi
if [ "$fails" -ne 0 ]; then
	echo "--- listener"; cat "$L"
	for f in ctl iso remote; do echo "--- $f.out"; cat "$W/$f.out" 2>/dev/null; echo "--- $f.err"; cat "$W/$f.err" 2>/dev/null; done
	echo "--- a.log"; tail -20 "$W/a.log"
fi
echo "charon_isolated_test: $fails failed"
[ "$fails" -eq 0 ]
