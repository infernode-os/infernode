# Grinding Veltro driving Charon

How well an agent (Veltro, `veltrosrv`) uses the browser (Charon, through
the `charon` tool and charonfs) to do what people ask an agent on the web
to do: read a page, follow links, search, fill and send forms, get
through a multi-step flow. And what it costs in time against
`webfetch`. `tests/charon/grind/` is the other grind, Charon's rendering
against web-platform-tests.

Everything runs in one machine with no internet: `site.py` serves the
pages, and the model is reached through `claude-gate` (the Claude CLI).

## Pieces

| file | what |
|---|---|
| `site.py` | the scenario pages (`/s01`..`/s15`) and benchmark pages (`/bench/N`, N KB of text); every request logged as a JSON line |
| `scenarios.py` | the tasks, each with a check scored on what reached the server (or the answer, for a read) |
| `run.py` | one emulator per scenario: headless Charon, llmsrv, tools9p, veltrosrv, an approver that allows and logs each request the gate raises; writes `tmp/agentgrind/<tag>/` |
| `relay.py` | between llmsrv and the gate: each model call's start, end, usage and tool calls |
| `bench.sh`, `benchsum.py` | tool calls alone, no model: `charon navigate`+`read` against `webfetch`, by page size (`tests/charon_toolbench.b`) |
| `probe.sh` | what the `charon` tool returns for a list of calls, printed whole: what a model would see |

## Setting up (a new container)

```sh
./build-linux-amd64.sh headless            # emu, tools, dis
pip install --break-system-packages -r tools/claude-gate/requirements.txt
ip addr add 11.22.33.44/32 dev lo          # as root: see below
# the token (`claude setup-token` on a machine signed in) for the gate's user:
useradd -m gate
install -d -m 700 -o gate ~gate/.config/claude-gate
echo CLAUDE_CODE_OAUTH_TOKEN=... > ~gate/.config/claude-gate/env    # mode 600, owner gate
install -m 644 -o gate /root/.ccr/ca-bundle.crt ~gate/ca-bundle.crt    # where a proxy re-signs TLS
```

The CLI will not run the gate's `bypassPermissions` as root, so when
`run.py` is root it starts the gate as `GATE_USER` (default `gate`), with
that user's home and token file.

`webfetch` refuses loopback and private addresses (`publicnet(2)`), so for
the two to be compared on the same pages the site is reached at an
address publicnet counts as public, aliased on the loopback interface.
Nothing leaves the machine. `BENCH_ADDR` names another.

## Running

```sh
tests/charon/agent/bench.sh 7                       # latency, no model (~2 min)
tests/charon/agent/probe.sh on 'charon navigate {B}/s12' 'charon read forms'
tests/charon/agent/run.py -m sonnet                 # all scenarios, scripts off
tests/charon/agent/run.py -m sonnet --scripts on -o s06,s11,s15
tests/charon/agent/run.py -m sonnet -t webfetch -o s01,s02,s07,s08,s13
tests/charon/agent/run.py --mock -o m00             # the stack's plumbing, unbilled
tests/charon/agent/run.py -t read,write,list --grant /mnt/charon:rw   # refused: see FINDINGS 6
```

`run.py` prints a line per scenario (PASS/FAIL, wall time, time in the
model, time elsewhere, tool calls) and appends the whole record to
`tmp/agentgrind/<tag>/results.jsonl`; each scenario's directory keeps
the task, the conversation (`text`), the trajectory (`log`), the
approvals asked (`approve`) and the emulator's output. A live run bills
the Agent SDK credit of the account the CLI is signed in to.

`FINDINGS.md` has what the runs found.
