#!/bin/sh
#
# profile_user_test.sh — the user's own profile is run at the end of the
# login profile, and the template the tree used to seed is not.
#
# lib/sh/profile ran $home/lib/profile until 2026-01-21, when a debugging
# cut of it dropped the line; nothing put it back, so a user's profile,
# seeded into every home since August, was never run.  The seeded file was
# the 2006 tree's: it started Acme on $home/README and halted the emulator
# when Acme exited, so the line could not simply come back.
#
# Each case runs the real profile (sh -l) and a command after it:
#   a fresh home            seeded with the template (no Acme, no halt);
#                           the login shell is alive after the profile
#   the user's profile      what it sets is in the login shell
#   a profile that fails    the command says so, the lines after it run,
#                           the login goes on; one that raises, too
#   the login profile       a raise in it said; a false last test not
#   the old template        replaced at login (an unedited copy); no Acme,
#                           no halt
#   an edited old copy      kept as it is
#
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
[ -f "$ROOT/dis/sh.dis" ] || { echo "SKIP: dis tree not built"; exit 77; }

T=$(mktemp -d)
EMUPID=
trap 'rm -rf "$T"; [ -n "$EMUPID" ] && kill "$EMUPID" 2>/dev/null; true' EXIT HUP INT TERM

status=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; status=1; }

# runprofile home out — sh -l with HOME=home, then the checks; emu does
# not exit after the profile's services start, so wait for the marker
runprofile() {
	home=$1
	out=$2
	env HOME="$home" "$EMU" -c0 -r"$ROOT" /dis/sh.dis -l -c \
		"echo 'userprof:' \$userprof; ps | grep -i acme; echo '=== USER DONE'" \
		</dev/null >"$out" 2>&1 &
	EMUPID=$!
	i=0
	while [ $i -lt 60 ] && ! grep -q '=== USER DONE' "$out"; do
		sleep 1
		i=$((i + 1))
	done
	kill "$EMUPID" 2>/dev/null
	wait "$EMUPID" 2>/dev/null
	EMUPID=
}

prof() { echo "$1/.infernode/usr/inferno/lib/profile"; }

# The template the tree seeded from 2026-11-02 to 2026-12-17, as it was.
oldtemplate() {
	cat <<'OLD'
#!/dis/sh.dis
load std
autoload=std

bind -c /dis /dis
bind -a '#z' /dev
bind -c '#splumber' /chan
bind -a '#^' /chan
if {ftest -d '#A'}{
	bind -a '#A' /dev
}

run $home/lib/functions
if {! ftest -f /net/dns}{
	ndb/dns -r
}
if {! ftest -f /net/cs}{
	ndb/cs
}
if {! ftest -f /mnt/factotum/proto}{
	auth/factotum
}

if {! ftest -d /fonts/lucidasans}{
	echo 'No Inferno fonts found. Run setupfonts to copy /fonts from www.vitanuova.com Inferno distribution.'
	acme-font=/fonts/vera/Vera/unicode.14.font
	acme-Font=/fonts/vera/VeraMono/VeraMono.14.font
}

acme -a $home $home/README 
sleep 1
waitid = `{sed '' /prog/*/status | sort -n | grep Acme | sed 1q | sed 's/^ +([0-9]+) +.*/\1/'}
read < /prog/^$waitid^/wait
sleep 2
echo halt > /dev/sysctl
OLD
}

alive() {	# alive out name
	if grep -q '=== USER DONE' "$1"; then pass "$2: the login shell runs after the profile"
	else fail "$2: the login did not reach its command"; tail -15 "$1"; fi
	if grep -q '[[:space:]]Acme' "$1"; then fail "$2: Acme was started"; else pass "$2: no Acme"; fi
}

# A fresh home: seeded with the template, which sets nothing
H=$T/fresh
mkdir -p "$H"
runprofile "$H" "$T/fresh.out"
alive "$T/fresh.out" "fresh home"
if [ -f "$(prof "$H")" ] && ! grep -q 'acme -a' "$(prof "$H")"; then
	pass "fresh home: seeded with the template"
else
	fail "fresh home: not seeded with the template"
fi

# The user's profile is run in the login shell
echo 'userprof=ran' >> "$(prof "$H")"
runprofile "$H" "$T/run.out"
if grep -q '^userprof: ran$' "$T/run.out"; then
	pass "the user's profile is run, in the login shell"
else
	fail "the user's profile was not run"
	tail -15 "$T/run.out"
fi

# A command that fails says so; the lines after it run; the login goes on
printf 'ls /no/such/file\nuserprof=after\n' > "$(prof "$H")"
runprofile "$H" "$T/fail.out"
alive "$T/fail.out" "a failing command"
if grep -q "^ls: .*/no/such/file" "$T/fail.out" && grep -q '^userprof: after$' "$T/fail.out"; then
	pass "a failing command is said, and the lines after it run"
else
	fail "a failing command was not said, or stopped the profile"
	tail -15 "$T/fail.out"
fi

# One that raises ends itself, not the login
printf "userprof=raised\nraise 'fail:user profile'\nuserprof=unreached\n" > "$(prof "$H")"
runprofile "$H" "$T/raise.out"
alive "$T/raise.out" "a raising profile"

# The login profile itself: a raise in it ends it, and is said (it ended
# silently: #737's login had no services and nothing said why); a
# profile whose last command's status is not empty (a test that is
# false) is not taken for one that raised.
R="$ROOT/tmp/profile_user_test.$$"
mkdir -p "$R"
printf "load std\necho first\nraise 'fail:boom'\necho unreached\n" > "$R/raises"
printf "load std\necho first\n~ a b\n" > "$R/ends"
for p in raises ends; do
	"$EMU" -c0 -r"$ROOT" /dis/sh.dis -c "bind /tmp/profile_user_test.$$/$p /lib/sh/profile; sh -l -c 'echo after'; echo halt > /dev/sysctl" \
		</dev/null >"$T/sh-$p.out" 2>&1
done
rm -rf "$R"
if grep -q '^sh: /lib/sh/profile: boom: the rest of it was not run$' "$T/sh-raises.out" && ! grep -q unreached "$T/sh-raises.out" && grep -q '^after$' "$T/sh-raises.out"; then
	pass "a raise in the login profile is said, the rest of it not run, and the shell goes on"
else
	fail "a raise in the login profile"; grep -v fsqid "$T/sh-raises.out" | tail -5
fi
if grep -q 'sh: /lib/sh/profile' "$T/sh-ends.out" || ! grep -q '^after$' "$T/sh-ends.out"; then
	fail "a login profile whose last status is not empty was reported"; grep -v fsqid "$T/sh-ends.out" | tail -5
else
	pass "a login profile whose last status is not empty is not reported"
fi

# The old template, never edited: replaced, not run
H=$T/old
mkdir -p "$H"
runprofile "$H" "$T/seed.out"
oldtemplate > "$(prof "$H")"
runprofile "$H" "$T/old.out"
alive "$T/old.out" "an old template"
if ! grep -q 'acme -a' "$(prof "$H")"; then
	pass "an unedited old template is replaced"
else
	fail "an unedited old template was kept"
fi

# An edited old copy is the user's: kept
H=$T/edited
mkdir -p "$H"
runprofile "$H" "$T/seed2.out"
{ oldtemplate | sed '/^acme -a/,$d'; echo 'userprof=edited'; } > "$(prof "$H")"
cp "$(prof "$H")" "$T/edited.before"
runprofile "$H" "$T/edited.out"
if cmp -s "$(prof "$H")" "$T/edited.before" && grep -q '^userprof: edited$' "$T/edited.out"; then
	pass "an edited copy is kept, and run"
else
	fail "an edited copy was changed or not run"
	tail -15 "$T/edited.out"
fi

exit $status
