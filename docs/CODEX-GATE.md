# codex-gate — OpenAI models via the ChatGPT Codex CLI (subscription billing)

`tools/codex-gate/` is a host-side daemon that lets the whole InferNode LLM
stack — llmsrv, lucifer, and agents built on `/mnt/llm` — use OpenAI models
through the locally-authenticated **Codex CLI** instead of a raw API key. On
the wire it is an OpenAI-compatible endpoint on localhost, so from
InferNode's side it is just another `-b openai` backend:

```
agent ──/mnt/msg──▶ (agent loop stays in the agent)
   │
   ▼ /mnt/llm
llmsrv -b openai -u http://127.0.0.1:11436/v1
   │  OpenAI chat-completions (HTTP, localhost only)
   ▼
codex-gate (tools/codex-gate/codex_gate.py, aiohttp)
   │  one `codex exec --json` per request
   ▼
codex CLI ── `codex login` (ChatGPT sign-in) ──▶ OpenAI
```

It is the sibling of [claude-gate](CLAUDE-GATE.md) and occupies exactly the
same slot in the stack: one gate per host, listening on `127.0.0.1:11436`,
no authentication of its own (the localhost boundary is the trust boundary;
remote consumers go through llmsrv's authenticated 9P export, never by
exposing this port).

> **The gate has no authentication.** Anything that can open a TCP connection
> to `127.0.0.1:11436` on this host (every local user and every process,
> a browser page's script included if it can reach loopback) can run turns
> on the account the CLI is logged in to, at that account's cost, and read
> what those turns return. Run it only on a machine whose local users you
> trust, keep it on loopback (a non-loopback `CODEX_GATE_HOST` is refused unless
> `CODEX_GATE_ALLOW_REMOTE=1`), and give other machines the model through
> llmsrv's authenticated 9P export, not this port.

## Why a gateway (and not a new llmclient backend)

Same reason as claude-gate: the CLI is an agent harness, not a Messages
endpoint. It wants to run the tool loop itself; InferNode's agents require
the opposite — the agent owns the loop, the tool policy, and
human-on-the-loop authorization.

## How the tool bridge differs from claude-gate

claude-gate registers each requested tool as an in-process SDK MCP tool
whose handler parks on a future, so one CLI session stays live across a tool
round-trip ("held turns"). The Codex CLI offers no in-process MCP server,
and `codex exec` cancels MCP tool calls non-interactively unless approvals
*and* the sandbox are disabled wholesale — not a trade a default install
should make. So this gate bridges at the **prompt** level:

1. The request's tool definitions are rendered into the prompt as an
   `<available_tools>` manifest.
2. A fixed Codex developer instruction identifies that manifest as a virtual
   caller-tool protocol, and `--disable shell_tool` prevents the CLI's native
   shell from competing with it. The model must request effects from Veltro,
   not inspect the gateway host.
3. `codex exec --output-schema` constrains the final agent message to
   `{"content": str, "tool_calls": [{"name", "arguments"}]}`.
4. A non-empty `tool_calls` array becomes an ordinary OpenAI `tool_calls`
   response with `finish_reason: tool_calls`. llmsrv turns that into the
   `TOOL:` lines the agent already parses, and the agent executes the tools
   through its own policy layer exactly as with Ollama.
5. llmsrv owns the transcript and re-sends it in full, so the results arrive
   as `role=tool` messages on the next request and are replayed into a fresh
   `codex exec`.

**The CLI session is therefore stateless.** There are no held CLI sessions
and no `CODEX_GATE_HOLD_TIMEOUT`; the
price is that no CLI session spans a tool round-trip — each request is one
`codex exec` with the transcript replayed. `/health` still reports
`held_turns` for surface parity with claude-gate; it is always 0. This does
not mean `CODEX_HOME` is stateless: the CLI may write operational files there
even when each invocation uses `--ephemeral`. An in-flight HTTP request is not
durable across a gateway restart; the caller must retry it.

A reply that isn't the agreed JSON object is treated as plain content rather
than an error — degraded, never fatal.

## App-server mode (the default with an isolated Codex home)

Replayed into a new `codex exec` each request, a conversation is almost never
served from OpenAI's prompt cache: measured with `tools/gate-bench`, one
request in ten had a cache hit and 91% of 262K input tokens were uncached,
and each tool step started a CLI and sent the whole transcript again.

In app-server mode the gate runs one `codex app-server` and speaks its
JSON-RPC instead. Each conversation is an ephemeral thread (in memory, no
session files) started with the caller's system prompt as its base
instructions and the caller's tools as **dynamic tools**, which Codex calls
by asking the gate (`item/tool/call`). That request is answered when llmsrv
sends the tool's result on its next HTTP request, so a tool loop stays in
one thread, as claude-gate holds its turns; no prompt-level JSON protocol is
needed. A request that continues a conversation (the messages its thread was
last given, the answer, then only user messages; compared by hash with the
model, system prompt and tools) is sent only its new text. Anything else
starts a new thread with the history replayed.

Measured over five turns of three tool calls: 94% of input read from the
cache, uncached input down 91% (240K to 22K tokens), wall time down a third.
Over twenty turns: 89% less in input-equivalent tokens (150K against 1.33M),
2.7 times as fast.
The model there makes tool calls one at a time more often, so there are more
requests, each small.

A turn is held to `CODEX_GATE_TIMEOUT`. A turn past it, one whose HTTP caller
hangs up, and a held tool turn the caller does not come back to within
`CODEX_GATE_HOLD_TIMEOUT` seconds (default `CODEX_GATE_THREAD_IDLE`, 900; looked at
at most every minute) are interrupted (`turn/interrupt`),
their outstanding tool calls refused and their threads closed. At most
`CODEX_GATE_THREAD_MAX` (16) conversations are kept. An app-server that exits
fails the turns in flight and is started again by the next request; kept
threads are lost with it.

The thread is given developer instructions saying the tools are the
caller's and act on the caller's machine. Without them, Codex's description
of its own read-only sandbox was taken for the caller's: asked to write a
file, the model answered "the filesystem is read-only" and never called the
caller's write tool.

Through the whole Veltro stack (`tools/gate-bench/stackrun.sh`: three turns,
resumed, read, list and write) one thread carried the conversation and the
same task cost 36K input-equivalent tokens and 22 s, against 139K and 37 s
in exec mode.

**When it is used.** `app-server` cannot be told to ignore the host's Codex
configuration (exec's `--ignore-user-config`, `--ignore-rules`), so it is
the default only when `CODEX_GATE_CODEX_HOME` names an isolated home, which
the gate checks at start; without one the gate runs exec mode.
`CODEX_GATE_APPSERVER=1` or `0` decides it either way (`1` without a home
logs a warning). Dynamic tools are an experimental API (`experimentalApi`):
pin the CLI version. Codex reports a model call's usage
after its tool calls are answered, so a request's usage arrives with the
next request's; totals are right.

## Reasoning effort

A request's `reasoning_effort` (`minimal`, `low`, `medium`, `high`, `xhigh`;
claude-gate's `max` is taken as `xhigh`) sets the turn's effort: `effort` on
`turn/start` in app-server mode, `-c model_reasoning_effort=` in exec mode.
llmsrv sends one only when the session's thinking budget is not 0
(`/mnt/llm/N/thinking`; veltrosrv's `think N`): its `reasoning` file names
the level, else one made from the budget; `reasoning` alone sends nothing.
With none in the request,
`CODEX_GATE_EFFORT`; empty (the default) leaves the CLI's configured effort.

## HTTP API

All endpoints bind `127.0.0.1` only.

| Endpoint | Method | Purpose |
|---|---|---|
| `/v1/chat/completions` | POST | OpenAI chat completions. Accepts `messages`, `tools` (OpenAI function format), `model`, `stream`, `reasoning_effort`. Returns `choices[0].message.content` / `.tool_calls` (`arguments` is a JSON string), `finish_reason` `stop`/`tool_calls`, and `usage` with `prompt_tokens_details.cached_tokens` and a `gate` breakdown (`input_tokens` uncached, `cache_read_input_tokens`, `output_tokens`, `reasoning_output_tokens`, `api_calls`). `stream:true` sends SSE keepalive comments while Codex reasons, then one result chunk ending in `data: [DONE]`. |
| `/v1/models` | GET | Advertised model ids — what llmsrv's `/mnt/llm/models` and the Settings picker show. Set with `CODEX_GATE_MODELS`; whatever a request names is passed straight to `codex -m`, so the list is a convenience, not a whitelist. |
| `/health` | GET | Liveness + gauges. |

Trusted CLI failures are never returned as assistant prose when the caller can
act on them safely. Account exhaustion is a structured HTTP 429
`usage_limit`; transient model saturation is a structured HTTP 503
`model_capacity`. Streaming requests receive the same error object as an SSE
`data:` record followed by `[DONE]`. Both carry `retryable: true`; callers may
retry only under their own bounded policy and must preserve the original
request. Text merely resembling either error in a successful model reply is
ordinary untrusted assistant output.

`/health` response:

```json
{"status": "ok", "backend": "codex-cli", "held_turns": 0, "conversations": 0, "busy": 0,
 "stateless": true, "session_stateless": true, "mode": "exec", "effort": "cli",
 "hardened": true, "codex_version": "codex-cli 0.149.0",
 "sandbox": "read-only", "exec_flags": ["--sandbox", "read-only", "..."],
 "disabled_features": ["plugins", "..."], "features_sha256": "…",
 "adapter_instructions_sha256": "…"}
```

- `status` — `"ok"` if the daemon is serving. Non-mock startup first runs
  `codex login status`, so missing or API-key authentication cannot masquerade
  as ChatGPT OAuth readiness. The explicit `CODEX_GATE_ALLOW_API_KEY=1`
  override bypasses this subscription check.
- `backend` — `"codex-cli"` normally; `"mock"` when started with
  `CODEX_GATE_MOCK=1` (deterministic test backend, no CLI, no billing).
- `held_turns` — 0 in exec mode (see above); in app-server mode the turns
  waiting for their tool results. `conversations` — threads kept.
  `busy` — turns running now; 0 once every client has its answer or has
  hung up.
- `mode` — `exec`, `app-server` or `mock`; `effort` — the effort used when a
  request names none (`cli`: the CLI's own).
- `turn_timeout_seconds` / `idle_timeout_seconds` — the total and no-output
  deadlines applied to each Codex process.
- `stateless` / `session_stateless` — the HTTP and CLI session contract only:
  true in exec mode, false in app-server mode.
  They make no claim that the isolated Codex home remains empty.
- `hardened`, `codex_version`, `exec_flags`, `disabled_features`,
  `features_sha256`, `adapter_instructions_sha256` — the pinned CLI surface
  available to operators and monitoring (see below).

## Lifecycle & startup

**InferNode does not start the gate.** emu never manages host daemons; the
gate must already be listening when llmsrv dials it. If it isn't, asks fail
with a connection error and the Veltro greeting reports "The Codex CLI
gateway is configured, but I can't reach it." Three ways to run it:

1. **Manual (any host)** — `tools/codex-gate/serve-codex-gate.sh` runs it in
   the foreground (first run bootstraps a private venv). Good for dev.
2. **Linux, systemd (recommended on servers)** — install the unit once, then
   `llmctl set codex` starts it on demand (and points ndb at it):
   ```sh
   mkdir -p ~/.config/systemd/user
   cp tools/codex-gate/codex-gate.service ~/.config/systemd/user/
   systemctl --user daemon-reload
   llmctl set codex
   systemctl --user enable codex-gate     # optional: autostart at login
   ```
3. **macOS, launchd (autostart at login)** — install the LaunchAgent:
   ```sh
   cp tools/codex-gate/com.nervsystems.codex-gate.plist ~/Library/LaunchAgents/
   # edit the checkout path inside the plist if yours differs, then:
   launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.nervsystems.codex-gate.plist
   ```
   Logs land in `/tmp/codex-gate.log`. Remove with
   `launchctl bootout gui/$(id -u)/com.nervsystems.codex-gate`.

Config (env, read at start):

| var | default | meaning |
|---|---|---|
| `CODEX_GATE_HOST` / `CODEX_GATE_PORT` | `127.0.0.1:11436` | listen address; a non-loopback host is refused at start (the gate has no authentication) |
| `CODEX_GATE_ALLOW_REMOTE` | *(unset)* | `1` = serve a non-loopback `CODEX_GATE_HOST` anyway, with a warning logged |
| `CODEX_GATE_BIN` | `codex` | the CLI binary |
| `CODEX_GATE_MODEL` | *(empty)* | model when the request names none; empty = let the CLI use its own configured default (no `-m` passed) |
| `CODEX_GATE_MODELS` | `default` | advertised on `/v1/models`; `default` omits `codex -m` so the CLI chooses its configured current model |
| `CODEX_GATE_TIMEOUT` | `900` | seconds one `codex exec` may run |
| `CODEX_GATE_IDLE_TIMEOUT` | `300` | seconds a `codex exec` may produce no stdout/stderr before its process group is killed; `0` disables this deadline |
| `CODEX_GATE_HEARTBEAT` | `30` | seconds between protocol-valid SSE comments while `codex exec` is still running; keep below the caller's no-progress timeout |
| `CODEX_GATE_AUTH_TIMEOUT` | `60` | seconds `codex login status` may take at start before the gate refuses to start |
| `CODEX_GATE_CONCURRENCY` | `4` | max simultaneous codex processes |
| `CODEX_GATE_QUOTA_RESET_GRACE` | `30` | grace added to a minute-precision reset time reported to callers |
| `CODEX_GATE_SANDBOX` | `read-only` | `--sandbox` value |
| `CODEX_GATE_WORKDIR` | `~/.cache/codex-gate/workdir` | `--cd` value |
| `CODEX_GATE_CODEX_HOME` | *(unset)* | `CODEX_HOME` for the child, to isolate `~/.codex` (you must copy `auth.json` in yourself) |
| `CODEX_GATE_EXEC_ARGS` | *(empty)* | extra args appended to every `codex exec` |
| `CODEX_GATE_PROMPT_ARGV` | *(unset)* | `1` = pass the prompt as argv instead of stdin |
| `CODEX_GATE_HARDEN` | `1` | pin the CLI feature surface (see below); `0` disables the pinning but never the adapter's own `--disable shell_tool` |
| `CODEX_GATE_DISABLE_FEATURES` | *(unset)* | comma list replacing the pinned disable set |
| `CODEX_GATE_HOME_ALLOW` | `auth.json,auth.json.lock,version.json,installation_id` | what the isolated Codex home may contain at startup, besides Codex's own state (below) |
| `CODEX_GATE_APPSERVER` | *(unset)* | `1` = serve through `codex app-server`, `0` = `codex exec`; unset = app-server when `CODEX_GATE_CODEX_HOME` is set, exec otherwise |
| `CODEX_GATE_THREAD_MAX` | `16` | app-server: conversations kept |
| `CODEX_GATE_THREAD_IDLE` | `900` | app-server: seconds an idle thread, or a held turn nobody returns to, is kept |
| `CODEX_GATE_HOLD_TIMEOUT` | `CODEX_GATE_THREAD_IDLE` | app-server: seconds a turn held for tool results nobody returns is kept |
| `CODEX_GATE_MAX_BODY` | `67108864` | largest request body, bytes |
| `CODEX_GATE_EFFORT` | *(empty)* | effort when a request names none; empty = the CLI's |
| `CODEX_GATE_DAYBREAK` | *(unset)* | `1` = `-c daybreak=true`, `0` = `-c daybreak=false` on every `codex exec` and `codex app-server` (see below); unset passes neither and the CLI's own setting applies; any other value refuses to start |
| `CODEX_GATE_MOCK`, `CODEX_GATE_DEBUG` | — | test backend, verbose logs |

## Pinned CLI surface

The Codex CLI is an agent harness with a life of its own. It can discover
plugins, skills, configuration, and host tools that are outside this adapter's
virtual-tool protocol. The gate therefore pins the surface rather than
inheriting installed defaults (INFR-413). Every
`codex exec` gets:

- `--ephemeral`, so no resumable Codex session spans requests; the CLI may
  still write caches, databases, installation metadata, and bundled skills;
- `--ignore-user-config`, so no `config.toml` is loaded;
- `--ignore-rules`, so no user or project execpolicy `.rules` file is loaded;
- `--disable` for plugins (and plugin sharing, remote plugins, the recommended
  catalog), apps and their MCP surface, skill search and the skill dependency
  installer, memories, shell snapshots, hooks, the CLI's own multi-agent mode,
  and the browser/computer/image surfaces a protocol adapter has no use for.

None of these are auto-dropped on a usage error, for the same reason
`--sandbox` is not: a build that does not understand one must fail loudly
instead of quietly running without it. At startup the gate asks
`codex features list` for the effective state under exactly those flags, which
both validates every pinned name against the installed build and produces the
hash reported on `/health`.

If `CODEX_GATE_CODEX_HOME` is set, the gate checks it **before** authenticating
through it and refuses to serve when it holds anything outside
the allowlist — a `config.toml`, an `AGENTS.md`, an `mcp.json`, a `plugins/`
or `skills/` directory — or when the directory itself is group- or
world-accessible. The check runs once at startup because the CLI fills the
directory itself as soon as the first request arrives.

## Daybreak

OpenAI's Daybreak treatment is a setting of the Codex CLI, not a model name.
The `gpt-daybreak-blue-latest` and `gpt-daybreak-red-latest` aliases are
withdrawn on 2026-12-18: name the Daybreak model by its own ID in
`CODEX_GATE_MODELS` (and so in the caller's request) and set
`CODEX_GATE_DAYBREAK=1`, which passes `-c daybreak=true` to every `codex exec`
and to `codex app-server`. The gate reads no `config.toml`
(`--ignore-user-config`, and an isolated home may not hold one), so this is
the only way the setting reaches the CLI. The account must have Daybreak
access. Because the CLI runs with `--strict-config`, a build that does not know
the key refuses to start rather than running without it.

`/health` reports `daybreak` (`true`, `false`, or `null` when the gate leaves
it to the CLI) beside the exact `exec_flags` and `appserver_flags`, so a run's
recorded health shows whether Daybreak was on.

What is checked when, so it does not surprise a campaign:

- The gate's own handling (both argvs, `/health`, refusing a bad value) is
  covered by `tests/host/codex_gate_test.sh` against mocks.
- The key itself is **not** checked at gate start. `codex features list` at
  start validates the pinned feature names only; `-c daybreak=...` first
  reaches the CLI when `codex app-server` starts, on the first request (in exec
  mode, on every request).
- Checked on 2026-12-15 against Codex CLI 0.177.4: `codex app-server` and
  `codex exec` take `-c daybreak=true` and `false` under `--strict-config`,
  and refuse an unknown key there. `codex_gate_test.sh` repeats this against
  whatever `codex` is on PATH (skipped if none). What it cannot check is that
  the account has Daybreak access: after setting it, and after every CLI
  upgrade, send one harmless turn through the gate and read its log before a
  campaign relies on it.
- A gate older than this setting reports no `daybreak` on `/health`. Callers
  that require a setting (infernode-escape-room's `grind.py --daybreak`) refuse
  such a gate rather than guess.

## Setup (pointing InferNode at it)

```sh
codex login                            # once — ChatGPT sign-in
tools/codex-gate/serve-codex-gate.sh   # or systemd/launchd per above
```

On Linux, Codex's read-only sandbox requires Bubblewrap and permission to
create unprivileged user namespaces. Install the distribution's `bubblewrap`
package and verify a native tool call before starting InferNode:

```sh
codex exec --sandbox read-only --skip-git-repo-check \
  'Use the shell tool to run pwd, then report its output.'
```

Do not continue if this reports `Failed RTM_NEWADDR`, a user-namespace error,
or a sandbox fallback. Ubuntu 24.04 may set
`kernel.apparmor_restrict_unprivileged_userns=1`; use an appropriate AppArmor
profile, or change that setting only inside a dedicated gateway VM. Do not
disable the Codex sandbox to make the check pass. See the current
[Codex sandbox prerequisites](https://developers.openai.com/codex/concepts/sandboxing#prerequisites).

On a fresh install the first-run wizard offers **Codex CLI** directly, so a
user on a subscription never has to reach for an API key. Otherwise set
it from **Settings → LLM → Backend → "Codex CLI"** (writes
`backend=codex` + `url=http://127.0.0.1:11436/v1` to `/lib/ndb/llm`), or
edit `~/.infernode/lib/ndb/llm` directly and restart llmsrv. Plain
`backend=openai` with the same URL also works (useful when older checkouts
share the ndb).

On Linux with the `/llm` synthfs mounted (llmctl9p), the Settings "Codex
CLI" Apply hands off to `llmctl set codex` automatically; `llmctl set
ollama|sglang|claude` switches away, and `llmctl status` / `llmctl health
codex` report on it.

## Billing — read this once

Headless CLI usage draws on the account the CLI is logged into. On a ChatGPT
plan that means the plan's Codex usage allowance. When it is exhausted the gate
returns a machine-readable HTTP 429 with `type=usage_limit`, `retryable=true`,
and safe reset timing when the CLI supplied it. The gate does not meter usage
or retain and retry requests. Callers that need durable retry own that policy
and their transcript state. All consumers of one gate share one allowance and
one auth identity.

**OPENAI_API_KEY can silently outrank ChatGPT auth in the CLI**, billing the
API instead of the plan. The serve script unsets it, and the gate refuses to
start if it leaks through (`CODEX_GATE_ALLOW_API_KEY=1` overrides
deliberately).

## ndb / config reference

| key | value | meaning |
|---|---|---|
| `backend=` | `codex` | Codex CLI gateway. Boot profiles launch `llmsrv -b openai` for it (`lib/lucifer/llmsrv.sh`, which `lib/lucifer/boot.sh` runs, `lib/sh/profile` and `lib/sh/serve-profile` match `openai cli codex`). |
| `url=` | `http://127.0.0.1:11436/v1` | Override port via `CODEX_GATE_PORT` (gate) + `CODEX_GATE_URL` (llmctl). |
| `model=` | e.g. a model supported by the installed CLI | Passed straight to `codex -m`; leave empty or use `default` to use the CLI's configured default. `llmctl set codex` clears stale model ids when switching backends. |

## Limitations / notes

- **Per-request transcript replay in exec mode.** llmsrv owns conversation
  history and sends it in full each call; exec mode replays it as text into
  a fresh `codex exec`, with no live session even within a tool loop, and
  little of it is served from the prompt cache. App-server mode keeps a
  thread per conversation (above).
- **`temperature`/`max_tokens` are accepted and ignored** — the CLI owns
  generation limits.
- **The CLI's native shell is disabled.** The gate enforces
  `--disable shell_tool`, a fixed `developer_instructions` adapter contract,
  `--sandbox read-only`, and `--cd` to a private empty directory. The first two
  make caller tools functional; the latter two remain defense in depth. Run
  the gate as a dedicated user with nothing else to read.
- **Global CLI instructions do not load.** `--ignore-user-config` and
  `--ignore-rules` keep `config.toml`, execpolicy `.rules` and the
  configuration-borne instruction sources out. `AGENTS.md` files are read from
  the working directory, which is a private empty one. Set
  `CODEX_GATE_CODEX_HOME` to a directory holding only `auth.json` as well, and
  the gate will hold it to that. What Codex writes there itself while serving
  is accepted, so the gate can be restarted on the home it ran on: its state
  databases (`name_N.sqlite` and their `-shm`/`-wal`), `models_cache.json`,
  its locks and markers, and `skills/` holding only the `.system` skills
  Codex installs, with its marker. Anything else (`config.toml`, `AGENTS.md`,
  rules, another skill) is refused. Before this, any restart on a used home
  was refused.
- **Flag compatibility.** `--json`, `--skip-git-repo-check`, `--cd`,
  `--output-last-message` and `--output-schema` are dropped automatically if
  the installed CLI rejects them (the call is retried without). `--sandbox`
  `--disable`, `--strict-config`, `--ephemeral`, `--ignore-user-config`,
  `--ignore-rules` and `developer_instructions` are deliberately *not*
  auto-dropped: a build that doesn't understand the adapter's security
  contract fails loudly. The gate also parses both
  `codex exec --json` event dialects (the current
  `item.completed` stream and the older `msg`-wrapped one).

## Tests

```sh
./tests/host/codex_gate_test.sh     # mock-mode: OpenAI surface, tool bridge,
                                    # pinned CLI surface, Codex-home preflight,
                                    # effort, app-server mode against
                                    # tests/host/codex/fake_appserver.py
./tests/host/llmctl_test.sh         # llmctl incl. set codex / backend=codex
./tests/host/gate_stack_test.sh     # GATE=codex: the mock gate under llmsrv,
                                    # tools9p and veltrosrv: tools, effort,
                                    # cancel, two sessions, down and back
./tests/host/gate_lucifer_test.sh   # LIVE=codex CODEX_HOME_COPY=<home>:
                                    # Lucifer chatting through the real gate,
                                    # a task agent included
```

`codex_gate_test.sh` also runs `tests/host/gate/edge.py` (malformed bodies,
hang-ups, races, limits, large content). A client that hangs up mid-turn
has its turn interrupted (or, in exec mode, its `codex exec` killed). The
campaign and its live results are in `tools/gate-bench/CAMPAIGN.md`.

`codex_gate_test.sh` bills nothing. When a `codex` CLI is on `PATH` it also
checks every pinned feature name against that build — `codex features list`
evaluates local configuration only — so a renamed flag cannot quietly turn a
disabled feature back on. Without a CLI that one check is skipped and the rest
still runs.

Live end-to-end (needs a logged-in CLI; uses your plan's allowance): start
the gate, then inside emu `llmsrv -b openai -u http://127.0.0.1:11436/v1`
and ask through `/mnt/llm`.
