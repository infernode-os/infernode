# Fuzzing the userland

The commands of `appl/cmd` and the libraries under them: which matter
most, which are fuzzed, what that has found, and what is next. The
fuzzer is `tools/cmdfuzz/cmdfuzz`; its header is its manual. The VM, the
system calls, the native kernel, awk, Charon and Xenith have fuzzers of
their own (CLAUDE.md, "Testing System").

    tools/cmdfuzz/cmdfuzz -n 4000 -j 4          # random cases, every kind
    tools/cmdfuzz/cmdfuzz -n 0 -K sed,grep      # two kinds, until stopped
    tools/cmdfuzz/cmdfuzz -r SEED:KIND          # cut a failure down
    tools/cmdfuzz/cmdfuzz -c                    # the faults already mended
    tools/cmdfuzz/cmdfuzz -G -n 1000 -s 1 -j 2  # what CI runs

## How a command is chosen

Three questions, worst answer first:

1. **Does it read what a stranger wrote?** A downloaded archive, a mail,
   a page, a card's file system. A fault there is a security fault: a
   write outside the directory, a server gone, memory filled.
2. **Does the boot, the login or a service's script use it?** A wrong
   answer there is silent: the script goes on with it.
3. **Do other programs use it?** A library's fault is each caller's.

Uses were counted over `lib/`, `dis/`'s scripts and `appl/`'s.

## The worklist

*Fuzzed*: a kind in `cmdfuzz`, against a model written from the manual
page or against Python's own library, and not only for crashes unless it
says so.

### 1. Filters and tools that scripts rely on

| Command | Relied on by | State |
|---|---|---|
| `sed` `grep` `tr` `sort` `uniq` `comm` `wc` `cmp` `tail` `cut` `fmt` | boot, `lib/sh`, the agent's `exec` | fuzzed against models |
| `awk` | scripts, `lib/sh` | `tools/awkfuzz`, against onetrue-awk |
| `echo` `cat` `tee` `ls` `basename` `cleanname` `seq` `look` `diff` | boot, `lib/sh` | fuzzed |
| `sh` (syntax, quoting, globbing), `sh-expr`, `sh-mpexpr`, `sh-string`, `test` | everything | fuzzed |
| `mv` `rm` `cp` `fcp` `mkdir` `chmod` `touch` `du` | boot, profile | fuzzed against a model, on the host's files and memfs(4)'s |
| `ftest` | boot, profile | read, and used by the kinds of the row above |
| `read` `getlines` `sh-std`'s other builtins, `sh-regex` `sh-file2chan` | `lib/sh` | next |
| `p` `dd` `sum` | few | next |

### 2. Readers of a stranger's bytes: commands

| Command | State |
|---|---|
| `gunzip` `gzip` | fuzzed both ways against zlib, damaged input too |
| `gettar` `lstar` `puttar` `tarfs` | fuzzed against tarfile; damaged archives, names leading out |
| `tcs` (every character set of convcs(2)) | fuzzed against Python's codecs |
| `uudecode` `strings` `xd` `freq` `ndb/query` `m4` | fuzzed for crashes |
| `ar` `archfs` `9660srv` `install/*` | next |
| `dossrv` | `dossrv_hostile_test.sh`; a random image fuzzer next |
| `mk` `yacc` `limbo` `troff` | later: they read the user's own files |

### 3. Readers of a stranger's bytes: libraries

Next, by a probe in Limbo that gives each a random and a damaged
document, with Python as the reference where it has one.

| Library | Reached from |
|---|---|
| `json` `xml` `csv` `sexprs` | the agent's tools, services |
| `url` `rfc822` `mailparse` | mail, web |
| `readgif` `readjpg` `readpng` `readwebp` `readavif` | web, mail, documents (`png_hostile_test`) |
| `brotli` `woff2` `outlinefont` | web |
| `pdf` | web, documents |
| `styx` `styxservers` | `styx_pack_test`, `styxservers_hostile_test` |
| `asn1` `x509` | `x509_total_test`, `x509_chain_test.sh` |
| `mdhtml` `mermaid` `parseman` | documents |

## What it has found

Each is mended in a change of its own, tool by tool, which brings a case
in `tools/cmdfuzz/cases/` that failed before it; the comment above a case
says what was wrong. A kind with no file there yet still has open faults.

| Where | Fault |
|---|---|
| `regex(2)` | a negated class matched newline |
| `sed` | an unset group ended it; so did 21 `{`; `$` was the last line of the first file; `y` mapped a character twice; `^` matched past the start under `g`; `w` files kept their old tail; `c` printed nothing at `$` |
| `grep` `sort` `uniq` `comm` | a last line with no newline was another line, lost its last character or ran into the next; `sort -n` wrapped at 32 bits |
| `test` | `-a` and `-o` left the side they did not need unread; negative integers |
| `mv` | a file that had to be copied was removed though the copy failed: moved to a full disk, it was gone; a directory named with a `/` after it was not renamed |
| `rm` | `-r` went through a host's symbolic link to a directory and removed what was there |
| `cp` | `-r` of a directory into itself went on for ever; one reached by two names was taken for a loop and left out; a directory that could not be read was copied as an empty one with no error |
| `fcp` | no read or write that failed was noticed: a copy to a full disk succeeded; what has no length (a device) was copied as an empty file; `cp -r`'s faults |
| `chmod` `touch` `du` `mkdir` | `chmod` and `du` succeeded whatever failed; `chmod 1000` took every permission away; `touch -t abc` was 1970; `du a a/b` counted too little for `a/b`; `mkdir -p` failed when another made the directory first |
| `sh-expr` | `!` was inverted; radix 1 filled memory; the least integer printed as `-(` |
| `sh-mpexpr` | negative numbers lost their sign or a bit in `and`, `or`, `shr` |
| `sh` | a block holding a word with `"` in it did not survive being made text |
| `tail` | bytes that are no UTF-8 written changed; `-c` past the file's start printed nothing; a newline at the start of a block read printed the whole file |
| `tr` `cmp` `wc` `fmt` | `-c` past the map; `-s` that printed; four-byte characters; the indent left out of the length |
| `gunzip` | the second member of a file left out, silently |
| `gzip` | nothing in gave a file no other program reads |
| `gettar` `lstar` | "blocksize error" from a pipe; a damaged header ended the one, and the other did not stop; `-R` dropped the leading `/` |
| `puttar` | the last block kept bytes of an earlier one |
| `tarfs` | files two directories deep not found |
| `convcs(2)` | bytes of GB2312 and EUC-JP outside their tables ended the reader |

## Known and left

- `gettar` and `tarfs` do not read pax (`x`, `g`) or GNU (`L`, `K`)
  entries: an archive from `git archive` unpacks with an extra file.
- `gettar -R` and `uudecode` without `-p` write where the input says, as
  their manual pages have it. Do not give them a stranger's file.
- `convcs`'s tables for IBM 437, 850 and 866, ISO 8859-7, -8 and -10,
  Big5 and GB2312 differ from Python's in some characters; ibm866 has no
  box drawing. `cmdfuzz` compares only their length.

## Adding a kind

A kind is a function from a seed to a `Case` in `tools/cmdfuzz/*.py`:
the line for sh(1), its files, and what must come out. Write the model
from the manual page, not from the source. Where the two disagree, the
page wins unless it is plainly the page that is wrong; then change it.
When its faults are mended, a file in `cases/` puts the kind in CI.
