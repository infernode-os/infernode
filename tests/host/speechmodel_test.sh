#!/bin/sh
#
# speechmodel_test.sh — speechmodel(1): the catalogue listed; a name not
# in it refused; with SPEECHMODEL_NET=1 (it fetches 74 MB from the
# network) the smallest model fetched in pieces into an empty directory
# and kept with the catalogue's SHA-256.
#
# Usage: tests/host/speechmodel_test.sh [emu-binary]
#
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
. tests/host/common.sh 2>/dev/null || true
EMU="${1:-$ROOT/emu/Linux/o.emu}"
[ -x "$EMU" ] || EMU=$(ls "$ROOT"/emu/*/o.emu 2>/dev/null | head -1)
[ -x "$EMU" ] || { echo "SKIP: no emulator"; exit 0; }
T=$(mktemp -d "$ROOT/tmp/speechmodel.XXXXXX" 2>/dev/null || mktemp -d)
trap 'rm -rf "$T"' EXIT
failed=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; failed=1; }
mkdir -p "$T/m"
net=""
[ "${SPEECHMODEL_NET:-0}" = 1 ] && net="bind -a '#I' /net; ndb/cs; speechmodel -p /tmp/prog ggml-tiny.en.bin > /tmp/fetch >[2=1]; speechmodel > /tmp/list2;"
# a model in several files (a line "with" for each of the others), as
# if fetched, in a directory of its own: removed, all of it goes
mkdir -p "$T/w"
for f in parakeet-tdt-0.6b-v2.onnx parakeet-tdt-0.6b-v2.decoder parakeet-tdt-0.6b-v2.joiner parakeet-tdt-0.6b-v2.tokens ggml-base.en.bin; do echo x > "$T/w/$f"; done
SDL_VIDEODRIVER=dummy timeout 300 "$EMU" -c1 -r"$ROOT" /dis/sh.dis -c "load std; bind -c '#U*$T' /tmp; bind -c '#U*$T/m' /lib/speech/models; speechmodel > /tmp/list; speechmodel nosuch.bin > /tmp/bad >[2=1]; $net bind -c '#U*$T/w' /lib/speech/models; speechmodel -d parakeet-tdt-0.6b-v2.onnx >[2] /tmp/del.err; ls /lib/speech/models > /tmp/left; echo R done > /tmp/done; echo halt > /dev/sysctl" </dev/null >"$T/log" 2>&1
[ -f "$T/done" ] || { fail "the driver did not finish"; tail -5 "$T/log"; exit 1; }
grep -q '^model	ggml-base.en.bin	141 MB	not fetched' "$T/list" && grep -q '^model	ggml-tiny.en.bin	74 MB	not fetched' "$T/list" &&
	pass "the catalogue listed, nothing fetched in an empty directory" || fail "list: $(cat "$T/list")"
grep -q '^model	parakeet-tdt-0.6b-v2.onnx	622 MB' "$T/list" && [ "$(grep -c '^with	parakeet-tdt-0.6b-v2\.' "$T/list")" = 3 ] &&
	pass "a model in several files listed with the files that come with it" || fail "the Parakeet lines: $(grep parakeet "$T/list")"
[ "$(sed 's|.*/||' "$T/left" | tr '\n' ' ')" = "ggml-base.en.bin " ] &&
	pass "removing such a model removes its other files and nothing else" || fail "left after -d: $(cat "$T/left" | tr '\n' ' ') $(cat "$T/del.err" 2>/dev/null)"
grep -q 'no model nosuch.bin' "$T/bad" && pass "a name not in the catalogue refused" || fail "nosuch: $(cat "$T/bad")"
if [ -n "$net" ]; then
	want=$(awk '$1 == "ggml-tiny.en.bin" {print $3}' lib/speech/catalog)
	got=$(sha256sum "$T/m/ggml-tiny.en.bin" 2>/dev/null | cut -d' ' -f1)
	[ -n "$want" ] && [ "$got" = "$want" ] && pass "ggml-tiny.en.bin fetched in pieces, its SHA-256 the catalogue's" || fail "fetch: $(cat "$T/fetch") sha '$got'"
	grep -q '^ggml-tiny.en.bin 77704715 77704715' "$T/prog" && pass "progress written to the end" || fail "progress: $(cat "$T/prog")"
	grep -q '^model	ggml-tiny.en.bin	74 MB	here' "$T/list2" && pass "and listed as here" || fail "list after: $(cat "$T/list2")"
	ls -a "$T/m" | grep -q part && fail "a part file left" || pass "no part file left"
else
	echo "SKIP: the fetch itself (SPEECHMODEL_NET=1: 74 MB from the network)"
fi
# A server the user did not allow (tls(2): CNSA's question answered no):
# asked once, not once a try, and said plainly; one allowed just now is
# connected to again at once.  The web client is tests/webrefuse.b.
if [ -f "$ROOT/tests/webrefuse.dis" ]; then
	mkdir -p "$T/r"
	SDL_VIDEODRIVER=dummy timeout 120 "$EMU" -c1 -r"$ROOT" /dis/sh.dis -c "load std; bind -c '#U*$T' /tmp; bind -c '#U*$T/r' /lib/speech/models; bind /tests/webrefuse.dis /dis/lib/webclient.dis
		echo refuse > /tmp/webmode; speechmodel ggml-tiny.en.bin > /tmp/refused >[2=1]; cp /tmp/webcalls /tmp/calls.refuse; rm /tmp/webcalls
		echo allowthenrefuse > /tmp/webmode; speechmodel ggml-tiny.en.bin > /tmp/allowed >[2=1]; cp /tmp/webcalls /tmp/calls.allow
		echo R done > /tmp/done2; echo halt > /dev/sysctl" </dev/null >"$T/log2" 2>&1
	if [ -f "$T/done2" ]; then
		[ "$(wc -l < "$T/calls.refuse")" = 1 ] && grep -q 'comes from huggingface.co, which was not allowed' "$T/refused" &&
			pass "a server not allowed: asked once, and said which server" ||
			fail "a refusal: $(wc -l < "$T/calls.refuse") requests, said: $(cat "$T/refused")"
		[ "$(wc -l < "$T/calls.allow")" = 2 ] && pass "a server allowed just now is connected to again at once" ||
			fail "allowed now: $(wc -l < "$T/calls.allow") requests"
		ls -a "$T/r" | grep -q part && fail "a part file left after a refusal" || pass "no part file left after a refusal"
	else
		fail "the refusal's driver did not finish"; tail -5 "$T/log2"
	fi
fi

exit $failed
