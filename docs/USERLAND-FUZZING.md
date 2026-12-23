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
| `mv` `rm` `cp` `fcp` `mkdir` `chmod` `touch` `du` | boot, profile | fuzzed against a model, on the host's files and memfs(4)'s |
| `ftest` | boot, profile | read, and used by the kinds of the row above |
| `sh` (syntax, quoting, globbing), `sh-expr`, `sh-mpexpr`, `sh-string`, `sh-csv`, `test` | everything | fuzzed |
| `sh-std`'s lists, loops and `getlines`, `sh-regex` | `lib/sh` | fuzzed |
| `read`, `sh-std`'s other builtins | `lib/sh` | next |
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

`tests/parseprobe.b` gives one a document and prints what it made of it;
`tools/cmdfuzz/parsers.py` makes the documents, good and damaged, with
Python's parser as the reference where it has one, and some made to be
slow or deep (`bigparse`).

| Library | Reached from | State |
|---|---|---|
| `json` `csv` | the agent's tools, services | fuzzed; json against Python's |
| `xml` | SVG pictures | fuzzed against expat |
| `sexprs` | keys and certificates (spki) | fuzzed in every form |
| `url` | web, git | fuzzed against urlsplit and urljoin |
| `mailparse` `rfc822` | mail | fuzzed |
| `readgif` `readpng` `pngload` `readxbitmap` `readpicfile` `imgload` (PPM) | web, mail, documents | fuzzed: files written from pixels in every form of the format must come back as them |
| `readjpg` `readwebp` | the same | fuzzed against Pillow's decoders |
| `readavif` `readsvg` | the same | fuzzed for crashes (AVIF's pixels are not decoded) |
| `brotli` | web | fuzzed against Python's |
| `woff2` `outlinefont` (TrueType, CFF, Type 1) | web, `pdf` | fuzzed: a sound font's glyphs and widths by its own tables; fonts damaged inside their tables, glyph programs made at random, and fonts that ask for more than there is (`bigfont`) |
| `pdf` | web, documents | fuzzed: a sound file's text must come back; files with every feature the reader has and numbers that are not what they should be |
| `mdhtml` | the wiki, werc sites | fuzzed: what it makes of a stranger's Markdown (`htmlsafe`), read as a browser reads it, has no tag, attribute or address of the writer's |
| `rlayout` `mermaid` `parseman` | documents | fuzzed for crashes and time |
| `styx` `styxservers` | 9P | `styx_pack_test`, `styxservers_hostile_test` |
| `asn1` `x509` | TLS | `x509_total_test`, `x509_chain_test.sh` |

`tests/imgprobe.b` is the same for the image decoders, with
`tools/cmdfuzz/images.py`: it gives a file's pixels, loads it as a program
does, and counts the processes a decoder leaves. The JPEG and WebP kinds
make no case where Python has no Pillow.

`tests/fontprobe.b` and `tools/cmdfuzz/fonts.py` do so for Brotli and the
fonts. The Brotli kind makes no case where Python has no `brotli`.
`tests/docprobe.b` and `tools/cmdfuzz/docs.py` do so for the documents.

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
| `bufio(2)` (nearly every filter) | `puts` lost the end of a string whose last character lay across the buffer's end; on a file open to read and write: a read at the end was an error, a write after a seek back followed by a read went on from the wrong place, a flush after a read gave old bytes; `ungetb` at the end of a file raised an exception; `gets` dropped a bad byte at a buffer's end; the array given to `aopen` was written to |
| `sh-std` | `${split '' x}` lost x; `${index 0 ...}` was the first element |
| `sh-expr` | `!` was inverted; radix 1 filled memory; the least integer printed as `-(` |
| `sh-csv` `csv(2)` | the carriage return of a line's end kept in its last item; a last line of `""` lost; a carriage return in quotes read as a newline, and written unquoted |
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
| `mailparse` | mail to `Ann <a@x> (was <b@y>)` went to `b@y` |
| `url` | `http:////evil/x`, which has no host, written as `http://evil/x` |
| `xml` | an apostrophe in a comment took the rest of the file; 200000 `&` took over 45 seconds |
| `sexprs` | `parse` died on text beyond ASCII; quoted bytes changed when packed; lists nested without limit |
| `json` | `set` of a member there already removed it |
| `readgif` | an interlaced picture below the screen's top was an array bounds error; a transparent colour went on to the next picture; a bad file left a process |
| `readpng` | a stream cut into small IDATs died or waited for good; a transparent grey of two or four bits cleared another; small interlaced images lost their alpha |
| `pngload` | a large image cut short waited for good |
| `readpicfile` | a size past memory was never answered |
| `imgload` | most forms of a PPM's header refused, and samples not scaled to its maximum |
| `readxbitmap` | `0X01` and `0x1` refused |
| `readgif` `readxbitmap` `readavif` | sizes that wrap, or are gigabytes, an exception in the caller |
| `brotli` | data without its last bytes came back whole, the end made up |
| `outlinefont` | a number outside a table ended whatever drew with the font; a font of 1200 bytes filled the heap, by parts that name one another |
| `pdf` | a form, a soft mask, a page tree or a name tree that holds itself was work without end; a CID font's widths, a stream's length or a colour table's last index an exception in the caller; images of less than 8 bits a sample and stencils drawn wrong |
| `mermaid` | an axis title with no closing quote an array bounds error; a Gantt chart of some hundred thousand years never finished; a pie's angles wrong from a value of 5826 |
| `mdhtml` | a NUL in the text dropped the rest of its line's HTML, end tags too, from `htmlsafe` as well |
| `limbo` | `a = array[] of {a[1], a[0]}` read the new array: both compilers (`limbo_arrayinit_test`); `len` of a constant with a NUL in it counted to the NUL (`limbo_fold_test`) |
| `libtk` | a window's image was stored before its reference was counted, and freed while still named: other programs run between |
| the collector | it went on with its sweep while another program was part way through freeing: a fault, rarely, in whatever ran (`gc_sweep_halted_test`) |

The libraries' faults are held by `json_test`, `url_test`, `xml_test`,
`sexprs_test` and `mail9p_test`. Of their kinds, `json`, `csv`, `urlabs`,
`mail` and `rfc822` are in CI; `xmldoc`, `sexprs`, `url`, `addrs` and
`bigparse` follow, with a file in `cases/`, once their fixes are in. Of the
images' kinds `jpeg`, `webp` and `svg`, which found nothing, are in CI; the
others follow in the same way (`gif_test`, `png_hostile_test` and
`imgload_test` hold their faults). Of the fonts' kinds `ttfcmap` and `cff`
are in CI (`font_hostile_test` and `brotli_test` hold the others' faults),
and of the documents' `mdhtml`, `rlayout`, `parseman` and `pdftext`
(`pdf_hostile_test`, `mermaid_charts_test` and `mdhtml_test` hold those of
`pdf`, `mermaid` and `mdsafe`).

## Known and left

- `pdf` draws a very large glyph whole, though most of it is off the page:
  the worst page found takes 9 seconds.
- `limbo` rounds fixed-point multiplies and divides by a scale that is no
  power of two by a shift of a negative count: the two compilers differ.
- `url` takes a scheme with nothing after it (`http:`) for a path, and
  drops the colon of one it does not know when it writes it. A reference
  that is a whole path keeps its `.` and `..`.
- `xml` refuses a DOCTYPE with declarations of its own.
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
