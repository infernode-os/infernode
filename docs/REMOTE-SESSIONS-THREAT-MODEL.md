# Threat model: remote sessions (cpu, rcpu, rimport)

What this machine lends another when a program runs there on its behalf,
who might abuse it, and what each restriction is for. A restriction not
traced to a threat here should not exist; a threat here with no control
is a gap, listed as one.

Status: drafted 2026-11-25; §6.2 and §6.3 decided 2026-12-04, §6.1 open
(#1356); §7 revised 2026-12-20 for CNSA 2.0's core and its 9front
exceptions. Each claim about present
behaviour is marked **tested** (with the test) or **not tested**.

## 1. Scope

| Command | This machine is | The other machine is | What crosses |
|-|-|-|-|
| `cpu(1)` | the *viewer*: it dials and lends its devices | an InferNode *node* (`auxi/rstyxd`) | this machine's `/dev`, or the tree given with `-e` |
| `rcpu(1)` | the *client* | a 9front cpu server | rcpu's own tree at `/mnt/term` |
| `rimport(1)` | the client | a 9front file server | nothing of this machine's; it only mounts |

Out of scope: the authentication protocols themselves (keyring certificates
and devssl for `cpu`, [AUTHENTICATION.md](AUTHENTICATION.md); dp9ik and its
TLS for `rcpu`, [9FRONT.md](9FRONT.md) and
[compliance/CNSA-2.0.md](compliance/CNSA-2.0.md) §3.8); what a node protects of itself from
a caller ([REMOTE-DESKTOP.md](REMOTE-DESKTOP.md) §6, `cpu_boundary_test`);
programs on this machine (trusted, as in Plan 9; agents are confined by
their own name spaces, a separate model).

## 2. Assets on this machine

| | Asset | Why it matters |
|-|-|-|
| A1 | What other windows show | documents, mail, an agent's output, secrets on screen |
| A2 | Input meant for other programs | keystrokes, passwords among them; the pointer |
| A3 | The integrity of what the user sees and clicks | a forged dialog over a real window gets a password or a click |
| A4 | Credentials | factotum's keys, keyring certificates, secstore, the wallet |
| A5 | Files | home, the host's files through `/n/local` |
| A6 | Control of this machine | `/dev/sysctl` (halt), the host process's own stdin/stdout/stderr, devices (audio, camera), `kprint`, memory statistics |
| A7 | The snarf buffer | whatever was last copied: often a password |
| A8 | Availability | the screen, CPU and memory |

## 3. Adversaries

| | Adversary | Notes |
|-|-|-|
| E1 | On the network between the two | Handled by authentication and encryption, not here. |
| E2 | **The other machine, and whoever controls it**: its administrator, malware on it, someone with its card (a Pi in a cupboard) | The case this document is about. |
| E3 | **A program the user runs there that is hostile or compromised** (an untrusted binary, a program fed hostile input, an agent's tool) | Within a session, the same reach as E2. |
| E4 | Programs on this machine | Trusted; out of scope. |

**The premise.** Plan 9 and 9front trust the cpu server as much as the
terminal: it is your own account, usually your own machine, and their `cpu`
and `rcpu` give it the terminal's whole name space (files, factotum, the
window's devices, `/dev/screen`, rio's `wsys`). InferNode's premise is
**secure by default**: the other machine is trusted to run what it is asked
to, and is lent what that needs and no more. A node is often a smaller,
less tended, more exposed machine than the one with the screen, and its
compromise should not become this machine's. Anything broader is the
user's explicit choice (an `-e` tree, a flag), never a default.

## 4. Threats and controls

| | Threat (by E2/E3) | Assets | `cpu` today (default) | `rcpu` (#1278) |
|-|-|-|-|-|
| T1 | Read what other windows show | A1 | **Open.** `/dev/screen` copied whole; `/dev/draw` lists the viewer's clients (**tested**, two emulators, 2026-11-25) | Closed: draw scope (no `screen`, own image 0, own names) (**tested**, `drawscope_test`, `dp9ik_live_test`) |
| T2 | Draw over other windows (forge a dialog) | A3 | **Open**: the unscoped draw device and its names (not tested directly; same device as T1) | Closed: draw scope (**tested**) |
| T3 | Read keystrokes meant for other programs | A2 | **Open**: a node's read of `/dev/keyboard` got keys the viewer's user typed, competing with the window manager (**tested**) | Closed: only the session window's keys are served (**tested**, live test) |
| T4 | Inject input | A2, A3 | **Open**: `/dev/kbdin` write accepted (**tested**; what the keys reach not tested) | Closed: not served |
| T5 | Use credentials | A4 | Closed unless `-e` names them (`cpu_boundary_test`) | Closed: not served |
| T6 | Read or write files | A5 | Closed unless `-e` (`cpu_boundary_test`) | Closed except this machine's fonts, read-only (**tested**, write and remove refused). The tree's own directories are a memory file system of the session's (64K at most, gone with it): they were host directories under `/tmp`, which the far end could make writable, fill and rename (`rcpu_tree_test`) |
| T7 | Control this machine | A6 | **Open**: `halt` written to `/dev/sysctl` stopped the viewer (**tested**); writes to `/dev/hoststdout` reach the viewer's host terminal, so escape sequences too (**tested**) | Closed: not served |
| T8 | Read the snarf buffer | A7 | **Open**: read (**tested**) | **Open by design**: `dev/snarf` is served so copy and paste work, as rio serves it to 9front's rcpu |
| T9 | Exhaust the screen, CPU or memory | A8 | Not controlled | Not controlled beyond the scope's 4096 limit and one window at a time |
| T10 | Exploit a bug in what parses its messages (the draw device; on the native kernel, in the kernel) | all | Open to the extent of the bugs | Same. The warp's own were found and fixed under ASan/UBSan (#1282); `drawwarp_fuzz_test` in CI |

## 5. Not protected, by design

- What the user sends on purpose: what they type into the session's own
  window, the files they pass with `-e`, what they paste.
- The correctness of what the other machine computes or shows in its own
  window.
- Traffic analysis: who talks to whom, when, how much.
- E4: programs on this machine.

## 6. Decisions this asks for

1. **`cpu`'s default `/dev`.** T1-T4, T7 and T8 are open in a default
   session, which `REMOTE-DESKTOP.md` describes as delegating "devices, not
   credentials". Proposed: lend a node only the devices a session uses
   (the console; the draw device, scoped unless the viewer is a dedicated
   screen with nothing else on it; the pointer and keyboard only then), and
   never `sysctl`, `kbdin`, `host*`, `kprint`, `memory` or the snarf buffer
   unless the user grants them. The documented uses (whole desktop, single
   windows with `-e`) keep working.
   Open: issue #1356.
2. **`rcpu` and the 9front way.** Decided 2026-12-04: `rcpu` is a
   compatibility mode for 9front alone. It behaves as 9front users expect
   where that does not change InferNode or set a convention for it: same
   commands and flags, the profile's binds, windows, rio, DEL, the password
   asked for. It lends its own tree (§4), not 9front's whole name space, and
   offers no mode that does.
3. **T8 for `rcpu`.** Decided 2026-12-04: `dev/snarf` stays, as rio serves
   it to 9front's rcpu, so copy and paste work.

## 7. Compatibility rule

No change made for another system's sake may widen what InferNode exposes
when that system is not in use. Of the 9front work: `rcpu`, `rimport`,
`tlspsk(2)`, `rconnect(2)` and factotum's `dp9ik` do nothing unless run or
given a `dp9ik` key; the draw device's `w` message and its scopes are
reachable by every program that draws, so each is tested as such
(`drawwarp_test`, `drawwarp_fuzz_test`, `drawscope_test`).

**CNSA 2.0's core.** 9front's cryptography (dp9ik, TLS-PSK) is not among the
pieces a protocol finds: they are loaded from `/dis/lib/crypt/proto`, which
as built is empty, on every machine and from its first process; the pieces
themselves are built to a tree of their own, `/dis/legacy/crypt`
(docs/compliance/CNSA-2.0.md §3.9). Nothing is bound at boot and nothing is
run to make this so: `/lib/sh/core` is the record of it, which
security-check(8) and `crypto_state_test` read. Reaching 9front needs the
pieces, so three programs are exceptions, listed in `/lib/sh/core`; each
binds the legacy tree's directories after the core's in a name space of its
own (legacy(2): `FORKNS`, then the binds) and no other's:

| Exception | With the legacy pieces | Keeps the core |
|-|-|-|
| `rcpu` | the whole command, from its start, and the helpers serving its tree | the shell that ran it, and every other program |
| `rimport` | the process that dials and authenticates | the caller, in whose name space the tree is mounted |
| factotum's `p9any` | a helper process loading dp9ik, made when a session first asks for `p9any` or a `dp9ik` key is checked | factotum itself and its other protocols |

So the rule holds for the core too: with no 9front session, no program has
the legacy pieces bound on 9front's account. What the exceptions do with
them is what they did before the core (§4; the far end runs nothing here,
so it cannot load a piece through them).

This is a default and a record, not a barrier. The legacy pieces are files
the owner's programs can read: a program of the owner's login that sets
out to can bind them as an exception does, or load one by its path in the
legacy tree with nothing bound, and nothing makes `/dis/lib/crypt`
read-only (CNSA-2.0.md §3.10, §3.11). A confined program that was not
given the network has no legacy tree in its name space. security-check(8)'s
`CRYPTO-PROCS` names a process that has the pieces bound and is not a
listed exception.

Evidence: `dp9ik_live_test` against real 9front 11952 under QEMU, the
graphical half included (**tested**, 2026-12-20, 46 of 46: that run was
with the core as a cover the profile bound, which is not how the core is
made now, and no run since is recorded here); `dp9ik_core_test`
(factotum's dp9ik in the core, against scripted 9front servers); `legacy_test` (an exception has every piece, the process
beside it the core's alone); `crypto_state_test` (the exceptions held to
the code, and to the processes of a booted machine).
