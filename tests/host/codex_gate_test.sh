#!/bin/sh
# tests/host/codex_gate_test.sh — codex-gate mock-mode host tests.
#
# Exercises the OpenAI-compatible surface and the prompt-level tool bridge
# (tool_calls emission → results replayed on the next request) with
# CODEX_GATE_MOCK=1: deterministic, no codex CLI, no billing.
# Skips (exit 77) when python3/aiohttp are unavailable.
#
# Run from project root: ./tests/host/codex_gate_test.sh

set -eu

ROOT="$(cd "${ROOT:-$(dirname "$0")/../..}" && pwd)"	# absolute: the gate starts its helpers from elsewhere
GATE="$ROOT/tools/codex-gate/codex_gate.py"
# Ten seconds at most for a gate expected to refuse to start: macOS has
# no timeout(1).
LIMIT10='import subprocess, sys
try:
    sys.exit(subprocess.run(sys.argv[1:], timeout=10).returncode)
except subprocess.TimeoutExpired:
    sys.exit(124)'
PORT=21436

if ! command -v python3 >/dev/null 2>&1; then
    echo "SKIP: python3 not available"; exit 77
fi
if ! python3 -c "import aiohttp" 2>/dev/null; then
    echo "SKIP: aiohttp not available"; exit 77
fi
[ -f "$GATE" ] || { echo "FAIL: $GATE missing" >&2; exit 1; }

echo "=== codex-gate mock-mode tests ==="

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "ok: $*"; }

CODEX_GATE_MOCK=1 CODEX_GATE_PORT=$PORT python3 "$GATE" >/dev/null 2>&1 &
GATE_PID=$!
trap 'kill $GATE_PID 2>/dev/null || true' EXIT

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
echo "$out" | grep -q '"held_turns": 0' || fail "health: held_turns missing ($out)"
echo "$out" | grep -q '"idle_timeout_seconds": 300' || fail "health: idle timeout missing ($out)"
pass "health reports mock backend"

# 2. /v1/models lists the aliases llmsrv's model picker shows
out="$(curl -sf "$BASE/v1/models")"
echo "$out" | grep -q '"default"' || fail "models: default missing ($out)"
pass "models lists stable CLI default"

# 3. Plain completion — OpenAI shape llmclient.b parses
out="$(curl -sf "$BASE/v1/chat/completions" -H 'Content-Type: application/json' -d '{
    "model":"gpt-5-codex","max_tokens":64,"temperature":0.0,
    "messages":[{"role":"system","content":"sys"},{"role":"user","content":"hello"}]}')"
echo "$out" | grep -q '"content": "MOCK_REPLY: hello"' || fail "plain: bad content ($out)"
echo "$out" | grep -q '"finish_reason": "stop"' || fail "plain: bad finish_reason"
echo "$out" | grep -q '"total_tokens"' || fail "plain: usage missing"
pass "plain completion round-trips"

# 4. Tool bridge: tool_calls emission, then results replayed by llmsrv
r1="$(curl -sf "$BASE/v1/chat/completions" -H 'Content-Type: application/json' -d '{
    "model":"gpt-5-codex","max_tokens":64,"temperature":0.0,
    "messages":[{"role":"user","content":"MOCK_TOOL_CALL geo {\"q\":\"Oslo\"}"}],
    "tools":[{"type":"function","function":{"name":"geo","description":"d",
        "parameters":{"type":"object","properties":{"q":{"type":"string"}}}}}],
    "tool_choice":"auto"}')"
echo "$r1" | grep -q '"finish_reason": "tool_calls"' || fail "bridge: no tool_calls ($r1)"
echo "$r1" | grep -q '"name": "geo"' || fail "bridge: wrong tool name"
# arguments must be a JSON *string* (llmclient.b picks String)
echo "$r1" | grep -q '"arguments": "{' || fail "bridge: arguments not a string"
tid="$(echo "$r1" | python3 -c 'import json,sys; print(json.load(sys.stdin)["choices"][0]["message"]["tool_calls"][0]["id"])')"
pass "tool_calls emitted"

# The gate is stateless — nothing is held between the two requests.
out="$(curl -sf "$BASE/health")"
echo "$out" | grep -q '"held_turns": 0' || fail "bridge: gate should hold nothing ($out)"
pass "no turn held (stateless gate)"

r2="$(curl -sf "$BASE/v1/chat/completions" -H 'Content-Type: application/json' -d '{
    "model":"gpt-5-codex","max_tokens":64,"temperature":0.0,
    "messages":[{"role":"user","content":"MOCK_TOOL_CALL geo {\"q\":\"Oslo\"}"},
        {"role":"assistant","content":"","tool_calls":[{"id":"'"$tid"'","type":"function",
            "function":{"name":"geo","arguments":"{\"q\":\"Oslo\"}"}}]},
        {"role":"tool","content":"59.91N","tool_call_id":"'"$tid"'"}]}')"
echo "$r2" | grep -q 'TOOL_RESULT_WAS: 59.91N' || fail "bridge: continuation lost result ($r2)"
echo "$r2" | grep -q '"finish_reason": "stop"' || fail "bridge: continuation bad finish"
pass "continuation replays tool results"

# 5. Error results are flagged to the model
r2="$(curl -sf "$BASE/v1/chat/completions" -H 'Content-Type: application/json' -d '{
    "model":"gpt-5-codex","max_tokens":64,"temperature":0.0,
    "messages":[{"role":"user","content":"q"},
        {"role":"tool","content":"Error: boom","tool_call_id":"call_x"}]}')"
echo "$r2" | grep -q '(is_error)' || fail "error result not flagged ($r2)"
pass "tool errors propagate is_error"

# 6. Streaming: single-chunk SSE with delta + [DONE]
r="$(curl -sf "$BASE/v1/chat/completions" -H 'Content-Type: application/json' -d '{
    "model":"gpt-5-codex","max_tokens":64,"temperature":0.0,"stream":true,
    "messages":[{"role":"user","content":"hi"}]}')"
echo "$r" | grep -q '"content": "MOCK_REPLY: hi"' || fail "stream: delta missing ($r)"
echo "$r" | grep -q 'data: \[DONE\]' || fail "stream: no [DONE]"
pass "SSE streaming shape"

# A real Codex reasoning turn can exceed llmclient's no-progress window before
# producing its final structured message. The gate commits SSE headers first
# and sends comments while the CLI runs, so that valid work is not mistaken
# for a dead connection.
SLOW_PORT=$((PORT+2))
CODEX_GATE_MOCK=1 CODEX_GATE_MOCK_DELAY=0.25 \
CODEX_GATE_HEARTBEAT=0.05 CODEX_GATE_PORT=$SLOW_PORT \
    python3 "$GATE" >/dev/null 2>&1 &
SLOW_PID=$!
trap 'kill $GATE_PID $SLOW_PID 2>/dev/null || true' EXIT
i=0
while ! curl -sf -m 1 "http://127.0.0.1:$SLOW_PORT/health" >/dev/null 2>&1; do
    i=$((i+1))
    [ $i -lt 30 ] || fail "slow gate did not come up on :$SLOW_PORT"
    sleep 0.2
done
r="$(curl -sf --no-buffer "http://127.0.0.1:$SLOW_PORT/v1/chat/completions" \
    -H 'Content-Type: application/json' -d '{
    "model":"default","stream":true,
    "messages":[{"role":"user","content":"slow"}]}')"
echo "$r" | grep -q ': codex-gate working' || fail "stream: heartbeat missing ($r)"
echo "$r" | grep -q '"content": "MOCK_REPLY: slow"' || fail "stream: delayed reply missing ($r)"
kill "$SLOW_PID" 2>/dev/null || true
wait "$SLOW_PID" 2>/dev/null || true
pass "SSE heartbeat covers long Codex turns"

python3 - "$ROOT" <<'PY' || fail "cancelled codex process cleanup"
import asyncio
import importlib.util
import sys

spec = importlib.util.spec_from_file_location(
    "codex_gate", sys.argv[1] + "/tools/codex-gate/codex_gate.py")
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)

class Proc:
    returncode = None
    killed = False
    waited = False
    pid = 12345
    def __init__(self):
        self.stdout = asyncio.StreamReader()
        self.stderr = asyncio.StreamReader()
        self.stdin = self.Stdin()
        self.exited = asyncio.Event()
    class Stdin:
        def write(self, data):
            pass
        async def drain(self):
            pass
        def close(self):
            pass
    def kill(self):
        self.killed = True
        self.returncode = -9
        self.exited.set()
    async def wait(self):
        self.waited = True
        await self.exited.wait()
        return self.returncode

async def check():
    proc = Proc()
    async def create(*args, **kwargs):
        return proc
    m.asyncio.create_subprocess_exec = create
    m.os.killpg = lambda pid, sig: proc.kill()
    task = asyncio.create_task(m.run_codex("default", "prompt", None))
    await asyncio.sleep(0)
    await asyncio.sleep(0)
    task.cancel()
    try:
        await task
    except asyncio.CancelledError:
        pass
    else:
        raise AssertionError("cancelled run_codex returned normally")
    assert proc.killed and proc.waited, (proc.killed, proc.waited)

asyncio.run(check())
PY
pass "cancelled streams reap codex exec"

# 7. A terminal usage-limit failure is structured and distinct from model
#    output. Disable recovery here to exercise the exhausted-policy response.
ERROR_PORT=$((PORT+1))
CODEX_GATE_MOCK=1 \
CODEX_GATE_MOCK_ERROR='usage limit reached; retry after reset' \
CODEX_GATE_PORT=$ERROR_PORT python3 "$GATE" >/dev/null 2>&1 &
ERROR_PID=$!
ERROR_BODY="$(mktemp "${TMPDIR:-/tmp}/codex-gate-error.XXXXXX")"
trap 'kill $GATE_PID $ERROR_PID 2>/dev/null || true; rm -f "$ERROR_BODY"' EXIT
i=0
while ! curl -sf -m 1 "http://127.0.0.1:$ERROR_PORT/health" >/dev/null 2>&1; do
    i=$((i+1))
    [ $i -lt 30 ] || fail "error-injection gate did not come up on :$ERROR_PORT"
    sleep 0.2
done
status="$(curl -s -o "$ERROR_BODY" -w '%{http_code}' \
    "http://127.0.0.1:$ERROR_PORT/v1/chat/completions" \
    -H 'Content-Type: application/json' \
    -d '{"model":"default","messages":[{"role":"user","content":"hello"}]}')"
[ "$status" = 429 ] || fail "fault injection returned HTTP $status"
grep -q '"type": "usage_limit"' "$ERROR_BODY" || \
    fail "fault injection lost structured usage-limit type"
grep -q '"retryable": true' "$ERROR_BODY" || \
    fail "fault injection is not marked retryable"
if grep -q 'retry after reset' "$ERROR_BODY"; then
    fail "raw provider quota text escaped into the response"
fi
pass "usage-limit exhaustion returns structured HTTP 429"

stream_error="$(curl -sf --no-buffer \
    "http://127.0.0.1:$ERROR_PORT/v1/chat/completions" \
    -H 'Content-Type: application/json' \
    -d '{"model":"default","stream":true,"messages":[{"role":"user","content":"hello"}]}')"
echo "$stream_error" | grep -q '"type": "usage_limit"' || \
    fail "streaming quota failure lost structured error ($stream_error)"
if echo "$stream_error" | grep -q '"content"'; then
    fail "streaming quota failure was emitted as assistant content"
fi
pass "streaming usage-limit error is not assistant content"

# A revoked or expired login: 401 with type authentication_error, the
# caller told to log in again; streamed, a structured error, not content.
LOGIN_PORT=$((PORT+5))
CODEX_GATE_MOCK=1 \
CODEX_GATE_MOCK_ERROR='Your access token could not be refreshed. Please log out and sign in again.' \
CODEX_GATE_PORT=$LOGIN_PORT python3 "$GATE" >/dev/null 2>&1 &
LOGIN_PID=$!
i=0
while ! curl -sf -m 1 "http://127.0.0.1:$LOGIN_PORT/health" >/dev/null 2>&1; do
    i=$((i+1))
    [ $i -lt 30 ] || { kill $LOGIN_PID; fail "login gate did not come up on :$LOGIN_PORT"; }
    sleep 0.2
done
status="$(curl -s -o "$ERROR_BODY" -w '%{http_code}' \
    "http://127.0.0.1:$LOGIN_PORT/v1/chat/completions" \
    -H 'Content-Type: application/json' \
    -d '{"model":"default","messages":[{"role":"user","content":"hello"}]}')"
stream_error="$(curl -s --no-buffer "http://127.0.0.1:$LOGIN_PORT/v1/chat/completions" \
    -H 'Content-Type: application/json' \
    -d '{"model":"default","stream":true,"messages":[{"role":"user","content":"hello"}]}')"
kill $LOGIN_PID 2>/dev/null || true
[ "$status" = 401 ] || fail "a refused login returned HTTP $status ($(cat "$ERROR_BODY"))"
grep -q '"type": "authentication_error"' "$ERROR_BODY" || fail "a refused login: no authentication_error type"
grep -q 'codex login' "$ERROR_BODY" || fail "a refused login: the caller not told to log in"
echo "$stream_error" | grep -q '"type": "authentication_error"' || \
    fail "streamed refused login lost its structured error ($stream_error)"
if echo "$stream_error" | grep -q '"content"'; then
    fail "streamed refused login was emitted as assistant content"
fi
pass "a refused login is HTTP 401 authentication_error, streamed as an error"

# A transient capacity failure is also structured at the trusted CLI boundary.
# It must not become an ordinary successful assistant reply, which would make
# callers unable to distinguish it safely from model-authored prose.
CAPACITY_PORT=$((PORT+3))
CODEX_GATE_MOCK=1 \
CODEX_GATE_MOCK_ERROR='Selected model is at capacity. Please try a different model.' \
CODEX_GATE_MOCK_ERROR_COUNT=2 CODEX_GATE_PORT=$CAPACITY_PORT \
    python3 "$GATE" >/dev/null 2>&1 &
CAPACITY_PID=$!
trap 'kill $GATE_PID $ERROR_PID $CAPACITY_PID 2>/dev/null || true; rm -f "$ERROR_BODY"' EXIT
i=0
while ! curl -sf -m 1 "http://127.0.0.1:$CAPACITY_PORT/health" >/dev/null 2>&1; do
    i=$((i+1))
    [ $i -lt 30 ] || fail "capacity gate did not come up on :$CAPACITY_PORT"
    sleep 0.2
done
status="$(curl -s -o "$ERROR_BODY" -w '%{http_code}' \
    "http://127.0.0.1:$CAPACITY_PORT/v1/chat/completions" \
    -H 'Content-Type: application/json' \
    -d '{"model":"default","messages":[{"role":"user","content":"hello"}]}')"
[ "$status" = 503 ] || fail "capacity injection returned HTTP $status"
grep -q '"type": "model_capacity"' "$ERROR_BODY" || \
    fail "capacity injection lost structured type"
grep -q '"retryable": true' "$ERROR_BODY" || \
    fail "capacity injection is not marked retryable"
if grep -q 'Please try a different model' "$ERROR_BODY"; then
    fail "raw provider capacity text escaped into the response"
fi
stream_capacity="$(curl -sf --no-buffer \
    "http://127.0.0.1:$CAPACITY_PORT/v1/chat/completions" \
    -H 'Content-Type: application/json' \
    -d '{"model":"default","stream":true,"messages":[{"role":"user","content":"hello"}]}')"
echo "$stream_capacity" | grep -q '"type": "model_capacity"' || \
    fail "streaming capacity failure lost structured error ($stream_capacity)"
if echo "$stream_capacity" | grep -q '"content"'; then
    fail "streaming capacity failure was emitted as assistant content"
fi
kill "$CAPACITY_PID" 2>/dev/null || true
wait "$CAPACITY_PID" 2>/dev/null || true
pass "model-capacity failures are structured and retryable"

python3 - "$ROOT" <<'PY' || fail "capacity classifier"
import importlib.util
import sys

spec = importlib.util.spec_from_file_location(
    "codex_gate", sys.argv[1] + "/tools/codex-gate/codex_gate.py")
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
assert m.capacity_metadata(
    "Selected model is at capacity. Please try a different model.") == {
        "reason": "model_capacity", "retryable": True}
assert m.capacity_metadata("worker pool is at capacity") is None
assert m.capacity_metadata("model returned a capacity report") is None
PY
pass "capacity classifier is narrow"

# 9. The prompt-level tool protocol parses into OpenAI tool_calls
python3 - "$ROOT" <<'PY' || fail "tool-reply parser"
import sys, importlib.util
spec = importlib.util.spec_from_file_location(
    "codex_gate", sys.argv[1] + "/tools/codex-gate/codex_gate.py")
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
c, calls = m.parse_tool_reply('{"content":"","tool_calls":[{"name":"geo","arguments":"{\\"q\\":\\"Oslo\\"}"}]}')
assert calls == [("geo", {"q": "Oslo"})], calls
c, calls = m.parse_tool_reply('```json\n{"content":"hi","tool_calls":[]}\n```')
assert (c, calls) == ("hi", []), (c, calls)
c, calls = m.parse_tool_reply('just prose')          # degraded, never fatal
assert (c, calls) == ("just prose", []), (c, calls)
PY
pass "tool-reply parser handles fences and prose"

# 9. codex exec argv: sandboxed, private workdir, prompt on stdin
python3 - "$ROOT" <<'PY' || fail "argv shape"
import sys, importlib.util
spec = importlib.util.spec_from_file_location(
    "codex_gate", sys.argv[1] + "/tools/codex-gate/codex_gate.py")
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
argv = m.build_argv("gpt-5-codex", "/tmp/s.json", "/tmp/last.txt", "PROMPT")
assert argv[:2] == ["codex", "exec"], argv
assert "--sandbox" in argv and argv[argv.index("--sandbox") + 1] == "read-only", argv
disabled = [argv[i + 1] for i, a in enumerate(argv) if a == "--disable"]
assert "shell_tool" in disabled, argv
assert "--strict-config" in argv, argv
assert any(a.startswith("developer_instructions=") for a in argv), argv
assert argv[argv.index("--cd") + 1] == m.WORKDIR, argv
assert argv[argv.index("--output-schema") + 1] == "/tmp/s.json", argv
assert argv[-1] == "-", argv
assert "PROMPT" not in argv, argv
# The advertised default must not become `codex -m default`.
argv = m.build_argv("default", None, "/tmp/last.txt", "PROMPT")
assert "-m" not in argv, argv
# No schema (no tools in the request) ⇒ no --output-schema flag at all.
argv = m.build_argv("", None, "/tmp/last.txt", "PROMPT")
assert "--output-schema" not in argv, argv
assert "-m" not in argv, argv
PY
pass "codex exec argv is sandboxed and stdin-fed"

# A CLI that starts a turn and then stops producing events must not occupy a
# process slot indefinitely. The gate kills its whole process group and returns
# a terminal error while retaining the longer total limit for active turns.
python3 - "$ROOT" <<'PY' || fail "idle Codex process was not reaped"
import asyncio
import importlib.util
import os
import stat
import sys
import tempfile

root = sys.argv[1]
with tempfile.TemporaryDirectory() as td:
    fake = os.path.join(td, "fake-codex")
    with open(fake, "w") as stream:
        stream.write("#!/bin/sh\ncat >/dev/null\nprintf '{\\\"type\\\":\\\"turn.started\\\"}\\n'\nsleep 30\n")
    os.chmod(fake, stat.S_IRUSR | stat.S_IWUSR | stat.S_IXUSR)
    os.environ["CODEX_GATE_BIN"] = fake
    os.environ["CODEX_GATE_TIMEOUT"] = "5"
    os.environ["CODEX_GATE_IDLE_TIMEOUT"] = "0.1"
    os.environ["CODEX_GATE_WORKDIR"] = td
    spec = importlib.util.spec_from_file_location(
        "codex_gate_idle", root + "/tools/codex-gate/codex_gate.py")
    gate = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(gate)

    async def check():
        try:
            await gate.run_codex("default", "prompt", None)
        except gate.CodexError as error:
            assert "IDLE_TIMEOUT" in str(error), error
        else:
            raise AssertionError("hung CLI returned")

    asyncio.run(check())
PY
pass "silent Codex turns fail within the idle deadline"

# 10. Subscription guard: the gate serves the host's `codex login`, never an
#    API key. It refuses to start while OPENAI_API_KEY is set (which the CLI
#    can prefer over the ChatGPT sign-in), and never passes one to the child.
out="$(OPENAI_API_KEY=sk-nope python3 "$GATE" 2>&1 || true)"
echo "$out" | grep -q "OPENAI_API_KEY is set" || fail "gate started with an API key set ($out)"
pass "gate refuses to start with OPENAI_API_KEY set"

python3 - "$ROOT" <<'PY' || fail "API key reaches the CLI"
import os, sys, importlib.util
os.environ["OPENAI_API_KEY"] = "sk-nope"
os.environ["CODEX_GATE_MOCK"] = "1"          # skip the startup guard, test the plumbing
spec = importlib.util.spec_from_file_location(
    "codex_gate", sys.argv[1] + "/tools/codex-gate/codex_gate.py")
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
assert "OPENAI_API_KEY" not in m.child_env(), "API key leaked into the codex child env"
src = open(sys.argv[1] + "/tools/codex-gate/codex_gate.py").read()
for bad in ("Authorization", "Bearer"):
    assert bad not in src, "gate builds an auth header: " + bad
PY
pass "no API key reaches the codex CLI, no auth header anywhere"

# 11. A logged-out CLI must prevent readiness rather than serving a static
# model list that makes llmctl report a healthy but unusable backend.
python3 - "$ROOT" <<'PY' || fail "login readiness check"
import sys, importlib.util
spec = importlib.util.spec_from_file_location(
    "codex_gate", sys.argv[1] + "/tools/codex-gate/codex_gate.py")
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
m.MOCK = False
class Result:
    stdout = "Logged in using ChatGPT"
    stderr = ""
    returncode = 0
m.subprocess.run = lambda *args, **kwargs: Result()
m.check_codex_auth()
Result.returncode = 1
Result.stderr = "Not logged in"
try:
    m.check_codex_auth()
except SystemExit as e:
    assert "Not logged in" in str(e), e
else:
    raise AssertionError("logged-out CLI accepted")
Result.returncode = 0
Result.stderr = ""
Result.stdout = "Logged in using an API key"
try:
    m.check_codex_auth()
except SystemExit as e:
    assert "not logged in with ChatGPT" in str(e), e
else:
    raise AssertionError("API-key login accepted as ChatGPT OAuth")
PY
pass "startup readiness requires a ChatGPT OAuth login"

# 11. The CLI's own plugin, skill, and MCP surface is pinned, not inherited.
python3 - "$ROOT" <<'PY' || fail "gateway hardening"
import importlib.util
import json
import os
import sys
import tempfile

root = sys.argv[1]
spec = importlib.util.spec_from_file_location(
    "codex_gate", root + "/tools/codex-gate/codex_gate.py")
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)

# Every hardening flag reaches the child, and none of them is droppable: a
# CLI that rejects one must fail loudly, exactly as with --sandbox.
argv = m.build_argv("gpt-5-codex", "/tmp/s.json", "/tmp/last.txt", "PROMPT")
for flag in ("--ephemeral", "--ignore-user-config", "--ignore-rules"):
    assert flag in argv, (flag, argv)
    assert flag not in m.OPTIONAL_FLAGS, flag
assert "--sandbox" not in m.OPTIONAL_FLAGS
disabled = [argv[i + 1] for i, a in enumerate(argv) if a == "--disable"]
for feature in ("plugins", "apps", "skill_search", "memories",
                "shell_snapshot", "shell_tool", "hooks", "multi_agent"):
    assert feature in disabled, (feature, disabled)
assert disabled == list(m.disabled_features()), (disabled, m.disabled_features())
# The reported profile is built from the same function as the argv, so it
# cannot describe flags the gate did not actually pass.
flags = m.profile_flags()
assert flags == argv[2:2 + len(flags)], (flags, argv)

# Turning hardening off is deliberate and visible — but the adapter's own
# security contract (no native shell) is not part of the switch.
os.environ["CODEX_GATE_HARDEN"] = "0"
m.HARDEN = False
assert m.disabled_features() == ("shell_tool",), m.disabled_features()
assert "--ephemeral" not in m.profile_flags(), m.profile_flags()
m.HARDEN = True
del os.environ["CODEX_GATE_HARDEN"]

# An isolated Codex home holds the dedicated login and nothing else.
with tempfile.TemporaryDirectory() as td:
    home = os.path.join(td, "codex-home")
    os.mkdir(home, 0o700)
    open(os.path.join(home, "auth.json"), "w").write("{}")
    assert m.codex_home_violations(home, m.home_allowlist()) == []

    for name in ("config.toml", "AGENTS.md", "mcp.json"):
        path = os.path.join(home, name)
        open(path, "w").write("x")
        violations = m.codex_home_violations(home, m.home_allowlist())
        assert any(name in v for v in violations), (name, violations)
        os.unlink(path)

    for name in ("plugins", "skills", "rules", "shell_snapshots"):
        path = os.path.join(home, name)
        os.mkdir(path)
        violations = m.codex_home_violations(home, m.home_allowlist())
        assert any(name in v and "directory" in v for v in violations), \
            (name, violations)
        os.rmdir(path)

    # What Codex writes there itself while serving (its state databases,
    # caches, locks, the system skills it installs) is accepted, so the gate
    # can be restarted on the home it ran on; a skill of anyone else's, a
    # state name used for a directory, or a near miss is not.
    state = ("state_5.sqlite", "state_5.sqlite-wal", "logs_2.sqlite-shm",
             ".sqlite-maintenance.lock", "models_cache.json", ".sandbox_migration")
    for name in state:
        open(os.path.join(home, name), "w").write("x")
    sysdir = os.path.join(home, "skills", ".system", "imagegen")
    os.makedirs(sysdir)
    open(os.path.join(home, "skills", ".system", ".codex-system-skills.marker"), "w").write("x")
    assert m.codex_home_violations(home, m.home_allowlist()) == [], \
        m.codex_home_violations(home, m.home_allowlist())
    os.mkdir(os.path.join(home, "skills", "planted"))
    violations = m.codex_home_violations(home, m.home_allowlist())
    assert any("skills" in v for v in violations), violations
    os.rmdir(os.path.join(home, "skills", "planted"))
    os.unlink(os.path.join(home, "skills", ".system", ".codex-system-skills.marker"))
    violations = m.codex_home_violations(home, m.home_allowlist())
    assert any("skills" in v for v in violations), violations
    for bad in ("state.sqlite.toml", "x_1.sqlite.md"):
        open(os.path.join(home, bad), "w").write("x")
        violations = m.codex_home_violations(home, m.home_allowlist())
        assert any(bad in v for v in violations), (bad, violations)
        os.unlink(os.path.join(home, bad))
    os.mkdir(os.path.join(home, "queue_1.sqlite"))
    violations = m.codex_home_violations(home, m.home_allowlist())
    assert any("queue_1.sqlite" in v for v in violations), violations
    os.rmdir(os.path.join(home, "queue_1.sqlite"))
    import shutil
    shutil.rmtree(os.path.join(home, "skills"))
    for name in state:
        os.unlink(os.path.join(home, name))

    # It also holds an OAuth credential, so a readable home is a violation.
    os.chmod(home, 0o755)
    violations = m.codex_home_violations(home, m.home_allowlist())
    assert any("credentials" in v for v in violations), violations
    os.chmod(home, 0o700)

# `codex features list` output → the effective state the manifest records.
features = m.parse_features(
    "plugins                     stable             false\n"
    "shell_tool                  stable             false\n"
    "web_search                  stable             true\n")
assert features == {"plugins": False, "shell_tool": False, "web_search": True}, features
PY
pass "hardening flags and home preflight"

# 11b. Daybreak is a CLI setting, not a model name (the gpt-daybreak-*-latest
#     aliases end 2026-12-18): CODEX_GATE_DAYBREAK passes -c daybreak=... to
#     exec and app-server alike, nothing when unset, and a value that is
#     neither on nor off refuses to start.  /health reports it.
python3 - "$ROOT" <<'PY' || fail "Daybreak setting"
import importlib.util, os, sys
root = sys.argv[1]

def load(value):
    if value is None:
        os.environ.pop("CODEX_GATE_DAYBREAK", None)
    else:
        os.environ["CODEX_GATE_DAYBREAK"] = value
    os.environ["CODEX_GATE_MOCK"] = "1"
    spec = importlib.util.spec_from_file_location(
        "codex_gate_db", root + "/tools/codex-gate/codex_gate.py")
    m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
    return m

def setting(argv):
    return [argv[i + 1] for i, a in enumerate(argv)
            if a == "-c" and argv[i + 1].startswith("daybreak=")]

m = load(None)
assert m.DAYBREAK is None
assert setting(m.build_argv("gpt-6-sol", None, "/l", "P")) == []
assert setting(m.appserver_argv()) == []
assert m.gate_profile()["daybreak"] is None

for value, want in (("1", True), ("true", True), ("0", False), ("off", False)):
    m = load(value)
    assert m.DAYBREAK is want, (value, m.DAYBREAK)
    word = "daybreak=" + ("true" if want else "false")
    argv = m.build_argv("gpt-6-sol", None, "/l", "P")
    assert setting(argv) == [word], argv
    assert argv[argv.index("-m") + 1] == "gpt-6-sol", argv
    flags = m.profile_flags()
    assert flags == argv[2:2 + len(flags)] and setting(flags) == [word], flags
    asv = m.appserver_argv()
    assert asv[1] == "app-server" and setting(asv) == [word], asv
    assert "--strict-config" in asv, asv
    p = m.gate_profile()
    assert p["daybreak"] is want and setting(p["appserver_flags"]) == [word], p

for bad in ("2", "maybe", "daybreak"):
    try:
        load(bad)
    except SystemExit as e:
        assert "CODEX_GATE_DAYBREAK" in str(e), e
    else:
        raise AssertionError("CODEX_GATE_DAYBREAK=%s accepted" % bad)
os.environ.pop("CODEX_GATE_DAYBREAK", None)
PY
pass "CODEX_GATE_DAYBREAK reaches exec and app-server and the profile"

# 12. The pinned feature names must exist in the installed CLI. This is the
#     forward-compatibility gate: a renamed flag would otherwise silently stop
#     disabling anything. Deterministic and offline — `codex features list`
#     evaluates local configuration and bills nothing.
if command -v codex >/dev/null 2>&1; then
    python3 - "$ROOT" <<'PY' || fail "pinned features not known to the installed CLI"
import importlib.util
import sys

spec = importlib.util.spec_from_file_location(
    "codex_gate", sys.argv[1] + "/tools/codex-gate/codex_gate.py")
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
m.MOCK = False
features, digest = m.effective_features(m.DEFAULT_DISABLED_FEATURES)
assert len(digest) == 64, digest
for feature in m.DEFAULT_DISABLED_FEATURES:
    assert feature in features, "installed CLI does not know " + feature
    assert features[feature] is False, feature
try:
    m.effective_features(("no_such_feature_xyz",))
except SystemExit as e:
    assert "rejected" in str(e), e
else:
    raise AssertionError("an unknown feature name was accepted silently")
PY
    pass "pinned feature names validate against the installed codex CLI"
    # The installed CLI takes the Daybreak key under --strict-config (it
    # refuses an unknown key there, so the control proves the check bites).
    init='{"id":1,"method":"initialize","params":{"clientInfo":{"name":"t","version":"1"},"capabilities":{}}}'
    for kv in daybreak=true daybreak=false; do
        out="$(echo "$init" | timeout 30 codex app-server --strict-config -c "$kv" 2>&1 || true)"
        echo "$out" | grep -q 'unknown configuration field' && fail "installed CLI refuses $kv: $out"
    done
    out="$(echo "$init" | timeout 30 codex app-server --strict-config -c no_such_key_xyz=true 2>&1 || true)"
    echo "$out" | grep -q 'unknown configuration field' || fail "strict-config accepted an unknown key: $out"
    pass "installed codex CLI takes -c daybreak under --strict-config"
else
    echo "skip: codex CLI not on PATH — pinned feature names not validated"
fi

# 13. /health carries the pinned profile for operational verification.
out="$(curl -sf "$BASE/health")"
echo "$out" | grep -q '"hardened": true' || fail "health: no hardening flag ($out)"
echo "$out" | grep -q '"disabled_features"' || fail "health: no feature list ($out)"
echo "$out" | grep -q '"shell_tool"' || fail "health: shell_tool not pinned ($out)"
echo "$out" | grep -q '"exec_flags"' || fail "health: no exec flags ($out)"
echo "$out" | grep -q '"adapter_instructions_sha256"' || fail "health: adapter contract unhashed ($out)"
echo "$out" | grep -q '"session_stateless": true' || fail "health: session statelessness not explicit ($out)"
echo "$out" | grep -q '"daybreak": null' || fail "health: Daybreak setting not reported ($out)"
echo "$out" | grep -q '"appserver_flags"' || fail "health: no app-server flags ($out)"
pass "health reports the pinned CLI profile"

# 14. App-server mode (CODEX_GATE_APPSERVER=1) against a scripted app-server
#     (tests/host/codex/fake_appserver.py): the caller's system prompt and
#     tools on the thread, a continuation sent only its new text, an edited
#     history a new thread, a tool call held across two requests and its
#     result (and an error result) returned to the thread, the request's
#     effort on the turn, cached tokens reported; a turn past its time, a
#     caller that hangs up and a held turn nobody returns to interrupted; a
#     failed turn an error; an app-server that dies started again.
python3 - "$ROOT" <<'PY' || fail "app-server mode"
import asyncio, importlib.util, json, os, sys, tempfile
root = sys.argv[1]
td = tempfile.mkdtemp()
logf = os.path.join(td, "log")
os.environ.update(CODEX_GATE_BIN=root + "/tests/host/codex/fake_appserver.py",
                  CODEX_GATE_APPSERVER="1", CODEX_GATE_WORKDIR=td,
                  FAKE_APPSERVER_LOG=logf)
sys.path.insert(0, root + "/tools/codex-gate")
spec = importlib.util.spec_from_file_location("codex_gate_as", root + "/tools/codex-gate/codex_gate.py")
g = importlib.util.module_from_spec(spec); spec.loader.exec_module(g)
import appserver

def sent(method):
    out = []
    for line in open(logf):
        m = json.loads(line)
        if m.get("method") == method:
            out.append(m.get("params") or {})
    return out

def U(t): return {"role": "user", "content": t}
def A(t): return {"role": "assistant", "content": t}
GEO = [{"type": "function", "function": {"name": "geo", "description": "where",
        "parameters": {"type": "object", "properties": {"q": {"type": "string"}}}}}]

async def main():
    g._sem = asyncio.Semaphore(4)
    c, calls, u = await g.appserver_turn("default", "SYS", [U("hi")], [], "low")
    assert c == "ECHO: hi effort=low" and calls == [], c
    assert u["prompt_tokens_details"]["cached_tokens"] == 80, u
    st = sent("thread/start")
    assert len(st) == 1 and st[0]["baseInstructions"] == "SYS" and "model" not in st[0], st
    assert st[0]["ephemeral"] is True and st[0]["approvalPolicy"] == "never", st
    assert "not the caller's" in st[0]["developerInstructions"], st
    assert sent("turn/start")[-1]["effort"] == "low"

    c, _, _ = await g.appserver_turn("default", "SYS", [U("hi"), A(c), U("two")], [], "")
    assert c == "ECHO: two effort=none", c
    assert len(sent("thread/start")) == 1, "continuation started a thread"
    print("ok: app-server: a continuation is sent only its new text, the effort per turn")

    c, _, _ = await g.appserver_turn("default", "SYS", [U("hi!"), A("x"), U("three")], [], "")
    assert len(sent("thread/start")) == 2, "edited history continued"
    assert "three" in c and "hi!" in c, c
    c, _, _ = await g.appserver_turn("default", "SYS", [U("five")], [], "")
    n = len(sent("thread/start"))
    c, _, _ = await g.appserver_turn("default", "SYS", [U("five"), A("not " + c), U("six")], [], "")
    assert len(sent("thread/start")) == n + 1, "another answer continued the thread"
    print("ok: app-server: an edited history or another answer starts a new thread")

    h = [U('CALL geo {"q": "Rome"}')]
    c, calls, _ = await g.appserver_turn("gpt-x", "SYS", h, GEO, "")
    st = sent("thread/start")[-1]
    assert st["model"] == "gpt-x" and st["dynamicTools"][0]["name"] == "geo", st
    assert len(calls) == 1 and calls[0][:2] == ("geo", {"q": "Rome"}), calls
    cid = calls[0][2]
    assert sum(1 for x in g._appserver.convs.values() if x.busy and x.turn) == 1
    tc = {"role": "assistant", "content": "", "tool_calls": [{"id": cid, "type": "function",
          "function": {"name": "geo", "arguments": '{"q": "Rome"}'}}]}
    h += [tc, {"role": "tool", "tool_call_id": cid, "content": "41.9N"}]
    c, calls, _ = await g.appserver_turn("gpt-x", "SYS", h, GEO, "")
    assert c == "RESULT: 41.9N success=True", c
    h2 = [U('CALL geo {"q": "Nowhere"}')]
    _, calls, _ = await g.appserver_turn("gpt-x", "SYS", h2, GEO, "")
    cid = calls[0][2]
    h2 += [dict(tc, tool_calls=[dict(tc["tool_calls"][0], id=cid)]),
           {"role": "tool", "tool_call_id": cid, "content": "Error: no such place"}]
    c, _, _ = await g.appserver_turn("gpt-x", "SYS", h2, GEO, "")
    assert c == "RESULT: Error: no such place success=False", c
    print("ok: app-server: a tool call held across requests, results and errors returned")

    g.EXEC_TIMEOUT = 1.0
    try:
        await g.appserver_turn("default", "SYS", [U("HANG 1")], [], "")
        raise AssertionError("hung turn returned")
    except g.CodexError as e:
        assert "exceeded" in str(e), e
    await asyncio.sleep(0.3)
    assert len(sent("turn/interrupt")) == 1, "timed-out turn not interrupted"
    g.EXEC_TIMEOUT = 30.0
    t = asyncio.create_task(g.appserver_turn("default", "SYS", [U("HANG 2")], [], ""))
    await asyncio.sleep(0.3)
    t.cancel()
    try:
        await t
    except asyncio.CancelledError:
        pass
    await asyncio.sleep(0.3)
    assert len(sent("turn/interrupt")) == 2, "abandoned request's turn not interrupted"
    print("ok: app-server: a turn past its time or whose caller hangs up is interrupted")

    _, calls, _ = await g.appserver_turn("default", "SYS", [U('CALL geo {"q": "x"}')], GEO, "")
    appserver.IDLE = appserver.HOLD = 0.2
    await asyncio.sleep(0.4)
    await g.appserver_turn("default", "SYS", [U("after")], [], "")
    appserver.IDLE = appserver.HOLD = 900
    await asyncio.sleep(0.3)
    assert len(sent("turn/interrupt")) == 3, "held turn never returned to not interrupted"
    replies = [json.loads(l) for l in open(logf)]
    assert any(m.get("method") is None and (m.get("result") or {}).get("success") is False
               and "cancelled" in json.dumps(m) for m in replies), "held call not refused"
    print("ok: app-server: a held turn nobody returns to is interrupted, its call refused")

    try:
        await g.appserver_turn("default", "SYS", [U("FAIL")], [], "")
        raise AssertionError("failed turn returned")
    except g.CodexError as e:
        assert "boom" in str(e), e
    try:
        await g.appserver_turn("default", "SYS", [U("DIE")], [], "")
        raise AssertionError("dead app-server returned")
    except g.CodexError as e:
        assert "exited" in str(e), e
    c, _, _ = await g.appserver_turn("default", "SYS", [U("again")], [], "")
    assert c == "ECHO: again effort=none", c
    assert len(sent("initialize")) == 2, "app-server not restarted"
    print("ok: app-server: a failed turn is an error, a dead app-server is started again")

    # Killed between requests, the next request at once (before the gate
    # has read its end): served on a new app-server, the history replayed,
    # not answered "app-server exited".
    c1, _, _ = await g.appserver_turn("default", "SYS", [U("kept")], [], "")
    g._appserver.proc.kill()
    c, _, _ = await g.appserver_turn("default", "SYS", [U("kept"), A(c1), U("later")], [], "")
    assert "later" in c and "kept" in c, c
    assert len(sent("initialize")) == 3, "app-server not restarted after a kill"
    print("ok: app-server: killed between requests, the next request served on a new one")

    # A revoked login: the error says so and carries its kind, for the
    # handler's 401 (checked over HTTP below), and the thread is dropped.
    try:
        await g.appserver_turn("default", "SYS", [U("UNAUTH")], [], "")
        raise AssertionError("revoked login returned")
    except g.CodexError as e:
        assert e.kind == "unauthorized" and g.login_refused(e), (e, e.kind)
    assert g.login_refused(g.CodexError("Error: not logged in"))
    assert not g.login_refused(g.CodexError("boom"))
    print("ok: app-server: a refused login is a CodexError of kind unauthorized")

asyncio.run(main())
PY

# 14b. The mode: app-server by default only with an isolated Codex home
#      (app-server cannot ignore the host's configuration); exec without one;
#      CODEX_GATE_APPSERVER=0/1 decides either way.
python3 - "$ROOT" <<'PY' || fail "mode choice"
import importlib.util, os, sys
def mode(env):
    for k in ("CODEX_GATE_APPSERVER", "CODEX_GATE_CODEX_HOME"):
        os.environ.pop(k, None)
    os.environ.update(env)
    spec = importlib.util.spec_from_file_location("g", sys.argv[1] + "/tools/codex-gate/codex_gate.py")
    m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
    return m.APPSERVER
assert mode({}) is False
assert mode({"CODEX_GATE_CODEX_HOME": "/x"}) is True
assert mode({"CODEX_GATE_CODEX_HOME": "/x", "CODEX_GATE_APPSERVER": "0"}) is False
assert mode({"CODEX_GATE_APPSERVER": "1"}) is True
PY
pass "app-server by default with an isolated Codex home, exec without"

# 15. Reasoning effort: exec mode passes the request's (or CODEX_GATE_EFFORT)
#     as model_reasoning_effort; claude-gate's "max" is Codex's xhigh.
python3 - "$ROOT" <<'PY' || fail "effort mapping"
import sys, importlib.util
spec = importlib.util.spec_from_file_location(
    "codex_gate", sys.argv[1] + "/tools/codex-gate/codex_gate.py")
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
argv = m.build_argv("default", None, "/tmp/l", "P", "high")
assert argv[argv.index("model_reasoning_effort=\"high\"") - 1] == "-c", argv
assert not any("model_reasoning_effort" in a for a in m.build_argv("default", None, "/tmp/l", "P")), argv
assert m.effort_for({"reasoning_effort": "max"}) == "xhigh"
assert m.effort_for({"reasoning_effort": "MEDIUM"}) == "medium"
assert m.effort_for({"reasoning_effort": "bogus"}) == m.DEFAULT_EFFORT == ""
PY
r="$(curl -sf "$BASE/v1/chat/completions" -H 'Content-Type: application/json' -d '{"model":"default","reasoning_effort":"low","messages":[{"role":"user","content":"MOCK_EFFORT"}]}')"
echo "$r" | grep -q '"content": "MOCK_EFFORT: low"' || fail "effort not taken from the request ($r)"
r="$(curl -sf "$BASE/v1/chat/completions" -H 'Content-Type: application/json' -d '{"model":"default","messages":[{"role":"user","content":"MOCK_EFFORT"}]}')"
echo "$r" | grep -q '"content": "MOCK_EFFORT: cli"' || fail "an effort passed with none asked ($r)"
pass "reasoning_effort mapped to Codex's effort, none by default"

# Bind guard: no authentication of its own, so a non-loopback host is
# refused at start unless CODEX_GATE_ALLOW_REMOTE=1, and then warned of.
out="$(CODEX_GATE_MOCK=1 CODEX_GATE_HOST=0.0.0.0 CODEX_GATE_PORT=21498 python3 -c "$LIMIT10" python3 "$GATE" 2>&1 || true)"
echo "$out" | grep -q "is not a loopback address" || fail "gate started on 0.0.0.0 without the override ($out)"
out="$(CODEX_GATE_MOCK=1 CODEX_GATE_HOST= CODEX_GATE_PORT=21498 python3 -c "$LIMIT10" python3 "$GATE" 2>&1 || true)"
echo "$out" | grep -q "is not a loopback address" || fail "gate started on every interface (empty host) ($out)"
CODEX_GATE_MOCK=1 CODEX_GATE_HOST=0.0.0.0 CODEX_GATE_ALLOW_REMOTE=1 CODEX_GATE_PORT=21498 \
    python3 "$GATE" >"${TMPDIR:-/tmp}/gate_remote.$$" 2>&1 &
RPID=$!
i=0
while ! curl -sf -m 1 "http://127.0.0.1:21498/health" >/dev/null 2>&1; do
    i=$((i+1))
    [ $i -lt 30 ] || { kill $RPID 2>/dev/null; fail "gate with the override did not come up"; }
    sleep 0.2
done
kill $RPID 2>/dev/null || true
wait $RPID 2>/dev/null || true
grep -q "WARNING listening on non-loopback" "${TMPDIR:-/tmp}/gate_remote.$$" || fail "override served without a warning ($(cat "${TMPDIR:-/tmp}/gate_remote.$$"))"
rm -f "${TMPDIR:-/tmp}/gate_remote.$$"
CODEX_GATE_MOCK=1 python3 - "$GATE" <<'PY' || fail "loopback classifier"
import importlib.util, sys
spec = importlib.util.spec_from_file_location("gate", sys.argv[1])
g = importlib.util.module_from_spec(spec); spec.loader.exec_module(g)
for h in ("127.0.0.1", "127.1.2.3", "::1", "[::1]", "localhost"):
    assert g.is_loopback(h), h
for h in ("0.0.0.0", "", "::", "192.168.1.5", "10.0.0.1", "example.com", "localhost.evil"):
    assert not g.is_loopback(h), h
PY
pass "non-loopback bind refused without CODEX_GATE_ALLOW_REMOTE=1, warned of with it"

# Edge cases (tools/gate-bench/CAMPAIGN.md, T1), app-server mode on the
# scripted app-server: malformed bodies, content parts, odd and large
# content, streaming, tool round trips, repeated results, races, clients
# hanging up mid-turn (exec mode's codex killed too), the limits.
python3 "$ROOT/tests/host/gate/edge.py" codex "$ROOT/tools/codex-gate/codex_gate.py" \
    "$ROOT/tests/host/codex/fake_appserver.py" || fail "edge cases"

echo "=== codex-gate mock-mode tests: all green ==="
