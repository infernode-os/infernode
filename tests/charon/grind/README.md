# Grinding Charon against web-platform-tests

The scripts the work on Charon's conformance is done with: rendering a
test, checking a change, running the gate, committing what the gate
passed, and knowing which failures Chromium passes. They wrap
`tools/ref/` (wptrun, wptgate, corpus), which `tools/ref/README.md`
describes; CI runs the same gates (`.github/workflows/wpt.yml`).

Each script sources `env.sh`, which finds the tree from where the script
is, puts the native tools on `PATH` and uses `tmp/grind` for scratch.

## Setting up (a new container)

```sh
./makemk.sh                      # then build the tools and emu, as CLAUDE.md says
export ROOT=$PWD PATH=$ROOT/Linux/amd64/bin:$PATH
for d in appl appl/mpeg appl/veltro tests; do (cd $d && mk install); done
tools/ref/wpt-fetch.sh tmp/wptsrc    # the reftests, at tools/ref/wpt-commit
```

The corpus needs its sites fetched once into `tmp/corpus-src`
(`python3 tools/ref/corpus.py fetch tmp/corpus-src`; see tools/ref/README.md).

## The loop

1. **Choose a test.** `python3 tests/charon/grind/browsers.py gaps` lists
   the tests Charon fails and Chrome or Edge passes; `gaps -a` every
   failure with what each browser did.
2. **Look at it.** `tests/charon/grind/one.sh css/.../test.html` prints
   PASS or FAIL and the box the pictures differ in, and writes
   `tmp/grind/one.png` (test | reference | difference, cropped). The full
   pictures are `tmp/one/png/0-0.png` (test) and `0-1.png` (reference).
   A small page of your own under `tmp/wptsrc/zz/` with a
   `<link rel="match">` is the quickest way to isolate a fault.
3. **Change the engine** (`appl/lib/web/*.b`) and rebuild:
   `(cd appl/lib/web && mk install)`. After editing a `.m`, rebuild all
   four directories (CLAUDE.md).
4. **Check nearby suites**: `tests/charon/grind/reg.sh css/css-lists
   css/css-text ...` lists every result that differs from the last full
   run. Losses under load are common: confirm each with `alone.sh`.
5. **Gate** a batch of fixes:
   ```sh
   tests/charon/grind/snap.sh           # copies the changed sources
   nohup tests/charon/grind/fullrun.sh > /dev/null 2>&1 &
   # ~25 minutes for WPT, then the corpus. Meanwhile: build nothing into
   # dis/, edit nothing the run reads, run no other emulator.
   tests/charon/grind/gate.sh           # when tmp/corpus.log ends CORPUSDONE
   ```
6. **A test that passed and now fails** is fixed, or explained in
   `tools/ref/baseline/open-regressions.txt`, or, only if it passes
   alone three times on the gated build (`alone.sh TEST`), added to
   `tools/ref/baseline/wpt-flaky.txt` with the line
   `# DATE: failed under the full run's load, passed alone 3x on the gated build`.
7. **Commit**: `git add` the gated sources (and wpt-flaky.txt), write the
   message to a file, `tests/charon/grind/commit.sh MSGFILE`. It moves
   both baselines to the run, keeps a flaky test's old baseline line,
   leaves the corpus's times alone, commits and pushes the current branch.

## Other suites

A suite the gate does not hold to yet is worked on first and added to
`tools/ref/wpt-suites` when most of what Chromium passes in it passes:
`more.sh css/css-DIR` runs it from a second checkout (`tmp/wptmore`) and
lists what fails; `sheet.sh OUT.png TESTS` puts several tests'
differences in one picture; `diffpx.py N` names the pixels.  Set
`W=$PWD/tmp/wptmore` for `one.sh`, `sheet.sh`, and unset it for the gate.

## Script-checked pages

`prelude.py` checks `lib/js` in seconds with node alone: run it after
every edit there, before any page. `serve.py &` starts the tests' server
and `page.sh PATH` shows one page's console and faults. `jscmp.py
NEW/results.txt` says what a run of `tools/ref/wptjs.py` over some folders
gained and lost against the last full run. Editing has a harness of its
own, `tests/charon/editing/`.

`prelude.py -o p.js` writes the joined prelude, which two more take with
no emulator: `node idl.js p.js tmp/wptsrc/interfaces dom html` holds each
interface to its IDL (members missing, argument counts, accessors' names,
what answers for an object not its own), and `node node.js p.js
tmp/wptsrc PATH...` runs testharness.js tests that ask nothing of a page
(geometry, URLs, streams, XPath).

## Rules learned the hard way

- Commit only what was gated: `gate.sh` fails if a snapshotted source
  changed after `snap.sh`.
- `tmp/wptrun.log` and `tmp/corpus.log` are removed when a run starts:
  an old `CORPUSDONE` is not this run's.
- `css/css-flexbox/scrollbars-auto.html` stays FAIL in the baseline;
  `collapsed-border-remove-cell` and `col-change-span-bg-invalidation-001`
  keep their PASS lines (commit.sh's flaky handling does this).
- `corpus-times.txt` is not committed from a session's machine.
- New data (fonts, hyphenation patterns, dictionaries) and anything that
  costs the user is their decision, not the grind's.
- A test and its reference that disagree with another test at the pinned
  commit (CSS 2's and css-lists' counter tests) cannot both pass: record
  it, do not chase it.

## What is still failing, and why

`docs/CHARON-WPT-GAPS.md` lists every test Charon fails, grouped by its
cause, each marked where Chrome or Edge passes it. `gaps.py` writes it
(commit.sh runs it) from the baseline, `browsers.txt.gz` and
`causes.txt`. When you learn why a test fails, put it in `causes.txt`
(a path or a prefix, a tab, then `bug:`, `feature:`, `decision:`,
`harness:`, `subpixel:` or `conflict:` and what you found); a test it does
not cover is listed as not looked into.

## browsers.txt.gz

Chrome's and Edge's results for every test in the baseline, from
wpt.fyi's latest stable runs (the header names each run and its WPT
revision). Remake it with `browsers.py fetch` then `browsers.py make`;
the raw summaries (14 MB each) stay in `tmp/grind`.

`node tests/charon/grind/chromium.js css/DIR/test.html ...` asks the
Chromium installed here whether it passes each test, pixel for pixel,
served from `tmp/wptmore` (or `$W`): a test wpt.fyi's Chromium passes and
this one does not is no gap to close.

Asking one page a question: `serve.py` keeps the suite's own server up and
`page.sh PATH` shows a page of it with its console; `concmp.sh FILE.html`
shows a page of yours here and in Chromium and prints where their consoles
differ; `mine.py MESSAGES [SUBSTR]` lists the failing checks Chromium
passes, and `jscmp.py NEW [OLD]` what two script runs differ in.
