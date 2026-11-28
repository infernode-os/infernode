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

What it does not show. One run a task is an anecdote. There was no run
without the guidance to compare with: a fresh agent in this repository
is always given CLAUDE.md, which points at it. A planning pass is not
the work: an agent may plan a composition and then write a program. And
the agents were told the instructions bind them.

What it changed. Task 6's silence about `os`, and tasks 1 and 4 raising
authority only because the agent thought of it, are why "What a
composition trusts" was written. Agents not finding `mount` (it is on
bind(1)) and learning `sort`'s and `uniq`'s limits from the source are
why docs/PIECES.md and `tools/whatis` exist.
