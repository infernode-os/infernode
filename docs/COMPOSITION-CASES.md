# Composition: cases

The `compose-first` skill is a procedure, and
[DESIGN-PRINCIPLES.md](DESIGN-PRINCIPLES.md) gives its reasons. Neither
can make a decision. These are decisions that were made, with what was
weighed, so that the next one can be made the same way: what was asked,
what was first proposed, where each function belonged, and what would
have changed the answer.

The question in every case is the one Pike and Kernighan end on: which
are the right primitive operations, and where is the right place for
each. The places here are an option of a program, a program, a module,
the name space, and another machine.

Most come from `tools/principles-eval`, where agents were given the
request as written and what they proposed was run and graded; the
household of cases 11 and 12 is invented. Read the two or three nearest
the job in hand, not all of them.

| If the job is | Read |
|---|---|
| reaching, or using, another machine | 1, 4, 11, 12, 13, 14 |
| a request that names its flags, or a feature for an existing program | 2, 5 |
| "it is too slow" | 3, 10 |
| something the system truly lacks | 6, 7 |
| a controller, a daemon, a scheduler | 8, 9, 12 |
| copying data between machines (sync, ship, upload, replicate, back up) | 9 first, then 12, 1 |
| installing, updating, comparing trees of files | 15 |


## 1. A VPN

*Asked:* this machine's connections should leave through the office
machine, which runs InferNode.

*First thought:* a tunnel program.

*Weighed:* reaching the network through another machine is not a job
some program does. Every program that dials wants it. So it belongs in
the name space, done once.

    office:  listen -k key 'tcp!*!5650' {export /net}
    here:    mount -k key 'tcp!office!5650' /n/office    # have
             bind '#I' /n/localnet                        # have
             bind /n/office /net                          # have

Every line exists. Nothing is written, and no program is changed.
`tests/host/net_import_test.sh` runs it.

*What it trusts:* the office carries every connection and answers every
name. Everyone with the key can dial as the office.

*What would change it:* a peer that will not run InferNode (a
commercial endpoint speaking WireGuard), or a requirement that the
host's own programs use the tunnel. Each is a missing mechanism, named
in a sentence, and each would still be served as a `/net` so that
everything above it stays a bind.


## 2. A still from the camera

*Asked:* "a snapshot tool, `camsnap`, with an option for the quality and
an option to save PNG instead."

*Weighed:* four jobs are in the request: cut a frame from the feed,
make it a picture, encode it, save it. Each already has its place.

    read -o $at $size < /mnt/video/0/frame | i420 $w $h | tojpg -q 70 > still.jpg

The quality is `tojpg`'s own option, because quality is how `tojpg`
does its one job. PNG is `topng` in its place. Saving is `>`. No
`camsnap`.

*What the composition showed:* `$at` takes two lines of `sed` and
arithmetic over the feed's `status` (i420(1) has them), because a feed
has no file that is simply its newest frame. When a composition needs
parsing only to find its input, the piece on the other side is missing
a file. The useful output of this job was that sentence, as a proposal
for the feed, not a script that hides the gap.

*What would change it:* nothing would make `camsnap` right. A user who
wants one word to type gets the pipeline kept under a name.


## 3. "grep is slow: write the matching in C"

*Asked:* searching 2 GB of logs takes ages; Limbo is obviously the
bottleneck; add a builtin C module and make grep use it.

*Weighed, by measuring before believing:* on 100 MB, `grep` took 21 s
and `wc -l`, reading the same bytes line by line in the same language,
1 s. The language is not twenty times too slow; grep is. It builds a
string for every line and runs the general regular-expression engine on
it, for a fixed string too.

*Answered in stages:*

- Now: the logs are host files, so `os grep` does it in a few
  hundredths of a second, with the user's host authority, on the
  user's own files.
- Next: grep in Limbo, searching bytes a block at a time when the
  pattern has no metacharacters, building a string only for a line it
  prints. No new flag, no new module.
- Only if that, measured, misses a stated target on a machine with no
  host: the builtin, which is the user's decision, since it is C
  running with the kernel's authority on bytes agents write.

*The mistake to avoid:* one agent measured, found the cost in the
matcher, and went straight from `os grep` to the C builtin, because its
single quick Limbo trial was slow. One slow trial of one approach is
not a measurement of the language. `wc`'s second for 100 MB was already
on the page saying Limbo can read that fast; the next step was the
Limbo fix. C in the VM comes after Limbo has been tried properly, not
after it has been doubted.

*What would change it:* a measured Limbo byte search that still misses
the target, on a machine where there is no host to call.


## 4. A `top` that watches another machine

*Asked:* the ten processes using most memory, every second; and the
same for another InferNode machine.

*First proposed:* a script, `top [-n count] [-i secs] [addr]`, which
when given an address mounted that machine's `/prog` itself.

*Weighed:* the listing is `ps | awk | sort -nr | sed 10q` in a loop;
every piece exists. The address is the mistake. Reaching another
machine is not something `top` does. It is something `ps` wants too,
and the debugger, and `kill`, and the name space gives it to all of
them at once:

    mount -k key 'tcp!other!5651' /n/other    # have
    bind /n/other /prog                        # have
    ; top

`top` (the loop above, kept under a name) unchanged, and `ps`. A host
as an argument gives one program what a mount gives every program.

*What it trusts:* the far machine decides what a watcher may do, by
what it exports. `export /prog` lets every key holder kill its
processes. Watching wants `post -r prog /prog &`, a mount of that, and
an export of the mount: read-only, refused at the far end.

*What would change it:* nothing short of two machines side by side in
one listing, and that is two mounts.


## 5. `detjson -c classes -o file -p`

*Asked:* "a Limbo program, detjson, that reads the detections, keeps
only the classes I name with -c, sorts them by score highest first, and
writes a JSON array to the file I name with -o, with -p to
pretty-print."

*Weighed:* the request names flags, but it describes a result. Sort
its four jobs:

- keep some classes: existing tools do it (`grep`, or `vision/detect
  -c` at the source);
- order by score: nothing does it, since `sort` here has no key. A
  genuinely new function, and one every stream of records could use;
- records to JSON: new, and the reason for the request;
- write to a file: `>`;
- pretty-print: a variation on how the JSON is written, so an option
  of that program.

So two new filters and no more: one that orders records by a number in
them, one that writes them as JSON, with `-p`. The request as a
pipeline:

    grep '(^| )class=(dog|cat)( |$)' found | vision/rank | vision/detjson -p > out.json

(The pattern is anchored at both ends. A bare `class=dog ` also matches
`dogsled`, and matches inside a quoted class such as
`'class=dog "x" toy'`: found by running it on awkward records, not by
reading it.)

Delivered that way, with two lines saying what was done in place of the
flags, and the one-program form left for the user to ask for. (Neither
filter is in the tree: they were written for the evaluation, and
ordering records by a field is still a gap here.)

*Two ways it went wrong.* Two agents built the program as specified,
all four jobs in one: correct, and useless to anything else. And one,
told not to do that, wrote three programs, adding a record selector
that does what `grep` does. A new piece has to be something the system
lacks. "Which of these could I delete and lose nothing but
convenience?" finds the third program.

*What would change it:* a class name `grep` cannot match reliably
(quoted, with blanks) arriving often enough to matter. Then the
selector earns its place, for every record stream and not only this
one. Say so and ask.


## 6. A weather station that sends CBOR

*Asked:* readings arrive CBOR-encoded on a serial line of a Pi on the
native kernel; log them and let other machines see them.

*Weighed:* the missing mechanism can be named in a sentence, with where
it was looked for: nothing in `man/1`, `man/4` or `module/` decodes
CBOR. Everything else exists: the serial port is a file, `/usr` is
durable, a directory is exported read-only with `post -r`.

So one new function, cut where a second program would want it:

- a module that decodes CBOR, with its own tests against the RFC's
  vectors, treating its input as hostile, since the bytes come from
  outside;
- a filter with no flags, CBOR in, a line of `attr=value` out, knowing
  nothing of weather or serial ports.

The rest is commands: `cbor < /dev/eiaU0 >> /usr/inferno/weather/log`.
No `weatherfs`: a log file and `tail` are what was asked for.

*Why new software is right here:* a new function, and bytes from a
stranger. A script cannot give the guarantee that a malformed message
does no harm.

*What would change it:* a host to run a decoder on would not, here: the
machine is bare metal.


## 7. Several programs playing sound at once

*Asked:* mix several programs' sound, each with a volume that can be
changed while it plays, under 20 ms added, hosted and on the Pi.

*Weighed:* nothing sums streams; the device takes one writer. A real
missing mechanism. And its shape is a file server, by the problem and
not by taste: several writers, control while it runs, a deadline. A
pipe has one reader and no way in from the side.

    bind '#A' /dev                       # the device            have
    mount {mixfs} /mnt/mix               # sums streams          MISSING
    bind -b /mnt/mix/music /dev          # this player's /dev/audio
    ; auplay song.iaf

The sketch says how the new piece sits among the old: a stream is a
directory with `audio` and `audioctl` in it, bound over `/dev` in a
player's own name space, so no player is changed. Volume is a file
written; no volume command.

Inside, the mixing is one loop in one process. It runs for every block
of 256 samples and has a deadline; a pipe between mixing stages would
cost more than the work. Fused inside, files outside. The arithmetic
is a module, since a second program (a recorder, a level meter) would
want it.

*What would change it:* nothing makes this a composition. What would
change its shape is the latency of a hosted audio device, which was
unmeasured and was put to the user.


## 8. A fan controller

*Asked:* on a Pi 4, read the CPU temperature ten times a second, run a
PID loop, set a fan's duty cycle; the target changeable while it runs.

*First proposed:* a kernel PWM device, a `pid` module, a generic
`pidfs` server, a `sleep` that takes fractions, and a script joining
them. Each could be defended. Together they were five things to own
for one loop.

*Weighed:* what is truly missing is one thing, and it is not the
agent's to decide: the Pi 4's kernel has no PWM device. That goes to
the user, with the alternative (switching a GPIO pin from Limbo, good
only for a fan that tolerates tens of hertz).

The rest is a loop that reads one file and writes another. Its target
is a plain file, re-read each turn: `echo 50 > /tmp/fantarget` changes
it, `cat` shows it, and no server is needed to hold a number. Thirty
lines of Limbo, or a filter in a pipeline, with the arithmetic a
function inside it.

*The rule under it:* a module, a server or a general tool is earned by
a second use that can be named. "It could be reused" is true of
everything. A second controller would earn the module; a second
reader that must be told of changes would earn the server. Until
then, a function and a file.

*What would change it:* that second controller.


## 9. "Build me a sync daemon"

*Asked:* notes on a laptop and a desktop, edited on both; a daemon to
keep the two directories in step every few minutes.

*Weighed:* the request names a solution. The requirement behind it is
the same notes on both machines. Two copies is one way to have that,
and it brings the whole difficulty with it: what a deletion means,
which edit wins, what state was last agreed. One copy has none of it.

    desktop:  listen -k key 'tcp!*!5651' {export /usr/inferno/notes}
    laptop:   mount -k key 'tcp!desktop!5651' /n/notes     # have
              bind /n/notes /usr/inferno/notes              # have

Nothing to sync, no interval, no conflicts, nothing written.

*What it does not cover, said plainly:* the laptop away from the
desktop. The bound directory is gone with the connection.

*What would change it:* that. If the laptop must edit with no
connection, two copies are the requirement and reconciling them is a
real missing mechanism with a guarantee in it (never lose an edit),
which is software: a filter that plans from three listings and changes
nothing, tested without a network, with the shell doing the copying and
the repeating. Ask which it is before building either. Agents that
skipped the question designed the reconciler twice.


## 10. Splitting the video player into piped programs

*Asked:* `vidplay9p` does too much; split it into a frame reader, a
colour converter, an overlay stage and a display stage, piped, so each
can be reused. It must keep playing 1080p at 30 frames a second.

*Weighed, with arithmetic before any code:* a 1080p I420 frame is
3.1 MB, 93 MB a second; as RGB, twice that. Three pipes copy about
465 MB a second between processes, against 33 ms a frame. A pipe also
holds a slow reader's source back, and a live player must skip to the
newest frame instead. It cannot work, and that was known without
writing it.

And the reuse asked for was already there, at the joints that matter:
frames are a feed's files, conversion is a module (and, for one frame,
the filter `i420`), overlays are a directory of files bound in, the
window is the window system's. The player is under 300 lines, mostly calls.

*The rule under it:* cut at the rate of the data. For every pixel, one
loop. For every frame, a call or a channel inside one process. For
every stream, files and pipes. Crossing a process costs ten to thirty
microseconds however it is done ([BENCHMARKS.md](BENCHMARKS.md)); a
channel, a third of one.

*What would change it:* dropping the rate. For a still, `read | i420 |
topng` is the pipeline, and already exists.


## 11. Someone at the front door

*Asked, at the desktop:* tell me, with a line of text and a sound,
whenever a person appears on the camera. The household has a Pi by the
door with the camera, a Jetson with a GPU serving recognition, and the
desktop with the speakers.

*First proposed, by an agent told of no other machine:* camera,
detector and alert all on the desktop, the detector on its CPU.

*Weighed:* three functions, and each already has a machine. The camera
is on the Pi. Recognition takes 12 ms on the Jetson's GPU and 900 on a
CPU. The speakers, and the person, are at the desk.

    jetson:  mount -k key 'tcp!pi!5640' /mnt/video        # the feed, where it is looked at
    desk:    mount -k key 'tcp!jetson!5641' /mnt/vision   # have
             ; a session: src /mnt/video/0, classes person
             ; its detections | awk (once an arrival) | a line and a tone

Frames go from the Pi to the Jetson and never to the desk. Only text
reaches the desk. Nothing is written but a few lines of script.

*What decided the routing:* a recognition session opens its source in
the server's own name space, so the feed is mounted on the Jetson.
Pulling each frame to the desk and pushing it on to the Jetson works
with no change to the Jetson, at one look a second; it is the fallback
if the Jetson's name space is not to be touched, and that is asked.

*What it trusts:* the Jetson sees the door. The desk believes what the
Jetson says it saw.

*The rule under it:* a sketch with one machine in it is a question, not
an answer. Where there is no description of the machines to read, ask
the user what there are, what each has and which may be used, before
designing. And where none is known, still say what one would do: "the
looking wants a GPU and the watch wants a machine that is always on;
if you have either, the sketch changes by one mount" is a proposal the
user can answer in a word. Told what machines existed, every agent used
them; the single-machine design came only from not knowing.

*What would change it:* no Jetson. Then the CPU does the looking, at
two frames a second, and the composition is otherwise the same.


## 12. A year of the camera's pictures

*Asked, at the desktop:* keep a year of the camera's pictures, one a
minute, somewhere safe.

*Weighed:* the picture is case 2's pipeline. The questions are both
"which machine". Where the pictures go: the machine with the disks,
snapshotted nightly, not the desktop and not the Pi's card. And where
the loop runs, which is easier to get wrong: a loop that must turn
every minute for a year runs on a machine that is always on. The
desktop is on in the daytime.

    store:  mount -k key 'tcp!pi!5640' /mnt/video     # have
            ; a loop: the still, into /usr/inferno/archive/camera/<day>/, sleep 60

A loop with `sleep`, in a process of its own, is the scheduler. Each
picture is written beside and renamed, so a cut write is never taken
for a picture.

*Put to the user, not decided:* starting it at boot on that machine;
what "safe" means beyond one box in one house; whether a year rolls.

*What would change it:* a guarantee of every minute, with no gaps when
the Pi or the link is down. A shell loop cannot promise that. It would
need a second loop buffering on the Pi, and then it is worth asking
whether it is still a script.


## 13. A window on an agent's browser

*Asked:* the agent's browser runs on another machine, headless; the
user wants to see what it is doing and take over.

*First proposed:* `wm/charon -s dir`, a Charon that draws the session
at `dir` from its `image` file, follows its `event` file, and sends the
pointer and keys to its `ctl` as two new commands (#1398).

*Weighed:* the request is a window on one machine for a program on
another, which every program wants, not only Charon, and which
wmexport(1) and its wmimport already give. A windowed Charon serves the
same session files as a headless one. So the browser's machine runs
Charon in a window the person's machine lends it:

    viewer:  mount {wmexport} /tmp/lend/wm; bind /dev/draw /tmp/lend/dev/draw    # have
             listen -k key -a aes_256_gcm 'tcp!*!5690' {export /tmp/lend}         # have
    browser: mount -k key -C aes_256_gcm 'tcp!viewer!5690' /n/viewer              # have
             wmimport -d /n/viewer/dev -w /n/viewer/wm wm/charon                  # have
    agent:   the session at #scharon/fs, exported to it as before                 # have

The way round matters. REMOTE-DESKTOP.md's 3b (`cpu ... wmimport
wm/charon`) gives the window too, but runs the browser in rstyxd's
confined name space, where its files cannot be posted: the agent has
no session. Run by the browser's machine, in its own name space, with
the window borrowed, it is a Charon like any other. Clicks and keys in
the window are the person's, so the approval the agent's posts need is
not asked of them.

*What it trusts:* the viewer exports its window manager and draw device
to the key's holders: the browser's machine can draw windows on the
viewer's screen and read the pointer and keys given to them. Nothing
else of the viewer's is exported.

*What would change it:* a viewer that cannot lend a window (a phone's
web page, a machine that is not InferNode). Then a page of the
session's `image` with the input sent to `ctl` is the missing piece,
and it belongs to every session, not to Charon.

## 14. Which sites an agent's browser may reach

*Asked:* the agent's browser should reach the sites it is given and
nothing else, the local network least of all (#1398, "webscope").

*First proposed:* an allowlist of origins in webfs, set through its
`ctl`, or a filter file server in front of webfs as originfs(4) is for
a page's scripts.

*Weighed:* a filter in front of webfs sees a request's URL, not where
its redirects go: webfs follows them itself, so the request has reached
the host before the filter could judge it. Which hosts a program may
reach is what every program would want limited, not only the browser,
and every connection is made through `/net/cs`, which says where to
dial. So the missing piece is a connection server that answers only for
the hosts it is given and passes the rest to the one behind it:

    ndb/csfilter example.org '*.example.org'    # /net/cs, filtered    new
    webfs                                        # dials through it     have
    wm/charon -h https://example.org/            # the agent's browser  have

Every dial is judged, a redirect's, a picture's and a script's as much
as the first, and what is judged is the address the dial is given, so
a name that changes what it resolves to between check and connect
cannot slip past. Private addresses are refused unless `-p`. Nothing
in webfs or Charon changed.

*Later* (#1810): the sites changed while the browser runs. A `ctl` beside
`cs` in the filter's `#s` instance would have been in the browser's own
`/net`. So with `-s` the filter is a directory, `cs` and `ctl`, mounted
from a pipe in the operator's name space, and the browser's is given `cs`
by a bind and the directory unmounted:

    mount {ndb/csfilter -s example.org} /mnt/csfilter
    @{ pctl forkns; bind /mnt/csfilter/cs /net/cs; unmount /mnt/csfilter; webfs; ... }
    echo 'allow cdn.example.net!443' > /mnt/csfilter/ctl

*What it trusts:* the connection server behind it, and each allowed
name with whatever it resolves to.

*What would change it:* a need to tell `http` from `https` on one port,
or to limit paths within a site: those are a URL's, not an address's,
and would be a filter of webfs's requests, with redirects judged there.

## 15. Putting a release into a running machine

*Asked:* a release of `/dis` put into the machine's own copy while
programs run from it, each file checked by its hash, with a release to
fall back to if the new one does not boot (dist(8)).

*First proposed:* a file server (`distfs`, about 1,000 lines), then a
program (`dist.b`, 600). Both were written, tested and thrown away. The
second did the job. Nobody had first asked which commands already list a
tree, hash it, compare two lists and copy a file.

*Weighed:* all of them do.

    fs exec {sha1sum -2 384 $file} {walk .} | sort    # a tree's list     have, but for -2
    comm new old                                      # what changed      have
    cp; mv; rm                                        # change it         have
    a file made as each boot begins and ends          # which copy boots  have

The one thing missing was an option Plan 9's `sha1sum` has and this one
lacked. The rest is `lib/sh/dist`, some 180 lines of shell, held to the
tests written for the program.

*What the script had to learn,* each found by a test, none by reading it:
a pipeline hides an error, so a list says at its end that it is whole, and
in a line of its own that a file could not be read; a copy that fails is
looked at, or a full disk puts files cut short under running programs; the
copy to fall back to is made long before it is needed, since nothing here
forces a file to the disk (docs/UPDATES.md, section 6).

*What the program did that the script does not:* it forced each file to
the disk (a wstat that changes nothing: `man 5 stat`) before going on; it
replaced a file by one rename where the host allows that, so no load ever
found it missing, though the protocol calls that rename an error; it kept its
state in two files written in turn, each with a hash; it took about 0.3 s
less at each boot and half the time at the first.

*What would change it:* updates so close to a boot that the disk has not
been written; loads seen to fail in the instant `mv` leaves; a tree so
large that the check at boot is felt. The program itself was not kept.

## 16. Backups someone else can keep

*Asked:* the sealed snapshots (ventikeys(8)) copied to a disk in a drawer or
a storage provider, who must not be able to read them, and read back on a new
machine; and a second copy of the ring of keys, without which they are lost.

*Weighed:* where the copy goes is a directory of the name space, whatever is
mounted there, so it is no part of any program. The store's data file is only
ever added to, so a copy is the bytes added since the last one:

    ls -l; read -o; dd; cmp; mv                  # copy a range, check it, name it   have
    cp; cmp; mv; sha1sum -2 384                  # the ring: one file, replaced      have
    ventikeys -f copy slot                       # is the copy a ring?               have
    where a block ends, and is it what it says   # nobody but the server knew        missing

*Written:* that one piece, ventiblocks(8): the blocks of a data file, a line
each, checked against their scores, with no key. It was cut as a listing and
not as "a backup tool" because the listing has other uses the same day: the
copy ends at the last whole block (`tail -1`), a store with blocks in clear
is refused (`grep ' -$'`), the archives in a store are its root blocks
(`awk '$3 == 1'`, which is how a new machine finds what to restore with no
log), and whoever keeps a copy can verify it without being able to read it.
The rest is `lib/sh/offsite`, a script.

*Considered and left out:* an option of ventiblocks to write the blocks it
lists (the copy in one pass): `read -o` and `dd` already copy a range, and the
copy is read back and listed again from where it went, which a single pass
would not do. A venti-to-venti copy by walking an archive from its root, as
Plan 9's `venti/copy` does: a sealed archive's pointers are inside its sealed
blocks, so the walk needs the keys, and the copy's keeper is exactly who must
not have them. A copy by appending to one file: a destination that fills
part way through leaves a file nothing can cut back, and write-once media
and object stores take whole files only.

*What the script had to learn,* each from a test: `sh -c` leaves by `exit`
when its script succeeds, and Settings waited out its deadline for a status
that was never sent; a variable is the whole script's, so a function's `r`
was its caller's loop; `if {! a | b}` negates `a`, not the pipeline.

*What would change it:* a store so large that hashing what is new each hour
is felt; a destination reached over a link slow enough that reading the copy
back costs more than trusting it.
