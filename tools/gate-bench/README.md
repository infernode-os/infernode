# gate-bench — what the CLI gateways cost per conversation

`gatebench.py` replays a scripted agent conversation against an
OpenAI-compatible gateway the way llmsrv's OpenAI backend drives one: the
whole history every request, Veltro's system prompt (`lib/veltro/system.txt`),
fourteen tool definitions from `lib/veltro/tools/`, the model's tool calls
answered with deterministic file contents. Each turn asks for three files to
be read and summarised. One JSON line per request: latency, bytes sent, and
the gateway's usage, including the `gate` breakdown both gates now give
(uncached input, cache reads, cache writes, output, API calls).

`summarize.py` weighs a run as it is billed, in input-token equivalents:
uncached input 1, cache read 0.1, cache write 2 (the Claude CLI writes
hour-long entries), output 5.

```sh
tools/gate-bench/gatebench.py -u http://127.0.0.1:11435/v1 -m haiku -t 10 -s 3 > run.jsonl
tools/gate-bench/summarize.py -t base.jsonl sess.jsonl
```

## Results, 2026-12-08

The runs are in `runs/`. Claude through the Agent SDK 0.2.189 (bundled CLI),
model `haiku`; Codex CLI 0.174.0 on a ChatGPT login, its default model.

| run | gate | turns | requests | secs | uncached in | cache read | cache write | output | in-equiv |
|---|---|---|---|---|---|---|---|---|---|
| base10 | claude-gate as it was | 10 | 20 | 255 | 40 | 351K | 135K | 63K | 304K |
| sess10 | `CLAUDE_GATE_SESSIONS=1` | 10 | 20 | 218 | 40 | 964K | 76K | 59K | 249K |
| sesslow | sessions + `CLAUDE_GATE_EFFORT=low` | 4 | 8 | 28 | 16 | 142K | 13K | 4.9K | 40K |
| cxbase | codex-gate as it was (`codex exec`) | 5 | 10 | 103 | 240K | 23K | — | 3.7K | 242K |
| cxapp | `CODEX_GATE_APPSERVER=1` | 5 | 20 | 69 | 22K | 383K | — | 1.9K | 60K |

What they show:

- **claude-gate wrote the history to the cache every turn and never read it.**
  Replayed as one new text block per user turn, the cache write at each turn's
  start grew with the conversation (0.6K, 3.3K, 5.6K ... 21.6K tokens: the
  whole history, at twice the input price). With the CLI session kept, the
  history is read from the cache and the write is the last answer and the new
  message (5-8K, flat). Turn starts cost 35% less over ten turns; the saving
  grows with the conversation, quadratically against linearly. A CLI process
  not started saves about 0.6 s a turn.
- **The Claude CLI thinks by default, and that is most of the cost.** Answers of
  about a kilobyte of text took 2.5-12K output tokens. `thinking: disabled`
  changed nothing; `effort: low` cut a turn's final answer to 0.6-2K tokens
  and four turns from 89 s to 28 s. The gate ignored llmsrv's reasoning
  settings.
- **codex-gate's input was almost never cached** (one hit in ten requests;
  91% of 262K input tokens uncached), and every tool step started a CLI and
  sent 23-30K tokens. Over `codex app-server`, a thread per conversation with
  the tools as dynamic tools: 94% of input read from the cache, uncached input
  down 91%, wall time down a third. The model there read the three files with
  three calls in turn rather than one call of three, so twice the requests,
  each cheap. Codex reports a model call's usage once its tool calls are
  answered, so a request's usage arrives with the next one; the totals are
  right.
- System prompt and tool definitions were already cached across Claude CLI
  processes (about 12K tokens read a call).

## Twenty turns

The same conversation at twenty turns of three tool calls, both Claude runs
at effort `low` so that only the sessions differ (`runs/c20off.jsonl`,
`c20on`, `x20exec`, `x20app`); in-equiv counts output at 5:

| run | gate | requests | secs | uncached in | cache read | cache write | output | in-equiv |
|---|---|---|---|---|---|---|---|---|
| c20off | claude-gate, `CLAUDE_GATE_SESSIONS=0` | 40 | 278 | 80 | 923K | 516K | 55K | 1.40M |
| c20on | claude-gate, sessions kept | 40 | 82 | 80 | 1.47M | 64K | 9.5K | 322K |
| x20exec | codex-gate, `CODEX_GATE_APPSERVER=0` | 40 | 446 | 1.23M | 233K | — | 16K | 1.33M |
| x20app | codex-gate, app-server | 80 | 164 | 48K | 807K | — | 4.3K | 150K |

Claude: 77% less, 3.4 times as fast (at ten turns it was 18%; the cache
writes of a replayed history grow with its square). Codex: 89% less, 2.7
times as fast.

Two identical conversations run at once through one claude-gate
(`runs/twinA.jsonl`, `twinB`), the case where only the answers tell them
apart: two sessions started, every other request continued its own.

## Through the whole stack

`stackrun.sh PORT MODEL OUT` runs three turns of a real Veltro session
(`veltro`, resumed with `-r last`, its read, list and write tools, llmsrv
`-b openai`) against a gateway; `relay.py UPSTREAM PORT LOG` sits in front
of the gateway and logs each request's messages and the usage it reported.

```sh
tools/gate-bench/relay.py http://127.0.0.1:11435 21541 stack.jsonl &
tools/gate-bench/stackrun.sh 21541 haiku stack.log
```

`runs/stack-claude.jsonl` (sessions kept, effort `low`) and
`runs/stack-claude-nosess.jsonl` (`CLAUDE_GATE_SESSIONS=0`, the CLI's
effort): the same task, eight requests each, all three turns answered and
resumed correctly both ways. With sessions every request after the first read
the conversation from the cache and wrote only what was new: 880, 312 and 134
tokens at the starts of the three turns, against 1.3K, 1.9K and 2.2K without,
growing. Leaving out the first request (a cold cache write of the system
prompt, which the run without sessions then found warm) the run cost 14.5K
input-equivalent tokens with sessions and 24K without. A short conversation;
the gap grows with its length.

Codex, the same task (`runs/stack-codex-exec.jsonl`,
`runs/stack-codex-appserver.jsonl`): exec mode 8 requests, 37 s, 135K
uncached input and 14K read from the cache (139K input-equivalent);
app-server mode 9 requests, 22 s, 26K uncached and 84K from the cache (36K),
one thread across all three turns. The first app-server run found the model
refusing to write ("the filesystem is read-only", Codex's own sandbox taken
for the caller's); the thread now carries developer instructions saying
whose the tools are, and the write is made.

With llmsrv compacting after nearly every generation (`LLMSRV_ARGS="-c 300"`)
the three turns still came out right; each compacted history started a fresh
session. llmsrv's summarising calls also pass through the gate, each a kept
session that is never continued: bounded (8, least recently used closed
first), but each holds a CLI process until it idles out.

## Open

- `prompt_cache_key` from llmclient was considered and left out: the gates
  find a conversation from its messages and the answer given, and llmsrv
  talks to OpenAI-compatible servers some of which refuse fields they do
  not know.
- codex-gate's app-server mode is the default only with an isolated
  `CODEX_GATE_CODEX_HOME`: `app-server` has no `--ignore-user-config` or
  `--ignore-rules`. Dynamic tools are experimental (`experimentalApi`): pin
  the CLI version.
- Both kept-session modes lose their sessions when the gate restarts (the
  next request replays, as before) and keep at most 8 (Claude) or 16 (Codex)
  conversations, closing idle ones after 15 minutes.
