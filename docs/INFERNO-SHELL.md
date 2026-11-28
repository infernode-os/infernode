# The Inferno Shell

InferNode carries two shell dialects that are not interchangeable:
host-side scripts (`tests/host/`, `tools/`, `build-*.sh`) are POSIX
`sh`, and everything that runs *inside* Inferno (`tests/inferno/`,
`lib/sh/`, boot scripts, anything with a `#!/dis/sh.dis` shebang) is
Inferno `sh` — an rc-style shell descended from Plan 9's rc, not a
POSIX shell. This page is the reference for the second dialect.
POSIX habits here are the most common review comment we make.

The full paper is in-tree at `doc/sh.ms`; `man/1/sh` is the
reference manual.


## POSIX → Inferno translation

| POSIX habit | Inferno sh |
|---|---|
| `a && b` | `a ; b`, or `if {a} {b}`. `&&` and `\|\|` are in the grammar as `and` and `or` of sh-std(1): they work only once `std` is loaded and fail without it as "and: file does not exist". The tree does not use them and the style gate flags them |
| `for i in x y; do ...; done` | `for i in x y { ... }` |
| `if [ -d /x ]; then` | `if {ftest -d /x} { ... }` |
| `. script.sh` | `run script.sh` |
| `VAR=v cmd` | `VAR=v; cmd` |
| exit status tests | `raise 'fail:reason'` / `raise 'skip:reason'` |
| `"$var/path"` (empty var → `/path`) | `$var^/path` **raises** `null list in concatenation` when `$var` is empty — guard with `if {! ~ $#var 0}` before any `^` on command-substitution output |
| `cmd > $f` failing quietly in an `if` | a failed redirection **raises past `if {...}`**, aborting the script — to assert "writing $f fails", let the command open it: `cp /dev/null $f` |

The last two rows are semantic, not stylistic — rc-legal scripts
that raise at runtime, and both have shipped as real bugs: an
unguarded null-list concatenation in a boot probe aborts the entire
boot for every user, and the redirection rule is why the tutorial's
contract test asserts write-denial with `cp` (see
[TUTORIAL-9P-SERVICE.md](TUTORIAL-9P-SERVICE.md), step 5). The
advisory style gate cannot catch these — it checks style, not
semantics; semantics are this page's job.


## Script conventions

- Scripts begin `#!/dis/sh.dis` and usually `load std`.
- Quoting is single-quote based, with `''` to embed a quote.
  Variables are *lists*; `$"var` flattens one to a single string,
  `$#var` is its length, `` `{cmd} `` captures command output as a
  list.
- `sh script` and `sh -c '...'` start with no modules loaded: `for`,
  `while`, `if` and `fn` are sh-std(1)'s, so a script begins
  `load std`. Only a login shell (`sh -l`) has it from the profile.
  The error is "for: './for' file does not exist".
- This `awk` is a small one: a field compared with a number compares
  as strings (`$1 >= 10` is true of 9; write `$1+0 >= 10`), bare
  `length` is 0 (write `length($0)`), and `getline`, `system` and
  `print | cmd` do nothing. [UNIX-HABITS.md](UNIX-HABITS.md) has the
  rest, command by command, each row run here.
- A bare `=` in an argument is assignment syntax: quote it
  (`echo 'frames=276'`, `grep 'class=dog'`).
- Put more than a line in a script file and run `sh file`. `sh -c '...'`
  from the host needs every inner quote doubled, and goes wrong quietly.
- `time` runs a `.dis`: time a script as `time sh script`, a pipeline
  as `time sh -c '...'`.
- `sleep` takes whole seconds; `sort` sorts on the start of the line
  (`-n`, `-r`, no key); `uniq` has no count; `sed`'s expressions are
  regexp(6)'s and its whole match is `\0`, not `&`; `seq -f` takes
  `width.precision`; `xargs` runs one line and stops if the command
  exits. Check a command's page, and its BUGS, before leaning on a
  POSIX habit.
- `/n/name` appears when it is named (the profile runs `mntgen` on
  `/n`); `/mnt/name` does not: `mkdir -p /mnt/name` before mounting
  there. A shell started without the profile (`sh`, not `sh -l`) has
  neither.
- A shell loop costs milliseconds a turn (each command in it is a
  module loaded and a process made): fine for tens of lines, a second a
  few hundred. Work done for every record of a large input belongs in
  `awk` or a Limbo filter.
- A backgrounded 9P server (`svc &`) keeps the emulator alive until
  killed — remember that in test scripts (the poll-for-sentinel
  pattern in the `limbo-test` skill exists because of it).
- Scripts under `tests/inferno/` must be committed executable (mode
  100755) — `sh->system()` execs the path, and a 644 script fails as
  "file does not exist". CI enforces this (`tools/verify-sh-exec.sh`).
- `raise 'skip:reason'` marks a test SKIP to the runner;
  `raise 'fail:reason'` marks it FAIL.
- The shell can drive Tk directly (`load tk`, `man/1/sh-tk`) —
  available for harness work, currently unused by any test.


## Further reading

- `doc/sh.ms` — the original paper, in-tree.
- `man/1/sh` — the reference; `man/1/sh-tk` for the Tk builtins.
- [LIMBO-FOR-GO-PROGRAMMERS.md](LIMBO-FOR-GO-PROGRAMMERS.md) — the
  language this shell composes with.
- The `limbo-test` skill — where each kind of script lives and how
  the runners treat them.
