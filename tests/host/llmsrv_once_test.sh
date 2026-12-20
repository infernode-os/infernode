#!/bin/sh
#
# llmsrv_once_test.sh — the LLM service is started once, and finds a key
# that arrives after it started.
#
# llmsrv looked for its API key when it started and exited without one.
# A login screen's boot has the key in secstore until the user unlocks
# it, after the login profile has run; so the service was started again
# after the login, by lib/lucifer/boot.sh, and by wm/logon, and once more
# by lib/xen/boot.sh in a standalone Xenith.  Where the first start had
# worked (a backend that needs no key, a key in the host's environment)
# each later one mounted over it and the server before it ran on,
# unreachable: 2, 4, then 6 Llmsrv processes.
#
#   one login shell's session, backend=openai (no key needed):
#     one Llmsrv (2 procs), a session made
#   the scripts after the profile start no other: lib/xen/boot.sh, the
#     session (lib/lucifer/boot.sh, lib/sh/session, lib/lucifer/start.sh)
#     and wm/logon none
#   backend=api with no key anywhere: llmsrv runs and is mounted; a request
#     is answered "no API key"; the key put in factotum afterwards (as the
#     login screen does) is found by the next request, which then goes to
#     the backend (a port on this machine nobody serves: an error that is
#     not "no API key")
#
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
[ -f "$ROOT/dis/llmsrv.dis" ] || { echo "SKIP: llmsrv not built"; exit 77; }

T=$(mktemp -d)
EMUPID=
trap 'rm -rf "$T"; [ -n "$EMUPID" ] && kill "$EMUPID" 2>/dev/null; true' EXIT HUP INT TERM

status=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; status=1; }

# run home out command [shflag] — sh -l (or as shflag says) with
# HOME=home, then the command; wait for the marker
run() {
	home=$1
	out=$2
	cmd=$3
	fl=${4:--l}
	env -u ANTHROPIC_API_KEY -u OPENAI_API_KEY -u SECSTORE_PASSWORD HOME="$home" \
		"$EMU" -c1 -r"$ROOT" /dis/sh.dis $fl -c "$cmd; echo '=== LLM DONE'; echo halt > /dev/sysctl" \
		</dev/null >"$out" 2>&1 &
	EMUPID=$!
	i=0
	while [ $i -lt 90 ] && ! grep -q '=== LLM DONE' "$out"; do
		sleep 1
		i=$((i + 1))
	done
	kill "$EMUPID" 2>/dev/null
	wait "$EMUPID" 2>/dev/null
	EMUPID=
}

conf() {	# conf home lines...
	h=$1
	shift
	mkdir -p "$h/.infernode/lib/ndb"
	printf '%s\n' "$@" > "$h/.infernode/lib/ndb/llm"
}

nllm='ps | grep Llmsrv | wc -l'

# One session's start
H=$T/openai
conf "$H" mode=local backend=openai 'url=http://127.0.0.1:9/v1' model=x
run "$H" "$T/openai.out" "echo procs \`{$nllm}; a=\`{cat /mnt/llm/new}; echo session \$#a"
if grep -q '^procs 2$' "$T/openai.out" && grep -q '^session 1$' "$T/openai.out"; then
	pass "the login profile starts one llmsrv, and a session is made"
else
	fail "the login profile's llmsrv"; tail -12 "$T/openai.out"
fi

# The boots after the profile start no other: Xenith's and the Lucifer
# boot's not at all (a board's profile is this one too)
if grep -q 'llmsrv' "$ROOT/lib/xen/boot.sh" && grep -v '^[[:space:]]*#' "$ROOT/lib/xen/boot.sh" | grep -q 'llmsrv'; then
	fail "lib/xen/boot.sh starts the model again"
else
	pass "lib/xen/boot.sh does not start the model again"
fi
if cat "$ROOT/lib/lucifer/boot.sh" "$ROOT/lib/sh/session" "$ROOT/lib/lucifer/start.sh" | grep -v '^[[:space:]]*#' | grep -q 'llmsrv'; then
	fail "the session (lib/lucifer/boot.sh, lib/sh/session, lib/lucifer/start.sh) starts the model again"
else
	pass "the session (lib/lucifer/boot.sh, lib/sh/session, lib/lucifer/start.sh) does not start the model again"
fi
n=$(grep -v '^[[:space:]]*#' "$ROOT/lib/sh/profile" | grep -c 'llmsrv')
if [ "$n" = 1 ]; then
	pass "the login profile starts the model in one place"
else
	fail "the login profile names llmsrv $n times"
fi
if grep -q 'ensurellmsrv\|starting llmsrv' "$ROOT/appl/wm/logon.b"; then
	fail "wm/logon still starts llmsrv"
else
	pass "wm/logon starts no llmsrv"
fi

# No key at start; one put in factotum later is found.  Started by hand,
# not by the profile, so that it is told to dial a port nobody serves on
# this machine and not the real backend.
H=$T/api
mkdir -p "$H"
run "$H" "$T/api.out" "load std; bind -a '#I' /net; ndb/cs; auth/factotum; llmsrv -u http://127.0.0.1:9 >[2] /dev/null; echo procs \`{$nllm}; a=\`{cat /mnt/llm/new}; echo hello > /mnt/llm/\$a/ask >[2] /tmp/err1; cat /mnt/llm/\$a/ask >> /tmp/err1 >[2=1]; echo before; cat /tmp/err1; echo 'key proto=pass service=anthropic user=x !password=sk-test' > /mnt/factotum/ctl; b=\`{cat /mnt/llm/new}; echo hello > /mnt/llm/\$b/ask >[2] /tmp/err2; cat /mnt/llm/\$b/ask >> /tmp/err2 >[2=1]; echo after; cat /tmp/err2" -n
if grep -q '^procs 2$' "$T/api.out"; then
	pass "with no key llmsrv runs and is mounted"
else
	fail "with no key llmsrv is not running"; tail -12 "$T/api.out"
fi
if sed -n '/^before$/,/^after$/p' "$T/api.out" | grep -q 'no API key'; then
	pass "a request with no key is answered: no API key"
else
	fail "a request with no key was not told so"; sed -n '/^before$/,$p' "$T/api.out" | head -12
fi
after=$(sed -n '/^after$/,/^=== LLM DONE$/p' "$T/api.out")
if printf '%s\n' "$after" | grep -q 'Error:' && ! printf '%s\n' "$after" | grep -q 'no API key'; then
	pass "a key put in factotum after the start is found by the next request (which goes to the backend)"
else
	fail "a key put in factotum after the start was not used"; printf '%s\n' "$after" | head -8
fi
exit $status
