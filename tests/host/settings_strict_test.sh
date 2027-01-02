#!/bin/sh
#
# settings_strict_test.sh — the strict mode switch of wm/settings's Updates
# panel (dist(8), sign(3)), under wm/wm, driven by tests/wm/updates.sh: turned
# off with no password, a wrong one and the right one; turned on again with none;
# for an account with a security key, with the password alone, the key gone, a
# wrong PIN, and all of them.  And its Trusted Developers panel, the same way: a
# developer trusted, and one no longer.  The password store is the test's own, on a port of its
# own, the programs built for it: never the one of an InferNode that runs here.
#
. "$(dirname "$0")/common.sh"
[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
if ! nm "$EMU" 2>/dev/null | grep -q sdl3_mainloop; then echo "SKIP: $EMU is a headless build and has no display"; exit 77; fi
T=tmp/settings_strict_test.$$
trap '[ -n "${KEEP:-}" ] || rm -rf "${ROOT:?}/${T:?}"' EXIT
cd "$ROOT" || exit 1
rc=0
is() { what=$1; shift; if "$@"; then echo "PASS: $what"; else echo "FAIL: $what"; tail -n 12 "$T/$k/log"; rc=1; fi; }
said() { grep -qxF -- "R $1" "$T/$k/log"; }
port=$(freeport)
for k in strict strict2 strict2b dev dev2; do
	d=$T/$k; mkdir -p "$d/bin" "$d/mod"; port=$((port+1)); echo $port > "$d/port"
	[ $port != 5356 ] || exit 1
	sed "s/tcp!localhost!5356\"/tcp!127.0.0.1!$port\"/" module/twofaslot.m > "$d/mod/twofaslot.m"
	grep -q "127.0.0.1!$port\"" "$d/mod/twofaslot.m" || { echo "FAIL: no port to change in twofaslot.m"; exit 1; }
	c() { "$LIMBO" -I"$d/mod" -I"$ROOT/module" -I"$ROOT/appl/wm" -I"$ROOT/appl/lib" -o "$d/$1" "$2" > "$d/cc" 2>&1 || { cat "$d/cc"; exit 1; }; }
	c bin/settings.dis appl/wm/settings.b; c bin/twofaslot.dis appl/lib/twofaslot.b
	c bin/twofa.dis tests/host/strictkey/twofa.b; c enrolkey.dis tests/host/strictkey/enrolkey.b
	c devkey.dis tests/host/strictkey/devkey.b
	printf '%s\n' '/tmp/bin/settings.dis /dis/wm/settings.dis' '/tmp/bin/twofaslot.dis /dis/lib/twofaslot.dis' '/tmp/bin/twofa.dis /dis/lib/twofa.dis' > "$d/bins"
	: > "$d/key"
done
# is NAME STATE [store]: what the switch is set to, and what the password store has been
# asked so far, once it is STATE and the store has been asked again: on a slow machine
# that is later than the step waits.  What is still not so after 30 s more is said as it is
# again: the panel as it is when it is opened, with no answer in it to move the rest
late='load std
fn lines {wc -l < $1}
fn late {and {! ~ $#w 0} {or {! ~ `{got} $2} {and {~ $3 store} {~ `{lines /tmp/secd} `{lines /tmp/last}}}}}
fn settle {w=(1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30); while {late $*} {w=${tl $w}; sleep 1}; cp /tmp/secd /tmp/last}
> /tmp/last'
say='fn got {if {ftest -e /tmp/st/unsigned} {echo off} {echo on}}
fn is {settle $*; cp /tmp/secd /tmp/secd.$1; shot $1; echo R $1 `{got}}
fn again {click 80 302; click 80 324; sleep 2}
fn off {click 248 353; sleep 6}
fn off2 {click 248 397; sleep 6}
fn pass {click 364 321; type $1}
fn pin {click 364 365; type $1}'
cat > "$T/strict/steps.sh" <<M
$late
$say
is start on
off; is none on
again; pass 'wrong pass'; off; is wrong on store
again; pass 'right pass'; off; is right off store
click 248 255; sleep 4; is turnedon on
M
cat > "$T/strict2/steps.sh" <<M
$late
$say
is start on
pass 'right pass'; off2; is nopin on store
again; pass 'right pass'; pin 9999; off2; is badpin on store
again; pass 'wrong pass'; pin 1234; off2; is badpass on store
M
cat > "$T/strict2b/steps.sh" <<M
$late
$say
is start on
mv /tmp/key /tmp/nokey
pass 'right pass'; pin 1234; off2; is nokey on store
mv /tmp/nokey /tmp/key
again; pass 'right pass'; pin 1234; off2; is both off store
M
# is: whether zoe is trusted; look: a developer looked up, from the panel's first screen
dsay='fn got {if {grep -s '\''^zoe '\'' /tmp/st/developers >[2] /dev/null} {echo on} {echo off}}
fn is {settle $*; cp /tmp/secd /tmp/secd.$1; shot $1; echo R $1 `{got}}
fn type {echo -n $1 > /dev/keyboard; sleep 2}
fn again {click 80 324; click 80 346; sleep 2}
fn look {click 364 99; type $1; click 218 131; sleep 2}'
cat > "$T/dev/steps.sh" <<M
$late
$dsay
fn trust {click 218 203; sleep 6}
fn untrust {click 218 131; sleep 6}
is start off
look /tmp/junk; click 364 171; type 'right pass'; trust; is junk off
again; look /tmp/zoe.pub; trust; is none off
again; click 364 171; type 'wrong pass'; trust; is wrong off store
again; click 364 171; type 'right pass'; trust; is right on store
again; look zoe; click 364 99; type 'wrong pass'; untrust; is rmwrong on store
again; click 364 99; type 'right pass'; untrust; is removed off store
M
cat > "$T/dev2/steps.sh" <<M
$late
$dsay
fn pass {click 364 171; type \$1}
fn pin {click 364 215; type \$1}
fn trust {click 218 247; sleep 6}
is start off
look /tmp/zoe.pub; pass 'right pass'; trust; is nopin off store
again; pass 'right pass'; pin 9999; trust; is badpin off store
mv /tmp/key /tmp/nokey
again; pass 'right pass'; pin 1234; trust; is nokey off store
mv /tmp/nokey /tmp/key
again; pass 'right pass'; pin 1234; trust; is both on store
M
for k in strict strict2 strict2b dev dev2; do
	SDL_VIDEODRIVER=dummy with_timeout 300 "$EMU" -c1 -pheap=256m -pimage=256m -g1000x800 -r"$ROOT" \
		/dis/sh.dis -c "bind -c /$T/$k /tmp; wm/wm sh /tests/wm/updates.sh ${k%b}" </dev/null >"$T/$k/log" 2>&1 &
done
wait
# the store was asked, since the step before, and its last word was this
asked() { [ "$(wc -l < "$T/$k/secd.$2")" -gt "$(wc -l < "$T/$k/secd.$1")" ] && tail -n 1 "$T/$k/secd.$2" | grep -q "$3"; }
both() { said "$2 $4" && asked "$1" "$2" "$3"; }
yes='authenticated: '; no='auth failed'
k=strict
is "no password: still on" said "none on"
is "a wrong one: refused, still on" both none wrong "$no" on
is "the right one: off from the next start" both wrong right "$yes" off
is "turned on again" said "turnedon on"
k=strict2
is "the account has its key" said "enrolled"
is "the password alone: still on" both start nopin "$yes" on
is "a wrong PIN: still on" both nopin badpin "$yes" on
is "the key and a wrong password: refused, still on" both badpin badpass "$no" on
k=strict2b
is "the key not there: still on" both start nokey "$yes" on
is "password, key and PIN: off from the next start" both nokey both "$yes" off
k=dev
is "a file that is no key: nobody trusted" said "junk off"
is "a developer, with no password: not trusted" said "none off"
is "a wrong one: refused, not trusted" both none wrong "$no" off
is "the right one: trusted" both wrong right "$yes" on
is "their key is in the password store, and not as it is" sh -c 'ls "$1"/sec/*/developers >/dev/null 2>&1 && ! grep -rqa mldsa87 "$1/sec"' - "$T/$k"
is "no longer trusted, with a wrong password: still are" both right rmwrong "$no" on
is "with the right one: no longer" both rmwrong removed "$yes" off
k=dev2
is "a developer, for an account with a key, the password alone: not trusted" both start nopin "$yes" off
is "a wrong PIN: not trusted" both nopin badpin "$yes" off
is "the key not there: not trusted" both badpin nokey "$yes" off
is "password, key and PIN: trusted" both nokey both "$yes" on
exit $rc
