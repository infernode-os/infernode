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
| A variable of another type | What it holds was made by the old code, in the old shape | Restart the program |
| An exported function that is in use, gone or of another type | Its callers were compiled to call the old one | Restart the programs |
| A new variable that only the module's start sets, without `relinked` | The start is over: it would stay unset | Write `relinked`, below |
| A call part way through one instruction | It is over in a moment | Tried again |

## New variables

A new variable begins as the file begins it: zero, nil, or what it is declared
with. That is right for a counter, a flag, a table, and for a module that is
loaded where it is first used (`if(m == nil) m = load M M->PATH`).

It is wrong for one that only `init` sets. `relink` looks: a variable set by
`init`, or by what only `init` calls, to anything but what the file begins it
with, and used anywhere without being looked at for nil first, needs setting.
The module then has to have

    relinked()

a function of its own, not in its interface. It is called once, in the new
version, on the variables the program has, before any other call to the new
version. It sets what is new. Without one, such a module is refused.

## How

**One data, two layouts.** The compiler puts a module's variables and constants
where it likes, so the two versions' code disagree about where a variable is.
When calls must finish in the old version, the new code is fitted to the data
that is there: it is loaded with each variable's place changed to the old one,
and its constants and new variables put after the end. The data is then the same
block for both. With no such call the new version has its own layout and the
variables are copied to it, and nothing grows.

**Old code calls new.** The old version is loaded again with each call of a
function that both have, of the same type, made a call through a module link
(`frame` and `call` become `mframe` and `mcall`): what the VM has always had for
a call from one module to another. The calls under way go on in that.

**What a module imports** is a list in the order of its calls, and a handle
(what `load` gives) is linked by it. The new version's list is fitted in the same
way: the old order, then what is new. A handle that exists is then good for both.

**An address in a frame** is made by one instruction, `lea`. `relink` lists where
each function puts one. Any other word that looks like one was on the stack
before the call, and is not looked at.

## What is trusted

The new file and the old are both loaded by the VM, which in strict mode
(section 6c of UPDATES.md) refuses one that no release key signed. The list
`relink` writes can only say where a variable or an import goes, and which
functions are which; the code comes from the two files. `/dev/relink` opens once
in the life of the system, at boot.

## How it is tested

- `tests/host/relink_test.sh`: each rule and each refusal, compiled and not.
- `tests/relinkfuzz.b`: programs made at random, replaced by changed ones while
  they run, and their results compared with what each version should give.
- `tests/host/relink_history_test.sh`: **the gate for a release.** A system is
  started on the last release's modules and every one is replaced by this
  release's. Each that is refused has to be in `tests/relink/restarts`, with
  the reason, or the test fails. That file is what the release tells its users
  needs a restart.
