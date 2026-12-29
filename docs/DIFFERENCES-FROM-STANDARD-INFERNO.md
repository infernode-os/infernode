# Differences Between InferNode and Standard Inferno®

**Purpose:** Document how InferNode differs from canonical Inferno® OS

**Reference:** https://github.com/inferno-os/inferno-os (standard Inferno®).
This repository is a fork of it and contains all of its history up to
`c7ebd2813` (13 August 2025), the last upstream commit here. **Compare with
that commit** to see what InferNode has changed. The history begins with
`46439007c` ("20060303-partial"), the first import, nineteen years older.

The working files are not all from August 2025. The migration commit
`e3914b1c7` (21 January 2026) copied in a tree whose version stamp is 28
September 2012, over the fork. In `appl`, `module`, `lib9`, `libinterp`,
`emu/port`, `libdraw`, `limbo` and `man`, 499 of the files it left had been
changed upstream since 2006: 301 of them were still the 2025 version after it,
75 were back at the 2006 one, and 123 were neither. Upstream fixes lost that
way are being restored one at a time.

## High-Level Differences

**Standard Inferno®:**
- 32-bit hosted emulator and native kernels for the hardware of its time
- Tk/wm graphical environment, Acme, Charon and demo applications
- A one-line `lib/sh/profile`; the user sets up the namespace

**InferNode:**
- 64-bit hosted emulator on macOS, Linux and Windows, plus Android and iOS
  builds
- JIT compilers for AMD64, ARM64 and RISC-V (`libinterp/comp-amd64.c`,
  `comp-arm64.c`, `comp-riscv64.c`), alongside upstream's 32-bit ones
- Native (bare-metal) kernels for AArch64 and RISC-V boards in `os/`
- An SDL3 graphics backend and a new desktop, Lucia; Tk remains the GUI
  toolkit
- Veltro AI agents and an LLM service exposed as a 9P filesystem
- An opinionated login profile that mounts the host filesystem, a durable
  user overlay, secstore, factotum and the LLM service

## Directory Structure Differences

### Present upstream, absent here

**Application categories:** `appl/collab/`, `appl/demo/`,
`appl/ebook/`, `appl/spree/`, `appl/tiny/`

**Libraries:** `libprefab/`, `libfreetype/`, `liblogfs/`, `libnandfs/`,
`libdynld/`

### Present in both

- `appl/cmd/`, `appl/lib/`, `appl/acme/`, `appl/wm/`, `appl/charon/`,
  `appl/grid/`, `appl/math/`, `appl/svc/`
- `emu/`, `lib9/`, `libbio/`, `libdraw/`, `libmemdraw/`, `libmemlayer/`,
  `libinterp/`, `libkeyring/`, `libsec/`, `libmp/`, `libmath/`, `libtk/`
- `limbo/`, `module/`, `fonts/`, `icons/`, `locale/`, `services/`

### Added in InferNode

- `appl/veltro/` — Veltro AI agent system
- `appl/xenith/` — Xenith text environment (Acme fork)
- `appl/matrix/` — Matrix compositional module runtime
- `os/` — upstream has native kernels too, for other machines (`os/pc`,
  `os/sa1110`, `os/mpc` and more, not here). Added: `os/arm64` and `os/riscv64` (architecture),
  `os/port` (portable kernel), boards `os/bcm2837` (Raspberry Pi 3B+),
  `os/bcm2711` (Pi 4B), `os/bcm2712` (Pi 5), `os/virt` and `os/riscvvirt`
  (QEMU), `os/mpfs`
  (PolarFire SoC). See [BAREMETAL.md](BAREMETAL.md).
- `emu/Android/`, `emu/iOS/` — mobile platform glue
- `formal-verification/` — TLA+, SPIN and CBMC models
- `docs/`, `tests/` — documentation and the test suites

Upstream also tracks compiled bytecode in `dis/`. Here `dis/` is a
build product and is not tracked; see [QUICKSTART.md](../QUICKSTART.md).

Moved: MPEG decoding is in `appl/mpeg/`, upstream's in `appl/wm/mpeg/`.

## lib/sh/profile

**Standard Inferno®:** one line, `# emu sh initialisation here`.

**InferNode:** about 600 lines. On macOS, Linux and Windows it:
- mounts the host filesystem at `/n/local` with `trfs` and sets `home` to the
  host home directory;
- union-binds the durable overlay in `~/.infernode` over `/usr`, `/lib/ndb`,
  `/lib/veltro` and `/tmp` (see [PERSISTENCE.md](PERSISTENCE.md));
- starts `secstored` and `factotum`, and provisions API keys;
- starts `llmsrv` at `/mnt/llm`, or mounts a remote one, from `/lib/ndb/llm`;
- starts `speech9p`.

Scripts written for standard Inferno® run, but may find `/n/local`, `/mnt/llm`
and the overlay already in place.

## Utilities

`appl/cmd/` has 237 `.b` files at its top level (more in subdirectories),
against 159 upstream. Additions include `llmsrv`, `lucifer` and
its zone programs, `mail9p`, `auditfs` and `nsaudit`.

## Graphics

**Standard Inferno®:** Tk and wm on platform-specific display backends.

**InferNode:**
- SDL3 backend (`emu/port/draw-sdl3.c`) on macOS, Linux and Windows, and on
  Android and iOS
- Lucia, the three-zone desktop (`appl/cmd/lucifer.b`, booted by
  `sh -l /lib/lucifer/boot.sh`); see [LUCIA.md](LUCIA.md)
- Tk is the toolkit for GUI applications
- A headless build with no display, for servers and embedded use

## Cryptography

InferNode adds Ed25519 signatures (`libkeyring/ed25519alg.c`) and post-quantum
algorithms (ML-KEM, ML-DSA and SLH-DSA in `libsec/`, with keyring support in
`libkeyring/`). See
[CRYPTO-MODERNIZATION.md](CRYPTO-MODERNIZATION.md).

Several of the changes are on the wire, and **an InferNode node cannot make an
encrypted connection to standard Inferno®**, nor to an InferNode of release
0.12.1 or older:

- **Authentication** (`Keyring->auth`, the Station-to-Station handshake) is
  protocol version 3: Diffie-Hellman and ML-KEM-1024 together, with ML-DSA-87
  keys, the exchange signed over SHA-384. Peers of versions 1 and 2 are
  refused.
- **`ssl(3)`** offers `aes_256_gcm` (the default) and `hmac_sha384` (integrity
  alone), nothing else; `sha256`, `aes_128_cbc`, `aes_256_cbc` and the padded
  record are gone. Each direction has its own secret (`ssl(2)`'s
  `secrets`).
- **Plan 9 and 9front.** Upstream authenticated to Plan 9 with p9sk1, whose
  tickets are DES. DES is gone, and with it p9sk1, `auth9`, `oldauth` and
  `$Crypt`, `mount -9`, `Factotum->mount`, `Styxpersist`'s
  re-authentication and namespace(6)'s `import` and `mount -9`. `import -A`
  and `9export -A` use no authentication and clear text. Added: 9front's
  dp9ik, through factotum's `p9any`, for rcpu(1) and `rimport`.
- **`crypt(1)`** uses AES-256-GCM with PBKDF2-HMAC-SHA-384 and a salt per
  file, not upstream's `md5/ideacbc`.
- **Random numbers** come from NIST's HMAC_DRBG with SHA-512 (SP 800-90A) in
  the emulator and the native kernels, not upstream's generators. See
  [TLS-ENTROPY.md](TLS-ENTROPY.md).
- **CNSA 2.0** is not a mode. Node authentication and login have one form,
  ML-KEM-1024, ML-DSA-87 and AES-256-GCM; a peer of an older form is refused.
  TLS speaks what its name space holds: the directories it loads from hold CNSA 2.0's
  pieces alone as built (`/lib/sh/core` records them: SecP384r1MLKEM1024, P-384 and RSA-3072
  certificates, AES-256-GCM), and the programs that must reach other peers
  are listed exceptions (legacy(2), tls(2)).

## Build System

Both use `mk`, the same mkfile structure and the `limbo` compiler. InferNode
builds through per-platform scripts (`build-macos-*.sh`, `build-linux-*.sh`,
`build-windows-*.ps1`, `build-android-*.sh`, `build-ios-*.sh`); the native
kernels build only through `tests/host/baremetal_test.sh` and
`tests/host/baremetal_riscv64_test.sh`.

## Commands Known to Differ

### Accessing Host Files

**Standard Inferno®:**
```
; mount -ac {mntgen} /n
; trfs '#U*' /n/local
; ls /n/local
```

**InferNode:**
```
; # Already mounted by the profile
; ls $home
```
