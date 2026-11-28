---
name: compose-first
description: Before writing any new program, service, tool, driver, daemon, module or kernel/emulator code in InferNode, adding a feature, option or mode to an existing one, or adding a dependency — sketch the name space the job needs (which machines, which mounts and binds, what exists and what is missing), compose what exists, and write only the missing primitive, where everything else can use it. Use whenever asked to build, add, make, implement, extend or port something, before any code is written.
---

# Compose first

Solve the problem by finding the right primitive operations and putting
them in the right place. Here most primitives already exist, as
commands, modules, file servers and other machines, and most of the
work is arranging them. Writing software is right when a primitive is
missing, and then the job is to add that primitive where everything
else can use it.

Do this before writing anything new, and before adding a feature, an
option or a mode to something that exists.

## 1. Sketch the name space first

Before deciding what to build, write the name space the user will have
when the job is done, as ns(1) prints one: `mount` and `bind` lines.
For each line say which machine it comes from and whether it exists
now. Then the two or three commands the user will type in it.

    mount -k key 'tcp!pi!5640' /mnt/video       # the Pi's camera     have
    mount -k key 'tcp!jetson!5641' /mnt/vision  # the Jetson's GPU    have
    bind -a /mnt/vision/1/layer /mnt/video/0/layer   # boxes over it  have
    ; mpeg/vidplay9p /mnt/video/0

Read the sketch back:

- Every line exists: the job is a composition. Run it and show it.
- A line needs something nobody serves: that is the missing piece,
  and the only thing to consider writing (step 2).
- One machine in the sketch: is that the requirement, or habit? See
  "Other machines", below.
- Something you were about to make a flag (a host, a key, a place to
  save, a way to page or select): if it can be a line of the sketch or
  a stage of a pipeline, it is not a flag.

### Other machines

The camera, the GPU, the disks and the display may each be elsewhere,
and a job built whole on the machine the request arrived at is the
network's monolith.

- Look: `ns`, registry(4), a description the user keeps of their
  machines.
- If that does not settle it, ask the user, early and beside the first
  sketch: what other machines are there, what does each have, and
  which may this job use? Carry on meanwhile with what does not depend
  on the answer.
- Propose, whether or not you know such a machine exists, where a part
  of the job plainly sits better elsewhere, with the sketch line that
  would change:
  - it needs hardware this machine lacks (GPU, camera, radio, screen);
  - it must go on while this machine sleeps or is closed (a watch, a
    schedule, a log);
  - the data is large and already somewhere: take the program to it
    (`cpu`) or mount it, do not copy it;
  - two machines want the same state: one copy, mounted;
  - a key should stay where it is kept: use that machine's factotum.
- Say what it costs: what the other machine is trusted with, the round
  trips over the link, and what happens when it is away.

These are proposals. Using a machine the user did not name is theirs
to approve, and when everything the job needs is here, a second
machine adds only a way to fail.

### Finding the pieces

Find pieces by the job, not by a name you would have to guess:
`docs/PIECES.md`, `tools/whatis | grep -i word`. The commands have Unix
names and are not the Unix commands: `docs/UNIX-HABITS.md`.

## 2. Sort each missing piece

1. Existing tools do it. Compose them. If it will be used again, keep
   it under a name, as a command like any other.
2. It is a variation on a job some program already has. It is an
   option of that program.
3. It is a new function. Write it, as general as it can be, doing the
   common thing by default, and cooperating with the rest.

Three questions decide between them:

- Can you name what the system lacks in a sentence, and say where you
  looked? ("Nothing in man/1, man/4 or module/ decodes CBOR.") If not,
  it is 1 or 2.
- Is it environmental or functional? What every program would want
  (reaching a machine, a key, encryption, selecting, sorting, saving,
  showing) belongs in the name space or the pipeline, once, for all of
  them. What only this job does belongs in the program.
- Does the requirement hold a guarantee a script cannot give: a
  deadline, all-or-nothing, surviving a restart, bytes from a
  stranger? Then it is 3, whatever a script could approximate.

It depends on the problem. A program per function is as wrong as one
program for everything: cut where a second use can be named.
`docs/COMPOSITION-CASES.md` has these decisions made, with what was
weighed: read the two or three nearest your job before deciding.

## 3. What a new piece looks like

Write its manual page first. If the NAME line needs "and", or the
EXAMPLES cannot show it beside programs it was not written for, the
cut is wrong.

- A command: one job; the files named, or standard input; the data
  alone on standard output; text the next program reads.
- The part a second program would want: a module, with its own test.
- State, control, several readers, or another machine: a file server
  (`ninep-server` skill), its tree sketched as step 1 sketched the
  whole.
- In Limbo. A host service, C in the VM, or the kernel only for a
  stated reason (docs/DESIGN-PRINCIPLES.md, "Where the code runs"). A
  third-party dependency is the user's decision.

Crossing a process costs ten to thirty microseconds however it is done
(docs/BENCHMARKS.md), so a pipe, a file and a server are chosen by
shape, not speed. What runs for every frame or sample stays in one
process, as calls or channels, behind the same files.

## 4. Answer in stages

Now: the composition that works today. Next: the small piece that
would make it better. Only if: what would justify more, as a number.

## 5. Show it

The sketch. What you ran, with its output, or the words "not run".
What it trusts: what is imported and from whom, what is exported and to
whom, anything run on the host. What it does not cover.

Decide what is cheap to undo and say what you assumed. Ask first only
for what costs: new software, a dependency, the kernel, a bind in boot,
an export, another machine put to use.
