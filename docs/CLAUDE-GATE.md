# claude-gate — Anthropic models via the Claude Code CLI (subscription billing)

`tools/claude-gate/` is a host-side daemon that lets the whole InferNode LLM
stack — llmsrv, lucifer, and agents built on `/mnt/llm` — use Anthropic
models through the locally-authenticated **Claude Code CLI** instead of a
raw API key. On the wire it is an OpenAI-compatible endpoint on localhost,
so from InferNode's side it is just another `-b openai` backend:

```
agent ──/mnt/msg──▶ (agent loop stays in the agent)
   │
   ▼ /mnt/llm
llmsrv -b openai -u http://127.0.0.1:11435/v1
   │  OpenAI chat-completions (HTTP, localhost only)
   ▼
claude-gate (tools/claude-gate/claude_gate.py, aiohttp)
   │  Claude Agent SDK  (claude-agent-sdk, spawns the claude CLI)
   ▼
claude CLI ── subscription login / CLAUDE_CODE_OAUTH_TOKEN ──▶ Anthropic
```

> **The gate has no authentication.** Anything that can open a TCP connection
> to `127.0.0.1:11435` on this host (every local user and every process,
> a browser page's script included if it can reach loopback) can run turns
> on the account the CLI is logged in to, at that account's cost, and read
> what those turns return. Run it only on a machine whose local users you
> trust, keep it on loopback (a non-loopback `CLAUDE_GATE_HOST` is refused unless
> `CLAUDE_GATE_ALLOW_REMOTE=1`), and give other machines the model through
> llmsrv's authenticated 9P export, not this port.

**Daemon model in one paragraph:** one gate per host, listening on
`127.0.0.1:11435`, no authentication of its own (the localhost boundary is
the trust boundary; remote consumers go through llmsrv's authenticated 9P
export, never by exposing this port). Each incoming chat-completions request
becomes a Claude Agent SDK query, which drives the host's `claude` CLI under
the host's own login. Between requests it keeps two things: **held turns**,
tool-calling turns kept alive while InferNode executes the tools, and
**kept sessions**, the CLI session of each recent conversation, so that the
next request of a conversation is sent only its new messages (see
[Kept sessions and the prompt cache](#kept-sessions-and-the-prompt-cache)).

Its sibling [codex-gate](CODEX-GATE.md) does the same for OpenAI models
over the ChatGPT Codex CLI, on port 11436.

## Why a gateway (and not a new llmclient backend)

The CLI/Agent SDK is an agent harness, not a Messages endpoint: it wants to
run the tool loop itself and execute tools via MCP. InferNode's agents
require the opposite — the agent owns the loop, the tool policy, and
human-on-the-loop authorization. The gate bridges the inversion with a
**hanging tool handler**:

1. Every OpenAI `tools` entry in a request is registered as an in-process
   SDK MCP tool.
2. When Claude calls one, the handler does *not* execute anything — the gate
   answers the pending HTTP request with an ordinary OpenAI `tool_calls`
   response and parks the handler on a future. The SDK query stays alive.
3. llmsrv turns that into the `TOOL:` lines the agent already parses; the
   agent executes the tools through its own policy layer exactly as with
   Ollama.
4. The next HTTP request carries the `role=tool` results; they resolve the
   futures (matched by `tool_call_id`) and the query runs on to final text.

Correlation is unambiguous because llmsrv sessions are strictly sequential.
Held turns survive long waits (validated ≥90s; `CLAUDE_GATE_HOLD_TIMEOUT`,
default 1800s, bounds them — generous because tool authorization can park a
call on a human).

## HTTP API

All endpoints bind `127.0.0.1` only.

| Endpoint | Method | Purpose |
|---|---|---|
| `/v1/chat/completions` | POST | OpenAI chat completions. Accepts `messages`, `tools` (OpenAI function format), `model`, `stream`, `reasoning_effort`. Returns `choices[0].message.content` / `.tool_calls` (`arguments` is a JSON string), `finish_reason` `stop`/`tool_calls`, and `usage` (below). `stream:true` yields single-chunk SSE ending in `data: [DONE]`. |
| `/v1/models` | GET | Advertised model aliases (`sonnet`, `opus`, `haiku`) — what llmsrv's `/mnt/llm/models` and the Settings picker show. Full `claude-*` ids are also accepted on requests. |
| `/health` | GET | Liveness + gauges. |

`/v1/models` gives each model's `context_window`, as the CLI knows it, and
lists the models requests have named beside the advertised ones: llmsrv sets
the size at which it compacts a session by it. When llmsrv has compacted a
history in the middle of a turn, the gate drops the turn it was holding, whose
CLI session has the whole of the old history, and replays the new one.

`/health` response:

```json
{"status": "ok", "backend": "claude-agent-sdk", "held_turns": 0,
 "sessions": true, "conversations": 2, "busy": 0, "effort": "low",
 "stateless": false, "hardened": true, "cli_version": "2.1.351",
 "cli_sessions": 3, "foreign_tools": [],
 "models_served": {"claude-sonnet-5-5": 7},
 "stop_reasons": {"tool_use": 4, "end_turn": 3}}
```

- `status` — always `"ok"` if the daemon is serving.
- `backend` — `"claude-agent-sdk"` normally; `"mock"` when started with
  `CLAUDE_GATE_MOCK=1` (deterministic test backend, no CLI, no billing).
- `held_turns` — number of tool-calling turns currently parked waiting for
  results. Nonzero while an agent is mid-tool-loop is normal; a value that
  never drains suggests an orphaned turn (self-reaped after
  `CLAUDE_GATE_HOLD_TIMEOUT`, default 30 min).
- `sessions` — whether conversations are kept (`CLAUDE_GATE_SESSIONS`);
  `conversations` — how many are kept now.
- `busy` — turns running now (a CLI working on a request). After every
  client has its answer or has hung up, it is 0.
- `effort` — the effort used when a request names none (`cli`: the CLI's own).
- `stateless` — nothing of one request is kept for the next
  (`CLAUDE_GATE_SESSIONS=0`). A turn waiting for tool results is held either way.
- `hardened` — the SDK takes every option that keeps the CLI's own tools,
  settings, MCP servers and prompt out of a turn, and no session has been
  given a tool the caller did not send.
- `cli_version`, `cli_sessions`, `foreign_tools`, `models_served`,
  `stop_reasons` — what the CLI has said of itself since the gate started: its
  version, the sessions that reported their tools, the tools offered that no
  caller sent (none, if the gate is doing its work), how many API calls each
  model answered (it need not be the model asked for), and why they ended.

A usage limit is answered with HTTP 429 and an overloaded model with 503, in
[codex-gate's](CODEX-GATE.md) form: `type`, `code` and `reason` of
`usage_limit` or `model_capacity`, `retryable: true`, and `retry_after` in
seconds when the CLI said when the limit ends.

`usage` counts every API call the CLI made for the request: `prompt_tokens`
is the context of the last call, `completion_tokens` all output (thinking
included), `prompt_tokens_details.cached_tokens` the tokens read from the
prompt cache, and `gate` the breakdown as Anthropic bills it:
`{api_calls, input_tokens, cache_read_input_tokens,
cache_creation_input_tokens, output_tokens}` (uncached input, cache reads at
0.1× the input price, cache writes at 2× for the CLI's hour-long entries).
`tools/gate-bench/` replays an agent conversation and totals these.

## Kept sessions and the prompt cache

llmsrv sends the whole conversation with every request, as the OpenAI API
expects. Anthropic's prompt cache can serve a repeated prefix at a tenth of
the price, but only if each request's prompt begins with the last one's. A
CLI session started afresh for each request, with the history replayed as a
block of text, does not: the history was written to the cache again at every
user turn, at twice the input price, and never read back.

So the gate keeps the CLI session (a `ClaudeSDKClient`) of each conversation
it has answered. A request **continues** a kept conversation when its
messages are exactly the ones that conversation was last given (compared by
hash, the system prompt, model, tools and effort included), then the answer
the gate gave, then only new user messages. Those new messages are all the
CLI is sent; the history it already holds is read from the cache. Anything
else (an edited or compacted history, a regenerated answer, other tools)
starts a new session with the history replayed, as before; nothing is ever
answered from the wrong conversation. The tool loop within a turn is held as
it always was.

Measured with `tools/gate-bench` (ten turns of three tool calls, haiku), the
write at each turn's start grew with the conversation (0.6K to 21.6K tokens)
without sessions and stayed at 5-8K with them: turn starts 35% cheaper over
ten turns, a CLI process start (~0.6 s) saved each turn, and the saving grows
with the conversation: over twenty turns the conversation cost 77% less
(cache writes 64K tokens against 516K) and ran 3.4 times as fast. Through the whole Veltro stack (`veltro`, llmsrv,
three resumed turns) each request after the first read the conversation from
the cache and wrote only what was new (100-900 tokens).

`CLAUDE_GATE_SESSIONS=0` turns this off. At most `CLAUDE_GATE_SESSION_MAX`
(8) conversations are kept; one idle for `CLAUDE_GATE_SESSION_IDLE` seconds
(900) is closed. A gate restart loses them: the next request replays.

## Reasoning effort

The CLI thinks before it answers by default, and on agent turns that was most
of the output billed: answers of a kilobyte took 2.5-12K output tokens. A
request's `reasoning_effort` (`low`, `medium`, `high`, `xhigh`, `max`) is
passed to the CLI as its effort. llmsrv sends one only when the session's
thinking budget is not 0 (`echo 30000 > /mnt/llm/N/thinking`, or `max`;
veltrosrv's `think N`): the level is the session's `reasoning` file if set,
else one made from the budget. `reasoning` alone sends nothing, since a model
llmclient does not know is asked to think only when thinking is on. With
none in the request the gate uses
`CLAUDE_GATE_EFFORT`, default `low`, which cut four agent turns from 89 s to
28 s and their final answers to a third of the tokens. `CLAUDE_GATE_EFFORT=cli`
leaves the CLI's own default. (Setting thinking off in the SDK had no effect;
effort does.)

## Lifecycle & startup

**InferNode does not start the gate.** emu never manages host daemons; the
gate must already be listening when llmsrv dials it. If it isn't, asks fail
with a connection error and the Veltro greeting reports "The Claude CLI
gateway is configured, but I can't reach it." Three ways to run it:

1. **Manual (any host)** — `tools/claude-gate/serve-claude-gate.sh` runs it
   in the foreground (first run bootstraps a private venv). Good for dev.
2. **Linux, systemd (recommended on servers)** — install the unit once, then
   `llmctl set claude` starts it on demand (and points ndb at it):
   ```sh
   mkdir -p ~/.config/systemd/user
   cp tools/claude-gate/claude-gate.service ~/.config/systemd/user/
   systemctl --user daemon-reload
   llmctl set claude
   systemctl --user enable claude-gate    # optional: autostart at login
   ```
3. **macOS, launchd (autostart at login)** — install the LaunchAgent:
   ```sh
   cp tools/claude-gate/com.nervsystems.claude-gate.plist ~/Library/LaunchAgents/
   # edit the checkout path inside the plist if yours differs, then:
   launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.nervsystems.claude-gate.plist
   ```
   Logs land in `/tmp/claude-gate.log`. Remove with
   `launchctl bootout gui/$(id -u)/com.nervsystems.claude-gate`.

Config (env, read at start): `CLAUDE_GATE_HOST` / `CLAUDE_GATE_PORT`
(default `127.0.0.1:11435`; a non-loopback host is refused at start, since the
gate has no authentication, unless `CLAUDE_GATE_ALLOW_REMOTE=1`, which logs a
warning), `CLAUDE_GATE_MODEL` (default `sonnet`), `CLAUDE_GATE_MODELS` (comma-separated,
what `/v1/models` lists; default `sonnet,opus,haiku`),
`CLAUDE_GATE_HOLD_TIMEOUT` (seconds, default 1800), `CLAUDE_GATE_SESSIONS`
(default `1`), `CLAUDE_GATE_SESSION_MAX` (8), `CLAUDE_GATE_SESSION_IDLE`
(seconds, 900), `CLAUDE_GATE_EFFORT` (default `low`; `cli` for the CLI's
own), `CLAUDE_GATE_MAX_BODY` (bytes of a request, default 64 MB),
`CLAUDE_GATE_MAX_TOOL_CHARS` (4000000) and `CLAUDE_GATE_MAX_TOOL_TOKENS`
(1000000), the largest tool result passed to the model whole (past the
CLI's own limits, 100K characters and 25K tokens, it saved a result to a
file the model could not read), `CLAUDE_GATE_MOCK`, `CLAUDE_GATE_DEBUG`.

A client that hangs up mid-turn (llmsrv's cancel, Lucifer's `/stop`) stops
the turn: the CLI's work is interrupted and the conversation dropped, so the
next request replays the history. A malformed request is a 400 saying what
is wrong.

## Setup (pointing InferNode at it)

```sh
claude login                      # once — or export CLAUDE_CODE_OAUTH_TOKEN
tools/claude-gate/serve-claude-gate.sh   # or systemd/launchd per above
```

On a fresh install the first-run wizard offers **Claude CLI** directly, so a
user on a subscription never has to reach for an API key. Otherwise set
it from **Settings → LLM → Backend → "Claude CLI"** (writes
`backend=cli` + `url=http://127.0.0.1:11435/v1` to `/lib/ndb/llm`), or edit
`~/.infernode/lib/ndb/llm` directly and restart llmsrv. Plain
`backend=openai` with the same URL also works (useful when older checkouts
share the ndb).

Headless auth for systemd/launchd: `claude setup-token` on any machine,
then put `CLAUDE_CODE_OAUTH_TOKEN=...` in `~/.config/claude-gate/env`
(mode 600).

On Linux with the `/llm` synthfs mounted (llmctl9p), the Settings "Claude
CLI" Apply hands off to `llmctl set claude` automatically; `llmctl set
ollama|sglang` switches back (restoring `backend=openai`), and
`llmctl status` / `llmctl health claude` report on it.

## Billing — read this once

Headless CLI / Agent SDK usage does **not** draw from the interactive
subscription pool. Since 2026-06-15 it consumes the plan's monthly **Agent
SDK credit** (Max 5x: $100/mo, Max 20x: $200/mo) metered at standard API
token rates, with overage billed beyond it. Fine for interactive traffic;
do the math before fleet-scale experiments. All consumers of one gate share
one credit pool and one auth identity.

**ANTHROPIC_API_KEY silently outranks subscription auth in the CLI.** The
serve script unsets it, and the gate refuses to start if it leaks through
(`CLAUDE_GATE_ALLOW_API_KEY=1` overrides deliberately).

## ndb / config reference

| key | value | meaning |
|---|---|---|
| `backend=` | `cli` | CLI gateway. Boot profiles launch `llmsrv -b openai` for it (`lib/lucifer/llmsrv.sh`, which `lib/sh/profile` runs, and `lib/sh/serve-profile`, match `openai cli codex`). |
| `url=` | `http://127.0.0.1:11435/v1` | Override port via `CLAUDE_GATE_PORT` (gate) + `CLAUDE_GATE_URL` (llmctl). |
| `model=` | `sonnet` \| `opus` \| `haiku` | Aliases pass straight to the CLI; full `claude-*` ids also work. |

## Limitations / notes

- **Replay when a conversation is not kept.** A conversation the gate has
  not kept (the first request, a changed history, after a restart or with
  `CLAUDE_GATE_SESSIONS=0`) is replayed as text into a new session. A kept
  session is the CLI's view of the conversation: compaction in llmsrv
  changes the history, so the request after it starts a new session.
- **Not as root.** The CLI refuses `--dangerously-skip-permissions`
  (what the gate's `bypassPermissions` passes) under root or sudo, so a
  gate started as root, as in most containers, cannot start a turn. The
  gate logs the CLI's standard error (`cli: ...`) and says so; run it as
  an ordinary user (`tests/charon/agent/run.py` does, as `GATE_USER`).
- **`temperature`/`max_tokens` are accepted and ignored** — current Anthropic
  models don't take sampling params, and the CLI owns generation limits.
- The gate strips the SDK's `mcp__nerva__` prefix from tool names so the
  agent's dispatcher sees the bare names it registered.
- Claude Code's built-in tools (Bash/Read/Write/…) are disabled
  (`tools=[]` + explicit disallow list); host settings, CLAUDE.md files, and
  host MCP configs are never loaded (`setting_sources=[]`,
  `strict_mcp_config`).
- A gate restart mid-tool-loop orphans held turns; the next request with
  stale tool results falls back to a fresh query with the results replayed
  as text (degraded but non-fatal; the agent's loop recovers).

## Tests

```sh
./tests/host/claude_gate_test.sh    # mock-mode: OpenAI surface, tool bridge,
                                    # kept sessions, effort
./tests/host/llmctl_test.sh         # llmctl incl. set claude / backend=cli
./tests/host/gate_stack_test.sh     # both mock gates under llmsrv, tools9p and
                                    # veltrosrv: tools, effort, cancel, two
                                    # sessions, the gate down and back
                                    # (GATE=claude or codex for one)
./tests/host/gate_lucifer_test.sh   # Lucifer (SDL dummy) chatting through it,
                                    # stop, two activities, a task agent;
                                    # LIVE=claude for the real CLI
./tests/host/llmsrv_retry_fd_test.sh # a request retried after a 503 on a
                                    # kept connection arrives intact
```

`tools/gate-bench/CAMPAIGN.md` is the test campaign and its results:
`live.py` (hang-ups, a killed CLI, large tool results, injection, restart)
and `soak.py` against the real CLI.

Live end-to-end (needs a logged-in CLI; bills the Agent SDK credit): start
the gate, then inside emu `llmsrv -b openai -u http://127.0.0.1:11435/v1`
and ask through `/mnt/llm`.
