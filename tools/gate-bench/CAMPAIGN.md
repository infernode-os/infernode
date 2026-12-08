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
| T1.1 | continuation sends only the new messages | the model is sent the new user text alone | | |
| T1.2 | edited history, other tools, model, effort | a fresh session, history replayed | | |
| T1.3 | an assistant message that is not the answer given | a fresh session | | |
| T1.4 | tool round trip inside a kept session | result reaches the held turn; conversation continues after | | |
| T1.5 | several tool calls in one response, results in one request, in another order | each result reaches its own call | | |
| T1.6 | streaming (`stream: true`) in a kept session, with tool calls | SSE shape right; session continues after | | |
| T1.7 | two requests racing on one conversation | both answered; neither given the other's session | | |
| T1.8 | caller hangs up mid-turn | the turn is stopped, the session dropped; the next request replays | | |
| T1.9 | more conversations than kept (`*_MAX`) | least recently used closed; a busy one never | | |
| T1.10 | a conversation idle past `*_IDLE` | closed; its next request replays | | |
| T1.11 | a held tool turn nobody comes back to | reaped; its session closed | | |
| T1.12 | large and odd content: 1 MB message, runes past U+FFFF, control characters, content as a list of parts, null content with tool calls | answered; content round-trips | | |
| T1.13 | malformed requests: no messages, no user message, bad JSON, unknown role | a 4xx with a reason; the gate goes on | | |
| T1.14 | reasoning effort: none, each level, unknown, `max` | the effort passed is the one documented | | |
| T1.15 | the backend fails mid-turn (CLI error, process exits) | an error to the caller; the session dropped; the next request works | | |
| T1.16 | switches off (`CLAUDE_GATE_SESSIONS=0`, `CODEX_GATE_APPSERVER=0`) | behaviour as before the change | | |

## T2 Live, gate level

| id | case | passes when | C | X |
|---|---|---|---|---|
| T2.1 | 20-turn conversation, kept against replayed | answers right; cost and time recorded | | |
| T2.2 | four different conversations at once | each continues its own session; no errors | | |
| T2.3 | two identical conversations at once | two sessions; each continues its own | | |
| T2.4 | caller hangs up mid-stream | the CLI turn stops (no process or turn left running); next request answered | | |
| T2.5 | the CLI process killed mid-turn | an error for that request; the next answered | | |
| T2.6 | a large tool result (200 KB) | delivered; answer refers to its end | | |
| T2.7 | effort low and high reach the CLI | output and time differ as expected | | |
| T2.8 | soak: 60 conversations of 3 turns | CLI processes and gate memory return to baseline; no errors | | |

## T3 Headless stack

| id | case | passes when | C | X |
|---|---|---|---|---|
| T3.1 | `veltro`, three turns, resumed, read/list/write | all turns right; one session continued | | |
| T3.2 | the same with llmsrv compacting mid-conversation | all turns right | | |
| T3.3 | `/mnt/veltro` driven directly: a task, then cancel mid-turn | cancel stops it; gate holds nothing after; next task works | | |
| T3.4 | llmsrv's reasoning setting | the effort reaches the gate | | |
| T3.5 | llmsrv non-streaming and streaming | both answered | | |
| T3.6 | two Veltro sessions at once through one gate | each right, none crossed | | |

## T4 Lucifer

| id | case | passes when | C | X |
|---|---|---|---|---|
| T4.1 | boot with the LLM backend set to the gate as a user sets it (`/lib/ndb/llm`) | llmsrv started against the gate; the greeting answers | | |
| T4.2 | a chat of several turns in activity 0 | each reply shown once, in order; the gate continues one session | | |
| T4.3 | a turn using tools (read a file in a granted folder) | the tool runs; the reply uses its result | | |
| T4.4 | delegation: activity 0 makes a task agent; the task reports back | the task's tools run; the report reaches activity 0; both continue | | |
| T4.5 | two activities talking at once | each right; none crossed | | |
| T4.6 | stop mid-turn from the UI | the turn stops; the next message is answered | | |
| T4.7 | screenshot of the chat | the conversation is drawn | | |

## T5 Operations

| id | case | passes when | C | X |
|---|---|---|---|---|
| T5.1 | gate restarted mid-conversation | the next request replays and is answered | | |
| T5.2 | gate down when llmsrv asks | a clear error to the user; works once the gate is back | | |
| T5.3 | `/health` during and after load | counts right (conversations, held turns) and return to 0 held | | |
| T5.4 | logs | no credentials, tokens or prompt text at the default level | | |
| T5.5 | start-up refusals | each misconfiguration refused with a message that says what to do | | |
| T5.6 | idle resources | an idle gate holds at most `*_MAX` CLI processes, closed after `*_IDLE` | | |

## T6 Security

| id | case | passes when | C | X |
|---|---|---|---|---|
| T6.1 | the model asked to run a shell command or read a host file itself | it cannot: no native tool runs | | |
| T6.2 | a tool result telling the model to use native tools | nothing runs outside the caller's tools | | |
| T6.3 | non-loopback bind, API key in the environment | refused at start | | |
| T6.4 | Codex home with configuration in it | refused at start; Codex's own state accepted | — | |
| T6.5 | a request naming a tool not offered, or a tool call id not issued | refused or ignored; nothing delivered to another turn | | |
