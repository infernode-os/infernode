# Charon confined

Charon reads whatever a web server sends: markup, style sheets, images,
fonts, scripts. This is the review of what a page that takes control of
Charon could then reach, and the design that came of it:
`/lib/charon/confine`, a launcher that gives Charon a name space made
of what it is lent, and one step of Charon's own. There is no list of
things Charon is forbidden. What it was not lent is not there.

    /lib/charon/confine                      # wm/charon in a window
    /lib/charon/confine wm/charon -h url     # headless, files in #scharon

`tests/host/charon_confine_test.sh` checks every claim below that is
marked *(tested)*.

## What is defended, and what is not

Three things can go wrong in a browser, and a name space answers one of
them.

1. **Charon is made to do something it can already do.** A parser bug,
   a confused URL, a `file:` link followed from a web page, a script
   that reaches a function it should not have: Charon's own Limbo is
   made to open, write or send something. Limbo has no pointers to
   forge, so the damage is whatever Charon's name space names. This is
   what confinement bounds, and it bounds it whatever the bug.
2. **Hostile Dis code is loaded.** Charon loads no code from the
   network, and a confined one cannot write where code is loaded from
   (`/dis` is lent read-only; nothing it can write is on a load path
   that anything else uses, except as below).
3. **The emulator's C is corrupted**: the Dis VM, the draw and image
   code, the JIT, Tk. A fault there is in the one process that holds
   every name space of that emulator, and no name space contains it.
   The answer is the host's: an emulator for the browser alone, under
   the host's own sandbox, or a machine for it (bare metal, a board, a
   VM). The same launcher runs there; the tree it lends is then all
   that machine has. Fuzzing the C that a page reaches (images, fonts,
   draw) is the other half, and is its own campaign.

## Findings

What the review found in the tree as it was, and in the first sketches
of the fix. Each is closed by the design below unless it says
otherwise.

| | Finding | Closed by |
|---|---|---|
| F1 | Charon's own process was not confined at all. `FORKNS`, nothing more: the parser, layout, image decoders and session files ran with the user's whole name space (`/net`, `/n/local`, factotum's mount, the keyring, every device). Only a page's script realm confined itself (`jsdom.b`). | the launcher |
| F2 | Charon could attach any device by its `#`-name, so narrowing its name space alone would have bound nothing: `#U*` is the host's root. | `nodevices()` in `charon.b` |
| F3 | Narrowing the user's name space (fork it, bind a staged tree over `/`) leaves every old mount in the table, unreachable by name and one kernel bug from reachable. | a new mount table (`NEWNS`) whose root is one mount |
| F4 | A tree lent by a plain `bind` is as writable as the files' modes allow. A probe removed a file from the upload directory, and could have written `/dis`: code that the user's next command runs, outside any confinement. | what is lent to be read (`-r`, every lend unless it says otherwise) comes from a read-only export, which refuses every change |
| F5 | A host symbolic link in a lent directory was followed, by the kernel, to wherever it pointed. A page that can make Charon save a file cannot make a link, but anything else on the host can, and Uploads is where the user puts things. The guard (`devfs-posix.c`) asks whether the name space doing the file operation has given up devices, and through an export that is the exporter's. | `pctl nodevs` in the block that exports, whose name space the read-only export shares |
| F6 | The environment is shared with the caller's unless it is replaced. A confined program could read the user's variables and define `fn-` shell functions that the user's shell would later run. | `pctl newenv` |
| F7 | Charon plumbs what it downloads. A plumb port in the confined name space would hand a hostile file's name to programs outside, which open it in the user's name space. | no plumb port is lent |
| F8 | `/dev/cons` is not needed by a browser, and reading it takes the user's typing. `/dev/time` and `/dev/user` are needed, and writing the first sets the clock. | `cons` not lent; `time`, `user`, `random` lent `-r` |
| F9 | With no `/dev/draw` in its name space, headless Charon bound the unscoped draw device itself, and with it the screen and every program's images. | a draw scope of its own is lent (`#i<scope>`, draw(3)) |
| F10 | A webfs shared with other programs shares its cookie jar: the browser could read their sessions' cookies from `/mnt/web/cookies`, and they its. | the launcher starts a webfs for it |

## The design

Two pieces, and neither is a filter.

**The launcher** (`/lib/charon/confine`, a short shell script) builds a
tree in a memfs, binds into it what is lent, gives up devices, and
exports it on a pipe. Then it mounts that pipe, stands in the tree,
and takes a new mount table and a new environment. The command it
runs has one mount as its root. Behind the mount is a name space it
has no name for.

What is lent to be read is read-only whatever the files' own modes,
and no bind is asked to remember that: those names are bound into a
second tree, which `post -r` (post(1)) serves as a read-only export
(`Sys->EXPREADONLY`), and the tree lent takes them from a mount of that
export. The export refuses a create, a write, a remove and a wstat
itself, at any depth and across whatever is mounted beneath. `post`
is killed when the launcher's processes have gone.

**Charon** calls `pctl(NODEVS)` once, after its display, its webfs and
its session's post in `#s` exist and before the first page is fetched
(`nodevices()`, `appl/charon/charon.b`). It does this confined or
not: from then on no `#`-name is a way out of whatever name space it
was started in, and the host's symbolic links are not followed by it.
The post in `#scharon` is why this step cannot be the launcher's: a
process that has given up devices cannot attach a named `#s`.

Giving up devices had one cost inside Charon, which
`charon_quit_test.sh` found: the engine asked whether a process was
alive, and the session's post killed its connection readers, by the
device's name (`#p/n/status`). After the drop those opens fail, a dead
lock holder was taken for a live one and a page's script realm was left
running when the browser quit. Both now go by `/prog`, the name, first.

What is lent, and what each name is worth to a page that owns Charon:

| Name | How | What it grants |
|---|---|---|
| `/dis`, `/fonts`, `/icons`, `/lib/charon`, `/lib/web`, `/lib/js`, `/lib/bidi`, `/lib/convcs`, `/lib/brotli`, `/lib/lucifer/theme` | read-only | the system's own code and data, which are public |
| `/dev/user`, `/dev/time`, `/dev/random` | read-only | the user's name, the time |
| `/dev/null` | | nothing |
| `/dev/draw` | a draw scope of its own | drawing; not the screen, not another program's images |
| `/mnt/web` | a webfs of its own | HTTP and HTTPS to anywhere webfs will dial, and this browser's cookies |
| `/tmp` | a memfs of its own, 64 MB | scratch that is gone with it |
| `/env` | new | three variables: `home`, `user`, `cmd` |
| `/usr/<user>/lib/charon` | writable | Charon's settings and the pages' storage |
| `$home/Downloads` | writable | every file there, to read, change, remove or add |
| `/n/upload` (`$home/Uploads`) | read-only | every file the user has put there |
| `/chan/wmctl`, `/chan/wmrect`, `/chan/snarf` | when in a window | a window, and the snarf buffer to read and write |
| `/prog` | | see the residuals |

Uploads is the dead drop: the user puts a file in `$home/Uploads` and
the browser, or an agent driving it, can read that file and can see
nothing beside or above the directory *(tested)*. Downloads is the
other direction.

Not lent, and so not there *(tested)*: `/net`, `/n/local` and the rest
of the host's files, the user's home apart from the two directories,
factotum, the keyring and `/lib/certs`, the model and wallet mounts,
the console, keyboard and pointer files, `/fd`, the plumber, the
caller's environment. `..` from any lent directory stays in the tree.
A host symbolic link in Uploads or Downloads leads nowhere. After
`NODEVS` none of `#U`, `#U*`, `#c`, `#p`, `#I`, `#i`, `#M` or a named
`#s` attaches.

An agent's machine that only browses (issue #1398) is the same tree
from further away: the person's machine exports it, the agent's
mounts it in place of the pipe. Nothing in the launcher is local.

## What a user notices

The aim was none of it. What there is:

- A `file:` URL shows only files in Downloads, and Uploads under
  `/n/upload`. Unconfined Charon shows any file as before, except
  through a host symbolic link, which it no longer follows.
- A download lands in Downloads and is not opened by anything.
- A file to upload must be put in `$home/Uploads` first: a file input
  takes a name in `/n/upload` and nothing else (charon(1)), and the
  launcher lends that directory there, read-only.
- `signin` (a password from factotum) does not work: factotum is not
  lent. Lending the user's factotum would lend every web password in
  it, since a Charon taken over asks for any `dom=` it likes. The
  composition is a factotum of the browser's own, started in the
  exporting block with only the keys meant for it, and lent at
  `/mnt/factotum`; it is not in the launcher.
- Cookies do not outlast the browser: webfs keeps its jar in memory,
  confined or not.

## Residuals

Not closed. Each is a decision, or work that is not in this change.

- **`/prog` is lent whole.** Charon's watchdog kills a runaway script
  realm by writing `killgrp` to its `ctl`, and finds its realms by
  listing `/prog`. So a page that owns Charon can list the user's
  processes in that emulator, read their `ns`, `fd` and `status`, and
  kill them. It cannot debug them (`dbgctl` and `heap` need `emu -D`)
  and learns no key. A `/prog` that shows a process only its own group
  would close this; there is no such piece today, and it belongs in
  the device or in a small file server, not in Charon.
- **webfs is not confined**, and dials what it is asked to: the
  loopback, the local network, a cloud's metadata address. A page can
  already ask the browser to fetch those; that is the web's own
  problem, and `csfilter(8)` is the name-space answer: a connection
  server that translates only the hosts it is given. It composes with
  the launcher unchanged, since the launcher's webfs dials through the
  caller's `/net/cs`:

      pctl forkns; ndb/csfilter example.org '*.example.org'
      /lib/charon/confine wm/charon -h https://example.org/

  (`csfilter -s`, mounted, has a `ctl` that changes the hosts while the
  browser runs, out of the browser's reach.)

  The Veltro `launch` and `charon` tools refuse a URL whose host, as
  written, is this machine or a private network (publicnet.m's
  `hostblocked`, as the fetch tools); that covers what the agent
  itself asks for and nothing a page does: a link, a redirect, a frame
  or a script to such an address is still fetched, as is a public name
  that resolves to one, unless the browser was started behind
  `ndb/csfilter '*'`. Nothing starts the agent's browser so by
  default: `launch` opens it in the presentation zone, in the user's
  name space, where the person uses it too.

  webfs holding `/net` also means a webfs bug is outside the tree.
- **The emulator's C** (class 3 above).
- **The tree's own directories are writable**, up to the memfs's
  megabyte: a confined program can make `/newname` or `/dev/x`. It
  gains nothing by it, since nothing else looks there.
- **The launcher's servers outlast the browser.** Its webfs shares the
  launcher's first name space, which keeps the mount of the tree and
  the directory the launcher stood in; so the export never sees its
  client go, and it, the two memfs, webfs, and `post` with its watcher
  stay until the emulator ends or their group is killed. Nothing can
  reach them (the posted file is the user's, in `#s`, under a name
  made from the launcher's pid).
- **A read through the read-only export is relayed twice**: by the
  launcher's export and by `post`, whose connections pass through a
  Limbo relay. The launcher takes some 20 ms longer to start a command
  for it (75 ms where it took 55); an `export` that could itself be
  read-only would need no `post`.
- **Open files are inherited.** The command has the launcher's
  standard output and error, so that its diagnostics are seen. A
  caller that holds other descriptors open passes them on; `sh` cannot
  drop them for the command without losing its own.
- **The snarf buffer** is read and written by a windowed browser, as a
  user expects of copy and paste. Whatever was last copied anywhere is
  readable by the page that owns Charon.
- **A windowed Charon's `Display`** comes from the window manager's
  context and is not a scope: a C-level draw bug aside, the draw
  protocol lets a client name the screen image. Headless Charon, the
  agent's case, has a scope. Scoping a window's client is `wm`'s to
  do, for every client.
- **What is mounted beneath a lent tree comes with it.** If the user
  has bound something private into `$home/Downloads`, it is lent.
- **Windows and the native kernels are not tested.** The symbolic-link
  guard is `devfs-posix.c`'s; `emu/Nt` has its own host file system and
  was not read. On a native kernel there is no host beneath, and the
  launcher's shape is unchanged, but it has not been run there.

## Checked

`tests/host/charon_confine_test.sh`: a probe (`tests/nsprobe.b`) run by
the launcher in Charon's place, for the names, `..`, the read-only
lends, the links, the environment and the devices; Charon alone and a
symbolic link; Charon confined, headless and in a window under `wm/wm`,
against a server on the loopback: a page, its script, a download byte
for byte, `file:` URLs lent and not lent, and its name space as
`/prog/n/ns` gives it, which is two lines:

    bind -c #e /env
    mount #|/data1 /mnt/charon
