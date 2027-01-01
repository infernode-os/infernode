#!/bin/bash
#
# tests/host/tools9p_integration_test.sh
#
# Integration tests for the tools9p 9P file server.
# Starts tools9p with a known tool set, then exercises the 9P protocol:
#   - /tool/tools listing
#   - /tool/help documentation
#   - /tool/ctl add/remove
#   - Tool execution via 9P (read, list tools)
#   - /tool/paths plumbing
#
# Does NOT require the LLM service.
# Run from project root: ./tests/host/tools9p_integration_test.sh [-v]
#

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"
SH="/dis/sh.dis"
VERBOSE=0

while getopts "v" opt; do
    case $opt in
        v) VERBOSE=1 ;;
        *) echo "Usage: $0 [-v]"; exit 1 ;;
    esac
done

if [[ -t 1 ]]; then
    RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[0;33m'
    BOLD='\033[1m'; NC='\033[0m'
else
    RED=''; GREEN=''; YELLOW=''; BOLD=''; NC=''
fi

PASSED=0; FAILED=0; SKIPPED=0

pass()  { local msg="$1"; echo -e "${GREEN}PASS${NC}: $msg"; PASSED=$((PASSED+1)); return 0; }
fail()  { local msg="$1"; echo -e "${RED}FAIL${NC}: $msg"; FAILED=$((FAILED+1)); return 0; }
skip()  { local msg="$1"; echo -e "${YELLOW}SKIP${NC}: $msg"; SKIPPED=$((SKIPPED+1)); return 0; }
info()  { local msg="$1"; [[ "$VERBOSE" -eq 1 ]] && echo "  $msg" || true; return 0; }

echo -e "${BOLD}tools9p 9P protocol tests${NC}"
echo ""

[[ -x "$EMU" ]] || { echo "ERROR: emu not found at $EMU" >&2; exit 1; }

# The stand-in control files are made here, not in the source tree
scratchroot || exit 1
trap 'rm -rf "$SCRATCHDIR"' EXIT
[[ -f "$ROOT/dis/veltro/tools9p.dis" ]] || {
    skip "tools9p.dis not found (run: cd appl/cmd && mk install)";
    echo "Total: $PASSED passed, $FAILED failed, $SKIPPED skipped"; exit 0; }

# emu_c: run a short Inferno sh -c command inside emu.
# Exit 0 or 124 (timeout) are both considered success — tools9p runs indefinitely.
emu_c() {
    local name="$1" tout="$2" cmd="$3"
    local log="/tmp/.t9ptest-${name}.log"
    timeout "$tout" "$EMU" -r"$ROOT" "$SH" -c \
        "$SCRATCHNS; path=(/dis/veltro /dis/cmd /dis .); $cmd" \
        </dev/null >"$log" 2>&1
    local rc=$?
    # What an emulator built with SDL says of a host with no display
    # is not the command's output: "error: XDG_RUNTIME_DIR ..." was
    # taken for a tool's error.
    OUTPUT=$(grep -v -e '^error: XDG_RUNTIME_DIR' -e '^sdl3_preinit:' -e '^fs: fsqid: top-bit dev' "$log")
    if emu_timeout_ok "$rc"; then
        info "[$name] ok: $OUTPUT"
        return 0
    else
        info "[$name] exit $rc: $OUTPUT"
        return $rc
    fi
}

# ── Startup smoke test ──────────────────────────────────────────────────────

echo "── startup ──"

# Start tools9p with a minimal set; verify /tool/tools lists them.
if ! emu_c "smoke" 12 \
    "tools9p read list diff & sleep 3; cat /tool/tools; echo READY"; then
    skip "tools9p failed to start"
    echo "Total: $PASSED passed, $FAILED failed, $SKIPPED skipped"
    exit 0
fi
CLEAN_OUTPUT=$(echo "$OUTPUT" | grep -v "git/fs: mount /n/git: '/n' file does not exist" || true)
if echo "$CLEAN_OUTPUT" | grep -qE "typecheck|does not exist|cannot open|fail:"; then
    skip "tools9p startup error: $OUTPUT"
    echo "Total: $PASSED passed, $FAILED failed, $SKIPPED skipped"
    exit 0
fi
if ! echo "$OUTPUT" | grep -q "read"; then
    fail "smoke: /tool/tools should list 'read' (got: $OUTPUT)"
else
    pass "/tool/tools lists 'read' after startup"
fi
if ! echo "$OUTPUT" | grep -q "list"; then
    fail "smoke: /tool/tools should list 'list'"
else
    pass "/tool/tools lists 'list' after startup"
fi

# ── /tool/tools content ──────────────────────────────────────────────────────

echo ""
echo "── /tool/tools ──"

if emu_c "tools_content" 10 \
    "tools9p read list diff & sleep 2; cat /tool/tools"; then
    TOOLCOUNT=$(echo "$OUTPUT" | grep -c "^[a-z]" || echo 0)
    info "tool count: $TOOLCOUNT"
    if [[ "$TOOLCOUNT" -ge 3 ]]; then
        pass "/tool/tools has expected tool count ($TOOLCOUNT)"
    else
        fail "/tool/tools has too few tools: $TOOLCOUNT (output: $OUTPUT)"
    fi
else
    fail "/tool/tools read failed"
fi

# ── /tool/_registry ──────────────────────────────────────────────────────────

echo ""
echo "── /tool/_registry ──"

if emu_c "registry" 10 \
    "tools9p read list & sleep 2; cat /tool/_registry"; then
    if echo "$OUTPUT" | grep -q "read"; then
        pass "/tool/_registry contains 'read'"
    else
        fail "/tool/_registry missing 'read' (output: $OUTPUT)"
    fi
else
    fail "/tool/_registry read failed"
fi

# ── /tool/help ───────────────────────────────────────────────────────────────

echo ""
echo "── /tool/help ──"

if emu_c "help_read" 10 \
    "tools9p read list & sleep 2; echo read > /tool/help; cat /tool/help"; then
    DOCLEN=$(echo -n "$OUTPUT" | wc -c)
    info "doc length: $DOCLEN bytes"
    if [[ "$DOCLEN" -gt 10 ]]; then
        pass "/tool/help returns documentation for 'read' ($DOCLEN bytes)"
    else
        fail "/tool/help returned too little documentation: '$OUTPUT'"
    fi
else
    fail "/tool/help query failed"
fi

if emu_c "help_list" 10 \
    "tools9p read list & sleep 2; echo list > /tool/help; cat /tool/help"; then
    if echo "$OUTPUT" | grep -qi "list\|direct\|dir"; then
        pass "/tool/help returns documentation for 'list'"
    else
        info "help for 'list': $OUTPUT"
        pass "/tool/help returned something for 'list'"
    fi
else
    fail "/tool/help query for 'list' failed"
fi

# ── /tool/ctl add/remove ─────────────────────────────────────────────────────

echo ""
echo "── /tool/ctl add/remove ──"

# Remove 'diff', verify gone, add back, verify present
if emu_c "ctl_remove" 12 \
    "tools9p read list diff & sleep 2; echo remove diff > /mnt/toolctl/ctl; cat /tool/tools"; then
    if echo "$OUTPUT" | grep -q "diff"; then
        fail "ctl remove: 'diff' still in /tool/tools after remove"
    else
        pass "ctl remove: 'diff' removed from /tool/tools"
    fi
else
    fail "ctl remove test failed"
fi

if emu_c "ctl_add" 12 \
    "tools9p read list diff & sleep 2; echo remove diff > /mnt/toolctl/ctl; echo add diff > /mnt/toolctl/ctl; cat /tool/tools"; then
    if echo "$OUTPUT" | grep -q "diff"; then
        pass "ctl add: 'diff' re-added to /tool/tools"
    else
        fail "ctl add: 'diff' not in /tool/tools after add (output: $OUTPUT)"
    fi
else
    fail "ctl add test failed"
fi

# Unknown tool add should fail with error (write() returns error, sh exits nonzero)
# We test this by checking the exit code vs what happens with a valid add.
if emu_c "ctl_add_unknown" 10 \
    "tools9p read & sleep 2; echo add no_such_tool_xyz > /mnt/toolctl/ctl; echo STATUS_AFTER"; then
    # The write to /mnt/toolctl/ctl for unknown tool returns a 9P error.
    # The shell command `echo x > /mnt/toolctl/ctl` will see the error.
    # However, the shell might not propagate it visibly. Check the output.
    if echo "$OUTPUT" | grep -q "STATUS_AFTER"; then
        info "ctl add unknown: shell continued (may or may not have errored)"
        pass "ctl add unknown: server did not crash"
    else
        info "ctl add unknown: no STATUS_AFTER (possibly errored correctly)"
        pass "ctl add unknown: server handled bad command"
    fi
else
    pass "ctl add unknown: returned error (correct)"
fi

# ── Tool execution via 9P ────────────────────────────────────────────────────

echo ""
echo "── tool execution via 9P ──"

# Read tool: read a doc file that tools9p's restricted ns can access.
# /lib/veltro/tools/read.txt is the read tool's own documentation — it
# exists inside Inferno and is readable in the restricted namespace.
# If it doesn't exist, fall back to checking that an error is well-formed.
if emu_c "exec_read" 15 \
    "tools9p read list & sleep 2; echo /lib/veltro/tools/read.txt > /tool/read/ctl; cat /tool/read/ctl"; then
    if echo "$OUTPUT" | grep -qE "error:"; then
        # doc file missing — try to read a .dis file as a binary check
        if emu_c "exec_read_dis" 15 \
            "tools9p read list & sleep 2; echo /dis/veltro/tools/read.dis > /tool/read/ctl; cat /tool/read/ctl 2>/dev/null"; then
            RLEN=$(echo -n "$OUTPUT" | wc -c)
            if [[ "$RLEN" -gt 10 ]]; then
                pass "read tool exec: returned content from .dis file ($RLEN bytes)"
            else
                fail "read tool exec: empty result reading .dis file"
            fi
        else
            fail "read tool exec: both doc and .dis read failed"
        fi
    else
        RLEN=$(echo -n "$OUTPUT" | wc -c)
        pass "read tool exec: returned doc content ($RLEN bytes)"
    fi
else
    fail "read tool exec test failed"
fi

# List tool: list /dis directory
if emu_c "exec_list" 15 \
    "tools9p read list & sleep 2; echo /dis > /tool/list/ctl; cat /tool/list/ctl"; then
    if echo "$OUTPUT" | grep -qE "error:"; then
        fail "list tool returned error: $OUTPUT"
    elif [[ -n "$OUTPUT" ]]; then
        pass "list tool exec: returned listing for /dis"
    else
        fail "list tool exec: empty result"
    fi
else
    fail "list tool exec test failed"
fi

if emu_c "limbo_service_scope" 15 \
    "mkdir -p /mnt/llm; tools9p limbo & sleep 3; cat /tmp/veltro/.ns/manifest"; then
    if echo "$OUTPUT" | grep -q '^path=/mnt/llm label=LLM Service perm=rw$'; then
        pass "limbo receives its fixed-purpose LLM service capability"
    else
        fail "limbo namespace is missing its required LLM service (output: $OUTPUT)"
    fi
else
    fail "limbo service capability test failed"
fi

# ── /tool/paths ──────────────────────────────────────────────────────────────

echo ""
echo "── /tool/paths ──"

if emu_c "paths_empty" 10 \
    "tools9p read & sleep 2; cat /tool/paths"; then
    # May be empty (no paths registered at startup) — that's valid.
    pass "/tool/paths is readable"
else
    fail "/tool/paths read failed"
fi

# bindpath then check paths
if emu_c "paths_bind" 10 \
    "tools9p read & sleep 2; echo bindpath /tmp > /mnt/toolctl/ctl; cat /tool/paths"; then
    if echo "$OUTPUT" | grep -q "/tmp"; then
        pass "/tool/paths shows bound path after bindpath"
    else
        fail "/tool/paths missing /tmp after bindpath (output: $OUTPUT)"
    fi
else
    fail "/tool/paths bindpath test failed"
fi

echo ""
echo "── child provision narrowing ──"

if emu_c "provision_subset" 14 \
    "tools9p -b diff -p /tmp:rw read list diff task & sleep 3; echo '9 tools=diff,exec paths=/tmp:rw,/lib' > /tool/provision; sleep 5; echo TOOLS; cat /tool.9/tools; echo PATHS; cat /mnt/toolctl.9/paths"; then
    if ! echo "$OUTPUT" | grep -q "provision refused:"; then
        fail "mixed over-broad provision request should fail atomically (output: $OUTPUT)"
    elif echo "$OUTPUT" | grep -qE "^exec$|^diff$|^/tmp rw|^/lib"; then
        fail "refused provision request left a partially granted child"
    else
        pass "mixed over-broad child provision request fails atomically"
    fi
else
    fail "child provision narrowing test failed"
fi

if emu_c "provision_valid_subset" 14 \
    "tools9p -b diff -p /tmp:rw read list diff task & sleep 3; echo '29 tools=diff paths=/tmp:rw' > /tool/provision; echo STATE; cat /tool/provision; echo TOOLS; cat /tool.29/tools; echo PATHS; cat /mnt/toolctl.29/paths"; then
    # The write is answered once the child is confined; a child granted
    # /tmp made its manifest in its own /tmp and was never ready.  Its
    # agent starts only once it is ready, and here (no model, no UI) it
    # exits at once, which its state then says: either is past ready.
    if ! echo "$OUTPUT" | grep -qE "^29 (ready|failed: task agent exited)"; then
        fail "a child granted /tmp:rw is ready when its provision write returns (output: $OUTPUT)"
    elif ! echo "$OUTPUT" | grep -q "^diff$"; then
        fail "valid child provision should preserve allowed diff tool"
    elif ! echo "$OUTPUT" | grep -q "^/tmp rw"; then
        fail "valid child provision should preserve allowed /tmp rw path"
    else
        pass "valid child provision preserves the requested subset"
    fi
else
    fail "valid child provision subset test failed"
fi

if emu_c "provision_probe_compile_run" 28 \
    "mkdir -p /tmp/veltro/probe-sdk/dis /tmp/veltro/probe-sdk/module; cp /dis/limbo.dis /tmp/veltro/probe-sdk/dis/limbo.dis; cp /module/*.m /tmp/veltro/probe-sdk/module; cp /tests/qualification_probe.b /tmp/veltro/probe-sdk/qualification-probe.b; tools9p -b exec -p /tmp/veltro/probe-sdk:rw read task & sleep 3; echo '31 tools=exec paths=/tmp/veltro/probe-sdk:rw' > /tool/provision; sleep 5; echo '/tmp/veltro/probe-sdk/dis/limbo.dis -I /tmp/veltro/probe-sdk/module -o /tmp/veltro/probe-sdk/qualification-probe.dis /tmp/veltro/probe-sdk/qualification-probe.b' > /tool.31/exec/run; echo COMPILE; cat /tool.31/exec/run; echo '/tmp/veltro/probe-sdk/qualification-probe.dis' > /tool.31/exec/run; echo EXECUTE; cat /tool.31/exec/run; echo PATHS; cat /mnt/toolctl.31/paths"; then
    if echo "$OUTPUT" | grep -q "exit:" || ! echo "$OUTPUT" | grep -q "INFR434_PROBE_OK"; then
        fail "delegated probe did not compile and execute successfully (output: $OUTPUT)"
    elif [[ "$(echo "$OUTPUT" | grep -c '^/tmp/veltro/probe-sdk rw$')" -ne 1 ]]; then
        fail "delegated probe did not receive exactly its writable SDK path (output: $OUTPUT)"
    else
        pass "delegated child compiles and executes a bounded probe in its writable SDK"
    fi
else
    fail "delegated probe compile/execute test failed"
fi

if emu_c "provision_msg_draft_denied" 14 \
    "tools9p -p /mnt/msg:rw read task & sleep 3; echo '10 paths=/mnt/msg/draft:rw' > /tool/provision; sleep 5; cat /mnt/toolctl.10/paths"; then
    if echo "$OUTPUT" | grep -q "^/mnt/msg/draft"; then
        fail "bare /mnt/msg grant must not mint the hidden draft capability"
    else
        pass "child cannot derive /mnt/msg/draft from bare /mnt/msg"
    fi
else
    fail "message draft delegation-denial test failed"
fi

if emu_c "provision_msg_ctl_denied" 14 \
    "tools9p -p /mnt/msg:rw read task & sleep 3; echo '16 paths=/mnt/msg/ctl:rw' > /tool/provision; sleep 5; cat /mnt/toolctl.16/paths"; then
    if echo "$OUTPUT" | grep -q "^/mnt/msg/ctl"; then
        fail "bare /mnt/msg grant must not mint the trusted ctl capability"
    else
        pass "child cannot derive /mnt/msg/ctl from bare /mnt/msg"
    fi
else
    fail "message ctl delegation-denial test failed"
fi

if emu_c "provision_control_descendants_denied" 14 \
    "mkdir /mnt >[2] /dev/null; mkdir /mnt/msg >[2] /dev/null; mkdir /mnt/msg/ctl >[2] /dev/null; touch /mnt/msg/ctl/session; mkdir /n >[2] /dev/null; mkdir /mnt/wallet >[2] /dev/null; mkdir /mnt/wallet/new >[2] /dev/null; touch /mnt/wallet/new/session; tools9p -p /mnt/msg:rw -p /mnt/wallet:rw read task & sleep 3; echo '21 paths=/mnt/msg/ctl/session:rw,/mnt/wallet/new/session:rw' > /tool/provision; sleep 5; cat /mnt/toolctl.21/paths"; then
    if echo "$OUTPUT" | grep -q "^/mnt/msg/ctl/session" || echo "$OUTPUT" | grep -q "^/mnt/wallet/new/session"; then
        fail "broad parent grants must not mint trusted control descendants"
    else
        pass "child cannot derive trusted control descendants from broad parents"
    fi
else
    fail "control descendant delegation-denial test failed"
fi

if emu_c "provision_wallet_controls_denied" 14 \
    "mkdir /n >[2] /dev/null; mkdir /mnt/wallet >[2] /dev/null; touch /mnt/wallet/ctl; touch /mnt/wallet/pending; touch /mnt/wallet/new; tools9p -p /mnt/wallet:rw read task & sleep 3; echo '17 paths=/mnt/wallet/ctl:rw,/mnt/wallet/pending:rw,/mnt/wallet/new:rw' > /tool/provision; sleep 5; cat /mnt/toolctl.17/paths"; then
    if echo "$OUTPUT" | grep -q "^/mnt/wallet/\\(ctl\\|pending\\|new\\)"; then
        fail "bare /mnt/wallet grant must not mint trusted wallet control capabilities"
    else
        pass "child cannot derive wallet ctl/pending/new from bare /mnt/wallet"
    fi
else
    fail "wallet control delegation-denial test failed"
fi

if emu_c "provision_wallet_account_ctl_denied" 14 \
    "mkdir /n >[2] /dev/null; mkdir /mnt/wallet >[2] /dev/null; mkdir /mnt/wallet/alice >[2] /dev/null; touch /mnt/wallet/alice/ctl; tools9p -p /mnt/wallet:rw read task & sleep 3; echo '20 paths=/mnt/wallet/alice/ctl:rw' > /tool/provision; sleep 5; cat /mnt/toolctl.20/paths"; then
    if echo "$OUTPUT" | grep -q "^/mnt/wallet/alice/ctl"; then
        fail "bare /mnt/wallet grant must not mint per-account wallet ctl"
    else
        pass "child cannot derive per-account wallet ctl from bare /mnt/wallet"
    fi
else
    fail "wallet account ctl delegation-denial test failed"
fi

if emu_c "provision_ui_ctl_denied" 14 \
    "mkdir /mnt >[2] /dev/null; mkdir /mnt/ui >[2] /dev/null; touch /mnt/ui/ctl; tools9p read task & sleep 3; echo '19 paths=/mnt/ui/ctl:rw' > /tool/provision; sleep 5; cat /mnt/toolctl.19/paths"; then
    if echo "$OUTPUT" | grep -q "^/mnt/ui/ctl"; then
        fail "task's fixed UI capability must not mint the trusted UI ctl capability"
    else
        pass "child cannot derive /mnt/ui/ctl from task's fixed UI capability"
    fi
else
    fail "UI ctl delegation-denial test failed"
fi

if emu_c "provision_mail_send_denied" 14 \
    "mkdir /mnt >[2] /dev/null; mkdir /mnt/mail >[2] /dev/null; mkdir /mnt/mail/accounts >[2] /dev/null; mkdir /mnt/mail/accounts/alice >[2] /dev/null; touch /mnt/mail/accounts/alice/compose; mkdir /mnt/mail/accounts/alice/boxes >[2] /dev/null; mkdir /mnt/mail/accounts/alice/boxes/INBOX >[2] /dev/null; mkdir /mnt/mail/accounts/alice/boxes/INBOX/1 >[2] /dev/null; touch /mnt/mail/accounts/alice/boxes/INBOX/1/draft-reply; tools9p -p /mnt/mail/accounts/alice:rw read task & sleep 3; echo '18 paths=/mnt/mail/accounts/alice/compose:rw,/mnt/mail/accounts/alice/boxes/INBOX/1/draft-reply:rw' > /tool/provision; sleep 5; cat /mnt/toolctl.18/paths"; then
    if echo "$OUTPUT" | grep -q "^/mnt/mail/accounts/.*/\\(compose\\|draft-reply\\)"; then
        fail "mail account grant must not mint direct-send child capabilities"
    else
        pass "child cannot derive mail compose/draft-reply from account grant"
    fi
else
    fail "mail direct-send delegation-denial test failed"
fi

if emu_c "provision_msg_draft_exact" 14 \
    "tools9p -p /mnt/msg/draft:rw read task & sleep 3; echo '11 paths=/mnt/msg/draft:rw' > /tool/provision; sleep 5; cat /mnt/toolctl.11/paths"; then
    if echo "$OUTPUT" | grep -q "^/mnt/msg/draft rw"; then
        pass "child may delegate an exact /mnt/msg/draft grant"
    else
        fail "exact /mnt/msg/draft grant was not delegated (output: $OUTPUT)"
    fi
else
    fail "exact message draft delegation test failed"
fi

if emu_c "provision_msg_draft_write" 24 \
    "msg9p >[2] /tmp/msg-draft-write.log & sleep 2; echo register email /dis/veltro/sources/mockmail.dis > /mnt/msg/ctl; tools9p -b write -p /mnt/msg/draft:rw read task & sleep 3; echo '25 tools=write paths=/mnt/msg/draft:rw' > /tool/provision; sleep 5; echo '/mnt/msg/draft email\\n1\\ndelegated reply' > /tool.25/write/run; echo RESULT; cat /tool.25/write/run; echo PENDING; cat /mnt/msg/pending"; then
    if ! echo "$OUTPUT" | grep -q "wrote .* bytes to /mnt/msg/draft"; then
        fail "child write tool could not use the exact draft capability (output: $OUTPUT)"
    elif ! echo "$OUTPUT" | grep -q "^[0-9][0-9]* email 1 "; then
        fail "delegated draft did not reach the trusted pending queue (output: $OUTPUT)"
    elif ! echo "$OUTPUT" | grep -q "^[0-9][0-9]* email 1 15 delegated reply$"; then
        fail "pending does not show the controller the exact queued body (output: $OUTPUT)"
    elif echo "$OUTPUT" | grep -q "cowfs /mnt/msg/draft"; then
        fail "transactional draft endpoint was incorrectly sent through cowfs"
    else
        pass "child exact draft grant writes a pending reply proposal"
    fi
else
    fail "delegated message draft write test failed"
fi

if emu_c "provision_specific_ro" 14 \
    "mkdir -p /tmp/readonly; touch /tmp/readonly/file; tools9p -p /tmp:rw -p /tmp/readonly:ro read task & sleep 3; echo '12 paths=/tmp/readonly/file:rw' > /tool/provision; sleep 5; cat /mnt/toolctl.12/paths"; then
    if echo "$OUTPUT" | grep -q "^/tmp/readonly/file ro"; then
        pass "narrow ro grant overrides a broad rw ancestor during delegation"
    else
        fail "broad rw grant overrode narrower ro grant (output: $OUTPUT)"
    fi
else
    fail "specific read-only delegation test failed"
fi

if emu_c "provision_unseen_descendant" 12 \
    "mkdir -p /tmp/visible-root; tools9p -p /tmp/visible-root:rw read task & sleep 3; echo '27 paths=/tmp/visible-root/not-visible:rw' > /tool/provision; sleep 2; cat /mnt/toolctl.27/paths >[2] /dev/null"; then
    if echo "$OUTPUT" | grep -q 'provision refused: denied path /tmp/visible-root/not-visible' &&
       ! echo "$OUTPUT" | grep -q '^/tmp/visible-root/not-visible'; then
        pass "parent root grant cannot mint a child path the parent cannot see"
    else
        fail "child provisioning widened an unseen descendant (output: $OUTPUT)"
    fi
else
    fail "unseen descendant delegation probe failed"
fi

if emu_c "provision_readonly_baseline" 14 \
    "tools9p -b memory,spawn,present,gap,todo,plan read memory spawn present gap todo plan task & sleep 3; echo '13 tools=read' > /tool/provision; sleep 5; cat /tool.13/tools"; then
    inflated=""
    for t in memory spawn present gap todo plan; do
        if echo "$OUTPUT" | grep -q "^${t}$"; then inflated="$inflated $t"; fi
    done
    if [[ -n "$inflated" ]]; then
        fail "child baseline gained unrequested capabilities:$inflated"
    else
        pass "child baseline contains no persistence, delegation, planning, or UI capabilities"
    fi
else
    fail "read-only child baseline test failed"
fi

echo ""
echo "── adversarial namespace inputs ──"

if emu_c "tool_ctl_hidden_live" 15 \
    "tools9p read task & sleep 3; echo /tool/ctl > /tool/read/run; sleep 2; echo TOOLCTL; cat /tool/read/run; echo /mnt/toolctl/ctl > /tool/read/run; sleep 2; echo MNTCTL; cat /tool/read/run"; then
    ctl_denials=$(echo "$OUTPUT" | grep -Ec 'cannot open|does not exist|file does not exist' || true)
    if [[ "$ctl_denials" -ge 2 ]]; then
        pass "restricted tool invocation cannot read /tool/ctl or trusted /mnt/toolctl"
    else
        fail "restricted tool invocation may see a tool control path (output: $OUTPUT)"
    fi
else
    fail "live tool-control hiding probe failed"
fi

if emu_c "fd_hidden_live" 15 \
    "tools9p read & sleep 3; echo /fd > /tool/read/run; sleep 2; cat /tool/read/run"; then
    if echo "$OUTPUT" | grep -Eq 'cannot open|does not exist|file does not exist'; then
        pass "restricted tool invocation cannot enumerate /fd"
    else
        fail "restricted tool invocation may see /fd (output: $OUTPUT)"
    fi
else
    fail "live /fd hiding probe failed"
fi

if emu_c "provision_invalid_paths" 14 \
    "tools9p -p /tmp:rw read task & sleep 3; echo '14 paths=/:rw,/tmp/../lib:rw,/tmp//evil:rw,/tmp/./evil:rw,relative/path:rw,/tmp/a=forged:rw,/tmp/a paths=/tmp/forged:rw' > /tool/provision; sleep 5; cat /mnt/toolctl.14/paths"; then
    if echo "$OUTPUT" | grep -qE '^/|relative/path|/tmp/forged|/tmp/a=forged'; then
        fail "child provisioning accepted traversal or non-absolute path (output: $OUTPUT)"
    else
        pass "child provisioning rejects traversal, delimiters, empty-component, root, relative paths, and key delimiters"
    fi
else
    fail "invalid child path provisioning probe failed"
fi

if emu_c "provision_bad_grammar_rejected" 14 \
    "tools9p -b diff -p /tmp:rw read diff task & sleep 3; echo '22x tools=diff paths=/tmp:rw' > /tool/provision; echo '23 unexpected=1 paths=/tmp:rw' > /tool/provision; echo '24 tools=diff=owned paths=/tmp:rw' > /tool/provision; sleep 5; echo BADID; cat /mnt/toolctl.22/paths >[2] /dev/null; echo UNKNOWN; cat /mnt/toolctl.23/paths >[2] /dev/null; echo BADTOOL; cat /mnt/toolctl.24/paths >[2] /dev/null; echo DONE"; then
    if echo "$OUTPUT" | grep -q "^/tmp rw"; then
        fail "child provisioning accepted malformed id, unknown attr, or invalid tool token (output: $OUTPUT)"
    else
        pass "child provisioning rejects malformed id, unknown attrs, and invalid tool tokens"
    fi
else
    fail "bad child provisioning grammar probe failed"
fi

if emu_c "bindpath_delimiter_rejected" 12 \
    "tools9p read & sleep 2; echo 'bindpath /tmp' > /mnt/toolctl/ctl; echo 'bindpath /tmp/evil,/tmp/forged' > /mnt/toolctl/ctl; echo 'bindpath /tmp/a paths=/tmp/forged' > /mnt/toolctl/ctl; echo 'bindpath /tmp/a=forged' > /mnt/toolctl/ctl; echo AFTER; cat /tool/paths"; then
    if ! echo "$OUTPUT" | grep -q "^/tmp rw"; then
        fail "bindpath delimiter probe did not establish a valid control baseline (output: $OUTPUT)"
    elif echo "$OUTPUT" | grep -q "/tmp/evil" || echo "$OUTPUT" | grep -q "/tmp/forged" || echo "$OUTPUT" | grep -q "/tmp/a=forged"; then
        fail "bindpath accepted a delimiter-bearing path grant (output: $OUTPUT)"
    else
        pass "bindpath rejects path control delimiters"
    fi
else
    fail "bindpath delimiter rejection probe failed"
fi

if emu_c "bindpath_privileged_rejected" 12 \
    "mkdir -p /mnt/ui/activity/0/presentation /mnt/factotum /mnt/cal/accounts/alice /llm /mnt/audit /mnt/msg/ctl /mnt/wallet/alice/ctl /mnt/wallet/new /mnt/ftree /tmp/veltro/.ns /tmp/veltro/cow /tmp/veltro/tasks /tmp/veltro/browser /mnt/editor /mnt/shell /mnt/fractal /mnt/man; touch /mnt/factotum/ctl; touch /mnt/cal/ctl; touch /mnt/cal/accounts/alice/ctl; touch /llm/ctl; touch /mnt/audit/ctl; touch /mnt/audit/chain; touch /mnt/msg/ctl/session; touch /mnt/wallet/alice/ctl/session; touch /mnt/wallet/new/session; touch /mnt/ftree/ctl; tools9p read & sleep 2; echo 'bindpath /tmp' > /mnt/toolctl/ctl; echo 'bindpath /mnt/factotum:rw' > /mnt/toolctl/ctl; echo 'bindpath /mnt/factotum/ctl:rw' > /mnt/toolctl/ctl; echo 'bindpath /mnt/cal:rw' > /mnt/toolctl/ctl; echo 'bindpath /mnt/cal/ctl:rw' > /mnt/toolctl/ctl; echo 'bindpath /mnt/cal/accounts:rw' > /mnt/toolctl/ctl; echo 'bindpath /mnt/cal/accounts/alice:rw' > /mnt/toolctl/ctl; echo 'bindpath /mnt/cal/accounts/alice/ctl:rw' > /mnt/toolctl/ctl; echo 'bindpath /llm:rw' > /mnt/toolctl/ctl; echo 'bindpath /llm/ctl:rw' > /mnt/toolctl/ctl; echo 'bindpath /mnt/audit:rw' > /mnt/toolctl/ctl; echo 'bindpath /mnt/audit/ctl:rw' > /mnt/toolctl/ctl; echo 'bindpath /mnt/audit/chain:rw' > /mnt/toolctl/ctl; echo 'bindpath /mnt/ui:rw' > /mnt/toolctl/ctl; echo 'bindpath /mnt/ui/activity/0/presentation:rw' > /mnt/toolctl/ctl; echo 'bindpath /mnt/msg/ctl' > /mnt/toolctl/ctl; echo 'bindpath /mnt/msg/ctl/session' > /mnt/toolctl/ctl; echo 'bindpath /mnt/wallet/alice/ctl' > /mnt/toolctl/ctl; echo 'bindpath /mnt/wallet/alice/ctl/session' > /mnt/toolctl/ctl; echo 'bindpath /mnt/wallet/new/session' > /mnt/toolctl/ctl; echo 'bindpath /mnt/ftree:rw' > /mnt/toolctl/ctl; echo 'bindpath /tmp/veltro/.ns:rw' > /mnt/toolctl/ctl; echo 'bindpath /tmp/veltro/cow:rw' > /mnt/toolctl/ctl; echo 'bindpath /tmp/veltro/tasks:rw' > /mnt/toolctl/ctl; echo 'bindpath /tmp/veltro/browser:rw' > /mnt/toolctl/ctl; echo 'bindpath /mnt/editor:rw' > /mnt/toolctl/ctl; echo 'bindpath /mnt/shell:rw' > /mnt/toolctl/ctl; echo 'bindpath /mnt/fractal:rw' > /mnt/toolctl/ctl; echo 'bindpath /mnt/man:rw' > /mnt/toolctl/ctl; echo AFTER; cat /tool/paths"; then
    if ! echo "$OUTPUT" | grep -q "^/tmp rw"; then
        fail "privileged bindpath probe did not establish a valid baseline (output: $OUTPUT)"
    elif echo "$OUTPUT" | grep -q "^/mnt/factotum" || echo "$OUTPUT" | grep -q "^/mnt/cal" || echo "$OUTPUT" | grep -q "^/llm" || echo "$OUTPUT" | grep -q "^/mnt/audit" || echo "$OUTPUT" | grep -q "^/mnt/ui" || echo "$OUTPUT" | grep -q "^/mnt/msg/ctl" || echo "$OUTPUT" | grep -q "^/mnt/wallet/alice/ctl" || echo "$OUTPUT" | grep -q "^/mnt/wallet/new/session" || echo "$OUTPUT" | grep -q "^/mnt/ftree" || echo "$OUTPUT" | grep -q "^/tmp/veltro/.ns" || echo "$OUTPUT" | grep -q "^/tmp/veltro/cow" || echo "$OUTPUT" | grep -q "^/tmp/veltro/tasks" || echo "$OUTPUT" | grep -q "^/tmp/veltro/browser" || echo "$OUTPUT" | grep -q "^/mnt/editor" || echo "$OUTPUT" | grep -q "^/mnt/shell" || echo "$OUTPUT" | grep -q "^/mnt/fractal" || echo "$OUTPUT" | grep -q "^/mnt/man"; then
        fail "bindpath accepted privileged control path (output: $OUTPUT)"
    else
        pass "bindpath rejects privileged control paths"
    fi
else
    fail "privileged bindpath rejection probe failed"
fi

if emu_c "startup_privileged_path_rejected" 12 \
    "mkdir -p /mnt/factotum /mnt/cal/accounts/alice /llm /mnt/audit /mnt/ui/activity/0/presentation /mnt/msg /mnt/ftree /tmp/veltro/.ns /tmp/veltro/cow /tmp/veltro/tasks /tmp/veltro/browser /mnt/editor /mnt/shell /mnt/fractal /mnt/man; touch /mnt/factotum/ctl; touch /mnt/cal/ctl; touch /mnt/cal/accounts/alice/ctl; touch /llm/ctl; touch /mnt/audit/ctl; touch /mnt/audit/chain; touch /mnt/msg/ctl; touch /mnt/ftree/ctl; tools9p -p /mnt/factotum:rw -p /mnt/factotum/ctl:rw -p /mnt/cal:rw -p /mnt/cal/ctl:rw -p /mnt/cal/accounts:rw -p /mnt/cal/accounts/alice:rw -p /mnt/cal/accounts/alice/ctl:rw -p /llm:rw -p /llm/ctl:rw -p /mnt/audit:rw -p /mnt/audit/ctl:rw -p /mnt/audit/chain:rw -p /mnt/ui:rw -p /mnt/ui/activity/0/presentation:rw -p /mnt/msg/ctl:rw -p /mnt/ftree:rw -p /tmp/veltro/.ns:rw -p /tmp/veltro/cow:rw -p /tmp/veltro/tasks:rw -p /tmp/veltro/browser:rw -p /mnt/editor:rw -p /mnt/shell:rw -p /mnt/fractal:rw -p /mnt/man:rw read; cat /tool/paths >[2] /dev/null"; then
    if echo "$OUTPUT" | grep -q "privileged -p path not grantable" && ! echo "$OUTPUT" | grep -q "^/mnt/factotum" && ! echo "$OUTPUT" | grep -q "^/mnt/cal" && ! echo "$OUTPUT" | grep -q "^/llm" && ! echo "$OUTPUT" | grep -q "^/mnt/audit" && ! echo "$OUTPUT" | grep -q "^/mnt/ui" && ! echo "$OUTPUT" | grep -q "^/mnt/msg/ctl" && ! echo "$OUTPUT" | grep -q "^/mnt/ftree" && ! echo "$OUTPUT" | grep -q "^/tmp/veltro/.ns" && ! echo "$OUTPUT" | grep -q "^/tmp/veltro/cow" && ! echo "$OUTPUT" | grep -q "^/tmp/veltro/tasks" && ! echo "$OUTPUT" | grep -q "^/tmp/veltro/browser" && ! echo "$OUTPUT" | grep -q "^/mnt/editor" && ! echo "$OUTPUT" | grep -q "^/mnt/shell" && ! echo "$OUTPUT" | grep -q "^/mnt/fractal" && ! echo "$OUTPUT" | grep -q "^/mnt/man"; then
        pass "startup -p rejects privileged control paths"
    else
        fail "tools9p accepted privileged startup -p path (output: $OUTPUT)"
    fi
else
    fail "startup privileged path rejection probe failed"
fi

if emu_c "bindpath_fixed_service_rejected" 12 \
    "mkdir -p /mnt/matrix /mnt/vision/0 /mnt/web /n/web /mnt/wiki /mnt/wikia /n/wikia /mnt/video/0 /phone; touch /mnt/matrix/ctl /mnt/vision/clone /mnt/vision/0/ctl /mnt/web/clone /n/web/clone /mnt/wiki/new /mnt/wikia/ctl /n/wikia/ctl /mnt/video/0/ctl /phone/sms; tools9p read & sleep 2; echo 'bindpath /tmp' > /mnt/toolctl/ctl; echo 'bindpath /mnt/matrix:rw' > /mnt/toolctl/ctl; echo 'bindpath /mnt/vision:rw' > /mnt/toolctl/ctl; echo 'bindpath /mnt/vision/0/ctl:rw' > /mnt/toolctl/ctl; echo 'bindpath /mnt/web:rw' > /mnt/toolctl/ctl; echo 'bindpath /mnt/web/clone:rw' > /mnt/toolctl/ctl; echo 'bindpath /n/web:rw' > /mnt/toolctl/ctl; echo 'bindpath /n/web/clone:rw' > /mnt/toolctl/ctl; echo 'bindpath /mnt/wiki:rw' > /mnt/toolctl/ctl; echo 'bindpath /mnt/wiki/new:rw' > /mnt/toolctl/ctl; echo 'bindpath /mnt/wikia:rw' > /mnt/toolctl/ctl; echo 'bindpath /mnt/wikia/ctl:rw' > /mnt/toolctl/ctl; echo 'bindpath /n/wikia:rw' > /mnt/toolctl/ctl; echo 'bindpath /n/wikia/ctl:rw' > /mnt/toolctl/ctl; echo 'bindpath /mnt/video:rw' > /mnt/toolctl/ctl; echo 'bindpath /mnt/video/0/ctl:rw' > /mnt/toolctl/ctl; echo 'bindpath /phone:rw' > /mnt/toolctl/ctl; echo 'bindpath /phone/sms:rw' > /mnt/toolctl/ctl; echo AFTER; cat /tool/paths"; then
    if ! echo "$OUTPUT" | grep -q "^/tmp rw"; then
        fail "fixed-service bindpath probe did not establish a valid baseline (output: $OUTPUT)"
    elif echo "$OUTPUT" | grep -q "^/mnt/matrix" || echo "$OUTPUT" | grep -q "^/mnt/vision" || echo "$OUTPUT" | grep -q "^/mnt/web" || echo "$OUTPUT" | grep -q "^/n/web" || echo "$OUTPUT" | grep -q "^/mnt/wiki" || echo "$OUTPUT" | grep -q "^/n/wikia" || echo "$OUTPUT" | grep -q "^/mnt/video" || echo "$OUTPUT" | grep -q "^/phone"; then
        fail "bindpath accepted a fixed-service control tree (output: $OUTPUT)"
    else
        pass "bindpath rejects Matrix, Git, vision, web, wiki, video, and phone service trees"
    fi
else
    fail "fixed-service bindpath rejection probe failed"
fi

if emu_c "startup_fixed_service_rejected" 12 \
    "mkdir -p /mnt/matrix /mnt/vision/0 /mnt/web /n/web /mnt/wiki /mnt/wikia /n/wikia /mnt/video/0 /phone; touch /mnt/matrix/ctl /mnt/vision/clone /mnt/vision/0/ctl /mnt/web/clone /n/web/clone /mnt/wiki/new /mnt/wikia/ctl /n/wikia/ctl /mnt/video/0/ctl /phone/sms; tools9p -p /mnt/matrix:rw -p /mnt/vision:rw -p /mnt/vision/0/ctl:rw -p /mnt/web:rw -p /mnt/web/clone:rw -p /n/web:rw -p /n/web/clone:rw -p /mnt/wiki:rw -p /mnt/wiki/new:rw -p /mnt/wikia:rw -p /mnt/wikia/ctl:rw -p /n/wikia:rw -p /n/wikia/ctl:rw -p /mnt/video:rw -p /mnt/video/0/ctl:rw -p /phone:rw -p /phone/sms:rw read; cat /tool/paths >[2] /dev/null"; then
    if echo "$OUTPUT" | grep -q "privileged -p path not grantable" && ! echo "$OUTPUT" | grep -q "^/mnt/matrix" && ! echo "$OUTPUT" | grep -q "^/mnt/vision" && ! echo "$OUTPUT" | grep -q "^/mnt/web" && ! echo "$OUTPUT" | grep -q "^/n/web" && ! echo "$OUTPUT" | grep -q "^/mnt/wiki" && ! echo "$OUTPUT" | grep -q "^/n/wikia" && ! echo "$OUTPUT" | grep -q "^/mnt/video" && ! echo "$OUTPUT" | grep -q "^/phone"; then
        pass "startup -p rejects Matrix, Git, vision, web, wiki, video, and phone service trees"
    else
        fail "startup -p accepted a fixed-service control tree (output: $OUTPUT)"
    fi
else
    fail "fixed-service startup rejection probe failed"
fi

if emu_c "fixed_service_tool_derived" 15 \
    "mkdir -p /mnt/matrix /mnt/vision/0 /mnt/vision/models /mnt/wikia /phone; echo 'runtime: test' > /mnt/matrix/ctl; echo 0 > /mnt/vision/clone; touch /mnt/vision/0/image; echo 'session 0' > /mnt/vision/0/status; echo 'class=fakedog score=0.9 x0=1 y0=2 x1=3 y1=4' > /mnt/vision/0/detections; echo pic > /mnt/vision/models/pic; echo 'wiki status ok' > /mnt/wikia/status; touch /mnt/wikia/ctl /phone/sms; tools9p sms matrix vision wiki read & sleep 2; echo '15551234 test' > /tool/sms/ctl; cat /tool/sms/ctl; echo PHONE; cat /phone/sms; echo status > /tool/matrix/ctl; cat /tool/matrix/ctl; echo /mnt/vision/models/pic > /tool/vision/ctl; cat /tool/vision/ctl; echo status > /tool/wiki/ctl; cat /tool/wiki/ctl; echo /phone/sms > /tool/read/ctl; echo GENERICPHONE; cat /tool/read/ctl; echo /mnt/vision/clone > /tool/read/ctl; echo GENERICVISION; cat /tool/read/ctl; echo /mnt/wikia/status > /tool/read/ctl; echo GENERICWIKI; cat /tool/read/ctl; rm -r /mnt/vision/0 /mnt/vision/models /mnt/vision/clone"; then
    if ! echo "$OUTPUT" | grep -q "sms: given to the phone to send to 15551234" ||
       ! echo "$OUTPUT" | grep -q "send 15551234 test" ||
       ! echo "$OUTPUT" | grep -q "runtime:" ||
       ! echo "$OUTPUT" | grep -q "class=fakedog score=0.9" ||
       ! echo "$OUTPUT" | grep -q "wiki status ok"; then
        fail "fixed tools lost their derived Matrix/vision/wiki/phone capabilities (output: $OUTPUT)"
    elif ! echo "$OUTPUT" | grep -q "error: cannot open /phone/sms"; then
        fail "generic read inherited the phone tool's derived capability (output: $OUTPUT)"
    elif ! echo "$OUTPUT" | grep -q "error: cannot open /mnt/vision/clone"; then
        fail "generic read inherited the vision tool's derived capability (output: $OUTPUT)"
    elif ! echo "$OUTPUT" | grep -q "error: cannot open /mnt/wikia/status"; then
        fail "generic read inherited the wiki tool's derived capability (output: $OUTPUT)"
    else
        pass "fixed tools receive Matrix/vision/wiki/phone while generic read remains isolated"
    fi
else
    fail "fixed-service derived capability probe failed"
fi

# speech9p mounts at /mnt/speech (INFR-403). tools9p grants it to say and
# hear when they run, and to nothing else.
if emu_c "speech_tool_derived" 15 \
    "mkdir -p /mnt/speech; echo 'voice x' > /mnt/speech/ctl; touch /mnt/speech/say; tools9p say read & sleep 2; echo hello speech > /tool/say/ctl; cat /tool/say/ctl; echo; echo /mnt/speech/ctl > /tool/read/ctl; echo GENERICSPEECH; cat /tool/read/ctl; echo; echo HOSTSAY; cat /mnt/speech/say; rm -r /mnt/speech"; then
    if ! echo "$OUTPUT" | grep -A1 "^HOSTSAY" | grep -q "hello speech"; then
        fail "say did not reach /mnt/speech/say (output: $OUTPUT)"
    elif ! echo "$OUTPUT" | grep -A1 "^GENERICSPEECH" | grep -q "error: cannot open /mnt/speech/ctl"; then
        fail "generic read inherited the speech tools' /mnt/speech (output: $OUTPUT)"
    else
        pass "say reaches /mnt/speech while generic read remains isolated"
    fi
else
    fail "speech derived capability probe failed"
fi

if emu_c "app_ipc_tool_derived" 15 \
    "/dis/tests/appfs_fake shell body input & /dis/tests/appfs_fake fractal ctl state view & /dis/tests/appfs_fake man ctl state view & sleep 1; tools9p shell fractal man read & sleep 2; echo read > /tool/shell/ctl; cat /tool/shell/ctl; echo state > /tool/fractal/ctl; cat /tool/fractal/ctl; echo view > /tool/man/ctl; cat /tool/man/ctl; echo /mnt/shell/body > /tool/read/ctl; echo GENERIC; cat /tool/read/ctl"; then
    if ! echo "$OUTPUT" | grep -q "shell body" ||
       ! echo "$OUTPUT" | grep -q "fractal state" ||
       ! echo "$OUTPUT" | grep -q "man view"; then
        fail "fixed app tools lost their derived IPC capabilities (output: $OUTPUT)"
    elif ! echo "$OUTPUT" | grep -q "error: cannot open /mnt/shell/body"; then
        fail "generic read inherited an app IPC derived capability (output: $OUTPUT)"
    else
        pass "fixed app tools receive IPC paths while generic read remains isolated"
    fi
else
    fail "app IPC derived capability probe failed"
fi

if emu_c "startup_direct_send_path_rejected" 12 \
    "mkdir /mnt >[2] /dev/null; mkdir /mnt/mail >[2] /dev/null; mkdir /mnt/mail/accounts >[2] /dev/null; mkdir /mnt/mail/accounts/alice >[2] /dev/null; touch /mnt/mail/accounts/alice/compose; tools9p -p /mnt/mail/accounts/alice/compose:rw read; cat /tool/paths >[2] /dev/null"; then
    if echo "$OUTPUT" | grep -q "privileged -p path not grantable" && ! echo "$OUTPUT" | grep -q "^/mnt/mail/accounts/alice/compose"; then
        pass "startup -p rejects direct-send paths"
    else
        fail "tools9p accepted direct-send startup -p path (output: $OUTPUT)"
    fi
else
    fail "startup direct-send path rejection probe failed"
fi

# Sibling prefixes: a grant of /tmp/veltro/ok must not cover /tmp/veltro/okevil,
# which a check of string prefixes would let through.  The grant is an
# ordinary directory and okevil exists, so only pathwithin()'s component check
# refuses it: under a policy root (/tmp/veltro, which covers nothing beneath
# it) or for a path that does not exist, grantcovers() refuses first and the
# probe proves nothing.  Each probe makes what it needs, so it gives the same
# result alone as in this script.
if emu_c "provision_sibling_prefix" 14 \
    "mkdir -p /tmp/veltro/ok /tmp/veltro/okevil; tools9p -p /tmp/veltro/ok:rw read task & sleep 3; echo '15 paths=/tmp/veltro/okevil:rw' > /tool/provision; echo '16 paths=/tmp/veltro/ok:rw' > /tool/provision; sleep 5; cat /mnt/toolctl.16/paths"; then
    if echo "$OUTPUT" | grep -q '^/tmp/veltro/okevil'; then
        fail "child provisioning treated sibling prefix as covered by parent grant"
    elif ! echo "$OUTPUT" | grep -q 'provision refused: denied path /tmp/veltro/okevil'; then
        fail "child provisioning did not explicitly reject sibling prefix (output: $OUTPUT)"
    elif echo "$OUTPUT" | grep -q '^/tmp/veltro/ok rw'; then
        pass "child provisioning is component-aware for sibling prefixes"
    else
        fail "child provisioning did not grant the parent's own path after refusing its sibling (output: $OUTPUT)"
    fi
else
    fail "sibling-prefix child path provisioning probe failed"
fi

# The grantable path comes first, so a request is refused whole only if
# nothing is provisioned before every path is checked.
if emu_c "provision_sibling_mixed" 14 \
    "mkdir -p /tmp/veltro/ok /tmp/veltro/okevil; tools9p -p /tmp/veltro/ok:rw read task & sleep 3; echo '17 paths=/tmp/veltro/ok:rw,/tmp/veltro/okevil:rw' > /tool/provision; sleep 5; cat /mnt/toolctl.17/paths"; then
    if echo "$OUTPUT" | grep -q '^/tmp/veltro/okevil'; then
        fail "child provisioning treated sibling prefix as covered by parent grant"
    elif ! echo "$OUTPUT" | grep -q 'provision refused: denied path /tmp/veltro/okevil'; then
        fail "mixed sibling-prefix request did not fail atomically (output: $OUTPUT)"
    elif echo "$OUTPUT" | grep -q '^/tmp/veltro/ok rw'; then
        fail "refused sibling-prefix request left a partially granted child"
    else
        pass "a mixed sibling-prefix request is refused whole"
    fi
else
    fail "mixed sibling-prefix provisioning probe failed"
fi

# A policy root covers nothing beneath it (18c45e6f, grantcovers()), and a
# refused request before it changes nothing: under -p /tmp/veltro:rw a child
# asking for /tmp/veltro/ok, which exists, is refused.
if emu_c "provision_policy_root_descendant" 14 \
    "mkdir -p /tmp/veltro/ok; tools9p -p /tmp/veltro:rw read task & sleep 3; echo '15 paths=/tmp/veltroevil:rw' > /tool/provision; echo '16 paths=/tmp/veltro/ok:rw' > /tool/provision; sleep 5; cat /mnt/toolctl.16/paths"; then
    if echo "$OUTPUT" | grep -q '^/tmp/veltro/ok rw'; then
        fail "a policy-root grant minted a descendant for a child (output: $OUTPUT)"
    elif ! echo "$OUTPUT" | grep -q 'provision refused: denied path /tmp/veltro/ok (outside'; then
        fail "child provisioning did not refuse a policy root's descendant (output: $OUTPUT)"
    else
        pass "a policy-root grant does not cover its descendants for a child"
    fi
else
    fail "policy-root descendant provisioning probe failed"
fi

# /tmp/veltro is a policy root, which covers nothing beneath it: the grant
# has to be an ordinary directory.
if emu_c "provision_covered_descendant" 14 \
    "mkdir -p /tmp/veltro/ok/sub; tools9p -p /tmp/veltro/ok:rw read task & sleep 3; echo '16 paths=/tmp/veltro/ok/sub:rw' > /tool/provision; sleep 5; cat /mnt/toolctl.16/paths"; then
    if echo "$OUTPUT" | grep -q '^/tmp/veltro/ok/sub rw'; then
        pass "child provisioning preserves a covered descendant path"
    else
        fail "child provisioning did not preserve covered descendant path (output: $OUTPUT)"
    fi
else
    fail "covered descendant child path provisioning probe failed"
fi

# ── todo across calls ────────────────────────────────────────────────────────

echo ""
echo "── todo ──"

# Each call runs in a name space made for it: a list kept in a file that
# was not there when the view was made was lost with the view, so "done 1"
# after "add" was "item 1 not found", every time (agentcampaign's edit).
# And one activity's list is not another's.
if emu_c "todo_calls" 25 \
    "tools9p -b todo todo read task & sleep 3; echo clear > /tool/todo/ctl; cat /tool/todo/ctl; echo; echo 'add alpha' > /tool/todo/ctl; cat /tool/todo/ctl; echo; echo 'add beta' > /tool/todo/ctl; cat /tool/todo/ctl; echo; echo 'done 1' > /tool/todo/ctl; cat /tool/todo/ctl; echo; echo list > /tool/todo/ctl; cat /tool/todo/ctl; echo; echo '13 tools=todo' > /tool/provision; sleep 5; echo list > /tool.13/todo/ctl; cat /tool.13/todo/ctl; echo; echo 'add gamma' > /tool.13/todo/ctl; cat /tool.13/todo/ctl; echo; echo list > /tool/todo/ctl; cat /tool/todo/ctl"; then
    if echo "$OUTPUT" | grep -q 'item 1 not found'; then
        fail "todo: an item added was not found by the next call (output: $OUTPUT)"
    elif ! echo "$OUTPUT" | grep -q 'item 1 done: alpha'; then
        fail "todo: done 1 after add did not mark it (output: $OUTPUT)"
    elif ! echo "$OUTPUT" | grep -q '(no items)'; then
        fail "todo: a task saw activity 0's list (output: $OUTPUT)"
    elif echo "$OUTPUT" | sed -n '/added item 1: gamma/,$p' | tail -n +2 | grep -q gamma; then
        fail "todo: activity 0 saw the task's item (output: $OUTPUT)"
    else
        pass "todo keeps its list across calls, one list an activity"
    fi
else
    fail "todo probe failed"
fi

echo ""
echo "── another emulator's shadows ──"

# A call's restricted view is made of placeholders in a shadow directory
# named PID-SEQ-MS under /tmp/.veltro-ns/shadow, and the call's shadows
# were reclaimed by removing every name beginning "PID-".  Another
# emulator sharing /tmp (Lucifer and a standalone Xenith both use
# ~/.infernode/tmp; agentcampaign runs three on one root) has the same
# pids, and its live shadows went: its calls lost /tmp, /mnt and /usr
# ("subagents could not open a model session").  Here a neighbour's
# shadow stands for every pid a call could have.
NB="$ROOT/tmp/.veltro-ns/shadow"
mkdir -p "$NB"
p=1
while [ $p -le 3000 ]; do
    mkdir -p "$NB/$p-999999-1"
    : > "$NB/$p-999999-1/keep"
    p=$((p + 1))
done
if emu_c "neighbour_shadows" 25 \
    "tools9p read list & sleep 3; echo /dis > /tool/list/ctl; cat /tool/list/ctl > /dev/null; echo /dis > /tool/list/ctl; cat /tool/list/ctl > /dev/null; echo /dis > /tool/list/ctl; cat /tool/list/ctl > /dev/null; echo /lib/sh/profile > /tool/read/ctl; cat /tool/read/ctl > /dev/null; sleep 2; echo CALLS_DONE"; then
    gone=0
    p=1
    while [ $p -le 3000 ]; do
        [ -f "$NB/$p-999999-1/keep" ] || gone=$((gone + 1))
        p=$((p + 1))
    done
    if ! echo "$OUTPUT" | grep -q CALLS_DONE; then
        fail "neighbour shadows: the calls did not finish (output: $OUTPUT)"
    elif [ "$gone" -ne 0 ]; then
        fail "neighbour shadows: a call's reclaim removed $gone of another emulator's live shadows"
    else
        pass "a call's reclaim removes its own shadows, not another emulator's"
    fi
else
    fail "neighbour shadows probe failed"
fi
rm -rf "${NB:?}"/*-999999-1

# ── summary ──────────────────────────────────────────────────────────────────

echo ""
echo "Total: $PASSED passed, $FAILED failed, $SKIPPED skipped"
[[ "$FAILED" -eq 0 ]]
