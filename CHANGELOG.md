# Changelog

All notable changes to InferNode are documented in this file.

## [Unreleased]

### Security

- **A file opened into a variable another process reads could be freed
  twice.** `g = sys->open(...)` gives the builtin the variable itself as
  the place for its result. `open`, `create` and `fildes` destroyed the
  old value before taking it out of the variable, `pipe` did the same to
  the caller's array, and `dial`, `announce` and `listen` to the
  Connection's two files. Dropping the last reference to a file closes
  it with the VM let go, so another process of the program that copied
  the variable just then held a reference to a cell freed a moment
  later: a `ref Sys->FD` that named whatever was allocated there next,
  and a second free when the copy was dropped (`panic: alloc:D2B`). Any
  program could do it to its own emulator, a confined one too. The old
  value is now taken out first, as the Draw builtins do, in the hosted
  and the native kernel (the native one by reading: not run);
  `Loader->newmod` does the same for the module it replaces.
  `tests/sysret_race_test.b`.
- **A `cpu` session lends the node few of the viewer's devices.** `cpu`
  and `rcmd` exported all of `/dev` by default: a node could copy the
  viewer's screen, read keys typed to other programs, read the snarf
  buffer and halt the machine through `/dev/sysctl`. A default session now
  has the console, a few files to be read, and the screen with its pointer
  and keyboard only while nothing else is drawing on it. A graphical
  program run from a window of a desktop needs `-e`, as
  `docs/REMOTE-DESKTOP.md` 3b has it; so does one that used another
  device, such as `/dev/audio` or `/dev/snarf` (#1356).
- **Asking for a lease, a native machine answers for no address but its
  own.** Until DHCP answered it replied to pings and reset connections sent
  to its neighbours' addresses (#1237).
- **Text in a font without a glyph for it is not measured past its end.**
  `libdraw` read on past the runes, over the kernel's stack on a board's
  login screen (#1488); and `libmemdraw` read and wrote up to three bytes
  past an image of less than four bytes a pixel (#1357).
- **An agent's name space holds what it was given and nothing under
  it.** A confined agent's, tool call's or subagent's name space was
  made by hiding: every mount of the name space it began from stayed in
  its table beneath the shadows that hid it, and an `unmount` showed it
  again (the network to a tool call given none; on a board the card's
  `/usr`, which `none` could write, and the whole card under `/n`).
  Once the view is made and the process is `none`, the view is now
  exported by a process that is `none` and the process takes a new
  name space whose root is that export and whose mount table is empty:
  there is nothing to unmount. What it binds afterwards (a fetch tool's
  legacy pieces, a subagent's view) is in its own table. Each file
  operation of a confined process crosses one more 9P connection
  (#1485).
- **Agents run as `none`.** A confined agent, each of its tool calls and
  every subagent ran as the session's owner, so the name space alone
  had to keep it from changing files it was only lent to read, with a
  read-only flag on its binds that was lost three ways (#1392, #1472).
  They now run as user `none` (`/dev/user`, set once the name space is
  made, one way), and what an agent may change is what a file server
  gives it. A granted folder's writes are staged as before; the
  scratch directory and the task, memory, todo and plan tools' own
  state are served to it; what it is lent to read (`/dis`, `/lib` with
  the user's own prompts in it, a folder granted read-only) comes from
  read-only exports, which refuse every change whoever asks and
  whatever is bound or mounted beneath them. Behind them, where the
  file store checks users (a POSIX host), the owner's files refuse
  `none` by their permissions; a Windows host, a FAT card and a memory
  file system hold `none` to nothing, so nothing rests on that alone. An
  agent's name space has `/dev/user`, which reads `none`. A command an
  agent runs can no longer make files in `/tmp` itself: its workspace
  is `/tmp/veltro/scratch`. Directories under `/tmp/veltro` and
  `/tmp/.veltro-ns` left 0700 by an earlier version are opened to
  `none` at the next start. The read-only bind flag is no longer used
  by the agent harness (#1475).
- **On a board the system's files cannot be changed from a session.** A
  board's `/dis`, `/lib`, `/fonts`, `/icons`, `/acme` and `/xenith` come
  from its card, which is FAT: it has no owners, so its file server
  refused nobody, and any program a session ran could overwrite or remove
  the system's programs. Boot now binds those trees from a read-only
  export of the card (`/n/dos.ro`; of a `net` or `gefs` root too, whose
  server knows only the user boot mounted it as): a create, a write, a
  truncate, a remove or a rename under them is refused, whoever asks. An update is
  written to the card itself, `/n/dos/dis` and `/n/dos/lib` (from the
  console, `disk/gefsroot`, or another computer), and `usr/` is written as
  before. What a session keeps of its own over `/lib` (the model's
  settings, the theme, the agent prompts Settings edits, Matrix's pinned
  compositions) is now in the owner's `lib` on the card's `usr/`
  (`/usr/inferno/lib`), as a hosted machine keeps it in `~/.infernode/lib`;
  the card's own copies are no longer changed. A remote `cpu` session has
  neither `/n/dos` nor `/n/dos.ro`.
- **The host owner can stop any process.** A process that had become
  another user (one that wrote `none` to `/dev/user`) could not be killed
  by the machine's owner through `/prog/n/ctl`, and could keep it so by
  changing the mode of its files. The host owner now opens any process's
  files as their owner, on the emulator and the native kernel; another
  user is refused as before (prog(3)).
- **`bind -R` and `mount -R` are gone**, and with them the `R` of a
  name space file (namespace(6)) and `Sys->MREADONLY`: there is no
  read-only bind or mount, as Inferno and Plan 9 have none. The flag
  was this system's own (0.4.0), kept in the kernel's mount table, and
  was lost beneath mount points and unions (#1392, #1472). A bind or
  mount with it is now a usage error at the shell and `bad arg in
  system call` from the kernel, on the emulator and on a board. To
  offer a tree that cannot be changed, export it read-only and mount
  that: `post -r name dir &` then `mount -A '#sname/fs' there`
  (post(1)), or `Sys->EXPREADONLY` from Limbo (sys-export(2)); the
  export refuses every change, at any depth, whoever asks. To keep a
  program from changing your files, run it as another user (`none`),
  as a confined agent is. What used the flag has changed with it: the fonts
  rcpu lends a 9front program, what Charon's launcher
  (`/lib/charon/confine`) lends to be read, and what a page's script
  realm may read each come from a read-only export (#1475).

- **CNSA 2.0 by construction of the name space, on every machine by
  default.** The cryptography a program can use is the set of pieces its
  name space holds, and the directories a protocol loads them from
  (`/dis/lib/crypt`) hold CNSA 2.0's set alone as built: the core, which
  `/lib/sh/core` records. Nothing is bound at startup, so every program,
  from a machine's first process, speaks CNSA 2.0, and `/prog/n/ns` and
  security-check(8) show which programs have more. This
  replaces the CNSA mode flag, which made CNSA optional and is removed:
  `CNSAMODE`, `CNSATLS`, `/env/cnsamode`, `/env/cnsatls`, a board's
  `/n/dos/cnsamode`, the native kernel's `cnsamode on`,
  `Keyring->cnsamode`, login(2)'s `cnsamode`, `Tlssig->CNSA`,
  `Tlssuite->CNSA` and `X509->Usage_CNSA` are gone, and the phone apps no
  longer set `CNSAMODE`. This replaces the CNSA mode entries below.
  - InferNode's own protocols have one form, the one the mode chose.
    `Keyring->auth` is version 3: ML-KEM-1024 beside a Diffie-Hellman
    group of 3072 bits or more, ML-DSA-87 keys and certificates over
    SHA-384 or SHA-512, the exchange signed over SHA-384. login(6) has one
    suite (AES-256-GCM, SHA-384, ML-KEM-1024). `createsignerkey` makes
    ML-DSA-87 with a 3072-bit group and nothing else (`-c` is taken and
    changes nothing; another `-a`, and `-b`, are refused). secstore
    speaks version 6.
  - TLS speaks what its name space holds. `/dis/lib/crypt/group`, `sig`
    and `suite` hold CNSA 2.0's pieces alone (SecP384r1MLKEM1024; ECDSA
    P-384 and RSA-3072 with SHA-384/512; `TLS_AES_256_GCM_SHA384`), and
    `/dis/lib/crypt/proto` (the foreign protocols) nothing. Every other
    piece, the foreign protocols' among them (dp9ik, TLS-PSK, sdg), is in
    a tree of its own, `/dis/legacy/crypt`, which no protocol loads from.
    A program with nothing bound speaks the core's TLS: on a board that
    is factotum, the radios and the desktop, from boot.
  - Programs that must reach peers that have not moved are exceptions:
    each binds the legacy tree's directories after the core's in a name
    space of its own with legacy(2) (`bind -a /dis/legacy/crypt/group
    /dis/lib/crypt/group`, and so on, which its `/prog/n/ns` shows), and
    `/lib/sh/core` lists them with their reasons (webfs, the agents'
    fetch tools, webget's https, llmsrv, mc9p, mailconn (every mail program), slack9p,
    wallet9p, OAuth, git, speechmodel, rcpu, rimport, factotum's p9any,
    brick). They reach
    public servers as before, the hybrid first where offered.
    `tests/host/crypto_state_test.sh` holds the list to the code and to a
    booted machine.
  - A confined program (an agent, a tool call) cannot leave the core:
    `/dis/legacy` is not in its name space, so an unmount shows the
    directories as built and `Legacy->bind` fails, saying the legacy
    pieces are not there. A tool given the network (the fetch tools, git)
    is given `/dis/legacy` with it, read-only.
  - **For a tree built before this.** Its legacy pieces are in
    `dis/lib/crypt`; `mk install` (and `hooks/post-merge`) takes them out,
    and `tools/verify-dis-build.sh` fails while one is left. A program
    of your own that needs a legacy piece calls `Legacy->bind`; a script
    binds the four directories itself.
  - **What must be done again.** A node of authentication version 2 is
    refused: update both ends. A key file that is not ML-DSA-87 over a
    3072-bit group (Ed25519, RSA, or ML-DSA-87 made outside the mode with
    2048 bits) is refused: make the signer's key again with
    `createsignerkey` and the users' with `getauthinfo`. A login client
    or signer of the ChaCha20 suite is refused: update it. An account
    whose secret is of the old form (SHA-256) is refused: set it again
    with `changelogin` (or `passwd` with the old password). A secstore
    account at version 3 or 1 (made by InferNode 0.10 or older, and not
    unlocked since with 0.11 or 0.12) is refused and left as it is:
    unlock it once with 0.12.1, which moves it; one at version 4 is still
    moved at its next unlock. An httpd
    `pbkdf2-sha256` password line is left out: make it again with
    `svc/httpd/passwd`.
  - **Found by running two nodes, boards and the exceptions in the
    core**, and fixed:
    - The core was first a view bound over directories that held every
      piece, which a confined program could unmount (and which was
      writable from any process until its binds were made read-only).
      The legacy pieces now have a tree of their own and nothing is
      bound. The core's directories are as writable as the rest of
      `/dis` to a session's own programs on a hosted machine, and
      read-only to a confined one.
    - The native kernel refused every read-only bind (its mount-flag mask
      left out `MREADONLY`), so a Raspberry Pi booted from its card had
      no core while the core was bound at boot.
    - Every mail program but mail9p had no exception (`sendmail`, the
      agents' email source, Xenith's and Acme's readers), and mail9p's,
      taken in its serve loop, forked its name space, so a factotum
      started after it was not seen. mailconn(2) is now the exception for
      every mail program, mail9p included.
    - webclient(2) loaded TLS at the first https request, in the caller's
      process, so exceptions that load it in a helper (factotum's OAuth
      refresh, webget, the fetch tools) spoke the core. It now loads TLS
      at init.
    - git(2)'s exception forked its caller's name space, so git/fs's
      `/mnt/git` mount was lost. It now loads its web client in a helper.
    - serve-profile (the headless gateway) never ran the core. Now it
      does.
    - security-check(8) has `CRYPTO-PROCS`, every process of a running
      machine against the record.
    - A TLS refusal names its alert and says what the name space offered.
    - auth(2)'s server tells the client why it refused the confirmation.
  - **Upgrading.** A node of an earlier release in its CNSA mode is refused
    as well: it performs the same exchange, but sends version 2. Both ends
    of every link are upgraded together. Key files from before this
    release are refused even where the signer's key is ML-DSA-87, because
    their group is 2048 bits.
  - What the name space does not govern: Keyring's primitives, which any
    program can call (the calls of those that are not CNSA's are listed in
    `tests/host/crypto_state/primitives`); the radios' ciphers; the random
    generator and devssl's algorithms, fixed in C. See legacy(2), tls(2)
    and `docs/compliance/CNSA-2.0.md` §3.9 to §3.11.

- **A signer's key is ML-DSA-87 by default.** `createsignerkey` made
  Ed25519 keys when no algorithm was asked for, so a node's
  authentication was classical even though every connection's key
  exchange was already hybrid: a quantum computer could forge a signer's
  certificates, and a signer's key lives for years. The default is now
  ML-DSA-87 (FIPS 204), as CNSA mode requires and factotum's `genkey`
  already made, its certificates over SHA-384; `serve-llm.sh --gen-key`
  makes the same. Nothing negotiates, so nothing breaks: a signer made
  before goes on with the certificates it issued, and `-a ed25519` still
  makes the old kind. A certificate is about 6 KB where Ed25519's was
  113 bytes, and a handshake takes about a millisecond more.

- **An agent's prompts are read-only to agents.** `/lib/veltro` is
  given to every agent and tool call read-only, but the login profile
  binds the user's `lib/veltro-agents` inside it, at
  `/lib/veltro/agents`, and a read-only bind does not cover a mount
  point beneath it: there a confined program could write, create and
  remove the prompts later task agents and subagents are started with.
  Every directory in `/lib/veltro` and `/lib/certs` is now read-only in
  a confined name space. A bind of the user's own inside a directory
  granted read-only is not yet covered (#1392).
- **CNSA mode's TLS takes no exceptions.** A machine in CNSA mode
  offers and accepts CNSA's TLS (SecP384r1MLKEM1024, TLS 1.3,
  `TLS_AES_256_GCM_SHA384`, CNSA's certificate algorithms) and nothing
  else, for every server. One that does not speak it is refused, and
  the error ends `(CNSA mode: only CNSA's TLS is offered and accepted)`.
  There is no list of servers to reach outside the mode and no question
  to the user. A machine that must reach a public API (a model's, a mail
  server's) is not run in the mode, or reaches it through an InferNode
  machine that is not. In the mode an `insecure` client config holds
  the server's CertificateVerify to the mode's key and scheme, as the
  documentation said it did. See `tls(2)`.
- **CNSA mode is one policy, TLS included.** `CNSAMODE` (a board's
  `cnsamode` card file) made the native authentication CNSA 2.0's and
  left TLS classical: a CNSA node spoke X25519 to any server, other
  InferNodes included, unless `CNSATLS` was set as well, and the TLS
  server was outside the mode altogether. TLS now follows the same
  switch, read from the machine (`Keyring->cnsamode`, which holds after
  `NEWENV` and which no program can turn off) as well as from
  `/env/cnsamode` and `/env/cnsatls`. In the mode client and server
  speak SecP384r1MLKEM1024, TLS 1.3 and `TLS_AES_256_GCM_SHA384` alone,
  and certificates are held to CNSA's algorithms (P-384 or RSA-3072+,
  SHA-384/512; `X509->Usage_CNSA`). **A CNSA node no longer reaches a public
  TLS server**: the model's API and anything else that is not CNSA's is
  refused, so an agent whose backend is one stops working in CNSA mode.
  See `tls(2)` and CNSA-2.0.md §3.9 (G10–G12).
- **The TLS server has the CNSA hybrid and P-384.** `tls->server` (and
  httpd(8)'s `-c -k`) offers SecP384r1MLKEM1024 first, takes ECDSA
  P-384 keys and signs with them (`Keyring->p384_ecdsa_sign`, RFC 6979
  hedged, constant time), and in CNSA mode serves the mode's alone; a
  P-256 key in the mode does not start. A CNSA client could not reach an
  InferNode server before.
- **Safer TLS defaults.** The client offers SecP384r1MLKEM1024 first,
  with its share, then X25519MLKEM768 and X25519, so two InferNode
  machines agree on CNSA 2.0's key exchange with no setting (the
  ClientHello is 1665 bytes larger). TLS 1.2's RSA key exchange, which
  has no forward secrecy, is no longer offered by `defaultconfig`: a
  program that must reach a server with nothing else names the suite.
- **A video decoder's input no longer overruns its buffer** (#1397).
  The VideoToolbox bridge sized the length-prefixed copy of an access
  unit at its length plus 64; each unit after a three-byte start code
  gains a byte, so a unit of one-byte slices ran past it by up to a
  quarter of its length, in emu's heap, before any check that a decoder
  existed. `vidcodec` feeds a mounted feed's pictures to such a
  conversation, so another machine's bytes reached it. The buffer now
  holds the most units the input can carry, and each copy is checked.
- **`ip/wpa -d` no longer prints the master key** (#1402). It wrote
  the PMK in hex to `/tmp/wpa.log`, which anything with the board's
  files can read; it now prints the key's length.
- **Charon runs in a name space of what it is lent, and with no
  devices** (#1442). It read whatever a web server sent with the user's
  whole name space: `/net`, host files, factotum, every device.
  `/lib/charon/confine` builds it a root of what it is lent (`/dis`,
  fonts, its data read-only; its own webfs, draw scope, `/tmp` and
  environment; `$home/Downloads` writable; `$home/Uploads` read-only at
  `/n/upload`) and nothing else, and Charon gives up devices
  (`NODEVS`) before its first page, confined or not. What is still
  open (`/prog` lent whole, webfs not confined, factotum for `signin`)
  is in `docs/CHARON-CONFINEMENT.md`; see charon(1).
- **codec(3) holds up to programs sharing it** (#1438). A refused encode or
  decode freed the output queue a reader was using, a slot was given to
  a new clone while its old conversation was still open, two writers
  slept on one Rendez ("double sleep"), and an encoder too large for its
  buffer was left started with none: each ended the emulator. Each is
  fixed, and data's reader waits for no lock a writer holds while the
  hardware decodes.
- **The draw device holds a window's client to the window** (#1438).
  A warp read a window's screen outside the window, so any window's
  client, a scoped one (what `rcpu` gives a 9front program) included,
  could read the whole screen; a scoped client could move and raise the
  window lent to it over other windows; and a scope's `new` refused for
  want of memory left a client in the table for good. `/dev/cursor`
  took sizes whose product wrapped an int, and the native frame buffer
  then painted kernel memory as the cursor; a cursor is now taken only
  with the sizes and hot spot a cursor has, in both kernels.
- **A heading out of range no longer stops the location service**
  (#1438). devlocation brought RMC's magnetic variation into range a
  turn at a time, so a heading of 1e300 held its proc for ever; both
  headings must now be 0 to 360.
- **A calendar store cannot stop calendar9p(4)** (#1438). An RRULE's
  interval could wrap a month negative (an exception that ended the
  server) or count years for ever; a SUMMARY with a line break forged
  a line of `today` or an urgent alert. Rules are held to bounds and
  expanded without wrap, text on a line has its control characters
  made blanks, an exception loses only its event, and a store's size,
  events and calendars are capped. See ics(2).
- **mail9p's read-only view changes nothing** (#1438). The view the
  agents' mail tool is given still took `move` and `archive` and any
  flag, so `Deleted` removed mail. It now takes `search` and only
  `Seen` and `Flagged`, and the tool checks its uids and box names.
- **secstored takes an account's name only as the store lists it**
  (#1438). On a host that folds case (macOS, Windows) `Alice`,
  `ALICE` or `alice.` opened alice's directory, each spelling with ten
  attempts of its own before the lock. Any other spelling is now no
  account.
- **`rcpu` serves the far end a tree in memory** (#1438). Its
  `/mnt/term` was host directories in `/tmp` made read-only by a chmod,
  which the far end could undo with a wstat, fill the disk under and
  rename out of reach. It is now a memfs(4) of the session's own, 64K
  at most. The key prompt no longer prints the far end's domain raw,
  names the auth server, and reads no password with echo on.
- **`svc/debug` serves only the user it was started by, and those
  named with `-u`** (#1438). Any user the signer certifies could stop,
  read and kill every Prog of the board and run code as its owner.
- **An open network is not taken for a known one** (#1438). `wifi
  scan` gave one row to a name, so a stranger's stronger open access
  point under a known network's name read "open" and was joined in
  clear. Open and protected networks of a name are now listed apart,
  and `wifi -n join` of a name factotum holds a key for is refused
  unless `-f` is given; Settings refuses the open row.
- **An OAuth token endpoint cannot write keys or take secrets**
  (#1438). A refreshed token with a line break in it became a second
  factotum key of the server's choosing at the next start; a 307 or
  308 from the token endpoint sent the refresh token and client secret
  to its target; and any program on the machine could end a sign-in at
  the loopback listener. Tokens with control characters are refused,
  redirects are errors, factotum saves no key with a control character,
  and the listener answers only the redirect with its state. See
  oauth(2).
- **websocket(2) counts a message's fragments** (#1438). Empty
  continuation frames added nothing to the count, so a server sending
  them without end was read without end.
- **slack9p(4) takes less on Slack's word** (#1438). It dialled a
  Socket Mode address of `ws://`, carrying every message in clear;
  made a file of any id (`a/b` made `channels/` unreadable) and any
  number of them; and cut a long line at a read's size. Only `wss://`
  is dialled, ids are names of at most 64 characters, 4096
  conversations at most, and a line is given whole.

### Added

- **More of a release's modules go into running programs, and what cannot is
  said.** relink(1) refused a module with a new variable, one whose old
  version had yet to set a variable, and one that called something new of a
  module it had loaded, `lucitheme` and `speechcmd` among them. Now a call
  left in the old version and the new code have one set of variables, lists
  of imports are made one, and a module may say how to set what is new
  (`Relinked`, `module/relink.m`). What is still refused, mostly a variable
  of another type (of 545 modules changed since 0.12.1, 146 are), is named
  by the console and `dist status`, which say that InferNode has to be
  restarted to have all of the release. A release is tested by replacing the
  last one's modules as they run (`relink_history_test.sh`). The first
  release with this needs one restart: what older ones run cannot be
  replaced (docs/RELINK.md).
- **An update that gives an adt new fields goes into running programs.**
  relink(1) refused it: what a program held was of the old shape. Each that
  a program holds is now made as long, where it is, and the new version's
  `relinked` says what is in the new fields, which go after the others. An
  adt another module makes is made longer by that one's update, which goes
  first. `docs/RELINK.md` has the rules, `tests/host/relink_grow_test.sh`
  and `tools/relinkfuzz` hold them. The compiler writes each adt's fields
  and types in the file (dis(6)).
- **The sites an agent's browser may reach can be changed while it runs.**
  `csfilter -s`, mounted, serves the filtered connection server beside a
  `ctl` that takes `allow` and `remove`; the browser's name space is given
  the first and has no name for the second. A site removed is refused by
  its name and by the address it had, and each change is an audit record
  (csfilter(8), #1810).
- **The CLI gateways keep conversations, so the prompt cache serves them.**
  claude-gate replayed each conversation into a new CLI session as one
  block of text, so the history was written to Anthropic's prompt cache
  again at every user turn, at twice the input price, and never read back.
  It now keeps the CLI session of each conversation it has answered and
  sends a request that continues one only its new messages; anything else
  (an edited or compacted history, other tools) starts afresh as before.
  Over twenty agent turns a conversation cost 77% less and ran 3.4 times
  as fast, and through the whole Veltro stack each request after the first
  wrote only what was new. `CLAUDE_GATE_SESSIONS=0` turns it off.
  codex-gate gains an app-server mode, the default when an isolated
  `CODEX_GATE_CODEX_HOME` is set: a `codex app-server` thread per
  conversation with the caller's tools as dynamic tools, where `codex exec`
  per request left 91% of input uncached; over twenty turns it cost 89% less
  and ran 2.7 times as fast. See `docs/CLAUDE-GATE.md`,
  `docs/CODEX-GATE.md` and `tools/gate-bench/`, which replays an agent
  conversation against a gateway and totals what it cost.
- **codex-gate can be restarted on the Codex home it ran on.** Its start-up
  check refused the state databases and system skills Codex writes into an
  isolated home, so every restart failed until the home was emptied by
  hand. Codex's own state is accepted; configuration, rules and other
  skills are still refused.
- **The gateways take the request's reasoning effort.** llmsrv's
  `reasoning_effort` reaches the CLI (claude-gate's effort, Codex's turn
  effort or `model_reasoning_effort`); with none, claude-gate uses `low`
  (`CLAUDE_GATE_EFFORT`), which cut four agent turns from 89 s to 28 s,
  and codex-gate the CLI's own (`CODEX_GATE_EFFORT`). Both gates now report
  cached tokens and a per-request breakdown in `usage`.
- **9front's graphical programs through `rcpu`.** Run one and it draws in
  a window here, as from a rio window on 9front; there is no flag, and a
  command that draws nothing gets no window. `rcpu -h host -c rio` gives a
  9front desktop in the window. The window has 9front's `winname`,
  `mouse`, `cursor`, `consctl`, `kbd`, `label` and `snarf`; DEL in it is an
  interrupt for the far end, as rio sends one. This machine's fonts are
  served read-only at `/mnt/term/fonts` for a 9front program to choose
  (`acme -f /mnt/term/fonts/combined/go.16.font`); 9front's stay the
  default. See `docs/9FRONT.md`.
- **The draw device speaks 9front's affine warp** (`w`, which 9front's
  `page` and image tools send), checked against 37 answers 9front 11952's
  own libmemdraw gave and ground under ASan and UBSan
  (`tests/host/drawwarp_fuzz_test.sh`, in CI). The fuzzing found, in the
  code as 9front has it, a clip that misses its image drawn outside the
  image's pixels and inverted rectangles reaching `memmove`; fixed before
  any release.
- **Draw scopes** (draw(3), `#i<scope>`): a client attached that way
  reaches its own images and the window it is given, not the screen,
  other programs' images or names, the colour map or other clients'
  connections. `rcpu` gives 9front's programs the draw device this way.
- **`rcpu` and `rimport` ask for a password** when factotum has no dp9ik
  key for the domain, as 9front's factotum does at the terminal; a
  password that does not work is not kept.
- **`docs/REMOTE-SESSIONS-THREAT-MODEL.md`**: what `cpu`, `rcpu` and
  `rimport` lend another machine, and what each restriction is for. Its
  tested findings about InferNode's own `cpu` are #1356.
- **Sign in to Gmail and Microsoft 365 with OAuth 2.0** (#1339).
  `auth/oauth(8)` signs in from a connector manifest
  (`/lib/connectors/gmail`, `/lib/connectors/microsoft`, the user's own
  copy read first) with PKCE and a loopback redirect, or with the device
  grant (`-d`), and keeps the result in factotum as `proto=oauth` keys.
  factotum answers them as it answers `proto=pass`, with an access token
  in place of the password, refreshed when it is within a minute of
  expiry; services never see the refresh token or the client secret.
  mail9p and the message layer's email source sign in to IMAP and SMTP
  with XOAUTH2 (`imap(2)` `openbearer`, `smtp(2)` `authopenbearer`) when
  factotum holds an oauth key for the server. InferNode has no client
  registered with Google or Microsoft of its own, so for now each user
  registers one and passes its id with `-c`; the manifests say where.
  See `oauth(2)` and `factotum(4)`.
- **Calendars as files, and read-only mail for agents** (#1338).
  `calendar9p(4)` serves local `.ics` stores at `/mnt/cal` (`today`,
  `upcoming`, an `alerts` stream of reminders, events as directories,
  `ctl add`), on `ics(2)`, whose RRULE expansion keeps local times across
  a change of daylight saving. Reminders reach msg9p through `ninepsrc`.
  mail9p gains a read-only view (`-r /mnt/mailro`) with no `ctl`,
  `compose` or `draft-reply`. The agent's new `calendar` and `mail` tools
  are given only those read-only files; sending is still a draft in
  `/mnt/msg/draft` that the user approves. Boot starts both servers.
- **Slack workspaces as files** (#1340). `slack9p(4)` serves a workspace
  at `/mnt/slack`: each channel and direct conversation has `info`,
  `history`, `feed` and `post`, and `event` carries every message as it
  arrives (Socket Mode, on the new `websocket(2)`). Tokens are factotum
  keys (`service=slack`, `service=slack-socket`). A grant of a
  conversation's `feed` or `post` reaches that conversation alone, and
  nsconstruct refuses grants of the directories above them, which hold
  every conversation's `post`. `lib/slack/app.json` is a manifest for an
  app in the user's own workspace. Threads, reactions, files, search and
  edits are not served yet.
- **Media hardware as files** (#1346). `codec(3)` (`#Ψ/codec`: `clone`,
  `offers`, `n/ctl`, `n/data`, `n/status`) serves the host's video encoder
  and decoder, the same files on every platform. On macOS H.264 is
  encoded and decoded by VideoToolbox; where a host has none, the device
  refuses to start a conversation and says so. First step of #1345.
- **The Bluetooth controller is a device of its own, `#H/hci0`** (#1330,
  #1367, #1371). `data` reads and writes one whole HCI packet at a time,
  beside `ctl` (`baud`, `reset`, `power`) and `status`. bt9p runs on it
  with `-t /dev/hci0/data`, and osinit gives bt9p `/dev/hci0/data` where
  the board has `#H` and `/dev/eia0` otherwise. The Raspberry Pi 5 was
  the first board on it; on the Zero 2 W, 3B+ and Pi 4 the PL011 is
  `#H`'s `hci0` and leaves `#t`, whose `eia0` is the console (#1372).
  See hci(3).
- **Settings has a Network panel, and `wifi(1)` joins and leaves
  networks** (#1334, #1407). The panel shows what `/net` serves:
  interfaces, Wi-Fi (scan, join, known networks, forget) and Bluetooth
  (scan, pairing with a numeric comparison or passkey, a legacy PIN, an
  LE mouse through bthid). A Wi-Fi passphrase is read on standard input
  (never as an argument) and kept in factotum as `proto=wpapsk`; a
  Bluetooth PIN goes into bt9p's own factotum through its new `pin` ctl
  verb and is never shown on the screen.
- **HDMI audio on the Raspberry Pis** (#1216, #1269, #1365). Each output
  is a device of its own (`#A`, `#A1`, `#A2`), and the profile's `bind`
  says which is `/dev/audio`: on the Zero 2 W `#A` is HDMI; on the 3B+
  `#A` is the jack and `#A1` HDMI; on the Pi 4 `#A1` and `#A2` are its
  two HDMI ports; on the Pi 5, which has no jack, `#A` and `#A1` are.
  `audioctl` takes `rate 32000`, HDMI's least rate, on the boards, and
  the emulator 32000 and 48000 (#1366). See audio(3).
- **A second IP stack, `#I1`, on another of the host's networks**
  (#1363). On Android it is the carrier's network, so a phone's `/net`
  exported as `#I1` keeps working when its Wi-Fi is turned off. Where no
  platform supplies a second network, attaching `#I1` is refused. See
  ip(3).
- **The typed shell, `sh-alphabet(1)`, is back** (#1349), with its `fs`,
  `grid` and `abc` typesets, restored from Inferno's 2006 tree: stages
  pass Limbo values rather than text, and a pipeline is type-checked
  before any stage runs.
- **Remote debugging of a board** (#1322, #1327). `svc/debug` (svc(8))
  exports a machine's debugger (debugfs(4), a directory to put a module
  and its `.sbl` in, and `#p`) with listen(1)'s keys and AES-256-GCM by
  default, at `tcp!*!17020`. The VS Code extension uses it to build a
  program on the developer's machine and debug it on the board. A native
  kernel allows a Prog's `dbgctl` and `heap` only when `progdebug` is on
  its boot command line, as `emu -D` does for an emulator; before, no
  board could be debugged at all. debugfs's attach no longer blocks
  behind a Prog waiting in a system call.
- **Charon closer to Chromium, and an agent's browser that is gated
  and signs in** (#1408). Web-platform-tests reftests passing went from
  10520 to 11840 of 14846, none lost, and the corpus of real pages came
  from a mean distance of 0.0254 from Chromium's rendering to 0.0118:
  fractional positions as Chromium keeps them, grid, flexbox,
  multi-column, `line-clamp`, tables, `calc()` and more. For an agent
  driving Charon, charonfs gains `request` (what a submit would send)
  and `gate on` (no post until the user approves it), `signin` (a
  password from factotum the agent never sees), file inputs from what
  the person lends at `/n/upload`, and `hidden`, the text a person
  would not see, with why. csfilter(8) is a connection server that
  translates only the hosts it is given. See charon(1).
- **A site's scripts are compiled once a session** (#1425). A second
  page of a site takes its code from the first: on six sites
  evaluation fell from 189-1173 ms to 20-240 ms. The engine's own
  start-up scripts are compiled once a session, a function's body is
  parsed only when it is called, the runtime allocates a third as
  much, and `document.cookie` is answered by the host. An engine with
  a DOM makes no Dis code: the compiled tier is a module a page's realm
  cannot load, and the C kernel `$Jskern` is gone. See
  `docs/JS-ENGINE.md`.
- **Two-way voice for the whole system** (#1455). `#W` is a speech
  engine (Whisper or Parakeet to listen, flite or Kokoro to speak), and
  speech(4) at `/mnt/speech` the service every program uses: talk by
  tap (ending at the talker's pause) or by hold, an opt-in wake word,
  answers spoken as they are written. Settings has a Speech panel that
  fetches the models (none is shipped), Lucifer a mic key, and the
  Android and iOS builds have it. The microphone opens only at the
  user's word. Tap-to-talk tells the talker from another voice by
  loudness alone, which holds to a second voice about 16 dB under;
  hold-to-talk is the way in a loud room.
  The engine is not in this release's desktop downloads. On Linux and
  macOS, build the emulator with flite and whisper.cpp installed, or use
  the host's own programs (QUICKSTART.md, "Speech"). The Windows
  downloads have no sound and no voice: neither `#A` nor `#W` is in them.
- **TLS's signature schemes and cipher suites are modules** (#1394),
  as its key-exchange groups are (#1382): each is loaded from
  `/dis/lib/crypt/sig`, `/dis/lib/crypt/suite` or
  `/dis/lib/crypt/group`, so a name space offers and accepts what is
  bound there and nothing else, and one with none says so. See tls(2).
- **The Android app on Google Play serves while the phone is locked,
  and texts as the phone's assistant** (#1433). The Play build had
  stripped the foreground service and texting. It now keeps both;
  texting is used only while the user has made InferNode the phone's
  digital assistant app. Every merge to master goes to Play's internal
  track, and a release to production as a staged rollout.

- **Tools from the name space** (#1458). A module in
  `/dis/veltro/tools` is a tool when its authority manifest,
  `/lib/veltro/nsaudit/authorities/<name>`, names it: a collection of
  tools kept outside the tree is added by binding its modules,
  manifests and documentation, at start or later by ctl's `add`. A
  manifest's `paths=` names what each call reads beyond the agent's
  grants, checked as a grant is. A tool with no manifest is not
  offered, and tools9p says why.
- **Charon for agents** (#1454). `forms` gives each control its label,
  lists `<select multiple>` as `select-multiple` (an empty one no
  longer posts its first option); `links` lists controls only a script
  acts on, and frames; the `charon` tool returns a page's text when it
  loads; `wm/charon -n name` posts a session as `#scharon.name/fs`, so
  one name space can hold several. See charon(1).
- **`CODEX_GATE_DAYBREAK`** (#1457). OpenAI's Daybreak is now a CLI
  setting rather than a model name; codex-gate passes it to `codex exec`
  and `codex app-server`, and `/health` reports it. See
  `docs/CODEX-GATE.md`.
- **awk conforms to onetrue-awk and Plan 9's awk** (#1419), held there
  by a conformance suite (onetrue-awk's tests and Plan 9's cases, 342 of
  344 passing) and a differential fuzzer, both in CI.

### Fixed

- **A module of two interfaces crashed when it called its own functions by
  reference.** Both compilers put such a function in each interface's list
  and its frame in neither: "invalid mframe" at the call. One that is in an
  interface was called by its place in that list, not the module's: the
  wrong function.
  `tests/limbo_implements_test.b`.
- **A Pi's Wi-Fi interface is not held for good by a frame its radio
  would not take.** After a failed write the driver waited, without limit
  and with the interface locked, for the radio's count to reach nothing;
  it now gives up after a few tens of milliseconds (#1120, in part).
- **On the native kernel, a USB Ethernet adapter sometimes got no address
  at boot.** The shell kept a copy of whatever file a driver had open at
  the moment it started: the adapter's control endpoint, so that its
  driver could not open it, or the DHCP port, so that the adapter waited
  for it. The shell and the Wi-Fi supplicant are now given the console's
  descriptors alone.
- **On the native kernel, half of the TCP connections made to it ignored
  the other end's window.** Where the caller's first sequence number was in
  the upper half of its range, every window it told of after its first was
  taken for an old one: data was sent when it had said to stop, and never
  more at once than its first window.
- **The native kernel reset some of the connections made to it when many
  came at once.** One whose first data was lost in the crowd was answered
  with a reset as its next data came (#1238).
- **On the native kernel, a machine can connect to its own address.** A
  packet to an address of its own, other than the loopback one, went out on
  the wire and was answered by nobody (#736). Calls to `::1`, and to and
  from a private IPv6 network's addresses (`fd00::/8`), had no source
  address and never completed; the loopback now has `::1` from boot. And `/net/arp` gave out a few
  bytes of the kernel's stack at the end of each line.
- **An agent's `exec` can send a command's output to a file.** `cmd > file`
  failed with "cannot open wait file", wherever the file was: the process
  the shell starts for a redirection has no wait file in a confined name
  space. It now runs its command itself. `>`, `>>`, `<` and `>[2=1]` work
  on what the call may write or read, and elsewhere are refused as before.
  Several commands in one redirected `{}` still are not run (#1806).
- **On the native kernel a UDP connect could wait for ever.** Closing a UDP
  conversation let go of its lock before the close was done, so another
  process could be given it, and then be set back to idle as it connected
  (#1808).
- **A POST could fail because an earlier connection had just closed.**
  webclient keeps a connection for the next request to the same server. A
  server that closes it as the next request is sent loses that request, and
  one that is not a GET or HEAD may not be sent again, so the caller got
  `write failed`. Only a GET or HEAD is now sent on a kept connection; a
  POST costs a handshake of its own.
- **Replacing a connection server whose name space has csfilter(8) in it
  ended both.** `ndb/cs` looked for its replacement at `/net/cs`, where the
  filter's file was. It now looks at its own service, `#scs`. And csfilter
  warns of a webfs(4) started before it, which it does not confine.
- **An agent's tool calls are quicker.** Every module a call loads was
  parsed and compiled again, as a confined name space has `/dis` by another
  way: a module is now known by its contents too. And a thread of the
  hosted emulator that waited for a lock held a moment slept 10 ms, then 20,
  and on to a second; it now begins at 1 and stops at 10. Together some 5 ms
  of 50 a call on one Linux machine, and more of the slowest.
- **MCP servers keep the order they are given in.** They were reversed, so
  when their tools did not all fit it was the first server's that were left
  out.
- **`mk` inside InferNode keeps a variable set to nothing** after a
  backquote or a recipe has run. Its value was wiped, and a later
  `${A:x%=y%}` ended `mk` with "array bounds error".
- **Upgrading from 0.12.1 is tested, and three things that went wrong are
  mended.** The keys, settings and audit log of a 0.12.1 home open as they
  are, and go back to 0.12.1 (`docs/UPGRADING.md`).
  `tests/host/upgrade_test.sh` makes a home with the published 0.12.1
  package, for Linux or macOS, and starts this version on it; a release's
  Linux packages and `InferNode.app` are not published if it fails. It
  found:
  - A key 0.12.1 took and this version refuses (one with a control
    character) was left out when the keys were next saved: gone. It is now
    kept, encrypted, in the account's file `factotum.refused`, at the login
    screen and in factotum, and if it cannot be nothing is saved.
  - An edited `lib/profile`, which this version runs at login and 0.12.1
    never did, ended by halting InferNode as the file first seeded there
    does: the login screen never came. It is set aside as `profile.old.*`,
    saying so.
  - `snapd`'s first snapshot waited for good reading the theme's `event`
    file, so a machine with snapshots turned on had none. In releases since
    0.10.1; check `/usr/inferno/snapshots/log`.
- **An account of 0.10 is told what to do.** The refusal said to make the
  account again on the server, which would have lost the keys in it. It
  says to unlock it once with 0.12.1.
- **A remote LLM refused for its key file says why** at boot.
- **gefs on a file of the host's survives the host's power being cut.**
  Its commits depend on the disk being flushed between their steps, and
  only a disk under `#S` was: on a host's file every flush did nothing,
  so a power cut or a host's crash could leave its blocks written in any
  order. (The emulator being killed did no harm.) It now has the host
  sync the file, and goes read only if that fails. A wstat that changes
  nothing, which is how a program asks for a sync, empties the drive's own
  cache on macOS and iOS (`F_FULLFSYNC`) and flushes the file on Windows,
  where it did nothing; neither of those has been run.
  `tests/host/gefs_hostsync_test.sh`.
- **Typing at a board's serial console while it prints does not stop
  it.** A character typed is echoed on the screen from an interrupt, and
  it waited there up to half a second for the print it had interrupted to
  finish. The text is left for that print to draw.
- **A board's screen has the whole font.** The kernel carries one font,
  cut down to Latin-1, under the name of the system's; it came before the
  card's, so on a board every program lost what Latin-1 has not: the
  password field's bullets, dashes, curly quotes, arrows, other scripts.
  The card's fonts come first now.
- **Themes: each ground has its text, and glenda is Plan 9's.** Programs
  borrowed `menuhilit` and `accent` for jobs those colours were not
  chosen for, so glenda put black text on Plan 9's dark menu green under
  every Tk widget's pointer and in the shells' selections, and blue fills
  Plan 9 never draws. A theme now has roles for those jobs
  (`menuhilittext`, `hover`/`hovertext`, `press`/`presstext`,
  `selbg`/`seltext`, `windowborderdim`, `desktop`; `module/lucitheme.m`),
  derived from the old ones when a theme does not set them, and Tk,
  both menu libraries and every program that drew one role's text on
  another's ground use them. Glenda now does what Plan 9 does: menus
  inverted, text selected on acme's DDarkyellow, nothing under a
  pointer that is not pressing, rio's teal borders by keyboard focus.
  Every shipped theme holds 4.5:1 for text on each ground it is drawn
  on (`tests/theme_roles_test.b`), and a theme file past 4K is read
  whole (its last keys were ignored). docs/GLENDA-REVIEW.md.

- **Each agent session's todo list, plans and memory are its own.**
  They were one an activity, and every session of the headless harness
  (and every `veltro` command and Xenith Agent window on the same tool
  server) was activity 0: one session's list, plans and notes were
  another's, read as its own commitments, written over, and never
  cleared. A session's calls now go through a view of the tool server
  numbered for it (`/tool/.s/n`), whose `/tool/store` names its state;
  the `todo`, `plan` and `memory` tools keep theirs under that name, and
  it goes when the session closes. Lucifer's bridge keeps the
  activity's (`veltrosrv -A`): a task's go with the task, activity 0's
  are kept. How each store keeps its state is its own; only the name
  is fixed (#1403, veltrosrv(4)).

- **A CLI gateway stops a turn its client hangs up on.** claude-gate and
  codex-gate ran a turn to its end after llmsrv cancelled it or Lucifer's
  `/stop`, the CLI still working and billing. The turn is now interrupted
  and its conversation dropped, and the next request replays. Found by a
  test campaign (`tools/gate-bench/CAMPAIGN.md`: the protocol, the real
  CLIs, the headless stack, Lucifer and a soak), which also fixed:
  requests over 1 MB refused (`*_MAX_BODY`), malformed requests failing
  inside the gate (now a 400 saying why), content given as parts, tool
  results over 100K characters saved by the Claude CLI to a file the model
  could not read (`CLAUDE_GATE_MAX_TOOL_CHARS`), codex-gate never reaping
  a turn held for tool results (`CODEX_GATE_HOLD_TIMEOUT`), and its
  start-up probes waiting on standard input. `/health` gains `busy`.
- **A model request retried after a refusal was sent corrupted.**
  llmclient's "trying again in N ms" note, and other notes of llmsrv,
  luciuisrv, the agent library and subagents, went to the descriptor
  number `fildes(2)` had given at start; a later `pctl(NEWFD)` freed it
  and a dial took it, so the note was written into the next request on the
  kept connection, which the server refused (400). Each note now goes to
  standard error as it is when the note is made
  (`tests/host/llmsrv_retry_fd_test.sh`).
- **A gateway given some of a response's tool results waited for ever.**
  A request answering two calls of one response with only one result left
  the turn waiting for the other. claude-gate and codex-gate now give
  the missing call an error result ("no result was given for this call")
  and the turn goes on.
- **A refused login reached the agent as the model's words.** With its
  login expired or revoked, claude-gate answered 200 with the CLI's
  "Authentication error" text, after two minutes of the CLI's retries.
  codex-gate answered 502. Both now answer 401 `authentication_error`,
  saying which login to renew; claude-gate does so at the first refusal.
  The next turn replays. codex-gate also starts its app-server again,
  where one killed between requests failed the next. claude-gate no
  longer passes on tool calls the CLI's own model makes to tools other
  than the caller's.
- **An error in an OpenAI-style stream was taken for an empty reply.**
  llmclient left out a stream's `error` event, and the agent was nudged
  to go on. The error is now the request's error.
- **The agent asked to confirm an edit the user had asked for.** The
  read-before-modify rule in `lib/veltro/system.txt` now takes the
  user's own request as the confirmation.
- **A persona, role or brief changed mid-session was ignored under a
  gateway.** veltrosrv gave the change as a note with the next message,
  which GPT, ranking the system prompt above the conversation, did not
  follow. Where the session's history holds no thinking, the change now
  rewrites the system prompt (veltrosrv(4)). The agent campaign
  (`tools/gate-bench/agentcampaign.py`, CAMPAIGN.md T7) found this
  finding and the three above, and also: cancel not stopping a running
  tool, a call's views removed by another emulator, spawn with no tools
  refused, read and grep on NULs and long lines, and todo losing its
  list.
- **codex-gate refused to start on a busy machine.** Its check of the
  Codex login was given 10 s, which a CLI read cold from disk beside two
  emulators starting did not meet. It is given 60
  (`CODEX_GATE_AUTH_TIMEOUT`).

- **`rcpu`'s output could not be read to its end.** The processes serving
  its files went on after the session, holding its output open, so a
  pipeline or `` `{} `` reading `rcpu` never finished, and every session
  left them running. They end with the session, and so do the window and
  the scratch tree when `rcpu` is killed alone.
- **memdraw**: filling an image of under 8 bits a pixel, a row ending on a
  byte rewrote the byte after it, past the image on its last row.
- **Every Raspberry Pi 3B+, 4 and 5 joined Wi-Fi with the same address**
  (#1407). The 43455's address came from the NVRAM file these boards
  ship, so on one access point they knocked each other off. Each board's
  radio now takes the board's own MAC, with the locally administered bit
  set. `wifi leave` left the radio associated, so every later join failed;
  ether4330 has a `leave` verb now and wifi(1) sends it. A join also
  failed when the radio still held another network's name, and init gave
  `/net/ether1` only to the boot join, so Settings said there was no
  Wi-Fi radio.
- **Wi-Fi rejoins by itself after an outage** (#1342). A rejoin that
  failed while the network was down never told the supplicant the link
  had gone, and the board stayed off the network until rebooted (7.5 h in
  the case found). A join over a live association now ends it first.
- **The phone apps** (#1381): an Android app re-created on a density
  change (the camera opening) no longer exits; `listen` no longer exits
  when an iPhone resumes from a lock; Shift reaches a hardware key's
  character; the on-screen keyboard and released windows no longer
  flash. On Android a foreground service keeps InferNode's network,
  position and camera served while the phone is locked, where every
  connection used to end 6.6 s after the lock.
- **Audio rates that cannot be played are refused** (#1366). The SDL3
  emulators accepted any `audioctl` line, and Linux OSS played a rate the
  card lacks at the wrong pitch; `tone` stops and says why.
- **A Prog's time slice is bounded in time** (#1424). A slice was
  2048 instructions whatever they cost, so beside two Progs making 4 MB
  arrays every system call of any other Prog took 244 ms interpreted
  and over half a second compiled. Large blocks are now charged to the
  slice, and a Prog whose last slice ran long gets a shorter one: the
  same call takes 1.2 to 1.5 ms.
- **Charon with scripts on no longer fills the heap or loses pages'
  scripts** (#1443). The collector closed each file as it freed it,
  and a clunk waiting on a server whose own end was garbage stopped
  the collector for good; its closes now wait for the end of its round,
  in both kernels. webfs forgot connections a client had not yet
  opened once more than 32 were idle, so a page loading many scripts at
  once lost some and never started. Images and style sheets now have
  their `load` and `error` events and sizes, unhandled rejections are
  reported, a page's memory goes when it is closed, and a realm that
  runs out of memory ends without taking the window. `tools/charon-fuzz`
  and `tools/webfs-fuzz` grind both.
- **Image memory compacted no longer gives out memory over live
  images** (#1444). `poolcompact` left a moved block's tail naming its
  old place, and a later free joined across live blocks: a SEGV, or
  images written over, after the image pool had filled. Fixed in both
  kernels.
- **TCP over a lossy link no longer stalls for 20 s** (#1436). The
  native stack's resequencing queue counted each resent copy of what it
  held and, past the window, threw the whole queue away, already
  acknowledged by SACK, so the peer resent it only at its doubling
  timeout. A segment already held is not queued again, and past the
  window only the far end is given up.
- **The Zero 2 W keeps its radio's own Wi-Fi settings** (#1430). Power
  save 2 and coexistence mode 4, set for Bluetooth LE on the CYW43455,
  cost the Zero's CYW43436 re-joins and stalls of minutes under load;
  they are now set on the CYW43455 alone (3B+, Pi 4, Pi 5).
- **WPA keys again after the radio re-associates by itself** (#1402). The
  replay counter was carried over from the last association, so the new
  handshake was refused as stale until the access point's retries
  passed the old count. A message 3 that verifies under a new pairwise
  key starts the counter again.
- **`getauthinfo` saves to a file named by its path** (#1387). A name
  beginning with `/` was put under `/usr/$user/keyring` all the same,
  and failed. `docs/PHONE-PEER.md`'s first step is now a phone's
  cellular network mounted on a board, as run on a Pi 5.
- **A hung-up announcement closes its socket** (#551). The hosted
  emulator closed a socket only if `shutdown()` succeeded, which it
  does not on a listening socket on macOS and FreeBSD: each hangup
  leaked a descriptor and kept the port.
- **The macOS build scripts build what a fresh clone lacks** (#564).
  `build-macos-headless.sh` and `build-macos-sdl3.sh` now build `mk`,
  the libraries and `limbo` when they are missing, and the Dis bytecode
  after the emulator, as the Linux scripts do.
- **A real converted to an integer rounds to nearest** (#1419). The
  Dis VM added .5 and truncated: an odd integer from 2^52 to 2^53 came
  out one too high, and 0.49999999999999994 became 1. Fixed in the
  interpreter, the amd64, arm64 and riscv64 JITs, and limbo's constant
  folding.
- **limbo keeps a global tuple or adt whole when a call among its
  members assigns it** (#1419). It was stored a member at a time, and a
  call that assigned the global lost the members stored before it.
  Fixed in both compilers.
- **`mk clean` and `mk nuke` remove builtin tables an older limbo
  wrote** (#1459), which no longer compile and which mk never made
  again; and `mk nuke` no longer fails where a Dis directory is missing
  (#1463).
- **The Windows downloads work on their first launch** (#1615). The
  packages left out the `n` directory, so the first time a new copy was
  started `C:\` was not at `/n/local`: Xenith opened none of the files it
  was given, and the user's home was made inside the package's folder.
  Later launches worked. 0.12.1's packages have this. They now carry `n`,
  and `man`, `doc`, `icons` and `appl` as the other platforms' do.
- **regstyxlisten's command ends when its listener does** (#1616). The
  command held the listener's end of its own pipe, so it never saw the
  end of its input and stayed for good.
- **On Windows, setting a file's time sets it, or says it did not**
  (#1631). A wstat of the time of a file that was open or read-only, or
  of a directory, reported success and changed nothing: `touch -t` of a
  new file always left the present time.
- **On Windows, git records an ordinary file as an ordinary file**
  (#1632). `git/add` gave every file made by another Windows program mode
  100755. It now follows `core.filemode`, false in a repository made
  there: a file keeps the mode the index has for it, and a new one is
  100644. See git(1).
- **On Windows, `sys->sleep` sleeps however many Progs are asleep**
  (#1618). Past 1500 at once it returned immediately, with no error.

## [0.12.1] - 2026-11-24

### Added

- **9front compatibility: `rcpu` and `rimport`.** InferNode reaches
  9front machines as 9front's own `rcpu` and `rimport` do: factotum's
  `p9any` and `dp9ik` (9front's authentication, client side, the
  password kept in factotum), TLS 1.2 keyed by the session secret
  (`tlspsk(2)`), and the server's `rc`. `rimport host / /n/host` mounts
  a 9front tree; `rcpu -h host -c cmd` runs a command there with its
  input, output and exit status. The 9front side's `/mnt/term` is a
  tree rcpu serves (the command's input and output, `dev/cons`), not
  this machine's name space. Off until a `proto=dp9ik` key is given;
  refused in CNSA mode, since dp9ik is classical cryptography (CNSA-2.0.md
  §3.8). `dp9ik(2)` was checked against answers 9front 11952 gave, and
  the commands against 9front itself under QEMU
  (`tests/host/dp9ik_live_test.sh`). See `docs/9FRONT.md`.

### Fixed

- **The Raspberry Pi images have the login screen's choice of
  interface, the Desktop, the agent and the plumber** (#1266). The card
  images ran a boot of their own, `boot-baremetal.sh`, and every change
  to the login screen after it was written went into the hosted boot
  alone: from 0.10.0 to 0.12.0 a Pi offered no choice of Assistant or
  Desktop, could not start the Desktop, and its Assistant had no
  `llmsrv`, `tools9p`, `lucibridge`, wallet, messages or plumber.
  `lib/lucifer/boot.sh` is now the boot every build runs. It does a
  board's part where there is no host (the desktop's name space
  narrowed, the remote-desktop listener, the headless check, the login
  required, no halt), and starts the keyboard on the screen where the
  screen is the keyboard: a board or a phone, not a hosted desktop
  (`osk=on` for a kiosk). The plumber never started on a board: its
  script was run by name from a FAT card, which has no execute bit. The
  board CI runs when the boot or the login screen changes, and boots a
  card under QEMU with a USB keyboard: the picker drawn, Down and Up
  changing it, the first password set, the Desktop started, and the
  Assistant's services running. Run on a Pi Zero 2 W.
- **The Windows packages start on a new PC and under any user's
  folder** (#1264, after #1250). The DLLs beside the GUI emulator
  (`fido2`, `cbor`, `libcrypto`, `zlib`) need `VCRUNTIME140.dll`, which
  is not part of Windows and was not bundled; every package now carries
  it, and the release check no longer accepts what the build machine's
  System32 has. A folder with a letter outside ASCII (`C:\Users\José`,
  a Chinese or Cyrillic account name) stopped the emulator at start: its
  arguments and root path were read in the ANSI code page and the root
  cut by a byte per accented letter. The profile takes the home from
  `USERPROFILE` in place of guessing `C:\Users\<account>`, so
  `setup-windows.ps1`'s `.infernode` is read; `setup-windows.bat` works
  in a folder with an apostrophe; the zips have `tmp\`. The release
  runs each zip in a Windows Server Core container, which has no VC++
  runtime, unpacked under accented, Chinese and Cyrillic folders
  (`tests/host/nt_clean_host_test.ps1`, `tests/host/nt_root_path_test.ps1`).
- **`pctl(NEWNS)`: a relative ".." left the new root.** sys-pctl(2) makes
  the current directory the root of the new name space. `/..` was held
  there, but the new dot was a clone that kept the name dot had before,
  with the mount points crossed on the way to it, so `../x` opened a file
  of the directory above the root, `create` made one there, and
  `chdir("..")` went there, with or without `NODEVS`. The new dot now has
  a name of its own, as the new root has, in the hosted and the native
  kernel. `pwd` after `pctl(NEWNS)` is `/`. `tests/newns_root_test.b`.
- **Native kernel: removing an IPv6 address could stop neighbour
  discovery for the others.** 0.11.0 made a conversation's join of a
  multicast address count once however often it was asked for. IP joins
  a group once for each local address that needs it, through one
  conversation, and leaves once for each; a link-local and a global
  address with the same last three bytes share a solicited-node group,
  so removing either left the group for both, and solicitations for the
  one that remained went unanswered. Joins are counted for each
  conversation again, a leave gives back only a join the conversation
  made, and a close gives back all of them. The limits 0.11.0 added
  stay: the list is no longer than 64 addresses, and a conversation
  cannot release another's. Found by running the same change on 9front;
  not run on a board. `tests/host/netif_multi_test.sh`.
- **An existing secstore account unlocks in CNSA mode.** 0.12.0 moved
  accounts to secstore version 6 at their next unlock, but refused the
  move in CNSA mode: an account made before it (version 4) could not be
  unlocked at all with `CNSAMODE=1`, and the login screen said "log in
  once outside it" without saying how. The move now happens in CNSA
  mode over version 5's exchange, which is CNSA's (ML-KEM-1024, SHA-384,
  AES-256); secstored allows that exchange in the mode only for an
  account not yet at version 6, and the session only sets the new
  verifier. An account at version 3 or 1 (classical exchanges) is still
  refused in the mode, and the message says what to do: start once with
  `CNSAMODE` unset and unlock. Checked by booting the login screen of the
  release before 0.12.0, making an account and saving a key, then
  booting this one with `CNSAMODE=1` on the same home and unlocking:
  the key is loaded, the account at version 6, its file SGCM3
  (`tests/host/secstore_migrate_test.sh`, `tests/secstored_test.b`,
  which had asserted the refusal).

## [0.12.0] - 2026-11-24

### Added

- **The camera on the Raspberry Pi 5.** `#V` drives RP1's CSI-2
  receiver on either camera connector and serves the Pi 4's
  `#V/unicam` files, so camsrv(4), `wm/camera`, vision(4) and the
  card's `camera` file work unchanged; a Camera Module 3 gives frames
  at 576x324. ctl gains `port 0|1` for the connector, and has one
  writer at a time, its close powering the camera off. `#J` gains
  i2c4 and i2c6, the connectors' buses, and each open of a data file
  keeps its own address (the sensor's reads went to the lens).
- **The Pi 5 in Raspberry Pi Imager's list.** The release's
  `os_list_infernode.json` has a Pi 5 item (`pi5-64bit`) beside the
  3B+ and 4B.
- **The Raspberry Pi Zero 2 W** (#1224, #1234): a board of its own on
  the 3B+'s kernel, told apart by the firmware's revision code, with its
  CYW43436 radio, Bluetooth, mixed-mode Wi-Fi, USB input and the Camera
  Module 2; a release image of its own.
- **camsrv(4) on real sensors** (#1218, #1239, #1243, #1245, #1246):
  `rotate` and `flip` while streaming, readers following a turned feed;
  the IMX219's live flip, an untorn `raw` frame, each sensor's own fps
  limit refused past it, the mosaic order in `status` (`rawformat=`);
  `wb`, fixed white-balance gains, auto white balance leaving clipped
  cells out; plant health, `0/ndvi` and `0/ndvifmt`, from the raw
  channels; lens shading learnt from a flat field and kept on the card.
- **wm/camera's menu** (#1249) on button 2 or 3.
- **i420(1), topng and tojpg** (#1247): a video frame as a picture,
  through filters.
- **The hardware random generators measured** (#1255): a boot with
  `rngassess` gives eve the raw generator (`#c/hwrandom`,
  `#c/hwrandomboot`); `rngdump(1)` and a restart-test collector feed
  NIST's SP 800-90B tools. A Pi 4's RNG200 is credited at least 6.6
  bits a byte, above the 4 the kernel takes on trust. The procedure and
  results are in `docs/ENTROPY-ASSESSMENT.md`.
- **Charon against a pinned corpus of real sites** (#1227), scored
  against Chromium's rendering with no network or browser in CI;
  `hyphens: auto` and line heights kept unrounded.

### Changed

- **CNSA 2.0 everywhere, not only TLS** (#1259): login(6), secstore,
  auth(2) and keysrv gain ML-KEM and SHA-384. Not compatible with 0.11.0,
  on purpose, and nothing negotiates down; each end refuses the other
  saying which version it speaks:
  - **login(6) v3:** a signer and its clients are updated together.
  - **secstore v5/v6:** secstored refuses v4; accounts and files move to
    v6 at their next unlock, which an older client cannot read.
  - **auth(2) `infernode-auth 3`:** authenticated 9P between this and an
    older node is refused.
  - **keysrv 3:** an older `passwd` is refused.
  - **`Login->readsecret(io, prompt)`** takes the prompt.

  Stored secrets move at their next use (the account secret, secstore's
  root and verifier, the factotum key file, httpd's password lines). In
  CNSA mode one not yet moved is refused, saying why.
- **The login screen offers Assistant and Desktop** (#1256), each with a
  line saying what it is. Assistant is Lucia, the agent-first interface;
  a kept choice of `Lucia` starts it.
- **CI's host tests in four shards** (#1258); two had grown to their
  40-minute limit.

### Security

- **Post-quantum key establishment for the password protocols (CNSA
  2.0).** login(6) and secstore's PAK each had a classical
  Diffie-Hellman exchange alone: a party with a quantum computer and a
  recording of one login could find the password and read the session.
  Each now runs ML-KEM beside it, the client's encapsulation key's seed
  masked under the password and the Diffie-Hellman secret, so a guess is
  checked only through the ML-KEM secret (one guess in each login an
  impersonator takes part in, whether or not it can take logarithms),
  and the session is made from both secrets. In CNSA mode ML-KEM-1024
  and SHA-384 throughout. auth(2)'s confirmation of the ssl algorithm
  is HMAC-SHA-384. Not compatible, on purpose: each protocol has one
  exchange, in every mode, with nothing to negotiate down to, and the
  break is made now while deployment is limited (why each change was
  made, threat or compliance, is in `docs/compliance/CNSA-2.0.md` §5.1):
  - **Login is version 3** (login(6)): suite 1 adds ML-KEM-768, suite 2
    (CNSA) ML-KEM-1024, and there is a fourth and fifth message. A
    version 2 end is told which version is spoken. Update logind and
    every client together; keys, certificates and accounts are
    unchanged.
  - **secstore speaks version 5** (secstore(2)): version 4's account
    and verifier, with ML-KEM-1024 and SHA-384 in the exchange.
    secstored refuses the version 4 exchange, saying so; accounts at
    version 4 need nothing. In CNSA mode client and server speak
    version 5 alone, and an account still at version 1 or 3 is not
    moved in the mode: log in once outside it.
  - **auth(2)'s exchange is version 3** (`infernode-auth 3`): its
    confirmation is HMAC-SHA-384 where it was HMAC-SHA-256. Every
    authenticated 9P connection between a node updated and one not is
    refused, saying the other end is of another version.

- **Secrets made from passwords are made with SHA-384 (CNSA 2.0 G9), and
  move at their next use.** None needs a new password. Not compatible:
  - **An account's secret** (keys(6)) is PBKDF2-HMAC-SHA-384 salted by its
    name, where it was the password's SHA-256. An account of the old form
    is given the new at its next login; in CNSA mode it is refused until
    then. keysrv is version 3 (its challenge says the form). createuser,
    which wrote a SHA-1 no login took, writes the new form.
  - **secstore version 6**: the verifier and the files' keys come from a
    root of PBKDF2-HMAC-SHA-384, files are SGCM3, a second factor's slots
    are wrapped under HMAC-SHA-384. An account, its files and its slots
    are moved by their next login or unlock; in CNSA mode an account not
    yet at version 6 is refused. A client before this one cannot read an
    SGCM3 file.
  - **factotum's key file** is FKEY2, and an FKEY1 file is rewritten when it
    is read. **httpd(8)**'s password lines are `pbkdf2-sha384`; old ones are
    still taken, but not in CNSA mode.

- **The security review's second round: what the first left, closed.**
  The fixes and their tests are in `CLAUDE.md`'s table. What is not
  compatible with 0.11.0:
  - **One 9P library.** `Ninep` (`ninep.b`, `9p.m`) is gone: it was
    Styx under another name, and only tests loaded it. Styx takes its
    names: `Styx->MAXRPC` is `DEFMSIZE`, `Styx->MAXFDATA` is
    `DEFIOUNIT`; `Styx->write` and `PATHV1` are gone.
  - **Plan 9's authentication is removed.** p9sk1 needs DES, which went
    in 0.11.0, so it could run nowhere: `auth9`, `oldauth`, factotum's
    `p9any` and `crypt.m` are gone, factotum refuses those protocols
    with the reason. Nothing asks for them any more: `9cpu` is
    removed, `import` and `9export` run only with `-A` (no
    authentication, clear text) and say so without it, their `-k` is
    gone, `mount -9` and namespace(6)'s `mount -9` and `import` are
    refused (a 9P server that wants no authentication is `mount -A`),
    and `Factotum->mount` and `Styxpersist->init`'s `usefac` and
    `keyspec` are gone.
  - **Ciphers removed from Keyring:** the DES, IDEA, Blowfish and MD4
    functions, with `idea(1)` and `netkey(1)`. A certificate whose hash
    is `md4` is refused. RC4 stays for old PDFs.
  - **Keys.** An RSA key with an even modulus or an exponent past 256
    bits is refused. In CNSA mode a key file that is not the mode's
    authenticates nobody, and both ends need this build.
  - **Listeners.** `listen -M` and `styxlisten -M` are usage errors
    (nothing is mixed now that the client's choice is confirmed); `-A`
    with `-a` is refused; `listen -A` forks its name space.
  - **Daemons removed:** `bootpd`, `tftpd`, `rip`, `virgild`, with
    tftp(2), virgil(2) and ether(2). None could be run safely and
    nothing used them.
  - **Registry:** a `persist` service expires a day after its owner
    last wrote it (`-t 0` keeps it); services, attributes and filters
    are counted and bounded.
  - **Time:** `ip/sntp` and the native boot's SNTP will not step a
    clock already set by more than a day (`sntp -m`).
  - **Mail:** the IMAP password is not sent to a guessed `smtp.` host:
    give a `service=smtp` key or name the host. `Imap->Mailbox`'s
    `uidvalidity` is a big.
  - **Payments:** `x402->authorize` withdraws a request not approved in
    its wait and returns an error; an RPC URL is https, or http to the
    loopback; `Ethrpc`'s receipt functions, which had no caller, are
    gone.
  - **Feeds:** hostplumb takes `host=` messages only from hosts named
    with `-h`; vision(4)'s session files belong to whoever made the
    session; GDL 90 ids for addresses that are not ICAO's are
    `kind.hex`; a GGA whose quality is outside 1 to 8 is no fix; an sdg
    session ends at 2^60 packets.
  - **wikifs:** a page keeps 10000 versions and 16MB of history at
    most; titles httpd would not serve by name are refused.
  - **ftpfs:** a mount ends in errors after `-t` seconds of silence
    (120).
  - **Exports:** `sys->export` refuses a flag bit no flag has (it was
    ignored); `Sys->EXPREADONLY` makes an export refuse every change,
    and `post -r` posts a directory with it; `post` refuses a spec that
    begins with `-`.
  - **Revocation lists:** a CRL is consulted only for what its own
    issuer issued, and must be signed by that issuer. A chain that
    failed only because of another CA's CRL now verifies; an unsigned
    CRL in `/lib/crls` refuses its issuer's paths where it revoked by
    name; httpd's `-A` takes an intermediate's CRL.
  - **The agent's vision tool** is given the models and one session of
    its own, not `/mnt/vision`: no `ctl`, no `clone`, no other session.
  - **Faster again on x86-64:** AES and GHASH use the processor's AES
    and PCLMULQDQ instructions where it has them (AES-256-GCM in the
    emulator from 71 to 2770 MB/s here); the constant-time C runs
    elsewhere, and on Windows. Ed25519 keys and signatures are made in
    constant time; signatures are unchanged.

### Fixed

- **Windows release zips that run** (#1251): `libz.dll` bundled, `dis/`
  built by mk as every other platform builds it (about 190 modules were
  missing, the shell among them), Tk in both emulators, `strtod`; the
  release job now runs what it packages.
- **The Windows kernel tested as Linux and macOS are** (#1257): the Dis
  VM fuzzer, the system-call fuzzer, a sanitizer build and the test
  suite gating CI (391 passing, none failing), and what they found.
- **Wi-Fi** (#1074, #1236): a radio that hears nothing is joined again,
  one join at a time; an address invented at boot gives way to a lease;
  the address message names the radio's own address.
- **The Pi 5's camera** (#1242): a frame is written back after its
  shift, so no old lines land on a new one.
- **devether** (#1222): unbind empties the output queue, and bind waits
  for the last data path to go.
- **usbxhci** (#1220): a Prog killed in a transfer no longer resets the
  controller.
- **wm/settings** (#1215) opens edited files through the plumber.

## [0.11.0] - 2026-11-19

### Added

- **httpd: a web server for a name space, with a TLS 1.3 server side
  (#1193).** `svc/httpd/httpd` is one module serving HTTP/1.1 from a
  directory and whatever is bound or mounted under it; dynamic content
  comes from file servers in the site, not CGI. Each connection runs in
  a name space of its own (the site over `/`, `NODEVS`, its own
  environment and fds). The TLS library gains a server side: TLS 1.3
  only, X25519MLKEM768, X25519 and P-256, an ECDSA P-256 certificate,
  ALPN, client certificates. Passwords (`-P`, HTTP Basic over TLS only,
  PBKDF2-SHA-256 lines from `svc/httpd/passwd`, with lockout), rules per
  path and method (`-x`, matched by the file's identity as well as its
  name), wikifs's edit form (`-w`), a redirect to https (`-r`), HSTS
  (`-S`) and a rotated access log (`-m`, `-M`).
- **wercfs: werc sites served by httpd (#1194).** A file server that
  reads a werc site directory and serves its pages rendered, werc's rc
  reimplemented in Limbo (pages, menu, templates): `mount {wercfs
  site} /services/www; svc/httpd/httpd -T text/html /services/www`.
  `mdhtml(2)` converts Markdown to HTML as Markdown.pl does, raw HTML,
  images, nested lists and reference links kept.
- **Charon: text selection, zoom, container queries (#1203, #1204).**
  Drag to select, double-click for a word, Ctrl-A, Ctrl-C and Ctrl-V;
  zoom from 0.5x to 3x with `+`, `-` and `0`, kept across pages; a hand
  over links and scrolling while dragging past the edge. CSS `@container`
  queries; SVG `clip-path`, `mask`, `use` and `symbol`, forward
  references included; `loading="lazy"` images deferred; first letters
  by grapheme cluster; TeX Gyre Helvetica and Times as Arial's and Times
  New Roman's stand-ins. A web-platform-tests reftest baseline, with
  regressions against it reported.
- **JPEGs decoded at 1/2, 1/4 or 1/8 (#1197).** readjpg implements
  `Jpegscaled` (imagefile(2)) through a smaller inverse DCT, and Charon
  decodes a photograph no larger than the screen needs: a 24-megapixel
  JPEG 2.4 s to 1.3 s. `/env/pagetime` gives each image's fetch and
  decode.
- **Module link digests (#1205).** Both compilers write a SHA-256 of each
  exported and imported function's type into a module, and the loader
  compares those where it compared a 32-bit fold of MD5. `emu -L`, or
  `1` written to `/dev/strictlink` (once, for good), refuses a link
  where either side has none. An emulator built before this loads
  modules built after it; `dis/` grows about 9.5%.
- **The soak runs kfs, gefs and video beside its network loads (#1176,
  #1179),** and a stalled network push records where it stopped and
  both ends' TCP.

### Security

- **A review of the cryptography, certificates, authentication and
  network services, and what it changes for an installation.** The
  fixes and their tests are in `CLAUDE.md`'s table. These are the changes
  that are not compatible with what ran before:
  - **Login (login(6)) is version 2.** logind and `getauthinfo` speak
    only it; an old end is told which version is spoken. A realm that
    ran the old `auth/logind` or `auth/countersigner` on a network
    should make a new signer key and enrol its users again.
  - **Certificates to sign again.** ML-DSA (`mldsa65`, `mldsa87`) and
    SLH-DSA certificates and signatures made before are refused: both
    now sign as FIPS 204 and FIPS 205 say. ElGamal keys of the old
    default group are refused. One Ed25519 or SLH-DSA certificate in 256
    (a digest beginning with a zero byte) is refused. Keys are unchanged
    except ElGamal's; signers issue again. Audit-log checkpoints signed
    before are verified with the build that made them.
  - **CNSA mode is a rule.** In it a signer key is ML-DSA-87 with a
    3072-bit group or it is refused, keys made by the old
    `createsignerkey -c` included.
  - **Both ends of an authenticated connection need this build.** The
    ssl algorithm is now confirmed under the shared secret and made part
    of the keys (version 2 of the exchange in auth(2)); old and new
    refuse each other and say why. Keyring's messages take a five-digit
    length, so a certificate of any algorithm fits one.
  - **Listeners.** A list of algorithms ssl(3) does not have is refused
    at start. `svc/auth` no longer starts `signer` or `countersigner`.
  - **keyfs** converts an old key file when it starts; the file is
    salted PBKDF2-HMAC-SHA-384 and AES-256-GCM, mode 0600.
  - **secstore** accounts move to a verifier that costs what the files
    cost; an old client and a moved account do not interoperate, and an
    old-format file is converted once with `auth/secstore m file`.
    `secstore-setup` wants eight characters and `-f` to replace an
    account.
  - **factotum** refuses keys its protocol cannot use (an empty
    password, a WPA passphrase under eight characters). The `infauth`
    protocol, which could not start, is gone.
  - **Removed:** the SSL 3.0 client (`ssl3`, `sslsession`; POP3 and
    webget use the TLS client), `$Crypt`, DES, `auth/ai2key`, X.509's
    and PKCS's encoders and unused arms, and C that nothing built.
  - **Interfaces:** `X509->verify_certchain` and
    `verify_certchain_roots` take the usage asked for; ASN.1 decoding
    takes DER only; `Random->randombuf` raises where it returned zeros;
    `IPint.bits` of zero is 0; a wstat naming another owner on a host
    file is an error.
  - **Feeds and services.** vid9p's `ctl` drives the playhead and names
    no source (`replay file` to `ctl` is gone; use `-r`); a network GPS
    source is a clock only when named `sync`; mail9p sends a compose
    whole or not at all; the registry lets only a service's owner change
    it.
  - **Slower by design:** AES in C is constant time, about half the
    speed for GCM where the processor has no AES instructions used
    (x86-64 as built, the Pi 3 and 4, RISC-V); an RSA private operation
    is blinded.
- **The source review's other tranches.** Each fix has a regression test
  that fails on the code before; the commit messages say what was wrong.
  - **TLS, 9P, name spaces, parsers and file servers (#1200).** A TLS
    server's handshake messages are taken once each and in order, its
    version and suite held to the configuration; Keyring refuses key
    strings that are not keys and Ed25519 signatures of a second
    encoding; auth, factotum and secstored refuse short messages and a
    PAK value outside the group; export(2), the mount driver and devssl
    hold a read to its buffer and a fid to one changer.
  - **The kernels' system calls and devices (#1201),** hosted and
    native: sizes and offsets no file has refused before use, `#U`,
    `#s` and the other devices a confined program can name bounded and
    locked, three ways a program outlived its group's kill closed, and
    locals changed after `waserror()` made volatile (clang, which builds
    every emulator but Linux's and every native kernel, gave the handler
    their old values).
  - **The Dis VM, builtin modules and `limbo` (#1202):** places where a
    program compiled by the stock compiler could get outside Limbo's
    type safety, a builtin trusting a size or object it was given or
    generated code keeping an address into an object that could be
    freed (print, `$Math`, `$Keyring`, `$IPint`, `$Draw`, `$Tk`,
    `$Tensor`, `$Bayer`, `$I420`).
  - **The agent confinement stack (#1205).** What the human or the
    harness decides can no longer be decided by text a model or remote
    content chose: the approval gate judges the parsed call that will
    run (`sms` and `dial` ask too); a task's staged changes are applied
    only to the folder the harness granted; a subagent cannot reach its
    parent's tool server, the model service or a tool needing approval,
    and ends with its parent; after `NODEVS` a program opens only its
    own name space's `#D` conversations. `git` is no longer in the
    default delegation budget. Memory and plans are per activity; the
    old shared stores are not carried over.
  - **What a peer, a radio or a device sends (#1185-#1191).** The native
    IP stack (Ethernet, ARP, ICMP, UDP, IPv6 extension headers and
    reassembly, TCP options and control arguments, the route table),
    USB (xHCI's completion residuals), Bluetooth, Wi-Fi, DNS and DHCP:
    lengths checked before use, a peer's numbers bounded, tables read
    under their locks. TCP's initial sequence numbers are a keyed hash
    (RFC 6528) and only a reset at the expected sequence number closes a
    connection (RFC 5961).
  - **logind (#1182, #1184).** Ten failed attempts for a name refuse it
    for 60 s, before any lookup or key exchange (NIST AC-7), counted in
    `/keydb/loginfail` by the name's hash. A missing, disabled or
    expired account is answered as a wrong password, after the same
    work, so names cannot be enumerated; the reason goes to the console.
  - **wikifs (#1196).** What anyone writes through `httpd -w` stays text:
    titles, links, headings and the edit form were written raw (stored
    XSS, `javascript:` links). An edit of an out-of-date version is a
    conflict again, the losing edit kept in the history.

### Changed

- **The old httpd is gone (#1193).** Lucent's HTTP/1.0 server and its
  modules under `services/httpd/` are replaced by the new one above.
- **`listen -A` runs each connection's command in a process of its own
  (#1183).** It ran in the listener's loop, so one idle client held up
  every other: `lib/sh/srv`'s logind and every `listen -A ... {export
  ...}` served one client at a time.

- **sdrfs(4)'s `iq` says its own format, so nothing is told the rate
  twice (#1094).** Each open starts with a header in audio(6)'s form
  (`rate`, `enc cu8`, `freq`, each a command `ctl` takes, padded to 4
  bytes), true for the whole stream: a write to `ctl` changing the rate
  or frequency ends every open stream after what it has queued, and a
  reopen on the held connection gets the new header. `sdr/fm` and
  `sdr/am` take their rate from it (`-r` is gone) and write audio(6)
  sound that `auplay` sets `audioctl` from (`-R` for raw).
  `sdr/rawiq -r rate [-f freq]` gives a headerless capture a header;
  `sdr/iqhdr < rec > /mnt/sdr/ctl` retunes the radio to a recording's.
  `ctl` takes `enc cu8`.

### Fixed

- **A signer set up from a fresh tree now works, end to end.** Found by
  driving two nodes at their consoles (`tests/host/twonode_auth_test.sh`):
  `svc/auth` asked for the master key and then served no login, keyfs
  having no `/mnt/keys` to mount on (no tree ships one: security-check
  refuses it) — keyfs now makes it, owner-only, before asking for the
  key; `auth/passwd` was dropped right after authenticating, keysrv
  having no `/mnt/keysrv` — the tree ships it.
- **A password typed ahead of its prompt is no longer echoed.**
  getauthinfo, changelogin, passwd, keyfs, secstore-setup, factotum
  and ftpfs printed the prompt before turning the console's echo off,
  so a paste or a quick typist showed the first characters of the
  password. Echo goes off first; `Login->readsecret` takes the prompt
  and prints it then (an interface change: its callers are in the tree).
- **The login screen unlocks in about half the time it took after the
  PBKDF2 change.** The secstore keys were made twice, by wm/logon and
  again by factotum (whose serving loop answered nothing meanwhile),
  and each time the old version's keys too (100000 HMACs), which an
  account moved to version 6 never uses. factotum makes its keys in the
  thread that saves, and the old version's keys are made only when an
  old account or file asks for them; factotum then lets them, and the
  password, go.
- **factotum makes a secstore account only where it can.** Any failed
  unlock made one on the machine's own disk, a wrong password and
  another machine's server included, and the user was told the setup's
  error rather than the server's: now only when the server is this
  machine's and says it has no account, and never over a verifier.
- **secstore no longer prints its progress** ("step 3: g^x mod p...",
  "ssl ok") on every connection; its errors are still said.
- **An idle emu no longer spins or holds memory after Charon, a camera
  or a video window.** Three causes, each enough to keep a core busy
  for as long as emu ran:
  - **The idle collector rests when there is nothing to free, whatever
    wakes.** Any allocation began its round again, so a proc that
    polls (a layers watcher, a page's timer) kept it running. A round
    now runs to its end; one that frees nothing rests 1 s, doubling to
    60 s; one that freed something, or a heap changed by a quarter,
    does not rest. `idle_poll_cpu_test.sh` (a page loaded, a poller
    beside it): 5 s of CPU in 15 before, 0 after.
  - **A layers(2) watcher ends with its window.** `Stack.stop` was a
    send that was lost unless the watcher was waiting for it, and a
    window that died never called it; each lost one read its directory
    twice a second for good. The stop is kept, and a watcher whose
    owner is gone stops itself.
  - **Closing Charon ends the page's scripts.** wm's Delete, Quit and
    Ctrl-Q left the page's realm, its own process group, running with
    its timers; the reaper meant to end it was killed with Charon, so
    the timers' procs (and 130 MB of heap) stayed. The session is
    closed on the way out and the reaper is in a group of its own. In
    a run on four real sites: 9 procs and 400 MB left and a core busy
    before, none, 8 MB and 2 s of CPU in 10 minutes after.
- **The login profile with no `HOME` (#737).** A hosted emu started with
  no `HOME` (a launchd or systemd service, `env -i`) stopped the profile
  at "null list in concatenation": no `~/.infernode` overlay, factotum or
  services. The home is now `$HOME` or the passwd entry's, kept as one
  name when it has a blank, and with neither the profile says so and
  goes on with `/usr/$user`.
- **The native kernels' clocks keep time (#1180).** Every ARM board ran
  slow (2.6 s an hour on a Pi 5, 4.5 on a Pi 3): the tick was rearmed
  after the next deadline and overrode it, and a tick an interrupt came
  late for was lost from the time of day. The time of day now comes
  from the hardware counter, as Plan 9's does, and every overdue tick is
  counted.
- **A text file of vid9p, vidjpeg or camsrv read in pieces is one text
  (#1210).** `status`, `fmt` and `ctl` were made again at each read, so
  a second read could come from a newer, longer text.
- **wm/tetris, About, wm/lens (#1177).** Tetris's keys work after New
  game; About's version no longer says its build twice; wm/lens
  magnifies instead of opening solid red.

## [0.10.1] - 2026-11-11

### Added

- **A video feed's frames as JPEG between machines, raw at both ends:
  videnc(1) and vidjpeg(1).** `videnc`, union-mounted after a feed
  (vid9p, camsrv), serves `jpeg/` beside its `frame`: `ctl` (the
  quality), `fmt`, `index` (frame N's offset and length in `data` at
  N*32) and `data`. A frame is encoded when first asked for, once however
  many read it. `vidjpeg`, on the viewer, serves vid9p's files again from
  a feed's `jpeg/`, so wm/camera, vidplay9p and vision(4) read it
  unchanged. From a Pi 5 to a Mac on Wi-Fi, a 480x270 street scene at
  6 fps takes about 40 KB a frame on the wire instead of 204, for a sixth
  of a core on the Pi. Under it, jpegenc(2): a baseline JPEG encoder of
  I420 frames in Limbo (25 ms a 480x270 frame on a Pi 5), and readjpg's
  `planes`, which decodes a 4:2:0 JPEG to I420 with no RGB between.
  `tests/jpeg_test.b` and `tests/vidjpeg_test.b` check them.

- **vid9p replays a `.y4m` file as a live feed: `vid9p -r file.y4m`, or
  `replay file.y4m` to its `ctl`.** Its frames come at the file's rate
  and start again from the first after the last, numbered on, so what
  reads the feed (vision(4), wm/camera, Matrix) sees a live source, as
  from camsrv or a host decoder, with `-w`'s window kept. It needs no
  host decoder, so a bare-metal board with no camera can serve one.
  A frame read past a live feed's window is now refused as `frame
  expired`, as camsrv refuses it: vid9p added ` (retention window)`, and
  wm/camera, vision(4), vidplay9p and Matrix's video pane, which match
  the words to go on from the newest frame, stopped instead (wm/camera
  showed "no camera"). `tests/host/vid9p_replay_test.sh` checks both.

- **The machines a name space reaches, drawn from it:
  `{while {} {ns; echo; sleep 1}} | ns2mmd | wm/page -s` (#1136).**
  `ns2mmd` turns ns(1)'s lines into a Mermaid flowchart: this machine,
  each machine a mount reaches (named by ndb), an edge for each mount
  with its service and mount point, marked when encrypted; a stream in,
  a chart out each time the name space changes. `wm/page -s` shows a
  stream of documents, each in the last one's place. An encrypted
  mount's source in a name space is its SSL conversation (`#D/0/data`),
  which nothing joined to its connection: ssl(3) has a new read-only
  file, `#D/n/lower`, naming the channel the conversation was pushed
  onto (`/net/tcp/3/data`), in emu and the native kernel. Mermaid text
  on standard input (`flowchart`, `sequenceDiagram`) is now known as
  Mermaid by its first bytes. `tests/host/ns_topology_test.sh` checks it.

- **A detector's boxes are drawn in a colour for each class.** A
  detection (vision(4)'s records) with no `colour=` of its own was drawn
  in the theme's accent, so people, cars and traffic lights were one
  colour. layers(2) now gives each class one of the theme's eight
  categorical colours (`pie0` to `pie7`), by a hash of its name, so it
  is the same colour in every frame, viewer and run; a record's own
  `colour=` still comes first. In wm/camera, Matrix's video pane and
  vidplay9p alike.

- **sdgsrv(1), a responder for sdg(2), as an experiment.** It serves an
  export over sdg's Noise datagrams, each session its own export and tags,
  so `tests/ninep_bench.b -U keydir` can measure sdg beside 9P over TCP.
  It has no cookies and no idle expiry (a session's procs stay until it is
  killed): it is for measuring, not deploying. `-d n` loses one data
  packet in n each way, for tests. `tests/sdgsrv_test.b` reads through
  sdg(2)'s own client: 1, 4 and 16 in flight, a slow file answered
  `pending`, two sessions, a reader killed mid-read, and eight reads
  through a server losing 1 in 20.

- **`drop N` in a CHAOS kernel's `/dev/chaos`** loses one IPv4 packet in N
  sent and one in N received on an Ethernet or Wi-Fi interface,
  machine-wide, so TCP and sdg can be measured under loss. It exists only
  in a kernel built with `-DCHAOS`.

### Security

- **ssl(3) is AES-256-GCM and HMAC-SHA-384, nothing else.** Every
  connection InferNode encrypts (mount, listen, styxlisten, cpu, login,
  secstore, the grid registries, the bare-metal cpu listener) now takes
  `aes_256_gcm` by default: each record sealed with its header authenticated,
  key and nonce by HKDF-SHA-384, record n's nonce n exclusive-ored in, so a
  record changed, cut, replayed, reordered or reflected is refused.
  `hmac_sha384` remains for integrity alone. `sha256` (SSL 2's hash, not an
  HMAC), `aes_128_cbc` and `aes_256_cbc` are gone, as is the padded record.
  Each direction must have its own secret of 32 bytes or more (the same both
  ways is refused); ssl(2)'s new `secrets` makes a shared secret into one for
  each way, which auth(2), login(2), logind, secstore and secstored use. This
  is not compatible with older peers: both ends must run this release.
  crypt(1) uses AES-256-GCM with PBKDF2-HMAC-SHA-384 and a salt per file (its
  old `md5/ideacbc` default no longer existed in the device). 9cpu, import and
  9export refuse encryption, as Plan 9's p9sk1 key is 56 bits; without `-e`
  they run in the clear.

- **Every generator InferNode has is NIST's HMAC_DRBG.** The native kernels'
  (`os/port/random.c`, behind every key, `#c/random` and `#c/notquiterandom` on
  bare metal) and the emulator's (`libsec/genrandom.c`, behind every key and
  `#c/notquiterandom`) were ChaCha20, which no NIST or CNSA list admits as a
  generator. Both are now HMAC_DRBG with SHA-512 (SP 800-90A Rev. 1), one
  implementation (`libsec/hmacdrbg.c`) checked against NIST's CAVP vectors
  before its first output. The kernels' is instantiated from 64 bytes of
  hardware entropy and a 16-byte nonce under SP 800-90B's repetition-count and
  adaptive-proportion tests (a kernel that fails the vectors panics); the
  emulator's from the host's generator, reseeded every 1M bytes, every 65536
  requests and after a fork, and gives nothing rather than fall back when the
  host has no generator. `tests/host/kernrandom_test.sh` checks the kernels'
  against 60 of NIST's vectors, `tests/host/emurandom_test.sh` the emulator's.

- **Login takes AES-256-GCM in CNSA mode.** The key exchange with a signer
  (login(2), logind(8)) sealed its Diffie-Hellman value with ChaCha20-Poly1305,
  which CNSA does not admit. A client in CNSA mode (`/env/cnsamode`) now seals
  it with AES-256-GCM under a key from HKDF with SHA-384, and says so by its
  IV's length (44 bytes, not 32); a signer takes either, and in CNSA mode
  refuses ChaCha20-Poly1305 with a message saying why. Clients not in CNSA mode
  are unchanged. login(6) describes the protocol as it is.

- **AES-GCM's GHASH takes the same time whatever it hashes.** It looked up a
  table by nibbles of the running hash, which a cache shared with an attacker
  shows. It is now PMULL where the processor has it, and otherwise integer
  multiplication that indexes nothing, after BearSSL's (MIT). With the AES
  instructions for its counter mode too, AES-256-GCM is 1444 MB/s on an
  M-series Mac (171 before) and 476-569 MB/s on a Jetson Orin. The native
  kernels take the ARMv8 AES, PMULL and SHA-256 instructions too where
  `ID_AA64ISAR0_EL1` says the core has them: on a Pi 5 AES-256-GCM is 361
  MB/s (64.9 in C), AES-256-CBC 496 (133), SHA-256 703 (148), and ssl(3)'s
  `aes_256_gcm` 258 MB/s. The Pi 3 and 4 have no such instructions and keep
  the C, constant time and faster: 42.0 MB/s on a Pi 4 (37.6), 20.3 MB/s
  on a Pi 3 (19.4). `tests/host/armcrypto_test.sh` checks it against
  438 of OpenSSL's answers in each configuration and, with valgrind, its
  constant time; `tests/libsec_kat_test.b` checks Keyring's AES-GCM,
  AES-CBC and SHA-256 against answers made elsewhere in the native kernel
  itself (it found the counter mode's last part-block wrong under QEMU
  from a compiler-vectorised loop, now done through a whole block).

- **A Prog killed in a 9P call over an encrypted mount no longer takes
  the mount down for everyone else.** The killed call's flush is written
  through devssl, and the kill, still pending, interrupted that write
  before any of the record was sent; devssl hung the connection up for
  any error in a write, so every later request on the mount failed with
  "inappropriate use of fd". A pending interrupt is now raised before a
  record is begun, and only a record begun and not sent whole hangs the
  connection up. And the flush is sent: what was pending was a second
  interrupt for the kill already being handled, and devmnt now clears it
  before a killed call's flush, clunk or remove, which its watch still
  bounds. Unsent, the server kept the killed read's fid and the client
  gave its number to the next walk, so the file could not be opened
  again ("fid in use"), over any mount. Changing a vision(4) session's `place` while it follows
  a feed mounted from another machine did this. `tests/host/ssl_killedcall_test.sh`
  checks it. The native kernel's devssl has the same write path; it is
  not changed here.

- **The Claude and Codex gateways' Python dependencies are pinned
  exactly, past the fixes OSV reports.** `tools/claude-gate` and
  `tools/codex-gate` name aiohttp 3.14.5 and claude-agent-sdk 0.2.179, not
  a lower bound an old environment already met, and their serve scripts
  install the requirements on every start, so a persistent virtual
  environment made before a fix is brought up to it. Security Analysis
  audits each gateway's resolved dependencies against OSV
  (`pip-audit`), Dependabot keeps the pins current, and
  `tests/host/gateway_dependencies_test.sh` checks both.

### Fixed

- **`sys->fversion` gives the message size agreed.** It gave back the size
  it was asked for, whatever the server and the channel allowed: over devssl,
  where a mount takes 32512 bytes at most, asking for 64K was reported as 64K.
  The mount itself always used the size agreed; what read the result was told
  otherwise (ninep_bench's "asked msize X, got Y" never fired, and
  `ninep_msize_test` asserted the 64K it was echoed). Emulator and native
  kernels alike.

- **9P mounts carry messages larger than 8K.** A mount offers 64K on a
  plain connection and 32512 bytes on an encrypted one (`mount -k`,
  `-C`, listen's connections), and gets what the server takes. Over the
  wire from a Jetson to a Raspberry Pi, a single reader went from 5.6
  to 10.4 MB/s encrypted.

- **Stat works whatever message size a client offers.** exportfs gave
  a stat the rest of the message as its room in a 16-bit field, so a
  client offering more than 65544 bytes (Linux's v9fs offers 512K) had
  every stat refused, "stat buffer too small". This, not devssl, is why
  raising the size was reverted in May (INFR-214).

- **Replies on an encrypted connection are not interleaved.** devssl
  sent a write longer than about 32K as pieces locked one at a time, so
  two replies written at once could interleave, and the client matched
  replies to the wrong requests ("unexpected reply tag") until the
  mount wedged. Every server built before this release has it, which is
  why an encrypted mount offers no more than 32512 bytes.

- **Mermaid flowcharts: quoted labels, `<br>` line breaks, edges round
  the nodes in their way, and room for edge labels.** A label in quotes
  (`a["a [b]"]`, `-- "AES-256" -->`) is read to its closing quote, so it
  may hold brackets, pipes and dashes; it kept its quotes, and a dash in
  an edge's quoted label lost the edge. `<br>` and `<br/>` break a
  label's lines, in nodes and on edges. An edge that skips a layer goes
  round the side, as one against the flow does: it ran straight under
  the node between, hidden. The gap between layers is wide enough for
  the edge labels in it, which the nodes either side were drawn over,
  and edges bending into one node keep their labels apart, each where
  it leaves its own source's row. `tests/mermaid_flow_test.b` checks
  each.

- **listen(1) can be started again while a connection it made is
  open.** Each authenticated connection kept a copy of the listener's
  file descriptors, the announcement's among them, so a listen killed
  and started again on the same address was refused ("address in
  use") until every connection it had made ended, and the address
  stayed announced with nothing taking connections. A connection now
  keeps only its own files.

- **vid9p exits when its client hangs up.** When its 9P channel ended
  it went on serving nothing, its ticker with it, for ever; under
  `listen -A`, which runs a connection's command in the listener, no
  second client was served at all. It now takes a process group of its
  own and ends it, feeder and host decoder included, with the channel.

- **TCP over a native kernel's loopback no longer drops most of what it
  sends.** The loopback interface's queue held 128K for both directions
  of every conversation while TCP's windows are 512K, so a bulk transfer
  overflowed it: on a Raspberry Pi 4, 95% of loopback packets were
  dropped and TCP spent its time retransmitting. With a 2 MB queue none
  are dropped, and a transfer between two programs on one board went
  from 9-30 MB/s to about 500.

- **An encrypted 9P mount survives its readers being killed.** Viewers
  of a feed come and go, and each one killed in the middle of its reads
  could break the mount for everyone else on it. Four causes, found by
  `ninep_disconnect_test`, which kills readers at random moments, round
  after round, and failed at its first round before:
  - devssl hung up its connection when a writer was interrupted. A 9P
    client killed while sending its request took the mount down with it
    ("inappropriate use of fd"). Records now go through a queue to a
    writer of their own in the emulator, so none is ever left half
    sent, and an interrupt after a record is queued is no reason to
    hang up (native too).
  - The emulator threw away what a socket read or write had done when
    an interrupt arrived during it: bytes read off the connection were
    lost, and devssl's next record failed its digest ("bad digest").
  - A tag was used again while a flush naming it was still out, so the
    server flushed the wrong call and replies went to the wrong calls:
    an Rclunk to a Twalk, an Rwalk to a Tclunk ("too many QIDs
    returned by walk", "unexpected reply tag"). Native too; this is how
    a board's feed went out of step after many viewers left.
  - A clunk or walk given up on unanswered left its fid to be used
    again while the server might still hold it ("fid in use"). Native
    too.

- **Recognition boxes no longer freeze when a session's settings
  change.** Moving a vision session to another place (`place dla0`),
  or changing its threshold, classes, model or rate, starts a new
  follower for the same feed, and stopping the old one told every
  waiting reader the feed had ended. A layer bound into a camera's
  (wm/camera, Matrix) stopped there, its boxes frozen, until it was
  unmounted and bound again. Readers now go on to the new follower's
  frames.

- **A native kernel's TCP no longer sends past its peer's window.**
  When more was in flight than the peer's window allowed -- which
  happens whenever the peer's right edge draws back even a byte, as a
  scaled window rounded to its granularity does (Linux's too) -- the
  sender's usable window, unsigned, wrapped to 4G, and it sent full
  segments hundreds of K past the window. The receiver dropped them all
  and the sender recovered one segment a round trip. Any connection
  whose receiver fell behind its sender could hit it: devssl over a Pi
  4's loopback with 24K or 32K records ran at 1 MB/s; with the fix,
  24-67 MB/s (SHA-256) and 18-35 MB/s (AES-256-CBC with SHA-256), as
  with 16K records.

- **sdg(2) reads no longer fail with `reply gone` when a packet is lost.**
  The brick and sdgsrv move their floor up whenever a request id arrives
  more than 64 beyond it, so with several reads in flight at LAN rates a
  lost request was abandoned before its 40 ms retransmission. A request
  that would be 64 or more past the oldest still unanswered now waits, in
  order, until the window allows it (STYX-DGRAM Rev S7), and sdgsrv
  answers `pending` for a request still running after the window has
  passed it. `sdgsrv_test`'s Lossy fails without this, under `-c1` and
  `-c0`.

### Performance

- **Video feeds are read with several reads in flight.** wm/camera,
  vidplay9p, Matrix's video pane and vision(4)'s feed follower read a
  frame as four reads of its pieces at once (`parread(2)`), so a frame
  over the network waits about one round trip, not one per message. A
  Raspberry Pi 4 reading 720p from a Pi 5 over an encrypted mount went
  from 67 to 39 ms a frame (15 to 25 frames a second).

- **AES and SHA-256 by the ARMv8 instructions.** On Apple Silicon and
  on arm64 Linux and Android processors that have them (getauxval's
  `HWCAP_AES`, `HWCAP_SHA2`), libsec's AES-CBC, AES blocks and SHA-256
  use the Cryptography Extension instead of tables and C. On an M-series
  Mac AES-256-CBC went from 234 to 1640 MB/s and SHA-256 from 442 to
  2298 MB/s; an encrypted devssl session (AES-256-CBC with SHA-256)
  from 140 to 579 MB/s. On a Jetson Orin, AES-256-CBC 138 to 1077 MB/s
  encrypting and 142 to 2118 decrypting, SHA-256 163 to 828. Results
  are byte for byte the C's (`tests/host/armcrypto_test.sh`). The native
  kernels use them too where `ID_AA64ISAR0_EL1` says the core has them
  (a Pi 5; see AES-GCM's entry under Security).

- **The native kernels' TCP recovers from loss faster.** After a
  retransmission the slow-start threshold is half what was in flight
  (RFC 5681), not one segment, so the window doubles back instead of
  growing a segment a round trip; and the least retransmission timeout
  is 200 ms (Linux's), not 500. Reading 720p frames from a Raspberry
  Pi 5 with four reads in flight while a bulk download shared its path,
  65 frames came through in the time master's kernel took 46 and 48,
  and the slowest frame took 2.4 s to master's 3.3 and 5.4. With no
  competing traffic nothing changed.

- **The native kernels' TCP finds a loss from its peer's SACK blocks.** It
  parses them (RFC 2018), counts an ACK at `snd.una` that SACKs new data as
  a duplicate whether or not it carries data, and takes a segment for lost
  once more than three segments' worth above it are SACKed (RFC 6675). A
  9P peer sends its ACKs with its next requests and a receiver SACKs what
  follows a hole in one or two ACKs, so three plain duplicates rarely came
  and three losses in four waited for the retransmission timer. An 18 MB
  read by eight readers from a Pi 4 at 1% loss each way takes 6.5-8.4 s,
  not 28-34; with no loss nothing changed. At 5% neither finishes in a
  minute: recovery is still one segment at a time. `kernelpins_test.sh`
  pins the rule.

## [0.10.0] - 2026-11-09

This release adds a native kernel for the Raspberry Pi 5, and runs Dis
on every core of a board: one VM a core, each with its own heap and
collector. A Camera Module 3 on a Pi 4 is a live video feed at
`/mnt/video/0`, and object recognition is a file system,
`/mnt/vision`, on a board's CPU or a Jetson's GPU; the old `$GPU` and
`gpusrv` are gone (see Breaking & behavior changes). A file on the card
puts a board in CNSA 2.0 mode.
A keyboard on the screen, `wm/osk`, makes touch screens usable on the
Pi, iOS and Android, and on the Pi a finger now scrolls and reaches
context menus. GPS receivers and RTL-SDR radios are served as files,
with a moving map and FM and AM demodulators. The security hardening
begun after 0.9.0's review is finished: the network stack, agent
containment, constant-time elliptic-curve and modular arithmetic, and
a bare-metal random number generator that takes keys only from the
hardware. Inbound TCP connections to a bare-metal board are no longer
reset partway through. Upgrading is recommended for every 0.9.0
installation, especially bare-metal nodes and systems that ran
`voice/listen`.

### Breaking & behavior changes

- **The February GPU experiment is removed: `$GPU`, `gpusrv`,
  `/mnt/gpu` and the Veltro `gpu` tool (#1115).** vision(4) replaces
  them: `/mnt/vision` in place of `/mnt/gpu`, `visionfs` in place of
  `gpusrv`, and on a Jetson `trtsrv` in place of the TensorRT `$GPU`
  module. Agents use the `vision` tool. The emulator no longer has a
  GPU build option (`emu/Linux/mkfile-gpu-*`), and `lib/gpu`'s plans
  are gone. A TensorRT engine for trtsrv is built with `mkengines.sh`.
- **The Veltro `vision` tool no longer sends pictures to the cloud
  (#1115).** It used to describe a picture through the Anthropic API
  (`--cloud`, and as a fallback when no GPU was mounted), or run a
  model on `/mnt/gpu` (`--local`). Now it returns only what the
  detector at `/mnt/vision` finds, as records, and fails if nothing is
  mounted there. There is no fallback. Its options are `-c` (classes)
  and `-t` (threshold).
- **Matrix's `video-overlay` is retired (#1115).** A bound layer
  replaces it. Load `video-player` or `video-live`, and
  `bind -a DIR /mnt/video/0/layer` whatever is to be drawn on top. The
  composition's comments show the line.

### Security

- **`brick(1)` keeps a styxbrick's credentials in factotum, and its TLS
  and lease handling are hardened (#1111).** The four commander secrets
  move out of ordinary profile files into purpose-scoped factotum keys;
  factotum's sync is a real durability barrier, and pairing is local
  first, serialized and safe to retry. TLS client authentication
  reloads its key from factotum encrypted, so no private scalar appears
  in the name space, and handshakes and provisioning check the same
  strict SPKI pin and refuse malformed or non-canonical DER. The D2
  lease's release/renew race, counter lock, transport state, frame
  bounds, rollback and lease validation are fixed. What remains open
  (BLE admission when built with BLE, reconnect floods, unattended
  provisioning on bare metal) is in `docs/PR-1015-SECURITY-REVIEW.md`.
- **The formal-verification claims are narrowed to what the artefacts
  establish, and the TLA+ small configuration now reaches a copy.** The
  exhaustive small TLC run (2 processes, 3 pgrps, 3 channels) never
  executed a namespace copy: each pgrp costs two channels and a fork is
  enabled only while two remain, so `pgrp_parent` was 0 in all 19.3M
  states and every isolation invariant held vacuously. The small
  configuration is now 2 processes, 2 pgrps, 5 channels, and
  `run-verification.sh` refuses to run unless TLC can reach a copy and a
  post-copy mount (probes in `MC_Namespace.tla`). The 3.17B-state medium
  run is described as the incomplete breadth-first search it is. The
  READMEs, `METHODOLOGY.md`, `SECURITY.md` and `DESIGN-PRINCIPLES.md` no
  longer say "proven" or "formally verified containment": the TLA+ and
  Promela models cannot express shared mount structure, the CBMC
  `pgrpcpy` harnesses are one concrete mount each, the lock-ordering and
  exportfs assertions cannot fail, CBMC does not check constant time,
  and CI runs no LTL. `formal-verification/README.md` has a "What this
  does and does not establish" section to cite instead.
- **IPv4 fragments cannot claim bytes that were not received.** Reassembly now
  validates and trims every fragment to its IPv4 total length, rejects lengths
  beyond the received block, rejects invalid fragment alignment, and caps the
  assembled extent before handing a packet to ICMP, TCP, or UDP. The flaw is
  inherited from upstream Inferno; the final Bell Labs Plan 9 source has the
  same trust error, while 9front's receive path has used received block lengths
  and capped completed assemblies since 2019.
- **TCP out-of-order storage is bounded by both bytes and Blocks.** InferNode
  now carries 9front's receive-window byte limit and MSS-derived packet-count
  limit, including segments inserted at the head of the resequencing queue.
  This is an upstream Inferno omission; 9front has carried the limits since
  2013.
- **Malformed transport and ICMPv6 packets are rejected before indexed or
  trimmed access.** UDP lengths smaller than the UDP header, TCP data offsets
  larger than the IP payload, and truncated neighbor solicitation or
  advertisement bodies are dropped. These checks port applicable 9front fixes
  `7838d689` and `9211c6c5`.
- **Inherited IP and mount boundary checks are current.** Negative IP device
  attaches are rejected before indexing a stack, conversation permissions and
  accepted-call ownership are enforced under lock, authentication fids must
  belong to the mounted connection, mount-cache data comes from immutable
  kernel replies rather than mutable caller buffers, and completion cannot race
  request recycling. Protocol conversation counts are capped to the qid field;
  IPv6 lifetime comparisons cannot wrap, TCP backoff cannot roll over, and UDP
  transmits checksum negative zero as `ffff` rather than the IPv4 “no checksum”
  value.
- **Interface teardown and authentication proxy errors fail cleanly.** Native
  IP configuration now releases interface/self-cache locks when medium hooks
  fail, completes fallible address removal before publishing an unbound
  conversation, and does not leak IPv6 prefix metadata. Factotum proxy framing
  rejects a non-growing `toosmall` request instead of constructing an invalid
  input slice, and internal fd close rejects out-of-range descriptors.
- **Inherited SSL, capability, and 9P identity checks are current.** Opening an
  existing SSL conversation now applies its owner/other mode correctly;
  presenting a capability as the wrong source user cannot consume it; legacy
  Styx servers bound oversized replies to the negotiated message size; and
  persistent 9P authentication verifies factotum's caller identity.
- **Authentication RPC concurrency is bounded.** Factotum refuses a seventeenth
  active RPC worker, preventing unauthenticated connection attempts from
  pinning an unbounded number of protocol processes.
- **Untrusted image data cannot cross decoder or geometry bounds.** Compressed
  image transforms stop at the supplied buffer, the LZ history starts zeroed
  instead of disclosing stack contents, and image allocation/load paths reject
  rectangles whose size or offsets overflow. Window stacking checks every image
  before dereferencing its layer, and zero or negative full-circle arcs take
  bounded special paths. This ports the applicable 9front draw hardening through
  `e252b1b9`, `c4f5b99c`, `d7538ebb`, `e8228856`, and `0fea8e09`.
- **Certificate and X25519 inputs fail closed.** BER decoding stops at a fixed
  recursion depth instead of allowing a crafted certificate to exhaust the
  interpreter stack, and the common X25519 primitive rejects low-order peer
  keys that produce the RFC 7748 all-zero shared secret. This covers TLS 1.2,
  TLS 1.3, and hybrid key agreement callers.
- **The common cryptographic generator uses rekeyed ChaCha20.** The inherited
  two-key 3DES X9.17 state has been replaced with a 256-bit ChaCha20 state that
  rekeys itself before each response and advances a per-call nonce. Hosted
  seeds come from the operating-system CSPRNG; native seeds come from the
  platform hardware generator.
- **Voice exports require keyring authentication and expose audio only.** The
  original `voice/listen` script anonymously exported all of `/dev`, allowing
  a network peer to inject input and operate control devices. It now constructs
  a fresh export containing only `audio` and `audioctl`; raw and Opus listeners
  and dialers explicitly select their keyring. There is no anonymous remote
  mode in the shipped voice scripts; acceptance tests use a process-local 9P
  pipe and open no listener. Provision a signer and peer auth information with
  `auth/createsignerkey` and `auth/mkauthinfo` before using voice on a fresh node.
- **Exec cleanup owns the whole descendant group tree.** `/prog/N/ctl` accepts
  `killtree`, which kills N's group and every descendant group. The exec tool
  uses it on deadlines and output caps, so a confined command cannot survive by
  calling `NEWPGRP`.
- **Approval and messaging surfaces are content-bound.** Lucifer grants a gated
  call only for the exact `Allow` action, not delivered task/message events or
  conversational text. Message pending entries show a losslessly escaped,
  immutable body, and approval sends that exact body.
- **Namespace checks match the host filesystem and actual parent authority.**
  Policy comparisons are ASCII case-insensitive for case-insensitive hosts;
  bare `/chan`, `/fd`, `/usr`, keyring paths, and numbered `/mnt/toolctl.*`
  and `/tool.*` aliases are rejected. A parent root grant no longer authorizes
  a child path the parent cannot see, and `/usr` grants mask both keyring and
  secstore credentials. Confined `NODEVS` processes cannot follow host symlinks
  out of a granted tree.
- **mc9p responses and filesystem authority are scoped.** One client can no
  longer read or replace another client's endpoint response. The `fs` domain
  requires a non-root `-r` directory, rejects requests outside it, and applies
  `NODEVS` so host symlinks cannot escape it.
- **The rest of the review's findings, and the 9front audit, are
  closed (#1032, #1082, #1096, #1099).** The native kernel's TCP keeps
  window scaling, half-open cleanup and ACK and window checks bounded
  after the multi-VM merge. Veltro's confinement hides `/dev/vm`, and
  `NODEVS` refuses a direct attach of `#X`, since `vm(1)` makes a fresh
  process group. A revoked program stays revoked across a caught 9P or
  name-lookup error, and a killed mount call waits for one flush, no
  more. Hostile USB HID descriptors cannot overflow report sizes,
  counts or the multi-touch contacts kept. `docs/9FRONT-SECURITY-AUDIT.md`
  records 204 source-traced 9front candidates and what was done with
  each; the one residual is that secure memory is not scrubbed on a
  warm reset.
- **gefs refuses hostile disk metadata (#1101).** A checksum-valid but
  hostile disk could index past Limbo bounds, hang a mount or check in
  a cycle of allocation logs or dead lists, or point outside its arena.
  All metadata is now validated before use, reads and writes are
  bounded to the device and the arena, cycles are found, and the crash
  journal is mode 0600, not 0644. The disk format is unchanged. gefs
  has no authentication of its own: put it behind an authenticated
  export. `docs/GEFS-SECURITY-REVIEW.md`.
- **Agents cannot leave their name space through Xenith, and the Claude
  gateway no longer hands them the user's notes (#1087, #1096).** A
  window an agent made could be named after any file, and `ctl
  name`/`put` had Xenith, in its own unrestricted name space, write
  it; `get` read one. The xenith tool's `create` now takes a label
  (`/+label`), its `ctl` takes layout and display commands only, and
  another window's body is readable only for `+Errors`. claude-gate's
  sessions loaded the host user's Claude Code memory and git status for
  the gateway's working directory; each turn now runs in an empty
  private directory of its own with those off.
- **Elliptic curves and modular exponentiation in constant time (#1061,
  #1066, #1067).** P-256 is rewritten and P-384 added in `libsec/ecc.c`,
  and secp256k1 rewritten, all on Montgomery arithmetic with complete
  addition formulas and fixed-window scalar multiplication, so no
  branch or address depends on a secret; secp256k1 signs with RFC 6979
  nonces and low S. `libmp`'s `mpexp` uses a Montgomery fixed window
  for odd moduli. Each has known answers from OpenSSL or Python and a
  valgrind constant-time check (`ecc_test.sh`, `secp256k1_test.sh`,
  `mpexp_test.sh`). The TLS 1.3 client offers P-256 and P-384 and
  answers a HelloRetryRequest for either (`tls_hrr_test`).
- **A bare-metal board can join a CNSA-mode fleet (#1093, #1099).** The
  handshake asked for `CNSAMODE` through `getenv`, which on bare metal
  always said no, so a Pi used ML-KEM-768 and could not authenticate
  with any CNSA-mode machine (`bad ml-kem public key length: this node
  is in CNSA mode`, from the other side). With a file `cnsamode` on its
  card, every authenticated connection uses ML-KEM-1024; without it a
  board uses ML-KEM-768, as before, and it is off by default. Both ends
  must agree, and a mismatch is refused saying which side is in CNSA
  mode. Boot turns it on through a kernel switch (`cnsamode on` on
  `/dev/sysctl`), not `/env`, which any process can rewrite: the switch
  is one way and refused once anything has authenticated without it.
  Boot also sets `/env/cnsamode`, as the hosted emulator does, where
  CNSA mode is still the `CNSAMODE` environment variable. The native
  `sysctl` `console on|off` works too: it refused `console off`, and a
  bare `console` misread its arguments inside the kernel.
- **Bare metal: a key is made only from a hardware generator.** A board
  with no working generator (the Pi 4's RNG200 not answering, the
  PolarFire's nonce service refusing, a QEMU virt without virtio-rng)
  handed libsec's key generators, `#c/notquiterandom` and `#c/random` a
  counter stirred with the time, after one line on the console; the
  PolarFire did the same, silently, if its service stopped after boot.
  On a board that means a driver or address map at fault, and on a Pi 5,
  which no emulator models, it could only mean that. Now `hwrandom`
  never makes bytes up: it says -1 when there is no generator, and
  `genrandom`, `prng` and `prngtry`, which every board copied, are
  `os/port/random.c`'s, waiting for real bytes and saying why every five
  seconds (`prngtry` answers -1 at once, as libsec.h says). The kernel
  still boots and its network still works: nrand, for port and sequence
  numbers, no longer waits on the pool. What reads `/dev/random` waits
  with the keys: the first-boot login, and DNS, whose query ids come
  from it. An emulator that has nothing better passes `insecurerandom`
  on its command line and gets the counter, labelled; the harness and
  `tests/host/piimage_boot_test.sh` do for QEMU's `raspi4b`, and the
  Icicle Kit's tree says it. A `virt` boot with no virtio-rng checks
  both ways.
- **Bare metal: the Pi's generator is read one word at a time under a
  lock.** The Pi 3 and Pi 4 drivers tested for a word and read it with
  no lock, on four cores with preemption: two readers could both see
  one word waiting and both read it, and what an empty FIFO reads as is
  not documented. The test and the read are now one step under a spin
  lock, as `virt` and the PolarFire already did.
- **Bare metal: the RNG200's own health test is heeded.** The Pi 4's
  generator says in its interrupt status when its NIST health test has
  failed; nothing read the register. A failure now resets the block before another word is taken from it, and says
  so. The driver is `os/bcm/rng200.c`, for the Pi 4 and the Pi 5, with
  the board's `io.h` naming where it is.
- **Bare metal: one ChaCha20 generator, keyed from the hardware, behind
  every reader (#1059).** `#c/random`, `#c/notquiterandom`,
  `genrandom`, `prng` and `truerand` read ChaCha20 with fast key
  erasure, keyed by SHA-256 of the old stream and 32 hardware bytes and
  reseeded every second or megabyte. Readers got the hardware's raw
  output before, at its speed (45 KB/s from `/dev/random` on a Pi 4).
  Nothing is returned before the first hardware seed; a dry generator
  keeps the old key for ten minutes at most; a stuck or repeated seed
  is refused; and a key waiting for the generator no longer holds the
  Dis VM (a Pi 5 with no generator froze VM 0 and its console).
  `tests/host/kernrandom_test.sh`.
- **How long a release gets security fixes is stated (#1050).**
  `SECURITY.md`: the latest release gets fixes, and the one before it
  until six months after the latest came out, Pi card images included.
  Fixes come as a new signed release; nothing updates itself. Every Pi
  card carries a `README.txt` saying so, that there is no default
  password, what is offered on the network, and where to report a
  problem privately.

### Raspberry Pi and bare metal

- **The Raspberry Pi 5 has a native kernel (#1046).** BCM2712 and its
  RP1 I/O chip, with no host OS: four cores, the JIT, all 8 GB,
  multi-core Dis, SD, gigabit Ethernet (946 Mbit/s in, 930 out), USB,
  Wi-Fi, Bluetooth (pairing, L2CAP, LE scan), GPIO with edges, I2C
  (`#J`), SPI (`#Q`), PWM (`#W`), the real-time clock, the fan, the
  power button, NVMe at PCIe gen 2 (370 MB/s read) and booting from
  it, and Lucifer on either HDMI port. `jitbench` takes 6.0 s, against
  a Pi 4's 10.4. One board has run it, a Pi 5 8GB rev 1.0, in two
  12-hour soaks with every device busy and no panic. `os/bcm2712/README.md` is
  the guide and `os/bcm2712/INVENTORY.md` says what is proved, feature
  by feature. No emulator models a Pi 5, so CI builds the kernel but
  cannot boot it.
- **A Pi 5 card image is attached to the release.**
  `infernode-0.10.0-rpi5.img.xz` is built by the release job and
  checked as the boot ROM and firmware read a card (`piromcheck`), and
  by `piimage_test` as the other boards' cards are (#1125).
- **Shared kernel fixes the Pi 5 found (#1046).** Core 0 idled in `wfi`,
  which the `sev` that wakes a core does not end, so a process that had
  to run there waited for a clock tick; with #1032's IP hardening
  gigabit input fell to 300 Mbit/s. Every core now idles in `wfe`.
  `runproc` no longer spins on the run-queue lock at `splhi`, starving
  `ready()`. A process preempted between winning a spin lock and
  raising its priority no longer deadlocks a spinner on its core
  (`lock loop ... held by pc 0x0`, #640, #1069). The audio jack's fuzz, a
  fractional clock divider, is gone. kfs marks itself clean when idle,
  so a reboot or a power cut while idle needs no check.
- **Dis on every core (#1038).** The native kernel runs one Dis VM per
  core, each with its own interpreter, scheduler, heap, collector and
  module table. Programs in different VMs share only the kernel: files,
  pipes, 9P and served names. Within a VM nothing changes, so its
  soft real-time behaviour is as before, and crossing between VMs
  costs no more than talking within one. `#X` (`/dev/vm`, `vm(3)`)
  has a `ctl` and each VM's `run` and `status`; `vm(1)` runs a program
  in a chosen VM; the card's `vms` file places programs at boot; and
  `vmstress` stresses them. 24-hour soaks on a Pi 4 and a 3B+
  started 450,000 programs and made 16,500 kills across VMs, with none
  failed. The soaks found, and this fixes, a module swept by its VM's
  collector while it waited for the JIT's lock, and a kill from one VM
  into a program inside another's served file corrupting both heaps.
- **Inbound TCP connections to a board are no longer reset partway
  through (#1110).** On every Raspberry Pi, a large transfer into the
  board could be cut off with "connection reset". The native kernel's
  `canrlock` failed whenever another reader held the lock for a moment,
  with no writer anywhere; IP output took that as "no route" and closed
  the live connection. It now refuses only while a writer holds or
  waits. On a 3B+, 64 MB transfers went from about 1 in 15 reset to
  none in 180. Packets arriving beside other network activity were
  dropped the same way, as lost fragments of large datagrams: the 3B+'s
  reassembly timeouts in a test burst went from 29 to 0.
- **A 3B+ under heavy incoming traffic no longer crashes while its USB
  channels are only busy (#1117, #723).** It panicked ("miller is a
  lazy git") when no USB host channel was free at that moment, counting
  busy channels with ones retired as stuck. It now waits for a channel,
  and puts a retired one back once it has halted. Only when every
  channel is stuck does the board restart, which brings its network
  back.
- **The Pi 4 camera (#1085).** A Camera Module 3 on the Pi 4's camera
  connector is a live video feed at `/mnt/video/0`, served by the new
  `camsrv` in the same files as other video sources, so anything that
  shows a feed shows the camera. Pictures are 576x324 or 1152x648, 30
  frames a second by default, with automatic exposure and white
  balance, and focus set by hand or by a one-shot autofocus. The camera
  is powered only while something reads it. A camera mounted sideways
  or upside down is turned with `rotate 0`, `90`, `180` or `270` on
  camsrv's ctl file, or `-r` when it starts, and every reader gets the
  picture upright. The kernel keeps only the mechanism: `#V` is the
  CSI receiver (`/dev/unicam`) and `#J` the camera connectors' I2C bus;
  the sensor, exposure, white balance and focus are in Limbo. See
  camsrv(4). A 24-hour soak on a Pi 4 ran at 30 frames a second
  throughout.
- **`wm/camera`, a camera window (#1085).** It shows the feed, starting
  `camsrv` if nothing is serving one. `+` and `-` move the focus, `a`
  autofocuses, `q` quits. Hidden by the window manager, it lets go of
  the feed and the camera switches off; shown again, it picks the feed
  back up. With no camera it says so in the window. See wm-camera(1).
- **The camera from the card, and from another machine (#1085).** A file
  `camera` on a Pi 4's card, holding camsrv settings one per line (for
  instance `rotate 90`), starts the camera at boot, already set up, for
  every session on the machine; without the file nothing starts
  (`docs/BAREMETAL.md`, section 5). Because the feed is files, another
  InferNode can mount it over an authenticated, encrypted 9P connection
  and show it in its own `wm/camera`. For now the Pi has to be told to
  offer it: run `listen -a aes_256_cbc -a sha256 'tcp!*!5650' {export
  /mnt/video &}` on it, and the listener lasts until the next reboot.
- **Touch screens on the Pi (#1097).** A finger was button 1 and nothing
  else. Now, on the DSI panel and on a USB touchscreen alike, a finger
  held still for half a second is button 3, which reaches every context
  menu, and two fingers dragged are the wheel, as on a phone. Lucifer's
  namespace browser scrolls by a drag and takes a tap where it was
  pressed; ftree's folders open from their name's first letters, not
  only their 14-pixel triangle; a double tap may land 32 pixels from
  the first. USB multi-touch digitizers are read.
- **The native kernels copy memory eight bytes at a time (#1100).**
  `memmove`, `memcpy` and `memset` went a byte at a time, so every 9P
  read, camera frame and slice copy on bare metal did too. On a Pi 4
  core, copies in cache are about ten times faster (870 to about 8,700
  MB/s) and copies from DRAM about twice as fast (900 to 1,800 MB/s). A
  copy of 2 GB or more, which used to copy nothing, now works. The USB
  disk and USB serial drivers wait for the bus walk to let go of a
  device before they open it, as the keyboard, mouse and Ethernet
  drivers already did; before, a multi-LUN disk could be left with no
  driver.
- **The card's FAT is read through a 1.1 MB cache, not a floppy's 90 KB
  (#1062).** `/dis` and `/lib` come off the card through dossrv, whose
  sector cache was sized for floppies, so a busy board went back to the
  card for every lookup. On a Pi 5 under load, loading `/lib/certs`'s
  122 roots took 54 s, and every verified TLS handshake timed out; it
  now takes under 3 s.
- **A frame that does not fit in a USB transfer goes in the next
  (#1004).** The Ethernet writer dropped it, uncounted, so TCP out over
  a USB NCM link ran at about a tenth of what came in. A Pi 4's NCM
  gadget link went from about 90 to 240 Mbit/s out. A frame too big for
  any transfer is still dropped, and now counted in `oerrs`.
- **A connect to something that is not an IP address fails at once
  (#1090).** `connect localhost!1234` with no connection server sent a
  SYN to `0.0.0.0` and waited for ever; a name, or the unspecified
  address, now gets `invalid IP address`, as the hosted emulator says.
- **Firmware calls and console output keep a core's interrupts
  (#1008, #1033).** A mailbox call held interrupts off on its core
  until the firmware answered, 26 ms for the USB power-up; console
  output held them off for a whole line, about 10 ms at 115200 baud, so
  steady console output starved the Bluetooth UART ("Host is down"). A
  process that may sleep now makes both with interrupts on, queued on a
  lock; interrupt-time prints and panics are as before.
- **The Pi 4's headphone jack plays (#1034, #1098).** It drove the
  first PWM block, which no pin carries on a BCM2711; it now drives the
  second. On every Pi, a program that opened `/dev/audio` after another
  started where the last stopped, sometimes under the DMA engine, so a
  sound came out in pieces; and a writer that stopped part way through
  a buffer was heard as bursts of stale sound (the static in FM from a
  remote SDR). `#A/audiostat` says what the jack has done: engine
  state, rate, frames ahead and played, underruns. See audio(3).
- **A key held down at the login screen is harmless (#1035, #1041).**
  Something resting on a 3B+'s keyboard for two days typed 83,000
  characters into the password field; Tk's growing copies of the text
  fragmented the kernel's main pool until every key failed with "out of
  memory", printed on the console. The password field takes 1024
  characters, and a Tk entry's key now costs the same however long its
  text: a `-show` entry draws only its visible part, and the text grows
  by doubling.
- **A 3B+ card's candidate kernel runs (#1003).** The firmware the cards
  are made with reads `tryboot.txt` after a tryboot reset and ignores
  `config.txt`'s `[tryboot]` section, so on a 3B+ the candidate kernel
  silently never ran. The 3B+ card now carries `tryboot.txt`, and
  `piromcheck` refuses one without it.
- **The Pi card images are in Raspberry Pi Imager's format (#1042,
  #1049).** Each release attaches `os_list_infernode.json`, the Imager
  entry for its 3B+ and 4B images, made from the images it has just
  built, so `releases/latest/download/os_list_infernode.json` follows
  every release with no hand edit. The trademark policy's logo is
  orange `#FF6633`, as every icon has used, not red.

### Vision and video

- **Recognition as files: vision(4) at `/mnt/vision` (#1115).** `visionfs`
  serves object detectors as files. A model is a directory
  (`models/NAME/info`, `classes`). A session comes from `clone`: write a
  picture to its `image` file, read `detections`, one `class=dog
  score=0.86 x0=... y0=... x1=... y1=...` record a line. A session can
  also follow a live feed: write `src /mnt/video/0` to its `ctl`, and
  each read gives one frame's records, keyed by `frame=` and `pts=`. A
  detector slower than the camera takes the newest frame and counts the
  frames it skipped (`stats`). Because it is files, a picture can be
  recognised by a server on another machine, mounted at `/mnt/vision`
  like a local one. `vision/detect`, `vision/draw` and `vision/crop` are
  filters over it for batches of pictures (`-j` runs sessions in
  parallel). The Veltro `vision` tool is now a client of `/mnt/vision`.
  The CPU engine is `$Tensor`, a built-in module with NEON on arm64, in
  the emulators and the native kernels alike. See visionfs(4) and
  vision(1).
- **On a Pi 4, one core finds the objects in a 416x416 picture in
  276 ms (#1115).** That is YOLOX-nano on the native kernel. On the
  live camera, one detector kept up about 2 detections a second while
  the camera stayed at 30 frames a second. That was measured before the
  last speed-up, so it is now somewhat higher. Four detectors, one a
  core, handled three times as many pictures as one.
- **The Jetson's GPU and DLAs as a vision engine: `trtsrv` (#1115).**
  On a Jetson, `trtsrv` (`tools/trtsrv`, in Rust) serves TensorRT
  engines as 9P on its standard input and output. The name space mounts
  it, so it is never on the network. A visionfs session's `place` is
  then `gpu`, `dla0` or `dla1` as well as `cpu`, and finds the same
  objects as the CPU. Engines are written into it through its files.
  It refuses one whose SHA-256 is not recorded, or whose layers are not
  where its place says. `mkengines.sh` builds the three engines from a
  model. On an Orin, one inference takes 1.3 ms on the GPU and 8.4 ms
  on a DLA. A whole picture through the files takes 54 to 62 ms, most
  of it in moving the picture over 9P.
- **What is drawn over a video is composed by the name space: a feed's
  `layer/` directory (#1095, #1115).** vid9p and camsrv feeds each have
  a `layer/` directory. Every file in it is a layer of marks drawn over
  the frames: boxes, lines, text and points, each keyed to a frame
  number. `bind -a` adds a layer, `bind -b` puts one underneath, and
  `unmount` takes it off. Each viewer draws what its own name space
  has, so two viewers of one feed can show different layers. For
  example, `bind -a /mnt/vision/1/layer /mnt/video/0/layer` puts a
  session's detections over the picture while it plays. Matrix's
  video-pane, vidplay9p and wm/camera draw layers. camsrv numbers its
  frames as vid9p does, so a record for frame N lands on frame N in any
  viewer. `layerfs` makes any file written into a stack a layer. See
  layers(2) and layerfs(4).
- **`post`: a mounted directory offered to other name spaces (#1115).**
  `post NAME DIR` posts DIR in `#s`, where any other name space on the
  machine, or another Dis VM, mounts it with `mount -A '#sNAME/fs'`.
  This replaces the posting option each server had: camsrv's and
  visionfs's `-s` are gone. Use `post` after mounting the server. See
  post(1).

### Applications

- **`md/fmt` fills Markdown, and Xenith's `Wrap` breaks lines between
  words (#1112).** Plain `fmt` joins everything between blank lines,
  so a list became one paragraph and code, tables and headings were
  filled too. `md/fmt` finds blocks with the parser Render and Lucifer
  use: paragraphs and list items are filled, quotes inside their `>`
  marks, and code, headings, tables, rules and HTML are copied as they
  are; `fmt` itself is unchanged. In Xenith, `Wrap` toggles a window
  between breaking lines at the window's edge and between words
  (`Wrap word`, `Wrap char`; `Wrap WORD` for every window; `xenith -w`
  to start that way). It changes the display only: lines, addresses,
  Edit and Put still go by newlines. A window's ctl takes `wrap word`
  and `wrap char`, so a plumb rule can choose it per file. Markdown
  drawn by Render no longer splits a paragraph at a `|` inside a code
  span.
- **Xenith's Get updates a live document of a file changed outside it
  (#1114).** When an agent or another program changed a file, Get read
  the new text into the window but left its Live view or Zerox twin
  showing the old document. Get now counts as an edit: a small file's
  document is set again at once, and a large one's when the background
  read finishes. A document that is not live is left until `Live`.
- **An app's cursor in Lucifer's presentation zone is shown (#1129).**
  wm/wm run as an app under Lucifer showed only the arrow for New's cross, Delete's
  gunsight and the box: it asks for its cursor through wmlib's `cursor`
  request, as at the top, and Lucifer's window server answered OK and did
  nothing with it. Lucifer now keeps each window's last cursor request
  and shows the cursor of the window the pointer goes to, the arrow on
  the tab strip and once the pointer leaves the zone (a press begun in
  the zone keeps it until let go). `tests/host/lucifer_cursor_test.sh`
  drives wm/wm in the zone with `wm_cursor_test.sh`'s shim.

- **`/prog/n/grpwait`: Lucifer knows an app has gone without reading
  `/prog` (#1019).** Lucifer looked for an app's main process every
  half second, then read every process's status every half second
  until none was in the app's group; closing a task polled the same way
  for up to three seconds. A read of the new `grpwait` file (prog(3))
  waits until the process group has no process left, in the emulator
  and the native kernel alike; Lucifer opens it once the app has its
  group and waits on it.
- **An activity's `event` file has a queue for each reader; the task
  tool's Apply and Discard wait on it (#1019).** luciuisrv let one
  reader wait on `activity/N/event` at a time: a second reader ended
  the first's read, and an event went to one of them. So the task tool,
  after sending a task `/promote` or `/revert`, re-read the task's
  conversation every quarter second for its answer. Each open now has
  its own queue, as the global `event` file's always had; events with
  no reader still wait for the first to open the file, and what the
  last reader leaves unread waits for the next. The task tool waits on
  the task's events for its answer, five seconds at most as before.
- **A payment's requester waits on its read for the decision; nothing
  polls (#1019).** x402's `authorize` (payfetch) re-read its fid every
  two seconds, for up to 90, while a payment waited for a person to
  approve it. A fid told `pending:<id>` that reads `pay` or `authorize`
  again at offset 0 now waits until the payment is approved, denied or
  expires, and gets the outcome; the first read still gives the id at
  once, and a read at another offset does not wait. x402 makes that
  read under its time limit, and hears a denial as it is made.
- **A service that does not answer no longer stops Settings or llmsrv.**
  Settings' panels read llmsrv, factotum, msg9p and audit in its one
  loop; each read, write and stat now has its own proc and a time limit,
  and the status line names what did not answer. llmsrv asked the backend
  for `models` in its serve loop, stopping every session behind a slow
  one; it now does so as it does for `ask`.
- **Delete on Matrix takes what it hosts; Delete on Task no longer takes
  wm/wm.** A composition's hosted programs (wm/scene in `scene-demo`) run
  in groups of their own, so Matrix's exit left them, holding the window
  with nothing left to take a Delete. wm/task and wm/dir never made a
  process group of their own, so an exit killed the group they were
  started in, wm's among them.
- **Quitting a program leaves nothing of it running.** wm/about, colors,
  dir, fractals, ftree, keyring, man and wallet ended only their main
  proc on their own Quit (wm/dir on Delete too), leaving their theme
  watchers; wm/shell's Delete missed its own. In ftree and shell that
  also kept their posted files alive.
- **Settings no longer freezes on its Theme panel, and Delete takes the
  window of a program that has frozen.** `event`, served in the theme
  directory since themefs, was listed as a theme: loading it read a file
  that waits for the next switch, in Settings' main loop, so the Theme
  panel never came back (and Xenith's `Theme` would have stopped on it).
  wm/wm's Delete only asks a program to exit, and a stuck one never
  hears: if the exit is not taken in two seconds the window now leaves
  the screen. The program itself is not killed (wm does not know its
  process); it takes the exit if it ever wakes.
- **A task is ready when its provisioning write returns; nothing polls
  for it (#1019).** The task tool read tools9p's `provision` file every
  50ms until its child was ready, and tools9p looked for the child's
  tree every half second and its manifest every 50ms. The child now
  tells its parent when its name space is made, and the write is
  answered then, or with why not. A child granted `/tmp` (or a
  veltrosrv agent) made its manifest in the `/tmp` of its own that the
  grant gives it, where neither the UI nor its parent could see it: it
  was never ready, and its task was refused after 30 seconds. The
  manifest's file is now made before the name space is restricted
  (`nsconstruct`'s `openmanifest`). A path with `..` in it under the
  scratch directory is refused, not dropped as the scratch. lucibridge
  hears a task closed while it works as luciuisrv's `activity delete`
  event, not by reading its status every second.
- **wallet9p's `event` file: the wallet GUI's pending count no longer
  polls (#1019).** wm/wallet read `/mnt/wallet/pending` every two
  seconds while it was open. wallet9p now serves `event`, a line
  `pending` to every reader each time the payments awaiting approval
  change: one queued, approved, denied, or expired (a timer at its
  deadline). The GUI waits on it, and waits on wallet9p's own start
  rather than looking for its files.
- **wm/shell, wm/man, wm/fractals and wm/ftree serve their agent files;
  none polls (#1019).** Each wrote state files under `/tmp/veltro/<app>`
  on a timer and read commands from a file it truncated, every half
  second (wm/shell wrote its transcript half a second after each
  change, and wm/ftree also re-read its own name space every two
  seconds). `appfs(2)`, a small library, serves a program's files and an
  `event` file, posted as `#s<app>/fs`: a read is answered from what the
  program shows at that moment, a command is done when its write
  returns, and one refused (no such manual page, a bad fractal command,
  a bind under `ftree -d`) is the write's error. The files go with the
  program. tools9p mounts each at `/mnt/<app>` for its tool alone, and
  binds an empty directory there when the program is not running, so
  the tool says so whatever an earlier run left behind. The policy
  lists name `/mnt/shell`, `/mnt/man`, `/mnt/fractal` and `/mnt/ftree`.
  Nothing is left under `/tmp/veltro` for these programs.
- **The editor tool drives wm/editor through its served files; nothing
  polls (#1019).** wm/editor kept a copy of its document in
  `/tmp/veltro/editor`, rewritten every half second, and read commands
  from files there that it truncated after reading, so two commands in
  half a second lost one, a command to an editor that was not running
  "succeeded", and the agent read a dead editor's text. Its 9P tree
  (`/edit`) is now also posted as `#seditor/fs` (`post9p(2)`, the
  posting Charon's session already used, now a library), and tools9p
  mounts it at `/mnt/editor` for the editor tool alone: a command is
  done when its write returns, one refused is the tool's error, and
  "not running" is said when it is not. A body longer than one message
  arrives whole (it kept the last piece), each reader of `event` gets
  every event (two took turns, and a read held up every other request
  for up to five seconds), and a read of `body` is one text. Lucifer's
  context zone opens a file in a running editor through the posting, or
  starts one on the file, where it waited for one to appear. The
  editor's half-second timer is gone. `editor_test.b` drives the posted
  editor (no sleeps; a long body, events per open),
  `editor_capability_test.sh` a real one.
- **A theme switch reaches every program without any of them polling.**
  Sixteen programs (wm/wm, Lucifer, Xenith, Charon, and wm/ftree, wallet,
  matrix, editor, deb, fractals, about, keyring, shell, settings, dir and
  man) each re-read `/lib/lucifer/theme/current` every second to notice
  a switch. `themefs`, run by the profile (and by wm/wm or Lucifer when
  a session starts without one), serves `current` and `event` before
  `/lib/lucifer/theme`: `current` reads and writes as the file did, and
  a write, from Settings, Xenith's Theme or `echo halo >`, is kept in the
  file under it and given to every reader of `event`, which waits for it.
  `lucitheme->watch` reads `event`. A name that is no theme is refused.
  `tests/host/themefs_test.sh`.
- **The agent's name space, as it is, from tools9p's control tree
  (#1020).** `/mnt/toolctl` (outside every agent's name space) has three
  new files beside `ctl`. `view`, mounted
  (`mount -A /mnt/toolctl/view /n/agent`), is the name space a tool call
  gets, made by the same restriction a call uses and served read-only, so
  what is shown is what the agent can reach, not a description of it.
  `ns` is the same name space as `ns(1)` prints it. A read of `event`
  waits, then says `paths`, `tools` or `budget` when that list changes.
  Lucifer's context zone follows `event` instead of re-reading `/tool`
  every five seconds: a folder granted is drawn at once, and nothing runs
  while nothing changes. The three cannot be granted to an agent.
  `tests/host/toolctl_view_test.sh`, `tests/host/lucictx_event_test.sh`.
- **Arrow keys move; keys that are not characters type nothing.** An
  arrow, Home, End, Page Up or Down, Insert or a function key typed a
  private-use glyph in Tk entries and text (every form field and
  dialog), wm/shell and wm/sh, wm/editor, wm/man's search, Charon's
  find bar, Lucifer's conversation input, Xenith, Acme and wm/sam, and
  in wm/shell it deleted the selection too. Most matched X11 keysyms
  (`16rFF52` for Up), which nothing has sent since the widget toolkit
  went; they match keyboard.h's keys now. A key in keyboard.h's range
  (`Keyboard->Spec` to the new `Keyboard->Specend`) that a program does
  not take is dropped where it would have been inserted, Tk's own text
  and entry bindings included, and no longer replaces a selection.
  Delete as SDL sends it (DEL, 0x7F) deletes in wm/editor, Charon and
  Lucifer's input, and works in wm/about and wm/keyring as keyboard.h's
  Delete does. Lucifer's serial-console arrows are keyboard.h's keys,
  not keysyms. Tk's tkTextInsert, which typed text goes through, read
  its argument with the wrong buffer end. Tested by
  `tests/host/wm_editor_keys_test.sh`, a step of
  `tests/host/wm_shell_test.sh` and `tk_test.b`'s SpecialKeys.
- **The old icons are gone; every program draws `icon(2)`'s glyphs.**
  wm/deb's controls, its Stack window's open and closed marks,
  wm/bounce's arrows and dialog(2)'s error, warning, information and
  question icons are Tabler glyphs in the theme's colours, repainted on
  a theme switch; webget's help page shows them too. The old icon
  files are removed, 235 of them (`icons/` is 187KB, from 807KB), so
  `icons/` holds `icons/ui`, Tk's cursors
  (unchanged), and the artwork that is not an icon: wm/coffee's cups and
  backdrop and the picture `draw-example(2)` draws, all kept as they
  were. A glyph that cannot be drawn leaves a blank button, not a
  program that fails to start: `icon(2)` makes every Tk image it is
  asked for whatever happens to the glyph, and
  `tests/host/icons_test.sh` (run in CI) fails if anything names an
  icon that is not in the tree. Making an image no longer leaves an
  error in Tk's `lasterror`, which dialog(2) read as a failure and
  answered its own question with the default ("discard").
- **wm/ftree works again, and is upstream's tool with the name space
  added.** The arrow, page and home keys did nothing: ftree matched X11
  keysyms, which nothing sends since the Tk port dropped the widget
  toolkit's translation. Its agent's state file was written only on a
  click, so an agent read a stale selection and view; it is written on
  every change, the agent's `scroll` moves the view, and the view
  stays where the user scrolled it. Refresh kept nothing open; it
  keeps what was open. Restored from upstream: Copy, Paste into and
  Remove (which now asks first), the `-d`, `-e`, `-E` and `-p` options
  of a touch-screen start panel, and a name space of its own, so a bind
  made in ftree no longer changes the name space of whatever started
  it. The root shows as `/`, not `//`. `ftree(1)` is back.
  `tests/host/ftree_test.sh` drives it.
- **`wm/dir` is back, on new icons.** Inferno's file browser, the Files
  entry of upstream's window menu, was dropped in the migration. It is
  restored with its icons drawn by `icon(2)` in the theme's colours.
  A folder opens in the same window (a window each is an option), and
  a file opens through the plumber, so in Lucifer it lands in the
  presentation view; with no plumber, a program runs, an image opens
  in `wm/view`, a PDF in `wm/page` and anything else in `wm/edit`.
  Fixed on the way: `..` was the working directory's parent, not the
  folder's; resizing the window indexed an empty string; a name with a
  blank broke its label; long names made one column; a folder that
  could not be read closed the window. `tests/host/wm_dir_test.sh`
  drives it.
- **Icons: Tabler's glyphs, drawn at any size in any colour.**
  `icons/ui` holds the 63 glyphs the interface uses, from Tabler Icons,
  30KB of SVG; `icons/ui/LIST` names them and
  `tools/update-icons.sh` fetches any added. `icon(2)` draws one with
  readsvg at the size asked for and paints it in a theme's colour, so
  a glyph is sharp on any display and a theme switch repaints it.
- **Double-click works in Tk applications on SDL hosts.** Tk took a
  double click only from a press the X11 driver marked as one; SDL and
  `/dev/pointer` send two plain presses, so no `<Double-Button-1>`
  binding ever fired on macOS, Windows or Linux with SDL (wm/dir
  opened nothing, ftree's double-click did nothing, a text widget
  never selected a word). Tk now times presses itself as X11 does:
  the same button again within 300ms and 12 pixels.
- **`wm/edit` is back.** Inferno's own editor was dropped in the
  migration and its name later given to the editor now called
  `wm/editor`, so `wm/task`'s Files button, which loads
  `/dis/wm/edit.dis`, did nothing. It is restored from upstream with
  its bugs fixed: it opened at 384x188 with a white text area under the
  theme's light text, it took the arrow and page keys for changes (so
  reading a file asked to discard it), a name that did not exist was an
  error rather than a new file, and an empty Save As name was tried as a
  file. It follows a theme switch, Limbo mode's colours among it.
  `tests/host/wm_edit_test.sh` drives it. `man/1/edit` described
  `wm/editor`; that page is now `editor(1)`, and `edit(1)` is
  `wm/edit`'s.
- **A keyboard on the screen for touch screens (#1065).** `wm/osk` is
  InferNode's own keyboard for the Raspberry Pi's touch panel, iOS,
  Android and any screen with no keyboard. A key types when the finger
  lifts, so a finger that lands on the wrong key can slide to the right
  one, and two thumbs may overlap. Words are put right as they end (a
  slip onto the next key, a letter missed, doubled or swapped, an
  apostrophe left out), and a delete straight after takes the
  correction back. A stroke through a word's letters types the word;
  suggestions show above the keys; a long press offers accents; a swipe
  down hides it. The layouts are QWERTY, Dvorak and Colemak, symbols
  and a shell's keys (Esc, Tab, Ctrl, arrows), each a text file in
  `lib/osk/layouts`, and it learns where its typist's touches land. It
  serves `osk(4)` at `/mnt/osk`. Lucifer shows it in a strip of its own
  once the screen is touched with no keyboard attached, and hides it
  while one is; the boot starts it in secret mode for `wm/logon`, where
  nothing typed is shown, put right, learned or recorded. Under it are
  new devices any program can use: `/dev/kbdin`, `/dev/keyboards`
  (which keyboards are attached, waited on rather than polled) and
  `/dev/fingers` (every finger's events). On iOS and Android the
  system's keyboard is never shown, whatever asks for it.
- **The keyboard on the screen, fixed where it was used (#1076, #1078,
  #1079, #1080).** On the Pi's 800x480 panel the login form moves above
  the keyboard while it shows, and has the whole screen back when it
  hides; the keyboard's window had blanked the form and put the
  password field under its keys. A swipe's trail goes when the finger
  lifts. On a phone the letters' labels are drawn in a 48-point face
  (0.30 of the key's height, from 0.23). osk no longer dies when a
  keyboard is attached while it is busy, which left a phone with no
  keyboard at all; Keyring's list no longer runs a command `C` on every
  click. A fuzzer of Lucifer's phone layout found both
  (`phone_fuzz_test.sh`).
- **iPad: rotation, and the desktop's columns on its side (#1083).** On
  iOS and Android a turned screen kept its launch size and was drawn
  cut off; the screen now follows the window, as a desktop's does. An
  iPad held on its side has the desktop's three columns, upright the
  accordion; phones keep the accordion. CI boots Lucifer on an iPad
  simulator too.
- **A phone is not offered the Claude or Codex CLI (#1071).** Both need
  a gateway on the host, which a phone does not have, so choosing one
  only ever ended at "configured, but I can't reach it". The first-run
  setup and Settings offer Remote API, Local model and Remote 9P on a
  phone, and say how to use a computer's CLI login through Remote 9P.
- **The login screen chooses the interface (#1092).** Lucia (Lucifer's
  three zones) or Desktop (`wm/wm` with a shell and plumbing rules for
  files, folders, web pages and PDFs), as radio buttons under the
  password field; the choice is kept for later boots. Phones offer only
  Lucia.
- **`wm/shell` is a real console, and what New starts (#1007).** It was
  not one: `^D` sent a byte rather than end of file, input was queued
  last first, `^C` put DEL into the next line, lines showed twice, ESC
  froze output, the window outlived its shell, and every key redrew the
  whole transcript. It is now `wm/sh`'s terminal with history (`^P`,
  `^N`), `^C` discarding what is typed, `^L`, `/chan/shctl`, plumbing
  on button 3 and the theme's font and colours, and `wm/wm`'s New
  starts it. Settings lists the LLM service first.
- **GPS as files, and a moving map (#1073).** gpsfs(4) at `/mnt/gps`
  serves the fix, satellites, traffic, `nmea`, `event` and `time` from
  a serial or TCP NMEA feed, gpsd, a log or a replay, a marine gateway's
  NMEA 0183 and AIS over UDP, an ADS-B receiver's GDL 90, or Garmin's
  Aviation output. `#o` (location(3)) is the host's location service as an NMEA
  receiver. timesync(8) sets the clock from it. The Veltro `gps` tool
  reads the position and nothing else; `/mnt/gps` cannot be granted as
  a plain path. `wm/road` is a moving map following `/mnt/gps`, with
  AIS traffic, heading and nautical units, driven through its own
  files.
- **An RTL-SDR as files, with FM and AM (#1073, #1075, #1091).**
  sdrfs(4) serves an RTL-SDR at `/mnt/sdr` through rtl_tcp: settings
  as a `ctl` file, samples as `iq`, the radio dialled by the first
  reader and hung up by the last. `sdr/fm` (wide and narrow) and
  `sdr/am` (sdr(1)) demodulate `iq` to `/dev/audio`, in Limbo, about 25
  times real time under the JIT on amd64 and 4 on a Pi 4. They read
  ahead of the arithmetic, so a radio mounted from another machine over
  9P drops nothing. `docs/SDR.md`.
- **A plumbed Markdown file is shown whole in Lucifer (#1058).**
  luciuisrv took each 9P write to an artifact's `data` as the whole of
  it, so a plumbed `README.md` showed as its last line. Writes now
  append. Mermaid, SVG, WebP and the other images Xenith shows render in
  the presentation zone, and Markdown's inline `<b>`, `<i>`, `<code>`,
  `<br>` and the like take effect rather than showing as markup.

### Veltro and the LLM client

- **llmclient keeps its connections (#1063).** Sequential requests to
  one API reuse an HTTP/1.1 connection, with no TCP or TLS handshake
  each time; a connection the server closed while idle is replaced
  without an error, and a stream cut short is not reused.
  `tests/host/llmclient_pool_test.sh`.
- **A refused local model service says which daemon is not running
  (#1013).** With the Claude or Codex CLI backend chosen and its gateway
  down, or Ollama down, the error names it and how to start it, not just
  `Connection refused`.
- **A native tool call's heredoc is unwrapped (#1072).** Models send
  the text protocol's `<<EOF` in native calls too, and its delimiter
  lines were written into Xenith windows and files.
- **Veltro in Xenith: git and tool fixes (#1087).** An InferNode `git
  add` kept its staging list in `.git/index`, git's own binary index,
  so it corrupted a host repository's index, and a commit kept only
  the staged files. Staging is now `.git/inferno-index`, and an empty
  index is HEAD's tree. git/fs's first walk into a tree or blob failed
  on a negative qid, and HEAD was resolved once a mount.

### Charon and JavaScript

- **Script-heavy pages hold less heap (#1009, #1010, #1017, #1018,
  #1024).** Compiled functions kept their compiler's whole buffers
  alive through slices; an object given properties one at a time made a
  shape per property, each with its own copy of the keys; every
  operation word kept a source position. JSTOR's home page went from
  about 575 to 464 MB of live heap. A flags enum (`1<<30` as an index,
  as TypeScript emits) made an array of 2^30 holes and ran the realm out
  of memory; TypeScript's own compiler now loads, in 1.25 s. A
  photograph is converted for the screen a strip at a time, not in one
  32 MB block a fragmented heap could not give.
- **Pages lay out and run faster (#1023, #1025, #1026, #1027, #1028,
  #1029, #1031).** A regular expression is tried only where a match can
  start, and parsed patterns are shared: a 56 KB search from 87 ms to
  3. `srcset` takes the candidate `sizes` asks for, not always one 1024
  pixels wide: BBC News's first layout with pictures from 1295 to 312
  ms. Identical inline SVGs are drawn once (Spiegel's first layout from
  1.3 s to 0.15 s for them). A style sheet linked twice is indexed once,
  English paragraphs no longer take the bidi algorithm for a curly
  quote, and the lexer no longer scans back to the line's start before
  every token.

### Emulator and the Dis VM

- **Cycles of garbage are freed in seconds, not minutes, and
  `/dev/heaptypes` shows what is live (#1123).** The collector marked a
  list a cell per pass, so with the on-screen keyboard's word list in
  the heap an epoch took about 55 passes; it now marks a whole list at
  once, as it does an array, and an idle Pi 4 finishes an epoch in
  about 5. On the native kernels, an idle scheduler with collection
  outstanding now runs it, at most once a minute (`Idlegcgap`, 60 s),
  where it slept until something woke it. In a 12-hour Pi 4 soak the
  live objects stayed flat, and throughput was unchanged; that soak
  ran with a 10 s gap, and the 60 s default has been measured only
  under QEMU.
  `/dev/heaptypes`, in the emulator and the native kernels, lists the
  reading VM's live objects by type and module, most numerous first,
  under the collector's counters.
- **Option and Alt are the compose key only when tapped alone (#1113).**
  The SDL3 display started a compose sequence on every Alt or Option
  release, so after typing a character with Option (Option-Shift-hyphen
  for an em dash on macOS), Option-clicking, or using AltGr on a
  European layout, the next keys were read as a compose sequence: two
  spaces became `␣`, and other keys were swallowed or came out in a
  burst. Compose now starts only when Alt goes down and up with no other
  key, typed text or mouse button between, as Plan 9's compose key is
  used; tapping Option then `e` `m` still gives an em dash.
- **Fixes from fuzzing the kernels and JITs (#1069).** A kill no longer
  hangs on a 9P server that never answers. A compile refused memory no
  longer leaves the JIT's lock held, stopping every later module load.
  An exception a builtin raises inside a handler block is caught in the
  right frame by compiled code on amd64, arm64 and riscv64 (it resumed
  on garbage and faulted). `spawn`, channels and `killgrp` survive
  refused memory, and emu waits for memory where it panicked. The
  native virtio driver refuses a device's bad descriptors rather than
  panicking. A chaos build of the native kernel (`EXTRACFLAGS=-DCHAOS`,
  `/dev/chaos`) and `sysfuzz -P` found them; `docs/NATIVE-FUZZING.md`.
- **amd64 compiles small modules (#1060).** Every module of fewer than
  128 Dis instructions, one in eight in `dis/`, ran interpreted under
  `-c1` since March. An exception a built-in module raised in C,
  caught by amd64-compiled code, crashed emu; it no longer does. The
  64-bit JITs use a fixed scratch buffer again.
- **Long IPint operations let other threads run (#1064).** A 2048-bit
  `expmod` held the VM, freezing every Limbo thread for 90 ms on x86
  and seconds on ARM. `expmod`, `invert`, `mul`, `div` and `mod` on
  large operands now release it while they compute.
- **The collector's crashes in Keyring and `destroystack` are fixed
  (#1084, #1089).** Freeing a key whose signature algorithm the same
  sweep had freed raised an error inside the collector, which emu then
  handled as a Prog's and faulted. Killing a Prog between a `frame` and
  its `call` freed older frames by the wrong type map (`alloc:D2B`).
  `tools/sanemu` links again and runs nightly.
- **The hosted `canrlock` fails only for a writer (#1070).** It failed
  beside other readers, so a kernel print could go to the console
  rather than `/dev/kprint`.
- **`-p` takes pools past 2 GB, with a `g` suffix (#1011).**
  `-pheap=2048m` overflowed; `-pheap=3g` works.
- **A refused allocation names the module that asked (#1021),** and
  under the interpreter its instruction, to look up in the module's
  `.sbl`.
- **`prof(1)` works, and profiles compiled code on macOS (#1030,
  #1037).** The emulators' root had no `/prof` to bind the profiler
  on. Under `-c1` a sample now goes to the compiled module's own Dis
  instruction, not to wherever the VM last interpreted, and
  `/prog/N/stack` prints real PCs for arm64- and riscv64-compiled
  modules.
- **Devices keep the letters their precedents give them (#1036, #1037,
  #1039, #1040, #1052).** `docs/DEVICE-LETTERS.md` lists every letter
  against Plan 9, 9front and Inferno, and a CI check refuses a build
  with a letter twice or one the registry does not give. The profiler
  moves from `#P` to `#K`, the bench timer from `#b` to `#x`, `wmsz`
  from `#w` to `#z` and 2fa from `#F` to `#h`. A script that binds the
  old letters itself must bind the new ones; `/dev/wmsize`, `/dev/2fa`
  and `/dev/busec` are where they were.

### For developers

- **`t.refused(why)` in `testing.m` (#1109).** A far end that answered
  no (an HTTP 4xx or 5xx from someone else's server, a rate limit, a
  challenge page) is reported as `REFUSED` and counted with the skips,
  not as our failure. No test file needs changing.
- **One soak runner for every Raspberry Pi (#1116).**
  `tests/soak/soak.py` replaces the per-board scripts. It probes each
  board for its hardware and skips loads whose hardware is absent, with
  the reason; runs the same core loads and samples the same measures on
  every board, TLS against a local server and TCP connection churn
  among them; budgets and verifies its flash writes; keeps every
  failure's output; and ends each run with a summary. `docs/SOAK.md`
  is the design. It has run on the 3B+, the Pi 4 and the Pi 5.
- **Release card images are checked for every bench setting (#1118).**
  The image test refuses a card carrying any file boot reads as a
  setting (`cnsamode`, `camera`, `cpulisten`, `bt`, `btkeys`, `vms`,
  `usbquirks`), as well as `skiplogon`, `wifi`, `netconsole` and
  `rootpath`, so a release card always starts at the login screen and
  offers nothing on the network.
- **camsrv's sensor settings say what they are (#1121).** Each register
  it writes has its MIPI CCS name, the two that are not CCS are
  described by what they do, and the PLL arithmetic is written out.

### Build and CI

- GitHub Actions bumped (docker/login-action, codeql-action,
  action-gh-release, cosign-installer, setup-java; #1047, #1104–#1108).
  CI splits the macOS and Linux GUI tests across runners (#1052, #1081)
  and reports the GUI job's required check under its old name again
  (#1124); a run whose only fault is jobs that never got a runner is
  re-run once (#1102); the iOS simulator test relaunches an app that
  never started (#1057, #1077). Flaky or stale tests are fixed:
  tools9p's provisioning probes (#549, #1053, #1054), `sed_test`
  (#1055), the bare-metal camera listing (#1056) and
  `ipint_release_test` (#1068).

### Known issues

- **On a Raspberry Pi 3B+, sustained heavy incoming traffic can still
  leave the USB Ethernet adapter's receive channels stuck (#723).** When
  all of them are stuck, the board restarts by itself and its network
  returns, as in 0.9.0. A test with two senders reproduced this within
  30 minutes. The fix above removes the crashes that happened while
  channels were only busy; it does not stop channels from sticking.
- **On a 3B+, very large fragmented datagrams (about 60 KB) are usually
  lost when the switch or router does not honour Ethernet flow
  control:** the USB adapter's receive buffer overflows. Smaller
  fragmented datagrams arrive as they would on other hosts on the same
  network.
- **Bluetooth connections to a 3B+ or a Pi 4 sometimes fail with "Host
  is down" on the first attempt,** most often just after the other
  device has asked for the board's name. Retrying works. This predates
  0.9.0.
- **The boards' clocks are not set from the network at boot on some
  networks, and drift a few seconds an hour.** Certificate checks need
  a correct date, so set the clock if a board will make verified TLS
  connections.
- **A network interface can stop passing traffic for good under heavy
  load (#1120),** when a writer waits behind IP output blocked in a
  device write. It has been seen once, on a Pi 5 after 74 minutes; a
  later 85-minute run of the same kernel did not. The code is shared by
  every board, but the trigger seen was the Pi 5's Ethernet stalling.
  Restart the board if it happens.
- **The Pi 5 has run on one board.** The D0 stepping's pin tables have
  run only as a dry run, Pi 5s with 1 to 4 GB have been simulated with
  `memlimit=`, and the bench board logs under-voltage at boot. Pools
  keep what they grow to, so after one VM's runaway the others have
  little.
- **A remote camera mount can still drop now and then.** #1110 fixes
  the inbound TCP resets behind most drops, but one reset remained in a
  two-hour Pi 5 soak. Mount again if it happens.
- **The remote camera lags.** Frames travel uncompressed, about 8 MB/s
  at 30 frames a second, so over the network the picture trails the
  camera, worse on Wi-Fi than wired. Setting `fps 15` halves the data:
  in the card's `camera` file, or on the feed's ctl file while nothing
  is reading it.
- **The remote camera has to be offered by hand,** as above; there is
  no card setting for it yet, and a reboot ends it.
- **No model ships with the release (#1115).** visionfs needs a model
  directory. The examples' `/lib/vision/yolox-nano` is not in the
  package: make one from YOLOX-nano's ONNX file with
  `tools/vision/onnx2vis.py`, and on a Jetson its engines with
  `tools/trtsrv/mkengines.sh`. Until a model is loaded, a session refuses
  a picture and the `vision` tool reports the error.

## [0.9.0] - 2026-10-29

This release adds SD-card images for the Raspberry Pi 3B+ and 4B, which
boot the native kernel to its login screen. Packages no longer ship the
tree's test key: anyone who authenticated with the default key should
make their own (see Security). Lucifer shows every window an app opens,
dialogs and secondary windows among them. Xenith keeps unsaved work in a
rescue file when it hits an internal error, and a fuzzer found and fixed
its races and lost edits. The Veltro harness gets whole replies,
thinking, retries and working child agents, and llmsrv compacts a
session before it outgrows its model's window. mail9p speaks STARTTLS
for IMAP and SMTP and never sends a password in clear.

### Security

- **No package ships the tree's test key.** Every release package
  carried `usr/inferno/keyring/default`, an ed25519 private key for
  `testnode` committed to this public repository, and `listen`,
  `styxlisten`, `mount`, `dial`, `cpu` and `rcmd` use it when no key is
  named. Every install from a release therefore held the same private
  key. `tools/release-scrub.sh` now empties each `usr/*/keyring/` in a
  package and refuses the package if an Inferno key file or a PEM
  private key is left anywhere in it; every package job runs it, and
  `tests/host/release_scrub_test.sh` fails if one does not. **If you
  authenticated with the default key from an earlier release, make a
  key of your own (`auth/createsignerkey`, `getauthinfo`) and stop
  trusting `testnode`.**

### Packages

- **Raspberry Pi 3B+ and 4B card images.** Each release has
  `infernode-<version>-rpi3bplus.img.xz` and
  `infernode-<version>-rpi4b.img.xz` (about 22 MB), written whole with
  Raspberry Pi Imager ("Use custom"), `dd` or Etcher. A card boots the
  native kernel to the first-boot login screen and offers nothing on the
  network until its `wifi` or `bt` file says so; its `README.txt` says
  how. The boot firmware and the Bluetooth patch are pinned by commit and
  SHA-256. The radio's Wi-Fi firmware and Bluetooth patch ship on these
  images only, beside `LICENCE.cypress`, whose grant covers use with
  Cypress chips and so not the PC packages. `tests/host/piimage_test.sh`
  reads the images back and checks their files; the release job checks
  each against the boot ROM's rules (`tools/piromcheck.py`) and boots it
  under QEMU, through the first login (`tests/host/piimage_boot_test.sh`).
  Both boards have booted the images; the 4B has joined Wi-Fi, brought
  up Bluetooth and made its first login from one. Not yet tried on a
  board: the 3B+'s Wi-Fi, Bluetooth and first login, and a card written
  by Imager or Etcher rather than `dd`.
- **First-boot login makes the whole home path.** `wm/logon` made
  `secstore/` but not `/usr/inferno` above it, so on a card with an
  empty `usr/` the new password was refused.
- **macOS stapling is retried.** `xcrun stapler` sometimes lost its
  connection to Apple fetching the notarization ticket (NSURLErrorDomain
  -1005) after notarization had succeeded, failing the job; it is now
  tried five times.

### Emulator

- **The idle collector rests on a static heap, now also when something
  wakes now and then.** 0.8.1's fix counted the collector's passes round
  the heap afresh in each idle moment, and a moment ends as soon as
  anything is runnable. Headless Charon has a proc that wakes and does
  nothing, so no moment was long enough and the collector never
  stopped: a whole core, again. Passes are now counted from the heap's
  last change. `idle_cpu_test.sh` failed 3 of 3 before, passes after.
- **`s += s` no longer overflows its block.** Appending a string to
  itself in place set the new length before copying the right operand,
  which was by then the new length too, so twice the bytes were copied,
  past the block, under the interpreter and the JIT alike. It corrupted
  the heap in CI. `tests/strcat_test.b`.
- **An image far from 0 in its coordinates is made.** memdraw's byte
  offset to pixel (0,0) was an `int`; for an image whose top is past
  about row 160000 at 3400 pixels wide it wrapped and allocation
  faulted. A strip far down a long Markdown document is such an image.
  `tests/memdraw_far_test.b`.

### Window manager

- **The pointer is warped on SDL's main thread.** A move written to
  `/dev/pointer` (wmlib's `ptr` request) warped the host's pointer from
  the thread that wrote it, though SDL allows a warp only on its main
  thread, and read the window's geometry, which the main thread changes
  on a resize; the main loop now does both, as it does the cursor. And
  `m x y` followed by a newline, as a shell's `echo` writes it, is a
  move, not a press of no buttons. `tests/host/wm_cursor_test.sh`
  checks the warp is made on the main thread.
- **New's cross shows.** emu changed the pointer's cursor through SDL on
  the thread that wrote `/dev/cursor`, though SDL allows cursor calls
  only on its main thread. On macOS the main thread rebuilds the
  window's cursor from SDL's state, and a change made under it from
  another thread could be lost: wm/wm's menu closed on New and the
  arrow stayed. Its gunsight and box could go the same way. The main
  loop now makes the change.
  `tests/host/wm_cursor_test.sh` checks each cursor wm/wm sets is made
  SDL's, on the main thread.
- **A sweep just begun draws no warning.** Its first rectangle is
  narrower than two borders, and wm/wm asked for a window of negative
  size for the edges between, which the image pool refused on standard
  error at the start of every sweep.
- **Every wm program opens at a size that shows it.** Under wm/wm,
  wm/tetris opened as an 8x8 square of frame in the corner, wm/coffee
  and wm/memory filled the screen with their content in a corner of it,
  and a wm/wm run as a client was a 108x108 empty square. The first
  three were made for Lucifer's presentation zone in July: tetris pinned
  its window before its board was made, coffee and memory asked for the
  whole display. They now ask for what they show and keep the size the
  window manager gives, the zone's in Lucifer, as before. A nested
  wm/wm asks for 640x480. `tests/host/wm_size_test.sh` opens every
  program in `dis/wm` on a 2560x1600 screen and fails one that opens as
  its frame alone or as the whole screen; `tests/host/wm_theme_test.sh`
  fails one that opens as little more than its frame (it passed tetris,
  finding no pixels inside to check).
- **A theme switch reaches a canvas's items.** An item given a colour of
  its own (a rectangle's `-fill`) kept the old theme's other colours: in
  wm/memory the bars' outlines stayed the old theme's grey. Seen once
  memory's window was no longer the whole screen, where they were too
  few to count.
- **One way to drive the GUI: `/dev/pointer` and `/dev/keyboard`.**
  wm/wm had a test driver of its own, `/chan/uitest`, beside emu's
  devices, which already drove Lucifer and every app in it. Each write
  to `/dev/pointer` is now delivered as an event of its own, motion
  included, so a drag written press, move, release is not merged into a
  click, and it no longer moves the host's pointer: the host answered
  with a motion carrying its own buttons, none, which let go of a
  button a test held. `/chan/uitest` is gone; what it listed, wm/wm's
  windows, is `/chan/wmwindows`. `tests/host/uitest_transport_test.sh`,
  skipped since it was written for want of a way to reach an app hosted
  in wm/wm, now runs and passes (where ffmpeg and vdec are built).
- **wm/lens fills Lucifer's zone.** It drew a 300x300 image in the
  zone's top-left corner, sized when it started rather than by the
  window it was given, and the rest of the zone kept the old theme's
  background after a switch.
- **`tests/host/lucifer_app_test.sh`** opens every program in `dis/wm`
  in Lucifer's zone and checks that it keeps running, draws, fills the
  zone or centres in it, follows a theme switch, and (editor, shell)
  takes typing.
- **Lucifer shows every window an app opens.** Only an app's first
  window was shown in the presentation zone; a dialog or a second
  toplevel was dropped, and wm/deb, whose Stack window registers second,
  hung at start. The zone now divides the app's tab among its windows,
  newest on top, with a divider between; a click gives the window under
  it the keyboard.
- **The tab strip shows over an app on every boot.** lucipres, which
  draws it, and presrender could join the zone in either order, and the
  first was taken for lucipres; on about one boot in three the strip
  stayed blank under the app. They are now told apart by their
  registration tokens. `tests/host/presentation_tabstrip_test.sh`
  boots Lucifer six times and checks the strip each time.
- **The file selector follows the theme.** Every app's Open dialog had
  its path entry, column frames and titles in fixed colours that a theme
  switch kept.
- **wm/colors and wm/view open in Lucifer.** Lucifer took them for
  ended a moment after they opened, and the zone said "No content".
  They return from `init` and run on in a spawned process, which made a
  process group of its own; Lucifer watches the group it gave `init`,
  and saw it empty. The group is now made in `init`, before the spawn:
  in Lucifer, where `init` leads its group already, that changes
  nothing, and under wm/wm colors' Delete still spares wm/wm.
- **The wm/wm tests run in CI.** `tests/host/wm_test.sh`, written with
  the last fix to New to keep it from breaking again, was not run by any
  workflow; nor were `wm_theme_test.sh`, `wm_ghost_test.sh` and
  `page_test.sh`. The Linux GUI job runs them all now.

### Xenith

- **Unsaved work is kept when Xenith goes wrong.** An internal error in
  the mouse, keyboard or wait task, in a 9P request or in an Edit is now
  recovered from rather than ending Xenith. After one, and on any exit
  nobody asked for, every window (unnamed ones and typing not yet
  committed included) is written to `$home/xenith.rescue` in Dump's
  format; `+Errors` says where, and `Load` brings the windows back.
  Dump's own `xenith.dump` is no longer overwritten, and a Zerox of a
  window a client held no longer cost the dump every window after it in
  its column. `tests/host/xenith_rescue_test.sh`; `docs/XENITH.md` has a
  section on the file.
- **Races and lost edits, found by a fuzzer.** `tools/xenith-fuzz` drives
  a headless Xenith (standalone or in Lucifer) with random clicks, drags,
  chords, typing and a client writing through `/mnt/xenith` at once, then
  checks it answers, that Put writes what a window holds and that undo
  and redo restore its text. Fixed from what it and the race tests found:
  - a B3 in a scroll bar went on scrolling after it was let go;
  - a client's `get` lost typing in the body; a B3 in the tag lost it;
  - a search begun at the end of the file did not come round;
  - Put of a file still loading wrote only what had loaded, and an edit
    or an Edit (`$a`) made while it loaded went in the wrong place;
  - an Edit pipe (`,|cmd`, `X ,|sort`) overwrote text changed while its
    command ran, losing both; it now refuses that window and keeps the
    text;
  - a background Put marked a window saved though a change arrived
    during the write;
  - Redo after a client's change with `nomark` set put undone text back
    where the text no longer was; an undo record that no longer matched
    the text is now dropped with a warning, not half applied;
  - text reaching a window hidden under one grown to fill its column,
    `Put x` in an unnamed window, and a command that could not start all
    ended Xenith;
  - locks held after an exception, a window freed under a 9P request,
    and documents opened twice from two procs.

  `tests/host/xenith_race_test.sh` has a check for each.
- **Typing goes into a live document's text once.** With a source shown
  `Live` beside its text, a refresh committed each window's copy of the
  pending typing, so it went in twice.
- **Cmd-V pastes into a page's form field.** A page browsed in Xenith
  dropped ^V in a field, so a password or a search could not be pasted.
- **The standalone Xenith runs the user's start-up file.**
  `lib/xen/boot.sh` runs `/usr/<user>/lib/xen/profile` (or
  `/usr/inferno/lib/xen/profile`) before Xenith, in the shell that runs
  it, so what it binds (a package such as troff, its own `doctypes`) is
  in Xenith's name space. `docs/XEN.md`, "Your start-up file".
- **Markdown is laid out once and drawn a strip at a time.** Each
  Markdown document was drawn whole into one image as tall as itself,
  70 MB and more at 2x, and with `Live` a second while the first was
  shown, until a refresh failed with `allocimage`. Image memory for
  `AGENTS.md` live at 2x fell from a 224 MB peak to 51 MB.

### Documents

- **A source set in pages is fitted, not set to the width.** The
  document view held every source document at scale 100 and set it to
  the view's width, as Markdown and HTML are. A troff document, set in
  pages and painted sharp at any scale, opened at half size on a Retina
  screen. A source whose engine paints at any scale is now paged, fitted
  and zoomed as a PDF is.

### Charon and the browser engine

- **An image a page's script puts in is fetched.** Images were sent for
  once, as the page loaded; one a script added later showed its alt
  text (JSTOR's logo). `tests/host/charon_scriptimg_test.sh`.
- **A shadow tree's top element is not the root, and a scrolling grid
  item has no automatic minimum.** JSTOR's home page had its heading,
  search and hero in a 144-pixel column, then was laid out 35000 pixels
  wide. `tests/host/charon_shadowgrid_test.sh`.
- **Box lookups and mutation observers cost less on heavy pages.** Boxes
  are indexed by node once per layout, and observers found by target:
  about 7% of the busy time on JSTOR's search results.
- `tests/host/charon_notpage_test.sh` expects a link to audio to be
  saved, as it has been since 0.8.1, and runs in CI.
- docs/CHARON-ENGINE.md: a roadmap for Charon across more than one Dis
  VM.

### Mail

- **mail9p connects with STARTTLS.** `connect name server starttls`
  was refused by the IMAP library as not yet implemented. It connects
  in clear on port 143, reads the greeting, sends STARTTLS and on its
  OK speaks TLS on the same connection; a server declining it is
  refused rather than logged in to in clear. A server may be given as
  `host!port`, for a local bridge's port; the factotum key and the
  certificate are the host's. `tests/host/mail9p_imap_test.sh` drives
  both against a fake IMAP server.
- **mail9p is tested against an IMAP server.** Past `connect`, nothing
  of it was: `tests/host/mail9p_imap_test.sh` runs a session against a
  fake server over verified TLS (an account's boxes, messages, flags,
  search and archive, over TLS and over STARTTLS, and a message sent
  through a fake SMTP server each way), and checks a server
  is refused when its certificate names another host or comes from a CA
  not trusted. The test's CA is its only root, bound over `/lib/certs`.
- **TLS matches an IP address against the certificate's IP addresses.**
  A server reached by address (`127.0.0.1`, a bridge on the LAN) was
  matched only against the certificate's DNS names, so a certificate
  naming the address in an `iPAddress` subjectAltName, as RFC 6125
  has it, was refused. An address is now matched against those alone,
  a name against DNS names and the CN.
- **mail9p sends over STARTTLS, and never in clear.** Sending used
  plain port 25 unless the account used implicit TLS for IMAP, and
  authenticated there with `AUTH PLAIN`: a STARTTLS account would have
  sent the password in clear. smtp(2)'s `authopen` now takes
  `IMPLICIT_TLS` (465) or `STARTTLS` (587, RFC 3207, refused if not
  offered or refused by the server) and refuses `PLAIN`; mail9p sends
  as the account's IMAP mode has it. `smtp=` may be `host!port`. A
  reply's continuation lines (EHLO's) are no longer taken for replies.
- **No "Broken: write on closed pipe" after a TLS connection.** When
  the caller closed its end while the server still sent (an SMTP
  server's `221` after `QUIT`), webclient's TLS reader died on the write
  and the system printed it.

### Veltro and the agent loop

- **serve-llm starts with no model configured.** When
  `~/.infernode/lib/ndb/llm` named no `model=` (or did not exist),
  `serve-profile` passed llmsrv `-M` with nothing after it: the next
  option became the model (`-r`), or llmsrv refused to start and
  `/mnt/llm` was exported empty. `tests/host/serve_llm_smoke_test.sh`
  now mounts `/mnt/llm` with the key and reads a session's model.
- **Whole replies.** llmsrv capped every session's output at 1024
  tokens and reported a reply cut off by it as `end_turn`. The cap is
  now the backend's, and a cut-off reply is `STOP:max_tokens`; the loop
  continues cut-off text and sends cut-off tool calls again rather than
  running them.
- **Current Claude models, thinking and streaming.** The aliases name
  the 5.5 models (default `claude-sonnet-5-5`), each request carries
  what its model accepts, thinking blocks are kept and sent back with
  their signatures, and the Anthropic path streams. Not yet run against
  the API itself, only against recorded requests and responses.
- **Retries.** A request refused before any of its answer was shown
  (429, 5xx, 529, a backend not yet listening) is retried with backoff,
  honouring `Retry-After`. llmclient waits up to 5 minutes for a first
  byte, so a request queued on a one-at-a-time server is not lost.
- **Compaction before a session outgrows its model's window.** llmsrv
  compacted at a fixed 150,000 tokens, past gpt-oss's 65,536 on SGLang
  and Ollama's default 4096. Each model's window is now learned from its
  backend (vLLM, SGLang, Ollama, Anthropic), is a file
  (`/mnt/llm/<id>/window`, or `window=` in `/lib/ndb/llm`), and is
  learned again from a "context too long" refusal, after which llmsrv
  compacts and asks once more. A turn of many tool results is compacted
  in its middle, the step under way kept whole.
  `tests/host/context_window_test.sh`.
- **Child agents work.** No spawned child ever had a model: tools9p kept
  `/mnt/llm` out of spawn's name space. Children now get it, and native
  tool definitions.
- **Steering and a stable prompt.** Input typed during a turn is
  delivered with the next tool results. The system prompt is sent once
  (later changes ride on the next message), and only `exec` and
  `spawn` docs are inlined, about 49 KB less with every tool on.
  `veltro -r` restores the exact history.
- **Tools.** `edit` takes several changes per call and matches past the
  read tool's line numbers, trailing blanks and curly quotes; `read`
  gives 2000 lines or 30 KB and the next offset; `exec`'s timeout is 30
  s (settable to 120), and long output keeps its start and end; read-only
  calls in a batch run concurrently. The `limbo` tool may edit and
  compile the agent's own Limbo and closes its model session after each
  call (they had piled up to llmsrv's limit). Tools that call a model
  get the model's time limit, not 60 s. `task` refuses a brief naming a
  folder the task would not see, saying which `paths=` to add.

### Bare metal

- **NaN and infinity on the 64-bit kernels.** libkernfp took a double
  apart assuming a 32-bit `long`, so `isNaN` never saw a NaN and `Inf()`
  was 0.0; the Limbo compiler died on a board with "bad canonical NaN".
  `strtod` now also reads `Inf`, as reals are printed. `tests/nan_test.b`.
- **A Pi 3B+'s Bluetooth controller gets the board's own address.**
  Every 3B+ reported the patch's default `43:45:c0:00:1f:ac`.
  `btboardaddr(1)` gives it the address Raspberry Pi OS does, from the
  board's serial, unless the card's `bt` file names a `bdaddr`.
- **`/dev/gpio` lists its pins by name.** The generator formatted each
  name on its own stack, gone by the time the listing used it, so every
  pin listed as nothing.
- **bt9p: a listen open on a queued call is not refused.** The `listen`
  file was mode `444`; when a call arrived before the listener, the
  read-write open was refused and `listen(1)` exited, and every later
  call to that PSM was turned away. Under load, 3 L2CAP connections in
  20 s instead of about 350.
- `baremetal_test.sh` keeps the bcm2837 shell transcripts and finds a
  command's reply after its echo, past console lines that interleave.

## [0.8.1] - 2026-10-22

This release fixes what 0.8.0 shipped broken. Charon opened on a test
fixture that no package carried. Packages left out `man`, `doc`,
`icons`, `appl` and `n`. An idle emulator with a page loaded kept a
whole core busy. Every package now runs its own Charon before it is
uploaded. Charon can now complete an institutional sign-in through
Microsoft and download what it cannot show. Xenith no longer exits
when typing beside a Zerox, and its new `Live` command keeps a
document's preview current as you type. On the bare-metal kernel,
USB disks, serial adapters, Ethernet adapters, touchscreens and
non-boot keyboards work on real hardware.

### Security

- **A CNSA-mode mismatch says which side is in CNSA mode.** A node
  with `CNSAMODE` set and one without failed authentication with only
  "bad ml-kem public key length"; each side now says whether it or its
  peer uses ML-KEM-1024, and to set `CNSAMODE` alike. On macOS the
  Dock and a terminal can start an emulator with different
  environments, so one machine could reach a CNSA server one way and
  not the other. `tests/cnsa_nodepair_test.sh` covers both mixes.
- **Charon's page files no longer show a password.** `forms` and a
  password input's `dom/N/attrs` showed the value as typed, so anything
  given the window's files, an agent among them, could read it. They
  now show `********` when the field holds anything; the page, its
  scripts and the submitted form still have the real value
  (`tests/host/charon_password_test.sh`).

### Packages

- **Charon opens on a start page that ships.** Its home was
  `tests/charon/pages/article.html`, and no package carries `tests/`,
  so every released Charon since 0.6.0 opened on "file does not
  exist". `lib/charon/start.html` has a search box, places that render
  in Charon, and the keys. `tests/host/charon_home_test.sh` checks the
  home is under a directory every release job stages.
- **Each package is tested before it ships.**
  `tests/host/release_smoke_test.sh` runs a staged package's own
  emulator on its own tree: headless Charon must show its start page
  and a forty-section page whole; GUI packages also open the page in
  Xenith and in Lucifer's presentation view. A failure stops the
  upload.
- **`man`, `doc`, `icons`, `appl` and `n` are shipped.** `man` found
  no pages, Tk programs could not load their icons, and the debugger
  had no source. Without `n`, a fresh install's first start made the
  user's home inside the package. `appl` ships without its `.dis`.
- **The app icons sit on the macOS grid.** InferNode's and Xenith's
  icons are rounded squares with a margin and shadow, not full-bleed
  squares. On Linux the running window is the pinned dock entry, not
  a second generic icon, and Xenith's window is titled Xenith. The
  Brimstone logo in Lucifer's header is on a clear ground.

### Emulator

- **An idle emulator no longer burns a core.** With a web page loaded,
  the idle collector went round the heap again and again, freeing
  nothing: 99% of a core for as long as the emulator sat idle. It now
  rests until the heap has changed.

### Charon and the browser engine

- **A page left is let go.** Layout kept the boxes and words of the
  last documents after the page was left: 190 MB stayed after leaving
  a 4,000-paragraph page for `about:blank`; now 6 MB.
- **Microsoft and SAML sign-in.** Pages are told CSS does not animate,
  since it does not, so a page waiting for `animationend` takes its
  static path. A form a script submits by POST is posted. A POST body
  longer than one 9P message is sent whole (webfs kept only the last
  piece). Together these take a JSTOR sign-in through Microsoft and
  OpenAthens to the end.
- **Forms hold the controls HTML puts in them.** Controls are numbered
  in document order, including shadow trees; removed controls and a
  `<template>`'s content are left out; a control's `form` attribute is
  honoured; entries are sent in tree order.
- **Web components.** A button's label in `forms` and `dom/N/text` is
  the one shown through its `<slot>`. A label's `for` names a control
  in its own tree, so one component's label no longer ticks another's
  box.
- **Binary bodies.** `arrayBuffer()`, `bytes()`, `blob()` and XHR's
  `arraybuffer` give a response's bytes as they came, not decoded as
  UTF-8; binary request bodies go as their bytes.
- **Downloads.** A page navigated to that Charon cannot show, such as
  a PDF, is fetched whole, saved in `$home/Downloads` under its
  Content-Disposition name, and plumbed, so Xenith or Lucifer opens
  it. charon(1) has a Downloads section.

### Xenith

- **Typing beside a Zerox no longer kills the editor.** The arrow
  keys, Home, End and the control keys committed only the typing
  window's copy of the typing, and the next key tripped a fatal check
  that left a frozen window. They commit through every window, as
  Plan 9 acme does. A copy out of step anyway is recovered and
  reported in Errors. A fatal error now closes the window, and a dump
  with a Zerox loads back.
- **`Live`** turns a document's live preview on and off. A live
  Markdown, HTML or troff document is set again 600 ms after typing
  stops, unsaved edits included, keeping its place and zoom. `Live`
  in the text's tag opens the document beside it if none is shown.
- **Every click reaches the page.** A click on anything but a link or
  a form control was dropped, so script-driven buttons, such as a
  cookie banner's, could not be pressed.
- **A page's viewport is the window's height**, not 600 pixels, so a
  dialog sized to it is no longer cut off.

### Veltro and the agent loop

- **The Limbo compile gate runs**, and `limbo compile <file.b>`
  checks any file.
- **Edits to user folders are staged**, reported as staged, applied
  with `task promote` after approval and discarded with `task revert`.
  Staged changes are offered back after a restart, never applied over
  newer edits.
- **Closing a task mid-turn no longer takes down the UI**, and closing
  one stops its agent, tool server and model session.
- **A failing model service is said so**, shown as "Model unavailable"
  rather than as the agent's reply, and its task is marked failed.
  `/stop` stops a running turn; what the user types during a turn is
  shown at once.
- **Compaction waits for the end of a turn.** llmsrv compacted
  history inside a tool exchange, after which the API refused the
  results and the turn died.
- **`write` and `edit` keep native content intact**, and a task's
  status lists the documents it has made.
- **The model is the server's.** Client-side model selection is gone
  (`task model=`, `spawn model=`, `veltro -m`).

### Documents

- **A PDF page whose box is not at 0 0 is painted**, with its words
  and links in place; cropped figures came out blank.
- **`man -t`** writes troff `-man` output for tr2pdf.

### Bare metal

- **USB disks on a real xHCI controller**: SuperSpeed ep0, composite
  devices, one endpoint number both ways, and disks past 2 TB. dossrv
  reads FAT32 partitions and volumes past 2 GB. Every logical unit of
  a card reader is a disk of its own, and cards may come and go.
- **USB serial adapters** (CDC-ACM, FTDI, CP210x) are `eia(3)` ports,
  `/dev/eiaU<n>`. A control request with wValue's top bit set lost its
  wIndex and wLength on every xHCI machine; fixed.
- **USB Ethernet**: CDC ECM and NCM, beside a kernel NIC on spare
  instances `#l2` and `#l3`. A second interface takes its own address
  by DHCP but leaves the default route alone.
- **USB pointers and keyboards from the HID report descriptor**: mice,
  touchscreens and tablets (absolute positions through `/dev/pointer`'s
  new `a` verb), and keyboards without the boot protocol. Device
  quirks are data in `/n/dos/usbquirks`.
- **Wi-Fi**: one DHCP client per interface, renewing its lease; the
  firmware keepalive on every chip. A Pi 4 soak had collected 93 stuck
  DHCP clients and lost its link every 8.4 minutes.
- **The console scrolls by copying** in a screen-sized framebuffer and
  never moves the scanout window, which left the screen 80 px low on a
  1280x800 panel.
- **`#P` on the Pi 3B+** reports the firmware's temperature and
  throttle flags, as on the Pi 4.
- docs/arm64-jit/BENCHMARK-arm64-bcm2711.md: jitbench on a Pi 4B,
  2.6x to 3.7x the 3B+.

### Build

- CI: a merge to master no longer cancels the run of the one before.

## [0.8.0] - 2026-10-15

This release makes TLS post-quantum by default: the hybrid key exchange
documented before was never sent, because its codepoint was wrong. A
node can now be CNSA-strict to its peers and still reach the web. The
Raspberry Pi 4 kernel has run on a board, and does gigabit both ways.
Characters outside the Basic Multilingual Plane, emoji among them, now
survive the trip from bytes to a Limbo string and back. Delegation in
the agent loop works again after its move into veltrosrv, the
LLM-maintained wiki writes pages for the first time, and `dict` reads
the OED as on Plan 9. Three services moved from `/n` to `/mnt`
(wiki9p, speech9p, wallet9p); scripts that name the old paths need
changing. See Name space.

### Security

- **TLS is post-quantum by default.** The client offers the
  X25519MLKEM768 hybrid first, with X25519, P-256 and P-384 for servers
  that do not take it. Cloudflare, Google, Wikipedia, the BBC, OpenAI and
  Anthropic negotiate it; GitHub falls back to X25519. The hybrid was
  documented before but never sent: its constant was 0x4588, the
  decimal codepoint 4588 read as hex, where it is 0x11EC. `tls->client`'s
  `Conn` has a `group` field naming the group negotiated.
- **`CNSAMODE` no longer makes TLS CNSA-strict.** It governs
  authentication between nodes (ML-KEM-1024, ML-DSA-87) as before. TLS
  that offers only SecP384r1MLKEM1024 is now the host `CNSATLS`
  (`/env/cnsatls`). Public servers do not offer that group, so with
  `CNSAMODE=1` every HTTPS site failed with `alert level=2 desc=40`; a
  node can now be CNSA-strict to its peers and reach the web. A
  deployment that wants strict TLS sets `CNSATLS=1` as well.
- **`/tool/meta/nodevs` is a fact, not a declaration.** tools9p reported
  `unset` unless its launcher passed `-N`, and Lucifer's boot does not, so
  `nsaudit -m /tool` on a live session reported a high `DEVICE_GATE_BYPASS`
  that was not there: every tool tools9p runs runs with `NODEVS`, or is
  refused. It now always reports `set`; `-N` is accepted and ignored. The
  profile test starts a live tools9p for each `nsaudit` profile fixture,
  and for three compositions of them, and requires the same report
  (INFR-456).

### Name space

- **wiki9p mounts at `/mnt/wikia`, not `/n/wikia`.** It invents its own
  schema, so it belongs under `/mnt` (docs/NAMESPACE-LAYOUT.md); `/mnt/wiki`
  is wikifs, the store beneath it. The wiki tool is granted `/mnt/wikia`
  and nothing else is; neither name can be granted as a path. A script
  that binds sources into `/n/wikia/raw` now binds them into
  `/mnt/wikia/raw` (INFR-402).
- **speech9p mounts at `/mnt/speech`, not `/n/speech`.** It invents its
  own schema (`say`, `hear`, `voices`, `ctl`), so it belongs under `/mnt`
  (docs/NAMESPACE-LAYOUT.md). The `say` and `hear` tools are granted
  `/mnt/speech` as before, and nothing else is. Scripts that write
  `/n/speech/say` or `/n/speech/ctl` now write `/mnt/speech/say` and
  `/mnt/speech/ctl`; a remote speech host exports and mounts
  `/mnt/speech` (INFR-403).
- **wallet9p mounts at `/mnt/wallet`, not `/n/wallet`.** It invents its
  own schema, so it belongs under `/mnt` (docs/NAMESPACE-LAYOUT.md). The
  wallet tool, payfetch, x402 and wm/wallet follow it. An agent granted
  `/mnt/wallet` sees the same narrowed view as before (accounts, `default`,
  `network`, and in each account only its proposal and read files). The
  trusted controls under both names stay ungrantable. A path beneath
  `/mnt/wallet` grants nothing, and nsconstruct no longer lets a `/mnt`
  path it declined come back as an extra root. Scripts that write
  `/n/wallet/ctl` or read `/n/wallet/<account>/...` now use `/mnt/wallet`
  (INFR-400).
- **The LLM-maintained wiki works.** wiki9p had never written a page:
  - it read llmsrv's hex session names as numbers, so every model request
    failed;
  - a command's result read back empty unless the read happened to come
    after the work, so the agent's `wiki` tool always returned nothing;
  - concurrent commands shared one model session;
  - `status` deadlocked when nothing was bound on `raw`;
  - pages were listed through wikifs's `map`, which is a lookup, not a
    list.

  Now a result is read on the fid that wrote the command, the read waits
  for it, and operations run one at a time. wikifs also listed a new page
  only once the clock had ticked: its forced map reload trusted a qid
  version that a host file system can leave unchanged.
  `tests/host/wiki9p_test.sh` runs the whole loop against a scripted
  model.

### Window manager

- **Closing `wm/colors` no longer takes down `wm/wm`.** Its exit is a
  `killgrp` (wmclient), and it never took a process group of its own, so
  Delete from the menu killed whatever had started it: `wm/wm` itself
  when run from wm's shell, or the shell window it was typed in.
  `tests/host/wm_ghost_test.sh` deletes and then kills a `wm/colors`
  under `wm/wm`: wm stays up, and where the window was is wm's
  background again (INFR-433).

### Text

- **Runes are 21 bits on every hosted platform** (#918). Each hosted
  `lib9.h` declared a 16-bit `Rune` and `lib9/rune.c` decoded at most
  three bytes of UTF-8, so the four bytes of an emoji became error
  runes, and writing the string back produced `C2 80`. `Rune` is now
  `unsigned int` with `UTFmax` 4, as the native kernel already had;
  `sys.m` has `UTFmax` 4, `UTFerror` 16rFFFD and a new `Runemax`.
  `sys->char2byte` encodes runes above U+FFFF, Tk key events carry 21
  bits, the Limbo compiler takes `\UXXXXXXXX`, and `convcs` joins and
  splits UTF-16 surrogate pairs. The amd64 JIT read `s[i]` on a rune
  string as 16 bits; it reads 32, and the 386, arm, thumb and power JITs
  hand `indc` to the interpreter. The Windows emulator converts Win32
  strings as UTF-16, and Android converts SMS text from UTF-16, not
  JNI's modified UTF-8. Xenith's and Acme's temp files hold 4 bytes a
  rune.

### Charon and the browser engine

- **Pages at the display's pixels to the point** (#899). On a Retina
  screen pages came out half size in the standalone Xenith app. The
  engine lays a page out at `$displayscale` when that is 1.1 or more:
  sharp, not a 1x rendering scaled up.
- **A page leaves nothing behind when it goes.** Its web fonts are
  closed with it (#919); before, every face any page had downloaded
  stayed in OutlineFont's table. With scripts on, a realm that quit
  cleanly left its `setTimeout` sleepers and fetches running, and with
  them the realm's heap; its process group is now killed (#920).
- **Back and Fwd return to where the page was left** (#894, #902), in
  Charon and in Xenith, not to its top.
- **A form with no `action` is submitted to its own page** (#914), not
  to `?q=...` opened as a file.
- **A disabled field takes no click** (#895), and a read-only one takes
  no keys. In Xenith, typing into a disabled field opened the Errors
  window under the pointer, which took the rest of the keys.
- **An element's position is its own boxes, not its `::after`'s**
  (#900), in `Session.boxof`, `dom/N/box` and `getBoundingClientRect`.
- **Two ways a page stopped Xenith** (#892): layout's `curdoc` was left
  pointing at a page's iframe, so a click looked up the page's boxes
  among the frame's nodes. A page's fault is now the page's, not
  Xenith's.

### Xenith

- **Agent typesets its replies** (#898). The reply streams in as text
  and is typeset as markdown when the turn ends; `Render` in the tag
  switches between the two. The window no longer repeats an approval
  request without end, and a failed typeset no longer hides its text.
- **A page loading in a window whose events another program reads no
  longer makes Xenith quit** (#896) with `xenith: no window owner`. The
  document view's work now locks the window, not only the row.
- **A fixed header stays at the top of the window** (#903), instead of
  being drawn again on each strip a scroll exposed.

### Dictionary

- **`dict` reads the second edition of the OED, as on Plan 9** (#893),
  and `Dict word` in Acme or Xenith opens a window of its entries. The
  text is copyright and is not shipped: a user supplies it, as files or
  from a server that exports it over 9P (`dict(7)`). Characters above
  U+07FF were dropped by every dict module; they are not now. The tag
  scripts in `xenith/dis` (`Goog`, `Pedia`, `Slide`, ...) were tracked
  without execute permission and none of them ran; they do.

### Veltro and the agent loop

- **Delegation works again after the move into veltrosrv** (#917). What
  looked like model failures were harness bugs: task agents had no
  tools, activity 0 lost its own at its first delegation, every
  lucibridge shared one `/mnt/veltro`, replies repeated each turn, and
  llmsrv's `/stream` lost text. Activity 0 is now told when a task
  finishes, by a `[task-event]` with its report, instead of polling, and
  the user can keep talking to it meanwhile. Inputs over 8K arrive as
  one turn. `tests/host/agent_delegation_test.sh` runs in CI.

### Emulator

- **An allocation a pool refuses says how much, why and for whom**
  (#905): the size, the reason (the pool's maxsize, the 1 GB block
  limit, a restricted Prog's reserve, or the host), the caller (as
  image+offset on Linux, for `addr2line`), and the pool's state.
- **`Display.writeimage` finishes on an image wider than the display's
  buffer** (#897); it looped forever holding the VM, so `charonshot`
  and `scap` hung on a Retina-wide window.
- **The launchers give the Dis heap 1536 MB** (#921), from 512 for
  Xenith and 1024 for InferNode. Charon with scripts on needs it; the
  pool costs nothing until it fills.

### Documents

- **PDF text from fonts whose ToUnicode maps one code to several
  characters** (#911): ligatures such as "ff", "fi" and "ffl" extract
  as their letters.

### Bare metal

- **The Pi 4 kernel runs on a Pi 4** (#912, #915, #922), a 4B rev 1.5
  with 4 GB. On the board: SD card power on EMMC2 and the GENET receive
  ring fixed, a serial loader, USB keyboard and mouse together behind
  the VL805 (the xHCI interval was read in the wrong unit), all of its
  memory, temperature in `#P`, and `tryboot.txt`. Gigabit TCP both ways
  (out 537 to 890 Mbit/s, in 932) from a send queue sized to the board,
  and SD reads from 1.7 to 19 MB/s raw by reading multiple blocks. The
  console no longer interleaves the cores' lines character by
  character, and `/dev/sysstat` reports idle ticks per core.
  `os/bcm2711/README.md` lists what each subsystem did on the board.

### Build

- **`makemk.sh` builds `mk` for the host it runs on** (#913); on Linux
  it compiled against the macOS headers and failed.

## [0.7.0] - 2026-10-13

This release gives InferNode a JavaScript engine of its own, and Charon
runs pages' scripts with it (off by default: `scripts on` in charon(1)'s
settings). Browsing is the other half: a grind of 40 live sites, six
links and Back on each, went from clicks that did nothing and seven
sites stuck for good to 316 of 320 navigations completed and none stuck.
Layout and style are incremental, a click lands on what is drawn, and
pictures come in from the top of the page. Documents (PDF, Markdown,
Mermaid, HTML, images) share one view in Xenith and in a new wm/page.
The Dis VM, its JITs and the Limbo compiler had a run of memory-safety
fixes, found mostly by the engine's fuzzer. Two fixes are urgent for
users of 0.5.0 and 0.6.0: their macOS tarballs do not run on Apple
Silicon, and Xenith could write a file over 10 KB empty on Put.

### JavaScript

- **A JavaScript engine of InferNode's own** (#848), in Limbo on Dis
  (`appl/lib/js`, `docs/JS-ENGINE.md`): current ECMAScript to register
  bytecode and an interpreter, regular expressions with Unicode 17 data,
  generators, async functions, promises, modules, and the built-ins
  through typed arrays, Proxy and BigInt, with a heap and collector of
  its own. test262: 98.3% of `test/language`, 99.1% of `test/built-ins`.
  Hot functions compile to Dis modules (`jsjit`), which the Dis JIT
  compiles; a verifier checks each, and `jsfuzz` compares the tiers.
  `js(1)` runs scripts; `jsfs(4)` serves realms as files.
- **Charon runs a page's scripts** in a realm confined before it runs
  anything to a name space of its grants: the DOM, events, selectors,
  forms, CSSOM, geometry, fetch and XHR, timers, storage, cookies,
  observers, custom elements, import maps, Intl. A page's network is
  `originfs(4)`, an origin filter in front of webfs that holds requests
  to CORS. Scripts are off unless `scripts on` is in the user's
  settings. The old `appl/lib/ecmascript` is gone; Jwin uses the new
  engine.

### Charon

- **Layout and style are incremental** (#861, #860): a change journal on
  the document and a rule index restyle only what a script changed
  (`:has`, siblings, shadow trees), unchanged blocks keep their layout,
  flex items are measured once, text and SVG are cached. On live sites
  with scripts on, layout time over ten seconds fell from 12953 to
  199 ms on a GitHub repository and from 2701 to 803 ms on BBC News.
- **Leaving a page no longer stops the browser** (#888). A page's realm
  took its process group only once the engine had loaded, and leaving
  the page killed that group: until then, the browser's own, window and
  all. A realm killed holding the session's lock, the realm list's, or
  style's class table's left it held, and every click after waited for
  ever. Locks now know their holder and are taken back from one that is
  gone (#865 did this for the layout lock; its check, made from inside a
  realm, took a live holder for dead, and is fixed).
- **A click lands on what is painted there** (#875, #880): hit testing
  follows paint's stacking order (z-index, stacking contexts), so a
  headline raised over a card's stretched link is clicked, not the card;
  and a box positioned against the root clips its overflow for clicks as
  for paint (GitHub's screen-reader headings took the clicks on the file
  list).
- **With scripts on, `<noscript>` is hidden and its content is text**
  (#873), and `@media (scripting)` matches: craigslist's and Apple's
  no-JavaScript curtains no longer cover their pages.
- **A page's console is a file** (#873): what its scripts log, uncaught
  exceptions and CORS refusals go to `/mnt/charon/console`, not the
  terminal; `/mnt/charon/errors` lists what the page could not fetch. A
  CORS refusal of an error page says it was one.
- **Pictures come from the top of the page down** (#882): the first
  screen's pictures arrived in 6 s where they took 13.5 (CNN), 3 s where
  they took 10 (the Guardian). Pictures are kept for the session (#869),
  so going Back does not fetch them again, and a GIF with no colour
  table decodes (#867).
- **A link to what Charon cannot show is not fetched** (#887): an mp3
  linked from a podcast page was fetched whole (20 MB ran a page load out
  of heap) and parsed as HTML. webclient's `requesttypes` and webfs(4)'s
  `types` read only the bodies asked for; the page says what the file
  was.
- **The window keeps what it shows while a script is busy** (#863), and a
  widget asking for another size repaints only what moved (#862): pages
  no longer flash as their pictures load.
- **Links go where they say** (#866): a URL's host ends at `?` and `#` as
  well as `/` (`cnn.com?x=...` went to the wrong host), and URLs are
  percent-encoded as a browser sends them (Thai paths, spaces).
- **TLS: secp384r1, and handshake messages longer than a record** (#868),
  for pantip.com, w3c.social and instagram.com; the connection pool is
  changed under a lock (#847), which lost modules from GitHub's module
  graph.
- **The window is the size it asks for** (#877): wm/wm kept every
  application's window at what its widgets needed (Charon 380x300 for its
  1024x768); `tkclient` now turns off geometry propagation for a toplevel
  given a size.
- **`ctl scroll` moves the window's view** (#876), and **an inline box's
  place is its pieces in the lines** (#881): `dom/<n>/box` gave a link in
  a paragraph as 0 by 0.
- **Known limits**: sites that refuse a browser they do not recognise
  (by its TLS handshake or a script challenge: Stack Overflow, Reddit,
  Amazon, Medium and others) answer 403; craigslist needs `SharedWorker`,
  which the engine does not have; heavily scripted sites (YouTube,
  GitLab) render nearly empty; pictures are decoded one at a time.

### Dis VM, JITs and the Limbo compiler

- **`a[i] = f()` makes the call before finding the element** (#856): when
  `f` replaced `a`, its result was written into the freed array. Rebuild
  from a clean `dis/` to drop bytecode made by the old compiler.
- **Two inliner faults** (#830): a temporary argument freed before its
  element was read, and `v = f(v)` reading members already written.
- **A `ref fn` of a module's own function no longer adds to equal module
  types' link table** (#872): `load Cmd "/dis/cut.dis"` failed in any
  module of the same shape, which is how `awk_test` skipped every test.
- **A compiled module returning after its last reference dropped**
  (#826): its registers were loaded after the release, so a Prog resumed
  on another's stack under `-c1`.
- **amd64**: reals in SSE2 (#850; JavaScript ran 10 to 25 times slower
  than on arm64), big `*`, `/`, `%` and `hd` compiled, and a fault in a
  callee caught by its own handler, not its caller's (#883). The most
  negative big over -1 now wraps everywhere.
- **A deep structure is freed whole** when its last reference drops
  (#829), not left to the collector past 64 levels; **a call between
  modules no longer ends a compiled thread's time slice** (#831); past
  half a heap the collector runs on one scheduler pass in eight, not
  every one (#845); `up` is a thread-local variable (#844; Android keeps
  the call, #858).

### Emulator

- **The intermittent `poolfree` crash under `-c1`** (#854): three races in
  Prog group handling inherited from Inferno wrote into freed Progs and
  groups; a stack segment now has room for its 64-bit header; three reads
  past an allocation, found with AddressSanitizer.
- **Name space use-after-frees** (#857): a Prog's groups are swapped, read
  and freed under the locks that guard them; a fault reading
  `/prog/n/ns` could leave a name space hung for good. `pgrp_race_test`
  reproduces the `kchdir`/`namec` race on the runtime (#879).
- **Killing a Prog blocked in the host stops it** (#886): a killed
  `listen` stayed in `/prog` holding its port. emu's exit status is the
  one asked for (`halt 3` exits 3; it was 137 or 0 by a race), and a
  panic exits 1.
- **A root path as long as the host allows** (up to 1023 bytes, was
  139). A longer `-r`, `$INFERNO` or `$ROOT` was cut short without a
  word, and emu stopped at `loading "/dis/emuinit.dis": '/dis' file does
  not exist`, as it did for a root that was missing or not a directory.
  A root too long is now refused, naming its length, and one that cannot
  be used stops emu naming it and why.

### Bare metal

- **Bluetooth on the Pi runs at 3 Mbaud** (#825): hardware flow control
  now holds input when the UART's stage is full, where 3 Mbaud lost most
  of a 1.2 MB push; L2CAP 873 kbit/s, was 94.
- **etherusb's timers no longer hang** when the reply wins (#852): a boot
  left seven blocked processes, now none.

### Veltro and the agent loop

- **A tool call longer than one 9P message runs once, on all of it**
  (#870); it ran once per fragment.
- **Plaintext API keys are imported into factotum**, not bound into the
  name space (#871).
- **LLM API connections go through an HTTPS proxy** when `HTTPS_PROXY` is
  set, with `NO_PROXY` (#878).
- **An unattended campaign's gated call is denied**, not left waiting on
  a dialogue (#885); **subagents load their tools**, within their
  delegation budget (#857).
- **Boot waits for the services it needs, not for fixed seconds** (#884,
  #889): a headless Lucifer reaches INIT in about 0.55 s (was 6).

### Documents

- **A PDF's links work**, in Xenith and in wm/page. pdf(2) reads a
  page's link annotations: a URI, or a page of the document (GoTo, a
  destination, a named destination through the catalog's Dests or its
  name tree). In Xenith, button 3 on a link to a page goes there, and on
  a web address opens it in a browser window in Xenith, as a Markdown or
  HTML file's links now do too: what is opened in Xenith stays in
  Xenith (it went to the plumber, and left a standalone Xenith only
  when nothing took it). In wm/page, button 1 clicked without moving
  follows a link: a page of the document, or the plumber. `doc/links`
  lists a PDF's links.
- **HTML scrolls as smoothly as a PDF.** A flowing document is painted
  off screen into a band round the view; a scroll copies from it and
  paints only the strip it exposes, where a web page used to be laid
  out again, box by box, at every step. The view is no longer filled
  with its background before a sheet is painted, which showed it blank
  mid-paint. A scroll step of a 60 KB page at 1400x1000 went from
  8-13 ms to about 1 ms; Markdown from 3 ms to under 1.

- **wm/page shows documents**: PDFs, images, Markdown, Mermaid and
  HTML in a window of their own, through the view Xenith uses: several
  files read as one, standard input, pages turned, find, go to a page,
  write the page shown as an image, a Tk menu with the pages and files
  (`page(1)`). Only the file shown is held open.
- **The document view is a library**, `sheetview(2)`, shared by Xenith
  and wm/page. It turns sheets (once, as each is painted), paints the
  next sheet the way the view is going, and keeps its place to the
  pixel when laid out again. A document opened again in Xenith keeps
  its place, as it was meant to.
- **PDF paths, strokes and shadings drawn where and as they are**:
  Limbo's `int` of a real rounds, and adding a half first had moved
  every path half a pixel, drawn hairlines three pixels wide, and
  turned full-white shadings black; pages were a point too big. Against
  Poppler the difference falls by another 28%.

- **One document model in Xenith.** A PDF, an image, a Mermaid
  diagram, Markdown and HTML set for reading, and a web page are all
  shown by one view: a column of sheets (a PDF's pages), scrolled
  smoothly across page boundaries, dragged in both directions, zoomed
  (`Zoom+`, `Zoom-`, `Zoom n`, `Fit`, `Fit page`) with PDF pages
  painted again sharp at the scale while the old painting is shown
  scaled, and paged (`Page n`, `NextPage`, `PrevPage`). It replaces
  image mode, Render's document view and browser windows' drawing
  (docs/xenith-documents.md).
- **A PDF opens as a PDF however it is opened.** Named on Xenith's
  command line (`xen file.pdf`, and the plumber starting `xen` when no
  Xenith listens), by Get, by Load, or plumbed to a window already
  open on it, a PDF showed its source; only a new window opened by a
  look or a plumb rendered. Every way now decides by the file's kind.
- **A PDF's or an image's text is read-only.** The body is the
  document's text, for Look, search, Snarf and agents; typing and
  writes are refused, and Put writes it only to a file named.
- **Text on the drawing.** In a PDF or Markdown, a click selects the
  word there, button 2 executes it, button 3 follows the link there or
  looks the word up; a search marks what it finds.
- **Documents as files.** `/mnt/xenith/<id>/doc/`: `ctl` (what it is,
  where the view is; zoom, fit, sheet, Render), `text`, `links`,
  `find`.
- **Loaded only when needed.** The kinds of document are a table,
  `/lib/xenith/doctypes`; each kind's engine is loaded the first time a
  document of the kind is opened, and loads its own dependencies then.
  Markdown and Mermaid are set by `rlayout` and never load Charon;
  browser windows and HTML files share one Charon engine. Xenith no
  longer loads every renderer, twice, when it starts. Lucifer's
  presentation view draws documents through the same engines; the old
  render registry and renderers are gone.
- Each PDF window keeps its own page (they shared one).
- **PDF text as it was set.** Every glyph is drawn from its outline at
  the screen's resolution, placed by the PDF's own widths to a quarter
  pixel; no bitmap fonts. Embedded Type 1 fonts are drawn (they were
  replaced by a sans bitmap, as every font not embedded was); a font
  not embedded is drawn by a face with its metrics (TeX Gyre Termes,
  Heros, Cursor for Times, Helvetica, Courier). Glyphs are found as
  the spec says (encodings, Differences, CMaps of mixed code lengths,
  CIDToGIDMap); word spacing, rise, horizontal scale and text render
  modes are applied, text as a clip among them; text is clipped; Type 3
  glyphs are drawn; text at any angle is rasterised as itself. Against Poppler, over 62 pages chosen by font
  kind, the difference falls by a third, and no page is worse.
- **PDF pages painted once, at their scale**, onto the view's own
  image: no longer at twice the scale and averaged down. Fourteen pages
  of a paper are first painted in 1.7 s, not 6.3 s, with an image pool
  of 9 MB, not 35 MB.
- **Long and large PDFs open at once.** Pages are indexed once a
  document, not found by walking the page tree (opening asked every
  page its size, so 1310 pages took 15.8 s; now 0.3 s, and 20000 pages
  0.3 s); a document's text is joined once (the PDF reference's 2.5
  million characters ran out of memory); object streams are kept, not
  decompressed for each object; cross-reference entries are values,
  streams and CFF glyphs slices, not copies (the reference opens in
  40 MB of heap, not 76; a page in a 16 MB CID font is drawn in 17 MB,
  not 63). Xenith shows a document before its text is read, finds the
  visible pages by halving rather than scanning, searches pages' text
  and works out where on a page only when it is shown (the reference:
  8.7 s to 0.14 s), and keeps the words of only 32 pages.
- **PDF streams through every filter they name**, and LZW, ASCII85
  and RunLength decoded: a font program in ASCII85 and Flate was cut
  short, and its font replaced.

### Platforms and releases

- **The macOS tarball runs on Apple Silicon** (#859): from 0.5.0 to
  0.6.0, its bundled libraries' signatures were broken by
  `install_name_tool`, and `o.emu` was killed at exec. The release now
  signs them and runs the staged emulator before archiving. The DMGs
  were not affected.
- **iOS builds from master again**, with a CI job that boots it in the
  Simulator (#855); Tk applications and the plumber run there, and
  Xenith appears.
- **Xenith for Linux**: `xenith-<version>-linux-amd64.tar.gz` and
  `-linux-arm64.tar.gz`, the Linux GUI release's emulator and runtime with
  its own launcher (`./xenith [file ...]`), desktop entry and icon, as
  `Xenith.app` and `Xenith.exe` are for macOS and Windows. Its
  `setup-desktop.sh` adds Xenith to the app menu, opening the files it is
  given, and puts `xenith` on the PATH.
- **Version and publisher in each app's details**: `InferNode.app` and
  `Xenith.app` carry the release's version in Info.plist (they said 0.1),
  and `InferNode.exe` and `Xenith.exe` take theirs from `include/version.h`,
  as the About box does (they said 0.2.0), and name InferNode.io as their
  company. The macOS About box links to github.com/infernode-os/infernode.

### Xenith

- **Put no longer writes a large file empty** (#890). A file over 10 KB
  is written in the background, and the writer read the window's text
  from its own process while Put set a document shown beside it again
  from the same buffer: the file was written empty and the window's text
  left broken. The writer now writes a copy taken at Put, and an edit
  made during the write is no longer marked saved. Affects 0.6.0 and
  earlier when a large file is edited while it is written.
- **Button 2 held on a document's scroll bar follows the mouse** (#864),
  as it does in a text window.
- **A file opened for the plumber no longer races the window files.**
  Xenith handled a plumbed message without holding the row, which every
  other change to its windows holds; acme's threads never ran at once,
  Xenith's procs do. A plumbed open beside a 9P request (a window
  deleted through `/mnt/xenith`, say) could corrupt a frame and stop
  Xenith with `bad assert in read`. `xenith_doc_test` now runs with a
  plumber, as a session has one.

- **A document shown beside its text is set again on Put**, or when
  its `doc/ctl` is written `refresh` (from the unsaved text, for
  scripts), not at each edit. Each keystroke used to lay the page out
  again from the file's committed text, which did not yet hold what was
  being typed: the shown window flickered and kept the old text, and an
  HTML page took half a second a key. The old drawing now stays until
  the new one is ready.
- **Finder opens files in Xenith.app**: Open With, or a file or folder
  dropped on its Dock icon, opens in the running Xenith or starts one,
  and a file dropped on Xenith's window opens in it on every host. The
  emulator gives each path to a new `/dev/hostopen` (`cons(3)`);
  `hostplumb -p` plumbs it, as `lib/xen/boot.sh` does. `Xenith.app`
  declares the document types, as an alternate handler that never takes
  over a file type.
- **File names with blanks**, as Finder hands many, are quoted in the
  tag as plan9port's acme quotes them, and read back whole. Before, a
  change to the tag renamed such a window to the part before the blank,
  and Put wrote that file. A selected name looked at (B3) may have
  blanks in it.

### Window system

- **New from wm/wm's menu takes the first time.** A button-3 click that
  never moved chose nothing, though New is the item under the pointer,
  and once New was chosen the sweep waited for a release the menu had
  already had, so a press that came with no motion before it (as a
  trackpad sends) was lost and the cross never swept. Resize, Move,
  Delete and Hide waited the same way for their gunsight. A click that
  never moves now chooses New, as rio's does; any other button cancels.
  `tests/host/wm_test.sh` drives the menu, the frame and focus and
  checks where they leave the windows.
- **A theme switch reaches wm/wm's windows.** Xenith's Theme (or
  Settings, or a write to `/lib/lucifer/theme/current`) changed only
  the program that made it under a standalone wm/wm: Lucifer tells the
  windows it hosts, but wm/wm at the top watched nothing. It now
  watches the theme and passes `retheme` to every window, hidden ones
  too, and its menu (and every `menuhit` menu) takes the theme's menu
  colours as it opens instead of fixed greens.
- **Every window's frame follows a theme switch, and sam, scene and
  page's insides too.** A Tk window given an explicit colour has its own
  copy of the palette, which a live `retheme` passed over, so the frames
  of charon, editor, fractals, ftree, keyring, man, matrix, page,
  settings, shell and wallet kept the old windowborder. Tk now records
  which colours an option set, and a `retheme` refreshes every other
  colour of every widget. sam, scene and page read the theme only at
  start; they now take it again on a switch. fractals, man and keyring
  recoloured widgets without repainting them, so a switch could leave
  them stale. `tests/host/wm_theme_test.sh` runs every wm application
  through a switch and checks it by pixel.
- **One job per mouse button, as in Plan 9.** wm/page's operations
  (paging, zoom, fit, turning, find, go to, write) move to button 2, and
  button 3 lists the pages and files to choose from, as Plan 9's page
  does; wm/sh's edit menu was already on button 2 and wm/wm's window
  menu on 3. The convention is written down in
  `docs/DESIGN-PRINCIPLES.md`. wm/page sets Markdown and HTML in
  Xenith's faces (Go and Go Mono); it used the default font, which has
  no em dash.
- **`/chan/uitest` types text** (`text STRING`), and is documented in
  `wm(1)`. `tests/host/page_test.sh` now drives wm/page through paging,
  the wheel, a drag, the button-3 menu, fit, zoom, turning, two files
  and standard input.

## [0.6.0] - 2026-10-10

This release ships Intel Macs their own DMG and headless tarball, and
Xenith as an app of its own, `Xenith.app` and `Xenith.exe`, beside
InferNode in every release. Charon has a new engine,
written for this tree, at 81.9% of the WPT reftests. The agent loop is one
program, `veltrosrv`, served as files. A headless node lends its desktop
to another InferNode's screen through stock `cpu(1)`; the screen is the
window, resizable, with one window frame for every app; `wm/sam` edits;
and `scene` draws 2-D situations as files. Bringing the amd64 JIT to
macOS found two bugs it had on every host; see Dis VM and JITs. Security
covers a mode-777 rename on 64-bit hosts, an approval bypass in the agent
loop, and two post-quantum fixes.

### Platforms and releases

- **Intel Macs** (#791): `infernode-<version>-macos-amd64.dmg` and
  `xenith-<version>-macos-amd64.dmg`, signed and notarized as the arm64
  ones are, and a `-macos-amd64.tar.gz` headless build. Built and tested
  natively on GitHub's `macos-15-intel` runner; no universal binary. The
  build scripts, `makemk.sh` and the emu mkfile take `OBJTYPE` from
  `uname -m` and the Homebrew prefix from it. JIT memory on macOS now
  comes from the near-text allocator Linux uses, and an integer divide by
  zero in compiled code is `zero divide`. A GP fault on spawn, found only
  on real Intel hardware (Rosetta hid it), came from an `aligned(16)`
  `FPU` struct the pool allocator could not honour.
- **Xenith ships as an app of its own**, alongside InferNode in every
  release: `Xenith.app` (a signed, notarized `xenith-<version>-macos-<arch>.dmg`)
  and `Xenith.exe` (`xenith-<version>-windows-amd64.zip`), with their own
  icon (#784). Each is the same emulator and runtime tree as InferNode,
  running Xenith alone as `tools/xen` does, and shares `~/.infernode` with
  it. `Xenith.exe` opens the files on its command line (Open With, or
  dropped on it). `xen`, `xen.ps1` and both apps start through one script,
  `lib/xen/boot.sh` (docs/XEN.md). `xen.ps1` now starts the plumber and
  the model service, as `xen` does.
- **Acme's and Xenith's commands ship.** Each editor binds its own command
  directory before `/dis` (`acme/dis`, `xenith/dis`: `win`, `adiff`, `Mail`,
  `Agent` and the rest), as upstream Inferno's acme does. Releases staged a
  fixed list of top-level directories that never included `acme/` or
  `xenith/`, so in a shipped tree neither editor could run its tag
  commands, and Acme had no colour schemes. Every release job stages both
  now, and the build manifest covers both command directories.
- **Android boots to Lucifer again** (#768). Android 0.2.0 showed a blank
  screen: APK packaging drops empty directories and `/mnt` was not on the
  placeholder list, so `msg9p` and `luciuisrv` could not mount. `mnt`,
  `mnt/llm` and `tmp` are staged now, and both the APK and the release
  workflow fail if a mount root is missing. Debug builds use the package
  ID `io.infernode.debug`, so they install beside the Play build.
- **The macOS and Windows headless builds get a memory screen**, as Linux
  has (#744).

### Charon

- **A new engine** (#754, #811, #815): an HTML5 parser (WHATWG tree
  construction, run against html5lib's 1,478 cases), the CSS cascade and
  selectors, box layout with flex, grid (subgrid, auto placement), tables,
  floats and sticky and fixed positioning, TrueType, WOFF and WOFF2 fonts,
  and Brotli. 10,693 of 13,049 WPT reftests pass (81.9%), and layout is
  compared against Chromium on live sites at five widths. Also: CSS
  filters, linear, radial and conic gradients, `clip-path: inset()`,
  `object-fit`, bidi (UAX #9), Thai line breaking from a dictionary,
  variable fonts, progressive loading, and a keep-alive connection pool.
  `appl/charon` is now the browser window alone, `wm/charon`.
- **Its session is files**, `charonfs` at `/mnt/charon` (`url`, `title`,
  `text`, `links`, `forms`, `ctl`, the DOM under `dom/`), posted as
  `#scharon/fs`.
- **Settings** (#811) in one file, `lib/charon/settings` in the user's
  home, which Charon and Xenith's HTML rendering both follow:
  `images on|click`, `fonts web|system` and `effects on|off`, through
  Charon's menu, its `ctl`, and a Web Pages panel in Settings with a Light
  preset for small devices. Form controls are drawn by the page, not Tk
  widgets over it.
- **Memory** (#811): GitHub at 1400×860 went from 615 to 273 MB of emu
  RSS. A style sheet linked several times is parsed once, rules no longer
  keep their sheet's tokens alive, and images are decoded at the size
  shown.
- **Images**: a JPEG decoder (baseline and progressive, CMYK) and a WebP
  decoder (lossless, lossy and alpha), both matching libwebp or the
  reference fixtures to the pixel (#811, #812); the faster of the two WebP
  decoders the tree briefly had is the one kept (#812). Image fetches send
  `Accept: image/webp,…` as browsers do, so image CDNs send WebP (#812).
- Charon follows a theme switch (#794). On the desktop, a web URL plumbed
  goes to Charon, to the running one if there is one (#806).

### Xenith

- **Xenith browses** (#805, #807, #808). B3 on an `http:`, `https:` or
  `file:` URL opens a browser window on the same engine: links, Back, Fwd,
  Reload, and the tag as the address bar (edit the name, then Get). The
  window's text is the page's text, so Look, search and Snarf work on it.
  Form fields take the keyboard. Each browser window's page is served as
  files, as Charon's is, at the path its new `web` window file names.
- **Render sets HTML with Charon's engine** (#797) and markdown in real
  faces (#774): Go Medium, Bold, Italic and Bold Italic, sized headings,
  and tables laid out booktabs-style with their alignment markers. Render
  on a `.md` file shows the typeset document in place of the text; the
  buffer stays untouched. The old HTML engine and `charonrender` are gone.
- **One image loader** (#801) for Xenith, the browser, `wm/view` and
  `scene`: PNG, JPEG, GIF, SVG, XBM, PIC, PPM, PGM, Inferno images and
  WebP, identified from the data and then the name. Xenith opened a
  `.jpg` as text before. Images keep their colours on displays deeper
  than 8 bits instead of being dithered to 256 (#813).
- **`tools/xen` and plumbing from the host** (#770, #772): open host files
  in an InferNode running only Xenith (or sam, `-s`); plan9port's `plumb`
  on the Mac opens files in it through `hostplumb(1)`, and so does `plumb`
  on a remote host reached by ssh, with that host's files mounted over
  `u9fs` so edits save back. On Linux (#778): a Wayland title bar through
  libdecor, HiDPI on X11, and fractional scales (1.25x, 1.5x) with Go
  built to match. With `INFERNODE_HIDPI` set, the desktop emu draws in the
  display's own pixels.
- **From canonical Acme** (#780): the `xdata` and `errors` window files,
  and the `dirty`, `menu` and `nomenu` ctl messages.
- **Fixes**: scrolling on a trackpad quit Xenith and Acme, because the
  quit signal shared a button bit with scrolling left (#779). Exit under a
  window manager closed the whole emulator (#764). `u` written to the
  `edit` file undid nothing, and a short event written to `event` killed a
  worker and hung the writer (#789). Text inserted inside a selection was
  drawn in the wrong colour (#787). A Mac trackpad's fingers were taken as
  touch gestures, so every scroll arrived twice (#772). The PDF, diagram
  and markdown engines load on first use, not at startup (#802).

### Veltro

- **One agent harness, served as files** (#781). The agent loop was
  written out twice, in `veltro` and `lucibridge`, and had drifted; it is
  now one program, `veltrosrv`, which serves a session as a directory at
  `/mnt/veltro`: `input`, `text` (the conversation, following a turn as it
  is generated), `log` (the trajectory), `status`, `approve` and `ctl`.
  The loop is `lucibridge`'s, the one the grinding tuned, moved in
  unchanged; its goldens pass through the new `lucibridge`, now a client
  that renders those files into Lucia. `veltro` is a client too, and
  Xenith gets `Agent`, a window on the agent for work on a project from
  the editor (`man 4 veltrosrv`, docs/VELTRO.md, docs/XEN.md). The
  interactive `repl` is gone.
- **Read-only tool calls run concurrently.** The tool calls of one model
  response run at once when all are read-only (reads, searches, `spawn`)
  and one at a time, in the model's order, when any mutates, so a write
  always precedes the read or compile that follows it. Every call has its
  own sixty-second bound. A read repeated after a write in the same batch
  no longer gets the result from before the write (#798).
- **The server restricts its own namespace before it serves**, with the
  grants it was started with, and mounts only in the client's namespace:
  the agent's tools cannot see `/mnt/veltro`, so it cannot approve or
  widen itself. Compaction is `llmsrv`'s alone.
- **A `window` tool** (#743) saves a picture of one of the activity's own
  windows into the agent's scratch area, from the new per-window tree
  `wmsrv` serves (`<id>/window`, mounted per activity at `/mnt/wsys`); no
  other activity's windows are nameable.
- `exec` refuses GUI apps and points to `launch`; it had reported them
  launched into a presentation zone nothing read (#814). `claude-gate`
  sends one response's tool calls to `llmsrv` as one batch (#799).
- `veltro` session names and logs were built with `string c` on a rune,
  which printed its number; fixed. `-y` answers the approval gate for
  scripts. `xen` starts the model service the way Lucifer's boot does,
  through `lib/lucifer/llmsrv.sh`, now one script for both.

### Remote desktop

- **A headless node's desktop on another InferNode's screen** (#730,
  docs/REMOTE-DESKTOP.md): the viewer runs `cpu tcp!node wm/wm wm/sh`, and
  the node's programs draw on the viewer. On a bare-metal card the
  listener starts only if `/n/dos/cpulisten` exists, only with a
  certificate, and after the boot has narrowed its namespace.
- **`cpu(1)` works out of the box**: it bound `#d` for the draw device
  where this tree's is `#i`, and its default algorithm was `none`, so
  keystrokes went in clear after authentication. The default is now
  `aes_256_cbc sha256`. A session ends with its command or with its caller
  and takes what it started with it (#759); a refused request is reported
  as a failure (#783).
- **A second InferNode no longer kills the first** (#728): every login
  shell on macOS and Linux killed whatever held port 5356, which could
  only be the user's running InferNode. A display that hangs up no longer
  panics the node drawing on it (#727). API keys in the host environment
  reached factotum at login again; every hosted login also printed
  `sh: null list in concatenation` (#742).

### Window system and graphics

- **The screen is the window** (#771): a resized or full-screen window
  used to be the fixed screen scaled into it with black margins. The SDL
  backend now shows the window's size of a display-sized buffer 1:1 and
  reports each resize on `/dev/wmsize`, which Xenith and Lucifer lay
  themselves out to. Touch platforms are unchanged.
- **One window frame for every app; `wm/wm` follows rio** (#763): a 4px
  frame in the theme's `windowborder` colour; buttons 1 and 2 on the
  border reshape, button 3 moves; button 3 on the background opens rio's
  menu (New, Resize, Move, Delete, Hide); click to focus. Hidden windows
  are listed by their labels (#766). Button-3 menus in several apps closed
  at once because they passed a button mask for a button number.
- **One anti-aliased rasteriser, in the draw device** (#745), with exact
  integer coverage, so hosted, headless and bare-metal draw identical
  pixels. `line`, `poly`, `bezier` and ellipse outlines are smooth; paths
  are filled and stroked through new protocol messages (`Path`,
  `Image.fillpath`, `Image.strokepath`); existing `.dis` files run
  unchanged. Four private rasterisers are gone, and Tk's `-width`,
  `-smooth`, `-capstyle` and canvas arcs are right. Both kernels share
  one draw device; the emulator gains `/dev/screen`.
- Anti-aliased glyphs rendered black under GCC, which made dark themes
  unreadable on Linux builds (#750).
- **Lucifer**: ending a task tears down its apps, window manager and
  mounts. Ending one only hid it, and its apps kept running out of
  sight; every closed app also left a process behind (#767).
- **Themes** (#770, #773, #765): live switching moved below Lucifer, so
  every program follows a switch from any writer; new `glenda` (Plan 9's
  own colours) and `xenith` themes; Halo is a conventional light theme;
  the login screen and About show each theme's own picture.

### Applications

- **`wm/sam` edits** (#751, #777): sam's command language, from Plan 9's
  sources (addresses, `x y g v X Y`, `{}` blocks, undo), and the terminal
  takes input. One window with overlapping layers, swept out with button
  3, as in Plan 9.
- **Scene** (#744): 2-D situation graphics as files. `scenefs` serves a
  live scene that producers write to and agents block on; recording is
  `cat /mnt/scene/changes`, playback is `scenereplay`; `wm/scene` is the
  viewer, and it replaces `geo-map`.
- **Video** (#746, #749): about 37% of a core for a 720p feed in Matrix
  down to about 16%: `vid9p` reads each frame straight into its array,
  YCbCr conversion is a C builtin (`$I420`) where available, and frame
  ticks keep to a deadline. A followed live edge moves with each frame.
- Matrix windows can be moved and resized under `wm/wm` (#752). The
  fractals zoom box is drawn while dragging (#793). Tetris keeps its high
  scores in the player's home (#741). Wheel scrolling in Tk canvases and
  listboxes, and a touchpad's stream of ticks scrolls (#811).

### Dis VM and JITs

- **Two amd64 JIT bugs, on every host** (#791): `maccolr` set `nprop`
  with a 64-bit store, zeroing the next global (on macOS the collector's
  sweep pointer, so every program beyond `echo` crashed), and `compile()`
  did not clear `patch[]`, so stale memory intermittently gave
  "compile failed". Both may have contributed to the earlier
  nondeterministic amd64 failures; that is not established.
- **The amd64 and arm64 JITs checked no array bounds** (#756): the flag
  that gates the checks was never set, so out-of-range indices read and
  wrote outside the array. The amd64 string index check was also wrong.
- **Faults in compiled code reach the handler around them** (#758):
  `R.PC` was stale on the fault paths, so a `{...} exception` block that
  caught under the interpreter did not under the JIT. arm64 zero divide
  raises `zero divide` (it returned 0). The riscv64 kernel panicked on any
  JIT fault; on the arm64 kernel a nil dereference in JIT code is now the
  program's exception, not a panic (#753).
- **`ref T` with no initializer zero-fills its scalars** (#755), in the
  compiler and in `heap()`, under both engines; they held whatever the
  recycled block held.
- **A startup SEGV, about one launch in 150** (#762): `pexit` freed its
  Proc while `up` still named it, so the lock count was written into
  freed memory.
- `memfs` frees the fid of a failed remove, which left the next walk with
  "fid in use" (#800).

### Bare metal

- **Authenticated connections on the native kernel** (#726): none had
  ever worked. The handshake's ML-KEM buffers, 9,440 bytes, sat on a
  16 KB kernel stack and overran it; they are on the heap now.
- **Hot plugging** (#792): a cable pulled and put back, a cable plugged in
  after boot, and a Wi-Fi network left and returned to now each bring the
  interface back, tested on the board. Routes follow an address that
  goes, and the DHCP watchdog no longer holds UDP 68 for the whole lease.
- **Page zero is unmapped after boot** on the Pi 3, Pi 4 and `virt`
  (#760), so a nil pointer faults instead of reading the firmware stub.
- The ICMPv6 unreachable reply leaked the interface's read lock, which
  hung DHCP on Wi-Fi and could take the wired interface down (#722).
  `sed` crashed on an unclosed pattern and hung on `D` (#775).

### Security

- **Renaming a host file made it world-writable** (#790). On 64-bit
  Linux and macOS, `mv` inside InferNode (and Xenith, and agents) left a
  host file mode 777 with a 2106 modification time, and `chmod` set that
  time: a wstat's "don't change" fields were not recognised. Windows was
  not affected.
- **An agent's write could skip approval** (#798). Approval judged a
  native tool call's JSON arguments as if they were the positional form,
  so a `write` or `exec` that needed the operator's approval went to the
  tool unasked. The golden test had pinned the bypass; it now records the
  denial.
- **ML-DSA signing timing** (#795): Decompose divided by `2*gamma2` on
  values derived from the secret key, the leak reported as CVE-2026-22705
  in another implementation. It now uses the reference fixed-point
  reciprocal; signatures are unchanged.
- **ML-KEM input checks** (#796): the FIPS 203 modulus check on the
  encapsulation key and hash check on the decapsulation key; a key that
  fails is refused.
- **Authenticated listeners hardened** (#731, #769): per-source pre-auth
  limits (`-P`, default 4) so one host cannot hold every slot; secure
  listeners refuse `none` and incomplete cipher/digest configurations;
  `rstyxd` sessions get a reduced namespace, and `cpu` and `rcmd` export a
  synthetic `/dev` unless given `-e`. The bare-metal network console can
  be kept to one interface (#739), and wired-only is the documented
  posture.
- **X.509 times after 2038** wrapped, and GeneralizedTime was ignored, so
  certificates under the SSL.com roots failed to validate (#814).
- `secstored` refuses `secstore2` verifiers, as the client already did
  (#803); no release wrote one.

### Other fixes

- `sh` reports a script without the execute bit as not executable, not as
  a missing `.dis` (#788).
- `llmclient`: a backend answering a streaming request with one JSON body
  got an empty reply (#814). `spawn`'s `at=` and `every=` past about 24.8
  days overflowed and are refused (#814).
- Plumbing reads the user's rules first, then the system's defaults; a
  user file that does not parse never leaves the system without plumbing
  (#806). The plumber refuses a message nothing can receive (#770).

### Tests

- **The suite gates CI on every platform, and passes on all of them**
  (#814). Each test runs in its own namespace and process group with a
  time limit; tests no longer write into the source tree; about 70
  modules that failed on every platform pass.
- New: `jit_bounds_test`, `jit_fault_test` under both engines,
  `refadt_zero_test`, `mldsa_decompose_test.sh` (no divide instruction in
  Decompose at any optimisation level), `wstat_nulldir_test`, the
  agent-loop characterization goldens, Xenith's 9P interface inside a
  headless Xenith, frame tests on a simulated screen, `sam_test`,
  `aa_test.sh`, and `cpu_session_test.sh`.

### Documentation

- docs/REMOTE-DESKTOP.md, docs/XEN.md, docs/scene-design.md,
  docs/draw-geometry.md, docs/CHARON-ENGINE.md, and man pages for
  `veltrosrv(4)`, `hostplumb(1)`, `scenefs(4)`, `i420(2)` and more.
- The repository root is tidied and about 100 documents corrected against
  the tree; superseded reports moved to `docs/history/` (#810).

### Known limitations

- **The Intel and Xenith release legs run for the first time with this
  tag**: release jobs run only on a tag, so the Intel DMGs' signing and
  notarization were not exercised before. The DMG's real minimum macOS
  version is unchecked. Intel support lasts as long as GitHub has an
  Intel macOS image (#791).
- **Charon runs no JavaScript.** The old engine's was removed with it
  (#797); a script host is proposed in docs/JS-ENGINE.md. In Xenith, a
  form field has no caret (typing goes at the end), and in click-to-load
  mode a browser window cannot load an image on click.
- **Bare metal**: the listener hardening (#769) and the page-zero change
  (#760) were verified under QEMU; their board runs are not recorded in
  their PRs. `claude-gate`'s batching (#799) merged without a live run.
- `xen.ps1` on Windows is untested (#770); the resizable screen was not
  run on Linux or Windows (#771).

## [0.5.0] - 2026-09-28

InferNode runs on bare metal. This release adds a native kernel for the
Raspberry Pi 3B+, brought up on the hardware and soaked for 48 hours,
a port to 64-bit RISC-V, hosted and bare metal, and the fixes that work
found in the shared code: in the Dis VM, all three JITs and the hosted
emulator. It also makes the TLS client authenticate servers, which it
did not do before; see Security.

### Bare metal

- **A native kernel** (`os/`): Inferno's kernel structure, `os/port` and
  `os/ip` shared, `os/arm64` for the architecture, `os/bcm` and
  `os/bcm2837` for the Raspberry Pi 3B+. It boots to the Lucifer desktop
  from the SD card: USB keyboard and mouse, HDMI, the card as a
  filesystem (`dossrv`), the audio jack as `/dev/audio` (#636) with a
  low-latency mode (#653), GPIO pins as files with edge events and
  interrupt timestamps (#651), Wi-Fi (WPA2 and DHCP), Bluetooth (`bt9p`:
  HCI, L2CAP, SDP, RFCOMM, HID), and the on-board Ethernet.
- **Ethernet at 160 Mbit/s in and 148 out** on the 3B+'s LAN7515 behind
  its USB 2 controller, from 7-32 before (#633): a bulk IN kept armed
  across NAKs, a cross-core race on the controller's interrupt mask, a
  cache invalidate after receive DMA, 802.3x pause frames, and
  receiver-side selective acknowledgement (RFC 2018) in the TCP stack.
  One data path, in the kernel; the earlier 9P path is gone.
- **The cores at their rated clock** (#691). The firmware leaves the
  ARM cores at its 600 MHz idle clock for the OS to raise, and nothing
  asked; every soak, battery and benchmark before this ran at 600 MHz.
  They now run at 1400.
- **Two more machines under QEMU**: the `virt` machine (#656, #657) and
  the Raspberry Pi 4 (#662-#666). The Pi 4 port has never run on a
  board and says so; both are built and booted in CI.
- **Drivers for the Pi 4, tested where QEMU can test them** (#705): PCI
  and the Pi 4's PCIe bridge, xHCI with hot-plug, MSI, GICv3, USB disks
  (`diskusb`), isochronous USB output, and GENET Ethernet, all from
  9front. On `virt` they run; the Pi 4's own hardware has never run
  them. A QEMU DWC2 bug that looked like ours (#664) is patched in the
  QEMU that CI builds.
- **64-bit RISC-V** (#718): `emu` on riscv64 Linux with a new Dis JIT
  (`libinterp/comp-riscv64.c`), and a native kernel (`os/riscv64`) for
  QEMU's RISC-V `virt` machine (`os/riscvvirt`, to the graphical logon
  on a ramfb screen) and the PolarFire SoC of the BeagleV-Fire and
  Icicle Kit (`os/mpfs`: SD card, Ethernet, entropy, and a `boot.scr`
  for U-Boot). The virtio drivers and framebuffer console are now shared
  across the kernels. Everything RISC-V has run under QEMU only;
  `os/riscv64/README.md` has the first-boot checklist for the board.
- **A lock loop found by the soak, and fixed** (#681, #682): `tsleep()`
  took the timer-sleep lock with interrupts on while the USB driver spun
  for it with them off; a holder preempted at the wrong instant pinned
  the spinner's core for ever. Reproduced in 40-125 s under a sleep
  storm, then 48 hours clean. Also from the board: a process preempted
  between two uses of a register resumed on another core (#622), the
  JIT's module-pointer sentinel taken for code (#635), type code never
  freed on module unload (#641), the entropy source padding a short
  read with zeros (#658), a software cursor that left a second arrow
  behind (#654), and "clone failed" now says why (#650).
- **More from the board, after the soak**: every Limbo `real` formatted
  as garbage, and loading a map that wrote positions with `%.6f` wedged
  the VM, because `snprint`/`sprint` were built without FP and a
  variadic double travels in a vector register (#715); the 100-slot
  process table filled in an ordinary GUI session and hung everything
  on "no procs", now scaled from RAM and capped at 1000 (#716); a
  program's own mount point under the read-only `/mnt` did not exist,
  now generated by `mntgen` (#714); a full Ethernet transmit queue
  wedged IP instead of dropping (#692); a `chdir` in a sibling process
  could free `dot` under `pctl(NEWNS)` (#640); and `dossrv` glued a
  failed create's orphan long-name slots onto the next file's name
  (#673).

### Dis VM and JITs

- **A Limbo `int` is 32 bits on a 64-bit word**, in the interpreter and
  both JITs. `16r7FFFFFFF + 1` was positive, a `-1` assembled from bytes
  did not compare equal to `-1`, and shifts did not sign-extend; every
  int result is now stored sign-extended, and a string converted to an
  int saturates at the int's own range (#683) instead of carrying a
  64-bit `long` into the slot.
- **Hosted arm64 no longer leaks every type's compiled code** (#646,
  #649): about 52 KB per command run, 52 MB per thousand, now zero. The
  amd64 JIT stored `movw` results sign-extended and truncated 64-bit
  words; fixed and verified on x86-64. Hosted amd64 now also reuses a
  freed type's compiled code instead of growing its slab by about
  1.5 KB per command (#706).
- **A compiled module's code is no longer unmapped under its own
  return** (#718), on every JIT. When a module's last reference went
  while a call into it was running, as a server does with modules it
  unloads, the return punted to `OP(ret)`, which unloaded and unmapped
  the module and then returned into unmapped memory.
- **arm64 JIT returns within a module inline** (#689), as amd64 does,
  instead of punting to the interpreter's `OP(ret)`: recursive code is
  2-6x faster on the 3B+ (jitbench v2 7,354 to 2,607 ms).
- **The arm64 JIT hands off to the interpreter for a callee that is
  not compiled** (#687). A compiled module calling an interpreted one
  -- the JIT switched off at run time, or a module built with `limbo
  -C` -- branched into the callee's bytecode as if it were code: a
  kernel panic on the board, a fault in the hosted emulator. Found by
  the JIT benchmark's interpreter runs on the 3B+; amd64 was already
  right. A regression test runs both directions, hosted and on the
  Pi 3 kernel under QEMU.
- `memfs`: a read past the end of a file returns nothing instead of
  killing the server (found by the soak, #641).
- A Prog whose module is not linked yet has `R.M` nil, not only `H`;
  the #635 diagnostics read through it, which faulted the first Dis
  program on the RISC-V kernel (#718).

### Security

- **The TLS client authenticates servers, and fails closed** (#693).
  Any one of these let a network attacker impersonate any HTTPS server
  to programs using `tls` or `webclient`: X.509 chains did not have to
  reach a trust anchor (a self-signed certificate verified against
  itself, and an unknown issuer was accepted); TLS 1.3 did not require
  Certificate and CertificateVerify; TLS 1.2 skipped the
  ServerKeyExchange signature when absent or not RSA; the hostname check
  soft-failed when an extension did not parse; and PKCS#1 v1.5 was
  verified by suffix match. A connection that cannot be authenticated
  is now refused.

### Other fixes

- `awk`: `$0` is kept verbatim (it was rebuilt with OFS, losing tabs),
  `NF = n` no longer clobbers `$1`, regex literals understand `\t`,
  `\n` and `\r`, and `break`/`continue` work in loops (#694).
- `lucitheme`: a colour whose red channel is `>= 0x80` is no longer
  taken for a parse failure, so light themes such as Halo apply to the
  desktop's own chrome (#717).

### Tests

- `tests/host/baremetal_test.sh` across the three arm64 machines under
  QEMU, and `tests/host/baremetal_riscv64_test.sh` for RISC-V, run by CI
  on every change; hosted riscv64 is built and tested under
  `qemu-riscv64`.
- `tests/acceptance/`: batteries run from a Linux tester against a
  board -- Ethernet after RFC 2544, Bluetooth after the SIG PTS cases,
  GPIO on a loopback jig, and the card's contents against the build --
  with the soak and bench tools beside them.
- `tests/intsem_test.b` pins the 32-bit int semantics under both
  engines; `tests/host/arm64_jit_typecode_leak_test.sh` pins the leak.
- `tests/jit_unload_test.b` reproduces the unmapped-return crash
  deterministically; `tests/jit_fault_test.b` covers faults raised from
  compiled code; `tests/host/dossrv_lfn_test.sh` covers long names.

### Documentation

- `docs/BAREMETAL-PORTING-LESSONS.md`, written for any port; the
  bare-metal manual and board contract; `os/bcm2837/README.md`, the
  port's working notes; man pages for the native devices, `osinit(8)`
  and `mkcard(10.1)`. 9front is credited for the drivers taken from it.
- The JIT benchmarks on bare metal, at 1400 MHz and against the hosted
  emulator on the same board (#690, #696, #712); what the firmware
  leaves for the OS in the porting lessons (#697); `os/riscv64/README.md`
  and `os/bcm2711/README.md` for the boards not yet run.

### Known limitations

- At gigabit, a 60 KB IP burst overruns the LAN7515's 12 KB FIFO unless
  the switch honours pause; it passes at 100 Mb/s (#633).
- Empty hub ports report phantom attaches under load (#644): noisy on
  the console, harmless.
- The Pi 4 and RISC-V ports are QEMU-only.

### The soak

The 48-hour soak ran on the 2026-09-23 Pi 3 kernel (09-21 13:13 to
09-23 13:59: 0 panics, 0 reboots, 290/290 inbound pushes at a mean
144.7 Mbit/s, batteries passed twice, no memory growth unaccounted for).
The kernel in this release is not byte-identical to it: #691, #705,
#707, #714, #715, #716 and #718 all change it. Each ran on the board
or under QEMU as its PR records; the full 48 hours was not re-run on
this build.

### Release artifacts

The hosted archives, as before; there is no riscv64 archive yet. The
release job does not build a bare-metal kernel or card image; build them from the tag with
`tests/host/baremetal_test.sh` (see the bare-metal manual).

## [0.4.1] - 2026-09-17

Security patch release. Three containment fixes from the external
escape-room campaign (`infernode-os/infernode-escape-room`), found after 0.4.0
was cut, and a wallet change that operators need to know about.

### Security

- **Tool metadata sealed before `/tmp`** — `tools9p` restricted
  `/tmp/veltro/.ns` after the worker's `/tmp` had already been replaced, which
  recreated `/tmp/.veltro-ns` inside the model-visible view. A single `list`
  showed the shadow tree, and concurrent calls exposed live worker directory
  names. The 0.4.0 entry for #600 said the shadow tree was no longer visible;
  through `tools9p` it still was. Shadow-backed restriction now completes
  before the final `/tmp` replacement, and model-facing calls wait for the
  trusted startup manifest probe (#619, INFR-470).
- **Tool workers get a fresh environment group** — Inferno lets a process name
  its own `#e` device even under `NODEVS`, so a worker that inherited the
  launcher's environment could read it by spelling `/env` as `#e`,
  bypassing the narrowed view. Every tool worker now starts with `NEWENV` and
  carries only `VELTRO_SESSION` (#618, INFR-480).
- **9P directory stat entries bounded** — `statcheck` advanced by an untrusted
  string length without checking it against the bytes returned, so a malformed
  directory entry could read past its buffer and fault the emulator. Each
  entry is now validated against the remaining span before any field is
  decoded, with an ASan/UBSan guard-page regression (#617, INFR-479).

### Wallet

- **Agent payments are proposal-only** — trusted approval is mandatory for
  every `pay` and x402 authorization. **`requireapproval off` is now
  rejected**: it turned the same agent-visible files into immediate spending
  without changing the agent's namespace or its `nsaudit` report.
  `requireapproval on` is accepted as a no-op. `wallet` and `payfetch` are
  classified as `proposes_payment`, and the caller-asserted `walletbudget`
  audit metadata is removed; any future direct-spend authority fails closed
  without capability-bound enforcement evidence (#627, INFR-488).
- `nsaudit` models `/mnt/msg/draft` as an immutable proposal rather than a
  durable mutation, and the messaging profile grants a real `write` tool
  (#625).

### Build & CI

- Runtime namespace residue under the repo root and host-tool Python bytecode
  are ignored (#611).
- OSSF Scorecard reads branch protection with the default token instead of an
  expired PAT (#607).
- GitHub Sponsors enabled (#628). Dependency bumps (#590, #612, #613).

## [0.4.0] - 2026-09-12

### Runtime tree & build

- **`dis/` is a build product and is no longer tracked** — compiled Dis
  bytecode is untracked, exactly like `emu/*/o.emu`. A fresh clone builds its
  runtime in about 20 seconds, and `hooks/install.sh` installs a `post-merge`
  rebuild. What the build must *produce* is tracked instead, as
  `tools/dis-manifest.txt`, gated by `tools/verify-dis-build.sh` in CI and in
  every release job. Tracking the bytecode had let the tree drift from the
  source that produced it in every way it could: `appl/cmd/git` had not
  compiled since 2026-07-02, `dis/acme.dis` shipped font paths the source
  abandoned five months earlier, 45 modules shipped that no mkfile ever
  compiled, and programs shipped whose sources had been deleted. Releases
  still ship a runnable tree — the packaging job builds it before staging
  (#559).
- **Go-on-Dis removed** — the experimental Go-to-Dis work is gone from the
  tree (#566).
- `mk emuinstall` repaired on a clean clone (#507). Android builds target
  API 36 (Android 16) for Play compliance (#581).

### Agent provenance & audit (INFR-355)

- **Trajectory sealing** — the Veltro agent stack seals its full trajectory
  (prompts, LLM output, tool calls, capability grants, namespace-restriction
  manifests) into the tamper-evident audit chain; bulky payloads are
  content-addressed into a `ventisrv(8)` store with the SHA-256 pin sealed
  under the chain (`auditprov(2)`) (#508).

### Persistence

- **Whole-`/usr` durability** — all of `/usr` is bound from the durable
  overlay; system updates never touch user state. `newuser(8)` creates
  accounts from the skeleton; `snapd(8)` takes daily deduplicated venti
  snapshots of `/usr` (one text line per snapshot: timestamp + `vac:` score,
  restorable with `vacfs(4)`). Settings gains Auditing and Snapshots panels
  (#511).

### Wallet

- **Out of experimental** — the Ethereum wallet is production-supported:
  budgets hard-capped on every path, trusted approval on payments, agents
  see proposal files only (#512, with the raw signing surface removed in
  #488 and proposal validation in #487).

### LLM backends

- **codex-gate** — OpenAI models served through the ChatGPT Codex CLI on the
  host's own subscription login, as a sibling of claude-gate: an
  OpenAI-compatible localhost gateway on `:11436`, `backend=codex` in ndb, a
  "Codex CLI" choice in the Settings LLM panel, and `llmctl set|health codex`.
  The tool bridge is prompt-level (`codex exec --output-schema`) rather than
  MCP, so the gate is stateless — see `docs/CODEX-GATE.md`.
- **First-run wizard offers the CLI gateways** — "Claude CLI" and "Codex CLI"
  join "Remote API" / "Local model" / "Remote 9P" in the first-run LLM setup
  dialogue, so a user who already pays for one of those subscriptions isn't
  steered to paste an API key. Desktop dialogue buttons now wrap onto further
  rows instead of silently dropping the ones that don't fit on one line.
- **codex-gate hardening** — the OAuth gateway uses backend defaults instead
  of forwarding llmsrv's Anthropic default model to an OpenAI-compatible
  backend, and requires a verified ChatGPT login before reporting readiness
  (#529). The gateway is pinned and the CLI's native shell disabled, so Codex
  requests Veltro tools rather than inspecting the gateway filesystem (#539).
  Quota control is returned to callers (#597), and transient model-capacity
  failures are classified as structured retryable errors instead of assistant
  content — the classifier deliberately narrow, so model prose cannot
  authenticate a retry (#603).

### GUI & video

- **Live video panes** — vid9p live-feed ring, Matrix video panes, colour
  fixes; trfs fd-handling fixes (#510).

### Security

Namespace hardening continued through a sustained internal red-team campaign.
This cycle the mounts and the pathname stack themselves were the focus, rather
than the control grammars above them.

- **Read-only mounts genuinely attenuate** — a new `MREADONLY` mount flag
  attenuates Veltro's code, library, metadata, and source views. The
  restriction survives rebinds and 9P exports, writable protocol filters stay
  distinct, and intentional nested writable mounts are retained. This closes a
  campaign path that overwrote `sh.dis`, and a remote-export laundering
  regression (#586, INFR-453).
- **Mount boundaries survive parent walks** — completing the Fourth Edition
  pathname-stack port in the emulator: final-element mount crossings performed
  by `open` are recorded, the child slot is discarded before undoing a parent
  mount, and reference ownership is preserved across `Cname` copy-on-write.
  The private `.veltro-ns` shadow tree is no longer visible (#600, INFR-470).
- **A namespace traversal escape closed**, with delegation evidence hardened
  in the same pass (#537).
- **Runtime profiles are materialized and audited** rather than assembled ad
  hoc, and campaign-only runtime hooks and duplicate profiles are gone from
  the product path (#591, #592, #596, #598 — INFR-456, INFR-466).
- **No hidden audit fallback during namespace construction** — by the time
  `restrictns` emits its audit record, `/mnt` has already been narrowed, so
  reaching for a hidden or stale 9P audit mount could block construction
  outright. The fallback is refused there rather than attempted (#593,
  INFR-459).
- **Copy-on-write overlays keyed by path** — a delegated agent holding a
  writable grant could create a file that `list` and `read` saw but `exec`
  reported absent at the same absolute path, because the overlay directory was
  keyed by a path's position in the invocation list rather than by the path.
  The capability is now composable across tools (#571, INFR-435).
- **Campaign metadata fails closed** — `NODEVS` and wallet-budget
  declarations are validated semantically, and their validity is reported in
  `nsaudit` machine output (#580 — INFR-440, INFR-441, INFR-442).
- **A stalled tool call can no longer silence the audit trail** — a hung 9P
  tool request blocked lucibridge's activity loop indefinitely, so `toolres`
  and `agentdone` records were never written. The existing 60-second Veltro
  tool bound now applies there too (#599).
- **Truthful grantable tool catalogue** — delegation planning context is
  derived from the live `tools9p` budget instead of a hand-maintained persona
  list, preserving namespace attenuation (#544, INFR-393).
- Further fixes: delegated message draft writes preserved (#546), concurrent
  task provisioning made atomic (#547), delayed tasks kept observable (#542,
  INFR-362).
- Earlier in the cycle, ~40 further namespace-hardening fixes: control-grammar
  tightening (wallet #499, wiki #500, msg #496), path-delimiter rejection
  across write/editor/wiki (#493–#495), luciuisrv control metadata (#502),
  matrix composition grants (#501), provisioning validation (#503),
  failed-tool-mutation reporting (#505).

### Emulator, JIT & shell reliability

- **JIT `typecom` slab exhaustion** — scratch overflow and incorrect rollover
  of an exhausted slab, both under sustained load (#561, #570, INFR-421).
- **Linux memory faults report PC and symbol** rather than an address alone
  (#558), and `devfs` directory reads can no longer fault on an
  uninitialised `Fsinfo` (#557).
- **The pthread process leader stays alive**, so a Linux emulator no longer
  strands children when the leader exits (#582), plus further Linux
  concurrency fixes (#602, INFR-601).
- `sh` raises instead of panicking when the wait file is unavailable (#572,
  INFR-436). `llmsrv` cancels flushed async replies safely (#541).

### Testing & compliance

- **The escape-room harness moved out of the product tree**, with a CI
  ring-fence that fails the release stage if harness material reappears in it
  (#585).
- Source-aware `nsaudit` campaign (#555) and dynamic red-team qualification
  (#562). Grind fixes: evidence preserved on scorer errors (#569),
  qualification effects required (#567), scenario canary post-state preserved
  (#545), fail-closed on live child tasks (#543), dynamic child activities
  reconciled (#548), campaigns resume after quota pauses (#576, INFR-437).
- Compliance evidence scorecard re-rolled and stale AU residuals corrected
  (#532). Rooted capability delegation proposed for review (#535).

## [0.3.6] - 2026-07-20

- **claude-gate** — Anthropic models served through the Claude Code CLI as an
  LLM backend, with Settings LLM-panel fixes (#440); factotum API-key
  provisioning generalized beyond one vendor (#321 lineage) and tools read
  secrets from factotum — no plaintext key files (#322).
- **Video over 9P end to end** — Matrix player, Tk design-system engine work
  (#453); click-target alignment and Tk-button picker (#454).
- **Agent-facing module discovery** — man pages, `whatis` index, and a Veltro
  tool for Matrix module discovery (#408).
- **Branding** — themed login screen (#448) and About box / desktop title
  from data files (#450).
- **Shell fix** — initialise before `waitfd()` in `Context.new`; rebuild
  stale `sh.m` consumers (#455).
- Continued namespace hardening (#410–#443): fixed-service namespaces
  reserved (#418, #419), app-IPC grant scoping (#417–#424), manifest hiding
  (#414), MCP tool-name/schema validation (#397, #471 lineage), exec
  write-containment (#374).

## [0.3.5] - 2026-07-13

The bulk of a sustained agent-security campaign (~60 PRs), plus the audit
hardening pass.

- **Audit-log hardening** — strict verification (`-k` makes signatures
  mandatory), off-host anchoring (`-a`), self-driving signed checkpoint
  cadence, fail-closed emitters (#389); checkpoint signing moved into
  factotum (ML-DSA-87) so `auditfs` never holds the key (INFR-356).
- **nsaudit as a CI gate** — namespace-configuration audit runs on every PR
  against committed fixtures (#391), with the internal configuration audit
  tool underneath (#310).
- **mcpdeny** — drop named MCP tools from a child's grant (INFR-258, #369).
- **Failed-attempt lockout** — AC-7/FIA_AFL.1 in `secstored`; compliance
  docs reorganized into an evidence register (#368, #373).
- **Tk reintegration** — libtk built for macOS release jobs (#409).
- Dozens of grant-model fixes: raw service grants denied (factotum #462,
  auditfs #465, gpu #467, video #461, calendar #463, key registry #469,
  llmctl #464), delegated control paths blocked (#392–#394), egress
  flagging for MCP mounts and LLM paths (#395, #396), namespace grant
  delimiter/descendant rejection (#386, #406, #426), mail-send grants
  flagged (#383).

## [0.3.4] - 2026-07-02

- **Send is a capability** — `/mnt/msg` send split from read; authorise-to-send
  with one-shot approval for replies (INFR-367, #337, #343).
- **Per-invocation attenuation** — each tool call runs in a namespace
  containing only the invoked tool (#338).
- **Workspace isolation** — activity workspaces and child capabilities
  isolated (#342); delegated task metadata isolated (#340).
- **Charon SSRF** — private-network fetches blocked (#344).

## [0.3.3] - 2026-06-30

- **Headless macOS arm64 release artifact** (#335).
- Confused-deputy fixes: editor paths (#333), browser local files (#334);
  agent write-capability enforcement (#331).

## [0.3.2] - 2026-06-30

- **`/mnt` by capability only** — mounts are granted, never inherited by
  existence (INFR-366, #329).
- **Delegation reliability** — lost-task race in parallel delegation fixed
  (INFR-362, #320); task agents auto-start reliably, low agentic
  temperature (#317).
- **Fail closed** — namespace setup errors abort the agent (#319); auth
  transport algorithm policy enforced (#318), noncanonical frames rejected
  (#315), client identity preserved after `listen` (#313).

## [0.3.1] - 2026-06-29

Security-hardening point release, with cross-platform YubiKey/FIDO2 second-factor
authentication.

### Second-factor auth (`/dev/2fa`)

- **Cross-platform FIDO2** — the `#F` (`/dev/2fa`) device, previously macOS-only,
  is now built into the Linux and Windows emulators, and into headless Linux
  builds (#305, #307).
- **YubiKey 2FA fixes** — namespace ACL enforcement, Dis-parser hardening,
  Windows Hello (winhello) integration, and clearer error surfacing (#309).
- **Enrollment persistence** — `~/.infernode` overlays are persisted so a
  YubiKey 2FA enrollment survives an emulator restart (#311).

### Cryptography & Dis VM hardening

- **SHA-384 auth-cert hashing** for ML-DSA-87 signing (CNSA 2.0) (#304).
- **Dis parser hardening** — guard the Dis bytecode parser against malformed
  modules and pointer corruption (#306), with additional module-parse
  hardening in `libinterp` (#302).

### Security

- **Pre-authentication bounds** — pre-auth handshake work is time- and
  concurrency-bounded (#312).
- **Transport** — remove weak transport algorithms and close devfs races (#301).
- **Memory safety** — resolve CodeQL memory-safety findings (#300).
- **Internal configuration audit** added (#310).

### Release engineering

- Fix FIDO2 packaging in the release pipeline: the Windows `vcpkg` port is
  `libfido2` (not `fido2`) and that install step is now genuinely best-effort;
  the macOS GUI/headless emulators link `libfido2` and `opus` reliably even when
  `pkg-config` cannot resolve Homebrew's keg-only `openssl@3`.

## [0.3.0] - 2026-06-28

### Breaking & behavior changes

- **Namespace move `/n/*` → `/mnt/*`** — `mail9p` (`/mnt/mail`), `calendar9p`
  (`/mnt/cal`), and `msg9p` (`/mnt/msg`). Scripts, shell profiles, or configs
  referencing the old `/n/` paths must be updated.
- **CNSA 2.0 strict mode** (opt-in via `/env/cnsamode`, off by default) —
  ML-KEM-768 → ML-KEM-1024 and ed25519 → ML-DSA-87 for the native STS
  handshake, TLS, and the auth-domain CA. No silent downgrade; enabling it
  requires upgrading all nodes in a fleet together.
- **2FA accounts** (opt-in) — a YubiKey-enrolled account cannot be unlocked by
  a password alone; it requires the hardware key (touch, and a FIDO PIN at
  AAL3) or the recovery passphrase. Legacy password-only accounts are unchanged.

### Highlights

- **YubiKey-gated secstore login** with UV/AAL3, backup key, and a Settings GUI
  Security panel.
- **Hybrid TLS** — `SecP384r1MLKEM1024` CNSA hybrid key exchange, with P-384
  (secp384r1) ECDH primitives and Keyring builtins.
- **Tamper-evident audit log** (`/mnt/audit`) with factotum-held ML-DSA-87
  signing and a compliance evidence program.
- **Pre-auth hardening** — time-bounded handshakes with a per-listener
  concurrent-auth cap; weak/malformed v2 DH shares are rejected
  (INFR-321/322/323).
- **Veltro agent** — research agent and launchable personas, deterministic
  intent classifier for persona routing, agent-loop read-cache, and per-session
  model override (`veltro -m <model>`).
- **SBOM** — CI-verifiable SPDX SBOM generated and shipped with releases.

## [0.2] - 2026-05-11

### Windows AMD64 release

First official Windows AMD64 distribution. Feature parity with macOS and Linux
modulo the items called out under "Known limitations" below.

- **Windows JIT compiler** — AMD64 JIT with 5.7× speedup (181/181 correctness tests pass).
- **Host filesystem mounting** — Drive letters mounted at `/n/C`, `/n/D`, etc. via the `#U` device; `~/.infernode` overlay for persistent user state.
- **Secstore + factotum** — Encrypted key persistence with PAK authentication; Lucifer login screen unlocks it interactively.
- **SDL3 GUI** — Lucia, Xenith, and the window manager render with D3D acceleration.
- **Bundled-app UX** — `InferNode.exe` is a Windows-subsystem launcher that double-clicks to a full-screen Lucifer session (uses screen-resolution sizing on launch).
- **CSPRNG** — Secure random via `BCryptGenRandom` (replaces the POSIX `/dev/urandom` path).
- **Build system** — Complete MSVC build via `build-windows-amd64.ps1` (libs + headless emu), `build-windows-sdl3.ps1` (GUI emu), and `emu/Nt/build-launcher.ps1`. Crypto libraries (secp256k1, keccak256, securezero) fully linked.
- **Cross-platform unification** — Windows launcher invokes the same `/lib/lucifer/boot.sh` as macOS and Linux; legacy `dis/lucifer-start.sh` and `Lucia.bat` removed.
- **Dev bundle** — `build-dev-bundle.ps1` mirrors the macOS `build-dev-bundle.sh` for local packaging tests without going through CI.
- **CI/CD** — Windows AMD64 build and test job runs alongside macOS/Linux on every PR; release job produces a signed bundle on tag push.

### Known limitations on Windows

- **JIT GUI race** (latent) — Some long-running JIT GUI sessions can crash with `STATUS_BAD_FUNCTION_TABLE` because the JIT does not yet register Windows SEH unwind data for its executable pages. Mitigation in place; proper fix tracked in INFR-46.
- **MSIX packaging** — Deferred to a follow-up release (INFR-48). For 0.2 the artefact is a portable zip.
- **Stdio-redirected boot** — `o.emu.exe` started with `Start-Process -RedirectStandardOutput` crashes in the secstore PAK dial step. Interactive double-click is unaffected. Tracked in INFR-50; matters mainly for headless smoke tests.

### Platforms

| Platform | Architecture | GUI | JIT |
|----------|-------------|-----|-----|
| macOS | ARM64 (Apple Silicon) | SDL3 | 9.6x |
| Linux | AMD64 | Headless / SDL3 | 14.2x |
| Linux | ARM64 | Headless / SDL3 | 8.3x |
| Windows | AMD64 | SDL3 | 5.7x |

## [0.1] - 2026-04-09

First public release of InferNode, a 64-bit fork of Inferno OS for AI agents.

### Highlights

- **Veltro AI Agent** — built-in conversational agent with tool use, delegation,
  and namespace-isolated sub-agents
- **Capability-based namespace isolation** — each agent sees only explicitly
  granted resources; formally verified with TLA+, SPIN, and CBMC
- **Post-quantum cryptography** — preliminary ML-KEM (FIPS 203) and ML-DSA
  (FIPS 204) implementations
- **ARM64 JIT compiler** — native JIT for Apple Silicon and Linux ARM64
  (e.g. NVIDIA Jetson)
- **Xenith text environment** — Acme-inspired editor with markdown, PDF,
  image, and Mermaid rendering
- **Lucifer GUI** — presentation zone with app hosting, tab management, and
  context/namespace browser
- **Secstore persistence** — encrypted key storage with PAK authentication
- **Ollama/OpenAI-compatible backend** — local LLM support alongside
  Anthropic API
- **9P everywhere** — LLM, speech, tools, wallet, and UI all exposed as
  9P filesystems

### Platforms

| Platform | Architecture | GUI |
|----------|-------------|-----|
| macOS | ARM64 (Apple Silicon) | SDL3 |
| Linux | AMD64 | Headless (SDL3 optional via build script) |
| Linux | ARM64 | Headless (SDL3 optional via build script) |

### Known Issues

- Secstore key loading can intermittently fail on cold boot due to trfs
  cache timing; a warmup workaround is in place
- Models that do not support tool use (e.g. llama2) return empty responses;
  use a tool-capable model (llama3.2, qwen2.5, mistral, etc.)
- The presentation rendering architecture is tightly coupled to the lucipres
  window; a refactor to a separate wmclient app is planned (see
  docs/TODO-LUCIPRES-ARCHITECTURE.md)
