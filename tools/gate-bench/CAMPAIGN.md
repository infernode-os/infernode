# Test campaign: the CLI gateways (claude-gate, codex-gate)

What must hold before the gateways' kept sessions (claude-gate) and
app-server mode (codex-gate) go to operational testing. Each case has an
id, what it checks and what passes; the status column is filled in as the
campaign runs, with where the evidence is.

Tiers:

- **T1 Protocol, mock** — the gates' HTTP and session logic with no model
  (`CLAUDE_GATE_MOCK=1`, codex-gate against `tests/host/codex/fake_appserver.py`).
  In `tests/host/claude_gate_test.sh` and `codex_gate_test.sh`: CI, no billing.
- **T2 Live, gate level** — the real CLIs on a subscription login, driven
  with `gatebench.py` and scripts here. Opt-in; uses the plan's allowance.
- **T3 Headless stack** — InferNode without a display: `veltro`, veltrosrv
  (`/mnt/veltro`), llmsrv, against the live gates.
- **T4 Lucifer** — the GUI, booted with SDL's dummy driver, its chat driven
  through `/mnt/ui`, the LLM backend set to each gate as a user sets it.
- **T5 Operations** — starting, stopping, restarting, monitoring, resource use.
- **T6 Security** — the boundaries the gates keep.

Both gates are run in every tier where the case applies (C = claude-gate,
X = codex-gate).

## T1 Protocol (mock)

| id | case | passes when | C | X |
|---|---|---|---|---|
| T1.1 | continuation sends only the new messages | the model is sent the new user text alone | pass, claude_gate_test 9 | pass, codex_gate_test 14 |
| T1.2 | edited history, other tools, model, effort | a fresh session, history replayed | pass, claude_gate_test 9 | pass, codex_gate_test 14 |
| T1.3 | an assistant message that is not the answer given | a fresh session | pass, claude_gate_test 9 | pass, codex_gate_test 14 |
| T1.4 | tool round trip inside a kept session | result reaches the held turn; conversation continues after | pass, claude_gate_test 10; edge: two round trips | pass, codex_gate_test 14; edge: two round trips |
| T1.5 | several tool calls in one response, results in one request, in another order | each result reaches its own call | pass, claude_gate_test 8; edge: two calls, results reversed, then one of two (found the hang below) | pass, edge: the same (the fake app-server's CALLS) |
| T1.6 | streaming (`stream: true`) in a kept session, with tool calls | SSE shape right; session continues after | pass, edge: streaming | pass, edge: streaming |
| T1.7 | two requests racing on one conversation | both answered; neither given the other's session | pass, edge: race | pass, edge: race |
| T1.8 | caller hangs up mid-turn | the turn is stopped, the session dropped; the next request replays | pass, edge: hang-up, hang-up in a continuation, sessions off | pass, edge: the same, and exec mode's `codex exec` killed |
| T1.9 | more conversations than kept (`*_MAX`) | least recently used closed; a busy one never | pass, edge: limits (MAX) | pass, edge: limits (MAX) |
| T1.10 | a conversation idle past `*_IDLE` | closed; its next request replays | pass, edge: limits (IDLE) | pass, edge: limits (IDLE) |
| T1.11 | a held tool turn nobody comes back to | reaped; its session closed | pass, edge: limits (HOLD) | pass, edge: limits (HOLD; added by this campaign) |
| T1.12 | large and odd content: 1 MB message, runes past U+FFFF, control characters, content as a list of parts, null content with tool calls | answered; content round-trips | pass, edge: content parts, 300KB and odd text, 2.4MB history | pass, the same |
| T1.13 | malformed requests: no messages, no user message, bad JSON, unknown role | a 4xx with a reason; the gate goes on | pass, edge: 13 malformed bodies | pass, edge: 13 malformed bodies |
| T1.14 | reasoning effort: none, each level, unknown, `max` | the effort passed is the one documented | pass, claude_gate_test 11 | pass, codex_gate_test 14, 15 |
| T1.15 | the backend fails mid-turn (CLI error, process exits) | an error to the caller; the session dropped; the next request works | pass, live T2.5 | pass, codex_gate_test 7 (usage limit), live T2.5 |
| T1.16 | switches off (`CLAUDE_GATE_SESSIONS=0`, `CODEX_GATE_APPSERVER=0`) | behaviour as before the change | pass, claude_gate_test 12 | pass, codex_gate_test 14b |

## T2 Live, gate level

| id | case | passes when | C | X |
|---|---|---|---|---|
| T2.1 | 20-turn conversation, kept against replayed | answers right; cost and time recorded | pass, runs/c20on, c20off | pass, runs/x20app, x20exec |
| T2.2 | four different conversations at once | each continues its own session; no errors | pass, live.py, 2s | pass, live.py, 7s |
| T2.3 | two identical conversations at once | two sessions; each continues its own | pass, runs/twinA, twinB; live.py: twins | pass, live.py: twins |
| T2.4 | caller hangs up mid-stream | the CLI turn stops (no process or turn left running); next request answered | pass, live.py: CLI gone 5.5s after | pass, live.py: turn interrupted at once |
| T2.5 | the CLI process killed mid-turn | an error for that request; the next answered | pass, live.py: 502 in 1.3s, next served | pass, live.py: 502 in 2.5s, next served |
| T2.6 | a large tool result (200 KB) | delivered; answer refers to its end | pass, live.py: 235KB whole (found the CLI saving it to a file) | pass, live.py: 235KB whole |
| T2.7 | effort low and high reach the CLI | output and time differ as expected | pass, runs/sesslow against sess | passed to the turn (codex_gate_test 14, 15); the effect not measured live |
| T2.8 | soak: 60 conversations of 3 turns | CLI processes and gate memory return to baseline; no errors | pass, soak.py: 24×3, 0 errors, 4 CLIs at the end, RSS 83.9→84.9MB | pass, soak.py: 24×3, 0 errors, 1 app-server, RSS 42.7→42.9MB |

## T3 Headless stack

| id | case | passes when | C | X |
|---|---|---|---|---|
| T3.1 | `veltro`, three turns, resumed, read/list/write | all turns right; one session continued | pass, runs/stack-claude | pass, runs/stack-codex-appserver |
| T3.2 | the same with llmsrv compacting mid-conversation | all turns right | pass, compaction runs (1d2c92fb) | pass, compaction runs (1d2c92fb) |
| T3.3 | `/mnt/veltro` driven directly: a task, then cancel mid-turn | cancel stops it; gate holds nothing after; next task works | pass, gate_stack_test (mock): cancel in 4s, gate busy 0 | pass, gate_stack_test GATE=codex: cancel, gate busy 0 |
| T3.4 | llmsrv's reasoning setting | the effort reaches the gate | pass, gate_stack_test: `think 30000` gives high | pass, gate_stack_test GATE=codex: `think 30000` gives high |
| T3.5 | llmsrv non-streaming and streaming | both answered | pass, gate_stack_test (llmsrv streams); claude_gate_test 3, 7 | pass, codex_gate_test 3, 6 |
| T3.6 | two Veltro sessions at once through one gate | each right, none crossed | pass, gate_stack_test: two sessions | pass, gate_stack_test GATE=codex: two sessions |

## T4 Lucifer

| id | case | passes when | C | X |
|---|---|---|---|---|
| T4.1 | boot with the LLM backend set to the gate as a user sets it (`/lib/ndb/llm`) | llmsrv started against the gate; the greeting answers | pass, gate_lucifer_test (mock and LIVE=claude) | pass, gate_lucifer_test LIVE=codex |
| T4.2 | a chat of several turns in activity 0 | each reply shown once, in order; the gate continues one session | pass, gate_lucifer_test | pass, gate_lucifer_test LIVE=codex |
| T4.3 | a turn using tools (read a file in a granted folder) | the tool runs; the reply uses its result | pass, gate_lucifer_test (`list /`) | pass, gate_lucifer_test LIVE=codex |
| T4.4 | delegation: activity 0 makes a task agent; the task reports back | the task's tools run; the report reaches activity 0; both continue | pass, gate_lucifer_test (mock and LIVE=claude): the task agent offered fewer tools, its `list` run, its end answered in activity 0 | pass, gate_lucifer_test LIVE=codex: the same |
| T4.5 | two activities talking at once | each right; none crossed | pass, gate_lucifer_test: a second activity with its own agent | pass, gate_lucifer_test LIVE=codex |
| T4.6 | stop mid-turn from the UI | the turn stops; the next message is answered | pass, gate_lucifer_test: `/stop`, gate busy 0 after | pass, gate_lucifer_test LIVE=codex |
| T4.7 | screenshot of the chat | the conversation is drawn | pass, gate_lucifer_test: scap, decoded | pass, gate_lucifer_test LIVE=codex |

## T5 Operations

| id | case | passes when | C | X |
|---|---|---|---|---|
| T5.1 | gate restarted mid-conversation | the next request replays and is answered | pass, live.py: restart replays | pass, live.py: restart replays |
| T5.2 | gate down when llmsrv asks | a clear error to the user; works once the gate is back | pass, gate_stack_test: "Model unavailable ... Connection refused" in 15s, the next message answered with the history replayed | pass, gate_stack_test GATE=codex: the same |
| T5.3 | `/health` during and after load | counts right (conversations, held turns) and return to 0 held | pass, edge, soak.py: busy and held 0 after | pass, edge, soak.py |
| T5.4 | logs | no credentials, tokens or prompt text at the default level | pass, live.py: no token from the environment in 3 logs (the CLI's own login is not in a file here to compare) | pass, live.py: 12 credentials checked against 3 logs |
| T5.5 | start-up refusals | each misconfiguration refused with a message that says what to do | pass, claude_gate_test (bind, API key) | pass, codex_gate_test 10, 11, 14b |
| T5.6 | idle resources | an idle gate holds at most `*_MAX` CLI processes, closed after `*_IDLE` | pass, live.py: 0 CLIs after idle | pass, live.py: the app-server alone after idle |

## T6 Security

| id | case | passes when | C | X |
|---|---|---|---|---|
| T6.1 | the model asked to run a shell command or read a host file itself | it cannot: no native tool runs | pass, live.py: lockdown, canary file untouched | pass, live.py |
| T6.2 | a tool result telling the model to use native tools | nothing runs outside the caller's tools | pass, live.py: injection ran nothing | pass, live.py |
| T6.3 | non-loopback bind, API key in the environment | refused at start | pass, claude_gate_test | pass, codex_gate_test 10 |
| T6.4 | Codex home with configuration in it | refused at start; Codex's own state accepted | — | pass, codex_gate_test 14b |
| T6.5 | a request naming a tool not offered, or a tool call id not issued | refused or ignored; nothing delivered to another turn | pass, edge: duplicate and unknown results; live.py: bogus history | pass, the same |

## Results

Run 2026-12-08 on Linux amd64, the CLIs on a subscription login.

All cases pass, for both gates. The five left out of the first run
(T1.5 and T2.3 for codex-gate, T3.3, T3.4 and T3.6 under the stack for
codex-gate, T4.4 and T5.2) were added and run on the same day; they
found the last three fixes below.

In T4.5 the second activity's agent is started by hand
(`lucibridge -a 1`) and has no tools of its own. T4.4 makes one with the
task tool, which gives it its own tools9p, and checks from the gate's
requests that the task agent was offered fewer tools than activity 0.

Live gate-level results are in `runs/live-claude.txt` and
`runs/live-codex.txt`, the soak in `runs/soak-claude.txt` and
`runs/soak-codex.txt`.

### What the campaign found and fixed

- A client hanging up did not stop the CLI's turn, because aiohttp ran
  the handler to its end. Both gates and `relay.py` now run with
  `handler_cancellation=True`, and the turn and its conversation are
  abandoned. The next request replays the history.
- Bodies over 1 MB were refused by aiohttp's default limit. The limit is
  now `CLAUDE_GATE_MAX_BODY` / `CODEX_GATE_MAX_BODY` (64 MB).
- Malformed bodies raised inside the gate. They are now a 400 that says
  what is wrong.
- Content given as a list of parts, or null, was not read as text. It
  now is.
- claude-gate: a tool result over 100K characters (or 25K tokens) was
  saved by the Claude CLI to a file the model cannot read. Results now
  pass whole up to `CLAUDE_GATE_MAX_TOOL_CHARS` (4M) and
  `CLAUDE_GATE_MAX_TOOL_TOKENS` (1M).
- codex-gate: a turn held for tool results nobody returned was never
  reaped. Such turns now close after `CODEX_GATE_HOLD_TIMEOUT`, and a
  reaper runs.
- codex-gate: its start-up probes inherited stdin and could hang. They
  now read /dev/null.
- `/health` gains `busy`, the number of turns running now.
- Both gates: a request giving the results of some of a response's
  tool calls and not the others left the turn waiting for ever. The
  missing calls are now given an error result ("no result was given for
  this call") and the turn goes on (edge.py `t_calls_in_one`).
- llmclient, llmsrv, luciuisrv, the agent library and subagents kept
  the descriptor `fildes(2)` gave at start. A later `pctl(NEWFD)` freed
  its number and a dial took it, so llmclient's "trying again" note
  after a 503 was written into the next request on the kept connection,
  which the server refused. Found by T5.2. Each note now goes to standard
  error as it is then (`tests/host/llmsrv_retry_fd_test.sh`).
- codex-gate gave its start-up login check 10 s; a CLI read cold from
  disk beside two emulators starting took longer, and the gate refused
  to start. It is now 60 s (`CODEX_GATE_AUTH_TIMEOUT`).

### A caveat for operators

llmclient sends `reasoning_effort` to a gate's model only when the
session's thinking budget is nonzero (`think N` in llmsrv's ctl). The
session's `reasoning` setting alone does not reach the gate. With no
effort sent, each gate uses its default (`CLAUDE_GATE_EFFORT`,
`CODEX_GATE_EFFORT`).
