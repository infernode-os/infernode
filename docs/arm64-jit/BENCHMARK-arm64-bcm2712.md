# ARM64 JIT Benchmark Results — Bare Metal and Hosted (Raspberry Pi 5)

## Platform
- **Hardware:** Raspberry Pi 5 Model B Rev 1.0 (BCM2712), 8 GB RAM
- **CPU:** ARM Cortex-A76, 4 cores at 2.4 GHz (out of order)
- **Native:** InferNode's own kernel (`os/bcm2712`), the Dis VM in the kernel, no host OS. The tables are from a kernel whose boot banner gave sha1 `f3a37b36` and whose commit was not recorded; a kernel built from master at `dd6436e73` (sha1 `b19198bc`) gave the same JIT figures (v1 5,867 ms, v2 579 ms). The firmware starts the cores at 1.5 GHz and `boardclock` (`os/bcm/board.c`) asks it for the maximum at boot: the console says `mbox: ARM clock 1500 MHz, max 2400, now 2400 MHz`.
- **Hosted:** the emulator (`emu/Linux/o.emu`, headless, built on the board with its gcc 14.2.0 from master at `778c23137`) under Raspberry Pi OS (Debian 13 trixie, kernel `6.18.50+rpt-rpi-2712`, firmware 2026/09/25) from a second SD card. Its cpufreq governor is `ondemand`, which runs the cores at the same 2.4 GHz under load. The board stayed between 45 and 51 °C with `get_throttled` 0 throughout.
- **Versions:** see [Versions](#versions) below.
- **Date:** 2026-11-29, native in the morning and hosted the same evening, on the same board, wired to the same switch.

The same two suites and protocol as the [Raspberry Pi 3B+](BENCHMARK-arm64-bcm2837.md) and [Pi 4B](BENCHMARK-arm64-bcm2711.md):
- **Suites:** jitbench v1 and v2.
- **Runs:** three JIT runs and one interpreter run of each, timed by the benchmark's own `sys->millisec()`.
- **Interpreter:** native, `echo 0 > /dev/jit` before the module loads; hosted, `emu -c0`.

`tests/bench/crossings/jit.sh` runs the native side. The composition crossings come from `tests/crossbench.b` and the scripts beside `jit.sh`, as their README says.

---

### jitbench v1 — native against hosted (best of 3 JIT runs, one interpreter run, ms)

The JIT's three runs: native 5,885, 5,889 and 5,889; hosted 5,661, 5,659 and 5,667.

| Benchmark | native interp | native JIT | speedup | hosted interp | hosted JIT | speedup | native ÷ hosted, JIT | native ÷ hosted, interp |
|---|---|---|---|---|---|---|---|---|
| Integer Arithmetic | 1,045 | 172 | 6.1x | 915 | 173 | 5.3x | 0.99 | 1.14 |
| Loop with Array Access | 36,309 | 4,982 | 7.3x | 36,858 | 4,874 | 7.6x | 1.02 | 0.99 |
| Function Calls | 44 | 6 | 7.3x | 39 | 6 | 6.5x | 1.00 | 1.13 |
| Fibonacci (recursive) | 1,956 | 428 | 4.6x | 1,704 | 312 | 5.5x | 1.37 | 1.15 |
| Sieve of Eratosthenes | 161 | 34 | 4.7x | 140 | 24 | 5.8x | 1.42 | 1.15 |
| Nested Loops | 2,276 | 262 | 8.7x | 2,015 | 261 | 7.7x | 1.00 | 1.13 |
| **Total** | **41,791** | **5,884** | **7.1x** | **41,671** | **5,650** | **7.4x** | **1.04** | **1.00** |

### jitbench v2 — native against hosted (best of 3 JIT runs, one interpreter run, ms)

The JIT's three runs: native 590, 591 and 591; hosted 474, 486 and 471. Most items run for 10 ms or less, so a ratio there is only a sign. The long items, and the totals, are the measurements.

| Benchmark | native interp | native JIT | speedup | hosted interp | hosted JIT | speedup | native ÷ hosted, JIT | native ÷ hosted, interp |
|---|---|---|---|---|---|---|---|---|
| 1a. ADD/SUB chain | 61 | 10 | 6.1x | 52 | 11 | 4.7x | 0.91 | 1.17 |
| 1b. MUL/DIV/MOD | 7 | 1 | 7.0x | 7 | 1 | 7.0x | 1.00 | 1.00 |
| 1c. Bitwise ops | 80 | 17 | 4.7x | 69 | 17 | 4.1x | 1.00 | 1.16 |
| 1d. Shift ops | 63 | 10 | 6.3x | 56 | 9 | 6.2x | 1.11 | 1.12 |
| 1e. Mixed ALU | 92 | 13 | 7.1x | 76 | 14 | 5.4x | 0.93 | 1.21 |
| 2a. Simple branch | 47 | 5 | 9.4x | 45 | 5 | 9.0x | 1.00 | 1.04 |
| 2b. Compare chain | 58 | 8 | 7.2x | 55 | 8 | 6.9x | 1.00 | 1.05 |
| 2c. Nested branches | 7 | 1 | 7.0x | 7 | 1 | 7.0x | 1.00 | 1.00 |
| 2d. Loop countdown | 27 | 3 | 9.0x | 26 | 3 | 8.7x | 1.00 | 1.04 |
| 3a. Sequential read | 36 | 5 | 7.2x | 37 | 5 | 7.4x | 1.00 | 0.97 |
| 3b. Sequential write | 40 | 9 | 4.4x | 41 | 5 | 8.2x | 1.80 | 0.98 |
| 3c. Stride access | 70 | 9 | 7.8x | 74 | 9 | 8.2x | 1.00 | 0.95 |
| 3d. Small array hot | 63 | 9 | 7.0x | 63 | 9 | 7.0x | 1.00 | 1.00 |
| 4a. Simple call | 36 | 4 | 9.0x | 33 | 4 | 8.2x | 1.00 | 1.09 |
| 4b. Recursive fib | 998 | 211 | 4.7x | 844 | 135 | 6.3x | 1.56 | 1.18 |
| 4c. Mutual recursion | 55 | 11 | 5.0x | 47 | 8 | 5.9x | 1.38 | 1.17 |
| 4d. Deep call chain | 66 | 11 | 6.0x | 54 | 8 | 6.8x | 1.38 | 1.22 |
| 5a. Big add/sub | 45 | 5 | 9.0x | 41 | 5 | 8.2x | 1.00 | 1.10 |
| 5b. Big bitwise | 72 | 10 | 7.2x | 59 | 10 | 5.9x | 1.00 | 1.22 |
| 5c. Big shifts | 76 | 10 | 7.6x | 66 | 9 | 7.3x | 1.11 | 1.15 |
| 5d. Big comparisons | 71 | 6 | 11.8x | 66 | 6 | 11.0x | 1.00 | 1.08 |
| 6a. Byte arithmetic | 65 | 7 | 9.3x | 52 | 7 | 7.4x | 1.00 | 1.25 |
| 6b. Byte array | 124 | 16 | 7.8x | 113 | 15 | 7.5x | 1.07 | 1.10 |
| 7a. List build | 25 | 22 | 1.1x | 10 | 8 | 1.2x | 2.75 | 2.50 |
| 7b. List traverse | 51 | 10 | 5.1x | 43 | 7 | 6.1x | 1.43 | 1.19 |
| 8a. Sieve | 152 | 32 | 4.8x | 133 | 21 | 6.3x | 1.52 | 1.14 |
| 8b. Matrix multiply | 343 | 65 | 5.3x | 323 | 64 | 5.0x | 1.02 | 1.06 |
| 8c. Bubble sort | 204 | 29 | 7.0x | 181 | 24 | 7.5x | 1.21 | 1.13 |
| 8d. Binary search | 114 | 20 | 5.7x | 106 | 20 | 5.3x | 1.00 | 1.08 |
| 9a. int<->big | 54 | 7 | 7.7x | 44 | 7 | 6.3x | 1.00 | 1.23 |
| 9b. int<->byte | 54 | 6 | 9.0x | 44 | 6 | 7.3x | 1.00 | 1.23 |
| **Total** | **3,256** | **582** | **5.6x** | **2,867** | **461** | **6.2x** | **1.26** | **1.14** |

### Reading

**Compiled straight-line code runs at the same speed bare and hosted.** Arithmetic, branches, array loops, 64-bit operations, byte operations and conversions come out at 0.91 to 1.11, nearly all at 1.00. This is unlike the Pi 3B+, where bare metal cost a steady 14–17% more on such code (#695).

**The interpreter is still 13–25% slower bare on the same code.** Only the loops over memory are faster bare, by 1.5–5%: v1's array loop and v2's 3a–3c. The array loop is most of v1's time, which is why the two interpreter totals for v1 agree.

**On anything that allocates, bare is now the slower one.** These are frames (recursion: v1 Fibonacci 1.37, v2's 4b–4d 1.38–1.56), list cells (7a 2.75, 7b 1.43) and the arrays the sieve and the sequential write make (1.42–1.80). The Pi 3B+ can't settle whether that is new. Its hosted build predated #707, so its call-heavy rows measure that fix, not the environment, as its own page says. This is the first comparison of those items with the same JIT on both sides. The 2.50 for list build under the interpreter puts the cost in allocation, not in compiled code. Allocation is the native kernel's pool against the host's malloc, and these figures don't say what in the pool costs more.

**Net:** v1 is 4% slower bare under the JIT and level under the interpreter. v2, where allocation and calls carry more of the weight, is 26% slower bare under the JIT and 14% slower under the interpreter.

Against the Pi 4B (Cortex-A72 at 1.8 GHz, native, best of three), the Pi 5 is faster for 1.33x the clock:
- v1 under the JIT: 10,413 / 5,884, or 1.77x;
- v2 under the JIT: 989 / 582, or 1.70x;
- v1 under the interpreter: 73,661 / 41,791, or 1.76x.

---

### Composition crossings — native against hosted

`crossbench run` gives the least of three timed runs, each at least one second, in microseconds a round trip. Native has VM 0 and VM 1 (`#X`); hosted has one Dis VM, so its rows between VMs are empty.

| Crossing | native, JIT | hosted, `-c1` | hosted, `-c0` |
|---|---|---|---|
| Limbo channel, round trip | 0.36 | 0.20 | 0.24 |
| write a byte to /dev/null | 2.09 | 5.02 | 5.10 |
| read a kernel device file | 2.46 | 5.08 | 5.14 |
| spawn a thread, hear it exit | 3.86 | 4.94 | 5.05 |
| pipe, same VM | 14.1 | 23.5 | 25.0 |
| pipe, VM 0 <-> VM 1 | 22.3 | - | - |
| file2chan read, same VM | 11.4 | 20.1 | 20.8 |
| file2chan read, server in VM 1 | 13.1 | - | - |
| 9P read, Limbo server (styxservers), same VM | 21.8 | 27.3 | 32.4 |
| 9P open, read, close, same | 256 | 426 | 464 |
| 9P read, Limbo server in VM 1 | 20.7 | - | - |
| 9P read, export(2) over a pipe | 11.1 | 20.0 | 20.1 |
| 9P read, export(2) over TCP loopback | 20.8 | 27.4 | 27.1 |
| 9P read, the file server /tmp is on | 30.7 | 5.3 | 4.8 |
| bind a directory, unmount it | 183 | 459 | 526 |
| spawn with FORKNS | 92.4 | 133 | 141 |
| pipe through a host program (`os cat`) | - | 36.7 | 37.2 |
| load a module nothing holds | 37.6 | 58.5 | 22.0 |
| load a module already loaded | 14.3 | 17.0 | 17.1 |
| run a command (load, spawn, init, exit) | 86.0 | 89.0 | 48.6 |
| run a command in VM 1, hear it finish | 258 | - | - |
| pipe, bulk, same VM | 1,243 MB/s | 889 MB/s | 868 MB/s |

How to read the table:
- **System calls:** everything that enters the kernel is 1.3–2.5 times cheaper bare: system calls, pipes, file2chan, 9P through export(2), bind and FORKNS.
- **The channel:** only the channel, which never leaves the Dis VM, is faster hosted.
- **The /tmp row:** these aren't the same thing on the two sides. The native board's `/tmp` is memfs, a 9P server; the hosted one is the host's file system through `#U`, a direct call into Linux.
- **Module loads:** `-c1` compiles a module as it loads, so a load nothing holds costs 58.5 µs compiled against 22.0 µs interpreted. That makes a short command cheaper to run under `-c0` (48.6 against 89.0 µs), the opposite of the steady-state figures above.

### 9P through a mount — loopback, the LAN and sdg

An export of `#c` mounted outside the benchmark (`crossbench remote` and `crossbench sdg`). The columns are microseconds for a read, microseconds for an open, read and close, and MB/s of 8K writes from one writer. For the LAN rows, the Pi serves (`serve.sh`, `sdgserve.sh`) and minipc's hosted emulator under `-c1` is the client, on one switch (ping 0.21–0.30 ms).

| Path | native read | native open-read-close | native bulk | hosted read | hosted open-read-close | hosted bulk |
|---|---|---|---|---|---|---|
| TCP loopback, plain | 20.8 | 217 | 278 | 26.9 | 408 | 259 |
| TCP loopback, AES-256-GCM | 26.0 | 247 | 96 | 40.0 | 492 | 97 |
| minipc -> Pi 5, LAN, plain | 158 | 1,350 | 31 | 167 | 1,423 | 37 |
| minipc -> Pi 5, LAN, AES-256-GCM | 171 | 1,444 | **11** | 193 | 1,566 | **30** |
| sdg (UDP) loopback | 81.7 | 753 | 11.7 | 100 | 912 | 9.5 |
| minipc -> Pi 5, LAN, sdg | 243 | 1,864 | 4.1 | 279 | 2,020 | 3.6 |
| plumber, a message there and back | 52.9 | | | 65.0 | | |

Encrypted bulk over the LAN is 11 MB/s when the native kernel serves and 30 MB/s when Linux serves (7–28 MB/s over later runs). On the loopback the cipher runs at the same 96–97 MB/s on both sides, so the loss isn't in the encryption.

Probes in the native kernel (on branch `probe/native-stall`, not merged) put the loss outside the board. The native runs have pauses of 26–476 ms after the board has acknowledged a write. Through each one the board's software answered on time: TCP handed the 29-byte reply to IP 2 µs before its write returned, nothing waited more than 20 ms in the scheduler, devssl, export or TCP, and IP dropped nothing. The RP1 MAC's own counter shows every frame transmitted, with no underruns. Some of those replies reach minipc late, and some not at all until the board's retransmission timer sends them again; minipc counts no damaged frames. With hephaestus as the client, encrypted runs as fast as plain against the native board. So the pauses need the native server, minipc as the client and encryption together. minipc's RTL8125 runs with the r8169 driver's `napi_defer_hard_irqs=1` and `gro_flush_timeout=20000`. With both set to 0, encrypted bulk ran 31–32 MB/s with no pause over 2 ms in eight runs, but plain bulk then paused the same way (10–25 MB/s, the 11-byte reply arriving 45–324 ms after the board's ACK). The client's interrupt timing decides which flow loses replies; it doesn't make the loss. Where a reply sent microseconds after an ACK is lost (the board's MAC, the switch or minipc's NIC) isn't settled.

Plain bulk shows a smaller gap (31 against 37), and that one is the board's: the native RP1 driver (`os/bcm2712/etherrp1.c`) leaves the PHY advertising Energy Efficient Ethernet (`0x0006`), where the Pi 4's driver turns it off. With EEE off, plain bulk ran 37–38 MB/s. Everything else here is a round trip, and those are close: the network decides them.

### Versions

| | |
|---|---|
| Board | Raspberry Pi 5 Model B Rev 1.0, revision `d04170`, 8 GB; Cortex-A76 r4p1 |
| Firmware and bootloader | `1accd665`, 2026/09/25 |
| InferNode, native | kernel built from master `dd6436e73` (boot sha1 `b19198bc`) with clang and ld.lld via `tests/host/baremetal_test.sh`; tables from an earlier kernel, sha1 `f3a37b36`, commit unrecorded |
| InferNode, hosted | master `778c23137` for the tables; reruns at `dd6436e73` kept in `hb-dd6436e73/` |
| Linux | Raspberry Pi OS (2026-10-06 image), Debian 13.7 trixie; kernel `6.18.50+rpt-rpi-2712` (`#1 SMP PREEMPT Debian 1:6.18.50-1+rpt1`, 2026-09-11); glibc 2.41-12+rpt1+deb13u4; gcc 14.2.0-19; cpufreq governor `ondemand` |
| Linux card | SanDisk SS08G, 8 GB |
| LAN client | minipc: AMD Ryzen 7 H 255, RTL8125 2.5 GbE (r8169), hosted emulator under `-c1`; one switch |

### Provenance

The raw output of every run named here is kept with the bench evidence on hephaestus, in `~/bench/pi5-20261129/`:
- `jitbench-native-raw.txt` and `crossings-raw.txt`: native (`f3a37b36`).
- `hb-dd6436e73/`: the hosted reruns at master `dd6436e73`.
- `hosted/`: `j1-c1-{1,2,3}`, `j2-c1-{1,2,3}`, `j1-c0`, `j2-c0`, `local-c1`, `local-c0`, `loop-c1`, `sdg-c1`, `plumb-c1`, `lan-minipc-client`, and `progress`, which holds the temperature and throttle state at each run.

The hosted tree was built on the board with the tree's own `utils/iyacc`, because the image has no `yacc`:

```
(cd utils/iyacc && mk install); (cd limbo && mk YACC=iyacc install)
./build-linux-arm64.sh headless
for d in appl appl/mpeg appl/veltro tests; do (cd $d && mk install); done
```
