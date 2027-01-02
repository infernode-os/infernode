# The pieces, by the job they do

"Compose before you write"
([DESIGN-PRINCIPLES.md](DESIGN-PRINCIPLES.md)) starts with looking,
and looking by name fails when the name is not known: nobody guesses
that the command that cuts one frame out of a feed is `read`, or that
`mount` is on the page called `bind`. This is the same tree looked up
the other way, by what is wanted.

It is a guide to where to look, not the list. The list is the manual,
and one command prints all of it, a line a page, to be searched:

```
tools/whatis | grep -i frame
tools/whatis | grep '(4)'               # every file server
```

Every command in `appl/cmd` has a page; the check below fails when one
is added without.

`name(n)` below is the page `man/n/name`. A page's BUGS section is part of the piece: several of these
commands differ from the Unix ones of the same name, and say so
there. `tests/host/pieces_test.sh` fails if a page named here is gone.


## Reach: what a name space can be made to hold

| The job | The piece |
|---|---|
| Another machine's files, here | `mount` and `bind`: bind(1). The far end: `listen -k key addr {export dir}`, listen(1), export(4). A mount authenticates unless told not to: `-k keyfile` names the key, and `-A` means *no* authentication (right only for a pipe to a command this machine started) |
| The same, when the far end is 9front or Plan 9 | `rimport`: rcpu(1); unauthenticated, import(4) |
| Run a command on another machine | cpu(1), rcmd(1); on 9front, rcpu(1) |
| This machine's connections through another | Its `/net` mounted and bound over this one's ("Compose before you write") |
| A device that is elsewhere (sound, a camera, a display) | Mount the far end's `/dev` or its feed and bind it; audio(3), camsrv(4) |
| A tree for other name spaces, or other Dis VMs, on this machine | post(1), srv(3); read-only with `post -r`. It does not return: start it with `&` |
| An export nobody can write through | `post -r dir &`, mount `#sname/fs`, export the mount: post(1). `Sys->EXPREADONLY`: sys-export(2) |
| What is mounted where | ns(1); as a diagram of machines, ns2mmd(1) |
| A name space from a description | nsbuild(1), namespace(6), newns(2) |
| A program run in a name space of only what it is lent | `/lib/charon/confine` (for Charon, charon(1); the same shape for another program: [CHARON-CONFINEMENT.md](CHARON-CONFINEMENT.md)) |
| Mount points made as they are named | mntgen(4) |
| The host's files, the host's programs | fs(3) (`#U`), `/n/local`; os(1), cmd(3). Read "What a composition trusts" first |
| Find a service by what it is | registry(4), grid-register(1) |
| 9P over datagrams, for a link that drops and reorders | sdgsrv(8), sdg(2) |
| Another Dis VM, a core of its own | vm(1), vm(3) |


## Files without writing a file server

| The job | The piece |
|---|---|
| A script that serves a file | sh-file2chan(1) |
| A filter in front of one file, or of a tree's files | pipefile(1); pipefs(4) |
| A scratch tree; one made-up file | memfs(4); ramfile(4) |
| A log that keeps its last so many bytes | logfile(4) |
| A directory where each file written is an overlay | layerfs(4) |
| An archive, a remote site or a disk as a tree | tarfs(4), archfs(4), vacfs(4), ftpfs(4), dossrv(4) |
| A small database as files | dbfs(4) |
| One user of a file at a time | lockfs(4) |
| Names with blanks in them, made plain | trfs(4) |
| What a program reads and writes, and how long it takes | iostats(4) |
| Watch, or speak, 9P by hand | styxmon(8), styxchat(8) |


## Text: the stages of a pipeline

| The job | The piece |
|---|---|
| Select lines | grep(1), look(1), comm(1), uniq(1) (`-u`, `-d`; no count: use awk) |
| Select or rearrange fields | awk(1) (compare a field as a number with `$1+0`; no `getline`, `system` or pipes), cut(1) |
| A host name in any script as the DNS has it; text in a Unicode normal form | idna(2) |
| Records as CSV, and back | `csv` and `getcsv` in sh-csv(1); csv(2) |
| Edit a stream | sed(1) (regexp(6) expressions; the match is `\0`, not `&`), tr(1), dcr(1), tcs(1) |
| Order | sort(1) (`-n`, `-r`, on the line's start only: put the key first with awk), tsort(1) |
| Count | wc(1), freq(1), `awk` for counts by value |
| The first lines, the last | `sed 10q`; tail(1) |
| So many bytes of a file, from an offset | read(1); one line, leaving the rest for the next reader, getline(1) |
| Copy a stream; two ways at once | cat(1), stream(1), dd(1); tee(1) |
| A command for each line of input | `getlines` in sh-std(1). xargs(1) stops after the first line if the command exits or fails: see its BUGS |
| A run of numbers | seq(1) (`-f width.precision`, not a printf format) |
| Compare | diff(1), cmp(1) |
| Bytes as text | xd(1), strings(1), uuencode(1); a checksum, sum(1) |
| Columns, filled paragraphs | mc(1), fmt(1); Markdown, md(1) |
| A stamp on each line; how long a command took | timestamp(1); time(1) |
| Wait | sleep(1) (whole seconds) |
| Names | basename(1), cleanname(1), ls(1), du(1), fs(1) (walk, filter and copy trees) |

The shell is a language with modules to load: sh(1), sh-std(1) (`if`,
`while`, `apply`, `rescue`, `getlines`), sh-expr(1), sh-regex(1),
sh-string(1), sh-arg(1), sh-csv(1), sh-sexprs(1), sh-tk(1). Its
dialect is rc's, not POSIX: [INFERNO-SHELL.md](INFERNO-SHELL.md),
and [UNIX-HABITS.md](UNIX-HABITS.md) lists, command by command and each
row run here, where these differ from the Unix commands of the same
name: read it before writing a pipeline from habit. A mount point under `/n` appears when named; one under
`/mnt` is made first (`mkdir -p /mnt/name`).


## Pictures, video, sound, radio

| The job | The piece |
|---|---|
| A camera as a feed of frames | camsrv(4); shown, wm-camera(1) |
| A clip, or a host decoder's output, as the same feed | vid9p(4) |
| One frame as a picture | `read -o offset n < feed/frame`, then i420(1), which shows how the offset is found (offset 0 is a camera's first frame only) |
| A picture as PNG or JPEG | topng(1) (`tojpg -q`) |
| A feed between machines at a fraction of the bytes | videnc(1) (`videnc` beside the feed, `vidjpeg` at the viewer) |
| What is in a picture or a feed | visionfs(4); as filters over records, vision(1) |
| Something drawn over a feed | A file of records bound into its `layer/`: layerfs(4), layers(2) |
| A document or picture shown | page(1); plumbed to whatever shows its kind, plumb(1) |
| The screen as a picture | scap(1) |
| Sound played; raw samples given a header | auplay(1) (`raw2iaf`), audio(6), audio(3) |
| Speech out and in | speech(4) |
| A radio's samples; as sound | sdrfs(4); sdr(1) (`sdr/fm`, `sdr/am`) |
| A function fitted to examples, and applied | nn(1) (`nn/fit`, `nn/apply`); the network a file, nn(6) |
| How good a fitted network is on examples held back; which examples are unlike the rest | nn(1) (`nn/loss`) |
| What is out of the ordinary in a log, any log (sessions, processes, readings): a network that says what comes next, a count of pairs to set beside it, the lines over a bar | nn-watch(1) (`nn/events`, `nn/window`, `nn/pairs`, `nn/group`, `nn/odd`) |
| Networks trained apart made one (federated averaging) | nn(1) (`nn/avg`) |
| The same in a Matrix composition, following their files (headless services, settings as words on the service line) | `nn-fit`, `nn-loss`, and `take` to bring outside files into Matrix's data: `lib/matrix/man`, composition `nn-judge` |


## Place, time, the network

| The job | The piece |
|---|---|
| Where this machine is | gpsfs(4), location(3); on a map, wm-road(1) |
| The clock, set | timesync(8) (from a GPS), sntp(8) |
| A web page's bytes; a browsing session as files | webgrab(1); webfs(4), web9p(4) |
| A name space served to browsers | httpd(8); a werc site, wercfs(4) |
| Mail as files; one message sent | mail9p(4); sendmail(1) |
| Connections made and taken from the shell | `dial`, `listen`: listen(1); netstat(1), ping(8) |
| Names and addresses | cs(8), dns(8), ndb(6) |
| Which hosts a name space may reach | csfilter(8) |
| An address by DHCP; Wi-Fi | dhcp(8); wpa(8) |
| Bluetooth | bt9p(4), bthid(1) |


## Processes, storage, keys

| The job | The piece |
|---|---|
| What is running; stop it | ps(1), prog(3) (`/prog/n/status`, `ctl`); kill(1) |
| Why it stopped | stack(1), deb(1) |
| Stop it at a line, step it, read its variables | debugfs(4) (debug(2) as files; an editor's debugger drives it), in an emu started with `-D -c0`; on another machine (a board), served by `svc/debug` (svc(8)) |
| Something done later, or again | A loop with sleep(1) in a process of its own ("Scheduling future work") |
| State that survives an update | Anywhere under `/usr`; history by snapshot(8), and on a gefs(4) disk by itself |
| Content kept by its hash | ventisrv(8), vacget(1) (`vacput`), vacfs(4) |
| One secret, opened by a security key or a written key | keyslot(2), `ventikeys slot` (ventikeys(8)) |
| Written here, readable only with a person's key | `seal` in keyslot(2); a class of period 0 in ventikeys(8) |
| Content kept for a set time, encrypted, unreadable after | ventikeys(8), `vacput -k` (vacget(1)), venti(2) "Sealed blocks" |
| What a venti store holds, block by block, checked, with no key | ventiblocks(8) (a line a block: grep, awk and wc do the rest) |
| A copy of the snapshots that its keeper cannot read, and of their keys, on another disk or machine | offsite(8) (a script, `lib/sh/offsite`, on ventiblocks(8), read(1), dd(1), cmp(1)); the place is a directory of the name space |
| A release of the system tree put into a running machine, with one to fall back to; releases installed as they are signed and published | dist(8) (scripts, `lib/sh/dist` and `lib/sh/distwatch`; a machine enrolled with a code, `lib/sh/enrol`) |
| A disk file system | gefs(4), kfs(4) |
| A disk, partition or file kept encrypted, under any of them | diskcrypt(4) (`disk/crypt`); in a program, diskcrypt(2) |
| The encrypted volumes a machine opens, at login and by hand | volumes(8) (`lib/sh/volumes`) |
| A key used without being held | factotum(4), factotum(2) |
| Secrets at rest | secstore(1), secstored(8), keyfs(4) |
| A certificate to mount with | getauthinfo(8), createsignerkey(8) |
| A record that cannot be rewritten | auditfs(4), auditget(1) |
| What a set of grants adds up to | nsaudit(1); the running system, security-check(8) |
| An agent's tools and its harness, as files | tools9p(8), veltrosrv(4) |

On the native kernel, hardware is files too: gpio(3), i2c(3), spi(3),
pwm(3), eia(3) (serial), sd(3), camera(3), touch(3), ether(3).


## Modules: when code must be written, most of it is here

| The job | The module |
|---|---|
| Lines and bytes, buffered | bufio(2) |
| Arguments | arg(2) |
| Strings, patterns, lists, tables | string(2), regex(2), lists(2), hash(2), sets(2) |
| A 9P server | styxservers(2) with styxservers-nametree(2); one or two flat files, sys-file2chan(2); posted for others, post9p(2), appfs(2) |
| A connection made or announced | dial(2) |
| A stream read as files without a round trip a message | parread(2) |
| Records of `attr=value` | attrdb(2), attrdb(6) |
| Time | daytime(2), timers(2) |
| Pictures read; JPEG written | imagefile(2); jpegenc(2) |
| Video frames to RGB | i420(2) |
| Overlays | layers(2) |
| A network's arithmetic, in C | tensor(2) |
| A small network made and trained | nn(2) |
| GPS and traffic sentences | nmea(2), gdl90(2), garminav(2) |
| Markdown to HTML | mdhtml(2) |
| Compression | filter-deflate(2) |
| Digests, signatures, ciphers | keyring-0intro(2) and its pages |
| TLS, client and server: what the name space holds | tls(2) |
| The legacy cryptographic pieces, for a program that must reach peers outside the core | legacy(2) |
| Run a command and have its output | sh(2), fdrun(2) |
| Plumbing messages | plumbmsg(2) |
| A window | tkclient(2), wmclient(2) |
| JSON, at an outside boundary only | json(2) |

`module/` has headers the manual has no page for (`sdrdsp.m`,
`visrec.m`, `mermaid.m` and others); `ls module` and each header's
comments are the rest of this table.


## Formats that are already agreed

A new piece reads and writes one of these before it invents another:
image(6) (a picture), audio(6) (sound, and the header a stream of
samples carries), attrdb(6) and ndb(6) (`attr=value` records),
namespace(6), plumbing(6), sexprs(6), regexp(6). A video feed's files
(`ctl`, `fmt`, `frame`, `status`, `layer/`) are camsrv(4)'s; a
detection's record is visionfs(4)'s; the rest of the conventions are in
[9p-data-conventions.md](9p-data-conventions.md).
