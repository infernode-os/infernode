# Developer Guide: Running, Debugging, and Resetting InferNode

This guide covers running InferNode from the command line for development,
debugging, and testing. For building from source, see QUICKSTART.md. For
the testing framework, see the Testing System section in CLAUDE.md.

## Running from the Command Line

### Minimal Startup (Interpreter Only, No GUI)

```sh
cd infernode
./emu/MacOSX/o.emu -r. sh -l
```

This starts the Inferno shell with your profile loaded (`-l`). You get a
text console — no GUI, no agent, no LLM.

### Full GUI Startup

```sh
cd infernode/emu/MacOSX
./o.emu -c1 -pheap=1024m -pmain=1024m -pimage=1024m -r../.. \
  sh -l /lib/lucifer/boot.sh
```

`lib/lucifer/boot.sh` is the entry every launcher names, the app bundle
included. It runs the session, `lib/sh/session` (the login screen, the
services every interface uses, the interface chosen); the Assistant is
`lib/lucifer/start.sh` and the Desktop `wm/wm` with `lib/wm/desktop.sh`.
Read them to see or modify each step; the table below summarises them.

### Breaking Down the Command

**Emulator flags:**

| Flag | Purpose |
|------|---------|
| `-c1` | Enable JIT compilation (ARM64, AMD64 or RISC-V). Use `-c0` for interpreter only. |
| `-pheap=1024m` | Heap pool size (memory for Limbo allocations) |
| `-pmain=1024m` | Main pool size (memory for kernel data structures) |
| `-pimage=1024m` | Image pool size (memory for draw images/GUI) |
| `-r../..` | Inferno root directory. Points to the project checkout. The path is concatenated directly to `-r` with no space. |
| `-L` | (Optional, not in the command above.) Strict linking: refuse to link a module that has no type digests, rather than fall back to the 32-bit signatures. A running system is made strict by `echo 1 > /dev/strictlink`, which cannot be undone. See dis(6). |

**Boot sequence (`lib/sh/session`, then `lib/lucifer/start.sh`):**

The `-l` flag loads `lib/sh/profile` which sets up networking, the host
filesystem mount (`trfs`), the `~/.infernode` writable overlay, secstored,
and factotum. Then `boot.sh` runs, in order:

| Step | Command | Purpose |
|------|---------|---------|
| 1 | `wm/logon` | Login screen. Creates secstore account on first run, unlocks and loads keys on subsequent runs. Blocks until the user enters their password. |
| 2 | `run /lib/lucifer/llmsrv.sh` (a board only) | Starts the LLM service from `/lib/ndb/llm`: a local `llmsrv` at `/mnt/llm`, or a remote `/mnt/llm` mounted over 9P. Elsewhere the login profile has started it, once. |
| 3 | `wallet9p &` | Cryptocurrency wallet 9P server. Mounts at `/mnt/wallet`; enforces budget and approval policy on all payments. |
| 3a | `msg9p &` | Message layer at `/mnt/msg`; registers the sms source, and email when `/lib/veltro/sources/email.conf` exists. |
| 4 | `luciuisrv` | UI 9P server. Creates the `/mnt/ui` namespace that lucifer, lucipres, luciconv, and lucibridge all communicate through. This is the hub. |
| 5 | `echo activity create Main > /mnt/ui/ctl` | Creates the default "Main" activity (task/conversation). |
| 6 | `tools9p -v -m /tool -b ... -p ...` | Veltro tool server. `-b` lists built-in tool modules. `-p` lists tools available to the agent as "passive" (invocable). Mounts at `/tool`. |
| 7 | `lucibridge -a 0 -v -s >[2] /tmp/lucibridge.log &` | Agent bridge. Connects the conversation zone to the LLM. `-a 0` targets activity 0, `-v` verbose, `-s` enables speech. |
| 8 | `echo 'create id=tasks ...' > /mnt/ui/...` | Creates the Tasks taskboard tab in the presentation zone. |
| 8a | `plumber /lib/lucifer/plumbing &` | Routes file-opens to the presentation view (skipped when `$noplumber` is 1). |
| 9 | `lucifer` | Main GUI. Blocks until the user exits. When lucifer returns, emu shuts down. |

**Important:** Commands are separated by `;` not `&&`. The Inferno shell
is rc-style and does not support `&&` or `||` operators.

### Capturing Logs

The app bundle suppresses stderr. To see diagnostic output:

```sh
/path/to/InferNode.app/Contents/MacOS/InferNode 2>/tmp/infernode.log
```

Or from a dev checkout:

```sh
cd infernode/emu/MacOSX
./o.emu -c1 -pheap=1024m -pmain=1024m -pimage=1024m -r../.. \
  sh -l /lib/lucifer/boot.sh 2>/tmp/infernode.log
```

Key log messages to look for:

| Message | Meaning |
|---------|---------|
| `logon: loaded N keys from secstore` | Secstore unlocked successfully, N keys restored |
| `logon: secstore has no factotum file` | No saved keys (first run or read failure) |
| `factotum: secstore configured` | Save-back to secstore is active |
| `lucibridge: ready — activity N, session S, ...` | Agent is connected and waiting for input (`-v` only; boot.sh sends lucibridge's stderr to `/tmp/lucibridge.log`) |
| `lucibridge: llm configured but not ready` | LLM service failed to start |
| `tools9p: warning: cannot load tool X` | A tool's .dis file is missing (rebuild needed) |

### Running Without the Agent

To test the GUI without Veltro/LLM (useful for UI work):

```sh
cd infernode/emu/MacOSX
./o.emu -c1 -pheap=1024m -pmain=1024m -pimage=1024m -r../.. \
  sh -l -c "wm/logon; luciuisrv; echo activity create Main > /mnt/ui/ctl; sleep 1; lucifer"
```

This starts logon, the UI server, and lucifer — but no llmsrv, no
lucibridge, no tools9p. The conversation zone will be empty.

## The ~/.infernode Directory

InferNode stores all user data in `~/.infernode`, separate from the
read-only emu root (whether that's an app bundle or a dev checkout).
The profile creates this directory on first run and bind-mounts its
subdirectories over the corresponding paths in the Inferno namespace.

### Directory Structure

```
~/.infernode/
  usr/                       # ALL of /usr — every user home, durable
    inferno/                 #   default account, seeded from the shipped
                             #   skeleton on first run (namespace, lib/*,
                             #   charon/config; secstore/, tmp/, keyring/)
    <name>/                  #   accounts created later (newuser(8))
  lib/ndb/                   # LLM config (lib/ndb/llm — git-ignored;
                             #   tracked template is lib/ndb/llm.example)
  lib/lucifer/theme/         # GUI theme (current)
  lib/veltro/                # Agent state (welcome_shown, tour_offered, meta.txt)
  lib/veltro-agents/         # Task agent prompts
  lib/veltro-keys/           # Legacy plaintext API keys: imported into
                             #   factotum (saved to secstore) at login, not
                             #   bound into the name space; delete them once
                             #   secstore holds the keys (INFR-347)
  tmp/                       # Session temp files
```

The audit chain, its venti content store, and the log of snapshots live
under `/usr/inferno` and are therefore durable with no special-casing;
the snapshots' own store is `venti/`, beside `usr/`. See
`docs/PERSISTENCE.md` for the design and its historical grounding.

### How It Works

The profile (`lib/sh/profile`) uses `bind -bc` to overlay `~/.infernode`
directories onto the corresponding Inferno paths — `/usr` is bound whole:

```
bind -bc ~/.infernode/usr       /usr
bind -bc ~/.infernode/lib/ndb   /lib/ndb
bind -bc ~/.infernode/lib/veltro /lib/veltro
...
```

The `-bc` flags mean: **b**efore (overlay takes priority over the
original) and **c**reate (new files go to the overlay, not the original).
This means writes always go to `~/.infernode` while reads fall through
to the emu root for defaults.

### Why It Exists

Without the overlay, user data would be written into the emu root.
In an app bundle, the emu root is inside the signed `.app` — read-only.
Even in a dev checkout, mixing user data with source code is messy.
The overlay keeps the emu root clean and user state portable.

## Resetting

### Reset the Guided Tour

The tour is offered once per installation. To see it again:

```sh
rm ~/.infernode/lib/veltro/tour_offered
```

On next launch, Veltro will offer the guided tour again.

### Reset the Welcome Message

```sh
rm ~/.infernode/lib/veltro/welcome_shown
```

### Full Reset (Start Fresh)

**WARNING: This deletes your secstore password, all saved API keys,
LLM configuration, theme, and agent state. You will need to set up
everything from scratch on next launch.**

```sh
rm -rf ~/.infernode
```

On next launch, the profile detects the missing directory, recreates
it, seeds defaults, and the login screen shows the first-run setup.

### Reset Only Secstore (Keep Config)

To clear saved keys without wiping everything:

```sh
rm -rf ~/.infernode/usr/inferno/secstore
```

On next launch, logon will show the first-run password setup.

## Debugging Common Issues

### "Launching..." Stuck on App Tab

The app's .dis file may be stale (compiled against an old module
interface). Rebuild:

```sh
export ROOT=$PWD PATH=$PWD/MacOSX/arm64/bin:$PATH
cd appl/cmd && mk install    # or the specific directory
```

### Blank Conversation Zone / "LLM configured but not ready"

llmsrv failed to start. Common causes:

- **No API key:** Add one via Keyring, or set `ANTHROPIC_API_KEY` env var
- **Wrong backend:** Check `~/.infernode/lib/ndb/llm` — `backend=openai`
  needs a URL like `http://127.0.0.1:11434/v1` (not `localhost`)
- **Model doesn't support tools:** Use a tool-capable model (llama3.2,
  qwen2.5, mistral) — llama2 does not support tools and returns empty

### Login Asks for Password Setup Again

The secstore overlay may not have loaded. Check:

```sh
ls ~/.infernode/usr/inferno/secstore/$(whoami)/PAK
```

If PAK exists, it's a trfs timing issue (see boot.sh warmup). If it
doesn't exist, secstore wasn't saved — you'll need to set up again.

### "link typecheck" Errors

A `.dis` file was compiled against an old `.m` interface. Rebuild
the affected directory:

```sh
export ROOT=$PWD PATH=$PWD/MacOSX/arm64/bin:$PATH
cd appl/xenith && mk install    # if xenith modules changed
cd appl/cmd && mk install       # if cmd modules changed
```

See the "Stale bytecode problem" section in CLAUDE.md for details.

### Tests Fail With "cannot load testing module"

The testing framework .dis is missing or stale:

```sh
export ROOT=$PWD PATH=$PWD/MacOSX/arm64/bin:$PATH
cd appl/lib && mk testing.dis
cd tests && mk install
```

## Environment Variables

| Variable | Purpose |
|----------|---------|
| `ANTHROPIC_API_KEY` | API key fallback (used if not in secstore) |
| `SECSTORE_PASSWORD` | Headless mode: auto-unlock secstore without login screen |
| `OLLAMA_HOST` | Not used by InferNode — configure via Settings or `lib/ndb/llm` |
| `HTTPS_PROXY` / `https_proxy` | HTTP proxy for the LLM API connections (`http://[user:pass@]host[:port]`): llmclient opens its TLS connections through it with CONNECT. Copied into Inferno's environment at login on macOS and Linux; on Windows set `https_proxy` in Inferno |
| `NO_PROXY` / `no_proxy` | Hosts reached directly, not through the proxy: names, domains (covering their subdomains), or `*`. Plain-HTTP backends such as a local Ollama never use the proxy |

## Platform Notes

### macOS (Apple Silicon)

- Emulator binary: `emu/MacOSX/o.emu` (or `InferNode.app/Contents/MacOS/emu`)
- Native tools: `MacOSX/arm64/bin/mk`, `MacOSX/arm64/bin/limbo`
- JIT: ARM64 JIT with `-c1`

### macOS (Intel)

- Same build scripts; they select `amd64` from `uname -m`
- Native tools: `MacOSX/amd64/bin/mk`, `MacOSX/amd64/bin/limbo`
- JIT: AMD64 JIT with `-c1`

### Linux (AMD64)

- Build: `./build-linux-amd64.sh`
- Emulator binary: `emu/Linux/o.emu`
- Native tools: `Linux/amd64/bin/mk`, `Linux/amd64/bin/limbo`
- JIT: AMD64 JIT with `-c1`

### Linux (ARM64, e.g. NVIDIA Jetson)

- Build: `./build-linux-arm64.sh`
- Native tools: `Linux/arm64/bin/mk`, `Linux/arm64/bin/limbo`
- JIT: ARM64 JIT with `-c1`

### Linux (RISC-V, RV64GC)

- Build: `./build-linux-riscv64.sh` (headless only; native or cross-compiled)
- Native tools: `Linux/riscv64/bin/mk`, `Linux/riscv64/bin/limbo`
- JIT: RISC-V JIT with `-c1`
