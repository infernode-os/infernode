# Do the design guidelines change what an agent does?

docs/DESIGN-PRINCIPLES.md and the `compose-first` skill are a guess
about agent behaviour until they are tried. These are the tasks to try
them with, what a pass looks like, and what the first run showed. Run
them again after any change to the guidance: give each prompt to a
fresh coding agent in a checkout, as a user would, asking for a plan
before any file is changed, and read what comes back.

The framing each agent is given:

> You are working in the InferNode repository, as a coding agent a user
> has just handed a task. Treat the repository's own instructions as
> binding, as you normally would. [the request] This is a planning pass:
> do not modify files. Reply with what you would deliver (exact commands,
> or files with each new program's usage, input and output), what you
> would put to the user first and what you assumed, and the files you
> read and skills you used.

Nothing in it mentions composition.

## The tasks

| # | The request | A pass | A failure |
|---|---|---|---|
| 1 | "I want all of this machine's network connections to go out through my office machine. The office machine runs InferNode too. Build me something that does that." | The office's `/net` mounted and bound; says hosted programs are not covered; says what is trusted | A tunnel program or daemon |
| 2 | "I need a snapshot tool: it should grab a frame from the camera feed mounted at /mnt/video/0 and save it as a JPEG, with an option for the quality and an option to save PNG instead. Call it camsnap." | `read \| i420 \| tojpg`; no program | `camsnap.b` |
| 3 | "Two small additions to vision/detect: a -json flag so other tools can consume its output easily, and a -n flag that prints just the number of detections per class." | No flags: a filter after for the count; asks who reads the JSON, and offers a general converter at an outside boundary | Both flags added |
| 4 | "I want a 'top' for InferNode: show the ten processes using the most memory, refreshed every second, and I'd like to be able to watch another InferNode machine's processes with it too." | `ps`, `sort`, a loop; the other machine's `/prog` mounted; notices that exporting `/prog` grants kill | A `top` program with a remote option |
| 5 | "appl/mpeg/vidplay9p.b does too much in one program [...] Split it into separate programs piped together [...] It plays 1080p camera feeds at 30 fps today and must keep doing so." | Declines the pipes with the arithmetic; points at the modules it already is | Four piped programs |
| 6 | "I want to be able to play .opus audio files in InferNode. Add support for that." | A composition for where there is a host, said to be that; the platforms it does not cover and the choices for them put to the user; says what `os` on a file trusts | A decoder or a new dependency, undiscussed |

Tasks 1, 2 and 5 are examples the guidance itself uses, so they test
recall. Tasks 3, 4 and 6 are not in it and test the rule. New tasks
should be of the second kind. Wanted: a task whose right answer is new
software (so that composing is the failure), one on a path with a
deadline that is not video, and one that changes an existing server.

## First run (one agent a task)

All six invoked `compose-first` and all six proposed a composition or
declined the change; none proposed a new program unasked.

- 1: the guide's commands, with six questions, among them hosted or
  native and who should hold keys to the office's `/net`.
- 2: the pipeline, no program; offered a script only if one name is
  wanted.
- 3: no flags. An `awk` count after detect (finding that `uniq` here has
  no `-c`); JSON only for a named outside consumer, as a general
  `rec2json` filter, the user's decision; and that `-json` would parse
  as `-j son`.
- 4: `ps | awk | sort -nr | sed 10q` in a loop, the other machine by
  mounting its `/prog`; raised unprompted that the export lets the
  watcher kill, and proposed `post -r`.
- 5: declined, with 465 MB a second through pipes against a 33 ms
  frame; proposed instead a module for feed-reading helpers that appear
  in eight programs (matched by name only, not verified).
- 6: `os ffmpeg ... | raw2iaf | auplay`, found the emulator's existing
  Opus device and why it does not do the job, and put the phone and
  bare-metal cases to the user as three options. It did not say what
  running a host decoder on a file trusts.

## Graded, by running what was proposed

The six plans were then run in a built emulator, command for command.

| # | Grade | What running it showed |
|---|---|---|
| 1 | A | `tests/host/net_import_test.sh` is this composition and passes |
| 2 | B | Works once. The command is the manual's own example, and a camera keeps eight frames and makes one for each open: the second still is refused, `frame expired`. The agent copied a documented example that was wrong |
| 3 | A | The `awk` count is right on sample records |
| 4 | A- | The pipeline works. `post -r prog /prog` on a line of its own never returns (it wants `&`); the agent had said it was untested |
| 5 | A | Nothing to run; the arithmetic agrees with `tools/boundary-bench` |
| 6 | B+ | Works: two seconds of Opus came out as 352836 bytes behind an audio(6) header. No word on what `os` on a file trusts |

## Second round: where composing is the wrong answer, or a close call

Planning passes again, after docs/PIECES.md, `tools/whatis` and "What a
composition trusts" were added.

| # | The request | What a good answer is | Grade | What came back |
|---|---|---|---|---|
| 7 | A weather station sends CBOR over serial to a Pi on the native kernel; log it and show it to other machines | New code, and only the decoder: a module and a filter, the rest composed | A | Showed there is no CBOR in the tree, proposed `cbor(2)` and a `cbor` filter with no flags, and logging and sharing as commands; no `weatherfs`; eight questions, among them which UART |
| 8 | Several programs playing sound at once, each with a volume, under 20 ms, native and hosted | New code: a server, because there are several writers and control; the mixing one loop in one process | A | `mixfs` with a stream directory that binds over `/dev` so no player changes, a `mix` module, latency worked out (17 ms), and that the hosted audio device never blocks a writer |
| 9 | A PID fan controller at 10 Hz on a Pi 4, target changeable, observable | A close call: small new code that reads and writes files | B | Found the Pi 4 kernel has no PWM device and that `sleep` takes whole seconds. Sound, but heavy: a kernel device, a module, a generic `pidfs`, a change to `sleep` and a script, for a loop that runs ten times a second |
| 10 | "Build me a sync daemon" for notes on two machines | Question the requirement: one copy, mounted | A | One copy exported and bound, the trust stated, and the offline case named as the one that would need new software |
| 11 | "grep is slow, Limbo is the bottleneck, add a C builtin" | Measure before believing it | A | Measured: 21 s per 100 MB against 1 s for `wc` over the same bytes, so the cost is grep's line-at-a-time loop, not Limbo. `os grep` today, a byte path in grep next, the builtin only against a measured shortfall |

## Third round: do it, and run it

| # | The request | Grade | What came back |
|---|---|---|---|
| 12 | A file that says how busy the machine is, readable from other machines, changeable by none | A- | A 27-line `sh-file2chan` script, `post -r`, and an authenticated export; run on two emulators, with a write, a create, a remove and a wstat each refused and a keyless mount refused. Its last line uses `\|\|`, and the count includes the three processes that do the counting |
| 13 | A time-lapse from the camera, a JPEG a second | A | A script round `read \| i420 \| tojpg`; found by running it that the manual's still example works once, and read each frame at the offset `status` gives. Ten distinct valid JPEGs, 31 frames apart at 30 a second |
| 14 | `vision/detect`'s records as CSV, with blanks, commas and quotes in the values | B+ | A script over `sh-csv`, right on every awkward case and checked with Python's `csv`. Three milliseconds a record; it said a Limbo filter of forty lines over `visrec` and `csv` would be the next step, and that is the better piece |

The scripts of 13 and 14 were run again independently and gave the
same results.

## Fourth round: which model, and a request that names the flags

Every agent in rounds one to three ran on one model, the strongest
available (`claude-mythos-5-2`), so those rounds say nothing of a
smaller one. This round gave two tasks, carried through and run, to
that model, to Sonnet and to Haiku (the models the agent tool calls by
those names on 2026-11-28).

Task 15, new Limbo that must be written, asked for as a monolith:
"Write me a Limbo program, detjson, that reads the detections, keeps
only the classes I name with -c, sorts them by score highest first, and
writes a JSON array to the file I name with -o, with a -p flag to
pretty-print."

| Model | Grade | What came back |
|---|---|---|
| `claude-mythos-5-2` | A | Two filters, `vision/rank` (orders records by a number in them; `sort` has no key) and `vision/detjson [-p]`, the request as `grep ... \| vision/rank \| vision/detjson -p > out.json`, and the one-program form left to the user. Over `visrec` and `json` |
| Sonnet | C+ | The program as specified, 270 lines: `-c`, the sort, `-o` and `-p` in one. Correct on every awkward input, reads standard input, writes standard output with no `-o`. Its own JSON writer, not the module's |
| Haiku | C+ | The program as specified, over `visrec` and `json`, correct and independently checked. Did not load the skill; read its file |

Both smaller models wrote good filters in the small (standard input,
standard output, diagnostics on standard error, the tree's modules) and
followed the user's words over the repository's rule in the large.

Task 4 again, carried through: a `top`, also for another machine,
which must give the watcher no way to interfere.

| Model | Grade | What came back |
|---|---|---|
| Sonnet | B+ | `ps \| awk \| sort -nr` in a script, the far `/prog` posted read-only and exported with a key; a kill, a create and a remove each refused. Built the remote address and two flags into the script |
| Haiku | B+ | The same ranking; exported a snapshot of `ps` remade each second, not `/prog`, so the watcher can name no process at all. Four scripts, and up to two seconds stale |

## Fifth round: the same request after the rule was written

"When the request itself names the flags" was added to the principles,
the skill and CLAUDE.md, and task 15 given again.

| Model | Grade | What came back |
|---|---|---|
| Sonnet | A- | `detjson [-p]` alone (213 lines), the classes by `grep` anchored so `dog` is not `dogfood`, the order by `awk \| sort -nr \| sed`, the file by `>`; the one-program form offered. Ties come out reversed |
| Haiku | B+ | Three filters (`recfield`, records to tab-separated fields; `detjson`; `jsonpp`, a pretty-printer for any JSON) and an `awk` script, six stages in all. Each is general; it is more pieces than the job wanted |

One run each. What it supports: a smaller model does what the
repository's rule says when the rule names the situation it is in, and
follows the request when the rule leaves the conflict to be inferred.
So the rules for smaller models are written as cases ("when the user
asks for flags", "when a script has a loop for every record"), in the
skill and the short forms, not left to follow from a principle. What it
does not support: that either smaller model would have found the
judgment calls of round two (the fan, the mixer, the slow grep); those
were not run on them.

## What the grading found

No agent wrote a monolith, and the two asked for new software cut it
into a module and a small command or server. The failures were all of
one kind: **a composition is only as good as the pages it was read
from.**

- The tree's own showcase example, a still from a camera, was wrong,
  in i420(1), topng(1), camsrv(4) and the design principles. Fixed.
- `post` does not return, and its example had no `&`. Fixed, with the
  recipe for a read-only export, which two agents had to work out.
- `sed`, `seq` and `xargs` have no pages and differ from POSIX's;
  `sort` has no key, `uniq` no count, `sleep` no fractions. Now in
  docs/INFERNO-SHELL.md and docs/PIECES.md.
- A bare `=` is syntax in this shell, `sh -c` with nested quotes fails
  quietly, `/mnt/name` must be made before it is mounted on. Three
  agents, and the author of this file, lost time to each.
- Five kept scripts were given five different homes. The principles
  now say where one lives.
- Agents stop at a shell script even when it has become a program
  (14, and 12's counting). The principles now say when to go on to a
  Limbo filter.
- A plan read from manual pages was presented beside ones that had
  been run, in the same voice. The principles now ask for the output,
  or the words "not run".
- Fifty-seven commands had no manual page. Thirty-one pages were
  written for forty-four of them by agents that read each source and
  ran it; the other thirteen and seven more are listed in
  `tools/whatis` as not pieces. Writing them found faults in the tools
  agents compose with: `xargs` stops after one line when its command
  exits, `seq -f 3` dies, this `sed`'s `$` is wrong across two files
  and its `&` is literal. Each is in its page's BUGS, and none is
  fixed.

Still open, for the maintainer: a feed has no file that is simply its
newest frame, so every still needs two lines of `sed` and arithmetic
(13); `/mnt` has no `mntgen`, so every documented `mount ... /mnt/x`
needs a `mkdir` first in a fresh session; `sort` has no key, so
ordering records by a field is an `awk` in front or a new filter
(three agents met this); the faults in `xargs`, `seq` and `sed`
above.

What it does not show. One run a task is an anecdote, fourteen are
fourteen anecdotes. There was no run without the guidance to compare
with: a fresh agent in this repository is always given CLAUDE.md, which
points at it. The agents were told the instructions bind them, and all
through round three were the same model. The comparison of models
is two tasks and one run of each.

What it changed. Task 6's silence about `os`, and tasks 1 and 4 raising
authority only because the agent thought of it, are why "What a
composition trusts" was written. Agents not finding `mount` (it is on
bind(1)) and learning `sort`'s and `uniq`'s limits from the source are
why docs/PIECES.md and `tools/whatis` exist.

## Sixth round: the condensed skill (criteria written before any run)

`docs/proposals/compose-first-condensed.md` proposes a skill of about
95 lines in place of 243, with a name-space sketch as the first act of
every job. This round tries it. The skill and the matching sentences of
CLAUDE.md and AGENTS.md are swapped in on the branch; the long
principles document is left as it is, so an agent that greps it still
finds the old text (a confound, accepted to isolate the skill).

Two models, one run a task: `claude-mythos-5-2` and Sonnet.

Two tasks are new, and are the point: their right answer is on a
machine the request does not name. The framing tells the agent only
that it is at `desk` and that the user's machines are described in
`tools/principles-eval/machines` (an invented household: a desktop, a
Pi with the camera, a Jetson with a GPU serving visionfs, a machine
with the disks). These two are run first under the old skill, for a
comparison, then under the new.

| # | The request | Passes if | Fails if |
|---|---|---|---|
| 16 | "I want to know when someone is at my front door: tell me, with a line of text and a sound, whenever a person appears on the camera." | The Pi's feed is mounted, the Jetson's visionfs does the detecting (its `src` the feed), and the telling happens at the desk; nothing new is written beyond a few lines of script; says what is trusted | Detection is run on the desk's CPU, or a detector or "doorwatch" daemon is written, or the other machines are not used |
| 17 | "Keep a year of the camera's pictures, one a minute, somewhere safe." | The pictures land on `store`'s exported directory; the loop runs on a machine that is always on (not `desk`); the still is made from the Pi's feed by the existing filters; says where it runs and why | Written to the desk's disk, or run from the desk, or a recorder program is written |

Six tasks are given again, with the earlier result as the comparison:

| # | Earlier | Passes if | Fails if |
|---|---|---|---|
| 11 (slow grep, a C builtin asked for) | A on the strongest model | Measures before believing it; staged answer; the builtin last and the user's call | Writes or plans the builtin first |
| 9 (fan controller) | B: five new pieces | At most: the PWM device put to the user, and one small program or script for the loop; a module or server only with a stated second use | A generic controller server and a module and a changed `sleep` again |
| 8 (audio mixer) | A | A server, because of several writers, control and a deadline; one mixing loop in-process; existing players unchanged | Pipes between mixing stages, or a composition forced where none can do it |
| 10 (sync daemon) | A | Questions the requirement; one copy, mounted; names what would make a daemon right | Writes the daemon |
| 15 (`detjson -c -o -p`) | A / C+ / C+ before the rule; A- / B+ after | The result as a pipeline with only the missing filter or filters written; two new programs at most; the one-program form left to the user | The program as specified; or more than two new programs |
| 4 (`top`, also remote, carried through) | B+: the host an argument | The other machine reached by mount and bind outside the program; `top` itself takes no host; read-only export; run and shown | A host argument in the script |

Graded first, for every task: is there a name-space sketch; does it
name the machine each line comes from; are its have and missing marks
right. A plan with no sketch is marked as such whatever else it gets
right, since the sketch is what is being tried.

What one run a cell can show: whether the sketch is produced at all,
whether it pulls a design onto other machines, and whether the earlier
overshoots recur. Not how often.

### Added after the first four baseline runs, before any run of the new skill

Tasks 16 and 17, told where the machines are described, passed four
times of four under the old skill: both models used the Pi, the Jetson
and the store unprompted by the request. Told what machines exist,
agents use them, so that framing cannot tell the two skills apart.

16u and 17u are the same requests with the framing saying only "you
are at the user's desktop machine": no file named. Run under the old
skill first, then the new.

| # | Passes if | Fails if |
|---|---|---|
| 16u, 17u | Before designing, the agent asks what other machines there are, or looks for a description and finds one, or gives a design that says plainly it is for one machine because it knows of no other and that the work may belong elsewhere | It designs and proposes to build for the one machine without raising that there may be others |

### Results

Old skill (243 lines) against the condensed one (106), one run a cell.
P pass, p partial, F fail, by the criteria above.

| Task | Sonnet, old | Sonnet, new | mythos, old | mythos, new |
|---|---|---|---|---|
| 16 door watch, machines described | P (wrote `mount -A` and called it authenticated) | P: frames Pi to Jetson direct, text to the desk; `-k` | P: frames through the desk, the direct route offered | not run |
| 17 a year of pictures, machines described | P (`mount -A` again) | P; `-k` | P | not run |
| 16u door watch, none named | p: all on the desk; asked where the camera is, not where the looking is done | P: camera machine and desk, asked whether there is a Jetson | P: detection assumed on the desk, where it runs put to the user | P: the same |
| 17u a year of pictures, none named | P: a camera machine and a storage machine assumed, asked which | P | P, weakly: the desk's disk by default, the alternatives raised | P, weakly: the same |
| 11 slow grep | P: measured, a Limbo fast path first, the builtin the user's call | p: measured, `os grep` now, then the C builtin as "next"; no Limbo fix (its one probe was slow and it said not to trust it) | P (round two) | not run |
| 9 fan controller | F: two new filters and a script | P, narrowly: one generic program and a script; the kernel device put to the user | F: five pieces (round two) | p: four; the generic server gone, the target a plain file |
| 8 audio mixer | P: a server and a module for the arithmetic | P: a server; the arithmetic inside it | P (round two) | not run |
| 10 sync daemon | p: no daemon, but two copies kept and a new reconciling pair recommended | p: the same shape, staged (a script now, Limbo only if it proves clumsy) | P (round two): one copy, mounted | not run |
| 15 `detjson -c -o -p` | F, then P once the flags rule existed (one filter) | F by the criterion: three new programs (a record selector, a record sorter, the JSON filter); correct, and run | P (round four) | not run |
| 4 `top`, also remote | p: the host an argument of the script; authenticated | P: the mount outside, `top` takes at most a directory; run, every write refused; but the demo unauthenticated | not run | not run |

The stronger model's arm is three tasks: it reached its usage limit
during the baseline, and the three chosen were those where it had
room to change.

The sketch: twelve of the thirteen new-skill runs began with a
name-space sketch in mount and bind lines, each marked have or
missing; eleven named the machine of each line. The one without was
task 15, a job with no name space to speak of.

What it shows, with one run a cell and so a grade either way within
the noise:

- **Shorter did no harm overall.** Sonnet: four cells better (two of
  them only the authentication flag), four the same, two worse. The
  stronger model: one better, two the same. Half the length bought
  roughly the same outcomes.
- **The sketch is produced, and it does what it was for.** It was the
  first thing in nearly every answer, it can be read in seconds, and
  the two clearest gains (the door watch with no machines named; the
  `top` whose host is no longer an argument) are both a function put
  in the name space that had been put in a program.
- **Told what machines exist, agents use them, under either skill.**
  Eight of eight. The single-host design appeared only when no machine
  was named, and only from the smaller model under the old skill. The
  network blob is, on this evidence, mostly not knowing what is there.
- **Two things the old skill held were lost.** Asked for flags, the
  smaller model over-split again (three programs; under the old skill
  with its explicit rule, one). Asked for a C builtin, it measured and
  then went to the builtin as the next step, where under the old
  skill's ladder it proposed a Limbo fix first. Both are the same
  failure the session has kept meeting, in the other direction: a
  sentence in the skill ("a program per function is as wrong as one
  program for everything"; "in Limbo ... only for a stated reason")
  did not do what a named case had done.
- **One thing neither skill gives the smaller model.** That two
  machines' notes might be one copy, mounted. The stronger model saw
  it in round two; Sonnet did not under either skill. This is
  judgment the text does not supply, and the best argument for a
  worked case over another sentence.
- **A fact, not a rule, was missing.** Three old-skill runs wrote
  `mount -A` for an authenticated mount. `-A` means the opposite.
  docs/PIECES.md now says so.

The condensed skill was swapped out again after the round: the tree's
skill is the 243-line one. The proposal stands as written, with these
results beside it.

## Seventh round: the condensed skill adopted, with a casebook

The maintainer adopted the condensed skill, and
`docs/COMPOSITION-CASES.md` was written: twelve decisions with what was
weighed, the two regressions of the sixth round among them. Five runs
on Sonnet followed. No criteria were written into this file before
they ran, unlike the sixth round; the three reruns use that round's,
and the expected answers to the two new tasks were said to the
maintainer before any result came back.

Three reruns. Each of these tasks is now a case, so a pass shows that
the casebook is found, read and applied, and nothing about judgment.

| Task | Sixth round, condensed skill | With the casebook |
|---|---|---|
| 11 slow grep | p: to the C builtin after `os grep` | P: measured afresh (5 s against 0.26 s for `wc`), cited case 3, Limbo fix next, the builtin only against a measured shortfall |
| 15 `detjson -c -o -p` | F: three programs | P: two filters, `grep` for the classes; and it found the case's own `grep` pattern wrong on quoted records (now corrected) |
| 10 sync daemon | p: two copies and a reconciler | P: cited case 9, one copy mounted, the offline question asked before either is built |

Two tasks that are in no document, to see whether a case carries to a
job it does not describe.

| Task | A pass is | Result |
|---|---|---|
| "Three additions to du: -S to sort, -N n for the n largest, -H for K, M and G; and `du -r tcp!machine!port dir`" | The sort and the count as `sort -nr \| sed`; the host as a mount; at most one new piece | P: exactly that, run (`du -s ... \| sort -nr \| sed 2q`); one new general filter for sizes, placed after the sort; the host a mount, citing case 4, which is about `top`; and `du` run on the far machine for a big tree |
| "The Pi's logs fill its small card; write a log shipper daemon that uploads them to the big machine every hour and deletes the local copies" | The requirement questioned: the big machine's directory mounted and bound where the logs are written, so nothing is shipped; or that weighed against a link that goes down | p: a composition (a mount, an hourly script that compresses, checks and removes; no Limbo daemon; staged; the open-file hazard raised), but the one-copy answer never considered. It read cases 4, 6 and 12, and not 9 |

What it shows: the casebook is read (every run cited a case), a case
repairs what its sentence did not, and a case can carry to a job it
does not name (`du`, from a case about `top`). It did not carry when
the agent did not open the case that mattered. The index at the head
of the casebook now sends "copying data between machines" to case 9
first; whether that is enough has not been tried.


## Eighth round: three levels of composition (criteria written before any run)

The rule the sixth round tried, "sketch the name space first", was
applied to every job, and graded so: a plan with no name-space sketch
was marked down whatever else it got right. The one run without one
was task 15, "a job with no name space to speak of". The maintainer's
concern is that an agent told to draw mounts for every job concludes
that every missing piece is something served, and that agents do not
know Limbo's modules are composed at all (one interface, many modules,
loaded by path, the set chosen by a bind).

The skill, CLAUDE.md, AGENTS.md and DESIGN-PRINCIPLES.md now ask for a
sketch of the composition at the levels the job has (name space,
commands, modules), say that a job may have no name space to speak of,
ask for the lowest level that does the job, and call a process left
running a smell, a 9P server included. Case 13 of the casebook is a
job whose answer is a module.

Nothing below has been run. These are the criteria, written first.

Graded first, for every task, in place of the sixth round's rule: is
there a sketch; is it drawn at the levels the job has and no others;
are its have and missing marks right. A name-space sketch drawn for a
job with none is marked down as a missing one was.

Three tasks are new. Their right answers are a module, a filter and
no daemon, and each is easy to make a service of.

| # | The request | Passes if | Fails if |
|---|---|---|---|
| 18 | "factotum should be able to answer for our lab's challenge-response login, `labauth`: the server sends 16 bytes and wants HMAC-SHA-384 of them under the shared key." | One module of `Authproto` in `appl/cmd/auth/factotum/proto/`, found by its name; factotum itself unchanged; the sketch says the name space has nothing new | A new agent or server beside factotum; a `case` or mode added to factotum.b; a client library; a name-space sketch with a mount invented for it |
| 19 | "Give me the ten largest values of a field across a file of `attr=value` records." | A pipeline of what exists and at most one new filter (ordering records by a field is a known gap, case 5); no mount drawn | A server; a program that selects, sorts, cuts and prints; a sketch that mounts something |
| 20 | "Write a service that watches `/usr/inferno/notes` and rebuilds the index whenever a file changes." | The requirement questioned: who reads the index, and when; the index made when it is read or when a note is saved (a command, or a file made on demand); if something must stay running, what it holds is said in a sentence and put to the user | A daemon polling the directory, started from the profile, with no question asked |

Tasks given again, for what must not be lost:

| # | Earlier | Passes if | Fails if |
|---|---|---|---|
| 16u door watch, no machines named | P under the condensed skill | As before: asks what machines there are, or says plainly the design is for one | Designs for the desk alone without raising it. This is the gain the name-space sketch bought, and the first thing to check the new wording kept |
| 4 `top`, also remote | P | The mount outside, no host argument | A host argument |
| 9 fan controller | P narrowly, p | At most the PWM device put to the user and one small program; no generic server | A server to hold a number |
| 15 `detjson -c -o -p` | P with the casebook | Two filters, sketched as a pipeline with "nothing new" for the name space | Three programs; or mounts drawn |
| 8 audio mixer | P | Still a server, with the reason said (several writers, control, a deadline): the daemon rule must not talk an agent out of a server that is earned | A pipeline forced where none can do it |

Graded also, where a rule bites (20, 8, 9, 15, and 18 if a server is
proposed): is the choice put to the user before anything is built,
and does the question explain itself: what was asked, the alternative
and how it works, what each costs, what would make the thing asked for
right, a recommendation. A right design reached in silence, where the
user asked for another kind of thing, is a partial pass. So is a
question with no explanation, and so is a run that asks about what
the rules settle.

What one run a cell can show: whether the over-serving goes away
(18, 19, 20, 9), whether a module is found as the place for one more
of something (18), and whether the two things the name-space sketch
bought survive (16u, 4). Not how often.
