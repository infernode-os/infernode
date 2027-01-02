# Updates: signed, automatic, on venti

How a machine takes a signed release and runs it, and why it is built
this way. It covers the machine's side: what it is given, what it checks
and what it does. How a release comes to be made and signed is outside it.
The status table in section 10 says which parts exist today.

**The contract.** When a release is published, every machine that has
asked for updates runs it with nobody doing anything.
- Userland (any Limbo module, crypto included) takes effect without a
  reboot, in every name space on the machine, from each running
  program's next call. On Windows it takes effect at the next restart, for
  now (section 3).
- The kernel and the emulator are not updated this way: a release is `/dis`.
- A release that fails any check is not installed: the machine stays as
  it was, and says why.
- **Nothing that a file server, a store or anything on the path to them can
  do installs code on a machine**: only the keys it trusts can.

[PERSISTENCE.md](PERSISTENCE.md)'s contract stands: an update replaces
the system tree and never touches `/usr`.


## 1. What the lineage did, and what it lacked

| Source | What it did | Kept | Fixed |
|---|---|---|---|
| Plan 9 replica (`pull`, `applylog`, `updatelog`) | A server publishes a tree and a log; the client mounts the server and applies the log | Publish a tree; the client applies; `/usr` untouched | **Nothing was signed.** Changes were detected by mtime and length; the trust was an anonymous 9P connection to the distribution server |
| Inferno `install/applylog` | The same design | The same | Its manual promises an MD5 per file; none is written or checked (`appl/cmd/install/logs.b`). `copyin` truncates and overwrites in place, and a short copy only warns (`applylog.b`) |
| 9front `sysupdate` | `git/pull` over TLS, then a rebuild by hand | Refusing to pull over local work | Trust is the TLS host; commits unsigned; the rebuild is manual |
| Venti and Fossil | A write-once store whose address is a block's hash | **The store** (section 2) | SHA-1; and the client never checked what it was given (fixed: sections 7 and 11) |
| Inferno signed modules (dis(6) `SMAGIC`, sign(3)) | A per-module signature; a device holding trusted keys restricts `load` | A key given to the machine decides what runs | Per-module signing carries no version, so it cannot refuse an old release: the log does that. **Used**, section 6c |
| "Security in Plan 9" (Cox, Grosse, Pike, Presotto, Quinlan) | The auth server holds every key and runs little else; factotum never lets a secret leave; secstore holds bootstrap secrets apart | **What only stores is trusted with availability alone** (section 4) | DES; replaced by CNSA 2.0 throughout |
| Inferno's signer and countersigner (signer(8)) | An operator countersigns after checking a digest by another channel | **More than one key may be required** (section 5) | No expiry; MD5 |
| The Update Framework (from memory) | Separate keys for "these files" and "this is the newest release, as of now"; keys rotated by continuity | Those two ideas | Its JSON metadata: kept as text here |


## 2. Why venti

The release store is venti, read through vacfs(4).

| Property | What it gives |
|---|---|
| One signed root score commits to every byte | A vac root score is a Merkle root: one signature over `(score, generation, expiry)` covers the whole tree and its structure |
| Checked at every read | The client checks each block against its score, so a tampered store, remote or local, is caught each time a block is read, for the life of the machine, not once at install |
| Mirrors and caches need no trust | Every block checks itself. A store is trusted with **availability only**: it can withhold, never forge |
| An archive that stands by itself | Write-once: any release ever signed can be fetched and re-checked from its score, years later |
| Deduplication | A release costs only the blocks that changed |
| One primitive | Backup (snapshot(8)) uses the same kind of store |

**What it took, or takes, to be fit for this:**

1. **The client checks what it is given.** `Session.read` returned
   whatever bytes the server sent, and `Session.write` took the server's
   word for a block's score. A server's own hashing (ventisrv re-hashes
   on read) proves nothing to a client that cannot trust it. Done:
   `tests/venti_verify_test.b`.
2. **SHA-384 scores.** SHA-1 collisions are practical. Someone able to
   put a file into a release could make a good block and a malicious twin with
   one score, and the signature over the root would cover both. CNSA 2.0
   requires SHA-384 regardless. Done: scores are 48 bytes, the protocol
   version is `384`, and `ventisrv`'s data headers have new magic
   numbers. Interoperability with Plan 9 and 9front venti, and old SHA-1
   stores, are given up deliberately. The login profile sets an old
   store aside (kept, renamed `data.sha1`) and begins a new one, rather
   than leave `ventisrv` unable to start.

   *Not done, on purpose:* hashing a block's type with its data. With
   the client checking every block, a block's bytes are fixed by its
   score, and how a block is read comes from its parent entry, which the
   signed root covers. A server cannot make a block mean something else,
   so domain separation would add complexity (a different empty score
   for every type) and no defence.
3. **vacfs answers errors, not empty directories** (its own BUGS entry),
   and is tested against hostile stores. A `/dis` that silently appears
   empty is the wrong failure for the tree every program loads from.

**Alternatives weighed:**

| Option | Why not |
|---|---|
| Plain SHA-384 file store and a signed manifest | Checked once at install, then trusted; does nothing for backup. Simpler, but weaker exactly where venti is strong |
| gefs snapshots | gefs's block hash is not cryptographic |
| Git with signed tags (as sysupdate) | SHA-1 by default; every machine builds from source, slow on a Pi |
| TUF as specified | Its ideas are kept; its JSON format is foreign to a system whose interfaces are text |
| A signed archive per release (archfs) | Whole downloads and no deduplication. **Right for kernel and emulator images**, which are not loaded through `/dis` |


## 3. Programs that are running: change the files, not the binds

**One name space is easy.** As with contrib on Plan 9's `sources`,
someone's tree is mounted and bound into one's own name space, and what is
started there uses it: `bind -b /n/rel/dis /dis`. Nothing here is needed
for that, and it works today.

**Everyone's is the problem.** A bind changes only the name space of the
process that makes it, and of those that share it. An update has to reach
programs already running, in name spaces nobody is there to rebind. Plan
9's answer was the file server: change the files on it, and every machine
that mounts it has them. A machine's `/dis` is that here. dist(8) puts a
release into it by replacing files. It is a shell script,
`lib/sh/dist`, on commands the system has: `fs` and `sha1sum -2 384` list
a tree, `comm` compares two lists, `cp` and `mv` change the files.

- **The machine runs its own copy** of `/dis` and `/lib`, in
  `~/.infernode/usr/inferno/dist`, put over them at boot by an export
  that refuses every change (`post -r`), before anything is bound there.
  The application's own tree is never written (it may be
  signed, or read-only).
- **A program's next load is the new file**, by any name it has for it, a
  bind of the old file included. What is loaded stays loaded, and what is
  open stays open.
- **The rule everything rests on: a directory of `/dis` keeps its
  identity.** The kernel finds what is bound on a directory by the
  directory's own identity (its qid, device and type). The core
  (`/lib/sh/core`), an agent's view of `/dis` and its tools
  (`nsconstruct`), and Acme's and Xenith's unions are all binds in `/dis`.
  Give a directory a new identity and what is bound over it is uncovered,
  silently: a program has the legacy cipher suites back, and an agent
  given two tools has all of them. So **no update, file server or tool may
  replace a directory under `/dis` while programs run; it replaces files
  in it.** `tests/host/distboot_test.sh` (L) holds this.
- **It is not one step.** For the seconds the moves take, some files are
  the new release's and some the old's. Every file is written before the
  first is moved, to keep that short; a load that meets both is refused by
  Dis's type digests (below), not wrong. `mv` removes the old file and
  then renames, as Plan 9's does (stat(5): a rename onto a name in use is
  an error), so each file is for an instant not there (about 0.2 ms): a
  load that falls in it fails and says so. The commands that do the
  moving run from the other copy, so a release that changes a library
  they use does not stop them half way.

**Where a file cannot be replaced under its users**, the release goes into
the copy that is not running, and starts at the next restart. That is
Windows where the file system has no POSIX rename (`emu/Nt/devfs.c` asks for
one, on NTFS from Windows 10; not yet run on a Windows machine). The script tries it, on files made for it: a
file moved over one that is bound and open has to be what the bind then
shows, and the open one what it was. A Linux or macOS host's files do that,
and so do kfs, gefs and, since dossrv was made to, a board's FAT card.

**Tried first, and removed:** `distfs`, a server mounted by every name
space whose state said which release it served, each through a vacfs of its
own. It worked, and was the wrong piece. A small program took 50 to 94 ms
to start through it, and 1 to 3 ms from a file. It had to imitate a
directory's identity that a file system simply has. And it had to be there
before the core (then a bind over `/dis`) and after it, so the core was bound twice.

**Then written, and removed:** `dist.b`, 600 lines of Limbo that did what
the script does. What it had that the script has not, and what would bring
it back, is case 15 of [COMPOSITION-CASES.md](COMPOSITION-CASES.md).

What an installed release reaches:
- **Commands** load modules when they run, so their next run uses the
  release.
- **A running program** has the modules it loaded replaced in it by those of
  the release (relink(1), `/dev/relink`; [RELINK.md](RELINK.md) has the rules,
  and how). Every call begun after that is of the new module, whoever makes
  it; a call that waits in a function the release did not change goes on in
  the new code, so a server blocked on its next message handles that message
  with the new module; one in a function that changed finishes in the old.
  Both have the same variables. Nothing is restarted and no connection drops.
  - *Who can*: the control file opens for writing once in the life of the
    system. The login has the watcher open it before anything of the user's
    is started, or opens it and closes it where there is no watcher. What the
    watcher gives it are the modules of a release that as many keys as the
    machine asks for have signed, each named by its SHA-384.
  - *What stays in the old code*: a call in progress in a function that
    changed, until it returns, which for a server's own main loop is until it
    is restarted; a module with a variable of another type (an adt with new
    fields at its end is not one: what the program holds is made longer), one
    that other modules know by a type that changed, or one with a new variable that only
    its start sets and no `relinked`; a second emulator's programs. A module
    refused because another is still old is tried again once that one is in.
    `dist status` names what is left, and the console and `dist status` say
    that InferNode has to be restarted to have all of the release.
  - *What holds a release to it*: `relink_history_test.sh` starts the last
    release and replaces every module that differs by this one's. One that is
    refused and not listed in `tests/relink/restarts` fails the release. The
    first release with this needs one restart: what is older cannot be replaced.
  - *What it is not*: a cure for a machine already broken into. The data is
    carried over, whoever wrote it.
  - `distwatch_test.sh` H is the claim, tested: a video stream, every frame
    checked, through the release that closes a hole in the server sending it,
    the same attack before and after.
- **A program** that loaded module A from the old tree and later
  loads B from the new one may find B's interface changed. Dis's type
  digests refuse that link (`link typecheck`), so the failure is loud,
  never silent corruption, but the program fails. So a release names the
  modules whose interfaces changed, and the programs that use them are
  restarted.
- **Services that load once at start** go on with what they loaded until
  they load again. TLS's suites are the first: a record finds its suite by
  id among those its TLS has loaded, so after a reload even live
  connections run the new code from their next record
  (`tests/hotpatch_test.b`). Replaced in place, they need no reload.


## 4. What a machine trusts

| What | Trusted with |
|---|---|
| The keys in its own `keys` directory | Saying what a release is, all of them together |
| The file server that has the signed logs | Availability only |
| The venti store that has the blocks | Availability only |

The addresses and the keys are the machine's own files (dist(8)). None are
shipped: a machine is given them, or takes no releases.


## 5. From a signed release to running code

- **What is signed.** A release is a line in an auditfs(4) log, under a
  checkpoint signed by factotum:
  ```
  dist release 43 vac:<sha384 vac root>
  ```
  The archive has the release's `dis` and `list`, its files and their SHA-384
  hashes as dist(8) writes them, so the score covers both. One archived
  without its `list` is refused, until it is published again with one. The log is append-only, each line chained to the ones before, so what was
  once signed cannot be dropped, and a machine shown another history refuses
  it. Each key has a log of its own, and **every key a machine trusts must
  have signed for the same newest release**: one key is one signature, and
  a second is the two-person rule, with no code of its own. A dated line
  (`dist current`) in the same log lets `dist status` show releases being
  kept back.
- **On the machine:**
   - **The watcher** (`lib/sh/distwatch`, dist(8)) holds a long read on the
     file server's `event`, which returns when there is something
     new. **Nothing polls.** The one timer: a connection lost is dialled again
     a minute later, and the watcher looks when it connects, which shows what
     was missed. TCP's keepalive finds a connection lost without a word.
   - When the read returns the watcher, for each key it trusts:
     1. copies the key's log, into a memory file system with a size;
     2. cuts it after its last signed checkpoint (auditverify(8) passes a
        log with more after that: a running log has some, and anyone can
        add it);
     3. verifies it with `auditverify`, against the key and the head it last
        saw of that log, and goes on only if `auditverify` says the last
        signature is on the last line kept. It says how far a log is
        signed; the cut is only a guess at it, by another reader (awk), and
        where two readers differ on what a line is, a line nobody signed
        is taken for a signed one;
     4. keeps the new head, as the signature gives it.

     Then the newest release must be the same in all.
   - It mounts the release from the store by its score (vacfs), the venti
     client checking every block as it arrives, and a release with anything
     that could not be read, a directory too, refused, and so is a tree that is not
     the archive's `list`: that a release is whole does not rest on every layer
     beneath saying what it could not read. **It fetches only what it has not:** the
     tree's names must be the list's, and each file whose hash the machine does
     not hold already is fetched and held to that hash before any file that
     runs is replaced. A release that changes one file is some 300 reads of the
     store; when all of the tree was read to compare it, it was 53000, over an
     hour at 80 ms each. Then it installs it (dist(8)), and
     writes a line to the machine's own audit log, if it has one.
   - **It reports, if the server has a `report` file**: after each look, one line,
     `ok 43 running 43`, or `failed 43 running 42` and why (`retry` if the store
     did not give all of it, which is tried again). With a certificate
     in `cert` the connection is authenticated and encrypted (`dial -k`,
     `listen -k`), and the store's too: vacfs is given the connection `dial`
     made. A block needs no trust in who sends it; this is for the store, which
     can then serve its own machines and nobody else.
   - **The newest runs.** A release has the time its signer signed it, and the
     application the date it was built (its emulator's version). What was signed before the application was built is not
     installed, and a copy of it is not booted: upgrade the application and its
     own tree runs, until a release signed since. A release signed after a newer
     application is out is installed over it: signing an old tree is going back.
     One signed before a release the machine has a copy of is not installed,
     whatever became of the heads seen (a full disk, a restored backup).
   - It waits until a boot is a minute over before the first (section 6).
   - **One at a time.** A user may have several emulators on one home. The one
     that holds a loopback port boots the
     copies and watches: `listen -k` with a key made on the machine, in the file
     `lock`, which only the owner can read, and `dial -k` with the same to ask who
     has it. A port some other program has is passed over for the next, of three made
     from the key; with none to be had the console says that nothing is watched for.
     `listen` hangs up on callers that show no key, and has few at a time; the others run from the copy it runs, and wait in a
     read for it to end. One that starts while it is still starting (the file
     `starting`) waits to see which copy that is, two minutes at most.
   - **Rollback** is the owner installing an earlier release by hand, or
     every signer signing for it again.


## 5a. Replacing a key

`lib/sh/distwatch`, `distwatch_test.sh` (K).

**What has to work.** A key is retired, lost or stolen, and every machine goes
on to its replacement with nobody at it. One key, whoever has it, changes
nothing: a key that could replace the other alone would be the only key.

**One more key, and one rule.** A machine also holds the public half of a
**recovery key**. It never signs a release. The rule: **a change of keys needs as many signatures as a
release does, from any of the keys the machine holds.** With two release keys and
a recovery key that is two of the three:

| What happened | Who signs the change | What the holder of the bad key can do |
|---|---|---|
| A key is retired | Both release keys | |
| A release key is lost | The other, and the recovery key | |
| A release key is stolen | The other, and the recovery key | Nothing alone: no release, no change of keys |
| The recovery key is lost or stolen | Both release keys | Nothing alone |
| Two are lost | Nobody: each machine is given the new keys by hand | |
| Two are stolen | Nobody safely | Everything: they can release |

**How it is said.** As a release is: a line in each signer's own log, under its
next checkpoint.

    dist keys 2 key1=<sha384> key3=<sha384> recovery=<sha384>

It is the whole new set, not a change to the old one, by the SHA-384 of each
public half; a name that begins `recovery` signs no releases. The public halves
are served beside the logs, as `keys/<sha384>`, and are what their hashes say or
are refused. A new key has a name no key has had. One key under two names is
refused, in a change and in the first set: it would be one signature counted twice.

**The number makes it a chain.** A machine holding set 1 takes only a line
numbered 2, signed by enough of set 1; then only a line 3, signed by enough of
set 2. So a machine that was off for a year walks every step, an old line cannot be
played again, and a retired key's signature counts for nothing once the machine
is past it. The logs of retired keys stay on the server for those behind. A
signer's last line for a number is its word on it, so a mistake no other key
has signed is put right by signing again; a number that has been taken is not
signed again, or machines still behind would find the signers disagreeing.

**On the machine** (`distwatch`, before it looks for a release): of the logs it
verifies already, take the lines numbered one more than its own set; if enough
agree, fetch the public halves, check them, and write the set to a directory of
its own, `keys.2`, whose last file, `set`, has the hashes. The set in use is the
highest whose files are what its `set` says, so a power cut leaves the old set or
the new. Then look again, for the set after. `keys` is set 1. A
recovery log that is absent or refused holds up nothing: only the logs of
release keys are needed for a release.

**The order of work**, so that no machine is held up: make the new key; sign the
newest release with it too; then sign the change with the others.

**What building it found.** The two-key part of `distwatch_test.sh` had used one
key under two names: the signers' factotums, in one emulator, shared the name
`#sfactotum`, and the last had it. The rule against it came from that.

**What it does not cover.** A server that hides a change from a machine keeps
it on the old set. Whoever holds that server and also comes to have enough
of the old keys, even at different times, can release to that machine. The dates in
`dist status` and the machine's own report show it is behind. Programs with the
owner's rights on the machine can edit its keys (section 8).


**Pausing.** `dist pause` (a file, `paused`) has new releases held back and what
runs go on; it is not taking `on` away, which would put the machine back on the
tree it was shipped with at the next start. `resume` has the watcher look again.
Settings' Updates panel is these, `dist status` and `enrol`.

## 5b. Enrolling a machine

A machine that takes releases needs three things: where they come from, a
certificate the servers know it by, and the public keys it is to trust.
`sh /lib/sh/enrol server code` gets them, from a code a person was given
(dist(8)). It is a script over commands there were:

- **The code is an account of `logind(8)`'s**, name and password in one. What is
  typed proves itself to the server and the server to it (login(6)); it does not
  cross the wire, so a false server learns nothing and is found out, and a guess
  is one try, counted. The machine makes its own key: no copy of it is
  anywhere else, and a lost certificate is replaced, not restored.
- **The keys to trust come with InferNode**, in `/lib/dist/keys`, as SHA-384
  hashes. The server hands over the public halves and cannot choose them: whoever
  breaks into it can enrol machines and keep releases back, and cannot have a
  program run. A set already on the machine is left, as it may be a later one.
- **Nothing half done.** The directory is seen to be writable before the code is
  spent; the certificate is kept the moment it is had, so that a connection lost
  after it costs no second code; the file that asks for releases is written last,
  and a certificate in use is replaced last.
- **Renewal** is the same script, by the watcher: with less than half a year to go
  on its certificate, it reads a code from the server over the connection it has.
  The machine decides, from its own certificate: a server that counted what it had
  given would believe a renewal the machine never finished.

`tests/host/enrol_test.sh` has each of these fail as well as work.

## 6. Boot, and the local store

- **Boot reads local files.** `lib/sh/distboot`, run by the login profile
  and by `osinit` on a board, asks `lib/sh/dist` which copy to boot and
  puts it over `/dis` and `/lib`, read-only (`post -r`, as every tree is lent to be
  read). No venti, no network. If it cannot, it says so and the
  application's own tree runs. It does nothing on a machine that has not
  asked for updates. On a board the drivers compiled into the kernel
  (`etherusb`, `kbdusb`, `touch` and the like) are loaded by the kernel's
  own root, `#/`: a release has none of them.
- **Every file is checked at every boot** against the copy's list of
  SHA-384 hashes, and a file the list does not have refuses the copy too.
  2,100 files add under a second on a PC. The list says a copy is whole; it
  is not signed; the modules are (section 6c).
- **Two copies.** As a boot ends, the release it ran is put in the other
  copy; an install then changes the running one alone. Where files cannot be
  replaced under their users (section 3) a release goes in the copy that is
  not running, nothing is put under running programs, and the one before it
  stays, to fall back to. A new release becomes the one to fall back to when
  a boot of it completes. It has three boots to do that, so a power cut in
  one does not condemn it; then it is given up. With neither copy whole,
  the tree shipped is used.
- **A power cut anywhere** leaves one whole release to boot
  (`tests/host/dist_cuts.py`): killed at random moments, one release
  exactly every time; and with half the files the interrupted step had
  written then lost or cut short, as a disk may, the last release that
  booted or the new one.
- **Nothing is forced to the disk.** No command here does that, nor any of
  Plan 9's: its file servers write what they hold every few seconds, and
  its safety is in the copy not lately touched (venti's blocks, the
  dump). So the copy to fall back to is made when a boot ends, and not
  when a release is installed: made just before the running one was
  changed, one power cut could take both, and in trials did, one in six.
  What is left: a release installed within half a minute of a boot's end,
  and the power gone then, may leave neither, and the tree shipped boots.
  The watcher waits a minute. A cut soon after an install may boot
  the release before it, so the watcher compares at boot.
- **A full disk** refuses the release and leaves the running files alone.
- **The update machinery updates itself**: the commands it uses are in
  `/dis` and its scripts in `/lib`. What chooses the copy to boot is the
  installed one (section 6a), so a release cannot break the way back.
- **The local store is not compacted.** Nothing yet reclaims room in one.

## 6a. `/lib`

This is about `/lib`; the rest of what a release has is section 6b. `/dis` and `/lib` are programs, and the scripts, certificates,
agent prompts and security rules they run by. `/lib` is system content by
the persistence contract (PERSISTENCE.md), with the machine's own files
bound over parts of it from `~/.infernode` (on a board, from its owner's
home). The two are one copy, with one list, checked and installed
together.

**The order is what matters.** Each way of joining a release's `/lib` to a
machine's was tried under the real login profile:

| Way | Machine's own files | The release's changes |
|---|---|---|
| Release bound over `/lib` after the user's layers | **Lost from view** | Seen |
| **Release bound first, the user's layers over it** (what is done) | Kept, across a live switch too | Seen |

What is left over from that, and what is done about each:

- **A user's own copy of a security rule** (`veltro/nsaudit`, `sh/core`)
  would hide the release's. It is the user's machine, so it is left, and
  said at each boot.
- **What a machine keeps in the `/lib` it was shipped with**: `ndb/local`,
  dictionaries, fetched speech models, saved compositions. Those
  directories, named in `distboot`, are bound after the release's: the
  release's file is first where both have one, the machine's is still
  seen, and a new one is made where they were. Models can be gigabytes,
  so they are not copied or checked at boot. All of `/lib` is not done so:
  a certificate a release has withdrawn would still be trusted.
- **Anything else added to it by hand** (a site's CA) is no longer seen. The first
  release says what there was, and dist(8) where it belongs. An edited
  file cannot be told from one a release changed, and is not said.
- **The core's record** (`/lib/sh/core`) comes with the pieces it names, so
  a release may now rename one. It is held to its own record as it is
  installed.
- **A mount point the profile makes in `/lib`** cannot be made in a tree that
  is read-only: `lib/keyring` is in the source for that. One added to the profile
  has to be too.

The login profile and `distboot start` run before a release is there, and
stay the installed ones on a host; a change to them comes with a new
application. On a board `osinit` runs `distboot`, and the profile is the
release's. So **what is in the state directory has to be read by the
`dist` of one release and written by another's**: change its form with
care.


## 6b. What a release has

`/lib/dist/parts` accounts for every directory InferNode is shipped as: a part of
every release, or `not` and why. `dist_parts_test.sh` holds it to what
`release.yml` ships, and holds an old machine that has taken a release to a
fresh install, file by file.

| | |
|---|---|
| In | `dis`, `lib`, `acme` and `xenith` (programs of their own), `icons` (a program naming one that is not there fails), `man`, `module`, `mnt` (mount points) |
| Not | `usr`, `services` (the wiki's pages), `locale` (the time zone): the machine's own, which a release over them would hide |
| Not | `fonts`: 66 MB, kept twice, that hardly ever change. A new one goes in `/lib` |
| Cannot be | The emulator, or a board's kernel. A fault there is mended by installing InferNode again |

- **The parts are those the signed list names**, not those the machine's own copy of
  the file does: a machine that knew only its own would refuse the first
  release with one more.
- **`/mnt` is never copied from a machine.** Whatever is mounted there, factotum
  among it, would be. A release's mount points that are missing are made as empty
  directories, as the login profile makes them. A bind of the release's `mnt`
  behind the machine's was tried: every name in `/mnt` was then listed twice.
- **A copy that cannot be checked is not a bad copy.** With the disk full, the list
  made of it at boot is cut short: a copy half put is removed to make room, and one
  that still cannot be checked is not run that time, and kept. (It was thrown away.) An
  install that fills the disk removes what it had put.
- **A signed list cannot name a directory that is the machine's**: `usr`, `tmp`,
  `dev` and their like are refused by name, as a mistake in signing would hide the
  user's files.
- **A part that a later release has not** is left in the copy until the next start,
  which does not put it in place: programs may have it over their own.

## 6c. Signed modules

A release's list says what was installed. It does not say what may be loaded:
a program could be put on a running machine beside the release, or a module
altered after the boot had checked it. So each module of a release is signed
too, and the system loads no other.

- **What signs.** Inferno's own sign(3) and dis(6) format, with SHA-384 and
  ML-DSA-87. `auth/dissign` signs with the key in factotum that signs the log.
- **One key for the modules, all of them for the release.** The key that
  publishes signs each module; the others compare the release with what they
  built, without the signatures, and sign the release. A module carries one
  signature, and a release still needs every key.
- **Unchanged modules keep their signature** (`dissign -p`). ML-DSA's
  signatures are randomised, so signing everything again would make every
  module a new file: each machine would fetch and replace all of them at
  each release.
- **The keys are set once.** The first program of the system opens
  `#Σ/signerkey`, so every process shares one set. `distboot start` writes the
  copy's keys and locks the set, before anything of the release runs.
- **At an install** a machine held to signatures refuses a release that has a
  module none of its keys signed, before it changes anything.
- **Turning it off** is for who owns the machine, and takes effect at the next
  start: Settings asks for the password, and the security key if the account
  has one. Each start says that it is off.

- **Other developers** (`appl/lib/developers.b`; Settings, Trusted Developers).
  The owner can trust more keys than the release's: a friend's, or their own, to
  run what they compile. The keys are in the owner's secstore, and adding or
  removing one takes the password, and the security key if the account has one.
  The start locks the set before anything else runs, having told sign(3) the
  SHA-384 of each key that may still come; the login adds those from secstore.
  A script between the two, the user's own profile among them, can add no other.
  Such a key approves no release, takes the name of none of the release's keys,
  and is not in `dist/keys`, which is for those who approve releases.

What it costs: a program compiled on the machine does not run, and `js -J`
falls back to its interpreter, since its compiler makes modules nobody signed.
Pages are interpreted in any case. A check takes 0.10 to 0.15 ms a module on
an Apple M-series Mac; a login loads 58.

What it does not do. It is about Dis modules: a shell script is not one, and a
signed sh(1) runs any. A signature has no name or version in it: an older
module of a release's, or another's, passes for one put in its place while
the system runs, and the next start, which holds the copy to its list, does
not run it. A developer who is trusted is trusted with everything: their
programs are not confined, and one could stand in for a program of the
release's until the next start. And see section 8, its last rows.

## 7. What building it found

Each is fixed, with a test that fails without the fix.

| Found | Where | Effect before the fix |
|---|---|---|
| The venti client took any bytes for a score, and the server's word for a written block's score | `appl/lib/venti.b` | A store, mirror or anything on the path chose what `vacfs` and `vacget` served |
| A navigator's error dropped by `Navigator.readdir` | `appl/lib/styxservers.b` | Any styxservers directory that could not be read was listed as empty: vacfs's "directories appear empty", and every other server's real errors |
| vacfs answered a directory read only with entries newly read | `appl/cmd/vacfs.b` | `ls` of any large vac directory lost the entry at each 9P reply's end (`export.dis` and `lib/inflate.dis` from `/dis`) |
| A read answered with one block at most | `appl/lib/vac.b` | The module loader reads a file in one read: every module over 8K failed to load from vacfs |
| `ventisrv` started in the background with no sign of being ready | boot | Boot raced it; `-b` returns once it answers |
| A release's directories had qids of their own, and the core was bound only over the base tree's | `distfs`, since removed | A boot from a release and a live switch each gave programs the legacy TLS pieces back, and a switch gave a confined agent every tool |

| The watcher cut a log at what awk took for a checkpoint, and asked `auditverify` only whether the chain held | `lib/sh/distwatch` | A tab in a record nobody signed made awk see a checkpoint: a file server, or anything on the path, could add a release or a change of keys to a true log |
| A directory `fs` could not list was only said on its standard error | `lib/sh/dist` | A store that refused a directory's block had the release installed without its files |
| The lock's holder gave its secret to whoever connected; then, with an exchange written for it, had no end to the callers it kept, and ports anyone could work out. It is listen(1)'s and dial(1)'s own authentication now | `lib/sh/dist` | Any program of the host could hold the lock and stop updates, or fill the emulator with calls that said nothing |
| An error with no text was no error | `appl/lib/venti.b`, `appl/cmd/vacfs.b` | A store that refused a block and gave no reason had the directory listed without it, and a signed release installed with parts cut out |
| A store that kept its connection and stopped answering was waited for for ever | `appl/lib/venti.b`, `appl/cmd/vacfs.b` | A machine stopped getting releases, and said nothing; now a block has about a minute, then the connection is hung up and dialled again |
| Numbers in a vac archive used before they were looked at | `appl/lib/vac.b`, `appl/lib/venti.b`, `appl/cmd/vacfs.b` | An archive made to do it ended vacfs's server with its mount still there, and what used the mount waited for ever |
| A client killed for what it asked kept its place | `appl/cmd/ventisrv.b` | 64 of them and the store took nobody |
| A pipeline whose first command ends while the words of the next are made was waited for for ever: `` a \| b `{c} `` | `appl/cmd/sh/sh.b` | The shell was told `a` had ended as it waited for `c`, and dropped it: any script could stop there, the watcher among them |

The tests: `tests/venti_verify_test.b`, `tests/vac_hostile_test.b`,
`tests/host/venti_roundtrip_test.sh`, `tests/host/ventisrv_clients_test.sh`,
`tests/host/distwatch_test.sh`,
`tests/host/vacfs_gone_test.sh`, `tests/host/distboot_test.sh`. In the
last, the releases are copies of the built `/dis` archived in a real
`ventisrv` and installed from it.

## 8. Attacks and failures

| Attacker or failure | Attack | Defence | State |
|---|---|---|---|
| A server, a mirror, anything on the path | Forged blocks | The client checks each block against its score | **Done** (`venti_verify_test.b`) |
| Whoever can put a file in a release | Two blocks with one SHA-1 | SHA-384 scores | **Done** (`venti_roundtrip_test.sh`, `venti_verify_test.b`) |
| Anyone | Replays an old signed release | Each key's log must hold what was last seen of it | **Done** (`distwatch_test.sh`). At a machine's first sight of a key, nothing from before its application was built |
| The file server | Withholds updates | It can. `dist status` says when each key last signed | **Done** (`distwatch_test.sh`) |
| Another program or user of the host | Takes the port the machine's emulators agree by, or calls it without end, and updates stop | It has not the key, and is passed over or hung up on; with all three ports taken the console says so. One that calls without end while a second emulator starts can have that one think the port a stranger's. Then two have the copies at once, and may both change them: a copy can be left under the other release's name, or the one that is running emptied, so that programs do not start until a restart, when each copy is held to its list. Neither ever holds what was not signed for, or shipped | **Done** (`distwatch_test.sh` L); the last accepted |
| The file server | Announces without end, to keep machines busy | A rest of a minute after each look; what is announced meanwhile is one look | **Done** (`distwatch_test.sh` E) |
| Anyone who can reach the store | Fetches, or ties it up | With certificates, `listen -k` stands before it: a stranger is refused before `ventisrv` reads a byte of theirs | **Done** (`distwatch_test.sh` C) |
| A store, or anything on the path | Messages that are none | An error, whatever the bytes | **Done** (`venti_verify_test.b` Messages; one kind was an exception) |
| A store, or anything on the path | Refuses parts of a release, saying so or not | Not installed unless the tree is the list signed with it | **Done** (`distwatch_test.sh` A, `vacfs_gone_test.sh`) |
| The file server | A log edited, another key's, none, one without end; a line no signature covers; a store without the release | Refused, saying why, the machine left as it was; the next true log is taken | **Done** (`distwatch_test.sh`, `auditverify_test.b`) |
| Whoever has one key of several | Releases alone, or replaces the others with their own | Every key must sign a release, and a change of keys needs as many signatures (section 5a) | **Done** (`distwatch_test.sh`) |
| Whoever has every key a machine trusts | Releases anything | None: that is what the keys mean | Accepted |
| A hostile archive | Blocks made to exploit vacfs | Only a signed release is mounted | Partly: vacfs is not fuzzed yet |
| Anyone | A block read as another type | Not a threat once every block is checked: a block's meaning comes from its parent, which the signed root covers | **Closed** without code (section 2) |
| A local process | Writes the copies, edits the trusted keys | `/dis` is read-only in every name space; the copies are the owner's files, as the application's are. The list checked at boot is not signed. An attacker who can replace the emulator binary on the host is beyond this design | Partly accepted |
| Whoever guesses or steals a code | A certificate, so releases, and no say in what runs elsewhere | `logind(8)`'s count of failures; a server can take each code once, and then its owner's use is refused and seen | **Done** (`enrol_test.sh`) |
| The server a machine is enrolled at | Its own keys in place of the release keys | Held to the hashes in `/lib/dist/keys` | **Done** (`enrol_test.sh`) |
| Venti unreachable or stalled | `/dis` appears empty, or every load waits for ever | Nothing that runs reads venti: only an install does, and one cut short changes nothing. vacfs answers errors | **Done** (`vacfs_gone_test.sh`, `distboot_test.sh`) |
| A bad release | Machines fail to boot | A/B fallback | **Done** (`distboot_test.sh`) |
| An interface change | Running programs fail their link check | Loud, never silent; those programs are restarted | By hand |
| A switch of release | What confines a program is a bind over `/dis`, and the switch uncovers it | Files are replaced, never directories; the release is put over `/dis` before anything is bound there; the core is `/dis/lib/crypt` as built, with nothing bound | **Done** (`distboot_test.sh`) |
| A release without a piece the core names | An empty core: no TLS on the machine, updates included | Not installed, and not booted | **Done** (`distboot_test.sh`) |
| A program on a running machine | Loads a module of its own, or alters one of the release's on the disk | Refused: no release key signed it (section 6c). **Done** (`sign_test.sh`, `dist_strict_test.sh`) |
| The same, or a script, before the login | Adds a key of its own, while the developers' are still to come | Refused: the set is locked at the start but for the keys whose SHA-384 it was told | **Done** (`sign_test.sh`, `dist_strict_test.sh`) |
| A developer the owner trusts | Signs a release, or has a key with a release key's name | A release needs its own keys on every module; the name is refused, in Settings and by sign(3) | **Done** (`dist_strict_test.sh`, `sign_test.sh`) |
| A script run as the host owner | Writes `unsigned`, or a line in `developers`, for the next start | Not stopped. That start says strict mode is off, or names the developer, and the login says the owner did not trust them (`dist_strict_test.sh`) | Accepted: it could change the start-up files too |
| Someone who can write the disk while the system is off | Changes the start-up scripts, the keys or the emulator | Not stopped: what would refuse it is on that disk. A machine that verifies its own start (secure boot) is needed |

**Accepted costs:** twice what a release has on the disk (some 35 MB each), the check at
boot, and files that venti has checked once, when installed, and the list
checks at each boot, rather than venti at each read.


## 9. What is deliberately not done

- **No polling.** Every wait is a long read on an `event` file; only a lost
  connection is dialled again on a timer.
- **No sign(3) device.** With a `/dis` checked at boot and bound
  read-only, the name space decides what can be loaded. sign(3)
  adds value only where a process can write somewhere it can also load
  from: a threat model to name before writing kernel code.
- **No update agent with a protocol of its own.** Releases are files,
  served over 9P, mounted.


## 10. Status

| Piece | State |
|---|---|
| Venti client checks every block, read and written | **Done**: `appl/lib/venti.b`, `tests/venti_verify_test.b` |
| Live crypto modules replaced under running TLS | **Shown** in one name space: `tests/hotpatch_test.b` |
| SHA-384 venti; old stores set aside at login | **Done**: `module/venti.m`, `appl/lib/venti.b`, `appl/cmd/ventisrv.b`, `lib/sh/profile`, `tests/host/venti_roundtrip_test.sh` |
| vacfs: errors not empty listings (styxservers), whole listings, whole reads | **Done**: `appl/lib/styxservers.b`, `appl/cmd/vacfs.b`, `appl/lib/vac.b`; `tests/host/vacfs_gone_test.sh`. Not fuzzed yet |
| Releases put into a running machine, and boot with a copy to fall back to | **Done**: `lib/sh/dist` and `lib/sh/distboot`, dist(8) (nothing unless asked for); `tests/host/distboot_test.sh`, and `dist_board.py` for a board (QEMU). Not yet tried on Windows |
| A release's modules put under the programs that run | **Done**: relink(1), `libinterp/relink.c`, `lib/sh/distwatch`; `relink_test.sh`, `distwatch_test.sh` (H, G), `relink_board.py` and `dist_board.py` for a board (QEMU). On a Raspberry Pi 5, a server's flaw mended under a video stream: 5179 frames checked, none late. Not yet on Windows |
| `/lib` in a release, with the machine's own files kept | **Done**: `lib/sh/dist`, `lib/sh/distboot`; `distboot_test.sh` (L, M, P), `dist_board.py`; section 6a |
| The list signed with the release, and what is installed held to it | **Done**: `lib/sh/dist`, `distwatch_test.sh` (A). Boot holds a copy to its list, and not the list to a signature |
| The application upgraded: its own tree runs, not an older copy | **Done**: `lib/sh/dist`, `distwatch_test.sh` (U) |
| What became of each release, written to the server's `report` file | **Done**: `lib/sh/distwatch`, `distwatch_test.sh` (E, C) |
| Releases signed in an auditfs log; the watcher; any number of keys, all to agree | **Done**: `lib/sh/distwatch`, dist(8), `tests/host/distwatch_test.sh`; off until a machine is given an address and a key. Run in the hosted emulator on Linux, on the native kernel in QEMU (`dist_board.py`), and on a Raspberry Pi 5 (two releases, installs cut by a reset, a damaged copy, a release short of a file); not yet on Windows |
| Replacing a lost or stolen key | **Done**: `lib/sh/distwatch`, `distwatch_test.sh` (K); section 5a |
| `tls.b` reload on the watcher's event, keeping suites in use | Not done |
| Modules signed, and only those loaded | **Done**: sign(3) (`emu/port/devsign.c`, `os/port/devsign.c`), `auth/dissign`, `lib/sh/dist`, `lib/sh/distboot`; `tests/host/sign_test.sh`, `dist_strict_test.sh`, `settings_strict_test.sh`, and `sign_board.py` for a board (QEMU). Not yet on a real board; section 6c |
| A panel in `wm/settings` | **Done**: `appl/wm/settings.b`, `tests/host/settings_updates_test.sh` |
| A machine enrolled from a code | **Done**: `lib/sh/enrol`, `tests/host/enrol_test.sh`; section 5b |
