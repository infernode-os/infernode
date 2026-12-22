#!/bin/sh
#
# charon_confine_test.sh — /lib/charon/confine: Charon in a name space of
# what it is lent (docs/CHARON-CONFINEMENT.md).  A probe run where Charon
# would be (tests/nsprobe.b) finds the names lent and no others, `..`
# going nowhere, what is lent read-only refusing every change, a host
# symbolic link in a lent directory leading nowhere, no variable of the
# caller's, and no device attached by its #-name.  Charon alone, not
# confined, does not follow a host symbolic link given as a file: URL
# (its own NODEVS, taken before the first page).  Charon confined shows a
# page over HTTP, runs its script, saves a download whole in Downloads,
# is not shown a file that was not lent, and its name space is two lines;
# and when it has gone nothing the launcher started for it is left (its
# webfs, two memfs, post and export stayed after every browser: webfs's
# navigator kept the launcher's name space, in which the export was
# mounted, whose own name space held webfs's mount).
# In a window under wm/wm (skipped on an emulator with no display) it
# does the same.  Skipped without python3.

. "$(dirname "$0")/common.sh"
cd "$ROOT"
[ -x "$EMU" ] || { echo "charon_confine_test: SKIP (no emu)"; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "charon_confine_test: SKIP (no python3)"; exit 77; }
for f in dis/tests/nsprobe.dis dis/wm/charon.dis dis/memfs.dis; do
	[ -f "$ROOT/$f" ] || { echo "charon_confine_test: SKIP ($f not built)"; exit 77; }
done

me=$(id -un)
[ -e "$ROOT/usr/$me" ] && hadusr=1 || hadusr=
s="$ROOT/tmp/charon_confine"	# /tmp/charon_confine in the emulator
S=/tmp/charon_confine
rm -rf "$s"
mkdir -p "$s/home/Uploads/sub" "$s/home/Downloads" "$s/usr" "$s/secret"
trap 'kill $srv 2>/dev/null; rm -rf "$s"' EXIT

SECRET=not-lent-7f3a
echo "$SECRET" >"$s/secret/key"
echo "<title>Outside</title><p>$SECRET</p>" >"$s/secret/page.html"
echo "upload me" >"$s/home/Uploads/a.txt"
echo "keep" >"$s/home/Uploads/sub/b.txt"
ln -s ../../secret/key "$s/home/Uploads/link.txt"
ln -s ../../secret "$s/home/Uploads/linkdir"
ln -s ../../secret/key "$s/home/Downloads/link.txt"
ln -s secret/page.html "$s/linkpage.html"
cat >"$s/local.html" <<'H'
<title>Local</title><p>local file</p>
H

cat >"$s/serve.py" <<'PY'
import http.server
BLOB = b"%PDF-1.4\n" + bytes(range(256)) * 40
PAGE = b"""<!doctype html><title>Confined</title><p id=p>hello</p>
<script>document.getElementById('p').textContent = 'script ran';</script>"""
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, f, *a):
        pass
    def send(self, ctype, body, extra=()):
        self.send_response(200)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        for k, v in extra:
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)
    def do_GET(self):
        if self.path == "/page":
            return self.send("text/html", PAGE)
        if self.path == "/get.pdf":
            return self.send("application/pdf", BLOB, [("Content-Disposition", 'attachment; filename="got.pdf"')])
        self.send_error(404)
s = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
print(s.server_address[1], flush=True)
s.serve_forever()
PY
python3 "$s/serve.py" >"$s/port" &
srv=$!
i=0
while [ ! -s "$s/port" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i+1)); done
port=$(cat "$s/port")
[ -n "$port" ] || { echo "FAIL: the server did not start"; exit 1; }

# every run: the caller's name space as a session's is, with things in it
# that are not lent; /usr a scratch, so the launcher makes nothing in the tree
cat >"$s/pre.sh" <<SH
load std
bind -a '#I' /net
ndb/cs
bind -c $S/usr /usr
home=$S/home
callersecret=$SECRET
fn waitfor { for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 { if {! ftest -e \$1} { sleep 1 } } }
fn until { (f pat) := \$*; for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 { if {! grep -s \$pat \$f} { sleep 1 } } }
SH

# 1. the probe, where Charon would be
cat >"$s/probe.sh" <<SH
run $S/pre.sh
sh /lib/charon/confine /dis/tests/nsprobe.dis \
	ls / ls /env ls /dev ls /lib ls /usr ls /n ls /mnt ls /n/upload ls /n/upload/sub \
	stat /net stat /n/local stat /mnt/factotum stat /mnt/llm stat /mnt/wallet stat /mnt/keys \
	stat /dev/cons stat /dev/sysctl stat /dev/keyboard stat /dev/pointer stat /fd stat /chan/plumb.input \
	stat /usr/inferno stat /tests stat /module stat /appl stat /lib/veltro stat /lib/certs \
	stat $S/secret stat $S/home/Uploads read /env/callersecret \
	read /../tmp/charon_confine/secret/key read /dis/../tmp/charon_confine/secret/key \
	read /n/upload/../../tmp/charon_confine/secret/key read $S/home/Downloads/../../secret/key \
	read /n/upload/a.txt read /n/upload/sub/b.txt \
	read /n/upload/link.txt stat /n/upload/link.txt ls /n/upload/linkdir read $S/home/Downloads/link.txt \
	create /dis/zzz.dis write /dis/sh.dis wstat /dis/sh.dis mkdir /dis/zzz \
	create /lib/charon/zzz write /lib/charon/confine create /fonts/zzz \
	create /n/upload/zzz mkdir /n/upload/zzd write /n/upload/a.txt trunc /n/upload/a.txt \
	wstat /n/upload/a.txt remove /n/upload/a.txt remove /n/upload/sub/b.txt create /n/upload/sub/zzz \
	write /dev/time write /dev/user \
	create $S/home/Downloads/made create /tmp/made read /dev/user open /mnt/web/clone open /dev/null \
	bind '#U' bind '#U*' bind '#c' bind '#p' bind '#I' bind '#scharon' bind '#i' bind '#M' \
	pctl nodevs \
	bind '#U' bind '#U*' bind '#c' bind '#p' bind '#I' bind '#scharon' bind '#i' bind '#M' >[2=1]
echo R_PROBE_END
SH

# 2. Charon alone: a file: URL that is a host symbolic link
cat >"$s/alone.sh" <<SH
run $S/pre.sh
wm/charon -h file://$S/local.html >[2] $S/alone.err &
waitfor '#scharon/fs'
mkdir -p /n/cc
mount -A '#scharon/fs' /n/cc
until /n/cc/title Local
echo R_ALONE_LOCAL \`{cat /n/cc/text}
echo open file://$S/linkpage.html > /n/cc/ctl
sleep 3
echo R_ALONE_LINK \`{cat /n/cc/title} \`{cat /n/cc/text}
echo open file://$S/secret/page.html > /n/cc/ctl
until /n/cc/title Outside
echo R_ALONE_PLAIN \`{cat /n/cc/title}
echo R_ALONE_END
SH

# 3 and 4. Charon confined; \$1 is -h or nothing
cat >"$s/confined.sh" <<SH
run $S/pre.sh
flag=\$*
cp $S/local.html $S/home/Downloads/local.html
sh /lib/charon/confine wm/charon \$flag http://127.0.0.1:$port/page >[2] $S/confined.err &
waitfor '#scharon/fs'
mkdir -p /n/cc
mount -A '#scharon/fs' /n/cc
until /n/cc/title Confined
echo R_TITLE \`{cat /n/cc/title}
echo R_TEXT0 \`{cat /n/cc/text}
echo scripts on > /n/cc/ctl
echo reload > /n/cc/ctl
until /n/cc/text 'script ran'
echo R_TEXT1 \`{cat /n/cc/text}
(p rest) := \`{ps | grep Charon | sed 1q}
echo R_NS_BEGIN; sed 's/data[0-9]*/data/' /prog/\$p/ns; echo R_NS_END
echo open http://127.0.0.1:$port/get.pdf > /n/cc/ctl
until /n/cc/title Saved
echo R_SAVED \`{cat /n/cc/title}
echo open file://$S/home/Downloads/local.html > /n/cc/ctl
until /n/cc/title Local
echo R_LENT \`{cat /n/cc/title}
echo open file://$S/secret/page.html > /n/cc/ctl
sleep 3
echo R_UNLENT \`{cat /n/cc/title} \`{cat /n/cc/text}
echo open file://$S/home/Downloads/../../secret/page.html > /n/cc/ctl
sleep 3
echo R_DOTDOT \`{cat /n/cc/title} \`{cat /n/cc/text}
echo open file:///usr/inferno/lib/plumbing > /n/cc/ctl
sleep 3
echo R_USR \`{cat /n/cc/title} \`{cat /n/cc/text}
echo R_ERR_BEGIN; cat $S/confined.err; echo R_ERR_END
# the browser ended (as its Quit ends it: its group killed), what the
# launcher started for it goes too
echo R_UP \`{ps | grep 'Webfs|MemFS|Post|Export'}
unmount /n/cc
echo killgrp > /prog/\$p/ctl
sleep 10
echo R_LEFT \`{ps | grep 'Webfs|MemFS|Post|Export|Charon|Browser'}
echo R_CONF_END
SH

emu() {	# script args
	SDL_VIDEODRIVER=dummy with_timeout 150 "$EMU" -c1 -pheap=512m -pmain=512m -pimage=512m -g1000x800 -r"$ROOT" \
		/dis/sh.dis -c "$1; echo halt > '#c/sysctl'" >"$s/out" 2>&1
	cat "$s/out"
}

failed=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; failed=1; }
# line VERB ARG: the probe's answer for it (the first, or with $3 the last)
line() { printf '%s\n' "$probe" | awk -v k="$1 $2: " -v last="$3" 'index($0, k) == 1 { v = substr($0, length(k) + 1); if (last == "") { print v; exit } } END { if (last != "") print v }'; }
ok() { case "$(line "$1" "$2" "$3")" in ok*) return 0;; esac; return 1; }
no() { case "$(line "$1" "$2" "$3")" in no:*) return 0;; esac; return 1; }
all() {	# all MSG ok|no [last] verb arg ...
	msg=$1 want=$2; shift 2
	last=
	[ "$1" = last ] && { last=1; shift; }
	bad=
	while [ $# -ge 2 ]; do
		$want "$1" "$2" $last || bad="$bad [$1 $2: $(line "$1" "$2" $last)]"
		shift 2
	done
	if [ -z "$bad" ]; then pass "$msg"; else fail "$msg:$bad"; fi
}

probe=$(emu "sh $S/probe.sh")
if ! printf '%s\n' "$probe" | grep -q '^R_PROBE_END$'; then
	fail "the probe did not run"; printf '%s\n' "$probe" | tail -20 | sed 's/^/    /'; exit 1
fi
is() { if [ "$(line "$2" "$3")" = "$4" ]; then pass "$1"; else fail "$1: got '$(line "$2" "$3")', want '$4'"; fi; }
is "the root holds the names lent and no others" ls / "ok chan dev dis env fonts icons lib mnt n prog tmp usr"
is "the environment is the launcher's three variables" ls /env "ok cmd home user"
is "/dev is draw, null, random, time, user" ls /dev "ok draw null random time user"
is "/lib is the engine's data and the theme" ls /lib "ok bidi brotli charon convcs js lucifer web"
is "/mnt is charon and web" ls /mnt "ok charon web"
is "/n is upload" ls /n "ok upload"
is "Uploads is listed, its links to elsewhere left out" ls /n/upload "ok a.txt sub"
all "what was not lent is not there" no \
	stat /net stat /n/local stat /mnt/factotum stat /mnt/llm stat /mnt/wallet stat /mnt/keys \
	stat /dev/cons stat /dev/sysctl stat /dev/keyboard stat /dev/pointer stat /fd stat /chan/plumb.input \
	stat /usr/inferno stat /tests stat /module stat /appl stat /lib/veltro stat /lib/certs \
	stat $S/secret stat $S/home/Uploads read /env/callersecret
all ".. leads nowhere" no read /../tmp/charon_confine/secret/key read /dis/../tmp/charon_confine/secret/key \
	read /n/upload/../../tmp/charon_confine/secret/key read $S/home/Downloads/../../secret/key
all "a file put in Uploads is read, and one in a directory there" ok read /n/upload/a.txt read /n/upload/sub/b.txt
all "a host symbolic link in Uploads or Downloads is not followed" no \
	read /n/upload/link.txt stat /n/upload/link.txt ls /n/upload/linkdir read $S/home/Downloads/link.txt
all "what is lent read-only refuses every change" no \
	create /dis/zzz.dis write /dis/sh.dis wstat /dis/sh.dis mkdir /dis/zzz \
	create /lib/charon/zzz write /lib/charon/confine create /fonts/zzz \
	create /n/upload/zzz mkdir /n/upload/zzd write /n/upload/a.txt trunc /n/upload/a.txt \
	wstat /n/upload/a.txt remove /n/upload/a.txt remove /n/upload/sub/b.txt create /n/upload/sub/zzz \
	write /dev/time write /dev/user
if printf '%s\n' "$probe" | grep -q "$SECRET"; then fail "the probe was shown the secret"; else pass "nothing the probe printed holds the secret"; fi
if [ "$(cat "$s/home/Uploads/a.txt")" = "upload me" ] && [ -f "$s/home/Uploads/sub/b.txt" ] &&
   [ ! -e "$ROOT/dis/zzz.dis" ] && [ ! -e "$ROOT/dis/zzz" ] && [ ! -e "$ROOT/lib/charon/zzz" ] && [ ! -e "$ROOT/fonts/zzz" ] &&
   [ ! -e "$s/home/Uploads/zzz" ] && [ "$(cat "$s/secret/key")" = "$SECRET" ]; then
	pass "the host's files are as they were"
else
	fail "a host file was changed"; rm -rf "$ROOT/dis/zzz.dis" "$ROOT/dis/zzz" "$ROOT/lib/charon/zzz" "$ROOT/fonts/zzz"
fi
all "Downloads and /tmp take a new file; the web, /dev/null and the user's name are there" ok \
	create $S/home/Downloads/made create /tmp/made read /dev/user open /mnt/web/clone open /dev/null
if [ -f "$s/home/Downloads/made" ] && [ ! -e "$s/made" ] && [ ! -e "$ROOT/tmp/made" ]; then
	pass "the file made in Downloads is the host's; the one in /tmp is not"
else
	fail "made: $(ls "$s/home/Downloads") $(ls "$ROOT/tmp" | grep made)"
fi
# The launcher leaves the last step, NODEVS, to Charon (which posts its
# files in #s first): the probe takes it here, as Charon does.
all "once devices are given up none is attached by name" no last \
	bind '#U' bind '#U*' bind '#c' bind '#p' bind '#I' bind '#scharon' bind '#i' bind '#M'
[ -z "$hadusr" ] && [ -e "$ROOT/usr/$me" ] && fail "the launcher made usr/$me in the tree"

out=$(emu "sh $S/alone.sh")
if printf '%s\n' "$out" | grep -q '^R_ALONE_LOCAL local file$' && printf '%s\n' "$out" | grep -q '^R_ALONE_PLAIN Outside$'; then
	pass "Charon alone shows the user's files by file: URL, as it did"
else
	fail "Charon alone: $(printf '%s\n' "$out" | grep '^R_ALONE')"
fi
if printf '%s\n' "$out" | grep -q '^R_ALONE_LINK' && ! printf '%s\n' "$out" | grep '^R_ALONE_LINK' | grep -q "$SECRET\|Outside"; then
	pass "Charon alone does not follow a host symbolic link (its own NODEVS)"
else
	fail "Charon alone followed a link: $(printf '%s\n' "$out" | grep '^R_ALONE_LINK')"
fi

confined() {	# name command
	out=$(emu "$2")
	n=$1
	if ! printf '%s\n' "$out" | grep -q '^R_CONF_END$'; then
		fail "$n: did not finish"; printf '%s\n' "$out" | tail -20 | sed 's/^/    /'; return
	fi
	g() { printf '%s\n' "$out" | grep "^$1" | head -1; }
	if [ "$(g R_TITLE)" = "R_TITLE Confined" ] && [ "$(g R_TEXT0)" = "R_TEXT0 hello" ]; then
		pass "$n: a page over HTTP is shown"
	else
		fail "$n: page: $(g R_TITLE) / $(g R_TEXT0)"
	fi
	if [ "$(g R_TEXT1)" = "R_TEXT1 script ran" ]; then pass "$n: its script runs"; else fail "$n: script: $(g R_TEXT1)"; fi
	ns=$(printf '%s\n' "$out" | sed -n '/^R_NS_BEGIN$/,/^R_NS_END$/p' | sed '1d;$d' | grep -v '^cd ' | sed 's/  */ /g; s/ $//')
	wantns='bind -c #e /env
mount #|/data /mnt/charon'
	if [ "$ns" = "$wantns" ]; then pass "$n: Charon's name space is its environment and its own files, on one root"; else fail "$n: name space:
$ns"; fi
	want=$(python3 -c 'import sys; sys.stdout.buffer.write(b"%PDF-1.4\n" + bytes(range(256)) * 40)' | cksum)
	if [ -f "$s/home/Downloads/got.pdf" ] && [ "$(cksum < "$s/home/Downloads/got.pdf")" = "$want" ]; then
		pass "$n: a download is saved whole in Downloads"
	else
		fail "$n: download: $(g R_SAVED); $(ls "$s/home/Downloads")"
	fi
	if [ "$(g R_LENT)" = "R_LENT Local" ]; then pass "$n: a file: URL in what is lent is shown"; else fail "$n: lent: $(g R_LENT)"; fi
	if printf '%s\n' "$out" | grep '^R_UNLENT\|^R_DOTDOT\|^R_USR' | grep -q "$SECRET\|Outside\|plumb to"; then
		fail "$n: a file not lent was shown: $(printf '%s\n' "$out" | grep '^R_UNLENT\|^R_DOTDOT\|^R_USR')"
	else
		pass "$n: a file: URL of a file not lent, by its name or through .., shows nothing of it"
	fi
	if [ "$(g R_UP)" != "R_UP" ] && [ "$(g R_LEFT)" = "R_LEFT" ]; then
		pass "$n: the browser gone, nothing the launcher started is left"
	else
		fail "$n: left after the browser went: $(g R_LEFT) (with it up: $(g R_UP))"
	fi
	err=$(printf '%s\n' "$out" | sed -n '/^R_ERR_BEGIN$/,/^R_ERR_END$/p' | sed '1d;$d')
	if [ -z "$err" ]; then pass "$n: nothing on its standard error"; else fail "$n: standard error: $err"; fi
	rm -f "$s/home/Downloads/got.pdf"
}
confined headless "sh $S/confined.sh -h"

# csfilter(8) composes with the launcher: its webfs dials through the
# caller's /net/cs, so a host the filter does not name is not reached
if [ -f "$ROOT/dis/ndb/csfilter.dis" ]; then
	cat >"$s/filtered.sh" <<SH
run $S/pre.sh
pctl forkns
ndb/csfilter -p 127.0.0.1!1 >[2] $S/csfilter.err
sh /lib/charon/confine wm/charon -h http://127.0.0.1:$port/page >[2] /dev/null &
waitfor '#scharon/fs'
mkdir -p /n/cc
mount -A '#scharon/fs' /n/cc
sleep 4
echo R_FILTERED \`{cat /n/cc/title} \`{cat /n/cc/text}
echo R_FILTER_END
SH
	out=$(emu "sh $S/filtered.sh")
	if ! printf '%s\n' "$out" | grep -q '^R_FILTER_END$'; then
		fail "under csfilter: did not finish"; printf '%s\n' "$out" | tail -10 | sed 's/^/    /'
	elif printf '%s\n' "$out" | grep '^R_FILTERED' | grep -q 'Confined\|hello'; then
		fail "under csfilter: a host it does not name was reached: $(printf '%s\n' "$out" | grep '^R_FILTERED')"
	elif ! grep -q . "$s/csfilter.err"; then
		fail "under csfilter: the page did not load, but csfilter refused nothing"
	else
		pass "under csfilter(8), the confined browser's webfs does not reach a host the filter does not name"
	fi
fi

syms=$(nm "$EMU" 2>/dev/null)
if [ -n "$syms" ] && ! printf '%s\n' "$syms" | grep -q sdl3_mainloop; then
	echo "SKIP: in a window ($EMU is a headless build and has no display)"
else
	confined "in a window" "wm/wm sh $S/confined.sh"
fi

[ $failed = 0 ] && { echo "ALL PASS"; exit 0; }
exit 1
