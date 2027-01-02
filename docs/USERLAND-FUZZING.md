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
| `echo` `cat` `tee` `ls` `basename` `cleanname` `seq` `look` `diff` | boot, `lib/sh` | fuzzed; `cleanname` gave a file `./#c` the name of a device, `#c` |
| `dial` | `dial_cmd_test.sh` |
| `sh` (syntax, quoting, globbing), `sh-expr`, `sh-mpexpr`, `sh-string`, `sh-csv`, `test` | everything | fuzzed |
| `mv` `rm` `cp` `fcp` `mkdir` `chmod` `touch` `du` | boot, profile | fuzzed against a model, on the host's files and memfs(4)'s |
| `ftest` | boot, profile | read, and used by the kinds of the row above |
| `sh-std`'s lists, loops and `getlines`, `sh-regex` | `lib/sh` | fuzzed |
| `read` | boot, `lib/sh` | fuzzed against a model |
| `sh-std`'s control flow, `rescue` and `raise` | `lib/sh` | fuzzed against a model |
| `sh-file2chan` | tests, scripts | fuzzed against a model |
| `sh-tk` | scripts that draw | read; its commands given wrong arguments, with windows and without; windows made and deleted by four scripts at once |
| `getline` `zeros` `xargs` `date` | scripts, disk images | fuzzed against Python's |
| `cal` `history` `cddb` `cprof` `mprof` `prof` | people | 612 months against another calendar; a made-up dump; a server that misleads; programs that are not there: nothing to fix |
| `sleep` `kill` `time` `stream` `env` `ns` `ps` `broke` | scripts | read, by hand |
| `dd` | few | fuzzed against a model |
| `ed` | scripts, `diff -e` | fuzzed against a model |
| `ftpfs` | `ftpfs_test.b`, listings of every form a server gives, and a server that cuts transfers short or refuses them |
| `units` `calc` | few | fuzzed against models |
| `sum` `md5sum` `sha1sum` | checking what was fetched | fuzzed against Python's |
| `p` | few | read: it waits for a person |

### 2. Readers of a stranger's bytes: commands

| Command | State |
|---|---|
| `gunzip` `gzip` | fuzzed both ways against zlib, damaged input too; `gzip_test.sh` |
| `bit2gif` `gif2bit` `bdf2subfont` | `bit2gif_test.sh`, pictures both ways against Python's |
| `gettar` `lstar` `puttar` `tarfs` | fuzzed against tarfile; damaged archives, names leading out |
| `tcs` (every character set of convcs(2)) | fuzzed against Python's codecs |
| `uudecode` `strings` `xd` `freq` `ndb/query` `m4` | fuzzed for crashes |
| `ls` `wc` `tail` `strings` `freq` `cut` `disdep` `uudecode` `puttar` | `cmd_status_test.sh`: every command that takes a file, given one that is not there |
| `ar` | fuzzed against a model of its keys; damaged archives, names leading out |
| `archfs` `disk/mkfs` `disk/mkext` | fuzzed against the tree archived; damaged archives, names leading out |
| `disk/fdisk` `disk/prep` `disk/mbr` | `diskpart_test.sh`, disk images partitioned as other systems do, damaged tables, disks that refuse a write |
| `9660srv` | fuzzed on images made here: plain, Rock Ridge, Joliet, Plan 9's; damaged images |
| `fs`'s `bundle` and `unbundle`, the typed shell's too | fuzzed both ways; damaged bundles, names leading out |
| `install/create` `inst` `info` `wrap` `arch` | fuzzed against the tree installed; damaged packages, names leading out |
| `install/mkproto` `ckproto` `proto2list`, `fs`'s `proto`, `disk/ftl` | `proto_test.sh`: a tree of awkward names described by the one and read back by the others |
| `install/updatelog` `applylog` `mergelog` | fuzzed: three clients kept as a server is, against a model; logs from a stranger |
| `dossrv` | fuzzed on FAT12, 16 and 32 volumes made and checked here, against a model; damaged volumes; `dossrv_test.b`, `dossrv_hostile_test.sh` |
| `auth/createuser` `auth/convpasswd` `2fa` | `accounts_test.sh`: names and password files that are not what they should be |
| `memfs` | `memfs_test`; `memfs_model_test`, against a model |
| `slack9p` | `slack9p_test.sh`, a Slack that answers late, or no more |
| `listen` `styxlisten` `grid/reglisten` `grid/regstyxlisten` `ventisrv` | `listeners_test`, `listen_exhausted_test.sh` |
| `mk` | both, in C and in Limbo, against each other: `tools/mkfuzz`; `selfbuild_test.sh` |
| `lockfs` | `lockfs_test`, `listen_exhausted_test.sh` |
| `fs` (its verbs, composed), `alphabet`'s `/fs` | fuzzed: 2,000 random expressions of walks, filters, gates, merges and new roots against a model of them; `fs_verbs_test.sh` |
| `git/*`, the agent's `git` tool | fuzzed: whole and damaged repositories; random work against a model, given to the host's `git fsck`; `git_remote_test.sh`, against a real server |
| `pipefs` `mload` `ramfile` `styxmon` `styxchat` | fuzzed or read, their faults kept in `cases/` |
| `lib/sh/snapshot` | `snapshot_test.sh`, a store that goes before it has kept a snapshot |
| `mount` `unmount` `bind` | `mounts_test`; `nsmodel_test`, random binds against a model of the name space |
| `trfs` `mntgen` | `trfs_test`; `/n/local` and `/n`, random changes above and beneath compared |
| `calendar9p` `ics` | `ics_test.b`, `calendar_today_test.sh`; 15,000 random rules against Python's dateutil |
| `dbfs` `rawdbfs` | `dbfs_test`, against a model, with restarts and a full disk |
| `yacc` | both, in C and in Limbo, against each other: `tools/yaccfuzz` |
| `crypt` | `crypt_test`; files cut and changed at random |
| `os` | `os_test` |
| `esort` `mc` `dcr` `randpass` `fortune` `netstat` `countfs` `sh-arg` `ktrans` `scenefs` `dict/mkindex` | `output_full_test.sh`, every filter with nowhere to write; `esort` against Python's sort; `scenefs` 24,000 random operations through its mount; the others run, nothing more found but `dict/mkindex` succeeding with no dictionary |
| `rcmd` | `rcmd_test.sh` |
| `sendmail` | `sendmail_test.sh`, headers of every form, 300 random addresses among them |
| `wav2iaf` `raw2iaf` `auplay` | `wav2iaf_test.sh`, against Python's reading |
| `dict/mkindex` `scenereplay` | fuzzed: dictionaries of eight kinds, damaged; `dict_mkindex_test.sh` |
| `limbo` | fuzzed with broken source, both compilers against each other: `tools/limbofuzz`; `limbo_refuse_test.sh` |
| `mk` `yacc` `troff` | later: they read the user's own files |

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
| `iostats` | `iostats_test.sh`, against a file of known delay |
| `url` | web, git | fuzzed against urlsplit and urljoin |
| `mailparse` `rfc822` | mail | fuzzed |
| `readgif` `readpng` `pngload` `readxbitmap` `readpicfile` `imgload` (PPM) | web, mail, documents | fuzzed: files written from pixels in every form of the format must come back as them |
| `webgrab` | `webgrab_test.sh`, a server that misleads it |
| `webget` (its ftp) | `webget_ftp_test.sh`, a server that misleads it or cuts it off |
| `readjpg` `readwebp` | the same | fuzzed against Pillow's decoders |
| `readavif` `readsvg` | the same | fuzzed for crashes (AVIF's pixels are not decoded) |
| `brotli` | web | fuzzed against Python's |
| `vacput` `vacget` | `venti_roundtrip_test.sh`: files of lengths round each place a pointer block fills |
| `woff2` `outlinefont` (TrueType, CFF, Type 1) | web, `pdf` | fuzzed: a sound font's glyphs and widths by its own tables; fonts damaged inside their tables, glyph programs made at random, and fonts that ask for more than there is (`bigfont`) |
| `pdf` | web, documents | fuzzed: a sound file's text must come back; files with every feature the reader has and numbers that are not what they should be |
| `mdhtml` | the wiki, werc sites | fuzzed: what it makes of a stranger's Markdown (`htmlsafe`), read as a browser reads it, has no tag, attribute or address of the writer's |
| `rlayout` `mermaid` `parseman` | documents | fuzzed for crashes and time |
| `styx` `styxservers` | 9P | `styx_pack_test`, `styxservers_hostile_test` |
| `chatsrv` `auxi/rdbgsrv` | driven through their mounts; `chatsrv` waited for ever after a message that was none, as `countfs` and `llmctl9p` did (`vid9p_hangup_test.sh`); `rdbgsrv_test.sh`, a serial line and a board of the test's own |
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
| `limbo` (both), `yacc`, `date` `pwd` `ns` `ps` `env` `basename` `cleanname` `calc` `man2html` `ndb/query` | output that could not be written reported as success; the compiler left a module cut short |
| `slack9p` | a late answer given to another read: one workspace's history read from another's feed; a socket whose network had gone "up" for good, its messages lost |
| `sed` | an unset group ended it; so did 21 `{`; `$` was the last line of the first file; `y` mapped a character twice; `^` matched past the start under `g`; `w` files kept their old tail; `c` printed nothing at `$`; `/a/,` ended it |
| `ftpfs` | a file with a blank in its name listed as its last word, with no size, and not opened by either name; `tcp!host!port` refused; `ls`'s `+` or `.` after a mode making a directory a file; a second append to a file written over the first; a file whose listing or transfer the server cut short or refused "does not exist", so `>>` made it anew and its contents went |
| `disk/mkfs` `disk/mkext` | a file whose read failed replaced the good copy already there by the part of it read; files left out, and the status success |
| `grep` `sort` `uniq` `comm` | a last line with no newline was another line, lost its last character or ran into the next; `sort -n` wrapped at 32 bits |
| `test` | `-a` and `-o` left the side they did not need unread; negative integers |
| `auxi/rdbgsrv` | never worked: its first 9P message ended it; an `o` of noise before the board's `ok` was waited past for ever |
| `sendmail` | a `To:` or `Cc:` line in a message's text was sent to as well; `Bob <bob@x.org>` refused, continued lines and a second `Cc:` left out; an empty `To:` ended it; what was not sent was a success |
| `bufio(2)` (nearly every filter) | `puts` lost the end of a string whose last character lay across the buffer's end; on a file open to read and write: a read at the end was an error, a write after a seek back followed by a read went on from the wrong place, a flush after a read gave old bytes; `ungetb` at the end of a file raised an exception; `gets` dropped a bad byte at a buffer's end; the array given to `aopen` was written to |
| `sh-std` | `${split '' x}` lost x; `${index 0 ...}` was the first element |
| `sh-expr` | `!` was inverted; radix 1 filled memory; the least integer printed as `-(` |
| `sh-csv` `csv(2)` | the carriage return of a line's end kept in its last item; a last line of `""` lost; a carriage return in quotes read as a newline, and written unquoted |
| `sh-mpexpr` | negative numbers lost their sign or a bit in `and`, `or`, `shr` |
| `sh` | a block holding a word with `"` in it did not survive being made text |
| `tail` | bytes that are no UTF-8 written changed; `-c` past the file's start printed nothing; a newline at the start of a block read printed the whole file |
| `tr` `cmp` `wc` `fmt` | `-c` past the map; `-s` that printed; four-byte characters; the indent left out of the length; an offset of `cmp` in hexadecimal or octal was read as decimal, `0x3` as 0 |
| `gunzip` | the second member of a file left out, silently |
| `gif2bit` `bit2gif` `bdf2subfont` | an ordinary GIF refused for a small palette; a picture that could not be written emptied the GIF of its name and said nothing; a font too wide written with its glyphs misplaced; failures were success |
| `gzip` | nothing in gave a file no other program reads; the file removed on a full disk, its copy empty; `a/x` and `b/x` both made `x.gz`, the first lost; an empty directory removed; never a failing status |
| `gettar` `lstar` | "blocksize error" from a pipe; a damaged header ended the one, and the other did not stop; `-R` dropped the leading `/` |
| `puttar` | the last block kept bytes of an earlier one |
| `ls` `wc` `tail` `strings` `freq` `cut` `disdep` `uudecode` `puttar` | succeeded with a file they could not read. `freq` added a second file's counts to the first's, and ended at a character past U+FFFF |
| `tarfs` | files two directories deep not found |
| `disk/fdisk` `disk/prep` `disk/mbr` | `fdisk -w` moved every partition not on a cylinder boundary, and wrote its tables into the files of logical ones; `mbr` with no `-m` wiped the partition table; an extended table that refers to itself was followed until memory was gone; a table with no CHS numbers, a mistyped partition name or a name past Latin-1 ended them; a size past 32 bits was cut and written; `prep -a` made a partition past the disk's end; `-w` that wrote nothing succeeded |
| `convcs(2)` | bytes of GB2312 and EUC-JP outside their tables ended the reader |
| `mailparse` | mail to `Ann <a@x> (was <b@y>)` went to `b@y` |
| `url` | `http:////evil/x`, which has no host, written as `http://evil/x`; the path `:javascript:x` written as `javascript:x`; `//h/x:` lost its colon |
| `auth/createuser` `auth/convpasswd` `2fa` | one request `createuser` refused, a name such as `..`, ended it; `convpasswd` died on a bad hash, and an expiry that is no number made an account that never expires; `2fa` failed with success |
| `auth/passwd` | with the connection cut as the server answered, it said the password could not be changed when it had been; now it says it may have been. `getauthinfo` over the same cuts: nothing found |
| `xml` | an apostrophe in a comment took the rest of the file; 200000 `&` took over 45 seconds |
| `sort` `uniq` `grep` `sed` `awk` `cut` `comm` `fmt` `ls` `wc` `xd` `strings` `freq` `seq` `mc` `m4` `dcr` `look` `tsort` `cal` `disdump` `man2txt` `tail` | output that could not be written was success: part of a file, or none of it, on a full disk. `bufio(2)`: a flush after a write that had failed said all was well, so `tr` and the others that look there could miss it |
| `sexprs` | `parse` died on text beyond ASCII; quoted bytes changed when packed; lists nested without limit |
| `dbm(2)`, `dbm/*` | a last line with no newline lost its last character; keys of one hash crashed `store` where the page promises an error; a value too large to replace another lost the old one; a damaged file crashed or looped |
| `esort` | a full `/tmp` was success with nothing written; not stable past 10000 lines; `-r` did nothing; a last line with no newline was joined to the next |
| proto files | names `mkproto` quoted were read with their quotes by `create`, `ckproto` and `fs`; a mode `d755` was ignored by `fs`; `mkproto`, `ckproto`, `proto2list` and `disk/ftl` failed with success, `ftl` for an image cut short too |
| `parseman(2)`: `man`, `wm/man`, `man2txt` | `.RS 99999999999` was made, in blanks; `\^` and `\0`, and every escape in a heading or after `.L`, were printed as written |
| `man2html` | a last line with no newline, and text joined to its macro, were left out |
| `disk/kfs` | a write its disk refused left the process broken and the mount open: everything using the file system waited for ever; a file block it could not read was given as zeros, and a directory with an unreadable block was taken for empty and removed with its files; `kfscmd 'check f'` or `w` on a read-only mount ended it, and was success; one damaged address or name on the disk stopped it with its mount open |
| `disk/mkfs` | the mode, owner, group and source of a proto file's line were ignored, all of them |
| `man2html` `man2txt` `uuencode` | a file that could not be opened was success |
| `dict` | the first word of an index was never found, nor what `*`, `?` and `\|` allow; the last entry of `oeis` and `pga` was not shown; `[ ` in a `roget` entry was printed for ever; an entry that ends within a tag, or a last command with no newline, crashed it |
| `fs`, the typed shell's `/fs` | `write` to a full disk hung at the first file; `setroot -c` under a filter gave files under the wrong names, or hung; an error reported once it had begun was success; `ls -u` gave the modification time |
| `adict` | a match chosen by its number opened the one after; Next at the last entry left the window on nothing; on macOS it ran Acme's `Dict` for `dict` and found nothing |
| `json` | `set` of a member there already removed it |
| `readgif` | an interlaced picture below the screen's top was an array bounds error; a transparent colour went on to the next picture; a bad file left a process |
| `webgrab` | a form's password sent again to every picture in the answer; https fetched in clear; a line break in a picture's name a header; a page over 8K damaged; a long name an exception; the proxy never worked; success when cut short |
| `calendar9p` `ics` | rules not supported (a second Monday) expanded on the wrong days, a monthly day before the event's start, `WKST` ignored; on the days the clocks change, today without its own all-day event, or with the night before's; an event of several days listed on its first alone; adding an event on a full disk emptied the calendar |
| `dict/mkindex` | a Wikipedia file cut off in a title was read past its end for ever, filling memory |
| `readpng` | a stream cut into small IDATs died or waited for good; a transparent grey of two or four bits cleared another; small interlaced images lost their alpha |
| `pngload` | a large image cut short waited for good |
| `readpicfile` | a size past memory was never answered |
| `imgload` | most forms of a PPM's header refused, and samples not scaled to its maximum |
| `readxbitmap` | `0X01` and `0x1` refused |
| `webget` | ftp: dialled whatever machine the server's PASV reply named, and gave what that said as the file; a transfer cut off was given as the whole file |
| `readgif` `readxbitmap` `readavif` | sizes that wrap, or are gigabytes, an exception in the caller |
| `brotli` | data without its last bytes came back whole, the end made up |
| `outlinefont` | a number outside a table ended whatever drew with the font; so did a CFF table longer than 2^31; a font of 1200 bytes filled the heap, by parts that name one another; one of 20K froze whatever asked if its space is part of a ligature |
| `pdf` | a form, a soft mask, a page tree or a name tree that holds itself was work without end; a CID font's widths, a stream's length or a colour table's last index an exception in the caller; images of less than 8 bits a sample and stencils drawn wrong |
| `outlinefont` (`pdf`) | a glyph far larger than its page was made whole: a page took 9 seconds |
| `mermaid` | an axis title with no closing quote an array bounds error; a Gantt chart of some hundred thousand years never finished; a pie's angles wrong from a value of 5826 |
| `mk` | in Limbo: `${V}` was `V` with a `~` after it; `-k` ended at the first error, of an assertion; an error in a mkfile with a hundred or so backquoted commands before it was waited for ever; an array bounds error for a name past 1000 characters or `${V:%x}`; a recipe whose shell could not be loaded was taken to have succeeded (upstream had fixed that one). In C: the same names written past their buffers; `-k` exited 0 after errors. Both: a character of several bytes at the end of a buffer dropped the rest of its line; a mkfile that includes itself (`tools/mkfuzz`, `CASES`) |
| `git/pull` `git/fetch` | new commits could not be pulled into a clone with one branch: git's second ACK was taken for the pack |
| `git/commit` | a branch whose file was empty or could not be read had the new commit written over it with no parent: its history was no branch's |
| `look` | with `-n`, a line whose number had more digits than the one sought ended it; the key did not end at a tab; `-x` found no word with a capital |
| `mdhtml` | a NUL in the text dropped the rest of its line's HTML, end tags too, from `htmlsafe` as well |
| `limbo` | `a = array[] of {a[1], a[0]}` read the new array: both compilers (`limbo_arrayinit_test`); `len` of a constant with a NUL in it counted to the NUL (`limbo_fold_test`) |
| `limbo` | died of source with an error in it: a call of an undeclared function in a `case` label, a range or exception label of the wrong type, `(a, 1) := x`, a pick adt in a cast, `include "";`, an expression of 4096 characters quoted, 61 blocks deep, a directory name of 256, `return;` in a function with a value that is inlined, a type that is itself (`g: g->a`); succeeded after errors and a fatal one. Refused what is Limbo: fifty `else if`s, `int "12x"` (`tools/limbofuzz/cases`, `limbo_fold_test`) |
| `libtk` | a window's image was stored before its reference was counted, and freed while still named: other programs run between |
| the collector | it went on with its sweep while another program was part way through freeing: a fault, rarely, in whatever ran (`gc_sweep_halted_test`) |
| `filepat(2)` (the shell's `*`, `~`; `fs`; the agent's `find`) | seven `*` in a pattern and a name of 48 characters took 16 seconds, and each more many times that; `[\\]`, a set of a backslash, did not end |
| `mv` | a file that had to be copied was removed though the copy failed: moved to a full disk, it was gone; a directory named with a `/` after it was not renamed |
| `yacc` | past 63 levels of precedence (`%left` and its kin) the levels wrapped, and the parser made was wrong with nothing said; more than 62 types were stored past the table; in Limbo `''` was an array bounds error; in C a grammar larger than the table, and a quoted token of many `"`, were written past it, and an error message that named something printed whatever was in memory (`tools/yaccfuzz`, `CASES`) |
| `rm` | `-r` went through a host's symbolic link to a directory and removed what was there |
| `sys->dirread` (`rm`, `fs`, and all that list a directory) | a mounted server that names an entry `..`, or a path, had `rm -r` of the mount remove files outside it, and `fs write` write outside its destination; an empty name went round for ever |
| `mount -P` (`styxpersist`) | a file being written when the connection went lost what it had, with success reported; a file just made could not be written again; replies went to the wrong requests; the mount hung for good |
| `cp` | `-r` of a directory into itself went on for ever; one reached by two names was taken for a loop and left out; a directory that could not be read was copied as an empty one with no error |
| `fcp` | no read or write that failed was noticed: a copy to a full disk succeeded; what has no length (a device) was copied as an empty file; `cp -r`'s faults |
| `snapd` (now `lib/sh/snapshot`) `vacput` | a snapshot the store did not put on its disk recorded as good, and its score printed; the warning of a full store replaced at once by `ok`; `vacput` crashed when the store filled up as it wrote the last of a backup |
| `chmod` `touch` `du` `mkdir` | `chmod` and `du` succeeded whatever failed; `chmod 1000` took every permission away; `touch -t abc` was 1970; `du a a/b` counted too little for `a/b`; `mkdir -p` failed when another made the directory first |
| `read` | a count or offset that is no number, a seek or a write that failed: success, and `read -o` of a pipe gave its first bytes |
| `dd` | a conversion there is none of was looked for for ever; a failed read or write ended in success; `-count 0` copied all; numbers wrapped at 32 bits; `swab` with other conversions or block sizes ended it; a last short record was not made one |
| `sum` `md5sum` `sha1sum` | a file that failed part way was given the sum of the part read |
| `getline` | a line of more than 1024 bytes broke it, and what read its pipe waited for good |
| `zeros` | a full disk was success, and a number that was none was read as far as it went |
| `ed` | a file of 65536 lines, or with a line over 4096 bytes, was damaged; one that could not be read whole was written over with the part that was; a pattern that is none matched, so `g/[/d` removed lines; `s/x*/-/g` and `?` search differed from the page |
| `edit`, the agent's `edit` tool | with the disk full the whole file was lost; a character that is not ASCII lying across an 8K boundary, and every byte that is not UTF-8, was changed though not in the edit |
| `units` | `inch*foot + acre` was refused; `x^1000000000` was that many multiplications; a last line with no newline was dropped |
| `md/fmt` `ns2mmd` `tokenize` `randpass` `dbm/list` `dbm/keys` `auth/getpk` `install/proto2list` | output that could not be written was success; `md/fmt` and `ns2mmd` took a failed read for the end of the text |
| `calc` | digits past 64 bits wrapped (24 digits of pi were -7.2e-05); `max(1,2)!` was `max((1,2)!)`; `//` rounded what it divided; truth went by 32 bits; a comment took its newline with it; Infinity in another base, a `)` in braces and endless calls did not end |
| `wm/editor`'s paste, Lucifer's chat and document views, Matrix, Slack, contacts, maps, `alphabet` | a character that is not ASCII lying across two reads became replacement characters |
| `ndb/regquery`, `wm/keyring`, the wallet, Settings, `wm/osk`'s words, the DHCP client | the same; a key with such a name could not be deleted |
| `date` `sleep` | a time too large for an int was another time |
| `xargs` `time` `stream` | a command or file that was not found was success |
| `stream` `raw2iaf` `auplay` `sdr/rawiq` | what they copied cut short, by a disk full or a read that failed, with success reported |
| `daytime` | a date's year was counted to: ten seconds for a cookie or a mail with a year of ten digits; one past 2038 was in the past, and its cookie deleted; `06` was 1906; an `Expires` of 1970, how a site deletes a cookie, was taken for none |
| `sh-std` | `rescue` caught everything, whatever its pattern; an exception raised in its handler was replaced by the first |
| `xd` | eight bytes with the top bit set ended it (`-8x`), and so did wide and narrow formats together (`-8o -bd`) |
| `ar` | `x` made a member wherever its name said (`../up`); a size below nothing was read for ever; a member over 1MB could not be read in (`r` `d` `m` died), nor an empty archive; one cut short was listed as whole |
| `archfs` | a length below nothing went round the archive for ever; a name with `/` last ended it; it could not read a name `mkfs` had quoted; a read at an absurd offset or count ended the server |
| `disk/mkext` | a name with `..` in it, or none of `/` first, was made outside the directory given |
| `gettar` `disk/mkext` `install/inst` | a file asked for by name that is not in the archive was success |
| `fs`: `proto`, the typed shell's too | a last name not there, after `+`, ended it; the top directory was made with every mode bit; the typed shell's left out files given a source, quoted names and what `*` names, and took no mode for a directory |
| `fs`: `unbundle` | made a file wherever its name said (`../up`); a directory left out by a filter ended at its first directory's end, and what followed was put in the wrong place; a bundle cut short was waited on for ever |
| `9660srv` | a directory whose listing is over 8K lost a file at each 8K; what lies past 2GB was read from elsewhere; a Rock Ridge field of no length, or one continued in itself, was read for ever, and one longer than its record ended the server; a name with a `/` in it was given as it was, and nothing in its directory could be listed |
| `dossrv` | a long name's runes were cut to bytes for its short one, so a name in Ā ended its directory there and one in ǥ was a removed entry; an entry with no date, or one past the 12th month, ended the server when listed; `>>` to a file of 2GB or more cut it to what was added; a file removed or truncated while open was written on, in the next file's entry and clusters; removing a file took its neighbour's long name; runes past U+FFFF were kept as others; names over 195 characters lost entries; `..` failed past a directory's first cluster; four hundred like names took 22 s to make (now 2); a write the card refused was dropped in silence, and `rm` and `mv` told it was done |
| `memfs` | a file's version never changed; exclusive use was not kept; a write of no bytes lengthened the file; a file ending at the end of a block was charged for the next; `-m x` was a store with no room |
| `wikifs` | a new page waited 200 seconds for a lock it held itself, where files can be exclusive; a page added while the map could not be read got another page's number for good, and one failure to open a page's history emptied it |
| `listen` `styxlisten` | ended for good at the first call they had no descriptor for, which any caller could bring about; `-P x` was no limit on one address; `styxlisten -k ''` ended in an exception |
| `dial` | succeeded whatever became of its command, one that was not there included |
| `mount` `unmount` | `mount -S` broke at the first message over 9000 bytes; `unmount` that had failed, or was called wrongly, ended as though it had worked. `bind` and the kernel's unions agree with their model |
| `sh-file2chan` | any error in a command ended the server, and the file was gone for everyone; a negative tag left the reader waiting for good; commands given as words were refused |
| `sh-tk` | `''` was taken for window 0: `tk del ''`, as a script with an unset variable quoted gives, closed it |
| `ssl(3)` (encrypted mounts, `crypt`) | a record that came in pieces and failed its check was freed twice, which ended the emulator (`ssl_record_test`) |
| `bt9p` | forgetting one device when the keys file could not be read deleted every pairing, and said it had worked |
| `crypt` | a file cut short was decrypted as far as it went, and that was success; so was output that could not be written; an empty key was taken |
| `auth/aescbc` | a read that failed part way through decrypting gave scrambled output, and success |
| `os` | the last of a command's standard error was lost, one run in seven; it never ended once no one read its output |
| `rcmd` | arguments joined with blanks: `rcmd host rm 'my file'` removed `my` and `file`; the certificate named for the machine never looked at |
| `cpu` `rcmd` `rcpu` `rimport` | a session with a machine that lost its power or its network waited for ever |
| `trfs` `mntgen` | each `trfs` unmounted left a process and its export; a name looked for below one of `mntgen`'s directories left that listed for good |
| `dbfs` `rawdbfs` | removing neighbouring records, or writing one of 10000 bytes, made a `rawdbfs` file unreadable; `dbfs` lost every record to a full disk, ended at an odd count of bytes with no newline, and left records out of its listing; `rawdbfs` gave a record it could not read as an empty one |
| `vacput` `vacget` | one large file in 170 stored as its last block alone, success said and the archive not to be restored; `vacget -p` stopped at a directory not to be written in; `vacput -b` of a small number an array bounds error |
| `install/*` | a package made and removed files wherever its names said (`../up`); updates left files behind or removed the wrong ones |
| `install/create` `inst` | a package made without a file it was told to hold, and owners asked for with `-u` and not set, were success |
| `wav2iaf` | a chunk of odd length before the sound, and nothing came out or it never ended; a file cut short, or from a pipe, lost its sound; `raw2iaf` and `auplay` too, a failure was success |
| `install/applylog` `updatelog` `mergelog` | a server's log made, copied and removed files outside the tree; a removed file was never removed from clients; `mergelog` could not run; `updatelog` logged every file as removed, some of the time, after a check for read errors was added |
| `stat` `fstat` `dirread` | a directory's mode was equal to no int and not below zero, though it printed as one (`syscall_edge_test`) |
| `cowfs`, the browser, the `task` and `plan` tools, `tools9p` | `rm -r`'s fault: what a host's link leads to was removed (`rm_symlink_test.sh`) |
| `plumber` `plumb` | a rule with a misspelt field matched every message; what followed an unmatched part of an expression was lost; a newline in a file's name began another field of the message; rules read back were not the rules |
| `fc` | it could not read what it printed (`1e+20`, `-16r7f`); division by zero was an exception |
| `unicode` | an empty argument was a nil dereference; numbers wrapped at 32 bits; mistakes were success |
| `runas` | succeeded whatever its command did |
| `localcron` | an empty line ended it; days 1-31 were the 1st alone |
| `logfile` | after 2GB written it ended, and what waited for it waited for good |
| `newuser` | a new user was given the private key of the home it copies (`newuser_test.sh`) |
| `lockfs` | a client made, emptied and renamed files outside the directory; a fid not open read and wrote past the lock; a wait given up took the lock for good (`lockfs_test`) |
| `iostats` | every time a thousandth of what it was, every rate a thousandfold; a new file's writes given to its directory; 1099511 ms for a request refused |
| `telnet` | nothing it showed went down a pipe; a far end could fill memory with one option (`telnet_test`) |
| `ndb/dnsquery` `csquery` `regquery` `ipquery` `mkhash` | an IPv6 address was asked for wrongly; no answer was success; several values on a line ended `mkhash` |

The libraries' faults are held by `json_test`, `url_test`, `xml_test`,
`sexprs_test` and `mail9p_test`, the images' by `gif_test`,
`png_hostile_test` and `imgload_test`, the fonts' by
`font_hostile_test`, `outlinefont_test` and `brotli_test`, and the
documents' by `pdf_hostile_test`, `mermaid_charts_test` and
`mdhtml_test`. Every kind but one has a file in `cases/` and so is run
by CI. That one is `brotli`: it needs Python's `brotli` module, and
makes no case where there is none, as in CI.

### Reads that fail

Each command below was run with each of its reads, writes and opens failing in
turn. Many took a read that failed for the end of the file, and reported
success with part of the answer; `tests/host/read_error_test.sh` has them.

| Command | What a failed read did |
|---|---|
| `sh`, `mk`, `localcron` | the part of a line read so far was taken for the whole: a script's `rm -r /x/old`, cut there, was `rm -r /x` |
| `tcs`, web pages, mail | `iso-8859-10` read đ as Đ; `ibm866` lost its box drawing and the Ukrainian letters, `windows-1251` its euro sign |
| `gzip` `gunzip` `yacc` `getcsv` | never returned |
| `sort` `uniq` `cut` `fmt` `tr` `xd` `mc` `m4` `sed` `awk` `grep` `strings` `diff` `comm` `getlines` `xargs` and others | success, with part of the output |
| `sendmail` | sent the part of the message it had read |
| `ed` | a file that could not be opened was emptied by the next `w` |
| `look` | looped for ever on any served file, which has no length |

### Programs with a window

Each has a fuzzer of its own, run under `wm/wm` with the SDL dummy
driver: keys, clicks and its files, held to a model.

| Program | Fuzzer | Found |
|---|---|---|
| `wm/editor` | `tests/editor_fuzz.b`, run by `tests/host/editor_fuzz_test.sh` | a paste was not undone, and the undo before it cut the wrong text; a delete past the end, and an undo after another file was opened, ended it, the text unsaved |
| `wm/shell` `wm/sh` | `tests/wmshell_fuzz.b`, run by `tests/host/wmshell_fuzz_test.sh` | pasted input deleted unread when a program printed; characters cut by a write garbled; a false end of file inside a character in raw mode; a line kept from its reader when one before it had been killed |
| `wm/edit` | `tests/edit/cases.sh`, run by `tests/host/wm_edit_test.sh` | an Open that failed emptied the window, and Save then the file; a `}` in Limbo mode replaced the line it ended; a file whose read failed part way shown as the whole |
| `wm/ftree` | `tests/ftree_fuzz.b`, run by `tests/host/ftree_fuzz_test.sh` | a file's name was run as Tk commands (two clicks could delete files); a folder pasted into itself copied until the disk filled; files left out of a paste not said; Bind here never bound; Expand all did not end among links; ctl bound on the wrong folder and reported failures as done |
| `wm/keyring` `wm/wallet` `wm/settings` `wm/rt` Matrix's `comp-list` | `tests/host/wm_names_test.sh`, looked for after `wm/ftree` | a name from outside (an LLM server's model, a wallet's account, a path, a composition, a key's attribute) was run as Tk commands |
| `wm/keyring` | `tests/host/wm_keyring_test.sh` | deleting a key deleted others that had its attributes; a password with a blank was cut there, the rest shown in the clear as attributes; a key with a blank in an attribute could not be deleted; a failed save was reported as done |
| `wm/settings` | `tests/host/settings_save_test.sh`; its files read-only, missing and in odd forms | a configuration that could not be written was "saved"; the settings after `email.conf`'s first line were not registered |
| `wm/sam` | `tools/cmdfuzz/sam.py`, a model of its command language, through `tests/samprobe.b`; `tests/host/sam_large_test.sh` | line 4294967297 taken for line 1; a file whose read failed part way taken as whole and written so; a file of 6MB, or a command too large for the heap, ended it, the text unsaved; a substitution all through a large file took time by the square of its size |
| `dialog(2)` `selectfile(2)` | `tests/edit/drive.sh`, run by `tests/host/wm_edit_test.sh` | a question box or file panel deleted from the window manager's menu ended the program that asked: `wm/edit`'s "Discard changes?" deleted discarded them |
| `wm/view` | `tests/host/wm_view_test.sh` | a photograph zoomed a few times ended it, for want of memory not looked for |
| `wm/road` | `tests/host/road_test.sh` | a width past the earth's drew its grid for ever |
| `vid9p(4)` `wm/camera` | `tests/host/vid9p_size_test.sh`, `tests/host/wm_camera_test.sh` | clips of odd sizes sheared, 4:4:4 or ten-bit ones served as 4:2:0; a feed of an odd size ended the camera's window |
| `wm/matrix` | `tests/matrix_test.b`, `tests/host/matrix_compose_test.sh` | a composition dropped, or a bad one reported as taken; a watch on a file with no end filled the heap; a last line with no newline ended the window |
| Matrix's display and service modules (`matrix/*`) | eleven displays drawn on random files, none faulting; `matrix_sysmon_test` Cpu and Plots | the processor's use was always 0% and every process busy (`sysmon-svc`); `line-plot` and `sparkline` stopped moving once their file passed 16K |
| `wm/page` | `tests/page/drive.sh`, run by `tests/host/page_test.sh` | a stream of documents cut in the wrong places |
| `ns2mmd` | `ns_topology_test.sh`; 20,000 random lines | a machine named in letters an address could have (`cafe`) drawn as two |
| `wm/scene` | random scenes and views; `tests/scene_test.b` | a map zoomed in on one end of a line ended it; `NaN` or `Infinity` in a file left it drawing for ever |
| `wm/deb` `debug(2)` | random sessions; `tests/debug_test.b` | a stack read by two threads through one offset came back empty or ended it |
| `wm/rt` | `tests/host/wm_rt_test.sh` | "Write .dis" reported done and wrote nothing; a module with no types ended it |
| `mdb` `dis(2)` | damaged modules; `tests/host/mdb_test.sh`, `tests/dis_hostile_test.b` | a write at an address went to the file's start; a damaged module or a bad command ended them |
| `seq` | its `-f` and steps that do not end on the last number, against Python | it went half a step past the end (`seq 1 3 9` ended with 10); `-f 4` ended it |
| `string(2)` | random numbers against Python | `:` to `@` taken as digits past 9; an exponent not read as decimal |
| `nn/*` | random nets, examples and options; `output_full_test.sh`, `read_error_test.sh` | with a disk full or a file that could not be read to its end they reported success: `nn/fit` learned from half the examples, `nn/apply` answered with half a net |
| `wm/wallet` | `tests/host/wm_wallet_test.sh` | the network shown was not the one in use |
| Acme and Xenith's `Edit` | `tools/cmdfuzz/sam.py`'s model, against a window's `edit` file; `tests/host/acme_edit_test.sh` and `xenith_edit_test.sh` | text given on lines of its own brought a NUL and a newline with it; line 4294967297 taken for line 1; `s` or `x` with a match on every line of a large file froze the editor; in Acme, `u` written to `edit` undid nothing |

## Next

What the tables above leave out of `appl/cmd`, by how much rests on it.
Many servers here have tests of their own already; these have few or none. Read and found right: `cd`, `pwd`, `newer`,
`timestamp`, `chgrp`; `auditfs` has its own tests; `ftrans` was only read.

| Commands | Why |
|---|---|
| `man2html` `man2txt` `luciconv` `dict/*` `dbm/*` `uuencode` `tsort` | filters and formats |

## Known and left

- `wm/editor` drops unsaved text without asking when its window is deleted
  from the window manager, or its `ctl` is written `open` or `new`.
  A file that is not UTF-8 is saved with U+FFFD for each bad byte.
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
- A call's result assigned inside a test (`if((fd = open()) == nil)`) is kept
  by `limbo` in a temporary of the frame too, so a later `fd = nil` does not
  close the file until the function returns. Assign first where that matters.

## Adding a kind

A kind is a function from a seed to a `Case` in `tools/cmdfuzz/*.py`:
the line for sh(1), its files, and what must come out. Write the model
from the manual page, not from the source. Where the two disagree, the
page wins unless it is plainly the page that is wrong; then change it.
When its faults are mended, a file in `cases/` puts the kind in CI.
