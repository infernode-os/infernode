# InferNode Performance Benchmarks

## Test Platforms

| Platform | CPU | Cores | RAM | OS |
|----------|-----|-------|-----|-----|
| **AMD64 Linux** | AMD Ryzen 7 H 255 | 16 | 28 GB | Linux 6.14.0 (x86_64) |
| **AMD64 Windows** | AMD Ryzen 7 255 | 16 | 28 GB | Windows 11 Pro 10.0.26100 |
| **ARM64 macOS** | Apple M4 | 10 (4P+6E) | 32 GB | macOS 15.4 (Darwin 24.6.0) |
| **ARM64 Linux** | ARM Cortex-A78AE | 12 | 64 GB | Linux 5.15.148-tegra (Jetson AGX Orin) |
| **ARM64 bare metal** | ARM Cortex-A53, 1.4 GHz | 4 | 1 GB | InferNode native kernel, no host OS (Raspberry Pi 3B+) |

## JIT Compiler Performance

Both AMD64 and ARM64 JIT compilers translate Dis VM bytecode to native machine code at module load time. The AMD64 JIT (`comp-amd64.c`) targets x86-64 with System V ABI on Linux/macOS and Windows x64 ABI on Windows. The ARM64 JIT (`comp-arm64.c`) targets ARMv8-A with AAPCS64 ABI. On macOS, JIT code buffers use `mmap(MAP_JIT)` with `pthread_jit_write_protect_np()` for W^X compliance; Linux uses `mmap(MAP_ANON)`; Windows uses `VirtualAlloc(PAGE_READWRITE)` with `VirtualProtect(PAGE_EXECUTE_READ)` for W^X. A third JIT, `comp-riscv64.c` (RV64GC), also ships; it has not been benchmarked yet.

### Cross-Platform Summary

Two benchmark suites measure JIT speedup: **v1** (6 compute-intensive benchmarks) and **v2** (26 benchmarks across 9 categories including function calls and list operations which have lower JIT gains).

| Platform | v1 Interp | v1 JIT | v1 Speedup | v2 Interp | v2 JIT | v2 Speedup |
|----------|-----------|--------|------------|-----------|--------|------------|
| AMD64 Linux | 21,255 ms | 1,500 ms | **14.2x** | 1,504 ms | 263 ms | **5.7x** |
| AMD64 Windows | 19,115 ms | 1,437 ms | **13.3x** | 1,464 ms | 261 ms | **5.6x** |
| ARM64 macOS | 16,697 ms | 1,735 ms | **9.6x** | 1,086 ms | 413 ms | **2.6x** |
| ARM64 Linux | 38,320 ms | 4,615 ms | **8.3x** | 2,743 ms | 938 ms | **2.9x** |
| ARM64 bare metal | 273,572 ms | 37,816 ms | **7.2x** | 17,752 ms | 2,607 ms | **6.8x** |

The AMD64 JIT achieves the highest speedup ratios (14.2x on v1) due to efficient x86-64 instruction encoding for the Dis VM's register-based bytecode. AMD64 Windows matches Linux within 3% on JIT absolute performance (1,437 ms vs 1,500 ms on v1) despite different ABIs and W^X mechanisms, confirming the Windows x64 ABI adaptation (callee-saved RSI/RDI, shadow space) introduces no measurable overhead. In absolute terms, AMD64 and Apple M4 JIT performance are comparable (~1,500 ms vs 1,735 ms on v1) despite different architectures. The Jetson Cortex-A78AE is roughly 2.5x slower in absolute terms but achieves similar JIT-over-interpreter ratios, confirming the ARM64 JIT generates efficient code on both microarchitectures.

The bare-metal row is the same JIT in the native kernel on a Raspberry Pi 3B+, with no emulator and no host OS: `comp-arm64.c` built with `INFERNO_NATIVE`, taking executable memory from the kernel pool. Measured against the hosted InferNode emulator on the *same board* (Raspberry Pi OS Lite 64-bit on a second card, same afternoon): on straight-line code bare metal costs a consistent 14-17% more (#695, unexplained), on anything that allocates frames it is far cheaper (the kernel's pool against the host's malloc), and the totals land within 4% of hosted on v1 and 33% faster on v2. Deep recursion gains little from compilation on this core (#689). The per-platform file has the full interpreter / JIT / emu table.

The v1-to-v2 speedup reduction reflects benchmark composition: v2 includes function calls (recursive Fibonacci, mutual recursion) where the JIT must still pay runtime overhead for frame allocation, type checking, and garbage collector interaction. v1 is dominated by tight loops where eliminating interpreter dispatch yields the greatest gains.

### v1 Per-Benchmark Results (best-of-3)

| Benchmark | AMD64 JIT | AMD64 Interp | Speedup | M4 JIT | M4 Interp | Speedup | Jetson JIT | Jetson Interp | Speedup | Pi 3B+ JIT | Pi 3B+ Interp | Speedup |
|-----------|-----------|-------------|---------|--------|-----------|---------|------------|---------------|---------|------------|---------------|---------|
| Integer Arithmetic | 23 ms | 466 ms | 20.3x | 29 ms | 354 ms | 12.2x | 119 ms | 856 ms | 827 ms | 6,806 ms | 8.2x |
| Array Access | 1,131 ms | 18,284 ms | 16.2x | 1,317 ms | 14,496 ms | 11.0x | 3,666 ms | 33,708 ms | 33,564 ms | 241,981 ms | 7.2x |
| Function Calls | 1 ms | 20 ms | 20.0x | 1 ms | 18 ms | 18.0x | 4 ms | 38 ms | 31 ms | 288 ms | 9.3x |
| Fibonacci | 243 ms | 777 ms | 3.2x | 220 ms | 786 ms | 3.6x | 633 ms | 1,671 ms | 1,742 ms | 8,950 ms | 5.1x |
| Sieve | 5 ms | 74 ms | 14.8x | 5 ms | 51 ms | 10.2x | 16 ms | 136 ms | 134 ms | 967 ms | 7.2x |
| Nested Loops | 65 ms | 1,152 ms | 17.7x | 54 ms | 990 ms | 18.3x | 169 ms | 1,911 ms | 1,517 ms | 14,580 ms | 9.6x |

Fibonacci shows the lowest speedup on the hosted platforms (2.6-3.6x) because recursive function calls involve frame allocation, module pointer validation, and type checking at each call site — operations the JIT cannot eliminate. On arm64 it was worse than that until #707 (2026-09-24): a return within the module punted to the interpreter's `ret`, so recursion ran no faster than interpreted code. The bare-metal column above is measured with the fix (5.1x on Fibonacci); the ARM64 Linux and macOS columns predate it. Same-day before/after on the Jetson with the fix: v2 1,970 → 897 ms, recursive fib 1,611 → 620 ms. Those rows will be re-measured on an idle machine.

### v2 Category Aggregates (AMD64 Linux, best-of-3)

| Category | JIT (ms) | Interp (ms) | Speedup |
|----------|----------|-------------|---------|
| Branch & Control | 2 | 72 | 36.0x |
| Memory Access | 5 | 111 | 22.2x |
| Integer ALU | 10 | 139 | 13.9x |
| Mixed Workloads | 25 | 382 | 15.3x |
| Byte Ops | 7 | 88 | 12.6x |
| Type Conversions | 6 | 51 | 8.5x |
| Big (64-bit) | 18 | 135 | 7.5x |
| List Ops | 4 | 23 | 5.8x |
| Function Calls | 164 | 455 | 2.8x |

Branch and control flow operations see the largest speedup (36x) because the interpreter's dispatch loop overhead is most pronounced for simple, fast instructions. Function calls remain the bottleneck (2.8x) due to non-eliminable runtime overhead.

## Cross-Language Comparison

Six benchmarks (Integer Arithmetic, Array Access, Function Calls, Fibonacci, Sieve, Nested Loops) ported to C, Go, Java, Python, and Limbo with matched parameters and 64-bit integer types.

### ARM64 macOS (Apple M4, best-of-3)

| Benchmark | C -O2 | C -O0 | Go | Java | Limbo JIT | Limbo Interp | Python |
|-----------|-------|-------|-----|------|-----------|-------------|--------|
| Integer Arithmetic | 10 ms | 44 ms | 14 ms | 11 ms | 25 ms | 279 ms | 2,882 ms |
| Array Access | 70 ms | 567 ms | 263 ms | 252 ms | 1,039 ms | 10,208 ms | 10,382 ms |
| Function Calls | 0 ms | 1 ms | 0 ms | 0 ms | 1 ms | 13 ms | 60 ms |
| Fibonacci | 0 ms | 28 ms | 16 ms | 9 ms | 210 ms | 615 ms | 554 ms |
| Sieve | 1 ms | 4 ms | 2 ms | 1 ms | 5 ms | 45 ms | 24 ms |
| Nested Loops | 0 ms | 32 ms | 15 ms | 14 ms | 51 ms | 717 ms | 1,136 ms |
| **Total** | **81 ms** | **676 ms** | **310 ms** | **292 ms** | **1,331 ms** | **11,877 ms** | **15,038 ms** |

### ARM64 Linux (Jetson AGX Orin, best-of-3)

No Java toolchain on this platform.

| Benchmark | C -O2 | C -O0 | Go | Python 3.12 | Limbo JIT | Limbo Interp |
|-----------|-------|-------|-----|-------------|-----------|-------------|
| Integer Arithmetic | 39 ms | 105 ms | 40 ms | 9,379 ms | 122 ms | 856 ms |
| Array Access | 518 ms | 2,892 ms | 523 ms | 39,996 ms | 3,655 ms | 33,259 ms |
| Function Calls | 0 ms | 3 ms | 1 ms | 163 ms | 5 ms | 38 ms |
| Fibonacci | 26 ms | 49 ms | 36 ms | 1,522 ms | 627 ms | 1,710 ms |
| Sieve | 5 ms | 13 ms | 4 ms | 74 ms | 16 ms | 136 ms |
| Nested Loops | 0 ms | 136 ms | 32 ms | 4,317 ms | 169 ms | 1,887 ms |
| **Total** | **588 ms** | **3,198 ms** | **637 ms** | **55,451 ms** | **4,594 ms** | **37,886 ms** |

### Relative Performance — Apple M4 (total time)

| Contestant | Total | vs C -O2 | vs C -O0 |
|------------|-------|----------|----------|
| C -O2 | 81 ms | 1.0x | 8.3x faster |
| Java (HotSpot) | 292 ms | 3.6x slower | 2.3x faster |
| Go | 310 ms | 3.8x slower | 2.2x faster |
| C -O0 | 676 ms | 8.3x slower | 1.0x |
| **Limbo JIT** | **1,331 ms** | **16.4x slower** | **2.0x slower** |
| Limbo Interpreter | 11,877 ms | 147x slower | 17.6x slower |
| Python 3.11 | 15,038 ms | 186x slower | 22.2x slower |

### Relative Performance — Jetson AGX Orin (total time)

| Contestant | Total | vs C -O0 |
|------------|-------|----------|
| C -O2 | 588 ms | 5.4x faster |
| Go | 637 ms | 5.0x faster |
| C -O0 | 3,198 ms | 1.0x |
| **Limbo JIT** | **4,594 ms** | **1.4x slower** |
| Limbo Interpreter | 37,886 ms | 11.8x slower |
| Python 3.12 | 55,451 ms | 17.3x slower |

Limbo JIT reaches 69% of unoptimized C throughput on the Jetson — closer to native performance than on the M4, reflecting the Cortex-A78AE's narrower execution pipelines where the JIT's simpler code generation is less of a disadvantage.

### Analysis

**Limbo JIT vs native languages.** On the M4, JIT-compiled Limbo is 16x slower than optimized C and 2x slower than unoptimized C. On the Jetson, the gap narrows to 1.4x slower than C -O0 — the simpler Cortex-A78AE pipelines penalize the JIT's unoptimized code less than the M4's wide out-of-order core. The remaining gap reflects fundamental Dis VM constraints: memory-to-memory architecture (no register file), garbage collector invariants, and mandatory bounds checking on every array access.

**Limbo JIT vs managed languages.** Java HotSpot (3.6x faster on M4) and Go (3.8x faster on M4, 5.0x on Jetson) outperform Limbo JIT. Both benefit from decades of optimization work, profile-guided compilation (Java), and register-allocated intermediate representations. The Dis JIT is a single-pass translator with no optimization passes.

**Limbo JIT vs interpreter.** The JIT provides an 8.9x speedup over the Dis interpreter on the M4 and 8.2x on the Jetson, consistent with the v1 benchmark results. This is the JIT's primary value proposition: making compute-bound Limbo code practical without rewriting in a native language.

**Limbo vs Python.** JIT-compiled Limbo is 11.3x faster than CPython 3.11 (M4) and 12.1x faster than CPython 3.12 (Jetson). Even the Dis interpreter matches or beats Python on array-heavy workloads where Python's per-element overhead dominates.

**Where Limbo JIT excels.** Integer arithmetic (25 ms vs 279 ms interpreter = 11x), nested loops (51 ms vs 717 ms = 14x), and sieve (5 ms vs 45 ms = 9x) show the strongest JIT gains — tight loops with simple operations where eliminating interpreter dispatch overhead matters most.

**Where Limbo JIT struggles.** Recursive Fibonacci (210 ms JIT vs 9 ms Java) highlights the cost of Dis frame allocation. Each recursive call allocates a new frame, checks module pointers, and validates types. Java's HotSpot inlines these calls; the Dis JIT cannot, because frame layout is determined at compile time by the Limbo compiler, not the JIT.

## What a boundary costs

Composing puts boundaries between pieces: a pipe, a mount, a
connection. "When speed decides" in
[DESIGN-PRINCIPLES.md](DESIGN-PRINCIPLES.md) asks for arithmetic before
pieces are fused or a composition is given up, and these are the
figures to do it with. `tools/boundary-bench` moves a file through each
kind of boundary in one hosted emulator and prints them for the machine
it runs on.

One run: a 4-core x86-64 cloud VM, Linux, hosted, JIT on, 2026-11-28.
64 MB of random bytes; `cat` reads and writes 8K at a time, so the
first six rows are 8192 messages each.

| Boundary | 64 MB | MB/s | One message more than no boundary |
|---|---|---|---|
| None (`cat file > /dev/null`) | 0.44 s | 146 | |
| One pipe | 0.51 s | 125 | 9 µs |
| Three pipes | 1.06 s | 60 | 33 µs for each further pipe |
| 9P, a mount on a pipe (`mount {export dir}`) | 1.01 s | 63 | 70 µs a read and its reply |
| 9P, TCP on the loopback | 1.00 s | 64 | 69 µs |
| 9P, TCP on the loopback, AES-256-GCM | 1.41 s | 45 | 119 µs |

A reader that asks for messages as large as the mount allows
(`tests/ninep_bench.b`), best of three:

| Boundary | Message size | 64 MB | MB/s |
|---|---|---|---|
| 9P, TCP loopback | 8K | 0.53 s | 121 |
| 9P, TCP loopback | 64K | 0.08 s | 762 |
| 9P, TCP loopback, AES-256-GCM | 8K | 0.89 s | 72 |
| 9P, TCP loopback, AES-256-GCM | 31K (the most an encrypted mount agrees to) | 0.30 s | 211 |

A small request and its answer (a stat of the file): 423 µs plain,
640 µs encrypted. A turn of a shell loop that starts one command:
0.6 ms. A shell loop that does real work for each record, parsing it
with the shell's string functions: about 3 ms a record (5000 records
in 16 s).

What to take from it, on any machine:

- **A message costs about the same whatever is in it.** A pipe is
  tens of microseconds a write, a 9P read and reply about seventy,
  whether it carries 64 bytes or 64K. So the size of the messages
  decides the throughput far more than the kind of boundary does: the
  same loopback mount is 121 MB/s at 8K and 762 MB/s at 64K. Before
  giving up a boundary, raise what crosses it at a time.
- **Encryption is the cheaper cost.** It took a third to a half off
  the throughput and added about 50 µs a message. A small message size
  costs several times that.
- **A mount on a pipe and a mount over the loopback cost the same.**
  The 9P round trip is the cost, not the transport under it.
- **Do the division for the thing that is periodic.** A 1080p I420
  frame is 3.1 MB. At this run's 60 MB/s through three pipes it is
  about 50 ms a frame, against 33 ms at 30 frames a second: the piped
  player cannot work here, and that is known before it is written. A
  reading a second through the same three pipes spends a ten-thousandth
  of its time on them.
- **A shell loop is for tens of turns.** At a millisecond or three a
  record it is the wrong tool for a large input; `awk` or a Limbo
  filter is the next piece.

What it is not:

- **Not another machine's numbers.** A Pi 4 and an M4 differ by more
  than these rows differ from each other. Run the tool where the
  composition will run.
- **Not two machines.** Across a link, the link's round trip is the
  cost: a millisecond of it is fourteen of this table's 9P messages.
  That is why a stream read as files keeps several reads in flight
  (`parread(2)`), and what `tests/host/ninep_bench.sh label=addr:path`
  measures against a real far end.
- **Not two cores.** One emulator runs its Dis processes a thread at a
  time, so a pipe here never crosses a core. On the native kernel, Dis
  virtual machines (`vm(1)`) run a core each; nothing here measures a
  boundary between two of them yet.
- **Not a substitute for measuring the thing built.** The table says
  whether a design is worth building and which knob to turn first
  (message size, reads in flight, an encoder beside the feed). Whether
  the result meets its requirement is found by running it against that
  requirement, as `tests/host/ninep_bench.sh -f` does for a feed's
  frames.

## Methodology

- **Protocol:** Best-of-N reported (N=3 or N=4 depending on suite) for v1/v2/cross-language. System idle during runs.
- **JIT benchmarks:** `appl/cmd/jitbench.b` (v1, 6 benchmarks), `appl/cmd/jitbench2.b` (v2, 26 benchmarks). Run via `emu -c0` (interpreter) and `emu -c1` (JIT). On the bare-metal kernel there is no `emu`: the JIT is on by default and the interpreter is `echo 0 > /dev/jit` before the module loads (#688 made that switch safe); both suites ran from the card over the network console, the board otherwise idle at its login screen, the ARM clock confirmed at 1400 MHz on the boot line (#691). Three JIT runs, one interpreter run.
- **Cross-language:** `benchmarks/run-comparison.sh`. Same algorithms with matched parameters and 64-bit integers. C compiled with `cc` (Apple Clang on macOS, GCC on Linux). Go, Java HotSpot (where available), CPython. Run on Apple M4 and Jetson AGX Orin.
- **Correctness:** 181/181 JIT correctness tests pass on Linux and macOS; 216/216 on Windows. Benchmark result values match between JIT and interpreter on all platforms.
- **Variation:** JIT run-to-run variance <5% on macOS and Windows, <1% on Linux. Interpreter variance <5% on all platforms. Windows system timer resolution (~15.6 ms) limits per-benchmark precision for fast tests; totals and longer benchmarks are unaffected.

## Detailed Results

Per-platform breakdowns with all individual runs and v2 per-benchmark data:

- [AMD64 Linux](arm64-jit/BENCHMARK-amd64-Linux.md)
- [AMD64 Windows](arm64-jit/BENCHMARK-amd64-Windows.md)
- [ARM64 macOS](arm64-jit/BENCHMARK-arm64-macOS.md)
- [ARM64 Linux](arm64-jit/BENCHMARK-arm64-Linux.md)
- [ARM64 bare metal, Raspberry Pi 3B+](arm64-jit/BENCHMARK-arm64-bcm2837.md)
- [ARM64 bare metal, Raspberry Pi 4B](arm64-jit/BENCHMARK-arm64-bcm2711.md) — 3.6x the 3B+ on jitbench v1 under the JIT, 2.6x on v2

Benchmark source code and runner scripts: `benchmarks/`.
