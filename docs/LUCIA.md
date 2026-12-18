# Lucia

**Purpose:** User and operator guide for Lucia, InferNode's agent-first interface, offered at the login screen as **Assistant**. It is built for voice, touch and keyboard input, lays itself out for the screen it is on (three zones side by side on a desktop or a tablet held sideways, one zone at a time on a phone), and runs on phones, tablets, touch panels and desktops alike.

> Looking for the production-readiness audit (P0/P1/P2 issues)? See [LUCIA-EVALUATION.md](history/LUCIA-EVALUATION.md). This document is the user-facing guide.

## What it is

Lucia is a fullscreen Limbo application that splits the display into three vertical zones:

```
+----------------+--------------------+----------------+
| Conversation   |   Presentation     |   Context      |
|     ~30%       |       ~45%         |     ~25%       |
|                |                    |                |
| chat with the  | artifacts:         | resources,     |
| agent;         | docs, code, PDF,   | knowledge      |
| send/voice/    | mermaid, images,   | gaps, running  |
| reset; tiles   | and live apps      | tasks, tool    |
| with buttons   | (editor, shell,    | toggles        |
|                | fractal, charon)   |                |
+----------------+--------------------+----------------+
| header bar: logo · activity label · status · accent  |
+------------------------------------------------------+
```

The agent (Veltro, via `lucibridge`) drives the right- and centre-zones by writing to a synthetic 9P filesystem mounted at `/mnt/ui`. Everything you see is a file, and everything the agent does is a write.

## Launching

From the repository root, run the emulator for your platform with the boot script:

```sh
./emu/MacOSX/o.emu -c1 -pheap=1024m -pmain=1024m -pimage=1024m -r$PWD sh -l /lib/lucifer/boot.sh   # macOS
./emu/Linux/o.emu  -c1 -pheap=1024m -pmain=1024m -pimage=1024m -r$PWD sh -l /lib/lucifer/boot.sh   # Linux
```

Windows uses `.\emu\Nt\o.emu.exe` with `-r%CD%`; see [CLAUDE.md](../CLAUDE.md) and [QUICKSTART.md](../QUICKSTART.md#running-for-development). Add `-g WxH` for a custom window size. The `-p` flags set the memory limits. `sh -l` runs `lib/sh/profile` first, which starts `speech9p` (TTS/STT, mounted at `/mnt/speech`). `lib/lucifer/boot.sh` then:

1. Runs the login screen (`wm/logon`) unless `skiplogon=1`. It offers two interfaces, Assistant (Lucia; "Agent-first. Voice, touch and keyboard input. Adaptive layout.") and Desktop (`wm/wm`; "Overlapping windows, pointer input, command shell."), and keeps the one chosen in `/usr/inferno/lib/interface` (in `~/.infernode`); `interface=Desktop` or `interface=Assistant` set before the boot picks one without it, and `skiplogon=1` alone starts Assistant. A phone or tablet offers Assistant alone and shows no picker. Assistant was called Lucia at the login screen: a kept choice or `interface=` naming `Lucia` starts Assistant.
2. On a board only, starts the LLM service (`lib/lucifer/llmsrv.sh`); elsewhere the login profile has started it, once.
3. Starts `wallet9p` and `msg9p`. For the Desktop interface it then starts `wm/wm`, whose first command (`lib/wm/desktop.sh`) starts a plumber on `/lib/wm/plumbing` and a shell, and none of the steps below.
4. Starts `luciuisrv` (the UI 9P filesystem at `/mnt/ui`) and creates the `Main` activity.
5. Starts `tools9p` (tool registry at `/tool` with the default capability budget — see below).
6. Starts `lucibridge` (Lucia's client of the agent harness, `veltrosrv`) in the background.
7. Creates a `taskboard` artifact in the presentation zone.
8. Starts the plumber, then runs `lucifer` (the window owner).

Set `ANTHROPIC_API_KEY` in the host environment before launching; the profile provisions it into factotum.

### What you need

- A built emulator (`emu/MacOSX/o.emu` or `emu/Linux/o.emu`) with SDL3 GUI support.
- `ANTHROPIC_API_KEY` exported in the host shell (otherwise AI features stay dark; the UI still renders).

## The three zones

### Conversation (`luciconv.b`, left ~30%)

- Chat history with the agent.
- Text input field at the bottom.
- Tag bar at the top: **Send · Voice · Clear · Reset · Delete**.
- Renders interactive **dialogue tiles** and **forms** — messages can carry buttons; clicking one writes the option text back to the conversation as a user message.
- All keyboard input across the screen routes here, regardless of which zone the mouse is over.

### Presentation (`lucipres.b`, centre ~45%)

Hosts artifacts. Each artifact is a tab. Supported types:

| Type        | Renders                                |
|-------------|-----------------------------------------|
| `text`      | plain text                              |
| `code`      | syntax-highlighted source               |
| `markdown`  | rendered markdown                       |
| `doc`       | markdown with layout                    |
| `mermaid`   | mermaid diagrams → SVG                  |
| `pdf`       | PDF viewer with page navigation         |
| `image`     | raster images (PNG, JPEG, GIF)          |
| `app`       | a live app window (editor, shell, fractal, charon) |
| `taskboard` | kanban-style task cards                 |

A small `wmsrv` runs inside `lucifer.b` (the `preswmloop`) so app artifacts get a real `wmclient` window and behave like normal Inferno® apps.

### Context (`lucictx.b`, right ~25%)

- **Resources** — files and URLs the agent has surfaced.
- **Gaps** — things the agent flagged as missing (knowledge, files, capabilities).
- **Tasks** — in-flight background work.
- **Tool toggles** — enable/disable tools at runtime; reflects bindings in `/tool`.

## Components (source layout)

The internal module names use the `luci-` prefix; this is an implementation detail and not a user-facing brand.

| File (in `appl/cmd/`, except `lucitheme.b` in `appl/lib/`) | Role |
|-----------------------|------|
| `lucifer.b`     | Main window owner. Header bar, separators, mouse routing, mini wmsrv for the presentation zone, font and theme loading. |
| `luciconv.b`    | Conversation zone implementation. |
| `lucictx.b`     | Context zone implementation; mounts `/tool` for tool discovery. |
| `lucipres.b`    | Presentation zone implementation; renderer registry and app lifecycle. |
| `luciuisrv.b`   | 9P server backing `/mnt/ui`. Activities, conversation, presentation, context — all UI state lives here. |
| `lucibridge.b`  | Agent bridge. Reads user input from `/mnt/ui/activity/N/conversation/input`, hands it to the agent harness at `/mnt/veltro` (`veltrosrv`, which it starts with the activity's grants), and renders the agent's text, tool activity and approval requests back into `/mnt/ui`. |
| `lucitheme.b`   | Theme loader and colour lookup. |

## Filesystem map

Lucia stitches together several 9P services. Once the UI is up, you can `cat` any of these from a shell.

| Mount        | Server      | What lives there |
|--------------|-------------|------------------|
| `/mnt/ui`      | luciuisrv   | All UI state. `/mnt/ui/ctl` to create/delete activities; `/mnt/ui/activity/N/{conversation,presentation,context}` for each zone. |
| `/mnt/llm`     | llmsrv      | LLM sessions. `/mnt/llm/new` clones a fresh session; each `/mnt/llm/N/` exposes `ask`, `stream`, `model`, `thinking`, `system`, `compact`, `context`. |
| `/mnt/speech`  | speech9p    | speech(4): `talk`, `listen`, `say`, `cancel`, `chime`, `voices`, `ctl`, `hear` (write `start`, then read the words), `ask` (an agent's: the user's next utterance). Agents get `say`, `voices` and `ask` only. |
| `/tool`      | tools9p     | Tool registry. `/tool/tools` lists tools; `/tool/paths` lists exposed host paths; `/tool/ctl` toggles state. |
| `/n/local`   | (lucibridge)| Read-only host paths plus per-activity writable directories. |

### Activities

An **activity** is a conversation session. The boot script creates `Main` (id `0`); you can add more via:

```
; echo activity create Sidebar > /mnt/ui/ctl
```

Each activity is rooted at `/mnt/ui/activity/N/` with three subtrees mirroring the zones. Multiple activities can run; the header bar shows the focused one.

### Driving the UI from the shell

The presentation zone's control file is `/mnt/ui/activity/N/presentation/ctl`. Examples:

```
; echo 'create id=notes type=markdown label=Notes' > /mnt/ui/activity/0/presentation/ctl
; echo 'create id=todo  type=taskboard label=Tasks' > /mnt/ui/activity/0/presentation/ctl
; echo 'destroy id=notes'                          > /mnt/ui/activity/0/presentation/ctl
```

This is the same surface the agent uses — so anything Veltro does, you can do by hand.

## Voice

Click **Voice** in the conversation zone:

1. `luciconv` spawns a `voiceworker` goroutine.
2. The worker writes `start` to `/mnt/speech/hear` (speech9p) and reads the transcription (30-second timeout).
3. On success, the transcribed text is written to `/mnt/ui/activity/N/conversation/input` as a user message.
4. The agent's reply can optionally be read back by writing it to `/mnt/speech/say`.

`speech9p` is started by `lib/sh/profile`; it ships with InferNode and runs entirely inside the emulator.

## Themes

Themes live in `lib/lucifer/theme/`:

```
lib/lucifer/theme/
├── current        # one line: name of the active theme
├── brimstone      # default dark theme (key/value, hex colours)
├── glenda         # alternate
├── halo           # alternate
└── xenith         # alternate
```

Theme files are flat `key value` pairs (`#` comments allowed). If `current` is empty or names a theme that cannot be read, `lucitheme` falls back to Brimstone. Custom themes go alongside; `lucitheme.m` defines about 80 colour keys (core UI, conversation, code, editor, mermaid, menu, window chrome). Missing keys fall back to Brimstone defaults — partial themes are fine.

To switch:

```sh
echo halo > lib/lucifer/theme/current
# restart Lucia
```

## The default tool budget

`tools9p` is started with these capabilities (see `lib/lucifer/start.sh`):

```
-b read,list,find,search,grep,write,edit,exec,launch,spawn,diff,json,webfetch,
   git,say,editor,fractal,memory,todo,plan,websearch,mail,keyring,present,gap,
   limbo,sms,dial,contacts
-p /dis/wm
read list find present say hear task memory gap keyring editor shell limbo sms dial contacts
```

The `-b` list is the **delegation budget** — the maximum a parent agent can hand to a `spawn`'d child. The trailing positional args are the tools loaded for the bridge agent itself. To run more locked down, edit `lib/lucifer/boot.sh` and remove tools.

For details on what each tool does and how capability attenuation works, see [VELTRO.md](VELTRO.md) and [appl/veltro/SECURITY.md](../appl/veltro/SECURITY.md).

## Multiple activities, scripted setup

You can pre-populate Lucia at launch by adding commands to `lib/lucifer/start.sh` before `lucifer` runs. Example: open the Veltro tour artifact and a fractal app on startup.

```
echo 'create id=tour    type=markdown   label=Tour'   > /mnt/ui/activity/0/presentation/ctl
echo 'create id=fractal type=app app=fractal label=Fractal' > /mnt/ui/activity/0/presentation/ctl
```

Anything you can write through `/mnt/ui/...` from a normal shell works at startup too.

## Troubleshooting

| Symptom | Likely cause | Fix |
|---------|--------------|-----|
| Blank black window, no header | `lucitheme` failed to load (corrupted `.dis`, missing file). | Rebuild: `cd appl/lib && mk install`. (Historical audit: [LUCIA-EVALUATION.md §P0.1](history/LUCIA-EVALUATION.md); the nil check it called for has since been added.) |
| `ANTHROPIC_API_KEY not set` warning | Host env var missing | `export ANTHROPIC_API_KEY=sk-ant-…` and relaunch. |
| Voice button does nothing for 30s | `speech9p` not running, or no host audio access | Check `/mnt/speech` exists; on Linux confirm PulseAudio/PipeWire is reachable from the emulator. |
| `link typecheck` errors at startup | Stale `.dis` after a `git pull` | `./hooks/install.sh` (one-time) or `cd appl/cmd && mk install`. |
| Apps fail to launch in the presentation zone | `MAXAPPSLOTS` (48) exhausted | Close app tabs or restart Lucia. Background: [LUCIA-EVALUATION.md §P0.2](history/LUCIA-EVALUATION.md) (historical audit). |
| Header shows no activity label | `nslistener` isn't seeing `status`/`label` events | Confirm `luciuisrv` is running: `ps | grep luciuisrv`. |

## See also

- [USER-MANUAL.md](USER-MANUAL.md) — namespace and host-integration basics.
- [VELTRO.md](VELTRO.md) — the agent system that drives Lucia.
- [XENITH.md](XENITH.md) — the AI-native text environment used inside the presentation zone.
- [LUCIA-EVALUATION.md](history/LUCIA-EVALUATION.md) — production-readiness audit (P0/P1/P2 issues).
- [DIALOGUE-TILES.md](DIALOGUE-TILES.md) — interactive dialogue/form tile reference.
- [appl/veltro/SECURITY.md](../appl/veltro/SECURITY.md) — namespace isolation model.
