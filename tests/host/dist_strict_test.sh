#!/bin/sh
#
# tests/host/dist_strict_test.sh
#
# Releases whose modules are signed (auth/dissign, sign(3)), through the
# update system: two signers, a store and a server (tests/dist/publish.sh) and a
# machine (tests/dist/strict.sh).  Release 1 has no signed module; 2 and 3 are
# signed by the first signer, and for the release by both; 4 has modules of
# another key's.
#
. "$(dirname "$0")/common.sh"
[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
D=$ROOT/tmp/diststrict; I=/tmp/diststrict; port=${PORT:-17360}; bad=0; pids=
parts=$(sed -n 's/^\([a-z]*\)$/\1/p' "$ROOT/lib/dist/parts")
trap 'kill -9 $pids 2>/dev/null' EXIT
trap 'exit 1' TERM INT HUP
ok() { w=$1; shift; if "$@"; then echo "PASS: $w"; else echo "FAIL: $w"; tail -n 12 "$D/m.out" | cut -c1-200 | sed 's/^/  /'; bad=1; fi; }
until_() { n=$(($1*5)); shift; while ! "$@" >/dev/null 2>&1; do n=$((n-1)); [ $n -gt 0 ] || return 1; sleep .2; done; }
said() { grep -qE -- "$2" "$D/$1.out"; }
start() { o=$1; shift; "$EMU" -c1 -r"$ROOT" /dis/sh.dis "$@" > "$D/$o.out" 2>&1 < /dev/null & pid=$!; pids="$pids $pid"; }
count() { grep -cE -- "$1" "$D/s.out"; }
more() { [ "$(count "^did $2\$")" -gt "$1" ]; }
tell() { told=$(count "^did $*\$"); echo "$*" >&7; until_ 60 more "$told" "$*" || { echo "FAIL: the server: $*"; bad=1; }; }
boot() { rm -f "$D/mreq"; mkfifo "$D/mreq"; start m /tests/dist/strict.sh "#U*$D/st" "$I/mreq"; m=$pid; exec 8<>"$D/mreq"; until_ 120 said m '^up '; }
stop() { kill -9 $m; wait $m 2>/dev/null; }
# run there, and what it said since
do_() { l=$(wc -l < "$D/m.out"); echo "$*" >&8; until_ 30 doneit; }
doneit() { tail -n +$((l+1)) "$D/m.out" > "$D/since"; grep -q '^did ' "$D/since"; }
gives() { pat=$1; shift; do_ "$@"; grep -qE -- "$pat" "$D/since"; }
installed() { until_ 120 said m "^distwatch: release $1 is running|^release $1 is running"; }

rm -rf "$D"; mkdir -p "$D/st/keys" "$D/other" "$ROOT/mnt/audit"
for r in 1 2 3 4; do
	mkdir -p "$D/rel$r/mnt/dist"; : > "$D/rel$r/mnt/dist/.gitkeep"
	for d in $parts; do [ $d = mnt ] || cp -r "$ROOT/$d" "$D/rel$r/$d"; done
	rm -f "$D/rel$r/dis/xenith/render/.gitkeep"
	echo "release$r" > "$D/rel$r/dis/distmark"
done
mkfifo "$D/req"; start s /tests/dist/publish.sh "$I" $port a,b c; exec 7<>"$D/req"
until_ 60 said s '^ready$' || { echo "FAIL: no server"; cat "$D/s.out"; exit 1; }
t=$(date +%s)
tell signdis a 1; tell signdis a 2; tell signdis a 3; tell signdis c 4
echo "  four releases signed in $(($(date +%s)-t)) s"
# 1 as releases were before there were signatures
with_timeout 100 "$EMU" -c1 -r"$ROOT" /dis/sh.dis -c "load std; auth/dissign -s \`{fs print '{select {and {not {mode +d}} {match -ar ''\\.dis\$''}} {walk $I/rel1}}'}; sh /lib/sh/dist $I list $I/rel1 $(echo $parts) > $I/rel1/list; echo stripped; echo halt > /dev/sysctl" < /dev/null > "$D/strip.out" 2>&1
cp "$D/a.pub" "$D/st/keys/a"; cp "$D/b.pub" "$D/st/keys/b"; touch "$D/st/on"
echo "tcp!127.0.0.1!$port tcp!127.0.0.1!$((port+1))" > "$D/st/from"
cp "$ROOT/dis/date.dis" "$D/other/unsigned.dis"; cp "$D/rel4/dis/date.dis" "$D/other/wrongkey.dis"; cp "$D/rel2/dis/date.dis" "$D/other/signed.dis"

boot; ok "a machine with no release starts" said m '^up '
tell publish 1; ok "a release with no signed module installs, as before" installed 1
ok "  and says its modules are not signed" gives '^strict off on unsigned' status
tell publish 2; ok "a release with signed modules installs over it, live" installed 2
stop; boot; ok "it restarts on the signed release" said m '^up mark release2'
ok "strict mode is on" gives '^strict on on$' status
ok "a program signed by nobody is refused" gives 'refused' try $I/other/unsigned.dis
ok "one signed by another key is refused" gives 'refused' try $I/other/wrongkey.dis
ok "a signed one runs" gives ' ran' try $I/other/signed.dis
ok "a key cannot be added" gives 'key refused' addkey $I/c.pub
ok "nor then run what it signed" gives 'refused' try $I/other/wrongkey.dis
ok "a program of the release runs" gives ' ran' try /dis/date.dis
r=$(cat "$D/st/run"); printf X | dd of="$D/st/$r/dis/date.dis" bs=1 seek=5200 conv=notrunc 2>/dev/null
ok "the same, altered on the disk as the system runs, is refused" gives 'refused' try /dis/date.dis
cp "$D/rel2/dis/date.dis" "$D/st/$r/dis/date.dis"
ok "put back, it runs" gives ' ran' try /dis/date.dis
tell publish 3; ok "the next signed release installs under strict mode" installed 3
ok "  and programs are its" gives '^mark release3' mark
ok "  and it replaced modules in the programs that run" until_ 60 said m 'modules replaced in running programs: [0-9]+'
grep 'modules replaced' "$D/m.out" | sed 's/^/  /'
tell publish 4; ok "a release whose modules another key signed is refused" until_ 60 said m '^dist: release 4: a module of it is not signed'
ok "  and what ran still does" gives '^mark release3' mark
ok "  strictly" gives 'refused' try $I/other/unsigned.dis
tell publish 1; ok "one with no signed module is refused too" until_ 60 said m '^dist: release 1: a module of it is not signed'
stop; boot; ok "it restarts on that" said m '^up mark release3'
ok "strict mode is still on" gives '^strict on on$' status
stop
r=$(cat "$D/st/run"); rm -f "$D/st/$r/ok"; touch "$D/st/$r/try1" "$D/st/$r/try2" "$D/st/$r/try3"
boot; ok "a release that does not boot is given up, and the one before starts" said m '^up mark release2'
ok "strict mode is on in that too" gives '^strict on on$' status
ok "  and a program signed by nobody is refused" gives 'refused' try $I/other/unsigned.dis
stop; touch "$D/st/unsigned"; boot; ok "turned off by the owner, it says so as it starts" said m 'strict mode is off'
ok "  and in the status" gives '^strict off off$' status
ok "  and a program signed by nobody runs" gives ' ran' try $I/other/unsigned.dis
stop; rm "$D/st/unsigned"; boot; ok "turned on again" gives '^strict on on$' status
# by hand, with no keys said: they are those of the copies here
rm -f "$D/st/bad"
until_ 120 gives '^watcher connected' status	# the copy to fall back to is made by then
do_ sh /lib/sh/dist "#U*$D/st" pause	# or the watcher would be putting its own there
do_ run /lib/sh/distboot install $I/rel1 1; ok "one put there by hand with no signed module is refused" until_ 60 said m '^dist: release 1: a module of it is not signed'
do_ run /lib/sh/distboot install $I/rel3 3; ok "a signed one put there by hand installs" installed 3
stop; boot; ok "it restarts on that one" said m '^up mark release3'
ok "strict mode is on in it" gives '^strict on on$' status
ok "  and a program signed by nobody is refused" gives 'refused' try $I/other/unsigned.dis
# a developer the owner trusts, whose key is c: in the owner's secstore, and the kernel's from the login on
sport=$((port+7))
up() { stop; boot; gives '^secstore there' secstore $sport || { echo "FAIL: no secstore"; bad=1; }; }
up
ok "a developer is not trusted with a wrong password" gives 'err=<the password was not accepted' developer wrongpass add $I/c.pub
[ ! -e "$D/st/developers" ] && echo "PASS:   and nothing says so" || { echo "FAIL:   and nothing says so"; bad=1; }
ok "a release's key is not taken for a developer's" gives "err=<a is the name of a key of InferNode" developer rightpass add $I/a.pub
ok "a developer is trusted, with the right one" gives 'err=<>' developer rightpass add $I/c.pub
grep -q '^c [0-9a-f]*$' "$D/st/developers" && ! grep -rqa 'mldsa87' "$D/sec" && echo "PASS:   the key in secstore, encrypted" || { echo "FAIL:   the key in secstore, encrypted"; bad=1; }
ok "  not before the next start" gives 'refused' try $I/other/wrongkey.dis
up
ok "started again, it says who" said m 'signed by these are trusted too, once you log in: c$'
ok "  and another key cannot be added before the login" gives 'key refused' addkey $I/b.pub
ok "  nor theirs run" gives 'refused' try $I/other/wrongkey.dis
ok "  and a wrong login does not do it" gives 'err=<.*[a-z]' login wrongpass
ok "  still refused" gives 'refused' try $I/other/wrongkey.dis
ok "logged in" gives 'programs signed by c are trusted too' login rightpass
ok "the developer's program runs" gives ' ran' try $I/other/wrongkey.dis
ok "one signed by nobody does not" gives 'refused' try $I/other/unsigned.dis
ok "the release's do" gives ' ran' try /dis/date.dis
ok "no key can be added after the login" gives 'key refused' addkey $I/b.pub
do_ sh /lib/sh/dist "#U*$D/st" pause; until_ 120 gives '^watcher connected' status
rm -f "$D/st/bad"; do_ run /lib/sh/distboot install $I/rel4 4; ok "a release the developer signed is not one" until_ 90 said m '^dist: release 4: a module of it is not signed'
ok "the login again does no harm" gives 'programs signed by c are trusted too' login rightpass
ok "the developer is trusted no longer" gives 'err=<>' developer rightpass remove c
up; do_ login rightpass
ok "and their program does not run" gives 'refused' try $I/other/wrongkey.dis
ok "  the release's do" gives ' ran' try /dis/date.dis
# a list written by something else: damaged, and with one whom the owner did not trust
echo "c zz; $(printf '\001') not a hash" > "$D/st/developers"; up
ok "a damaged list: still strict" gives 'refused' try $I/other/unsigned.dis
ok "  and still locked" gives 'key refused' addkey $I/b.pub
echo "zed $(printf '%096d' 0)" > "$D/st/developers"; up
ok "one put in the list by something else is told at the login" gives 'zed, whom you did not trust' login rightpass
ok "  and has nothing run" gives 'refused' try $I/other/wrongkey.dis
stop
[ $bad = 0 ] && rm -rf "$D"
exit $bad
