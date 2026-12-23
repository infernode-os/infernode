#!/bin/sh
# tests/host/claude_gate_test.sh — claude-gate mock-mode host tests.
#
# Exercises the OpenAI-compatible surface and the hanging tool bridge
# (tool_calls emission → held turn → result delivery → continuation)
# with CLAUDE_GATE_MOCK=1: deterministic, no claude CLI, no billing.
# Skips (exit 77) when python3/aiohttp are unavailable.
#
# Run from project root: ./tests/host/claude_gate_test.sh

set -eu

ROOT="$(cd "${ROOT:-$(dirname "$0")/../..}" && pwd)"	# absolute: the gate starts its helpers from elsewhere
GATE="$ROOT/tools/claude-gate/claude_gate.py"
# Ten seconds at most for a gate expected to refuse to start: macOS has
# no timeout(1).
LIMIT10='import subprocess, sys
try:
    sys.exit(subprocess.run(sys.argv[1:], timeout=10).returncode)
except subprocess.TimeoutExpired:
    sys.exit(124)'
PORT=21435

if ! command -v python3 >/dev/null 2>&1; then
    echo "SKIP: python3 not available"; exit 77
fi
if ! python3 -c "import aiohttp" 2>/dev/null; then
    echo "SKIP: aiohttp not available"; exit 77
fi
[ -f "$GATE" ] || { echo "FAIL: $GATE missing" >&2; exit 1; }

echo "=== claude-gate mock-mode tests ==="

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "ok: $*"; }

CLAUDE_GATE_MOCK=1 CLAUDE_GATE_PORT=$PORT python3 "$GATE" >/dev/null 2>&1 &
GATE_PID=$!
TMP="$(mktemp -d)"
trap 'kill $GATE_PID 2>/dev/null || true; rm -rf "${TMP:?}"' EXIT

# Wait for the listener.
i=0
while ! curl -sf -m 1 "http://127.0.0.1:$PORT/health" >/dev/null 2>&1; do
    i=$((i+1))
    [ $i -lt 30 ] || fail "gate did not come up on :$PORT"
    sleep 0.2
done

BASE="http://127.0.0.1:$PORT"

# 1. /health reports the mock backend
out="$(curl -sf "$BASE/health")"
echo "$out" | grep -q '"backend": "mock"' || fail "health: wrong backend ($out)"
pass "health reports mock backend"

# 2. /v1/models lists the aliases llmsrv's model picker shows
out="$(curl -sf "$BASE/v1/models")"
echo "$out" | grep -q '"sonnet"' || fail "models: sonnet missing"
echo "$out" | grep -q '"opus"'   || fail "models: opus missing"
pass "models lists aliases"

# 3. Plain completion — OpenAI shape llmclient.b parses
out="$(curl -sf "$BASE/v1/chat/completions" -H 'Content-Type: application/json' -d '{
    "model":"sonnet","max_tokens":64,"temperature":0.0,
    "messages":[{"role":"system","content":"sys"},{"role":"user","content":"hello"}]}')"
echo "$out" | grep -q '"content": "MOCK_REPLY: hello"' || fail "plain: bad content ($out)"
echo "$out" | grep -q '"finish_reason": "stop"' || fail "plain: bad finish_reason"
echo "$out" | grep -q '"total_tokens"' || fail "plain: usage missing"
pass "plain completion round-trips"

# 4. Tool bridge: tool_calls emission, held turn, continuation
r1="$(curl -sf "$BASE/v1/chat/completions" -H 'Content-Type: application/json' -d '{
    "model":"sonnet","max_tokens":64,"temperature":0.0,
    "messages":[{"role":"user","content":"MOCK_TOOL_CALL geo {\"q\":\"Oslo\"}"}],
    "tools":[{"type":"function","function":{"name":"geo","description":"d",
        "parameters":{"type":"object","properties":{"q":{"type":"string"}}}}}],
    "tool_choice":"auto"}')"
echo "$r1" | grep -q '"finish_reason": "tool_calls"' || fail "bridge: no tool_calls ($r1)"
echo "$r1" | grep -q '"name": "geo"' || fail "bridge: wrong tool name"
# arguments must be a JSON *string* (llmclient.b picks String)
echo "$r1" | grep -q '"arguments": "{' || fail "bridge: arguments not a string"
tid="$(echo "$r1" | python3 -c 'import json,sys; print(json.load(sys.stdin)["choices"][0]["message"]["tool_calls"][0]["id"])')"

out="$(curl -sf "$BASE/health")"
echo "$out" | grep -q '"held_turns": 1' || fail "bridge: turn not held ($out)"
pass "tool_calls emitted + turn held"

r2="$(curl -sf "$BASE/v1/chat/completions" -H 'Content-Type: application/json' -d '{
    "model":"sonnet","max_tokens":64,"temperature":0.0,
    "messages":[{"role":"user","content":"MOCK_TOOL_CALL geo {\"q\":\"Oslo\"}"},
        {"role":"assistant","content":"","tool_calls":[{"id":"'"$tid"'","type":"function",
            "function":{"name":"geo","arguments":"{\"q\":\"Oslo\"}"}}]},
        {"role":"tool","content":"59.91N","tool_call_id":"'"$tid"'"}]}')"
echo "$r2" | grep -q 'TOOL_RESULT_WAS: 59.91N' || fail "bridge: continuation lost result ($r2)"
echo "$r2" | grep -q '"finish_reason": "stop"' || fail "bridge: continuation bad finish"
out="$(curl -sf "$BASE/health")"
echo "$out" | grep -q '"held_turns": 0' || fail "bridge: turn not released ($out)"
pass "continuation resolves held turn"

# 5. Error results propagate is_error to the handler
r1="$(curl -sf "$BASE/v1/chat/completions" -H 'Content-Type: application/json' -d '{
    "model":"sonnet","max_tokens":64,"temperature":0.0,
    "messages":[{"role":"user","content":"MOCK_TOOL_CALL geo {\"q\":\"x\"}"}],
    "tools":[{"type":"function","function":{"name":"geo","description":"d",
        "parameters":{"type":"object","properties":{"q":{"type":"string"}}}}}]}')"
tid="$(echo "$r1" | python3 -c 'import json,sys; print(json.load(sys.stdin)["choices"][0]["message"]["tool_calls"][0]["id"])')"
r2="$(curl -sf "$BASE/v1/chat/completions" -H 'Content-Type: application/json' -d '{
    "model":"sonnet","max_tokens":64,"temperature":0.0,
    "messages":[{"role":"tool","content":"Error: boom","tool_call_id":"'"$tid"'"}]}')"
echo "$r2" | grep -q '(is_error)' || fail "error result not flagged ($r2)"
pass "tool errors propagate is_error"

# 6. Orphan tool result (no held turn) falls back to a fresh replay
r="$(curl -sf "$BASE/v1/chat/completions" -H 'Content-Type: application/json' -d '{
    "model":"sonnet","max_tokens":64,"temperature":0.0,
    "messages":[{"role":"user","content":"earlier question"},
        {"role":"tool","content":"stale","tool_call_id":"toolu_gone"}]}')"
echo "$r" | grep -q 'MOCK_REPLY' || fail "orphan result: replay path broken ($r)"
pass "orphan tool result replays as fresh query"

# 7. Streaming: single-chunk SSE with delta + [DONE]
r="$(curl -sf "$BASE/v1/chat/completions" -H 'Content-Type: application/json' -d '{
    "model":"sonnet","max_tokens":64,"temperature":0.0,"stream":true,
    "messages":[{"role":"user","content":"hi"}]}')"
echo "$r" | grep -q '"content": "MOCK_REPLY: hi"' || fail "stream: delta missing ($r)"
echo "$r" | grep -q 'data: \[DONE\]' || fail "stream: no [DONE]"
pass "SSE streaming shape"

# 8. Two identical calls in one turn each get their own result, whichever
#    side (the SDK's handler, the client's result) comes first.  A spent
#    rendezvous left queued handed the second call the first one's result:
#    a file read again after it was written read as it had been.
out=$(cd "$(dirname "$GATE")" && python3 -I -c '
import asyncio, sys
sys.path.insert(0, ".")
import claude_gate as g
async def main():
    t = g.Turn("mock")
    a = {"path": "/f"}
    # handler first, then the result; twice
    t.register_tool_use("u1", "read", a)
    rv = t.pop_rendezvous("read", a)
    t.deliver_result("u1", "old", False)
    r1 = (await rv.wait())[0]
    t.register_tool_use("u2", "read", a)
    rv = t.pop_rendezvous("read", a)
    t.deliver_result("u2", "new", False)
    r2 = (await rv.wait())[0]
    # the result first, then the handler
    t.register_tool_use("u3", "read", a)
    t.deliver_result("u3", "newer", False)
    r3 = (await t.pop_rendezvous("read", a).wait())[0]
    t.register_tool_use("u4", "read", a)
    rv = t.pop_rendezvous("read", a)
    t.deliver_result("u4", "newest", False)
    r4 = (await asyncio.wait_for(rv.wait(), 2))[0]
    print(r1, r2, r3, r4)
asyncio.run(main())
' 2>&1)
[ "$out" = "old new newer newest" ] || fail "repeated call: results crossed ($out)"
pass "identical calls in a turn each get their own result"

# 9. Kept sessions (the default): a request that continues a conversation
#    the gate answered last sends the model only what is new; one whose
#    history differs (edited, compacted, other tools) starts afresh.
req() { curl -sf "$BASE/v1/chat/completions" -H 'Content-Type: application/json' -d "$1"; }
content() { python3 -c 'import json,sys; print(json.load(sys.stdin)["choices"][0]["message"]["content"])'; }
r="$(req '{"model":"sonnet","messages":[{"role":"system","content":"S9"},{"role":"user","content":"alpha"}]}' | content)"
[ "$r" = "MOCK_REPLY: alpha" ] || fail "session: first turn ($r)"
r="$(req '{"model":"sonnet","messages":[{"role":"system","content":"S9"},{"role":"user","content":"alpha"},
    {"role":"assistant","content":"MOCK_REPLY: alpha"},{"role":"user","content":"beta"}]}' | content)"
[ "$r" = "MOCK_REPLY: beta" ] || fail "session: continuation sent more than the new text ($r)"
pass "a continuation sends only the new message"
r="$(req '{"model":"sonnet","messages":[{"role":"system","content":"S9"},{"role":"user","content":"alpha (edited)"},
    {"role":"assistant","content":"MOCK_REPLY: alpha"},{"role":"user","content":"gamma"}]}' | content)"
echo "$r" | grep -q 'conversation_history' || fail "session: edited history continued ($r)"
r="$(req '{"model":"sonnet","messages":[{"role":"system","content":"S9"},{"role":"user","content":"alpha"},
    {"role":"assistant","content":"MOCK_REPLY: alpha"},{"role":"user","content":"beta"},
    {"role":"assistant","content":"MOCK_REPLY: beta"},{"role":"user","content":"delta"}],
    "tools":[{"type":"function","function":{"name":"geo","description":"d","parameters":{"type":"object"}}}]}' | content)"
echo "$r" | grep -q 'conversation_history' || fail "session: other tools continued ($r)"
r="$(req '{"model":"sonnet","messages":[{"role":"system","content":"S9b"},{"role":"user","content":"alpha"}]}' | content)"
r="$(req '{"model":"sonnet","messages":[{"role":"system","content":"S9b"},{"role":"user","content":"alpha"},
    {"role":"assistant","content":"an answer this gate did not give"},{"role":"user","content":"epsilon"}]}' | content)"
echo "$r" | grep -q 'conversation_history' || fail "session: another answer continued the session ($r)"
pass "an edited history, another answer or other tools start a fresh session"
out="$(curl -sf "$BASE/health")"
echo "$out" | grep -q '"sessions": true' || fail "health: sessions not reported ($out)"
echo "$out" | grep -q '"conversations": [1-9]' || fail "health: no conversation kept ($out)"
pass "health reports kept conversations"

# 10. A tool round trip inside a kept session, then the conversation goes on.
T='"tools":[{"type":"function","function":{"name":"geo","description":"d","parameters":{"type":"object","properties":{"q":{"type":"string"}}}}}]'
U='{"role":"system","content":"S10"},{"role":"user","content":"MOCK_TOOL_CALL geo {\"q\":\"Rome\"}"}'
r1="$(req '{"model":"sonnet","messages":['"$U"'],'"$T"'}')"
tid="$(echo "$r1" | python3 -c 'import json,sys; print(json.load(sys.stdin)["choices"][0]["message"]["tool_calls"][0]["id"])')"
A='{"role":"assistant","content":"","tool_calls":[{"id":"'"$tid"'","type":"function","function":{"name":"geo","arguments":"{\"q\":\"Rome\"}"}}]},{"role":"tool","content":"41.9N","tool_call_id":"'"$tid"'"}'
r2="$(req '{"model":"sonnet","messages":['"$U,$A"'],'"$T"'}' | content)"
echo "$r2" | grep -q 'TOOL_RESULT_WAS: 41.9N' || fail "session tool: result lost ($r2)"
r3="$(req '{"model":"sonnet","messages":['"$U,$A"',{"role":"assistant","content":"'"$r2"'"},{"role":"user","content":"next"}],'"$T"'}' | content)"
[ "$r3" = "MOCK_REPLY: next" ] || fail "session tool: conversation not kept after the round trip ($r3)"
pass "a tool round trip inside a kept session"

# 11. Reasoning effort: the gate's default (low) unless the request names one.
r="$(req '{"model":"sonnet","messages":[{"role":"user","content":"MOCK_EFFORT a"}]}' | content)"
[ "$r" = "MOCK_EFFORT: low" ] || fail "effort: default not low ($r)"
r="$(req '{"model":"sonnet","reasoning_effort":"high","messages":[{"role":"user","content":"MOCK_EFFORT b"}]}' | content)"
[ "$r" = "MOCK_EFFORT: high" ] || fail "effort: request's reasoning_effort not taken ($r)"
r="$(req '{"model":"sonnet","reasoning_effort":"bogus","messages":[{"role":"user","content":"MOCK_EFFORT c"}]}' | content)"
[ "$r" = "MOCK_EFFORT: low" ] || fail "effort: unknown value not ignored ($r)"
pass "reasoning_effort taken from the request, low by default"

# 11b. A failed API call (a revoked or expired login): the caller is
#      answered with the error and its status, not 200 with the CLI's
#      "Authentication error" as the model's reply, and the conversation
#      goes on (its history replayed) once the login is good again.
code="$(curl -s -o "$TMP/apierr" -w '%{http_code}' "$BASE/v1/chat/completions" -H 'Content-Type: application/json' \
    -d '{"model":"sonnet","messages":[{"role":"user","content":"MOCK_SAY lemur"},{"role":"assistant","content":"MOCK_SAID: lemur"},{"role":"user","content":"MOCK_API_ERROR authentication_failed"}]}')"
[ "$code" = 401 ] || fail "api error: status $code, not 401 ($(cat "$TMP/apierr"))"
grep -q '"authentication_error"' "$TMP/apierr" || fail "api error: type not authentication_error ($(cat "$TMP/apierr"))"
grep -q 'login was refused' "$TMP/apierr" || fail "api error: message does not name the login ($(cat "$TMP/apierr"))"
code="$(curl -s -o "$TMP/apierr" -w '%{http_code}' "$BASE/v1/chat/completions" -H 'Content-Type: application/json' \
    -d '{"model":"sonnet","messages":[{"role":"user","content":"MOCK_API_ERROR rate_limit"}]}')"
[ "$code" = 429 ] || fail "api error: rate_limit status $code, not 429"
python3 - "$TMP/apierr" <<'PY' || fail "api error: rate_limit not marked retryable ($(cat "$TMP/apierr"))"
import json, sys
e = json.load(open(sys.argv[1]))["error"]
assert e["type"] == e["code"] == e["reason"] == "usage_limit" and e["retryable"] is True
assert "rate_limit" in e["message"]
PY
grep -q retryable "$TMP/apierr" || fail "api error: no retryable"
code="$(curl -s -o "$TMP/apierr" -w '%{http_code}' "$BASE/v1/chat/completions" -H 'Content-Type: application/json' \
    -d '{"model":"sonnet","messages":[{"role":"user","content":"MOCK_API_ERROR billing_error"}]}')"
[ "$code" = 402 ] && ! grep -q retryable "$TMP/apierr" || fail "api error: billing_error $code marked retryable ($(cat "$TMP/apierr"))"
r="$(req '{"model":"sonnet","messages":[{"role":"user","content":"MOCK_SAY lemur"},{"role":"assistant","content":"MOCK_SAID: lemur"},{"role":"user","content":"MOCK_API_ERROR authentication_failed"},{"role":"user","content":"MOCK_SAY okapi"}]}' | content)"
[ "$r" = "MOCK_SAID: okapi REPLAYED" ] || fail "api error: the next turn not served from the history ($r)"
pass "a failed API call answered 401/429 with its type, the conversation replayed after"

# 12. CLAUDE_GATE_SESSIONS=0 and CLAUDE_GATE_EFFORT=cli: every request
#     replays the history, and no effort is passed.
CLAUDE_GATE_MOCK=1 CLAUDE_GATE_SESSIONS=0 CLAUDE_GATE_EFFORT=cli CLAUDE_GATE_MODELS="claude-a-1, claude-b-2" CLAUDE_GATE_MOCK_WINDOW=1000000 CLAUDE_GATE_PORT=21498 python3 "$GATE" >/dev/null 2>&1 &
P2=$!
i=0
while ! curl -sf -m 1 "http://127.0.0.1:21498/health" >/dev/null 2>&1; do
    i=$((i+1)); [ $i -lt 30 ] || { kill $P2; fail "sessionless gate did not come up"; }; sleep 0.2
done
B2=http://127.0.0.1:21498
curl -sf "$B2/v1/chat/completions" -H 'Content-Type: application/json' -d '{"model":"sonnet","messages":[{"role":"user","content":"alpha"}]}' >/dev/null
r="$(curl -sf "$B2/v1/chat/completions" -H 'Content-Type: application/json' -d '{"model":"sonnet","messages":[{"role":"user","content":"alpha"},
    {"role":"assistant","content":"MOCK_REPLY: alpha"},{"role":"user","content":"beta"}]}' | content)"
r2="$(curl -sf "$B2/v1/chat/completions" -H 'Content-Type: application/json' -d '{"model":"sonnet","messages":[{"role":"user","content":"MOCK_EFFORT"}]}' | content)"
h="$(curl -sf "$B2/health")"; m="$(curl -sf "$B2/v1/models")"
echo "$m" | python3 -c 'import json,sys; d={x["id"]: x.get("context_window") for x in json.load(sys.stdin)["data"]}; assert d == {"claude-a-1": 1000000, "claude-b-2": 1000000, "sonnet": 1000000}, d' ||
    { kill $P2; fail "windows, or the model asked for, not in /v1/models ($m)"; }
curl -sf "$BASE/v1/models" | grep -q context_window && { kill $P2; fail "a window given that is not known"; }
kill $P2 2>/dev/null || true; wait $P2 2>/dev/null || true
echo "$h" | grep -q '"stateless": true' || fail "SESSIONS=0: not reported stateless ($h)"
echo "$out" | grep -q '"stateless": false' || fail "kept sessions reported stateless ($out)"
echo "$m" | python3 -c 'import json,sys; assert [d["id"] for d in json.load(sys.stdin)["data"]] [:2] == ["claude-a-1", "claude-b-2"]' ||
    fail "CLAUDE_GATE_MODELS not advertised ($m)"
echo "$r" | grep -q 'conversation_history' || fail "SESSIONS=0: history not replayed ($r)"
[ "$r2" = "MOCK_EFFORT: cli" ] || fail "EFFORT=cli: an effort was passed ($r2)"
pass "CLAUDE_GATE_SESSIONS=0 replays; CLAUDE_GATE_EFFORT=cli passes none"

# Bind guard: no authentication of its own, so a non-loopback host is
# refused at start unless CLAUDE_GATE_ALLOW_REMOTE=1, and then warned of.
out="$(CLAUDE_GATE_MOCK=1 CLAUDE_GATE_HOST=0.0.0.0 CLAUDE_GATE_PORT=21499 python3 -c "$LIMIT10" python3 "$GATE" 2>&1 || true)"
echo "$out" | grep -q "is not a loopback address" || fail "gate started on 0.0.0.0 without the override ($out)"
out="$(CLAUDE_GATE_MOCK=1 CLAUDE_GATE_HOST= CLAUDE_GATE_PORT=21499 python3 -c "$LIMIT10" python3 "$GATE" 2>&1 || true)"
echo "$out" | grep -q "is not a loopback address" || fail "gate started on every interface (empty host) ($out)"
CLAUDE_GATE_MOCK=1 CLAUDE_GATE_HOST=0.0.0.0 CLAUDE_GATE_ALLOW_REMOTE=1 CLAUDE_GATE_PORT=21499 \
    python3 "$GATE" >"${TMPDIR:-/tmp}/gate_remote.$$" 2>&1 &
RPID=$!
i=0
while ! curl -sf -m 1 "http://127.0.0.1:21499/health" >/dev/null 2>&1; do
    i=$((i+1))
    [ $i -lt 30 ] || { kill $RPID 2>/dev/null; fail "gate with the override did not come up"; }
    sleep 0.2
done
kill $RPID 2>/dev/null || true
wait $RPID 2>/dev/null || true
grep -q "WARNING listening on non-loopback" "${TMPDIR:-/tmp}/gate_remote.$$" || fail "override served without a warning ($(cat "${TMPDIR:-/tmp}/gate_remote.$$"))"
rm -f "${TMPDIR:-/tmp}/gate_remote.$$"
CLAUDE_GATE_MOCK=1 python3 - "$GATE" <<'PY' || fail "loopback classifier"
import importlib.util, sys
spec = importlib.util.spec_from_file_location("gate", sys.argv[1])
g = importlib.util.module_from_spec(spec); spec.loader.exec_module(g)
for h in ("127.0.0.1", "127.1.2.3", "::1", "[::1]", "localhost"):
    assert g.is_loopback(h), h
for h in ("0.0.0.0", "", "::", "192.168.1.5", "10.0.0.1", "example.com", "localhost.evil"):
    assert not g.is_loopback(h), h
PY
# What /health says the CLI did is from the CLI's messages: a tool it was
# given that no caller sent, the model that answered, when a limit ends.
CLAUDE_GATE_MOCK=1 python3 - "$GATE" <<'PY' || fail "what the CLI did"
import importlib.util, sys, time, types
spec = importlib.util.spec_from_file_location("gate", sys.argv[1])
g = importlib.util.module_from_spec(spec); spec.loader.exec_module(g)
o = g.OBSERVED
o.init({"claude_code_version": "9.9", "tools": ["mcp__nerva__read"]})
assert o.health()["foreign_tools"] == [] and o.health()["cli_version"] == "9.9"
o.init({"tools": ["mcp__nerva__read", "Bash"]})
assert o.health()["foreign_tools"] == ["Bash"]
for m in ("a", "a", "b"):
    o.event({"type": "message_start", "message": {"model": m}})
o.event({"type": "message_delta", "delta": {"stop_reason": "refusal"}})
assert o.health()["models_served"] == {"a": 2, "b": 1}
assert o.health()["stop_reasons"] == {"refusal": 1}
L = types.SimpleNamespace
o.limit(L(status="rejected", resets_at=time.time() + 100))
e = g.api_error_event(("rate_limit", ""))[2]
assert e[0] == 429 and 90 < e[2]["retry_after"] <= 100, e
o.limit(L(status="allowed", resets_at=time.time() + 100))
assert "retry_after" not in g.api_error_event(("rate_limit", ""))[2][2]
e = g.api_error_event(("server_error", ""), 529)[2]
assert e[0] == 503 and e[2] == {"reason": "model_capacity", "code": "model_capacity", "retryable": True}, e
assert g.api_error_event(("server_error", ""), 500)[2] == (502, "api_error", {})
PY
pass "/health reports what the CLI said of itself; a limit says when to retry"
pass "non-loopback bind refused without CLAUDE_GATE_ALLOW_REMOTE=1, warned of with it"

# 13. Edge cases (tools/gate-bench/CAMPAIGN.md, T1): malformed bodies,
#     content parts, odd and large content, streaming, tool round trips,
#     repeated results, races, clients hanging up mid-turn, the limits.
python3 "$ROOT/tests/host/gate/edge.py" claude "$GATE" || fail "edge cases"

echo "=== claude-gate mock-mode tests: all green ==="
