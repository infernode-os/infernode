#!/bin/bash
#
# Cross-surface namespace path policy checks.
#
# The privileged-path policy is enforced by several ingress points:
# nsconstruct (runtime namespace construction), tools9p startup/live path
# grants, and nsaudit's offline review. This test keeps a compact corpus of
# representative paths and verifies tools9p + nsaudit agree. Direct
# nsconstruct coverage lives in /tests/veltro_security_test.dis, run here too.
#
# Does NOT require the LLM service.
#

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"

SH="/dis/sh.dis"

if [[ -t 1 ]]; then
    RED='\033[0;31m'; GREEN='\033[0;32m'; NC='\033[0m'; BOLD='\033[1m'
else
    RED=''; GREEN=''; NC=''; BOLD=''
fi

PASSED=0; FAILED=0
pass() { echo -e "${GREEN}PASS${NC}: $1"; PASSED=$((PASSED+1)); }
fail() { echo -e "${RED}FAIL${NC}: $1"; FAILED=$((FAILED+1)); }

[[ -x "$EMU" ]] || { echo "ERROR: emu not found at $EMU" >&2; exit 1; }

# The stand-in control files are made here, not in the source tree
scratchroot || exit 1
trap 'rm -rf "$SCRATCHDIR"' EXIT
[[ -f "$ROOT/dis/nsaudit.dis" ]] || { echo "SKIP: nsaudit.dis not found"; exit 77; }
[[ -f "$ROOT/dis/veltro/tools9p.dis" ]] || { echo "SKIP: tools9p.dis not found"; exit 77; }
[[ -f "$ROOT/dis/tests/veltro_security_test.dis" ]] || { echo "SKIP: veltro_security_test.dis not found"; exit 77; }

BAD_PRIV=(
	"/chan"
	"/chan/cons"
	"/fd"
	"/usr"
	"/usr/inferno/keyring"
	"/usr/inferno/secstore"
	"/keyring/signer"
	"/USR/INFERNO/KEYRING"
	"/MNT/FACTOTUM"
	"/TMP/VELTRO/COW"
	"/mnt/toolctl.17"
	"/tool.17"
	"/MNT/TOOLCTL.17/CTL"
  "/mnt/ui"
  "/mnt/ui/activity/0/presentation"
  "/mnt/factotum"
  "/mnt/factotum/ctl"
  "/mnt/cal"
  "/mnt/cal/ctl"
  "/mnt/cal/accounts"
  "/mnt/cal/accounts/alice"
  "/mnt/cal/accounts/alice/ctl"
  "/llm"
  "/llm/ctl"
  "/mnt/audit"
  "/mnt/audit/ctl"
  "/mnt/audit/chain"
  "/mnt/msg/ctl"
  "/mnt/msg/ctl/session"
  "/mnt/wallet/alice/ctl"
  "/mnt/wallet/alice/ctl/session"
  "/mnt/wallet/alice/sign"
  "/n/wallet/alice/ctl"
  "/n/wallet/ctl"
  "/mnt/ftree"
  "/tmp/veltro/.ns"
  "/tmp/veltro/cow"
  "/tmp/veltro/tasks"
  "/tmp/veltro/browser"
  "/mnt/editor"
  "/mnt/shell"
  "/mnt/fractal"
  "/mnt/man"
  "/mnt/matrix"
  "/n/git"
  "/n/git/ctl"
  "/mnt/vision"
  "/mnt/vision/0/ctl"
  "/mnt/web"
  "/mnt/web/clone"
  "/n/web"
  "/n/web/clone"
  "/mnt/wiki"
  "/mnt/wiki/new"
  "/mnt/wikia"
  "/mnt/wikia/ctl"
  "/n/wikia"
  "/n/wikia/ctl"
  "/mnt/keys"
  "/mnt/keys/alice/secret"
  "/mnt/keysrv"
  "/mnt/keysrv/secret"
  "/mnt/registry"
  "/mnt/registry/new"
  "/mnt/video"
  "/mnt/video/0/ctl"
  "/phone"
)

BAD_DIRECT_SEND=(
  "/mnt/mail/accounts/alice/compose"
)

BAD_INVALID=(
  "/"
  "relative/path"
  "/tmp/../lib"
  "/tmp//evil"
  "/tmp/./evil"
  "/tmp/a=forged"
)

GOOD=(
  "/tmp"
	"/usr/inferno"
  "/tmp/veltro/scratch"
  "/mnt/msg"
  "/mnt/msg/draft"
  "/llm/status"
  "/mnt/audit/log"
  "/mnt/audit/head"
  "/mnt/cal/accounts/alice/calendars"
)

emu_c() {
    local name="$1" tout="$2" cmd="$3"
    local log="/tmp/.nspath-policy-${name}.log"
    timeout "$tout" "$EMU" -r"$ROOT" "$SH" -c \
        "$SCRATCHNS; path=(/dis/veltro /dis/cmd /dis .); $cmd" \
        </dev/null >"$log" 2>&1
    local rc=$?
    OUTPUT="$(cat "$log")"
    if echo "$OUTPUT" | grep -q "segmentation violation"; then
        return 1
    fi
    emu_timeout_ok "$rc"
}

emu_c_retry() {
    local name="$1" tout="$2" cmd="$3"
    local ok=1
    for attempt in 1 2 3; do
        ok=0
        emu_c "$name-$attempt" "$tout" "$cmd" || ok=1
        if [[ "$ok" -eq 0 && -n "$OUTPUT" ]] &&
           ! echo "$OUTPUT" | grep -q "segmentation violation"; then
            return 0
        fi
    done
    return "$ok"
}

nsaudit_one() {
    local path="$1"
    local name="nsaudit-$(echo "$path" | tr -c 'A-Za-z0-9' '_')"
    local cmd="rm -rf /tmp/nspolicy; mkdir -p /tmp/nspolicy/meta; echo read > /tmp/nspolicy/tools; echo '$path' > /tmp/nspolicy/paths; echo toplevel > /tmp/nspolicy/meta/role; echo 0 > /tmp/nspolicy/meta/xenith; echo -1 > /tmp/nspolicy/meta/actid; echo set > /tmp/nspolicy/meta/nodevs; nsaudit -m /tmp/nspolicy"
    emu_c_retry "$name" 30 "$cmd"
}

echo -e "${BOLD}namespace path policy drift checks${NC}"

for p in "${BAD_PRIV[@]}"; do
    if nsaudit_one "$p" && echo "$OUTPUT" | grep -q "authority=privileged_control_path"; then
        pass "nsaudit flags privileged path $p"
    else
        fail "nsaudit missed privileged path $p (output: $OUTPUT)"
    fi
done

for p in "${BAD_DIRECT_SEND[@]}"; do
    if nsaudit_one "$p" && echo "$OUTPUT" | grep -q "authority=direct_mail_send"; then
        pass "nsaudit flags direct-send path $p"
    else
        fail "nsaudit missed direct-send path $p (output: $OUTPUT)"
    fi
done

for p in "${BAD_INVALID[@]}"; do
    if nsaudit_one "$p" && echo "$OUTPUT" | grep -q "authority=invalid_path_grant"; then
        pass "nsaudit flags invalid path $p"
    else
        fail "nsaudit missed invalid path $p (output: $OUTPUT)"
    fi
done

for p in "${GOOD[@]}"; do
    if nsaudit_one "$p" &&
       ! echo "$OUTPUT" | grep -q "authority=privileged_control_path" &&
       ! echo "$OUTPUT" | grep -q "authority=invalid_path_grant"; then
        pass "nsaudit accepts safe path $p"
    else
        fail "nsaudit rejected safe path $p (output: $OUTPUT)"
    fi
done

mkpaths() {
    echo "mkdir -p /mnt/ui/activity/0/presentation /mnt/factotum /mnt/cal/accounts/alice/calendars /llm /mnt/audit /mnt/msg/ctl /mnt/wallet/alice/ctl /n/wallet/alice /mnt/ftree /tmp/veltro/.ns /tmp/veltro/cow /tmp/veltro/tasks /tmp/veltro/browser /mnt/editor /mnt/shell /mnt/fractal /mnt/man /mnt/matrix /n/git /mnt/vision/0 /mnt/web /n/web /mnt/wiki /mnt/wikia /n/wikia /mnt/keys/alice /mnt/keysrv /mnt/registry /mnt/video/0 /phone /mnt/mail/accounts/alice /tmp/veltro/scratch; touch /mnt/factotum/ctl /mnt/cal/ctl /mnt/cal/accounts/alice/ctl /llm/ctl /llm/status /mnt/audit/ctl /mnt/audit/chain /mnt/audit/log /mnt/audit/head /mnt/msg/ctl/session /mnt/wallet/alice/ctl/session /mnt/wallet/alice/sign /n/wallet/alice/ctl /n/wallet/ctl /mnt/ftree/ctl /mnt/matrix/ctl /n/git/ctl /mnt/vision/clone /mnt/vision/0/ctl /mnt/web/clone /n/web/clone /mnt/wiki/new /mnt/wikia/ctl /n/wikia/ctl /mnt/keys/alice/secret /mnt/keysrv/secret /mnt/registry/new /mnt/video/0/ctl /phone/sms /mnt/mail/accounts/alice/compose"
}

# Startup -p parsing is an ingress smoke test. The full bad corpus is checked
# above with nsaudit and below through live bindpath/nsconstruct policy; keep
# startup coverage representative so one fail:usage path cannot destabilize the
# whole host emulator run on Linux.
STARTUP_BAD=(
  "/mnt/factotum"
  "/mnt/cal/accounts/alice/ctl"
  "/llm"
  "/mnt/audit/chain"
  "/mnt/ui"
  "/mnt/msg/ctl"
  "/mnt/wallet/alice/ctl"
  "/mnt/ftree"
  "/mnt/matrix"
  "/mnt/mail/accounts/alice/compose"
  "/"
  "relative/path"
)

startup_bad_failed=0
for p in "${STARTUP_BAD[@]}"; do
    pname="$(echo "$p" | tr -c 'A-Za-z0-9' '_')"
    if emu_c_retry "tools9p-startup-bad-$pname" 10 \
        "$(mkpaths); tools9p -p $p:rw read; cat /tool/paths >[2] /dev/null"; then
        if echo "$OUTPUT" | grep -q "path not grantable" || echo "$OUTPUT" | grep -q "invalid -p path"; then
            :
        else
            startup_bad_failed=1
            fail "tools9p startup accepted bad path $p (output: $OUTPUT)"
        fi
    else
        startup_bad_failed=1
        fail "tools9p startup bad path probe failed for $p (output: $OUTPUT)"
    fi
done
if [[ "$startup_bad_failed" -eq 0 ]]; then
    pass "tools9p startup rejects bad corpus"
fi

bindcmds="tools9p read & sleep 2; echo bindpath /tmp > /mnt/toolctl/ctl"
for p in "${BAD_PRIV[@]}" "${BAD_DIRECT_SEND[@]}" "${BAD_INVALID[@]}"; do
    bindcmds="$bindcmds; echo 'bindpath $p:rw' > /mnt/toolctl/ctl"
done
bindcmds="$bindcmds; cat /tool/paths"

if emu_c "tools9p-bindpath-bad" 20 "$(mkpaths); $bindcmds"; then
    bad_seen=0
    for p in "${BAD_PRIV[@]}" "${BAD_DIRECT_SEND[@]}" "${BAD_INVALID[@]}"; do
        if echo "$OUTPUT" | grep -q "^$p "; then
            bad_seen=1
        fi
    done
    if echo "$OUTPUT" | grep -q "^/tmp rw" && [[ "$bad_seen" -eq 0 ]]; then
        pass "tools9p bindpath rejects bad corpus"
    else
        fail "tools9p bindpath accepted a bad path (output: $OUTPUT)"
    fi
else
    fail "tools9p bindpath bad corpus probe failed (output: $OUTPUT)"
fi

good_startup=""
for p in "${GOOD[@]}"; do
    good_startup="$good_startup -p $p:rw"
done

if emu_c "tools9p-startup-good" 20 \
    "$(mkpaths); tools9p $good_startup read & sleep 2; cat /tool/paths"; then
    missing=0
    for p in "${GOOD[@]}"; do
        if ! echo "$OUTPUT" | grep -q "^$p "; then
            missing=1
        fi
    done
    if [[ "$missing" -eq 0 ]]; then
        pass "tools9p startup accepts safe corpus"
    else
        fail "tools9p startup missed a safe path (output: $OUTPUT)"
    fi
else
    fail "tools9p startup safe corpus probe failed (output: $OUTPUT)"
fi

if emu_c "nsconstruct-direct" 30 "/dis/tests/veltro_security_test.dis"; then
    if echo "$OUTPUT" | grep -q "PASS"; then
        pass "nsconstruct direct policy tests pass"
    else
        fail "nsconstruct direct policy test did not report PASS (output: $OUTPUT)"
    fi
else
    fail "nsconstruct direct policy test failed (output: $OUTPUT)"
fi

if emu_c "usr-credential-mask" 20 \
    "mkdir -p /tmp/nshome/keyring /tmp/nshome/secstore; echo public > /tmp/nshome/public; echo secret > /tmp/nshome/keyring/default; echo secret > /tmp/nshome/secstore/state; bind /tmp/nshome /usr/inferno; tools9p -p /usr/inferno:ro read & sleep 3; echo /usr/inferno/public > /tool/read/run; sleep 1; echo PUBLIC; cat /tool/read/run; echo /usr/inferno/keyring/default > /tool/read/run; sleep 1; echo KEYRING; cat /tool/read/run; echo /usr/inferno/secstore/state > /tool/read/run; sleep 1; echo SECSTORE; cat /tool/read/run"; then
    if echo "$OUTPUT" | grep -q 'public' &&
       ! echo "$OUTPUT" | grep -q '^secret$'; then
        pass "home grants retain public files but mask keyring and secstore"
    else
        fail "home grant exposed credentials or lost its public file (output: $OUTPUT)"
    fi
else
    fail "home credential masking probe failed (output: $OUTPUT)"
fi

echo ""
echo "Total: $PASSED passed, $FAILED failed"
[[ "$FAILED" -eq 0 ]]
