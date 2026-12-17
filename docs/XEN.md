# xen — Xenith or sam on host files

`tools/xen` opens files from the host (macOS, Linux, Windows) in an
InferNode instance that runs nothing but an editor, the way Acme-SAC
runs acme. There is no Lucifer, no window manager desktop and no login:
the emu window is the editor, and leaving the editor ends the instance.

```sh
xen file.c other.b      # Xenith, dark, filling the window
xen -s file.c           # sam
xen -w file.c           # wait until the editor is closed
```

| Editor | Runs as | Leaving it |
|---|---|---|
| Xenith (default) | alone, with no window manager, over the whole emu window | middle-click **Exit** in the top tag halts the emu |
| sam (`-s`) | `wm/sam` under `wm/wm` (sam is Tk, so it needs one) | `q` in the `~~sam~~` command window, or **exit** on its menu, halts the emu |

On a Mac trackpad, **Option+click** is button 2 (middle) and
**Cmd+click** is button 3. On Linux use a three-button mouse (or the
touchpad's middle-click emulation); a touchscreen's long press is
button 3.

## Setup

Every release ships `xen`, with nothing to build:

| Release | `xen` | Plumbing rules |
|---|---|---|
| `Xenith.app` (macOS) | `Xenith.app/Contents/Resources/tools/xen` | `tools/xen.plumbing` beside it |
| Linux GUI and Xenith tarballs | `tools/xen` | `tools/xen.plumbing` |
| Windows zips | `tools\xen.ps1` | (no host plumbing) |

Each runs the release it came in. Put it on your PATH, from a release
or from a built source tree (emulator and `dis/`; see
[QUICKSTART.md](../QUICKSTART.md)):

```sh
ln -s /Applications/Xenith.app/Contents/Resources/tools/xen ~/bin/xen
ln -s /path/to/infernode/tools/xen ~/bin/xen          # or a source tree
```

Link a release, or a tree that stays on a branch you trust, not a
checkout you switch around in: `xen` is your editor.

On macOS, with `Xenith.app` installed (in `/Applications` or
`~/Applications`; `XEN_APP` names another), `xen` runs the app's own
emulator and runtime tree, the signed release, so the editor does not
change with whatever a development tree has checked out or half-built,
and the window is Xenith to the Dock. Otherwise, and on Linux, the
script follows the link back to the tree it lives in. To run a tree,
app or no app, set `INFERNODE_ROOT`.

On Windows use `tools\xen.ps1` (`-Sam`, `-Wait` in place of `-s`, `-w`).
It runs the tree it is in, a source tree or an unpacked release zip, or
the unpacked Xenith zip that `XEN_APP` names. Only `C:` is mounted
inside InferNode, so files on other drives are refused. Detached, it
opens no console window and adds the emu's output to `XEN_LOG`
(`%TEMP%\xen.log`), as `xen` does; `Xenith.exe` writes the same log, and
says in a message box when the emu fails to start (a DLL missing beside
`o.emu.exe`) or stops at once.

Verified on macOS, and on Linux (INFR-522): natively under Wayland
(Weston at scale 1 and 2, windowed and full screen) and under X11 at
1x and 2x (editing, resizing, host plumbing and remote hosts). Build
the Linux emulator with SDL3 (`./install-sdl3.sh`, then
`./build-linux-amd64.sh` or `./build-linux-arm64.sh`): a headless build
is refused.

On Linux SDL runs the emu as a Wayland client when the compositor has
the `fifo-v1` protocol (current GNOME and KDE), and through XWayland
otherwise; `SDL_VIDEODRIVER=wayland` or `x11` chooses. Under Wayland
the window's title bar is drawn by the client, with libdecor:
`install-sdl3.sh` builds SDL with it, and the desktop needs a libdecor
plugin (`libdecor-0-plugin-1-gtk`, installed with GNOME). An SDL built
without it opens a window with no title bar on GNOME, which cannot be
moved or maximised with the mouse. On Windows 11, `xen.ps1` (detached
and `-Wait`, from a source tree and from a release layout) and
`Xenith.exe` are verified by hand: files opened, names with blanks,
plumbing inside Xenith, `C:\` paths through `hostplumb -p`, and `-Sam`.
A file dropped on the window is not. There is no host plumbing on
Windows (no plan9port). `lib/xen/boot.sh`,
which all of them run, is tested headless by
`tests/host/xen_boot_test.sh`.

## The Xenith app

Every release also ships Xenith as an app of its own: `Xenith.app` in
`xenith-<version>-macos-<arch>.dmg`, `Xenith.exe` in
`xenith-<version>-windows-amd64.zip`, and `xenith` in
`xenith-<version>-linux-<arch>.tar.gz`. Each is InferNode's emulator and
runtime tree with its own name, icon and launcher, and runs what `xen`
runs, Xenith alone over the whole window, starting in your home
directory (on Linux, the directory it was run from). All share
`~/.infernode` with InferNode, so settings, keys and the model
configuration are the same in any. Files dropped on `Xenith.exe` (or
opened with it) are opened in the new instance, on C: only; on Linux,
`xenith file ...` opens them, and the tarball's `setup-desktop.sh` adds
Xenith to the app menu (files opened with it from there open in it) and
puts `xenith` on the PATH. On macOS, Finder opens files and folders in
`Xenith.app`: Open With, or a drop on its Dock icon, opens them in the
running Xenith or starts one. A file dropped on Xenith's window opens in
it on every host. The emulator hands each path to `/dev/hostopen`
(`cons(3)`), and `lib/xen/boot.sh` plumbs it (`hostplumb -p`).

`xen`, `xen.ps1` and the apps start the same way, through
`lib/xen/boot.sh`: a plumber, the model service, then Xenith with the
arguments given. The bundle and launcher sources are
`MacOSX/Xenith.app`, `emu/Nt/infernode-launcher.c` built with
`/DXENITH` (`emu/Nt/build-launcher.ps1` builds both launchers), and
`Linux/xenith` with `Linux/xenith.desktop`; the
icon is `MacOSX/Xenith.png`, from which `Xenith.icns` and
`Nt/Xenith.ico` are made. It is drawn on the macOS icon grid: a
1024px canvas with the rounded square 824px across, its corners
Apple's continuous curve, a transparent margin and a soft shadow.
macOS does not round an app icon itself, so the shape is in the
image; Linux, which ships the same PNG, imposes no shape either.

## Behaviour

- Host files are reached through `/n/local`, which the profile mounts
  over the host root: `/Users/me/f.c` is `/n/local/Users/me/f.c`. The
  editor starts in the directory `xen` was run from.
- Without `-w`, `xen` returns at once and the editor runs detached; its
  output goes to `$TMPDIR/xen.log`. With `-w` it runs in the
  foreground and returns when the editor is left, so it can be used as
  `EDITOR='xen -w'`.
- Each `xen` invocation is a separate instance, except that files given
  while a Xenith is reading the host plumber (below) are plumbed to it
  instead. Without files, or with `-s` or `-w`, `xen` always starts
  one.
- A file name with a blank in it is quoted in Xenith's tag
  (`'/Users/me/my notes.txt'`, a quote in it doubled), as plan9port's
  acme does, and a name selected and looked at (B3) may have blanks in
  it; Inferno's acme cut such a name at its first blank.

| Variable | Meaning | Default |
|---|---|---|
| `INFERNODE_ROOT` | tree to run | macOS: a `Xenith.app`'s (`XEN_APP`), if there is one; otherwise the tree holding the script, a source tree or a release |
| `XEN_APP` | the `Xenith.app` to run on macOS; on Windows, an unpacked Xenith zip | macOS: the app `xen` is in, then `/Applications/Xenith.app`, then `~/Applications/Xenith.app` |
| `XEN_THEME` | the session's theme: any installed theme; `glenda` is Plan 9's acme | `xenith` |
| `XEN_GEOM` | initial window size | `1400x900` |
| `XEN_LOG` | where a detached instance's output is added, between a line marking its start and one giving the emu's exit status (on Windows, `xen.ps1`'s and `Xenith.exe`'s) | `$TMPDIR/xen.log`; Windows `%TEMP%\xen.log` |
| `INFERNODE_HIDPI` | `0` draws Xenith in points, each doubled on a Retina or HiDPI Linux display, instead of in the display's own pixels | `1` |

On a Retina display Xenith draws in the display's own pixels: the emu
reports two pixels to the point (`emu(1)`), and Xenith doubles its
scroll bar, borders and tick and takes its fonts' double-size builds
under their usual names, so `go.14.font` looks the size it always did,
only sharp. sam is still drawn in doubled points.

Linux is the same at the desktop's scale: 200% in GNOME or KDE on
Wayland, or on X11 `Xft.dpi: 192` (or `GDK_SCALE=2`). On X11 the
window is in pixels, so the emu also makes it that much larger:
`XEN_GEOM` is in points on every host.

A fractional scale, common on Wayland laptops, is drawn in the
display's own pixels too: the emu reports it in quarters (`1.25`,
`1.5`), Xenith scales its chrome by it, and Go and Go Mono have builds
at 1.25x and 1.5x (20, 21, 22, 24, 27) beside the 2x ones, so each
name is bound to the build nearest its size times the scale; 175%
takes 24, 28 and 32. Render's bold and italic Go faces have no
fractional builds and take their nearest size, within a tenth; Noto
Serif (Font's third face) has none either, and can be up to a sixth
off.

A stand-alone Xenith is pinned to its theme: switching the system theme
(Settings, or a write to `/lib/lucifer/theme/current`) leaves it alone,
and its `Theme` command (`Theme halo`, or `Theme` alone for the next)
changes that session only. See [XENITH.md](XENITH.md#themes). sam's
colours follow the system theme rather than `XEN_THEME`.

## The agent

Middle-click **Agent** in a tag (or run `Agent -p <dir>`) for a window
on the Veltro agent, granted the directory `xen` was run from unless
`-p` says otherwise. Type at the end of the body and middle-click
**Send**; the reply arrives as it is generated, tool calls and all.
**Stop** cancels the turn, **Reset** starts the model over, **Allow** and
**Deny** answer a request for approval shown in the body, **Delete**
ends it. `xen` starts the model service the way Lucifer's boot does
(`lib/lucifer/llmsrv.sh`, from `/lib/ndb/llm`); `Agent` starts the tool
server and the agent harness itself. Its tools read and edit (read, list,
find, search, grep, write, edit, diff, limbo): no `exec`, and no `git`,
whose writes are outside the agent's grants. `Agent -t` names others. See `man 4 veltrosrv` and
[VELTRO.md](VELTRO.md).

## Browsing

Right-click (button 3) a URL (`https://`, `http://` or `file://`) and
Xenith opens it in a browser window: a document (see
[XENITH.md](XENITH.md#documents)), the page laid out by Charon's engine,
over the window's text, which is the page's text (so Look, search and
Snarf work on it). The window is named by the page's URL. Browser
windows and HTML files set by Render share one Charon engine.

| To | Do |
|---|---|
| follow a link, press a button, check a box | button 3 on it, or a button 1 click |
| fill in a form | click a field (a ring shows it has the keyboard) and type; Backspace, ^U to empty it, **Tab** to the next field, **Esc** to leave it |
| choose in a select | click it, then Up and Down, or a letter; a click again takes the next option |
| submit a form | Return in one of its fields, or click its submit button |
| scroll | the wheel, the scroll bar, or drag with button 1 |
| go back or forward | **Back**, **Fwd** in the tag |
| reload | **Reload** or **Get** |
| go to another URL | edit the name at the start of the tag, then **Get** |
| see the page's text | **Render** (again for the page) |
| keep the text | **Put /file** |

**The page as files.** A browser window's page is served as Charon's is
(`man 1 charon`): `url`, `title`, `text`, `links`, `forms`, `ctl` and the
DOM, one directory per node under `dom/`. It is posted under
`#sxenith/`, at the path the window's `web` file names (empty for a
window that is not browsing), so a script, or an agent granted it, can
read the page and work it:

```sh
mount -A `{cat /mnt/xenith/7/web} /n/page
grep ' q ' /n/page/forms               # form node kind name value
echo set 31 plan9 > /n/page/ctl
echo submit 1 > /n/page/ctl            # the window follows
```

What is done through the files shows in the window, and the posted file
goes when the window closes.

Pages are fetched through webfs at `/mnt/web`, which Xenith starts if
nothing is mounted there. A password is drawn masked. There is no
JavaScript until the engine's script host lands.

## Your start-up file

Before it starts Xenith, `lib/xen/boot.sh` runs a file of yours, if
there is one: `/usr/inferno/lib/xen/profile`, kept in
`~/.infernode/usr/inferno/lib/xen/profile` (a user with a home of
their own has `/usr/<name>/lib/xen/profile`), as the plumbing rules
are found. It is run in the shell that then runs Xenith, so what it
binds is in Xenith's name space from the start, for Xenith itself and
every command run from it: a package's commands and files, an engine
for a kind of document. One line puts the troff package in every
Xenith:

```sh
run /n/local/Users/me/src/infernode-troff/troffns
```

Xenith reads `/lib/xenith/doctypes` as it starts, after this file, so
a kind of document added here (a file bound over it) is one it shows.
A file that fails is said on the error output (`$TMPDIR/xen.log` for
a detached `xen`) and Xenith starts all the same. The desktop does not
read it.

## Plumbing

Inside Xenith, plumbing works as in acme: button 3 (Cmd+click) on a file
name, `name:42`, a directory or `ls(1)` opens it; `plumb` run from a tag
does the same. `xen` starts a plumber for this (`lib/sh/plumbrules`):
your own rules first, then the defaults in `lib/xen/plumbing`. sam does
not plumb.

**Your rules.** The plumber reads `/usr/inferno/lib/plumbing` (kept in
`~/.infernode/usr/inferno/lib/plumbing`; a user with a home of their own
has `/usr/<name>/lib/plumbing`) before the defaults, and the first rule
that fires wins, so a rule there overrides a default and anything it
does not take goes on to them. The file starts as a commented template;
`plumbing.inferno` beside it is the rule set Inferno shipped, to copy
from. After editing, load the rules into the running plumber:

```sh
/lib/sh/plumbrules load /lib/xen/plumbing      # standalone Xenith
/lib/sh/plumbrules load /lib/lucifer/plumbing  # the desktop
```

A rule that does not parse is reported and changes nothing: `load`
keeps the rules the plumber had, and at boot the defaults are used
alone. The defaults send web pages to Charon on the desktop and leave
them to Xenith standalone; a rule such as

```
kind is text
data matches 'https?://[^ ]+'
plumb to edit
```

sends them to Xenith on the desktop too.

**From the host, with plan9port.** A running Xenith also listens on a
`xenith` port of plan9port's plumber, so `plumb file` in a host terminal
opens the file in it, as plan9port's acme would. Set it up once:

```sh
# ~/lib/plumbing (plan9port's rules file)
include /path/to/infernode/tools/xen.plumbing
include basic
```

and have plan9port's `plumber` running. One line in your shell start-up
(`~/.zshrc` on a Mac, `~/.bashrc` on Linux, after plan9port's `bin`
is on `PATH`) starts it once per login:

```sh
9p ls plumb >/dev/null 2>&1 || plumber
```

Then:

```sh
plumb foo.c          # opens in the running Xenith
plumb foo.c:42       # at line 42
plumb .              # a directory
```

With no Xenith running, the plumber starts `xen` on the file (so `xen`
must be on the plumber's `PATH`). The rules come before `include basic`,
so plumbed files go to Xenith instead of plan9port's acme; leave the
include out to keep acme.

How it works: `xen` finds plan9port's `9p` on the host and runs
`9p read plumb/xenith` through `os(1)`, piping it to `hostplumb(1)`,
which places host paths under `/n/local` and plumbs each message inside
InferNode. The host side of that pipe ends when the emulator does.
Every running Xenith reads the port, so with two running, a plumbed file
opens in both.

## Remote hosts

A file on another machine you ssh to can be plumbed from there into
the Xenith on your Mac or Linux desktop, and saving it saves it on
that machine. Below, "the Mac" is whichever machine runs Xenith.

```sh
hephaestus$ plumb src/foo.c:42     # opens in Xenith on the Mac
```

How it works: one long-lived ssh per host, kept up by launchd on the
Mac (a systemd user service on Linux), carries the Mac's plumber to the host (`-R` to `~/.plumb.sock`);
the host's `plumb`
(`tools/rplumb`, a small 9P client) sends the file's absolute path,
tagged `host=<name>`, to the `xenith` port; Xenith's `hostplumb` opens
it under `/n/<name>`, where `xen` has mounted that host's file system
over ssh with Plan 9's `u9fs`. No listener runs on the host, and ssh's
own authentication covers both directions.

Setting up a host (say `hephaestus`):

1. On the host: build `u9fs` (from Plan 9's
   `sys/src/cmd/unix/u9fs`) into `~/bin` (if `rune.c` stops on
   `Bit5` and `Runemax`, add `Bit5 = 2,` after `Bit4` and replace
   `Runemax` with `0x10FFFF`); install `tools/rplumb` as
   `~/bin/plumb`; write the name the Mac ssh's to it as into
   `~/.plumbhost`.
2. On the host, as root, let a new forward replace a dead one's
   socket (after the Mac sleeps, say):
   `echo 'StreamLocalBindUnlink yes' | sudo tee /etc/ssh/sshd_config.d/plumb.conf`
   then `sudo systemctl reload ssh`.
3. On the Mac, a launchd agent that holds the forward open,
   `~/Library/LaunchAgents/com.you.plumbfwd.hephaestus.plist`, running
   `/usr/bin/ssh -N -o BatchMode=yes -o ExitOnForwardFailure=yes
   -o ServerAliveInterval=30 -o ServerAliveCountMax=3
   -R /home/you/.plumb.sock:/tmp/ns.you/plumb hephaestus` with
   `RunAtLoad` and `KeepAlive` (and a `ThrottleInterval` of 30, so a
   host that is down is retried every half minute); load it with
   `launchctl bootstrap gui/$(id -u) <plist>`. It needs a key that
   works without the ssh agent.

   On a Linux desktop, a systemd user service does the same,
   `~/.config/systemd/user/plumbfwd@.service`:

   ```ini
   [Unit]
   Description=Forward the plumber to %i

   [Service]
   ExecStart=/usr/bin/ssh -N -o BatchMode=yes -o ExitOnForwardFailure=yes \
       -o ServerAliveInterval=30 -o ServerAliveCountMax=3 \
       -R /home/you/.plumb.sock:/tmp/ns.%u/plumb %i
   Restart=always
   RestartSec=30

   [Install]
   WantedBy=default.target
   ```

   started with `systemctl --user enable --now plumbfwd@hephaestus`.
   `/home/you` is your home on the host; `%u` is your user name here.

   Not a `RemoteForward` in `~/.ssh/config` for interactive sessions,
   as this first did: each new session took the socket from the last
   (`StreamLocalBindUnlink`) and left it dead when it closed, so one
   short ssh broke plumbing for every session still open.
4. On the Mac, in `~/.zshrc` (`~/.bashrc` on Linux), before the line
   that starts the plumber: a fixed plumber name space, and the hosts
   to mount: `export NAMESPACE=/tmp/ns.$USER`,
   `export XEN_HOSTS="hephaestus"`. On Linux this matters more:
   plan9port's default there is `/tmp/ns.$USER.$DISPLAY`, which the
   forward above, started without a display, cannot name.

`xen` mounts the `XEN_HOSTS` hosts before Xenith starts (Xenith keeps
the name space it starts with), so a host added later needs a new
`xen`. A host that cannot be reached is skipped after a few seconds.
New files written through `u9fs` are created mode 666.

## For agents

When the user asks to have a file opened for them to read or edit, run
`plumb <file>` (on a remote host set up as above, too) (or `plumb <file>:<line>`): it opens in the Xenith the
user already has running, or starts one if none is. If `plumb` fails
(plan9port's plumber is not running), run `xen <file>` instead, which
starts a new instance. For sam, run `xen -s <file>`. These return
immediately and the editor appears on the user's screen; do not wait on
them. Use `xen -w` only when the next step depends on the user having
finished editing (for example, a commit message they are writing), and
expect it to block until they close the editor.
