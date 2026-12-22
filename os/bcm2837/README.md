# Bare-metal BCM2837 (Raspberry Pi 3B+) port

> **This file is the engineering journal** — every decision and
> measurement, in the order they happened. To *run* the system, or to find
> what a file on the card or a word on the command line does, start with
> [docs/BAREMETAL.md](../../docs/BAREMETAL.md); for what a new board must
> supply, [docs/BAREMETAL-BOARD-INTERFACE.md](../../docs/BAREMETAL-BOARD-INTERFACE.md).

Tracked as **INFR-404**. This is InferNode running *native* — as the
firmware on the board, with no host OS underneath — rather than *hosted*,
which is what everything under `emu/` does.

Status, 2026-09-05: **it is a machine.** A Pi 3B+ boots this kernel from
its SD card to a Tk login screen on HDMI, with a USB keyboard and
mouse, wired Ethernet configured by DHCP, a writable `/usr` on the
card, secstore-backed keys, and the Lucia desktop — and a shell on
the serial console the whole time. All four cores schedule. The Dis JIT
runs on the A53 at 27× the interpreter with bit-identical results.
Everything below has been exercised on the board, not only in QEMU,
except where a section says otherwise.

Working, in the kernel (`os/bcm2837/devtab.c` holds the device table):

- boot, EL2 → EL1, MMU with caches on, all four cores up, exception
  vectors with a register dump on fault, the ARM generic timer, device
  interrupts through the VideoCore controller
- `xalloc`, the pool allocator, Blocks; the scheduler with per-process
  preemption guards; the namespace, channels, mounts (`#M`), process
  groups, `#p`, `#|`, `#e`, `#s`
- the Dis VM and the **JIT**; a sign-extension fix that makes a Limbo
  `int` 32 bits on a 64-bit word (both JITs and the interpreter)
- **`os/ip`** (`#I`): the full stack, ARP, ICMP, TCP, UDP, routing
- **USB**: `#u`, the DWC OTG host stack with split transactions,
  single-shot bulk transfers, hot-plug and unplug
- **`#l`**: the Ethernet data path in the kernel (~2.6 MB/s in, ~4 MB/s
  out), bound to endpoints a Limbo driver has set up
- the SD card as a file (`#S`), the running kernel image as a file
  (`#B/bootimage`), microsecond timing (`#x`), GPIO pins as files
  (`#G`), the framebuffer console (`fbcons`), the draw device (`#i`),
  the pointer (`#m`), the keyboard on `/dev/keyboard`, SSL (`#D`), a
  hardware-fed entropy pool, a tick-driven sampling profiler
- **tryboot**: A/B kernels through the firmware's one-shot flag — a
  candidate is installed under its own name, booted once under a boot
  watchdog, and promoted from its own shell (see "Working on the board
  without moving the card"; the firmware handshake itself is still to
  be proved on the board)

Working, in Limbo on top (`os/init/`, plus the card): `osinit` — the USB
bus walk, the hub watcher, the SD mount, the rootpath policy, `/usr`;
`etherusb` (RNDIS for QEMU, LAN78xx with PHY autonegotiation for the
board, DHCP, and the `#l` handoff); `kbdusb`, `mouseusb`; `dossrv` on
FAT32 with the fixes the card demanded; `auth/secstored`; `wm/logon` as
a Tk form; `luciuisrv` and `lucifer`.

Not done, in one line each; the detail and the order are in "Next" at
the end of this file:

- every process is still the host owner. The desktop's namespace no
  longer holds the raw card, the pins or `/dev/sysctl`, but a non-eve
  user for the desktop and agents is not done
- the tryboot firmware handshake and the watchdog countdown are proved
  against QEMU's model only, which has neither; the board has not yet
  run them
- the harness types the boot script's namespace lines into a shell
  and tests dossrv on the host, but does not boot a populated card
  through rootpath, logon and secstore under QEMU's `raspi3b`. CI
  (`.github/workflows/baremetal.yml`) runs the harness. (The `virt` half of the
  harness does boot one, built by `tools/mkcard.py`, through rootpath to
  the Lucia desktop -- with `skiplogon`, so logon and secstore are
  still unexercised anywhere but the board. See `os/virt/README.md`.
  The same card has since been booted BY HAND under `raspi3b` with this
  kernel, to the same desktop at 640x480 -- the command is in
  `docs/BAREMETAL.md` -- so what is missing here is the check, not the
  ability.)
- the fixes of 2026-09-05 (below) have run under QEMU only; none has
  been on the board
- WiFi: on the board it joins, keys and re-joins after a drop (see
  "Stock taken 2026-09-13" under "Next"); a boot flake on first
  association (~50%) is unexplained. No build machine has
  a radio and QEMU models none, so everything above the firmware upload
  is untested outside a board. The scan does return 5 GHz networks
  (the board saw channels 126 and 134 in a real room) even though the
  escan request names only the fourteen 2.4 GHz chanspecs, so the
  firmware is sweeping more than it is asked to; joining one is a
  different matter, because the join verb bounds a channel at 16
- USB storage on this board: `diskusb` runs only on xHCI machines so
  far, and a Pi 3 enumerates a USB disk and leaves it alone
  (docs/BAREMETAL.md, section 8). Touch (`#T`) and audio (`#A`) are in
  `devtab.c`; the Pi 4 is `os/bcm2711` (its own README)

Regression-tested by `tests/host/baremetal_test.sh`, which builds the
port, boots it under QEMU's `raspi3b`, and asserts on the result —
pulling the framebuffer back through QMP, hot-plugging USB devices,
round-tripping TCP through the emulated network, and comparing the
served kernel image with the file it booted. 260 checks. A second
QEMU machine, `virt`, shares this kernel (`os/virt`): it forced the
`os/arm64` split in August, left the tree, and came back in September
with virtio drivers for a disk, a network card, a screen and input,
which `raspi3b` cannot offer. The same script runs both;
`BAREMETAL_PLATFORMS=bcm2837` or `=virt` runs one.

## Why `os/` and not `emu/<Platform>`

`emu/port` plus `emu/<Platform>` *is* the host-OS shim — the layer that
maps Inferno's needs onto POSIX (or Win32). A bare-metal port doesn't add
another platform to that layer, it replaces it. The kernel here links
against the shared, host-independent parts of the tree (`libinterp`
including the existing AArch64 JIT in `comp-arm64.c`, `libsec`, `libmath`)
but not against emu's POSIX layer.

This mirrors upstream Inferno, which kept native ports under `os/`
(`os/pc`, `os/bcm`, …) separate from `emu/`. The directory is named for
the SoC rather than the board so that a later BCM2711 (Pi 4) port sits
alongside it, and so CM3+/Zero 2 W — same silicon — can share it.

### `os/arm64`, and what is left here

Everything an AArch64 board shares now lives in `os/arm64`: the boot
stub, exception vectors, trap decoding, `spl`, the device-tree parser,
the portable probes and `kmain` itself. `os/bcm2837` keeps only what is
genuinely this SoC — the memory map, PL011 wiring, VideoCore mailbox,
GPIO, framebuffer, the system timer and the MMU map — plus `board.c`,
the hooks `../arm64/fns.h` declares, and `devtab.c`, the list of devices
this board's kernel includes.

That split was forced by a second QEMU machine (`virt`) that shared the
kernel for a while, and it is the honest place for the line: with one
board, "shared" and "BCM2837" were indistinguishable, and `main.c` had
grown to 1700 lines of mostly board-independent bring-up checks. The
`virt` port was out of the tree from late August to mid September, and
the line it drew held; when it came back (`os/virt`) it moved the line
a little further. `os/bcm2837` has the drivers that are this SoC's —
`usbdwc`, `emmc`/`sdhost`/`sdmmc`, `devgpio`, `random`, `serialboot` —
while `devsd` (now `os/port`) and `fbcons`/`screen` (now `os/arm64`)
turned out to serve a virtio disk and a QEMU framebuffer without a line
changed, which is what not being this SoC's looks like. Four lines of
`kmain` that WERE this SoC's became hooks; `os/virt/README.md`, "What
the second board showed", lists them. A further board hook should still
be read as an argument for moving code into `os/arm64`, not for
widening the interface.

### `os/bcm`, and what is left here now

A third machine, the Raspberry Pi 4 (`os/bcm2711`), moved the line
again, and this time most of this directory crossed it. Sorted by what
each file IS, 57% of `os/bcm2837` was Broadcom/VideoCore silicon that
the BCM2711 has unchanged at a different address -- mailbox, both UARTs,
DMA, both SD controllers, the DWC2 host controller, PWM audio, GPIO,
the touch buffer -- and another 21% was the CYW43455 radio, which is a
chip on the board rather than in the SoC but is on the Pi 4's board too.
Those files are in `os/bcm` now, compiled into each board's kernel
against that board's `io.h`. It is upstream Inferno's arrangement:
`os/sa1110` beside `os/ipaq1110` and `os/cerf1110`.

What stays here is what is genuinely this SoC's and this board's: the
interrupt controller (`intr.c`), the timer's routing (`clock.c`), the
BCM2835 random-number generator, the device table, and the serial
loader, whose link address and UART are this board's. `board.c` and
`mmu.c` were expected to stay and did not: when the Pi 4's came to be
written, the only thing in `board.c`'s eleven hundred lines that named
this board was its banner string, and the only thing in `mmu.c` was how
many gigabytes to map. Both are in `os/bcm`, with those two facts left
behind in `io.h` and `mem.h`. `io.h` is eighty
lines -- the peripheral window, the local-interrupt block, the interrupt
numbers -- followed by an include of the family's register layouts.

The file moves changed no code. **This journal still says
`os/bcm2837/usbdwc.c` and the like wherever it tells the story of a
file that has since moved**; the paths were rewritten mechanically, and
the history is the same history.

## Why the Pi 3B+

- InferNode is 64-bit only, which rules out the Pi 1 and Pi Zero
  (BCM2835, 32-bit ARMv6 — no AArch64 mode at all).
- BCM283x has the best bare-metal documentation of any 64-bit-capable Pi:
  a public peripheral datasheet and a large body of reference material.
- Wired Ethernet and a GPIO UART make first bring-up tractable. The
  Zero 2 W is USB-OTG only; the Pi 4 adds xHCI USB3, PCIe and a GENET
  MAC; the Pi 5 puts most I/O behind the RP1 southbridge, which has no
  public register-level documentation.
- `libinterp/comp-arm64.c` already targets AArch64 for the macOS and
  Linux/Jetson hosted builds, so the JIT is reused unchanged.

## Building

The kernel is built by `tests/host/baremetal_test.sh`, and that is the
only supported way to build it.

That is deliberate rather than lazy. The build has to compile `os/port`,
`os/ip`, `libinterp`, this board's drivers and a root filesystem, link
them against a machine-specific `ld.lld`, generate `runt.h` and
`sysmod.h` with the Limbo compiler, and compile the Limbo that goes into
the image -- and the harness already does all of it, in the right
order, with the two warnings that catch Plan 9 dialect errors escalated
to errors. A second copy of that in a script would drift from the one
that is actually exercised.

    BAREMETAL_BUILD_DIR=/tmp/bm ./tests/host/baremetal_test.sh

leaves the artefacts in `/tmp/bm`:

    bcm2837-kernel.img     the image -- infernode8.img on a card set up as
                           below (kernel8.img is only the firmware's
                           default name, for a card with no kernel= line)
    bcm2837-kernel.elf     the same thing unflattened, for addr2line
    bcm2837-nojit.img      the same kernel with -DCFLAG=0, for the
                           JIT comparison
    cc.log                 every compiler and linker diagnostic

Building through the test harness also means the image is never written
unless it passed, which matters more when the target is a board than
when it is QEMU: `build_kernel()` deletes the output before it starts,
so a compile error cannot leave the previous kernel sitting there
looking current. That has caught three separate rounds of confident
wrong measurements on this branch.

Toolchain, all present on a normal macOS dev box with no `brew install`:

- **Compiler**: Apple clang via `--target=aarch64-elf`. It emits real
  ELF AArch64 objects; no GNU cross-gcc is needed.
- **Linker**: `ld.lld`. Xcode ships none and Homebrew's `llvm` formula
  omits it, so the rustup toolchain's copy is usually the only
  ELF-capable linker on the machine. The harness finds it.
- **objcopy**: Homebrew `llvm`'s `llvm-objcopy`, to flatten the ELF
  into the raw image the Pi boot ROM expects.

If any of those is missing the harness SKIPS rather than fails, so a
clean run with no output about the kernel means the toolchain was not
found, not that everything passed.

## Running under QEMU

QEMU's `raspi3b` machine model is the BCM2837, and is the primary
development target:

```sh
qemu-system-aarch64 -M raspi3b -kernel kernel8.img -display none -serial null -serial stdio
```

Two `-serial`s: `raspi3b` gives the first to the PL011 and the second
to the AUX mini-UART, and the console is on the mini-UART (see "The
console is on the mini-UART"). With a single `-serial stdio` the boot
appears to hang -- the output is going to a UART nothing is listening
to. QEMU 6.2 (Ubuntu 22.04's) does not pass `-append` to this machine
and fails seven harness checks for that reason alone; 9.2 does.

Expected output:

```
InferNode bare-metal (BCM2837 / Raspberry Pi 3B+)
  exception level: EL1
  midr_el1:        0x00000000410fd034
  mpidr_el1:       0x0000000080000000
  console:         mini-UART (UART1), polled; core clock 350000000 Hz, 115200 baud
```

(350MHz is what QEMU's firmware model reports for the core clock; a
board with `enable_uart=1` reports 250000000.)

### Debugging

`-s -S` starts a GDB stub on `:1234` with the CPU halted before the first
instruction — the only way to debug early boot, MMU and exception-vector
code, which runs before any console exists.

```sh
qemu-system-aarch64 -M raspi3b -kernel kernel8.img -display none -serial null -serial stdio -s -S
```

Then, since macOS ships `lldb` rather than `gdb`:

```sh
lldb kernel8.elf -o 'gdb-remote 1234' -o 'breakpoint set --name kmain' -o continue
```

This gives symbolic breakpoints and backtraces that walk from C back into
the assembly boot stub.

## QEMU vs real hardware

QEMU is the fast loop, but it is not the truth. Known divergences:

- **Entry PC.** QEMU starts the CPU at `0x0` behind a small firmware shim
  that branches to the load address; real hardware enters at the load
  address directly. Boot code must not assume its own entry PC.
- **Caches.** QEMU's TCG does not model split I/D caches. Code that omits
  instruction-cache maintenance after writing instructions
  (`DC CVAU` / `IC IVAU` / `DSB` / `ISB`) runs fine here and fails on
  silicon. This matters specifically for the Dis JIT, which writes code at
  runtime — JIT bring-up must be validated on the board, not just here.
- **Peripherals.** SD/EMMC timing, USB and the VideoCore mailbox
  framebuffer are modelled loosely or not at all.
- **The watchdog.** QEMU's `hw/misc/bcm2835_powermgt.c` stores
  `PM_WDOG` and never counts it down; a write to `PM_RSTC` with the
  full-reset `WRCFG` resets the machine *immediately*, whatever the
  count. So under QEMU, arming the boot watchdog is the reset — which
  is how the harness proves the arming write reaches the block with
  the right password and bits, and why the countdown, the reload from
  the clock tick and the disarm can only be watched on the board. The
  property mailbox likewise acknowledges every tag, known or not, so
  the firmware's answer to `SET_REBOOT_FLAGS` means nothing here.
  `PM_RSTS` reads its reset value `0x1000` after every QEMU reset; on
  the board it carries the reset cause.

Real-hardware bring-up needs a USB-serial cable on GPIO 14/15 (the
console is mirrored to the display once `fbcons` is up, but that is
some way into boot) and a FAT32 SD card carrying the
Broadcom firmware blobs (`bootcode.bin`, `start.elf`, `fixup.dat`) plus
the kernel and the `config.txt` under "Working on the board without
moving the card" below — the one recipe in this file.

## Prior art, and where the driver code will actually come from

An earlier version of this section said the Pi prior art was
"reference only, not a code source", on the grounds that it carried no
license marker. A line-level provenance study (INFR-404) showed that
reasoning was wrong twice over, and the correction matters because it
changes where the networking work comes from.

**The prior art is overwhelmingly Plan 9.** Diffing
`yshurik/inferno-rpi`'s `os/rpi/*` against Plan 9 4th edition
`sys/src/9/bcm/*` puts 6003 of 8056 lines at a verbatim match — 74.5%
overall, and higher on precisely the pieces worth having:

| file | match vs Plan 9 4e |
|---|---|
| `devusb.c` | 99.8% verbatim |
| `dwcotg.h` | 99.8% verbatim |
| `dma.c` | 98.2% verbatim |
| `usbdwc.c` | 96.9% |
| `emmc.c` | 96.3% |
| `etherusb.c` | 95.7% |

What is genuinely original to that port is the Inferno kernel glue —
`main.c`, `trap.c`, `mmu.c`, `dat.h`, `fns.h` — which is exactly what
`os/arm64` and `os/bcm2837` already implement for AArch64. **The one
part that would need permission is the one part we do not need.**

**So the licensing question is moot, and the source is upstream.** Nokia
transferred Plan 9 copyright to the Plan 9 Foundation in 2021, which
relicensed editions 1–4 under MIT, and this tree's `LICENSE` already
credits the Plan 9 Foundation. Driver code should be taken from Plan 9
4e or 9front and cited as such — not routed through a third-party fork.

Worth stating plainly since it came up: **no license file does not mean
public domain.** Copyright is automatic under Berne, and GitHub's terms
grant other users only the right to fork *on GitHub*, not to vendor
into an MIT release tarball.

**It was also more complete than "a bring-up checklist" implied.** That
port had a working DWC OTG host stack, USB Ethernet, EMMC and devusb —
roughly 2,400 lines of working USB and networking. It lacked WiFi, not
Ethernet.

### What this means for networking here

The 3B+'s wired NIC is a LAN7515 behind USB, so a DWC2 host stack gates
Ethernet *and* WiFi. That is no longer "write a USB stack": it is
porting ~2,400 lines of MIT, same-silicon (BCM2835 and BCM2837 share the
Synopsys DWC OTG core), same-idiom C to 64-bit — and the LP64 decision
recorded elsewhere in this tree means upstream's "ulong holds a pointer"
convention is correct by construction rather than broken.

9front moved USB to userspace (`nusb`), so its kernel has no
`etherusb.c`. For a bare-metal Inferno kernel the cleaner base is Plan 9
4e's **in-kernel** `usbdwc.c` + `devusb.c` + `etherusb.c`, then adding a
`lan78xx` entry to `etherusb.c`'s driver-family table — it already
dispatches cdc/asix/smsc through exactly that mechanism, so the 3B+ NIC
is an addition rather than a rewrite. **That last step is no longer the
plan** — see "Decision: device protocols live outside the kernel,
mechanism inside" below. `usbdwc.c` and `devusb.c` were imported;
`etherusb.c` will not be, because it is an in-kernel `Ether` driver and
that layer is now a program.

None of this reduced the other hard dependency at the time: the tree
had no TCP/IP stack at all. `os/ip` has since been imported, ported to
LP64 and is in the build (`#I`); see "The Ethernet data path is in the
kernel" for how it attaches.

## Lessons that cost time

Recorded because each one presents as something other than what it is.

**With the MMU off, all memory is Device-nGnRnE.** That forbids unaligned
access outright — and at `-O2` the compiler will merge two adjacent
32-bit stores into one 64-bit store. In the mailbox code that landed at a
4-byte-but-not-8-byte-aligned offset and took an alignment fault.
`SCTLR_EL1.A` does not help; Device-memory alignment faults ignore it.
Bringing the MMU up removes the whole class.

**Framebuffer pixel order names describe byte order, not word layout.**
Tag `0x00048006` documents `0=BGR, 1=RGB`, but order 1 puts red at the
*lowest address*, so a little-endian load reads `0xAABBGGRR` and a
literal `0xFF0000` renders blue. We use order 0.

**The GPU does not snoop the ARM's caches.** The framebuffer must not be
mapped cacheable, or the display shows stale pixels while writes sit in a
dirty cache line. It falls above `ramtop`, which is queried from the
firmware rather than hardcoded because the split is configurable in
`config.txt`.

**QEMU starts the CPU at `0x0`,** behind a firmware shim that branches to
the load address. Real hardware enters directly. Boot code must not
assume its entry PC.

**A local set after `waserror()` and read in its handler must be
`volatile`.** `setlabel`/`gotolabel` are setjmp/longjmp, and C leaves a
non-volatile local modified between the two indeterminate; clang `-O2`
takes the offer and folds the value the local had at `setlabel` into the
handler. `devwalk` and `mntwalk` set `alloc = 1` after `waserror()` and
closed the cloned Chan `if(alloc)` -- compiled, the handler was `bl free;
b epilogue`, no `cclose`. `namec` initialised its `Elemlist` to nil
before `waserror()` and freed it in the handler: three `free(nil)`.
Four blocks per failed name lookup, and the idle desktop fails three
lookups a second (`lucictx` polls `/tmp/veltro/.ns/manifest` and
`/tool/{paths,tools}`, none of which exist on the board), so the main
pool grew ~1 MB every ten minutes while the login screen, which probes
nothing, stayed flat. `qbwrite` and `etherbind` had the same shape with
worse consequences: an unconditional `freeb` of a Block already on the
queue if the writer was interrupted, and a failed bind that left every
conversation it had opened open, so the retry failed too. Note what does
NOT fix it: `returns_twice` on `setlabel` (it stops register caching
across the call, a different hazard; the fold is on the value and the
output is byte-identical with or without the attribute). Only `volatile`
-- or the `volatile struct { ... }` idiom `kmount` already uses -- makes
the handler read memory. The hosted emu had the walkers right since the
2007 upstream drop and `namec` wrong, and its soaks were flat only
because nothing in them ever missed. Check the compiler's output, not the
source: `clang -S` with the harness flags and read the block after `bl
setlabel; cbz w0`. On the kernel the runtime evidence is the board
itself: with the fixes, an idle desktop's main pool stayed flat (11.04,
10.92, 10.94 MB across three readings over 25 minutes on 2026-09-06)
where it had grown 0.9 MB every ten minutes before.
`tests/host/baremetal_test.sh` still does not count pool blocks across
failing lookups under QEMU; that automated check is the open gap. `tests/host/walk_leak_test.sh` counts live
main-pool blocks across 1000 failing lookups in the hosted emu, which
shares `namec` with the kernel but not its `devwalk`/`mntwalk` objects.

## What has been imported from upstream so far

Upstream Inferno is MIT and its copyright holders — Lucent, Vita Nuova,
the Plan 9 Foundation — are already the ones named in this tree's
`LICENSE`, so the import is clean. Upstream's root `NOTICE` states it
plainly, and there are no GPL/BSD/Apache markers anywhere in `os/` or
`libkern`.

| Path | From | Notes |
|---|---|---|
| `Inferno/arm64/include/u.h` | authored, from `Inferno/arm/include/u.h` | LP64, `<stdarg.h>`, named union members |
| `Inferno/arm64/include/lib9.h` | authored, from the arm original | thin: `u.h` + `kern.h` |
| `include/kern.h` | upstream, verbatim | 601 lines, no host includes, was absent here |
| `os/port/lib.h` | upstream, verbatim | kernel libc declarations |
| `libkern/` | upstream, 58 files | see below |

**`libkern` was far smaller than expected.** 40 of its files already
exist in this tree's `lib9` and diff against upstream at 0–1 lines — the
whole `fmt`, `convM2S`/`convS2M`, `rune` and `utf` layer was already
64-bit clean, and includes only `lib9.h`/`fcall.h` rather than any host
header. So the import is really just the freestanding libc primitives a
kernel must supply itself because there is no host to borrow them from.

Not imported, deliberately:

- `vlrt-*`, `vlop-*`, `div-*` — 64-bit arithmetic emulation for 32-bit
  machines. AArch64 does this in hardware.
- every other architecture's `frexp-`, `getfcr-`, `memmove-`, `nan-`,
  `strchr-` variant.
- `charstod.c`, `pow10.c` — the only files needing hardware FP. The
  kernel is built `-mgeneral-regs-only` so no interrupt path can touch
  FP/SIMD state that is not saved. Upstream's own kernel stubs `_efgfmt`
  to `-1`, so the native kernel never formatted floating point either.
- `strdup.c`, `vsmprint.c`, `smprint.c`, `fcallfmt.c` — these need an
  allocator, which arrives with `os/port/alloc.c` in Layer 1.

Four upstream sources needed edits, all of them C-dialect rather than
64-bit: `atol.c` and `toupper.c` omitted return types (Plan 9 C allows
it, C99 does not), and `kern.h` declared `strtoll` without the `const`
its own definition uses.

## Decision: the Plan 9 C dialect is de-anonymized by hand

`os/port` and `os/ip` are written in Plan 9 C, which uses three
extensions ISO C does not have: anonymous struct members (`Lock;` inside
a struct), passing the *container* where an embedded member is expected
(`qlock(c)` for `qlock(&c->l)`), and omitting parameter names in
definitions. That is roughly 115 declaration sites and 270 call sites
across the two trees, so how it is handled is a real decision rather than
a detail.

The obvious answer — GCC's `-fplan9-extensions`, which implements exactly
this — **does not work here**, and the reason matters:

- `-fplan9-extensions` is a **GCC** flag. Neither Apple clang 17 nor
  Homebrew LLVM clang 21 recognizes it at all.
- Clang's `-fms-extensions` accepts the anonymous members and *appears*
  to accept the container-passing, but only by downgrading it to a
  `-Wincompatible-pointer-types` warning. It never performs the
  conversion. It happens to produce correct code when the anonymous
  member is at offset 0, which is why it looks like it works.
- Tested with the member at offset 16: the call wrote to **offset 0**.
  It clobbered an unrelated field and left the lock untouched, silently.

Silent memory corruption on lock acquisition is the worst possible
failure mode in a kernel, and `-fms-extensions` produces it without so
much as an error. So imported files get explicit member names
(`Lock l;`, `Ref r;`) and explicit call sites (`&c->l`, `&c->r`).

This also matches what InferNode's hosted tree already did —
`emu/port/dat.h` names these members explicitly — which keeps the two
ports diff-able. That is worth a great deal, because 34 of the `os/port`
files have a 64-bit-clean sibling in `emu/port` and are best ported by
diffing against it.

A real `aarch64-elf-gcc` would restore the option, and is worth
revisiting if one is ever installed.

## Decision: device protocols live outside the kernel, mechanism inside

Recorded because the section above deferred it: *"A userspace 9P USB
service would arguably suit InferNode's design better, but that is a
design decision, not a port, and it should be made before anything is
imported."* It is now made.

**The rule.** The kernel provides access to the *bus* — registers, DMA,
interrupts, and raw endpoints. A driver that speaks one device's
*protocol* on top of that lives outside the kernel, as a program.
Concretely: `usbdwc.c` and `devusb.c` (`#u`) are in; the CDC and
LAN78xx Ethernet drivers are not, and neither will USB storage, HID or
audio be.

### The argument that does not work

The obvious case for userspace is fault isolation: a bug in a driver
should not be able to panic the machine or corrupt unrelated memory.
That argument is true, and it is not the reason, because it proves far
too much.

Look at what this kernel already loads:

    &rootdevtab   '/'   the namespace
    &consdevtab   'c'   /dev/cons
    &progdevtab   'p'   #p, processes
    &pipedevtab   '|'   #|, pipes
    &usbdevtab    'u'   #u, raw USB endpoints
    &ipdevtab     'I'   #I, the entire IP stack

`#I` is seventeen files including a full TCP implementation, parsing
hostile input straight off the wire. If "a bug here shouldn't take the
machine down" were the operative principle, `os/ip` would be the *first*
thing evicted and a USB Ethernet driver would be somewhere near the
last. Nobody is proposing to evict it. So fault isolation cannot be what
is actually being applied, and a decision justified by it would be a
decision we do not in fact believe.

Inferno is not a microkernel and this port is not going to make it one.
Saying so plainly is worth more than a rationale that sounds principled
and is not.

### The line that does hold

Two kinds of thing belong in the kernel:

- **Resources that must be shared and arbitrated across every user.**
  The namespace, the process table, pipes, the IP stack. Everything
  multiplexes through these; putting one outside means every user pays
  an extra hop to reach it, and the kernel's own `kdial` would come to
  depend on a process it is supposed to be able to start.
- **Register, DMA and interrupt access**, where there is no lower-level
  mechanism to build on. `usbdwc.c` owns the DWC OTG core's registers
  and its interrupt; nothing underneath it could.

Everything else — one device's protocol, expressed on top of a mechanism
the kernel already exposes — goes outside. `#u` exists *precisely* to
make that possible: it is raw endpoint access, deliberately published as
files so that class drivers need not be kernel code. A CDC or LAN78xx
driver is exactly that shape.

This is "mechanism, not policy" (docs/DESIGN-PRINCIPLES.md) applied to
drivers, and it is a line that can be drawn the same way twice.

### What it commits us to

If the ether driver is a program, so are the rest of the USB class
drivers: storage, HID, audio. They are all the same shape — protocol on
top of `#u`, used by one device — and splitting them by convenience
would leave us with no rule at all. A future in-kernel USB class driver
needs to argue against this section, not around it.

### What it does not commit us to

Not `#I`, not the scheduler, not `usbdwc`. Those are the first category,
and nothing here is an argument for moving them. In particular this is
not a staged plan to arrive at a microkernel by increments.

### Why `usbdwc.c` is twice the length of 9front's, and what not to delete

Counting lines invites the wrong surgery. `usbdwc.c` is 2179 lines against
9front's 1080 for the same controller; of ours, 907 are comment and 1167
are code, and 9front's file is nearly all code. The controller-driver
*code* is about 1.1x the reference. The rest is the explanation, written
next to the thing it explains, of what this driver does that a minimal
one does not. `chanio()` looks like the culprit at 504 lines; it is 206
lines of code and 288 of comment. The diagnostics -- the channel log,
`dump`, `setdebug` -- are 66 lines and four call sites, compiled always
and switched at run time, and they are what the next controller's
bring-up will want; do not put them behind an `#ifdef`, which is how
debugging code decays.

The code that is here and not in the reference, each item a debugging
session on hardware, each with its reasoning in a comment at the point
of use in `chanio()`:

- **PING** for high-speed bulk OUT once the device has said it is not
  ready, instead of resending the data until it is.
- **A NAK wake that leaves the channel live** and picks up what
  completed while it was parked, rather than tearing down and
  re-enabling every time.
- **A bounded wait on channel enable**: a channel that never ran was
  indistinguishable from one that hung.
- **The DMA pointer tripwire**: the address the channel finished with
  must lie inside the buffer it was given, with sixteen bytes of slack
  for the AHB burst real silicon does and QEMU does not. The slack looks
  like a typo. It is not.
- **Persistent per-endpoint bounce buffers**: a NAK-halted IN transfer
  completes late and DMAs into whatever now owns the freed memory. This
  was the one-in-six boot heap corruption.
- **Split transactions** for low-speed devices behind the hub, driven as
  two halves with the hub's acceptance checked between them.

If a tidy-up wants to make this file shorter, the comments can be
condensed once the lessons are elsewhere; the code above cannot go
without bringing back the bug it fixed. The portability boundary is
`#u`, not this file: a Pi 4 or 5 needs an XHCI driver in any design, XHCI
is an open specification rather than licensed IP so that driver should
be smaller and reusable across vendors, and every Limbo class driver
above `#u` rides free either way.

### How it attaches, concretely

The important discovery is that **`os/ip` attaches to a name, not to a
struct.** `os/ip/ip.h` declares

    extern Chan* chandial(char*, char*, char*, Chan**);

and `ethermedium`'s bind goes through it. The medium dials an ether
device by *name* and cannot tell whether what answers is a C driver
compiled into the kernel or a 9P server mounted into the kernel's
namespace. That is what makes this decision cheap rather than a rewrite:
only the USB protocol moves out. ARP, Ethernet framing and demultiplexing
by ether type stay in `os/ip`, where `arp.c` already implements them.

The namespace, then:

    #u/usb/ep3.1/data      bulk in    -+
    #u/usb/ep3.2/data      bulk out   -+--> etherusb (Dis)
                                                |  serves 9P
                                          /net/ether0/
                                              addr        the MAC
                                              clone       open for a connection
                                              N/ctl       "connect 0x800"
                                              N/data      frames of that type
                                                |  chandial("/net/ether0!0x800")
                                          ethermedium.c
                                                |
                                             os/ip

`ethermedium` opens three connections — `0x800` (IPv4), `0x806` (ARP),
`0x86DD` (IPv6) — so the server's only real obligation beyond shuttling
bytes is to demultiplex inbound frames by ether type onto the right
connection. That is the interface `devether` provides in Plan 9, so the
shape is not invented here.

**`pktmedium` is not the attach point,** though it is the medium already
in this tree and was the obvious first guess. Its `pktin` calls
`ipiput4` directly: it hands over IP datagrams, does no Ethernet framing
and no ARP. Binding there would mean reimplementing ARP in Limbo
alongside the copy in `arp.c` — more code, in a second language, for a
problem already solved.

### The cost, stated rather than predicted

With `#I` inside the kernel and the driver outside, every packet crosses
the boundary: two copies and two trips through the Dis VM in each
direction. A microkernel would not pay this, and Inferno's not being one
is exactly where the cost shows up. The Pi 3B+'s NIC is behind USB 2.0
and realistically tops out around 200-300 Mbit, so the extra copies may
well not be the limit — but that is a guess, and guesses about
performance are how this sort of decision goes wrong.

So it gets measured once there is something to measure, on hardware, and
the number goes in this file. If it turns out to matter, moving a
*working* driver into the kernel is a much smaller job than debugging an
in-kernel one from scratch — which is the other half of why this
ordering was chosen.

### What changes about the import plan

- **Not imported:** `etherusb.c`. It is an in-kernel `Ether` driver and
  this decision says that layer is not kernel code.
- **Imported:** `ethermedium.c`, linked from `os/arm64/main.c` beside
  `loopbackmediumlink()`. It needed one supporting function,
  `commonfdtochan()`, which upstream keeps in `os/ip/plan9.c` alongside
  `commonuser` and `commonerror` — both of which were already in
  `os/arm64/notyet.c`, so it joined them there. **`chandial.c` is not
  needed**: `ip.h` declares it, but `ethermedium` reaches its device
  with `kdial()` and `kopen()`, which this tree already has.
- **Already imported and unaffected:** `usbdwc.c`, `devusb.c`.
- **Written:** `os/init/etherusb.b`, speaking RNDIS (QEMU's `usb-net`)
  and LAN78xx (the board), with DHCP.

### Where the line was redrawn, and why it still holds

The data path did not stay in Limbo. Once the whole system worked, the
per-frame cost of crossing the interpreter and a 9P transaction was
measured and was the ceiling (see "Network throughput" and "The
Ethernet data path is in the kernel"), so `os/port/devether.c` (`#l`)
now shuttles frames between USB endpoints and `os/ip` as kernel
processes. What stays outside is everything that is one device's
*protocol*: enumeration, RNDIS negotiation, the LAN78xx register and
PHY bring-up. `etherusb.b` does that and then hands the two open
endpoints to `#l` with one ctl write.

That is the rule above applied, not abandoned: moving bytes between a
bus endpoint and the IP stack is mechanism, shared by every user of the
network; knowing what a LAN7800's registers mean is policy, and it is
still a program. The USB keyboard and mouse drivers are still programs
too. A storage or audio class driver should expect the same shape —
setup in Limbo, and a kernel data path only when a measurement says
so.

## VM bring-up: the four bugs that were in the way

The Dis VM now loads `/osinit.dis` from the in-kernel root filesystem and
runs it to completion: it prints, reads a file through the namespace,
writes to `/dev/cons`, and does a thousand heap allocations through the
garbage collector. Four separate bugs stood between "first `sys->print`
reaches the console" and that, and each is worth recording because none
of them announced itself where it happened.

**1. `addclock0link` deadlocked against `tod`.** `os/port/tod.c`
initialises itself lazily: the first `ns2fastticks()` calls `todinit()`,
and `todinit()` ends by calling `addclock0link()`. So the first timer
callback registered before `tod` is up re-enters `addclock0link()` while
already holding `timers[0]`, and taslock's spin limit fires with
`ilock: no way out` — which reads as a lock bug and is an
initialisation-order bug. `clockinit()` used to run in a probe, after
`chandevinit()` had already registered a console callback. It now runs
in the boot sequence, before anything can register a timer.

**2. The pool quanta was a 32-bit number.** This was the heap
corruption. `p->quanta` is both the allocation granularity and the
smallest block the allocator can create when it splits, so it has a hard
lower bound: a free block must hold a complete `Bhdr` — including the
five `u.s` tree pointers `pooladd()` writes — plus its `Btail`. That is
32 bytes on ILP32 and 64 under LP64. Upstream's `31` let the splitter
carve out a 32-byte remainder, and `pooladd()` then wrote 24 bytes past
the end of it onto the next block's `magic` and `size`.
`emu/port/alloc.c` already carries this scar and uses `127`. It is now
`63` here, with a compile-time assertion so a future field added to
`Bhdr` breaks the build instead of memory.

**3. FP/SIMD state was not saved across context switches.** `procsave()`
was a no-op, on the reasoning that the kernel is built
`-mgeneral-regs-only`. That is true of the kernel and false of the
system: `libinterp` is deliberately built *with* FP, because Dis has a
floating point type, and `libinterp` is where a Dis process spends its
time. `d8`-`d15` are callee-saved under AAPCS64 and were preserved
neither by the interrupt path (which saves `x0`-`x30` into the `Ureg`)
nor by `setlabel`/`gotolabel` (which save `x19`-`x29`). clang allocates
those registers for ordinary values, so the damage landed on live
pointers, not on Limbo floats: a preempted process resumed, returned
through a corrupted frame, and died somewhere unrelated with `pc = sp-16`
on a stack it did not own.

**4. `getcallerpc` was one frame short.** Not a crash — worse. The
out-of-line version in `arch.S` returned `x30`, a PC *inside* the calling
function rather than that function's return address, so every allocator
and lock diagnostic in the kernel produced a confident, plausible lie.
`probecallerpc()` now checks it.

### What this cost, and the lesson

Bug 2 took by far the longest, and most of that time was not spent on
the allocator. The test harness linked both the real kernel and the
fault-injection kernel to a single `k.elf`, so the ELF left on disk
belonged to whichever built last. Every faulting address resolved
against the wrong binary and landed in a function that had nothing to do
with anything — `cmount`, `cvtup`, `eqchantdqid`. Two of those were
disassembled, found to be preceded by a `nop` rather than a `bl`, and
still not disbelieved, because a symbol name is very convincing.

Each image now gets its own ELF, and `BAREMETAL_BUILD_DIR` keeps the
build directory so a fault can be symbolised at all. **Verify the
toolchain before trusting what it tells you about the bug** — a
diagnostic nobody checks is not neutral, it actively misleads.

## There is a shell

    ; path=(/dis .)
    ; echo hello from bare metal
    hello from bare metal
    ; ls /dis
    /dis/cat.dis
    /dis/echo.dis
    /dis/lib
    /dis/ls.dis
    /dis/pwd.dis
    /dis/sh.dis
    ; pwd
    #/
    ; cat /dev/sysname
    infernode

Typed over the serial line into a kernel with no operating system
underneath it. `tests/host/baremetal_test.sh` drives that session on
every run, because nothing else in the suite can tell a deaf shell from
a clean boot.

Four things stood between "Dis runs" and that prompt, and each
announced itself only once the previous one was fixed:

1. **`#p`** -- sh's `waitfd()` opens `#p/<pid>/wait` to reap children
   and `panic()`s when it cannot, so the shell loaded, resolved every
   library, and died before its first prompt. `os/port/devprog.c` is
   imported from `emu/port/devprog.c`; see the header there for the
   three differences that mattered.
2. **`kbdq`** -- devcons declares the keyboard queue and every input
   path writes to it, but nothing ever created it. Upstream leaves that
   to a platform keyboard driver and this board has none, so reading
   `/dev/cons` reached `qread()` with a nil Queue.
3. **A receive path** -- the console had been write-only. `uartgetc()`
   plus a kproc feeding `kbdputc()`. Polled, deliberately: the transmit
   path has been polled since the first boot, and an interrupt-driven
   receive would be the first untested interrupt source in the kernel.
4. **Commands** -- the root filesystem carries echo, cat, pwd and ls
   with the libraries they load.

The root filesystem is generated by `tools/mkrootfs.py` from a manifest
in the test harness. It stands in for `os/port/mkroot`: `devroot.c`
indexes `rootdata[]` by qid and reads a directory's children as a
contiguous run, so the table index must equal the qid *and* every
directory's children must be adjacent. Breadth-first assignment
satisfies both.

### The instability: re-entrant preemption (fixed)

The port booted and ran `/osinit.dis` to completion only about half the
time, from the same image under the same QEMU. It now does so on every
boot -- 28/28 on bcm2837, 10/10 on virt.

`hzclock()` calls `sched()` directly from the clock interrupt, and
`sched()` re-enables interrupts when the process is resumed -- while
still inside the interrupt handler, several frames deep. The next tick
could therefore arrive before the first had unwound, call `hzclock`
again, and preempt again. Nothing bounded it, and every nesting kept
its `Ureg` and frames on the *same* kernel stack, so the stack only
grew.

The end of it was the process running off the bottom of its 16K kstack,
down through the heap and into `.bss`, where the frames landed on
`fmtalloc` -- libkern's format-handler table -- and the next `print()`
branched through a handler with a formatted character written into it.
Every symptom traced back to that:

| symptom | what it actually was |
|---|---|
| `pc = 0x35000b1738` | `_flagfmt` with byte 4 replaced by `'5'` |
| `pc = 0xa` | a handler slot overwritten by `'\n'` |
| boot stops mid-word and hangs | `_fmtdispatch` spinning on `p->fmt == nil` |

`up->inpreempt` now brackets one process's preemption. The flag is in
`Proc` and not `Mach` because `sched()` does not return until *that*
process is scheduled again; a Mach-wide flag would stay set while
another process ran and suppress its preemption too.

**What actually found it** was a guard word at the base of every kstack,
which caught the overflow immediately: sp at 0xdf340 against a base of
0xdf1f0, 336 bytes left of 16K. Before that, four separate theories had
been proposed and all four were wrong -- a stale `up` during
scheduling, a corrupted saved label, an `errlab` overflow, and simple
stack depth. Each was killed by an invariant that could be checked
rather than argued about, and the invariants are still in the tree
because they cost nothing and they are what made the difference:

* a kstack guard word, checked at trap entry
* an sp-range check at trap entry -- every stack is below the image or
  at/above `end`, so `[_start, end)` is impossible
* `sched()` must be running on `up`'s stack
* `up->sched.pc` in the text and `up->sched.sp` inside `up->kstack`
  before `gotolabel()`
* `errlabcheck()` -- `waserror()` had **no** bound on `up->nerrlab`, so
  at `NERR` it would write a whole `Label` past the end of `errlab` and
  `nexterror()` would `gotolabel()` through it. `error()` checked the
  wrong bound (`> NERR`, not `>=`) and only there. It has never fired,
  but the hazard was real.

Raising `KSTACK` from 16K to 64K did **not** help -- 5 of 8 boots still
overflowed -- and that is what proved it recursion rather than depth.
`KSTACK` is back at upstream's 16K.

### Networking works, intermittently (RESOLVED)

*Resolved after this was written: the consumed 64 bytes were a NAK wake
that re-baselined the DMA pointer and abandoned a live channel
(c911449), on top of a late IN completing into freed memory (d7a7e20,
the persistent bounce buffers). The harness has been clean since. The
account is kept because the wrong hypothesis it records is the one the
next person will reach for.*

The whole path works. os/ip resolves an address by ARP, sends an ICMP
echo through an interface bound to a driver that is not in the kernel,
and reads the reply back:

    etherusb: 10.0.2.15/24 configured on ipifc 1
    etherusb: default route via 10.0.2.2
    etherusb: ICMP echo reply from 10.0.2.2 (46 bytes, type 0)

It does so on roughly three runs in five. What remains is a race, in a
working system.

**The symptom, precisely.** A failing run shows the receive process
reading exactly 44 bytes, twice, and never producing a frame:

    RX read 44 (acc 44)
    RX read 44 (acc 44)

44 is the length of an RNDIS header alone. The real message is 108
bytes -- 44 of header and 64 of frame -- delivered as a 64-byte packet
followed by a 44-byte one. So in a failing run the first 64 bytes have
already been consumed and discarded somewhere, and what arrives is the
tail of a message whose head no longer exists. The driver cannot
resynchronise from that, because an RNDIS stream has no framing other
than the lengths in the headers.

**A hypothesis that was tried and is WRONG.** The obvious explanation
is that `chanio` measures how much arrived by watching hcdma advance,
and that this controller does not always write the DMA pointer back --
so a packet that genuinely landed is counted as nothing and dropped.
Taking the length from hctsiz's Xfersize instead, which counts down as
data arrives, made it strictly worse: six runs out of six failed
rather than two out of five. Reverted. Whatever consumes those 64
bytes, it is not that.

Worth stating because it is easy to reach for twice.

**What is NOT in doubt**, having each been verified independently:
the controller, the hub, RNDIS init and the packet filter, both bulk
directions, the file interface, the demultiplex by ether type, and
os/ip's send and receive paths. Three separate bugs were found and
fixed getting here -- a shadowed `mac` that put 00:00:00:00:00:00 on
every frame, a zero-length-packet spin that starved the machine, and a
parked zero-count read that truncated the first frame to arrive.

**On how much this is worth.** RNDIS is what QEMU's usb-net speaks and
the Pi 3B+'s LAN7515 does not, so this particular race is emulator
work that will not carry over to the board. It is worth enough effort
to keep the emulated path usable as a test rig, and not worth more
than that; the LAN78xx family is the one that matters on hardware.

### What changes on real hardware, and what to suspect first

Reviewed before the board arrived, because the answer was not what the
commit messages implied.

**The split-transaction path is NOT the one the board will use.** Five
USB changes on this branch are gated on splits not being in use, and
that was described as leaving hardware behaviour alone. It does not.
The 3B+'s LAN7515 is a HIGH-SPEED hub and the Ethernet function behind
it is high speed too, so `ep->dev->speed` is Highspeed, `chansetup`
falls through to `hcsplt = 0`, and every one of those gates takes the
same branch on the board that it takes under QEMU. Splits will only be
exercised by full- or low-speed devices plugged into the Pi's own
ports.

That is reassuring in one way -- the paths that were debugged here are
the paths that will run, rather than emulator-only detours -- and it
means two of them are genuine behaviour changes against upstream on
real silicon:

- `ctltrans` uses `multitrans` for the data stage of a control IN
  where upstream would program one transfer. Packet at a time. It is
  upstream's own root-port path, so it is proven, just slower.
- `eptrans` uses `multitrans` for bulk OUT likewise. At high speed
  maxpkt is 512, so a 1514-byte frame becomes three channel
  operations instead of one.

**So if networking on the board works but is slow, look there first.**
Neither change is needed on hardware if the controller completes a
multi-packet transfer programmed in one go, which the real one is
documented to do and QEMU's model does not. The other three -- the
zero-length completion test, waking bulk IN on Nak as well as Chhltd,
and the separate read and write locks in Epio -- are supersets of
upstream's behaviour or outright fixes, and should be left alone.

**The JIT's cache maintenance was reviewed and looks correct.**
`cacheiflush` does the architecturally required sequence: `dc cvau`
over the range using CTR_EL0.DminLine, `dsb ish`, `ic ivau` using
IminLine, `dsb ish`, `isb`. It takes a `ulong` length, so unlike
`cachedwbse` -- which had exactly this bug -- the prototype makes the
64-bit `add` safe, and every caller passes a `ulong` that cannot be
negative. Static review is as far as this can be taken: TCG does not
model split I/D caches, so the only real test is the board.

### First hardware bring-up: what emulation could not have told us

The port ran on a real Pi 3B+ for the first time and everything above
the drivers worked on the first attempt: boot, EL2->EL1, MMU, both
timers cross-checked, interrupts, the Dis VM, the JIT, the IP stack,
ICMP and TCP over loopback, and a shell prompt. `midr_el1` reads
0x410fd034 (Cortex-A53 r0p4), board rev a020d3, 948MB. The generic
timer is 19.2MHz here against 62.5MHz under QEMU and the two clocks
still agree, so no frequency had been baked in anywhere.

What follows is the part worth keeping: every bug found on the board
was invisible in emulation, and three of them were mine in ways QEMU
could not have exposed.

**A bus address is not a physical address.** `chanio` programmed
`hc->hcdma = PADDR(a)`. The DWC OTG core is a bus master on the
VideoCore side and sees memory through ITS addresses -- the same
reason `mailbox.c` uses `BUSADDR`, a macro that had been sitting in
io.h with exactly one caller. QEMU does not model the alias, so PADDR
is correct there and only there. **Any DMA on this SoC needs BUSADDR;
if a new driver's transfers silently never happen, look here first.**

**An unbounded wait is a machine-killer, not a driver bug.**
`chanwait()` slept indefinitely for a transfer to complete. Under
emulation transfers always completed, so it never mattered. On the
board it took the whole machine down -- no console output, no response
to input -- which meant there was no shell left to ask what had gone
wrong and no way to reboot but the power switch. Bounding it turned a
dead board into a printed fault, and that printed fault is what found
the bus-address bug one iteration later. **Bound every wait on a
device that can fail to answer.**

**A self-test can be a false alarm with a confident name.** A
start-of-frame probe unmasked SOF and waited 50ms from inside the USB
`init()` -- which runs before the root port has been reset or enabled,
and an unenabled port carries no frames. It reported "controller
interrupt NEVER ARRIVES" on every real boot for a controller behaving
perfectly correctly, and sent me chasing an inherited-FIQ theory that
a register dump then refuted. It has been deleted. **A test that can
report failure for a legitimate condition is worse than no test**, and
this one cost two iterations and a wrong hypothesis committed to the
history.

**Console input had never been exercised.** Output worked from the
first boot, which proves the line, the adapter and the baud in one
direction only. Nothing had ever typed at the board. Under
investigation.

### Working on the board without moving the card

Two ways in, and the card never needs to come out for either.

**Over the wire.** `serialboot` pulls a kernel over the UART: build,
send (about a minute for 618KB at 115200), watch. It lives on the card
as `serialboot.img` for a card with no kernel yet, and every installed
kernel carries the same loader and offers it in a window at the start
of each boot (`recover.c`), so a kernel that boots far enough to print
can always be replaced by one fed from the host. `reboot` on
`/dev/sysctl` resets through the watchdog, since this SoC has no reset
line, so once the console accepts input the loop needs nobody at the
power switch.

**From the card, as A/B.** The kernel `config.txt` names is the
known-good one and nothing overwrites it in place. A new kernel is
installed under a *candidate* name, booted exactly once under a boot
watchdog, and promoted from its own shell:

    cp /dev/bootimage /n/dos/tryboot.img       # the running kernel, or one serialboot fed in
    echo tryboot > /dev/sysctl                 # reset; the next boot is the candidate

The candidate comes up saying so — `boot: command line: tryboot`,
`wdog: armed, 90 s boot budget`, and from osinit `CANDIDATE kernel`
with the two commands below — and releases the watchdog when the shell
is loaded (`wdog: released after N ms`). Then:

    mv /n/dos/tryboot.img /n/dos/infernode8.img   # keep it
    echo reboot > /dev/sysctl                     # or reject it: boots infernode8.img

A candidate that panics resets through `exit()`; one that *hangs* is
reset by the watchdog at the 90-second budget, or within 15 seconds if
it hung with interrupts off. Either way the firmware's tryboot flag was
spent on the way in, and the reset boots `infernode8.img`. The budget
and the reasons for arming only candidate boots are in the comment
above `boardbootwatchdog()` in `board.c`; the words the kernel reads
from the command line are `tryboot` (candidate: arm and announce),
`bootwatchdog` (arm any boot; a hang then loops, which is what an
unattended board wants), `nowatchdog` (never arm — for a kernel being
stepped under a debugger) and `wdogtest` (arm, and ignore the release,
so the reset at the budget can be watched on the board).

The hardware count is 15 seconds at most (20 bits at 65536Hz), so the
90-second budget is kept by reloading it, and the boot path has two
halves to reload it in. After `kmain`'s final `spllo` the clock tick on
core 0 does it every 64 ticks. Before that — the allocators, the
probes, the SMP launch, the card, everything up to `schedinit` —
interrupts are masked and the tick cannot run, and that half is not
short: `probeuartin` waits three seconds on purpose, `launchsmp` up to
five for cores that never answer, `emmcinit` two for a card to power
up plus its command timeouts. So `microdelay()`, which every one of
those waits loops around, and `probeuartin`'s own loop poll the same
reload whenever five seconds have passed since the last one. In code
that is waiting on purpose the count never falls below ten seconds;
it reaches zero only when nothing has polled for fifteen — a hang, or
a spin that does not go through `microdelay` (the mailbox spin is the
one that matters). QEMU cannot show the reload at all, since its model
resets on the arming write; the interval is a board result.

A boot whose command line *cannot be read* — `GET_COMMAND_LINE`
unanswered, or a line longer than the kernel's 1024-byte buffer, which
the protocol answers by copying nothing and reporting the length —
arms. The kernel cannot tell which boot it is, and a boot that reaches
the shell releases the watchdog and has lost nothing but the line
`boot: command line: (UNREAD: the firmware reports N bytes, ...)`
saying why, while a candidate left unarmed because its line was
1100 bytes would have cost the power switch. `nowatchdog` cannot be
honoured on such a boot, because it cannot be seen; the fix is a
shorter `cmdline.txt` or a bigger buffer (`Mboxcmdlinemax` in
`board.h`). A real Pi's line, with the firmware's additions, runs to
a few hundred bytes.

The one `config.txt`. `init_uart_clock` is pinned because serialboot
divides for 115200 assuming 48MHz and the firmware, not the loader,
decides what that reference is; `enable_uart=1` because the console is
on the mini-UART now, whose divisor comes off the core clock, and that
line is what pins `core_freq` so the rate holds -- at 400MHz on this
board's firmware, not the 250 the Pi documentation gives for a Pi 3;
the kernel asks the mailbox for the rate and prints it in its banner,
which is how that was learned. `dtoverlay=disable-bt` is gone: it told the firmware to
route the PL011 to the header and leave the radio's Bluetooth side
unpowered, and the PL011 now belongs to the radio (`docs/BLUETOOTH.md`).
serialboot does not depend on the overlay -- it sets GPIO 14/15 to ALT0
itself -- so the loader is unaffected:

    arm_64bit=1
    enable_uart=1
    init_uart_clock=48000000
    kernel=infernode8.img
    cmdline=cmdline.txt

    [tryboot]
    kernel=tryboot.img
    cmdline=tryboot.cmd

`tryboot.cmd` holds the single word `tryboot`; `cmdline.txt` may be
empty or absent. The `[tryboot]` section is the firmware's conditional
filter for a boot made with the flag set, but the firmware release cards
are made with (`raspberrypi/firmware` 1.20260915) ignores it and reads a
`tryboot.txt` instead -- a copy of `config.txt` with the two `[tryboot]`
lines in place of the two above it -- so every card carries one,
`os/bcm2837/card/tryboot.txt` (docs/BAREMETAL.md, section 4).
For a card with no kernel yet, `kernel=serialboot.img` in place of the
`kernel=infernode8.img` line, and the first candidate is installed from
a serial-fed kernel exactly as above.

Be clear about what the guard on a candidate rests on: **two** firmware
behaviours, stacked, and neither yet seen on a Pi 3. First, that
`SET_REBOOT_FLAGS` from this kernel makes the next boot take the
`[tryboot]` section at all. Second, that the section's `cmdline=` is
what the firmware then hands `GET_COMMAND_LINE`, so the word reaches
the kernel. The second is the same conditional-filter machinery that
applies the section's `kernel=` — the firmware documentation lists
`cmdline` as an ordinary `config.txt` property and `[tryboot]` as an
ordinary conditional filter, restricting neither to a model — so a
firmware that boots `tryboot.img` from
the section but serves the other file's line would be a firmware bug
rather than a documented gap; but it is untested, and the failure is
quiet. If the first behaviour fails the candidate never boots and the
known-good kernel does, which is safe. If the second fails the
candidate boots *unguarded* and the only tell is its own `wdog: not
armed (not a tryboot candidate)` line on a boot that should have said
`armed`. Watch for that line on the first candidate boot; and if it
appears, `bootwatchdog` in the **known-good** `cmdline.txt` puts the
guard on every boot regardless of which section the firmware applied,
since that file is read whenever the section does not override it.

*Status, 2026-09-05.* Everything on this path that emulation can prove
is in the harness: the command line reaching the kernel and `osinit`
through `#B/bootargs`, the candidate announcement and promotion text,
the arming write reaching the PM block, the `booted` release
handshake, and `echo tryboot > /dev/sysctl` resetting the machine.
Sixteen checks were added (152 → 168), and the count should be read
honestly: fourteen fail on the code before the change, and two — the
`tryboot: resetting` line and the reboot after it — passed before it
too, because `notyet.c`'s print and the `PM_RSTC` full reset predate
the mailbox handshake; they pin that path against regression and are
labelled so in the script. What only the board can prove, and has not
yet: that the firmware honours `SET_REBOOT_FLAGS` from this kernel and
boots the `[tryboot]` section, and that the section's `cmdline=` is
what reaches the kernel (the candidate's `boot: command line:` line is
the evidence for both; `tryboot: firmware acknowledged ...` on the way
out is the firmware's own word, meaningless under QEMU); that `PM_WDOG`
counts down and the reloads — the tick's after `spllo`, `microdelay`'s
poll before it — hold it off for 90 seconds (`bootwatchdog wdogtest`
on `cmdline.txt`, and the board should reset at 90 s and come back
with `pm:   rsts` showing the watchdog-reset bit 0x20); that the
`PM_RSTC` disarm write leaves the machine up; and the real length of
the firmware's command line against the 1024-byte buffer, which the
`boot: command line:` line now reports if it does not fit. The earlier
`boardtryboot` set bit 5 of `PM_RSTS` and called it the tryboot bit;
the downstream Linux tree shows the flag is a mailbox tag and bit 5 is
the watchdog reset-cause bit, and the code now does what Linux does.

### Network throughput: where the time actually went

The network worked correctly long before it worked quickly. Corrected
first -- zero overflows, a megabyte round-tripping byte-identical --
it still ran at a few hundredths of what the hardware can do, and the
time was not where any of the obvious answers put it.

What it measures now, on the board, against where it started:

    1MB TCP round trip, bytes verified	  20 KB/s  ->  340-450 KB/s
    board -> host, one way			  75 KB/s  ->  ~1.4 MB/s
    host -> board, one way			  55 KB/s  ->  ~580 KB/s

**Both fixes were in the collector, and neither was in the driver.**

`rungc()` ran a collection quantum after every Prog quantum. The
emulator has not done that for years -- `emu/port/dis.c` throttles on a
counter and falls back to collecting always once `memlow()` says the
heap is half gone -- and the two schedulers are otherwise the same
code. The divergence is visible in this tree: `gcbusy`, `gcidle`,
`gcidlepass` and `gcpartial` are declared in `os/port/dis.c` and none
of them was ever assigned, because the throttle that counts them never
came across. `memlow()` was likewise absent from `os/port/alloc.c`
beside the `memusehigh()` it mirrors.

That was worth having but was not the main cost: throttling it alone
moved the round trip from 20 to 28 KB/s.

The main cost was `execatidle()`, which ran the collector until it had
completed **three whole epochs** and only then let the machine sleep.
"Idle" there does not mean there is nothing to do -- it means no Limbo
process is ready this instant, which on an I/O-bound workload is just
the gap between one packet and the next. And an epoch is not a bounded
amount of work: `rungc()` ends one only when a full traversal finds
nothing left to propagate, so three epochs is however many passes the
mark phase needs to converge, three times over, with the interpreter
lock held and the Ethernet driver -- itself a Limbo process -- unable
to run until it ends.

    3 epochs (as it was)	 28 KB/s
    1 epoch			 79 KB/s
    none at all			324 KB/s

No knee to sit on; that is the cost of finishing a traversal at all.
So the bound is now on quanta rather than epochs -- `rungc()` visits at
most `MaxQuanta` blocks and returns, so a cap on quanta is a real cap
on the time before the sleep. Idle time still collects and the heap
stays flat under load: across 5MB of further traffic and 182,000
allocations it moved from 522944 to 523200 bytes.

**Two standing hypotheses died here, and both are worth not
re-testing.**

*The `multitrans` split.* The section above says that if networking on
the board is slow, the packet-at-a-time bulk OUT is the first place to
look. It was, and it is not the problem. A 1514-byte frame is three
channel operations, and all three together cost **188us** -- that is
the whole of `epwrite`, `qlock` and cache writeback included, measured
by `dump` on `#u/usb/ctl`. Interrupts arrive and are prompt: 609301
waits woken against one timed out, mean 60us. The USB layer is not
where the milliseconds are.

*The interpreter hand-back.* A process returning from a blocking system
call queues on `isched.vmq` and waits up to three Prog quanta to get
the interpreter back, which looks like exactly the thing to shorten.
Shortening it does not help -- see the note on `Vmcycles` in
`os/port/dis.c` for the measurements and for the harness regression it
costs. `release` and `acquire` together were separately measured at
64us.

**What is left is architectural.** The remaining per-frame cost is not
in USB, not in the collector, and not in the scheduler's hand-back: it
is the Limbo caller being descheduled between its own two clock reads
while other Dis processes run. The machine is busy rather than
stalled, and the work it is busy with is the 9P server path that every
single frame crosses -- `os/ip` to a 9P read or write on
`/net/ether0`, into `styxservers` in Limbo, into `etherusb`, into USB.

Shortening that means either moving the data path into the kernel as C
-- which gives up the property that made this design worth having, that
device protocols live outside the kernel -- or carrying more frames per
9P transaction so the fixed cost is amortised. The second was built,
both directions, as a second file beside `data`: `packed` carries
several frames per 9P message, each behind a two-byte length, and
opening it is the whole negotiation. Receive came first (~585-690 ->
~850-960 KB/s, 3.2 frames per read); then the write side, with
`etherbwrite` queueing to a kernel writer process instead of paying a
synchronous 9P transaction per frame -- that freed the TCP ack path
too, and took outbound from ~1.4 to ~1.9-2.2 MB/s. A 2MB round trip
verifies byte-identical at ~630 KB/s each way. The remaining distance
to wire speed is the per-message cost times how many messages remain;
the lever from here is deeper batches, not new machinery.

(That was the judgement at the time, and the next section overturned
it. The 9P data path, the `packed` file and ethermedium's client for it
were all deleted on 2026-09-19 -- see "The Ethernet data path is in the
kernel". The numbers stay here because they are what the decision was
made from.)

### RESOLVED: the "console wedge" was silent type-ahead loss

What looked like an intermittent hang -- the shell stops executing
lines mid-session, typed characters still echo -- was the kernel
discarding console input after echoing it, with a straight face.

A queue's limit is enforced against ALLOCATED bytes, and console input
arrives one character at a time: each one-byte qproduce allocates a
whole Block (header, headroom, alignment -- about 150 bytes), so
kbdq's 4K limit was really a type-ahead capacity of about 27
characters. Type thirty while the shell is busy and qproduce starts
returning -1, which kbdputc ignored -- after echoing. A command then
arrived without its newline, and the shell waited forever for the rest
of a line the kernel had already thrown away. Every layer below and
above that one branch was checked and proved correct first: run-queue
consistency, the Dis token protocol, sleep/wakeup, the interrupt-pool
and mainmem allocators. The byte ledger that closed it read: handed to
qproduce 460, accepted 451.

Why it bisected to the idle-collector bound: before it, the machine
ground the collector before every sleep, which throttled how fast the
uart drainer could stuff the queue -- accidental flow control. The
bound removed the grind and the forty-year-old capacity assumption
surfaced. The board rarely shows it because a human at 115200 baud
cannot type thirty characters into a busy second; a script driving
QEMU's pty can.

Three fixes, in devcons.c and the uart drainer:

- kbdq is 64K -- roughly 450 characters of real backlog -- with the
  BALLOC arithmetic written down where the number is chosen.
- kbdputc now says "kbd: input queue full, N dropped" (rate-limited)
  if the queue overflows anyway. Input must never vanish silently.
- The uart drainer, being a process and not an interrupt, now pauses
  while more than 512 bytes sit undelivered, leaving bytes in the
  PL011 FIFO where the emulator's chardev backpressure holds the rest
  at the source. Nothing is lost end to end.

Ten consecutive scripted shell sessions pass where one in four
survived before; the full harness is 147/147 twice over.

### The Ethernet data path is in the kernel (#l)

The architectural cost measured at the end of the throughput work --
every frame crossing the Dis interpreter and a 9P transaction -- is
gone: `os/port/devether.c` serves /net/ether0 from the kernel through
os/port/netif.c, with the frame walk and the USB read/write loops as
kernel processes. Board-to-host doubled to ~4MB/s; a 4MB TCP round
trip verifies byte-identical.

What stayed in Limbo is everything that runs once: enumeration, RNDIS
negotiation, the LAN78xx register bring-up. When the device is ready,
etherusb.b closes its endpoint fds and hands the open endpoints to #l
with one ctl write ("bind <family> <mac> <mbps> <burst> <in> <out>");
the endpoint paths are resolved in the writer's namespace, and
exclusive-open endpoints are the interlock that keeps the driver and
the kernel from ever holding them at once.

For a while the old 9P server stayed in etherusb.b as a fallback where
#l did not exist, selectable on the card for comparison. It was deleted
on 2026-09-19 (last present at 63a40e92d), with the `packed` client in
os/ip/ethermedium.c: nothing tested it, the USB layer under it had
changed, and at a few percent of #l's throughput nobody would choose
it. A kernel built without #l now has no Ethernet, and etherusb says so.

Hunting lessons written in blood, for the next person here:

- devether.reset() must be called from main.c by hand -- this kernel
  has no chandevreset(), and an uninitialised netif is not a device
  that fails but a directory with an empty name that walks miss.
- The compiled-in root carries an EMPTY /net/ether0 stub (once the 9P
  mount point); a union bind of #l after /net leaves the stub in front and
  every walk lands in it. Bind #l/ether0 OVER the stub, MREPL.
- ethermedium writes "nonblocking" to every ether ctl; netifwrite
  rejects unknown tokens with -1, and escalating that to an error
  unwinds the whole ipifc bind. Accept it and ignore it, as the Limbo
  server always did.
- Limbo `fd = nil` did NOT close the endpoint before the kernel tried
  to take it -- the FD destructor provably did not run at the
  assignment (the ep stayed inuse until process exit). For a while the
  handoff closed by sys->dup of #c/null over the descriptor instead.
  RESOLVED 2026-09-05: it was the JIT. `comp-arm64.c` `macfrp()`
  decremented the refcount with `SUB_IMM`, which sets no flags, then
  `BCOND(NE)`'d on the flags the nil check had left -- always NE for
  a non-nil pointer -- so `rdestroy` was unreachable and compiled code
  never ran any destructor; every dropped fd waited for the
  collector. The macro now has comp-amd64.c's shape (compare with 1,
  branch to rdestroy on equal, else decrement and store), the dup is
  gone, and the handoff is a plain `fd = nil`. Pinned by
  `tests/fdclose_test.b` (hosted, both -c0 and -c1), by osinit's
  `init: fd:` self-checks, and by the harness asserting the "(kernel
  data path)" handoff line.

### Single-shot bulk transfers, and the two bugs that forbade them

The experiment the eptrans comment said never to run a third time ran
a third time, because both earlier failures finally had names: the
NAK-wake race (previous commits), and chandone() refusing the one
wakeup a multi-packet transfer depends on. This core halts a fresh
bulk IN after its FIRST packet with exactly Chhltd|Ack, then streams
the entire remainder once re-enabled (measured: 4+ packets per 50us);
chandone filtered Chhltd|Ack as "split phase, keep waiting" on every
channel, so that turning-point wakeup became a 200ms timeout, per
packet. The filter is now scoped to split channels, where it belongs.

Single-shot is opt-in per endpoint -- devusb ctl "singleshot 1", set
by etherusb.b for lan78xx only -- because QEMU's controller model
still cannot do it and the harness proved that three times. One
channel operation per transfer instead of one per 512 bytes.

The stats file's mbps is now read from the PHY's partner-ability
registers at link-up instead of being a hardwired 100: this board on
a gigabit switch negotiates 1000BASE-T (throughput is capped by USB2
regardless).

Measured on the board with all of this together, 8MB transfers:

	host -> board		2.3-2.6 MB/s, steady
	8MB round trip		2.17 MB/s each way, byte-identical
	framing errs		6 per 30k frames (0.02%)

### Where the CPU goes at 2.4MB/s, measured

A tick-driven sampling profiler now lives in clockintr (readout on
#l/ether0/ifstats; 64-byte buckets, offset->name via the build's ELF).
Profiling a sustained 32MB inbound push, with the idle signature
(excreturn/wfi) separated out, busy CPU divides roughly:

    ~36%  Dis garbage collector (markheap + rungc)
    ~27%  scheduler (ready + anyready + sched + splx)
    ~18%  genrandom (the pool-stirring kproc)
    < 6%  the entire network path: ptclbsum, memmove, chanio, qio

The kernel data path is nearly free. What remains is the CONSUMER:
the measurement endpoint is a Limbo cat, and its per-read allocations
keep the collector and scheduler busy -- the same architectural line
item as ever, now with numbers. Two parallel streams aggregate ~3MB/s
against 2.4 for one, confirming a shared CPU ceiling rather than a
per-stream window.

Levers from here, in order of expected value: a kernel-side sink for
measuring the wire path alone (the ~30MB/s USB2 budget is otherwise
unobservable through a Limbo endpoint); genrandom's appetite (since
pulled: `random.c` feeds the pool from the hardware generator); the
per-packet first-halt in singleshot transfers (2 channel ops per
transfer could be 1 if the fresh-channel Chhltd|Ack halt has a
register cause); and the GC/scheduler costs that INFR-404's earlier
collector work already halved once.

### The full speed ledger: a number for every layer

Measured on the board, 2026-09-01, each layer isolated:

    USB, instantaneous          ~28 MB/s   (13.8KB per 487us read,
                                            near-full bursts back to back)
    wire path, sustained        12.4 MB/s  (UDP flood into the driver's
                                            blackhole sink: USB + record
                                            walk + counter; single rx
                                            process; 3 framing errs per
                                            82k frames)
    full TCP through a Limbo
    consumer                    2.6-2.8 MB/s in, ~4 MB/s out,
                                1.8 MB/s round trip byte-verified

The gap between 12.4 and 2.6 is not the driver: a receive cycle is
~430us of USB and ~2.3ms of serialized IP/TCP/VM work on the same
core, and the cycle is their SUM because the reader parses before it
reposts. The levers, in order: overlap read with processing (a second
buffer and the parse moved off the repost path -- approaches the
12MB/s wire ceiling for kernel consumers), then SMP so the VM runs
beside the network instead of inside its cycle. SMP has since landed
(all four cores schedule); the throughput with it has not been
measured, and the review recorded in "Next" found that the secondary
cores do not yet tick, so the number is not worth taking until they do.

Two tools this bought, both permanent: `blackhole` on any ether ctl
toggles a surgical sink (IPv4/UDP/port-9 counted and dropped, control
plane untouched -- floods measure the wire path with nothing else in
frame), and `rxstats` prints and resets read-size/turnaround
accounting. The gap numbers exclude intervals over 50ms; the first
version summed idle time between test runs into "gap" and an
afternoon went into optimising that mirage -- including a parked-
channel NAK scheme whose autopsy is in the git history: the NAK wake
is the transfer DELIMITER, and every design that suppressed it
(tick-paced re-arm, ISR fast-lane re-arm) glued aggregates beyond
parsing. It is load-bearing; leave it.

### The portable timer chain never ran (fixed)

addclock0link() timers are dispatched by timerintr(), and nothing on
this port ever called it -- clockintr went straight to hzclock. The
whole runway was built (timersinit, todinit, a real timerset) and the
plane never landed; randomclock never ticked once in the life of this
port, unnoticed because the entropy pool grew a hardware source.
clockintr now calls timerintr(u, 0), whose periodic nil-tf entry
calls hzclock at HZ exactly as before; armtick's TVAL re-arm keeps
the tick fixed at the millisecond, which every ms-scale periodic is
fine with.

### RESOLVED: the receive path (#633), and the desync with it

Inbound TCP went from 7-32 Mbit/s to 164 (143 out) at 1000 Mb/s on
2026-09-18/19. The frames had been dropped inside the LAN78xx all along,
where only its own statistics block (`lan78stats`) could see them. Four
faults: no bulk IN posted for a tick after every NAK-ended read; an
unlocked cross-core read-modify-write of `haintmsk` that parked
transfers for 200 ms; no cache invalidate after receive DMA; and a TCP
with no SACK. `BULK_IN_DLY` was also four times Linux's. The framing
desync recorded here before is gone with them: 0 desyncs in 103,000
reads, against a handful per tens of thousands.

What remains is the hardware: a 12 KB FIFO behind USB 2 drops about 1.5%
of a gigabit burst, which TCP recovers and a 41-fragment datagram does
not. The full account, the measurements, the hypotheses eliminated, and
what of it applies to a port to other hardware are in
[docs/BAREMETAL-PORTING-LESSONS.md](../../docs/BAREMETAL-PORTING-LESSONS.md).

### Smaller things still open

The `sprint()`/`PRINTSIZE` hazard once recorded here is fixed:
`os/port/dev.c` uses `snprint` with the buffer's real size. What is
still small and open is gathered under "Next", tier 1, item 6.

## The SD card is on SDHOST, and the Arasan is free (WiFi milestone 1)

**Status: proven under QEMU; ran on the board on 2026-09-06 (kernel cc7bf87a): the card came up on SDHOST as 118912 MB, high capacity, all six pins read back ALT0, the partition table parsed and the desktop loaded its userspace through it. Not yet measured on the board: sustained write throughput, and the parked-state handling in the transfer wait (which QEMU cannot exercise) under a long soak.** Every claim in
this section about the silicon is taken from the Linux bcm2835 driver
(there is no public SDHOST datasheet; the BCM2835 peripherals manual
documents only the Arasan), from Miller's Plan 9 driver, from 9front's,
and from QEMU's model -- the Linux driver that the Pi runs
every day; none of it has been observed on this board's SDHOST by this
kernel. The board test is the first thing to do with a serial cable.

**Two controllers, one set of pins.** The BCM2837 has two SD
controllers. The Arasan SDHCI block at `0x3F300000` (`EMMCREGS`, GPU
IRQ 62) is the one `start.elf` loads `kernel8.img` through, so it is
the one a kernel finds already running. The BCM2835 SDHOST block at
`0x3F202000` (`SDHOSTREGS`, GPU IRQ 56) is Broadcom's own older
design. The Pi 3B+ has two SD *devices*: the card slot on GPIO 48–53
and the CYW43455 WiFi chip, which speaks SDIO on GPIO 34–39. Only the
Arasan can be routed to 34–39, so a kernel that keeps the card on the
Arasan has no controller left for the radio. Moving the card to SDHOST
is the whole of this milestone; the radio itself is later work and
none of it is here.

**Pin mux.** Pins 48–53 reach SDHOST at ALT0 and the Arasan at ALT3.
The firmware leaves them at ALT3. `sdhost.c` writes ALT0 to all six
before touching a register, and that write is what moves the card —
on the silicon it re-routes the pads, and in QEMU `hw/gpio/bcm2835_gpio.c`
reparents the `sd-card` device from the SDHCI bus to the SDHOST bus
when, and only when, all six read 4. QEMU's mux recognises exactly two
settings: ALT0 (SDHOST) and function 0 (back to SDHCI, the reset
value). ALT3 means nothing to it. So "reclaim the Arasan" is ALT3 on
the board and 0 under emulation, and a runtime switch between the two
would pass the harness and fail on the board or the reverse. That is
why the choice is made at build time — `sdmmc.c` holds one pointer,
SDHOST by default, `-DSDCARD_ARASAN` for the other, chosen when the kernel
is built — and why the Arasan backend does not write the mux
at all: "as the firmware left them" is the one setting that is right
in both places. The other reason there is no runtime choice is that
there is nothing to make it from: this port parses neither the device
tree nor `cmdline.txt`, and QEMU's `raspi3b` passes a bare `kernel8.img`
no device tree.

**The layers.** `sdmmc.c` is the card protocol — identification, the
CSD, one block in or out — written against the `SDio` vtable in
`board.h` and against no register. `sdhost.c` and `emmc.c` are the two
implementations of that vtable. `devsd.c`'s five entry points kept
their `emmc*` names so that nothing above them moved. Both backends
are always compiled; only the pointer changes.

**The raw response layout.** A 136-bit response (CID, CSD) is stored
differently by the two controllers, and the difference does not
produce an error. SDHOST stores it raw: `Sdrsp3` holds bits 127:96 of
the register as the specification numbers them. The Arasan drops the
CRC byte and stores bits 127:104 in its `RESP3`, 103:72 in `RESP2` and
so on — shifted by eight. A CSD parsed in the wrong layout reports a
plausible wrong capacity and then reads plausible wrong sectors. The
parse therefore exists once, in `sdmmc.c`'s `identify()`, in the raw
layout, and the Arasan backend shifts its responses into that layout
(`resp[0] = RESP0<<8`, `resp[1] = RESP0>>24 | RESP1<<8`, …), which is
what Miller's `emmc.c` does. The harness asserts the fixture's size —
`64 MB` — on both controllers for exactly this reason.

**FIFO thresholds and the busy interrupt.** `Sdedm` carries the
read and write FIFO thresholds; both are set to 4 words, the Linux
driver's value with its comment "limit fifo usage due to silicon
bug", and the driver moves data in bursts of up to 8 words after
reading the fill count once. `Sdhcfg`'s `Hcfgbusyinten` is set even
though this kernel takes no SD interrupt: the bit is not just a
delivery enable, it is what makes the controller *latch* the busy
completion of an R1b command (`Hstbusyint` after CMD7 and CMD12) at
all, in the controller as the Linux driver describes it and in QEMU's
model alike. Without it every card
select waits out its full bound and the driver looks like it has a
slow card. Interrupt 56 stays disabled in the VideoCore controller, so
the status bit rising is harmless. After a write, the card layer polls
CMD13 for `READY_FOR_DATA` rather than trusting either controller's
idea of busy.

**What the harness proves.** Section 3g of `tests/host/baremetal_test.sh`
boots the SDHOST kernel with the 64MB FAT16 image and checks: the
card-ready line names `sdhost` and says `64 MB`; GPIO 48–53 read back
`func=4`; the MBR reads and the partition table holds the values the
fixture was built with; no `sdhost:` fault line appeared. Then it asks
QEMU over QMP for `info qtree` and requires the `sd-card` device to be
listed under `bcm2835-sdhost-bus` and not under `sdhci-bus`. That last
check is the load-bearing one: a driver that prints `sdhost` and then
keeps talking to the Arasan passes every text check, because the card
works either way, and QEMU's device tree is the one witness that cannot
be talked round. The FAT16 and FAT32 shell sessions, the append test,
the kernel installing itself onto the card, and the write round trip
all run through SDHOST unchanged. A `-DSDCARD_ARASAN` kernel is built
and booted too: it must still identify the card at 64MB and read the
MBR, and the same QMP question must put its card under `sdhci-bus` —
the negative case, without which the bus check would not be known to
discriminate.

**What only the board can prove.** Whether the pads actually follow
the ALT0 write on this board; whether the pull-ups the firmware set
for the Arasan suit SDHOST (Linux's pinctrl uses pull-up on 49–53 and
none on 48; `gpiopull()` is there if they do not); whether the
divider computed from the mailbox's core-clock reading survives the
firmware scaling that clock (the divider is computed once, so a core
clock that rises later overclocks the card — pin `core_freq` in
`config.txt` if this bites, or compute from the maximum rate); the
FIFO behaviour of the real state machine at 25MHz; and the 4-bit bus,
which QEMU tolerates whether or not the card agreed. High-speed mode
(CMD6, 50MHz) is deliberately not attempted: 25MHz is the conservative
first thing to run on silicon that has never run this driver.

## Joining a network before anyone logs in

A board left at a login screen has no user, and so no user's secstore,
and so no key. Every system this port descends from answers that the
same way, and none of them by encryption.

Plan 9's `factotum -S` takes the machine's key from NVRAM at boot,
"typically used by the kernel at boot time" (factotum(4)); and
`readnvram` (authsrv(2)) on a PC tries, in order, the partition named
by `$nvram`, the partition `#S/sdC0/nvram`, and then *a file called
`plan9.nvr` in the FAT boot partition*. Inferno's own `keyfs -n`
reads its master key from a file rather than prompting, and its manual
says what that costs: "obviously that file should be well-protected
from ordinary observers". 9front inherits the same NVRAM mechanism,
and for wireless in particular its `wpa(8)` says the key "has to be
already present in factotum" -- there is no upstream automation for an
unattended wireless key at all.

So: a plain file on the card, `/n/dos/wifi`, read at boot as DATA and
never executed, holding

    essid    My Network
    password the passphrase, to the end of the line

Anyone holding the card holds the key, and so does every process on
the running machine: the card is FAT, which stores no permissions, so
the file reads back mode 666 no matter what it was created with. That
is weaker than the systems this follows -- plan9.nvr sits on a
filesystem that does have permissions, even if the protection it
offers against someone holding the disk is the same none. Both facts
belong here rather than in a footnote: if the key matters more than
the convenience, do not write the file, and log in.

The feature is off unless the file exists: a board nobody has
configured behaves exactly as it did before. When it does exist, init
hands the key to the machine's one factotum -- started by init before
anything needs it, as Plan 9's boot program does, and the same one the
login screen later unlocks your secstore into -- the way a person
would, runs the supplicant, and asks for an address. The supplicant
still takes its passphrase only from factotum; that rule is not bent
here, the key simply arrives from the card instead of from a person.
(Until December 2026 init started a factotum of its own for this, in a
namespace of its own, and the desktop had none.)

For a machine someone logs in to, none of this is wanted: put the key
in your secstore (Settings' Network panel does, through factotum, when
you join a network without ticking "Also join at boot"). Once the login
screen has loaded secstore's keys, the login runs `wifi auto`, which
joins the strongest network in range that factotum holds a key for,
unless the radio is joined already or the card's join is still at work
on a network in range. A key kept in secstore joined nothing, before
that, until someone asked.

## The WiFi firmware lives on the card, not in the tree

The CYW43455 is a FullMAC radio with no firmware of its own: at every
boot the driver (ether4330, being imported) uploads an image into the
dongle's RAM, then the board's NVRAM calibration and a regulatory
table. It asks for them as `/n/dos/firmware/brcmfmac43455-sdio.bin`,
`.txt` and `.clm_blob` — the card's FAT partition, mounted by osinit
before the driver is told where to look, so the kernel itself names
no path.

**Why the card.** The `.bin` and `.clm_blob` are Cypress's, under the
"Cypress Wireless Connectivity Devices Driver End User License
Agreement" (`binary-redist-Cypress` in Raspberry Pi's packaging):
object form only, only with Cypress silicon, no derivative works. That
is not MIT and we cannot relicense it, so nothing of it is committed
and nothing of it goes into a release artefact — the tarball, the
`.app`, the `.zip`. The NVRAM `.txt` is under the same stanza in
RPi-Distro's `debian/copyright` and under GPLv2 in linux-firmware's
`WHENCE`; either way it takes the same route. `.gitignore` refuses
the filenames as a second guard. What the tree carries is a
fetch tool and a manifest of pins: a commit of
`RPi-Distro/firmware-nonfree`, a revision URL per file, and a SHA256
per file, per `docs/DESIGN-PRINCIPLES.md` ("The host boundary" —
anything fetched is pinned and verified before it is installed).
(2026-10-25: the release's Raspberry Pi card images now carry them, in
`firmware/` with the licence's text, and the hosted packages still do
not. "Not MIT" kept them out of the tree; what kept them out of the
tarball, `.app` and `.zip` is that those run on computers with no
Cypress part, and a card for a 3B+ or 4B is for one that has it.
`tools/pi-firmware-manifest.txt` has the reasoning.)

**Which build.** Raspberry Pi ships two tunings of the 43455 image.
`standard` keeps roaming, DFS channels and antenna diversity;
`minimal` trades them for more clients in AP mode. This port is a
client, so `standard`, installed under the name Miller's firmware
table looks up for chip 0x4345 rev 6.

**Putting it on a card.** With the card mounted (on macOS it appears
under `/Volumes/`), from the project root:

    tools/pi-firmware.sh /Volumes/INFERNODE

fetches the three files at the pinned commit, refuses to install if a
hash does not match the manifest, copies them to
`/Volumes/INFERNODE/firmware/`, and hashes the copies on the card —
a FAT card that stored something other than what it was given
reports success to `cp` and fails later as `firmware load failed`.
It runs as whoever mounted the card and never asks for `sudo`.
`tools/pi-firmware.sh --verify /Volumes/INFERNODE` checks a card
that already has files; `--from DIR` installs from a local copy
without a network, which is how `tests/host/pi_firmware_test.sh`
exercises the verification path in CI. Repinning is a manifest edit
whose hashes come from a download at the new commit, never from
anywhere else; the manifest's header says how.

**What the kernel should print.** Miller's driver uploads the image
and reads it back before starting the dongle, so a wrong or truncated
blob fails loudly as `firmware load failed offset N` rather than as a
radio that never associates. A good upload ends with the dongle's
`ver` string — the image at the current pin identifies itself as
`43455c0-roml ... Version 7.45.265 (28bca26 CY) ... FWID 01-b677b91b`
— and `ether4330: addr` followed by the MAC. None of this runs under
QEMU: `raspi3b` has no CYW43455 and no SDIO function device, so the
harness can only show that nothing about the boot or the card on
SDHOST changed. The upload is a board test.

## SDIO on the Arasan, and the radio brought up to its firmware (WiFi milestone 2)

**Status: the Arasan SDIO path, the second Ethernet instance and the
absent-radio refusal are proven under QEMU; the radio itself has not
run on the board.** QEMU's `raspi3b` models the Arasan but hangs no
SDIO function device on it and has no CYW43455 at all, so everything
from CMD5 answering onward -- the backplane, the upload, the
firmware's first word -- is code that has compiled and been read, not
code that has run. The board test below is the first thing to do with
the serial cable, and until it has been done this section describes
intent, not fact.

**What the Arasan backend now speaks.** `emmc.c` gained the SDIO
command set Miller's driver asks of it, expressed through the `SDio`
flags that already existed: CMD5 `IO_SEND_OP_COND` (R4, no CRC),
CMD52 `IO_RW_DIRECT` (R5) and CMD53 `IO_RW_EXTENDED` (R5 with data).
CMD53 takes its direction from bit 31 of its own argument rather than
trusting the caller's flags, and is issued multi-block with the count
enabled whenever the last `iosetup` named more than one block, which
is how Miller's `emmccmd` decides it. CMD0 drops the bus width and
high-speed bit and returns the clock to 400kHz, because a card or
radio that has just been reset is at one bit whatever this end
remembers. The data mover waits for the buffer-ready bit once *per
block* rather than once per transfer: the Arasan's buffer holds one
block, reading past it does not fail, it returns the previous
contents, and the card path is the one-block case of the same loop.
Any command or transfer that fails resets the affected circuit
(`Srstcmd`, `Srstdata`) so the next command does not wait out its
bound behind an inhibited line, and a plain command timeout is kept
quiet, since that is how an empty slot or an absent radio presents.

**The register-write delay.** Miller's `WR()` pauses 2µs (fast
clock) or 20µs (identification clock) before every register write,
and the Linux `sdhci-bcm2835` driver documents why: the controller can
lose the second of two writes that land within two SD-clock cycles of
each other, a clock-domain crossing. The block path never showed it
because a read intervened between its writes; a CMD53 stream would
not be so lucky. `emmcwr()` now paces every control-register write.
The data port is exempt, as the same Linux comment records, so a
block is not paced word by word.

**The card interrupt.** `SDio` gained one entry, `cardintr(wait)`:
DAT1 pulled low by an SDIO function that wants attention. It is
polled a tick at a time (HZ is 1000 here) with `tsleep`, not
delivered through GPU IRQ 62, which stays masked; the kproc waiting
on it yields the core meanwhile. SDHOST sets the entry `nil`: no
SDIO device reaches that controller. Enabling the interrupt is the
change to make when the radio's throughput is what is being
measured, and not before.

**The radio driver, in two halves.** `ether4330.c` is the first
~1170 lines of Miller's driver: SDIO bring-up, the Sonics backplane,
the firmware upload and the command path to the running firmware.
The halves are split by *when a file can be found*:

- The **probe** runs at board init, from `boarddevprobe()`
  immediately after the card probe -- the radio's SDIO lines can only
  be driven by the Arasan and the Arasan is free only once `sdmmc.c`
  has moved the card to SDHOST, so calling it from there makes the
  ordering a fact of one file. It runs in `kmain`'s context with no
  scheduler, so it is written with return codes and `microdelay` and
  reports through the uart. It routes GPIO 34–39 to ALT3 (Miller: "not
  officially documented", and what Linux's device tree selects; 34 is
  the clock and gets no pull, the rest pull-ups), resets the Arasan,
  sends CMD0, CMD5 until the OCR's ready bit, CMD3, CMD7, sets the
  CCCR to high speed and four bits, the F1/F2 block sizes (64/512),
  enables F1, then scans the backplane: chip id, the core enumeration
  ROM, the ARM held, the 802.11 core reset, the RAM sized. Its verdict
  is one line: `ether4330: no radio` (two command timeouts, nothing
  answered CMD5), or `ether4330: chip 0x4345 rev 6 type N` followed by
  `ether4330: radio present, N KB of RAM; firmware loads when its files are named on ctl`.
  With `-DSDCARD_ARASAN` the controller is not free and the probe says
  so and returns.
- The **upload** runs when a process writes `firmware <bin> <nvram>
  <clm>` to `#l1/ether1/clone`, and the three paths are opened in that
  writer's namespace -- the same trick devether's `bind` verb uses --
  because the firmware is a file and a file is found in a namespace:
  on this system the card is mounted at `/n/dos` by init, long after
  board init, and a kernel process has no namespace at all. The kernel
  carries no path; osinit names `/n/dos/firmware/brcmfmac43455-sdio.*`
  right after mounting the card, and with no radio prints the driver's
  refusal in one line and carries on. Attaching `#l1` proves only that
  a radio is there; `ifstats` says `firmware: not loaded` until the
  verb has run. The firmware goes into the dongle's RAM from
  the base up, the condensed NVRAM at the top with a length-and-
  checksum word after it, and both are read back and compared
  (`Firmwarecmp`), because an upload that went wrong does not fail
  here, it fails later as a firmware that never answers. Then the HT
  clock, F2 enabled, the reader kproc started, the CLM table pushed
  through `clmload`, and `wlinit`: the MAC address, the constants the
  firmware wants, `UP`, and `ver`.

**Every wait is bounded.** Miller's core-reset and clock loops spin
without limit; here they poll a bounded number of times and error. A
firmware that loads and then does not answer is a five-second `tsleep`
in the binding process and an error, never a stuck kernel. A missing
radio costs two command timeouts at boot; a missing firmware costs the
bind that asked for it and one line naming the file and the three
places it was not. The boot continues in every case.

**`/net/ether1`.** `devether.c` now serves two instances the way Plan
9's does: `#l` is ether0, the USB path, untouched; `#l1` is ether1,
which a kernel link driver fills in with the vtable in
`os/port/etherif.h` (`attach`, `transmit`, `ifstat`, `ctl`,
`shutdown`, with `ctlr` and `ea` beside them). The instance is
recorded in the Chan's `dev` field at attach and copied by every
clone, so every entry point looks it up. `ether4330probe()` registers
whether or not it found a radio, so that `bind -a '#l1' /net` says
`ether4330: no radio` rather than finding no device -- the answer to
"why is there no ether1" is in the bind's error and the boot log
both. A kernel with no driver linked at all refuses `#l1` with
`Enodev`. In this milestone `transmit` and `ctl` were left `nil`: a
data write to ether1 refused with `Enodev` and the reader kproc
counted data frames and dropped them. Both are filled in by milestones
3 and 4, in the section after next; `ifstats` already carried the
`status:` line a supplicant polls, saying `unassociated`.

**Firmware, and why it is not here.** `brcmfmac43455-sdio.bin`,
`.txt` (NVRAM) and `.clm_blob` (regulatory) are Cypress binaries under
`binary-redist-Cypress` -- object form only, Cypress ICs only, no
derivative works -- and are not MIT, so they are not in this tree and
must never be packed into a hosted release ("placement is shipping";
the Pi card images carry them, see "Why the card" above). What is
committed is `tools/pi-firmware-manifest.txt`, pinning the commit of
`RPi-Distro/firmware-nonfree` they come from and the SHA256 of each,
and `tools/pi-firmware.sh`, which fetches them by that commit,
refuses anything that does not hash as pinned, and copies what passed
into `<card>/firmware/` under the names the driver expects. The `.bin`
is Raspberry Pi's "standard" build: linux-firmware's own image was
dropped from that packaging in 2025, and the "minimal" sibling trades
roaming and DFS for AP client count. Note the risk this carries:
Miller shipped 43455 support against the linux-firmware image of his
day, and this is a different build of the same firmware.

**What the harness proves.** Section 3g of `tests/host/baremetal_test.sh`
now also checks: the boot log carries `ether4330: no radio` and
`init: starting the shell` (both are unordered greps, so the shell
line is the evidence the probe did not stop the boot, not proof of
their order); osinit's `init: radio: ether4330: no radio`, the
driver's refusal of the firmware verb; the `-DSDCARD_ARASAN` kernel
says `ether4330: the Arasan holds the card` instead; the FAT shell
session runs `cat '#l1/ether1/addr'` and the check requires that
session's own error line, `cat: cannot open ... #l1/ether1/addr ...
ether4330: no radio` (devether selected instance 1 and the driver's
attach ran in the shell's process and refused with its own words),
while `#l/ether0/addr` in the same session still reads the USB
adapter's MAC, so ether0 is unchanged; and every check that existed
before -- the SDHOST card, the QMP bus test, both FAT sessions,
hot-plug, the network -- still passes. It cannot prove anything past
CMD5: there is nothing on QEMU's Arasan to answer it.

**The board test, exactly.** With the card holding the firmware
(`tools/pi-firmware.sh /Volumes/BOOT` on the host, or wherever the
card's FAT partition is mounted) and the serial console up:

1. Boot. Expect, after the `sd: sdhost: card ready` lines:
   `ether4330: chip 0x4345 rev 6 type N` and
   `ether4330: radio present, N KB of RAM; firmware loads when its files are named on ctl`.
   `ether4330: no radio` here means CMD5 was not answered: check
   `WL_REG_ON` first (below), then the ALT3 routing, before the SDIO
   path.
2. Wait for `init: /dev/... mounted on /n/dos` and the shell.
3. `bind -a '#l1' /net`. Expect, in order:
   `ether4330: firmware 609309 bytes loaded, verified` (the size in the
   manifest), possibly `ether4330: firmware ready`,
   `ether4330: addr b8:27:eb:xx:xx:xx` (a Raspberry Pi OUI), and the
   `ver` line, `ether4330: wl0: ... version 7.45.xxx ...`.
   `ether4330: firmware load failed offset N` means the read-back
   differed: the upload path or the RAM map, not the file.
   `ether4330: firmware does not answer` means the upload verified and
   the firmware did not start: NVRAM, the reset vector, or the wrong
   build.
4. `cat /net/ether1/addr` prints the same MAC without the colons;
   `cat /net/ether1/ifstats` prints `radio: present`, the chip line,
   `firmware: <ver>`, and `status: unassociated`.
5. `cat /net/ether0/addr` still prints the USB adapter's MAC: ether0
   was not disturbed.

**What only the board can prove, and what to suspect first.**
`WL_REG_ON` on the 3B+ is on the firmware's GPIO expander (Linux's
`wifi_pwrseq` uses `expgpio 1`), not a BCM GPIO; this driver never
touches it, on the assumption -- Miller's, since he shipped 43455
support -- that the firmware leaves it asserted. If CMD5 is never
answered, drive expander pin 1 through mailbox tag `0x00038041`
(`SET_GPIO_STATE`, pin 128+1) before blaming the SDIO path. Whether
the pads follow the ALT3 write; whether the write pacing is enough at
25MHz; the per-block PIO of a multi-block CMD53 against the real
state machine; the CCCR high-speed bit with the host clock left at
25MHz (Miller's arrangement); and whether Raspberry Pi's standard
firmware build answers Miller's command sequence as linux-firmware's
did. High-speed (50MHz) and the card interrupt line are deliberately
not attempted: they are the changes to make once the polled 25MHz
path has run.

## Frames, the scan, and joining a network (WiFi milestones 3 and 4)

The dongle has been up and answering commands since the milestone
above. What it could not do was move a byte of anyone's traffic, say
what networks were in range, or associate with one. This is all three,
and it is the last of the kernel's side: after it, what is missing
between a Pi and an address on a WiFi network is a supplicant and a
DHCP client, and both of those are Limbo programs outside the kernel.

*Both exist now.* The supplicant is `appl/cmd/ip/wpa.b`; the DHCP
client is `appl/lib/dhcpclient.b`, which `ip/dhcp` loads. Until
2026-09-06 that library was a `module/dhcp.m` interface with no source
anywhere in the tree, so the `ip/dhcp` this document and
`docs/WIFI-WPA2.md` both end with failed with "module not loaded" —
a board with an associated, keyed, frame-passing radio and no way to
ask for an address. See `dhcpclient(2)`.

**The frame path.** Out, the discipline is the firmware's. Every
packet the dongle sends up carries a credit window byte and a
flow-control mask, and the host may send only while its own sequence
number differs from that window and bit 2 of that mask is clear.
`txstart` drains `edev->oq` under those two conditions, prepending an
SDPCM header (length, its ones-complement check, the sequence number,
channel 2 for data, and the offset to the payload) and a four-byte BDC
header, and writing the result over SDIO function 2. The Block is
padded at the front so the payload keeps its four-byte alignment on
the bus. The window pair is written by the reader process and read by
the transmitter, so it is held under a spin lock, and the reader
restarts a drain that stopped on a closed window -- without that, a
queue that stopped would wait for the next *write* to notice the
firmware had made room, which on a flow that is only receiving is
never. A frame that fails to reach the dongle halts the write frame
and drains the frame count before the next is offered: the
alternative is not one lost packet but a channel that has lost its
framing.

In, `rproc` strips both headers -- the SDPCM header says where the BDC
header begins, and the BDC header's fourth byte says how many
four-byte words of its own follow -- and hands the Ethernet frame to
`etheriqb()`, which is `etheriq()` for a caller that already has a
Block: it gives the original to the last conversation whose type
matches and copies for the others. A frame with no room for its own
headers plus an Ethernet header is dropped and counted, since both
offsets arrived over the air.

Link state reaches `nif.link` from the firmware's events and from
nowhere else: `E_LINK` down, `E_DEAUTH`, `E_DEAUTH_IND` and
`E_DISASSOC_IND` all lower it and send end-of-file to every
conversation carrying `0x888e`, which is how a supplicant blocked on
a read of its EAPOL conversation learns the association has gone.

Frames written to an interface whose firmware was never loaded are
dropped and counted, not left queued: `devether` puts the Block on
`oq` before it calls `transmit`, so the alternative is a queue that
fills once and blocks every writer for ever.

**The scan is a file, and the record format is an interface.** A
conversation asks for a scan by writing `scanbs <secs>` to its own
ctl and reads the results from its own data file; the radio stops
sweeping when the last such conversation is closed. That mechanism is
netif's already (`Netfile.scan`, `Netif.scanbs`), so the driver
supplies the hook and the records. There is no `scan` file and no
`scan` command: holding a conversation open is the request.

One line per network, six space-separated fields, most significant
first, per `docs/9p-data-conventions.md`:

```
bssid chan signal noise auth ssid
```

| field | form |
|---|---|
| `bssid` | twelve lower-case hex digits, no separators -- the form `%E` prints, `/net/ether1/addr` holds, and the key verbs accept back |
| `chan` | channel number, decimal |
| `signal` | RSSI in dBm, signed decimal |
| `noise` | phy noise floor in dBm, signed decimal |
| `auth` | one word: `open`, `wep`, `wpa`, `wpa2`, or `wpa+wpa2` |
| `ssid` | **the rest of the line**, verbatim, because an SSID may contain spaces |

```
b827eb9f19db 6 -47 -92 wpa2 The Lab
0011223344ff 11 -71 -94 open
```

A hidden network ends the line after `auth`, so there is never a
trailing space to trip a reader that splits on one. A reader
tokenizes the first five fields and takes the remainder of the line as
the ssid.

Plan 9's driver emits `;`-joined `attr=value` tuples here. This is the
same information in the form the rest of this namespace uses, and the
choice is deliberate rather than inherited: all six fields are present
on every record, so naming each one buys nothing, and the one field
that cannot be a fixed column is last, which is what makes `tokenize`
work at all. **The format is stable**: a supplicant is being written
against it.

Control characters in an SSID become `.` before the record is
written. Without that, an access point can name itself with a newline
and forge as many records as it likes in a file whose entire contract
is one network per line. Every offset taken out of the firmware's
`bss_info` is bounds-checked against the length the firmware declared,
for the same reason.

**Joining.** The dongle is FullMAC: it associates, and there is no
state machine here for authentication frames or four-way handshakes.
The host names a network, says what protection to expect, and hands
over keys a supplicant derived. The verbs go to a conversation's ctl
file -- netif serves `addr`, `clone`, `stats` and `ifstats` at the top
of an interface and puts `ctl` inside each numbered conversation, so
there is no top-level ctl to write to -- and are reached through
devether's fallthrough after netif has had its own (`connect`,
`promiscuous`, `scanbs`, ...).

| verb | meaning |
|---|---|
| `firmware <bin> <nvram> <clm>` | name the three files, resolved in the writer's namespace |
| `essid <name>` | join this network; `default` clears the name |
| `channel <n>` | 0–16; 0 lets the firmware choose |
| `crypt off\|none\|wep\|on` | what protection to expect |
| `auth <hex ie>` | the RSN (`30...`) or WPA (`dd...`) information element a supplicant built |
| `join <essid> <chan> <crypt\|hex ie>` | all of the above at once |
| `key1`…`key4 <wepkey>` | a WEP key, 5/13 characters or 10/26 hex digits |
| `txkey <bssid> <cipher>:<hexkey>@<iv>` | the pairwise key |
| `rxkey0`…`rxkey3 <bssid> <cipher>:<hexkey>@<iv>` | a group key, by id |
| `rxkey <bssid> ...` | accepted and does nothing: the pairwise receive key is the one `txkey` installed |
| `debug <n>` | dump packets to the console |

`<cipher>` is `tkip` or `ccmp`; `<iv>` is the replay counter in hex;
`<bssid>` is twelve hex digits, with or without `:` separators. The
vocabulary is Plan 9's `wifi(3)`, deliberately: a supplicant written
against that manual page writes these same bytes.

`ifstats` is what a supplicant polls:

```
radio: present
chip: 0x4345 rev 6
firmware: wl0: Aug 29 2023 01:47:08 version 7.45.265 (28bca26 CY) FWID 01-b677b91b
firmware bytes: 609312
channel: 0
essid: The Lab
bssid: b827eb9f19db
crypt: wpa2
scan: 0
oq: 0
txwin: 4
txseq: 2
status: associated
```

`status:` takes exactly three values -- `unassociated`, `connecting`,
`associated` -- and they are Plan 9's words because that vocabulary is
the contract. `bssid:` is read back from the firmware on a successful
join rather than taken from the scan, because one SSID may be answered
by several stations and the pairwise key derivation needs the one that
actually answered. `txwin:` and `txseq:` are there so that "frames
stopped" can be told apart into "no credit left" and "nothing to
send".

Two deliberate departures from Plan 9's driver, both about failing
honestly. The wait for an association is **bounded** at five seconds
and the timeout is its own error, where the original sleeps until the
firmware speaks -- on a network that is not there, that is a write to
a ctl file that never returns, which is not a diagnosis. And arguments
are parsed and refused **before** a running firmware is required, so a
mistyped Ethernet address is `bad ether addr` on any machine rather
than an answer that depends on how far the boot got; the two ways to
have no firmware -- no radio at all, and files never named -- are
different errors because they have different fixes. Five seconds is a
bound, not a measurement: if a real AP is slower than that on this
board, raise `Jointimeout` and say so here.

`parseether()` had been declared in `os/port/lib.h` since the tree was
imported and defined nowhere. The key verbs are its first caller, so
it is defined now, in `devether.c` where Plan 9 keeps it.

**What the harness proves, and what it cannot.** QEMU's raspi3b has no
CYW43455 and no SDIO function device of any kind, so **nothing under
QEMU says anything about frames, scanning or associating**. Section 3j
of `tests/host/baremetal_test.sh` proves the file interface instead,
in a kernel built with `-DETHER4330STUB` -- which declares the radio
present without probing for it and does nothing else, because with a
real probe the attach refuses and the whole tree beneath `#l1` is
unreachable, so the alternative to the variant is not a weaker test
but no test of the interface at all. In that kernel the session binds
`#l1`, reads `ifstats` (all twelve lines, including `status:
unassociated`, `crypt: off`, `bssid: 000000000000`), and writes eight
ctl verbs, each preceded by a marker so its answer is attributed to
it rather than to the session as a whole:

- `essid`, `scanbs`, `crypt` and a well-formed `txkey` are refused
  with `ether4330: firmware not loaded` -- they are known verbs that
  got as far as needing hardware;
- `txkey zz ...` is refused with `bad ether addr` and `auth 3014`
  with `bad wpa ie syntax`, on the argument, before any firmware is
  required;
- `channel 99` is refused with `bad channel number`;
- `wibble 1` is refused with `unknown control message` — **the
  control**: without it, an empty switch would produce that same
  message for all nine and every other check would still pass;
- and `ifstats` read again afterwards still says `crypt: off`,
  `channel: 0` and `status: unassociated`, so nothing that was
  refused changed the interface on its way out.

Every string asserted there is produced by a write that session made.
None is grepped out of the boot log, which is how an earlier check in
this file came to assert a string the boot already printed and could
therefore never fail.

**The board test, exactly.** Continues from the milestone-2 procedure
(card carrying the firmware, serial console up, through step 3's
`ether4330: addr ...`). Ten metres from an access point:

1. `bind -a '#l1' /net`; `cat /net/ether1/ifstats` shows
   `radio: present`, `firmware: wl0: ...`, `status: unassociated`.
2. The scan. A conversation must stay OPEN for the sweep to keep
   running -- netif clears the scan flag and stops the radio when the
   last opener of that conversation closes it -- so the request and
   the read must overlap. `cat /net/ether1/clone` prints a
   conversation number, call it *N*; then

   ```
   {echo scanbs 5; sleep 60} > /net/ether1/N/ctl &
   cat /net/ether1/N/data
   ```

   The block holds the ctl file open for a minute while `cat` reads
   the results, and `cat` blocks between sweeps: interrupt it after
   the first. Expect one line per access point, arriving in a burst
   about five seconds apart:
   `b827eb9f19db 6 -47 -92 wpa2 The Lab`. **Acceptance: more than
   zero lines, the lab AP's BSSID among them, and every line
   splitting into at least five fields.** No lines and no error means
   the escan command was accepted and no `E_ESCAN_RESULT` event
   arrived: turn on `echo debug 1 > /net/ether1/N/ctl` and look for
   channel-1 packets.
3. `echo crypt off > /net/ether1/N/ctl` then
   `echo essid <open network> > /net/ether1/N/ctl`. Expect the write
   to return without error within five seconds, and
   `cat /net/ether1/ifstats` to show `status: associated`,
   `essid: <name>` and a non-zero `bssid:`. `ether4330: network not
   found` means the firmware swept and did not see it (try step 2's
   scan again); `ether4330: join failed` means it saw it and the
   association was refused; `ether4330: the firmware did not report
   an association` means five seconds passed in silence, which is the
   new bound and not a hang.
4. Frames. From the shell, with the interface associated, bind an
   ipifc to `/net/ether1` and give it an address on the AP's subnet
   (osinit does this for ether0 today; the ether1 equivalent is one
   line of the same shape), then `ping <the AP>`. **Acceptance:
   replies.** `cat /net/ether1/ifstats` after it: `oq: 0` (the queue
   drained) and `txseq` advanced. `txseq` stuck equal to `txwin` is
   the credit window closed and not reopening -- the flow-control
   restart in `rproc` is the code to look at.
5. `cat /net/ether1/stats` for the counters; a non-zero `oerrs` with
   traffic flowing means frames are being dropped in `txstart`, which
   at this stage means `packetrw` failing.
6. Pull the AP's power. Expect `status:` to return to `unassociated`
   within a few seconds (the firmware's `E_DEAUTH`/`E_LINK`), and any
   reader of a `0x888e` conversation to see end-of-file.

**What only the board can prove.** All of the above. Also: whether the
credit window ever actually closes under load on this firmware build
(if it never does, the flow-control restart path is untested code);
whether a multi-block CMD53 write of a 1514-byte frame goes through
the Arasan's FIFO at 25MHz without the pacing problems Miller warned
about; the throughput the polled path reaches, which should be
measured and recorded here as the USB work was; whether
`E_ESCAN_RESULT` records from Raspberry Pi's firmware build carry the
same `bss_info` offsets Miller's driver reads; and the WPA2 path
end to end, which needs the supplicant that is being written against
the verbs above.

## The WPA2 supplicant (WiFi milestone 5)

**Status: the cryptography and the handshake are proven against
published test vectors and a synthetic capture on the host; nothing has
spoken to an access point.** No build machine has a radio, and QEMU's
`raspi3b` has no CYW43455, so what can be proven off the board is
exactly the arithmetic — and the arithmetic is where a supplicant goes
wrong silently, so proving it is worth the trouble. The board test
below is the whole of the remaining evidence.

**Why a supplicant at all, on a fullMAC part.** The dongle's firmware
scans, authenticates and associates by itself; `ether4330` publishes the
result as an ethernet interface and the 802.11 layer is invisible above
it. What the firmware cannot do is prove the machine knows the network's
passphrase, because the passphrase is not the radio's to hold — the
whole point of a pre-shared key is that possession of the radio is not
possession of the network. That proof is the four-way EAPOL handshake:
four frames of ethernet type `0x888e` exchanged with the access point
after association, ending with a pairwise key and a group key handed
down to the firmware through ctl. Mechanism in the kernel, policy
outside it: the driver moves frames and installs keys, and a Limbo
program decides which network, which passphrase and what to do when the
link drops.

**The shape.** `appl/lib/wpakey.b` is the arithmetic and the state
machine, written as a pure function of the frames that arrive:
`Supp.recv` takes one received frame and 32 fresh random bytes and
returns the list of things its caller must then do — a frame to send, a
ctl line to write, a pause to observe. It opens no file, reads no clock
and installs no key. `appl/cmd/ip/wpa.b` is the I/O and the policy: it
opens the conversation, waits on `ifstats`, asks factotum for the
passphrase, and performs whatever `recv` returns. The split is not
tidiness; it is the only reason any of this could be tested before
hardware existed, and `tests/wpa_test.b` drives an entire association
through it with no radio.

**The contract with the driver**, which is what to check if the two
halves disagree:

- the interface is `/net/ether1` (`#l1/ether1` before it is bound);
- a conversation comes from opening `clone` and reading back its number;
  `netif` puts `ctl` inside the conversation, not at the top of the
  interface;
- `connect 0x888e` on that ctl selects EAPOL frames, which arrive on the
  conversation's `data` file complete with their 14-byte ethernet
  headers and go out the same way;
- `essid <name>` and `auth <hex RSN IE>` on that ctl, in that order,
  because the driver joins on the essid it already has when the element
  arrives;
- `ifstats` carries `essid:` and a `status:` line reading `unassociated`,
  `connecting` or `associated`;
- keys go in as `rxkey <bssid> ccmp:<32 hex>@0`, then message 4, then a
  100ms pause, then `txkey <bssid> ccmp:<32 hex>@0`, then
  `rxkey<n> <bssid> ccmp:<32 hex>@<hex RSC>`. Addresses are twelve
  hexadecimal digits with no separators; the initialisation vector after
  the `@` is hexadecimal with no `0x` and no leading zeros.

The order of those key writes is not arbitrary and is asserted by the
test: message 4 has to leave under the old key, so the receive key goes
in before it and the transmit key after it.

**What is not implemented, deliberately:** WPA3/SAE, WPA enterprise
(802.1X/EAP — `aux/wpa`'s TLS tunnels are a large amount of plumbing for
a home network), WPA1/TKIP (refused with a diagnostic rather than half
done), roaming, PMKSA caching and protected management frames. The full
list, with what each failure looks like, is in `docs/WIFI-WPA2.md`.

**The passphrase comes from factotum**, as
`proto=wpapsk role=client essid=<name>`, which needed a new protocol
module (`appl/cmd/auth/factotum/proto/wpapsk.b`). It is not an argument,
because arguments are readable through `/prog`, and not a file in the
tree. Plan 9's factotum derives the pairwise transient key inside
itself so that only a session key ever leaves; ours hands out the
passphrase, to a program running as the same user that could read the
key file anyway. Moving the derivation inside is the improvement to make
when there is a second consumer to justify widening the interface.

**What has been proven off the board.** `tests/wpa_test.b` pins every
piece of the cryptography to a published vector and drives a whole
four-way handshake from synthetic frames, asserting the exact bytes of
both replies and the exact ctl lines in the exact order.
`tests/host/wpa_join_test.sh` covers the other half by building an
interface out of plain files -- `addr`, `clone`, `ifstats` and a
`0/data` holding one real message 1 -- putting the passphrase in a
running factotum and running `ip/wpa` against it: the conversation, the
number read back from `clone`, the `connect`, `essid` and `auth` writes,
the `ifstats` parsing and the wpapsk protocol are exercised rather than
reasoned about, and message 2 is checked by recomputing its integrity
check from the nonce the supplicant actually drew from `/dev/random`. A
wrong passphrase fails it. Both run in CI.

**Board test.** With the firmware loaded and the radio up (milestone 2's
test passing), a WPA2-PSK access point in range, and the serial console
up:

1. `bind -a '#l1' /net`, then `cat /net/ether1/ifstats`. Expect
   `radio: present`, the chip line, a `firmware:` version and
   `status: unassociated`. If `firmware: not loaded`, stop: this
   milestone cannot be tested and milestone 2 is what failed.
2. `echo 'key proto=wpapsk role=client essid=<name> !password=<secret>' >/mnt/factotum/ctl`.
   Nothing is printed. `cat /mnt/factotum/ctl` must then list a line
   with `proto=wpapsk` and no password.
3. `ip/wpa -s '<name>' /net/ether1 &`. Expect, in order:
   - `wpa: /net/ether1: network <name>` — check the name is exactly
     the network's, since it is the salt of the key derivation and a
     wrong one fails identically to a wrong passphrase;
   - `wpa: associated; starting the four-way handshake`, within a few
     seconds. `wpa: still waiting for the radio to associate` repeating
     means the firmware never joined: the supplicant is not the problem,
     `status:` in `ifstats` is where to look;
   - `wpa: pairwise receive key accepted`
   - `wpa: pairwise transmit key installed`
   - `wpa: group key <n> installed`
   All five within about a second of each other. `wpa: bad MIC` instead
   of the third line means the passphrase or the network name is wrong;
   it is the only common cause.
4. `cat /net/ether1/ifstats` again. `status: associated`, and the driver
   should now report `crypt: wpa2`.
5. Clone an IP interface, bind it to the radio, and ask for an
   address -- `ip/dhcp` takes an ipifc directory, not an ether device:
   `` n=`{cat /net/ipifc/clone} ``, `echo bind ether /net/ether1 >
   /net/ipifc/$n/ctl`, `ip/dhcp /net/ipifc/$n`. Expect an address, and
   `ip/ping <gateway>` to answer. This is the only step that proves the
   keys the firmware was given are the keys the access point is using:
   everything before it would look identical with a transmit key that
   encrypts to noise.
6. Take the access point down, or walk out of range, for ten seconds.
   Expect `wpa: link lost; re-associating`, then the same five lines
   again when it returns, and DHCP to still hold. This is the path that
   is easiest to get wrong and impossible to test off the board: the
   replay counter and the key-installation gate have to be reset, or the
   second handshake is refused as a replay of the first.

**What only the board can prove.** Whether the driver's `auth` verb
accepts the RSN element this program builds and puts the dongle into
WPA2 mode; whether `txkey`/`rxkey` reach `wsec_key` in the shape the
firmware wants; whether the initialisation-vector format (`@` followed
by hexadecimal, no `0x`) is parsed as intended; whether EAPOL frames
survive the conversation in both directions with their headers intact;
whether an access point's message 3 carries the group key as the KDE
this parses; and whether re-association after a deauthentication
produces a clean second handshake rather than a wedged one. Every one of
those is a place where the two halves of the contract above could
disagree without either being obviously wrong.


## The console is on the mini-UART, and the PL011 is a file (Bluetooth milestone 1)

`docs/BLUETOOTH.md` is the design; this is what landed for its first
milestone and what QEMU could and could not show about it. Nothing
below has run on the board yet.

**What changed.** The console moved from the PL011 (UART0) to the AUX
mini-UART (UART1), on the same header pins -- GPIO 14/15 carry either,
on ALT0 or ALT5 -- so the cable does not move. The PL011 is now
`/dev/eia0`, the radio's HCI UART on GPIO 32/33 with CTS/RTS on 30/31,
which is where the Pi 3's device tree wires it. Both are served by `#t`,
Inferno's own `os/port/devuart.c`, which this tree had until the
migration commit deleted it with the rest of the 32-bit `os/`; it is
back with the embedded locks named (the de-anonymization rule above),
and `man/3/eia` is its interface. The two `PhysUart`s under it are
`uartmini.c`, from 9front's `bcm/uartmini.c` (MIT), and `uartpl011.c`,
which is the register code `uart.c` ran polled since the first boot
plus what a radio needs and a console never did: hardware flow control
(`m1` sets RTSEN|CTSEN), the receive-timeout interrupt so a lone HCI
byte does not wait for company, a correct FBRD, and error counters.

**Console input is interrupt-driven now.** The 10ms polling kproc in
`main.c` is gone; `#t`'s console Uart delivers each byte from the
mini-UART's IRQ through `consuartputc` (`uart.c`: CR to NL, echo,
`kbdputc`). Output stays polled and synchronous, on purpose -- it is
the panic path -- and `printq` is still never set. The board notes'
warning that scripted writes lose everything past 16 bytes was this
poll against the PL011's FIFO; it should be gone, and the harness's
154-byte line is the assertion to run on the board to say so.

**The clock is asked for, not assumed.** The mini-UART divides the VPU
core clock, which the firmware scales unless `config.txt` pins it.
`miniconsinit()` asks the mailbox for the rate before it prints a
character -- nothing printed with the wrong divisor is readable,
including the complaint -- and the banner says what it used. QEMU's
model reports 350MHz. The PL011 asks for `Clkuart` the same way and
disbelieves anything under 16MHz, because QEMU reports 3MHz for it, a
model constant; status says `clock(firmware)` or `clock(default)`.

**The transmit interrupt is level.** PL011 TXI is asserted for as long
as the FIFO is at or below its trigger, i.e. for ever with nothing to
send. `uartpl011.c` enables it only in `kick()` when bytes remain and
masks it when they are drained, as the mini-UART driver does with
TxIen. QEMU's model asserts it once, so an always-on TXIM would have
passed every check here and pinned a core on the board.

**What the harness shows (QEMU 9.2.4).** Banner on the second
`-serial`; `#t` binds at `/dev` with six files; `eia1status` reads
`b115200 c0 d0 e0 l8 m0 pn r1 s1`; `eia0ctl` takes `b921600` and `m1`
and refuses `zzz` with *bad arg*; bytes written to `/dev/eia0` come
back through the receive interrupt from a socket peer, twice, in
order; the long line arrives whole. The port is held open across the
session by a background `sleep 40 <> /dev/eia0`, because `#t` enables
on first open and disables on last close, and a receiver disabled
between two commands drops the peer's echo -- which is not a bug but
how a program that owns a port has to hold it.

**What the board showed (2026-09-13/14, two sessions).** The console
came up clean on the mini-UART at 115200 on the first boot, read by a
passive serial capture with no garbage. The core clock the mailbox
reports with `enable_uart=1` is **400MHz**, not the 250 the recipe
above predicts for a Pi 3 -- on this firmware `enable_uart=1` pins the
core clock at its *maximum* rather than its minimum, and it holds
under load either way. The driver asked rather than assumed, so the
divisor was right without anyone noticing, which is the argument for
asking. `#t` binds, `/dev/eia0` opens, GPIO 30-33 go to ALT3 on first
open (not at boot: the pins are the port's while it is open and
inputs otherwise, so a boot-time listing does not show them), and the
PL011's receive path works on silicon: `eia0status`'s third and fourth
lines count interrupts, bytes in and out, bytes staged into the queue
and bytes handed to readers, and they agree.

Two things looked like hardware gaps at first and were not:

- **The controller does not transmit until its CTS is asserted.** With
  `m0`, `eia0status` reads `cts(0)`, the HCI Reset goes out and nothing
  comes back; with `m1` it reads `cts(1)` and the Command Complete
  arrives at once. hciattach sets CRTSCTS for bcm43xx for the same
  reason. `bt9p` now writes `m1` to the ctl file beside any serial
  transport it opens, so the runbook has no manual step for it.
- **A `bt9p` started from the network console outlives the session**
  -- every process does, that is what the forked namespace means --
  and keeps the port open and *reading*. The next session's `bt9p`
  opens the same port, sends its Reset, and the reply is read by the
  first one: `eia0status` shows `rx` and `read` advancing by exactly
  the seven bytes of a Command Complete while the new instance times
  out. It presents as "the second open never works". `kill Bt9p
  Bthci` first; `ps` lists the survivors by module name.

One firmware fact that was a gap, now closed: **the mailbox's reply word
can trail its mailbox reply.** `SET_GPIO_STATE` for an expander line
came back with the buffer's code word still 0 while the line itself had
changed, so `#G/gpio/128/level` said *firmware refused* and lied.
`mboxcall` now waits for a non-zero word, paced at 10us between looks
because a tight loop of cache operations on the line was observed never
to see it; it lands inside a millisecond. Twenty-two of a boot's calls
were late that way before anyone looked. QEMU's model writes the buffer
before it answers, so nothing of this was visible there.

**First light, as it actually runs** (network console; one session,
because the mount dies with it):

    ; bind -a '#t' /dev
    ; bind /tmp /mnt
    ; bt9p -t /dev/eia0
    ; echo 'firmware /n/dos/firmware/BCM4345C0.hcd' > /net/bt/ctl
    ; echo up > /net/bt/ctl
    ; cat /net/bt/status
    up 1
    addr 43:45:c0:00:1f:ac
    name BCM43455 37.4MHz Raspberry Pi 3+-0190
    hci 5.0 lmp 5.0 manufacturer 305 (Cypress)
    ...
    firmware /n/dos/firmware/BCM4345C0.hcd (uploaded 323 records)

The card also needs `dis/auth/proto/btlink.dis` and `btpin.dis` beside
`wpapsk.dis` -- factotum loads a protocol from `/dis/auth/proto/` by
name, and without them a link key can be stored but never found, so
pairing works and reconnection re-pairs every time, silently.

**At boot.** `osinit` starts `bt9p` when the card has `/n/dos/bt`, a
file of `ctl` lines written in order once the tree is served:

    firmware /n/dos/firmware/BCM4345C0.hcd
    up
    bdaddr b8:27:eb:ca:4c:8e
    name infernode
    class 0x000104
    pairable on
    discoverable on
    baud 3000000

`baud` after `up`: the controller answers at 115200 out of reset, and
the patch keeps it there. At 115200 an L2CAP stream runs at about
94 kbit/s, and the controller sits with its buffers full for as long
as one lasts; at 3 Mbaud, as Linux runs it, about 1.1 Mbit/s. The
PL011 then needs real flow control: its receive interrupt stops taking
from the FIFO when the 8 KB stage is full, so RTS drops and the
controller waits (`held(n)` in `/dev/eia0status`), where before the
stage overflowed and the bytes were dropped (`berr(n)`, 852619 of them
in one push before the fix).

No file, no Bluetooth. The mount is made before the shell starts, so
the console, the network console and the desktop all see `/net/bt`;
the firmware and radio follow in a thread the shell does not wait for,
and the console prints `init: bt: <addr>` when they are done. factotum
is the WiFi join's, through `#sfactotum` at `/tmp/factotum`, or one
started for the purpose when there is no WiFi. From then on Inferno's
own `listen(1)` and `dial(2)` are the interface:

    ; listen -A 'bt!*!spp' sh -c 'echo hello from infernode; cat' &

and a Linux RFCOMM client on channel 1 gets the greeting, over a link
secured with the key stored at pairing. (Whether a shell should ever
be behind that `listen` is the card's decision, not this program's:
anyone who can pair can connect.) Started by hand from a
network-console session instead, `bt9p` outlives the session while its
mount does not, so nothing can reach it and the next one fights it for
the port; from the serial console it works, in the boot namespace.

Before the `.hcd` the ROM answers as `BCM4345C0`, HCI 4.1, address
`aa:aa:aa:aa:aa:aa`; after it, the name and version above and the
address `43:45:c0:00:1f:ac`, which is the *patch's* default, not the
board's -- Linux writes one derived from the board serial with a vendor
command, and so will we (`bdaddr` on `ctl`, not yet written). Name the
firmware before `up`: `up` is what uploads it. `BT_ON` (`#G/gpio/128`)
is high at boot with `disable-bt` gone; `echo 0`, `echo 1` power-cycles
the radio and the ROM answers afterwards. With the development host's
own controller behind `tools/hci-h4-bridge.py` and a hosted `bt9p` on
it: the board's `scan` found the host at -33dBm with its name; the host
dialled `bt!<board>!4099` through the kernel's `dial(2)`, the board's
`listen` accepted, and *hello-from-hephaestus* / *pong from pi* crossed
the air. Nothing above L2CAP has been tried on silicon, and no third
party's device has been paired.

## Next

Revised 2026-09-05 from a review of the branch's 49 commits against the
tree, file by file, rather than from the commit messages. The previous
version of this list was written before the board arrived and had
drifted badly: it still called the JIT, LAN78xx and `os/ip` outstanding.
All three are done. What the review found instead is below, and the
ordering principle is: **make what exists correct and tested before
adding hardware.** Every item names the code so it can be checked
rather than believed.

The port lives on `feat/baremetal-pi`. `master` has no `os/` directory,
and no workflow in `.github/workflows` runs the harness. Until tier 2
is done, "it works" means "it worked on one board and one developer's
QEMU". *(Since then the port has been merged to `master` (#587), and
`.github/workflows/baremetal.yml` runs the harness.)*

*Later the same day:* tier 1 was worked through, one branch per item,
each reviewed adversarially and re-run through the harness before it
was merged. Items 1, 2, 5 and the four non-SMP bullets of 6 are done;
4 is done except for the board; 3 is half done (the namespace, not the
user). Each carries a harness check that fails on the unfixed tree.
The merged tree passes 194 checks against 152 before, and the hosted
suite still passes with the JIT on. Every "DONE" note below says what
was verified and what was not; the board has run none of it yet.

*Stock taken 2026-09-13, after a day on the board.* Everything in this
paragraph was measured on the Pi 3B+, and the numbers replace earlier
ones taken under QEMU or by inference. Where a measurement contradicts
a note below, this paragraph is the correction and the note is left
standing so the reasoning that led to it can be read.

- **Inbound bulk TCP did not work at all** -- not slowly, not
  intermittently: any transfer whose frame exceeded 1510 bytes on the
  wire delivered zero bytes while the sender retransmitted to death.
  `etherusb.b` wrote `MAC_RX`'s max-size field as `Maxframe` (1514),
  and the LAN78xx compares that against the frame INCLUDING the FCS it
  is simultaneously told to strip, so standard 1514-byte frames were
  dropped by the MAC where no driver counter can see them. Fixed by
  adding the FCS length (`e9ac55de7`), A/B'd against the previous
  kernel with the running image verified from `/dev/bootimage`.
  Everything small -- DHCP, ARP, ICMP, 9P stat and walk, a console
  line -- had always worked, which is how this went unnoticed. #608.
  **There is no regression test for it in the tree**; QEMU's
  `usb-net` is RNDIS and cannot express it. Item 7 should start here.
- **Throughput, re-taken (item 13's ledger is superseded).** Both
  directions are ERRATIC, and were on the original kernel too: outbound
  41-103 Mbit/s, inbound 10-24, run to run, same payload. The "12.4
  MB/s" recorded below was three consecutive lucky runs quoted as a
  figure. The cause is now localised with the controller's own
  counters (`dump` on `/usb/usb/ctl`, `rxstats` on `ether0`'s ctl):
  a 9 KB read costs ~76 channel operations -- about four per 512-byte
  USB packet, each an interrupt and a sleep/wake -- and at idle the
  reader polls at exactly 1000 bulk INs/s. The 200 ms channel timeout
  pathology is NOT occurring (one in 37 s). The fix is item 10, and
  `etherusb.b`'s own note names it: zero-length-packet awareness in
  the DWC read path. Wifi over SDIO measured 37 out / 38 in Mbit/s --
  symmetric, and better inbound than USB ethernet -- which confirms
  the cost is in the USB path, not `os/ip`. #610.
- **Item 2 is done, and its diagnostic is wrong.** `smpticks()` prints
  `cpu1 +0` on every boot; a steady-state measurement shows all four
  cores at 999 Hz. It samples a 200 ms window before cpu1's first tick
  has landed and reports a transient as a defect. Item 13's "waits on
  item 2" blocker therefore does not exist.
- **WiFi (item 6) joins, keys, and now survives a drop.** The stored
  credential is a 64-hex PSK (`wpakey->pmkfor`), so the card holds no
  passphrase. The supplicant never re-joined after a link loss -- a
  join is an effect of writing the ctl and nothing re-issued one --
  and one drop ended the link until a reboot. Fixed in `ip/wpa`
  (`6d039cdf6`, `66aaa3927`): the latched essid is cleared before the
  element and name are written, and only for a link that has keyed
  once; boot flakes keep osinit's kill-and-restart, and osinit's
  per-try budget is 90 s. Verified under a NATURAL drop, twice; drops
  forced by writing the ctl go through `wljoin()` and never notify
  the supplicant, so every forced test is void. The drops themselves
  were the access point's idle timer: with both interfaces on one
  subnet the route table gave ethernet the `/24`, the radio never
  transmitted, and JANSOM_5G deauthenticated a silent station every
  8-12 minutes; radio-only for 35 minutes, no drop. A deployed
  wifi-only board never provokes this. #614.
- **memfs grew its block table by exactly one write's worth, every
  write.** Quadratic; 2.15x at 2 MB widening to 6.2x at 6 MB, fixed by
  doubling (`e3c610839`) with the store accounting moved to a field
  that means what it says, and a shell test that fails when the refund
  is wrong. #609. Earlier figures of 150-191 KB/s in that issue were
  an artifact of polling the board from a second console session while
  measuring; the real unpatched rate was 3.9 MB/s.
- **The console moved to the mini-UART and it works on the board**
  (#620 merged, #615): clean at 115200 off a core clock the mailbox
  reports as 400 MHz, not the 250 expected under `enable_uart=1`. The
  Bluetooth controller does not yet answer an HCI Reset: nothing routes
  the PL011 to GPIO 32/33 (ALT3), and the firmware refused the
  `BT_ON` expander write that QEMU's model accepts. Both are recorded
  on #615 with the raw output.
- **tryboot's firmware flag is refused on this board** (`tryboot:
  firmware did NOT acknowledge the reboot flags`), where QEMU's
  mailbox test passes. Item 4's board half is therefore not done; A/B
  is by `config.txt` swap and rename, which works and is what every
  kernel today went through.
- **Uncommanded reboots**: four to six between noon and 17:18, none
  in the six hours after. Nothing recorded them -- `/tmp` is memory
  and the network console dies with the board. A read-only serial
  capture with boot and reset-cause marking now runs continuously on
  the host, alongside a soak that samples wifi state, interfaces,
  ethernet errors, process count, `/dev/memory` and throughput every
  minute. The next one will explain itself.
- **Loop costs, measured**: kernel build and QEMU suite ~8 min; a
  2 MB kernel onto the FAT card 126-266 s (dossrv writes at ~17 KB/s,
  worth its own look); promote by rename, instant; reboot to console
  ~70 s. QEMU 6.2 (Ubuntu 22.04) does not deliver `-append` to
  `raspi3b` and fails seven checks for that reason alone.

New items this adds, in priority order: a hardware regression test
for #608 (item 7); item 10 with the ZLP note as its specification;
the two Bluetooth board gaps (#615); a supervisor for the supplicant
in osinit that outlives the boot; FAT write speed; and the three
unexplained things -- the boot flake on first association (~50%), the
afternoon's reboots, and why a never-keyed association behaves
differently from a lost one.

### Tier 1 — defects the review found; worked through 2026-09-05

**1. The AArch64 JIT never runs a reference's destructor.**
`libinterp/comp-arm64.c` `macfrp()`: after the nil check, the refcount
is loaded, decremented with `SUB_IMM` — which does not set flags — and
stored, and then `BCOND(NE)` branches on the flags the *nil check* left,
which are always NE for a non-nil pointer. `rdestroy` is unreachable.
And if the branch were fixed alone it would still be wrong: `destroy()`
in `heap.c` decrements again, `Heap.ref` is unsigned, and the wrapped
value reads as "still referenced". `comp-386.c` and `comp-amd64.c` get
this right by branching at `ref == 1` *without* decrementing.

The consequence is exactly the "OPEN QUESTION" recorded under "The
Ethernet data path is in the kernel": a Limbo `fd = nil` did not close
the endpoint, and etherusb.b still carries the `sys->dup` of `#c/null`
workaround. Every last-reference drop in compiled code — `movp`,
`headp`, `tail`, frame destructors — leaks until a GC sweep. The
interpreter path in `xec.c` is correct, so a `-DCFLAG=0` kernel hides
it. **This is not a bare-metal bug: hosted macOS on Apple Silicon runs
the same macro under `-c1`,** and the macOS CI job runs the suite
without `-c1` — interpreter only — so nothing there would have caught it.

Fix: mirror the amd64 shape (compare with 1, branch to `rdestroy` on
equal, else decrement and return). Test: a Limbo test that drops an fd
in compiled code and checks `#u`'s endpoint `inuse` (or a pipe's other
end seeing EOF) *without* the dup workaround; then remove the
workaround. Run the hosted runner on macOS with `-c1` in CI. Half a day
of code; the test is the point.

**DONE 2026-09-05.** `macfrp()` now compares the refcount with 1 and
branches to `rdestroy` on equal without storing a decrement, else
decrements and stores; an audit of every other `BCOND` in the file
found each one directly preceded by its own compare. `tests/fdclose_test.b`
drops a pipe's write end by assignment, by frame return, through a ref
adt and through `tl` on a list cell, and reads EOF from the other end
within a bound; it also proves a second reference keeps the file open.
It passes on hosted Linux under both `-c0` and `-c1` (amd64 JIT). On
AArch64 the fixed macro is exercised by osinit's `init: fd:` self-checks
(assignment and return drops, each read to EOF) which the harness
asserts with the JIT on, and by the `#l` handoff in `etherusb.b`, which
is now a plain `fd = nil` -- the `#c/null` dup is gone and the harness
asserts the "(kernel data path)" line. The macOS `-c1` CI run is still
to do. Follow-up 2026-09-05: `dis/tests/fdclose_test.dis` added to
`tools/dis-manifest.txt`, the stale "not done" bullet at the top of this
file removed, and the hosted amd64 `-c1` `altrdy` SEGV that the first
draft of the test hit (unreproduced since) is recorded under "Open
faults" in `docs/JIT.md` so it gets its own ticket.

**2. Cores 1–3 have no clock tick.** `timersinit()`
(`os/port/portclock.c`) creates the one periodic Timer whose purpose is
to call `hzclock()`, and `timeradd()` puts it on `timers[m->machno]` —
core 0, where `clockinit()` ran. A secondary's `clockintr` calls
`timerintr`, which walks its own queue, which is empty. So on cores 1–3
there is no preemption, `m->ticks` never advances and `active.exiting`
is never checked; the comment in `secclockinit` (`clock.c`) claiming
otherwise is wrong, and the one in `squidboy` (`main.c`, "voluntary for
now") is right. With `lock()` never yielding when `nmach > 1`
(`taslock.c`), a process spinning at spllo on a lock whose holder was
preempted holds its core until the holder runs elsewhere.

Fix: each secondary adds its own periodic Timer in `secclockinit`, or
`clockintr` calls `hzclock` directly when `m->machno != 0`. Test: the
harness asserts `cpu1..3: up`, and a busy Limbo loop pinned by chance to
a secondary is preempted by a second one. Nothing in the harness
currently asserts that SMP came up at all.

**DONE 2026-09-05.** `secclockinit` now calls `timersinitmach()`
(`portclock.c`), which puts a periodic nil-`tf` Timer on the calling
core's own queue without re-running `todinit`; `checkalarms` already
tolerates concurrent callers (`canlock`) and the runq path is the one
the secondaries' schedulers already used. Observable as `/dev/sysstat`
(one `cpuN ticks T intrs I timers F` line per running core), asserted
by `osinit` ("init: clock ticks on 4 of 4 cores") and by a boot-time
preemption proof in `main.c` (`smpcheck`: a kproc wired to a spinning
core runs there within a tick budget, ~1ms with preemption, 250ms
without). The harness now checks `cpu1..3: up`, both lines, and the
shell's `cat /dev/sysstat`. Verified with the full harness under QEMU
raspi3b (159 checks, up from 152, all passing) plus five further boots
of the same image, each showing all four cores ticking, preemption
latencies of a few milliseconds and no fault.

**3. Every process is the host owner.** `main.c` sets the user to
`inferno`, which is `eve`, for every process, so `iseve()` is always
true, and `#S`, `#G` and `/dev/sysctl` are bound into the `/dev` the
desktop shares. Any desktop program — any agent tool — can `echo
tryboot > /dev/sysctl`, write `/dev/sdcard` raw, repartition through
`/dev/sdctl` (`sdaddpart` in `devsd.c` has no overlap check), or
rewrite `/dev/hostowner`. This is the opposite of the namespace
discipline the rest of InferNode is built on
(`docs/DESIGN-PRINCIPLES.md`).

Fix, smallest first: build the desktop's namespace in
`boot-baremetal.sh` without `#S`, `#G` and the console ctl (the
mechanism — `bind`, `newns` — already exists), then a non-eve user for
the desktop and agents. A week for the second; an afternoon for the
first.

*First half DONE 2026-09-05.* `boot-baremetal.sh` now forks its
namespace before anything of the desktop's starts, unmounts `#S` and
`#G` from `/dev`, binds `/dev/null` over `/dev/sysctl` and
`/dev/hostowner`, and refuses to start the desktop if `/dev/sdcard`,
`/dev/gpio` or a readable `sysctl` is still there afterwards. The
comment in the script is the record of what the desktop's `/dev`
holds (`#i` arrives through libdraw's own bind when logon opens the
display, as before) and of two things this does not close: the
desktop's own Quit writes `halt` into the null over `/dev/sysctl`, so
Quit now ends the desktop and leaves the board up — deliberate, and
the script says so on the console when lucifer returns; halting is
the serial console's — and `/n/dos`, config.txt and the kernel image,
stays read-write (Inferno has no read-only bind). Verified by a
harness session (`baremetal_test.sh`, "The desktop's namespace can be
narrowed") that reads the narrowing lines and the fail-closed check
out of the script — not a copy of them — and types them into a child
shell over the serial line with the FAT16 card attached: inside, the
card, the pins and sysctl are gone, the script's own check comes out
`narrowed 1`, and `echo halt > /dev/sysctl` does not stop the machine;
back in the console shell the card, `/dev/gpio/21/{ctl,level}` and the
kernel's sysctl are all still there. Nine checks, run to a green
summary (162 passed, 0 failed) on 2026-09-05. What the harness does
not run is the script itself — the kernel image carries no card
userspace — so its `$status` handling and retry loop are exercised
only on the hosted emulator against child shells (item 5). The
second half — a non-eve user, and a `/n` the desktop does not own —
is untouched.

**4. tryboot is a one-shot flag, not yet an A/B path.**
`cp /dev/bootimage /n/dos/infernode8.img` (`devboot.c`) overwrites the
file `config.txt` names — the known-good kernel. A/B exists only if the
operator hand-edits `tryboot.txt`. No watchdog is armed while a
candidate boots, so a candidate that *hangs* (the classic JIT icache
failure) needs the power switch; only a candidate that panics reboots
itself. And `boardtryboot` (`board.c`) is a PM_RSTS write that has not
been tested against the firmware; the harness has no tryboot check.

Fix: install to a candidate filename; arm the hardware watchdog in
`kmain` and clear it from `osinit` once the shell answers; prove the
PM_RSTS handshake on the board once, with the result written here; a
harness check for the flag write. Two or three days.

*DONE 2026-09-05, except the board.* The install is to `tryboot.img`,
the boot watchdog is armed in `kmain` for a boot whose command line
says `tryboot` and released by osinit's `booted` on `/dev/sysctl`, the
firmware flag is requested through the mailbox tag Linux uses rather
than a `PM_RSTS` bit (which turned out to be the watchdog reset-cause
bit), and `#B/bootargs` tells osinit which boot it is. The harness
checks the arming line, the release line, the candidate announcement,
`-append`-driven command lines and that `tryboot` on `/dev/sysctl`
resets QEMU; it cannot check the countdown or the firmware's answer,
because QEMU models neither — the recipe and the remaining board proof
are under "Working on the board without moving the card".

*Review follow-up, 2026-09-05.* Two reviewers read the change. The
budget analysis had a hole: the 64-tick reload cannot run until
`kmain`'s final `spllo`, so the whole pre-scheduler boot — the
three-second UART probe, up to five seconds waiting for secondary
cores, the card's two-second power-up — ran on the 15-second hardware
count alone, and the comments called that "a hang with interrupts
off". `microdelay()` and `probeuartin`'s loop now poll the reload
(`boardwatchdogpoll`, `board.c`) once five seconds have passed since
the last one. `mboxreboot` read the tag response out of the shared
mailbox buffer after the lock was dropped, so the "firmware
acknowledged" line — the board evidence — could have been a
framebuffer scroll's answer; `mboxprop1` now holds the lock through
the copy-back and returns the tag word. A command line longer than the
buffer was reported as "(empty)" and booted a candidate unarmed;
`mboxcmdline` now returns the firmware's length unclamped, the kernel
prints `UNREAD` with the length, and arms. The two shell-tryboot checks
that pass on the old code are labelled as pins, above and in the
script. Verification: the changed files compile under the harness's
flags, and the harness run made after the change had passed 85 of its
168 checks with no failure — the tryboot arming and reset checks among
them — when the orchestrating session was closed before it finished;
the full run should be confirmed at merge. None of the three fixes
changes QEMU output: the reload interval, the unread-line arming and
the lock's effect on the board line remain board results.

**5. The login screen is bypassable in two ways, one deliberate.**
`boot-baremetal.sh` treats `wm/logon` exiting 0 as a login. Escape
twice is a designed skip ("Keys won't persist") and exits 0 — fine,
but the script's comment claims fail-closed and it is not. Worse,
`headlessprompt()` in `logon.b` does nothing and returns normally when
the display or `/dev/keyboard` cannot be opened, which is precisely the
"logon died, desktop starts anyway" case the script says it blocks.
Also `if {! ~ $#skiplogon 0}` enables the skip for `skiplogon=0`, unlike
the hosted `~ $skiplogon 1`. Fix: distinct exit statuses for
logged-in / skipped / failed, and the script honours them. Hours.

*DONE 2026-09-05.* `logon.b` returns only on a login, raises
`fail:skipped` for the deliberate skip (Escape twice, or Escape after
a failed unlock or a failed first-boot setup, which now offers that
choice instead of exiting), and `fail:<reason>` when there is no
display, no form or no keyboard or the keyboard closes; the input
readers are killed before the raise on every path. `boot-baremetal.sh`
copies `$status` (an `if` resets it from every condition it runs,
`~` included), starts the desktop on a login, starts it on a skip with
a console line saying there is no factotum, and after three failures
refuses; the skiplogon test is `~ $skiplogon 1`. The hosted
`boot.sh` prints which of the three it was and goes on as before.
Verified on the hosted emulator with the boot-script logic run
against child shells raising the three statuses, and by reading
`builtin_if`; the display and keyboard paths of `logon.b` itself
could not be driven here — the Linux emulator on the build host has
no display backend and faults on the draw attach — so those are
compile-checked only.

**6. Smaller confirmed defects, each a line or two:**

- `irqorphan` (`intr.c`) is reset by *every* core's timer interrupt
  (`clock.c`), so a genuinely unhandled GPU interrupt on core 0 can be
  reported "spurious" by a tick on core 1 and storm silently.
  DONE 2026-09-05: per-core (`irqorphan[MAXMACH]`).
- `devusb.c` `CMdetach` releases every endpoint on every write; a
  second "detach" double-frees. `osinit` writes once today.
- `uart.c` zeroes the console mutex after a bounded spin even when it
  never acquired it; `uartputx`/`uartputd` and `dumpureg` bypass it.
  DONE 2026-09-05: `uartlock()`/`uartunlock()` release only what the
  caller took, are re-entrant per core, and `uartputx`/`uartputd`,
  `dumpureg` and `intrdump` emit under it as whole pieces. Review of
  that change found the owner-by-core rule unsound at spllo once every
  core preempts (the holding process could migrate mid-line and the
  old core would then write through unlocked), so the lock is now held
  at splhi, ilock-style: the holder cannot be preempted, so the core
  is the holder. Verified by the full harness under QEMU raspi3b (159
  checks passing, console output unshredded through four-core boot).
- Unlocked multi-core writers: `ticks++` and the profiler buckets in
  `clock.c`, `nspurious` and `irqenabled |=` in `intr.c`. Lossy at
  best; `irqenabled` from a kproc on another core is the one to fix.
  DONE 2026-09-05: `irqenabled` under an `ilock`; `nspurious` and the
  buckets through `ainc` (`arch.S`, ldxr/stxr); `ticks` is core 0's.
- `lock()` has two different spin bounds (1M with `up == nil`, 100M
  otherwise) and `schedinit`/interrupt-time wakeups use the short one
  against locks that are held across a memset.
- `etherusb.b`: `dhcpreader`, `pingreader` and `ntpreader` never exit;
  the UDP conversation on port 68 is never closed.
- `dossrv.b`: a real file whose name matches `badent-*` is removed
  without `truncfile`, leaking its clusters.
- `mailbox.c` says "single-threaded for now" over one shared request
  buffer; `fbcons` now calls it from the console path while draw and
  pointer run on other cores.
- `notyet.c` `postnote` is a stub, so a blocked reader cannot be
  kicked; the comment there already says it is "wrong to leave
  permanently".
- *DONE 2026-09-05.* `devgpio.c` `gpiogen` answered −1 for every
  `s >= 0` when called on a leaf (`ctl`, `level`), so `stat(2)` on
  `/dev/gpio/N/ctl` printed `devstat G <qid>` and failed "file does
  not exist" while the directory listing showed the file and reads
  worked (`devopen` takes gen's −1 as nothing to permission-check).
  `ls` on the leaf, or `ftest -e`, showed it; a harness check that
  probed the leaf tripped over it. A leaf now lists its pin's entries
  as the pin's directory does, and the harness stats
  `/dev/gpio/21/level`.
  DONE 2026-09-05 on the base (01f7324): `postnote` interrupts the
  target's sleep, which is the one effect os/ip asks of it.

**DONE 2026-09-05 -- the four non-SMP bullets** (`irqorphan`, the uart
mutex, the unlocked multi-core writers, the `lock()` bounds and
`postnote` are not covered by this note). `devusb.c` `CMdetach` makes
the Ddetach transition under `epslck`, so of two writers arriving
together exactly one runs the release loop -- the serial second write
was already refused by `ctlwrite`, which the review missed; the harness
now detaches the keyboard twice down one shell fd and requires the
driver to exit once and the shell to still answer. `etherusb.b`'s three
readers hand their pid to the spawner, which kills them through `/prog`
when the exchange is over (`killprog` finds them in Prelease and
`swiproc` wakes the read with "interrupted"); the boot log says `dhcp
reader N exited` and the harness checks for it. `dossrv.b` decides
"damaged" from the on-disk name (`rawstat`, `badname`) rather than from
the alias it hands out; the FAT32 fixture creates and removes a healthy
`badent-1` and a host-side walk of the image asserts no lost clusters.
`mailbox.c`'s "single-threaded" comment was stale -- a `lock()` had
been added -- but `panic()` reaches the mailbox through `screenputs`
with the interrupted holder on the same core, and `mboxfballoc` and
`setpower` read the shared buffer after unlocking; the mutex is now a
bounded `_tas` held with interrupts off across fill, post and copy-out,
with a two-second wait that proceeds unlocked for a holder that cannot
return. Verified by the harness under QEMU: 158 checks pass, 152
before, six added for these (two for the DHCP reader, two for the
double detach, two for `badent-1`).

**5. FT5406 touch** — done; seen working on the board 2026-09-06. The firmware
polls the panel's controller into a 64-byte buffer, so there is no I2C
driver; the split is the usual one. `os/bcm/devtouch.c` (`#T`, bound
as `/dev/touch`) does what a Limbo program cannot: asks for the buffer
with `0x0004000F` (GET, a buffer the firmware allocated in VideoCore
memory above ramtop, already Device-mapped so uncached) or, failing
that, hands it a cache-line-aligned buffer of ours with `0x0004801F`
(SET, accepted only if the firmware writes it within 200ms — a firmware
that takes the buffer and never writes it has no panel behind it), and
serves one read-only, exclusive-open file whose every read is one whole
frame, marked consumed as the firmware expects (point count := 99). The
byte layout is the panel's protocol and `os/init/touch.b` decodes it,
writing absolute `m x y b` events to `/dev/pointer`: first finger is the
pointer with button 1 held, lifting releases. Orientation, if the board
shows the panel mirrored, is an inversion flag in that program and never
a change to the kernel file. QEMU implements neither tag, so under
emulation the device refuses to attach, `/dev/touch` is absent, the
driver exits with one line, and the harness checks exactly that plus the
decoder's self-test (`touch -t`). On the board (2026-09-06, current firmware) GET answered with a
buffer at bus 0xff433000 that the firmware never wrote: the driver
polled it for minutes and the cursor never moved. SET was accepted and
the firmware wrote our buffer within 20ms, so the probe now tries SET
first and, on either path, plants the consumed mark and waits up to
200ms for the firmware to overwrite it before claiming a panel. Cursor
tracking follows the finger with the panel in its natural orientation
(no inversion needed), and taps and touch-scrolling work inside the Tk
desktop. The cost of the 60Hz poll on one core is the remaining board
measurement.

**6. WiFi** (CYW43455 over SDIO), which needs everything above plus an
SDIO driver on the Arasan and a firmware blob upload. Milestone 1 —
freeing the Arasan by moving the card to SDHOST — is done under QEMU;
see "The SD card is on SDHOST, and the Arasan is free" above for what
the board still has to confirm.

*What that verification does and does not show, 2026-09-05.* The
`dossrv` fix is the one check that discriminates: the old code leaves
one lost cluster, the new none, and the same fixture now runs hosted as
`tests/host/dossrv_badent_test.sh` (also asserting that a genuinely
damaged entry is still zapped with its cluster deliberately left),
which CI runs. The DHCP-reader check is behavioural: the "exited" line
is printed only after `/prog/N` has gone. The double-detach check does
NOT reach the `epslck` compare-and-set -- two writes typed in sequence
are serial, and the second was already refused by `ctlwrite`, so that
check passes on the unfixed kernel; it pins the refusal and the
driver-exits-once contract, and the race fix is correct by inspection
only (one assignment of Ddetach in the tree, `epslck` taken in process
context with nothing else held). The `mailbox.c` rewrite is likewise
inspection-only; the harness shows the mailbox still works, not that
the lock is right.

### Tier 2 — make what exists trustworthy

**7. Test what the board relies on.** The harness (`baremetal_test.sh`)
covers the kernel well and the userspace not at all: no check for
tryboot, `wm/logon`, `secstored`, the rootpath policy, `/usr`, or any
of the five dossrv fixes (its two FAT fixtures are read-only plus one
append). DHCP "passes" through the static fallback because QEMU's
user network never answers. SMP is not asserted. Add: a populated
FAT32 card image booting through rootpath to logon under QEMU; dossrv
rename/growroot/badent fixtures; four cores up; a DHCP server on the
QEMU side. Three or four days, and it is what makes tier 1 provable.

**8. CI, then master.** Add a Linux job with clang (`--target
aarch64-elf`), `ld.lld`, `llvm-objcopy`, `qemu-system-aarch64` with
`raspi3b`, the native `limbo` and python3; the harness already skips
when they are absent, so it is safe to add before it is green
everywhere. Remove the hard-coded personal path the harness falls back
to for `limbo`. Then merge `feat/baremetal-pi` to `master`. The branch
also changes hosted behaviour — Limbo `int` semantics in both JITs and
the interpreter, `runt.c` print bounds, `draw.h`'s `BGLONG` — and those
need the hosted suite on both architectures before the merge.

*Blocker found 2026-09-05:* the hosted runner under `-c1` on Linux
amd64 crashes every `asyncio_test` case in `altrdy` (`alt.c:98`) with
this branch's emulator and passes with `master`'s. The only suspect is
fb64f77, the Limbo-`int` sign-extension change to `comp-amd64.c`: the
fault address is a 32-bit value sign-extended into a pointer. Details
under "Open faults" in `docs/JIT.md`. Fix and prove it with the full
runner before merging; `intsem_test` and `jit_test` do not cover it.

**9. Network device lifecycle.** `#l` binds once, ever (`devether.c`);
its reader and writer kprocs exit on error without closing their
endpoints; `etherusb.b` has no detach handling although `#u` now
reports detach; `nif.link` is set to 1 at bind and never updated;
`lanphy` returns success without link; DHCP has no renewal. A NIC
unplugged is dead for the boot. Two or three days.

*Mostly DONE 2026-09-05, on `feat/baremetal-pi` itself (01f7324, merged
here):* `#l` unbinds when a data-path process dies or on an "unbind"
verb and rebinds; `etherusb` confines its DHCP, ping and time readers
to their descriptor and kills them when the exchange is over, closes
the control endpoint when done, and clears a stale interface before
making a new one; a replugged keyboard keeps its device; `postnote`
is real, so an interface unbind can wake its readers. The harness
releases the data path from the console and runs the driver again.
Mouse unplug and replug verified on the board. Still open: link
monitoring (`nif.link` is 1 for ever), `lanphy` returning success
without link, DHCP renewal.

*Renewal, partly, 2026-09-06:* `appl/lib/dhcpclient.b` renews at T1,
rebinds at T2 and gives the address up when the lease is gone, and
`ip/dhcp` uses it. `etherusb.b` still speaks its own one-shot exchange
and does not renew; a boot that gets its address from the driver keeps
it until it stops working. Making the driver load the library is the
remaining half.

**10. The DWC read path, hardware edition.** No cache *invalidate*
after DMA completes (`usbdwc.c` cleans before, `memmove`s after) —
speculative prefetch on an A53 across four cores can read stale lines,
and QEMU is coherent so the harness cannot see it. The residual ~0.02%
framing desync under burst is still open; resume with the byte-capture
probe in `devether.c`, not with theories. Completion is polled through
`tsleep` timeouts rather than interrupt-driven. Hubs are polled rather
than read through their status-change endpoint. About a week, and it
is where the next hardware-only bug lives.

**11. Kernel hygiene the review flagged:** the identity map ("for
now" in `mmu.c`, and JIT text is RWX); secondary scheduler stacks are
8K `malloc` with no guard word; `conf.nmach` is set before the cores
have answered; `up->inpreempt`-style invariants have no SMP
counterparts. Also `lastdev` in `osinit.b` is one global shared by
every hub watcher, so two hubs enumerating at once can cross names.
*`lastdev` DONE 2026-09-05:* `enumerate` returns `(status, name)`, the
name flows back through `portsetup`, and a device that failed to come
up is detached on the spot by `portsetup` and `usbwalk` instead of
holding its ep0 until unplugged -- or for ever, on the boot walk. The
hotplug and keyboard harness checks pass unchanged, which shows the
success path was not broken; the new detach-on-failure path is
exercised by nothing -- no QEMU session makes enumeration fail (no
descriptor timeout, no failed configure, no mid-walk unplug) -- and a
device that never answered `newdev` returns no name, so there is
nothing to detach and nothing is.

### Tier 3 — the machine as a product

**12. The userspace on the card.** `boot-baremetal.sh` starts
`secstored`, `logon`, `luciuisrv` and `lucifer`. Against the hosted
`boot.sh` it lacks the plumber, `mntgen`, `llmsrv` (so `/mnt/llm` is an
empty mount point), `tools9p` at `/tool` (so Veltro has no tools),
`msg9p`, `wallet9p`, `lucibridge`. The plumber first, because
everything else assumes it. The mount points already exist in the root
skeleton.
*Name service DONE 2026-10-08:* the profile starts `ndb/dns -r` and
`ndb/cs`; etherusb's DHCP asks for and records the lease's name servers
in `/net/ndb` (the form `ip/dhcp` writes), `ndb/dns` finds them there
when no ndb file names this machine, and both fall back to the shipped
`common`/`inferno`/`dns` files when there is no site `lib/ndb/local`
(a fresh card has none). Checked under QEMU virt from a card: names
resolve, and webfs fetches an https page (200, 533 KB). Before this,
every name failed at once ("invalid IP address") and Charon showed a
white page for any site.

**13. Throughput.** The ledger stands: 12.4 MB/s through the wire path,
2.6 MB/s through a Limbo TCP consumer. The levers are still the two
named there — a second receive buffer so USB and parsing overlap, and
the VM on another core — but the second waits on item 2, and the
number should be re-taken once it lands.

**14. Hardware not started, smallest first.** *(Status: all of these
have since been started. Touch (`#T`, `os/bcm/devtouch.c`) and audio
(`#A`, `os/bcm/audiopwm.c`) are in `devtab.c`; WiFi is
`os/bcm/ether4330.c` plus `ip/wpa`; Bluetooth is `bt9p`
(`appl/cmd/bt9p.b`, `appl/lib/bthci.b`, bt9p(4)); USB storage is
`os/init/diskusb.b`. The original list follows.)* FT5406 touch via mailbox
tag `0x0004000F` (firmware polls the controller; hardware-only, QEMU
declares the tag and ignores it). A USB storage class driver in Limbo
over `#u`, the same shape as `etherusb.b`. WiFi: CYW43455 over SDIO on
the second controller, plus a firmware blob upload — the large one; the
EMMC driver exists for SD but SDIO is different. Audio (PWM or HDMI).
Bluetooth is on the PL011 the console used to use; the mini-UART took
the console over (below, "The console is on the mini-UART") and the
PL011 is `/dev/eia0`. The design is `docs/BLUETOOTH.md`, the proposal
issue #615, the branch `feat/baremetal-bt`.

**15. The next board.** *(Status: the Pi 4 port is `os/bcm2711`; see
`os/bcm2711/README.md`. The original note follows.)* BCM2711 (Pi 4) needs a GIC-400 interrupt
controller, xHCI over PCIe (the VL805) and the GENET MAC. The `#u`
boundary means `etherusb.b`, `kbdusb.b` and `mouseusb.b` carry over
unchanged above a new host controller driver; XHCI is an open
specification and should be smaller than `usbdwc.c`. The Zero 2 W and
CM3+ are this SoC and should boot this kernel, minus the hub (USB OTG
only) and plus WiFi. The Pi 5 is blocked on RP1 having no public
register documentation.

### Housekeeping the review also found

Comments that now say the opposite of the code, to fix as the files are
touched: `fns.h` says four board hooks and declares five; `dat.h` says
exception entry restores x28 (it deliberately does not) and that nothing
saves FPU state (`FPsave`/`FPrestore` exist); `main.c` "one core for
now" and "not yet exercised: sched()"; `taslock.c` "secondary cores are
parked"; `notyet.c` "tcp and udp are not here yet" and "nothing installs
a screenputs"; `etherusb.b` "never run against the silicon" and "bulk
endpoint assumed to be 2"; two conflicting `config.txt` recipes in this
file (under "Working on the board" and the old bring-up item), neither
mentioning `tryboot.txt` (unified 2026-09-05); `docs/TLS-ENTROPY.md` (the pool is
hardware-fed now) and `docs/PERSISTENCE.md` (the `/usr` question is
decided: on the card). The top-level `README.md` and `QUICKSTART.md`
still describe the Pi only as a hosted Linux target.

### What was on this list before, for the record

The JIT (validated on the board), hardware bring-up, the LAN78xx driver
and PHY, `os/ip`, `#e`. All done. `#d` (`/fd`) is still absent and
nothing has needed it.
