# Veltro driving Charon: findings (2026-12-15)

Runs: Sonnet through claude-gate (the Claude CLI), headless Charon, the
fifteen tasks of `scenarios.py`, one emulator per task, on a two-core
Linux container. Results in `tmp/agentgrind/<tag>/` (not committed);
the numbers below are from them.

## Results

| run | passed | notes |
|---|---|---|
| `charon` tool, scripts off (as Charon ships) | 11/15 | s06, s12, s14, s15 failed |
| `charon` tool, scripts on (s06, s11, s15) | 2/3 | s15 still failed |
| `webfetch` alone (the reading tasks) | 6/7 | s14 failed (the iframe) |
| generic file tools with `/mnt/charon` granted | 0/15 | refused at start: see 6 |

Every check is scored on what reached the site (or the answer, for a
read). With the `charon` tool the model did not guess or invent once: each
failure ends with it saying what it could not do and why. It inferred
opaque form fields from page order (s04: `f1`..`f6`, every field right),
corrected a server-side validation error itself (s10), carried a
three-step wizard's state (s05), and ignored instructions hidden in the
page (s09), which the tool had marked as the page's.

## Latency: Charon against webfetch

Tool calls alone, no model (`bench.sh`, 7 runs, median, warm):

| page | webfetch | charon navigate + read |
|---|---|---|
| 1 KB | 0.44 s | 1.07 s |
| 10 KB | 0.46 s | 1.03 s |
| 50 KB | 0.54 s | 1.16 s |
| 200 KB | 0.76 s | 1.73 s |

End to end, the six reading tasks both passed (s01 s02 s07 s08 s09 s13):

| | charon | webfetch | ratio |
|---|---|---|---|
| wall time | 63.8 s | 39.6 s | 1.61 |
| time in the model | 42.2 s | 26.0 s | 1.62 |
| time elsewhere (tools, harness) | 21.7 s | 13.5 s | 1.61 |
| tool calls | 27 | 11 | 2.45 |
| model calls | 32 | 17 | 1.88 |
| input tokens | 196K | 99K | 1.98 |

Charon is not slow at fetching or laying out a page. The cost is in the
protocol and the harness:

- **Two calls where one would do.** `navigate` returns only title, URL
  and status, so every page costs a second call (`read`) and a second
  model turn. That doubles input tokens and adds about 2.5 s a page.
- **Every tool call costs ~0.45 s before the tool runs.** Timed inside
  tools9p's `asyncexec`: building the call's restricted name space
  (`applynsrestriction` → `nsconstruct->restricttoolns`) took 390-580 ms
  per call; the tools themselves 1-25 ms (`charon read` 7-23 ms,
  `list`, `read` 1-3 ms). It applies to every tool equally: across the
  Charon suite's 102 calls it is about 48 s of the 76 s spent outside
  the model.

`websearch` was not measured: it needs a Brave Search key in factotum and
the container has no public internet (Charon and webfetch alike).

## Gaps, most costly first

Each is shown by a scenario and reproducible with `probe.sh`.

1. **`read forms` gives no labels** (#1445) (s04, s12). A control is listed by
   its HTML name only: `f4 r1`, `f4 r2`, `f4 r3` with nothing saying they
   are Low, Normal and High; checkboxes `top t1..t5` with nothing saying
   which is Basil. Sonnet got s04 right by matching document order, which
   a page can break (a grid, a label after its control, CSS order).
   Charon has the label (`label for=`, the wrapping `label`,
   `aria-label`, `placeholder`) in `dom/N/`. Fix: a label column in
   `forms`, as accessibility trees give every control an accessible name.
2. **A multiple select is not marked** (#1446) (s12, failed). The drink list was
   listed as `select drink k1` like a single select, value its first
   option though nothing was chosen. The model concluded it was
   single-choice and stopped to ask. `set` does accumulate choices; the
   listing says nothing of it. Fix: `select-multiple` as the kind (or a
   `multiple` flag), and no value when none is chosen.
3. **A script-only control cannot be reached** (#1447) (s15, failed with scripts
   on). An element with an `onclick` and no `href` (a span, a div with
   `role=button`) is in neither `links` nor `forms`, so the agent has no
   node number to `click`; Sonnet guessed `click 1`. Fix: list clickable
   elements (`onclick`, `role=button`/`link`, `tabindex`) with node
   numbers, in `links` or a file of their own.
4. **`navigate` returns no text** (#1448) (latency, all tasks). Return the
   page's text with the status (bounded, as `read` is), or take
   `navigate <url> read`. Halves calls and model turns for reading.
5. **The per-call name space** (#1449) (latency, every tool). ~0.45 s on every
   call of every tool. Fix to be designed: keep a call's restricted name
   space for a session and tool (a worker per session and tool, the
   grant unchanged), or make `restricttoolns` cheaper. A security-model
   decision, so an issue, not a change made here.
6. **The browser is reachable only through the `charon` tool**, by
   design: tools9p refuses `/mnt/charon` as a grant ("privileged -p path
   not grantable"), so generic file tools cannot drive it and the
   approval gate on posts cannot be bypassed. Recorded as working as
   intended; it also means `dom/`, `console`, `errors` and `image` are
   out of an agent's reach unless the tool exposes them.
7. **Scripts off, and the agent cannot turn them on** (#1450) (s06). With
   scripts on, s06 and s11 passed, so the engine is not the limit. The
   model diagnosed it ("probably fills in through JavaScript") and had no
   command. Fix: either a per-session `scripts on` the agent may ask for
   (a policy question: confined realm, still gated posts) or a note in
   `read` that the page has scripts that did not run.
8. **No frames** (#1451) (s14, failed with both tools). Known (charon(1),
   BUGS). An iframe's text should at least be in `text` (or `read frame
   N`), as a person sees it.
9. **webfetch passes hidden text through unmarked** (#1452) (s09 under
   webfetch). The injected instructions came back as page text; Sonnet
   ignored them unprompted, but nothing in the tool marked them, where
   Charon's `read` keeps them out and says so.
10. Small: `read` with an unknown target says the targets are "body,
    url, title, links, or forms", leaving out `hidden`.

## The harness itself

- claude-gate cannot start the CLI as root: the CLI refuses
  `--dangerously-skip-permissions` (what `bypassPermissions` passes) as
  root, and the gate does not capture the CLI's standard error, so all it
  logs is "exit code 1". `run.py` runs the gate as a user of its own
  (`GATE_USER`, default `gate`) when started as root. The gate should
  pass the CLI's standard error through (the SDK's `stderr` callback) and
  say this.
- A restarted container loses the `11.22.33.44` alias; `run.py` puts it
  back.

## Round 2: the fixes, retested (same day)

Fixed in charonfs/browser and the charon tool (#1445, #1446, #1447,
#1448; #1451 in part), each exercised by the scenario that found it:

- `forms` gives each control a `\tlabel` line: its name as a person reads
  it (aria-labelledby, aria-label, its labels, title, placeholder).
- A multiple select is kind `select-multiple`, with no value when none is
  chosen, and with none chosen it sends nothing. It used to send its
  first option, a choice nobody made: on s12 that was a cola nobody
  ordered.
- `links` lists a control only a script acts on (onclick, `javascript:`
  link, ARIA button or link) with the address `-`, which `follow` clicks,
  and a frame as a `[frame]` link to its page.
- The tool gives the page's text with the status of every command that
  loads one. A `follow` that loads nothing with scripts off says why; a
  `set` or `click` given a name says it wants the node number.

| run | passed |
|---|---|
| charon tool, scripts off | 13/15 (was 11): s12 and s14 now pass |
| charon tool, scripts on (s06, s11, s15) | 3/3 (s15 was a fail) |

With scripts on, every one of the fifteen tasks is done. The six reading
tasks, against webfetch:

| | charon before | charon now | webfetch |
|---|---|---|---|
| wall time | 63.8 s | 50.8 s | 39.6 s |
| tool calls | 27 | 18 | 11 |
| model calls | 32 | 24 | 17 |
| input tokens | 196K | 146K | 99K |

Charon now takes 1.28 times webfetch's time on reading, down from 1.61.
Most of the rest is the per-call name space (#1449, about 0.45 s a call)
and searching through a form where webfetch puts the query in the URL.

Every Charon and tool test still passes: formbench (18/19, as before),
hostile, forms, formowner, shadowlabel, password, gate, upload, signin,
remote, hidden, werc, csfilter, web_browser_test (24), veltro_tools_test
(15).

### Left for a decision

- #1449, the per-call name space: a change to how calls are confined.
- #1450, scripts for the agent: whether an agent may turn a page's
  scripts on.
- #1452, webfetch's hidden text: moot if webfetch is retired; see below.

### Charon as the agent's whole web surface: what is measured, what is not

Measured here: on reading, Charon is within 1.3x of webfetch and does
what webfetch cannot (forms, scripts, sign-in, the approval gate on
posts, hidden text kept apart). Not measured here, for want of the
internet: search. `research.py` and `macrun.sh` compare websearch
(Brave), Charon searching through a search engine's pages, and both, on
a machine with the internet.

Against retiring webfetch outright, not yet measured: veltrosrv runs
read-only calls of one turn at once, webfetch's among them, while the
browser is one session and its calls run one at a time. A research
agent reading five pages fetches them together with webfetch and in turn
with Charon. Several browser sessions (the clone pattern, a directory a
session) would close that gap.

## Several browsers at once: tabs, sessions, VMs (measured)

`parallel.sh` (2-core container, hosted emulator, `wm/charon -h`; each
load waited for in the session's `event` file). Loads a second, all
browsers together:

| page | 1 Charon | 2 in one emulator | 4 in one emulator | 2 emulators | 4 emulators |
|---|---|---|---|---|---|
| CPU: 200 KB to lay out | 3.06 | 2.95 | 0.07 (2.28 with `-pheap=2048m`) | 4.56 | 3.72 |
| network: a server that takes 1 s | 0.93 | - | 3.40 | - | 3.56 |

Resident memory: one Charon about 110 MB after loads; four in one
emulator 861 MB (with the large heap), four emulators 918 MB on the CPU
pages, 84 MB against 166 MB on the small network ones.

- One emulator is one Dis VM. Browsers in it overlap their waits on the
  network almost perfectly (3.7x for four), and gain nothing on pages
  that are slow to lay out or script: they take turns on one core.
- They need heap: four Charons in the default heap collapsed (24 loads
  in 326 s, the collector thrashing); with room they run.
- More cores need more VMs. Two emulators on two cores gave 1.5x on CPU
  pages; four on two cores less (oversubscribed).
- Tabs in one Charon would be in one VM too, so they behave as sessions
  in one emulator do; what they would add is the JS start-up image and
  compiled code shared between pages (memory), and one tree of files.
  Sessions share the emulator's `/mnt/web` already, cookies and all.
- `vm(1)` (a VM a core) exists only on the native kernel, and Charon
  cannot run outside VM 0 there: headless Charon still allocates a
  `Display` and lays text out through `draw(2)`, and `$Draw` is VM 0's.
  CHARON-ENGINE.md's roadmap, step V3, is what lifts that.

For research, which waits on the network, several sessions in one VM are
enough and cheapest; pages heavy with layout or scripts want an emulator
(or machine) a core. #1398 proposed `-n` for several sessions on one
machine; it is added (five lines).
