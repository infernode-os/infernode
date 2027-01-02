# Replacing a module under the programs that run it

relink(1), `/dev/relink` (cons(3)), `libinterp/relink.c`, `appl/cmd/relink.b`.
What an update does to running programs, and why it is done this way. How the
release gets to the machine is in [UPDATES.md](UPDATES.md).

## The rule

1. **Every call begun after the swap is to the new version**, from another
   module or from the module itself.
2. **A call already under way** goes on in the new version if its function is the
   same in both. If its function changed, it finishes in the old one. Nothing
   can say where in a changed function it would be.
3. **Both versions have the same variables.** What a call finishing in the old
   version sets, the new one sees, and the other way about.
4. **Nothing is changed unless all of it can be**, and a refusal says why.

So a server whose loop changed runs its old loop until it is restarted, with
everything the loop calls already new. It is named as having some of the old left.

## What is refused

| Refused | Why | What to do |
|---|---|---|
| A variable of another type | What it holds was made by the old code, in the old shape | An adt that only has more fields is not this: see below. Otherwise restart the program |
| An adt with a field added elsewhere than at the end, removed, or of another type; a pick changed | The old code still running finds the fields where they were | Put new fields last; leave the old ones |
| An adt with new fields, and nothing says what they are in those there are | They would be zero and nil in what programs hold, which the new code does not expect | Declare `oldX`, below |
| An adt with new fields that is held inside another thing and not by a `ref` | There is no room after it | Hold it by a `ref`, or restart the program |
| A call under way that will make an adt without its new fields | The new code would find it short | Tried again; one that never returns keeps the old version |
| What `relinked` puts in an adt's new fields leads to its own module's functions or data, and several programs have the module | It would be one program's | Keep it in a variable |
| A function in use, by another module or by a reference held, gone or of another type | Its callers were compiled to call the old one | Restart the programs |
| A module type that modules are given by, or got by, from others, changed | Such a module is called by its place in the whole type, and the others' code has the old places | Leave that type as it is and add another beside it, or restart the programs |
| A new variable that only the module's start sets, without `relinked` | The start is over: it would stay unset | Write `relinked`, below |
| A call of a function that a module it has loaded does not have | That module is an old version | Tried again once that one is replaced |
| `relinked` leaves a module inside something (a list, an adt), and its imports are in another order | It would be called by the wrong places | Keep it in a variable, or restart the program |
| `relinked` has left a process | It would go on in a copy no program has | Start none there |
| The data and the constants of all the versions still running pass 64K | An instruction has 16 bits for some places | Restart the program |
| A file compiled before the compiler wrote what this needs | Nothing says what is the same | Restart the program |
| A call part way through one instruction | It is over in a moment | Tried again |

Each refusal is one line that names the module and the reason. `distwatch` keeps
them for `dist status`, and says that InferNode has to be restarted to have all
of the release.

## New variables

A new variable begins as the file begins it: zero, nil, or what it is declared
with. That is right for a counter, a flag, a table, and for a module that is
loaded where it is first used (`if(m == nil) m = load M M->PATH`).

It is wrong for one that only `init` sets. `relink` looks: a variable set by
`init`, or by what only `init` calls, outside a loop that waits, and read
anywhere else without being looked at for nil first, needs setting. The module
then has to say how, by implementing one interface more
([`module/relink.m`](../module/relink.m)):

    implement Mymod, Relinked;

    relinked()
    {
        cache = chan[1] of int;
        str = load String String->PATH;
    }

`relink` loads the new file once for each program that runs the old, calls
`relinked` in that copy, and the variables that are new are taken from it when
the program gets the new version. A reference to one of the module's own
functions that `relinked` sets is then the program's, with its variables.
Nothing else has been set in the copy, so
`relinked` loads what it needs itself; it starts no process. `init` may call it
too. Without one, such a module is refused.

The look is at the code, not at what runs. A variable set by the start through an
address, or by another module's call at the start, is not seen to be: where that
matters, write `relinked`.

## Adts with new fields

A program holds what its modules made: sessions, requests, open files. When the
new version's adt has more fields than the old one's, each of those there are is
made as long, where programs hold it, and the new version says what is in the
new fields. It declares a variable `oldX`, an array of `ref X`, for the adt `X`,
and `relinked` goes through it:

    Session: adt {
        id:     int;
        name:   string;
        next:   cyclic ref Session;
        hits:   int;            # new, and after all there were
    };

    oldSession: array of ref Session;

    relinked()
    {
        for(i := 0; i < len oldSession; i++)
            oldSession[i].hits = 0;
    }

- **New fields go last.** The old code may still be running, and finds the
  others where they were.
- In `relinked` the numbers and strings of each are as the program has them, to
  be read. A field that is a reference to anything else is nil there. What is
  set in a field there was is not kept.
- `oldX` is nil at every other time.
- **An adt another module makes** needs nothing of those that only have
  references to it. The module that makes it is replaced first, whatever the
  order they come in.
- If one more is made while `relinked` runs, it is all done again, so
  `relinked` changes nothing but what it is given and its own variables.

## What to write, so that an update goes in

1. New fields at the end of an adt, and `oldX` for it.
2. `relinked` for a variable only the start sets.
3. A function other modules call keeps its name and type. A new one is added.
4. A module type whose modules are handed from one module to another is not
   changed. Another is added.

`relink_history_test.sh` fails a release if a module of what InferNode runs by
itself, once it is logged in to, is refused: that would need InferNode
restarted. Of other programs, which their user closes and opens again, each
that is refused has to be in `tests/relink/restarts`. CI says the same of every
pull request, so it is known when the change is made.

## How

**Two ways, the plain one first.** With no call to finish in the old version the
new one has its own layout of its data, and the variables both have are copied.
Nothing of the old is left. Otherwise:

**One data, two layouts.** The compiler puts a module's variables and constants
where it likes, so the two versions' code disagree about where a variable is.
The new code is fitted to the data that is there: as it is loaded, the place of
each variable both have is changed to the old one. Its constants and new
variables go where nothing that runs has anything, at the end if there is no
such room. The space of a version whose last call is over is used again, so the
data is as large as the versions that run, however many there have been.

**Old code calls new.** The old version is loaded again with each call of a
function that both have, of the same type, made a call through a module link
(`frame` and `call` become `mframe` and `mcall`): what the VM has always had for
a call from one module to another. The calls under way go on in that. A later
version moves that link on. One that no longer has such a function leaves the
link at the last that had it.

**What a module imports** is a list for each module type, and a handle (what
`load` gives) is called by places in it. The two lists are made one, the old
one's order and then what is new, and the calls of both versions are changed to
go by it. A handle there is has the new places added, wherever it is held. What
only another version calls may be missing from a module loaded later.

**What is made longer** is made so in a copy, which `relinked` fills, while the
programs go on. Then, with the VM held, what the old one has now is put in the
copy, and every reference to the old one, in a variable, a frame, another adt,
an array, a list or a channel, is made one to the copy, as are the addresses in
it that a waiting call has. The file says which descriptor each adt is made by
and the type of each field. Every object is found by its descriptor, so each
`ref` adt has one of its own. The collector does not know of references the
kernel has, so the copies are among its roots until they are used.

**An address in a frame** is made by one instruction, `lea`. `relink` lists where
each function puts one. Any other word that looks like one was on the stack
before the call, and is not looked at. Where a call's result goes is followed
through every call it is handed on to, in other modules too, called or only
about to be.

**Nothing is changed until all that can fail has been done.** With several
modules of the old file running (a program that began just as the new file came
has one of its own) each is tried before any is replaced; only want of memory
can then leave one behind. What is to be made
is made first, and given back if something after it cannot be. (A handle given
more places keeps them: nothing calls by those yet.)

## What is trusted

The new file is loaded by the VM, which in strict mode (section 6c of UPDATES.md)
refuses one that no release key signed. The old is the file that runs already,
by its SHA-384. The list
`relink` writes can only say where a variable or an import goes, and which
functions are which; the code comes from the two files. `/dev/relink` opens once
in the life of the system, at boot.

## How it is tested

- `tests/host/relink_test.sh`: each rule and refusal, compiled and not, a video
  stream through the change, and the updater's own way of doing it.
- `tests/host/relink_grow_test.sh`: adts given new fields of each kind, twice,
  under a program that holds them in every way there is and calls that wait; an
  adt one module makes and another holds; what must be refused.
- `tests/relinkfuzz.b`, `tools/relinkfuzz`: programs made at random, replaced by
  changed ones thousands of times while they run, wait, and are killed, in every
  way a call can wait, and their results compared with what each version should
  give; with little memory, and under the sanitizers.
- `tests/host/relink_history_test.sh`: **the gate for a release.** A system is
  started on the last release's modules and every one is replaced by this
  release's. Each that is refused has to be in `tests/relink/restarts`, with
  the reason, or the test fails. Before a release is tagged, run it with `-w`,
  read what changed in that file, and commit it: a module there that should not
  need a restart is to be mended first. Between releases CI runs it and only
  says what it found.

A program of a release older than this (v0.12.1 and before) was compiled without
what the files now say of themselves, so the first release that has this needs
InferNode restarted once.
