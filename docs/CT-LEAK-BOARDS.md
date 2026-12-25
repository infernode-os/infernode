# Leak tests of libsec: what is left to run on the boards

`tests/host/ct_leak_test.sh` runs libsec's core primitives under the leak
tools of `pdfinn/crypto-notes` (`tools/ct`; MIT or CC0, not in this tree).
It was first run on x86-64 Linux only. This is the list of what that did
not cover, what has been done since on AArch64 (a Pi 4, a Pi 5, a Pi Zero
2 W and a Jetson, running Linux: the tools run a Linux process, and do not
run in the native kernel; an Apple M4 for the timing test), and what is
left.

## What was done (x86-64, gcc and clang, `-O`, `-O` hardened, `-O2`)

| | |
|---|---|
| Operations | P-384 ECDH, ECDSA sign, keygen; ML-KEM-768 and -1024 keygen, encaps, decaps; ML-DSA-65 and -87 keygen, sign; AES-256-GCM encrypt, decrypt; HMAC-SHA-384; X25519 |
| Second adapter (`adapter2.c`) | P-256 ECDH, ECDSA sign, keygen; secp256k1 sign, public key; Ed25519 sign, public key; ChaCha20-Poly1305 both ways; AES-256 in C (GCM and CBC, both ways) and CBC by the instructions; the HMAC DRBG; SHA-256, -384, -512, SHA3-256 and SHAKE256 of a secret; RSA-2048's private operation with the blinding number known; SLH-DSA-192s key generation (`-s`, gcc `-O` only: 3,300 million instructions) |
| steptaint | no secret reaches a branch, an address or a variable-time instruction, but for the decisions `tests/host/ctleak/accept` lists |
| cmov, float | no conditional move from memory, no floating point |
| timing (`-t`, gcc `-O`) | ECDH, encaps, decaps, AES-GCM both ways, HMAC, X25519 pass. On a shared VM: ECDH's limit was 4,300 cycles in 2.6 million |
| left behind | 136 to 784 bytes of values made from the secret were left on the stack by the arithmetic leaves; `secureStackClear` (libsec/securezero.c) clears them, and steptaint `--cleared` now finds none on stack or heap |

## What was done for AArch64, under QEMU

`tests/host/ct_leak_arm64_test.sh` builds both adapters with a cross
compiler (gcc 13 at `-O`, `-O2` and `-O2 -mgeneral-regs-only`; clang 18 at
`-O` and `-O2`) and runs them under `qemu-aarch64` (8.2, `-cpu max` with SVE
off), or on the processor where that is AArch64. 25 December 2026, on an
x86-64 host:

| | |
|---|---|
| armtaint | all 17 operations of the first adapter and 24 of the second's 25, at each of the five builds: no report but the decisions `accept` lists, the same ones as on x86-64 (armtaint writes a place without "at", and gcc at `-O2` names a specialised copy `f.constprop.0`: the lines of `accept` take both). The AES, PMULL and SHA-256 instructions are what ran (`--forms` lists `aese`, `aesmc`); the C AES and GHASH a Pi 4 uses are the second adapter's `aes256c` |
| one new line in `accept` | clang keeps the 0 it has just branched on (r or s of 0 in secp256k1's signature, a public decision) in its register and counts the next loops' indices up from it. The register is made from a secret, and holds 0 whenever the loads are reached |
| scan (`-O`, gcc and clang) | nothing made from a secret left on the stack, the heap or in data by any of the 41 operations: the constants of step 2 below hold for these compilers' frames. Registers and vectors, as on x86-64 |
| not run | RSA's private operation: armtaint also runs each call with the secrets all zero, and a key of zeros is no key (libmp stops at a division by 0). SLH-DSA: too long for a stepper under an emulator; `slhdsa_test.sh` now signs under valgrind with SK.seed secret (x86-64) |
| armtaint's own self-test | its planted leaks are all caught but the five in SVE code (SVE is off: QEMU 8.2 stops on an SVE store, and its `armstep_tries`, which tries every instruction form, cannot run there). crypto-notes' `qemu.sh` builds QEMU 11.1, which this machine could not fetch |

So steps 1 and 2 below were done first on an emulated processor. An
emulator runs the same instructions on the same registers, and what
armtaint and scan ask (which instructions meet a secret, what is left) does
not depend on a core's timing: a board is a second opinion for them, with
its own compiler's version. What only a board can say is steps 3 to 6.

## To run on a board

1. **armtaint, the AArch64 taint tracker.** Done on a
   Jetson (Cortex-A78AE), 25 December 2026, by `ct_leak_arm64_test.sh` on
   the processor, with gcc and clang at its five builds: 17, 24 and 14
   operations, no report but what `accept` lists. The 14 are the third
   adapter's (`adapter3.c`, below: ML-DSA's one attempt, ML-KEM's vectors,
   SLH-DSA's parts); its planted leak is reported, at its line. The line of
   `accept` for clang's known 0 in secp256k1's signature takes a store too,
   which is where clang 14 has it. LLVM 14's objcopy cannot do what
   armtaint asks of it, and the test uses binutils' there.

2. **scan on AArch64, and the depth of each operation.** What is left
   behind: nothing on the stack, the heap or in data on the Jetson either,
   by the same test (`-O`, gcc and clang, 41 operations). The depths were
   not read there. `secureStackClear`
   is given a size a little over the deepest the operation's stack goes,
   measured on x86-64 (`Eccstack` 6144 for 4.8K, `Kemstack` 5632 for
   4.2K, `Dsastack` 4608 for 3.5K, `Gcmstack` and `Hmacstack` 3072 for
   2.3K and 2.1K, `Xstack` 2048 for 1.3K; and, set by what was left and
   not by a scan: `K1stack` and `Edstack` 6144, `Aesstack`, `Sha512stack`
   and `Ccpolystack` 1024, `Sha256stack`, `Keccakstack`, `Chachastack`
   and `Polystack` 512, libmp's `mpstackclear` 1024). AArch64 frames
   are not x86-64's, and the hashes' constants are the tightest: an
   AArch64 block function with a larger frame leaves its top.

       cd crypto-notes/tools/ct && make && (cd scan && make)
       bash link.sh OUT libsec <as above>
       python3 scan/scan.py OUT/@/libsec.so

   Each line says `stack N bytes deep`: N must be under the constant for
   that file, with the adapter's own frame taken off. Then `stack:` must
   report nothing; `registers` and `vectors` will (beyond C). If
   something is left, raise the constant; `Maxclear` in securezero.c is
   the most any may ask for.

3. **The native kernel's stack.** A kernel process has 16K (`KSTACK`).
   The clearing function's frame is the smallest of 512, 1024, 2048,
   4096 and 6144 bytes that holds what is asked for, below the function
   that calls it. An ECDSA signature used 4.8K there before and the
   clear's frame is no deeper than that by much; a hash called from far
   down a stack now goes 512 or 1024 bytes below itself where its block
   function went some 300. Nothing has run it on a board. Boot the virt kernel and a Pi and run
   `tests/host/baremetal_test.sh`'s crypto cases (`libsec_kat_test`,
   login, TLS); a stack overrun shows as the `KSTACKGUARD` canary's panic.

4. **Cost on a board.** On x86-64 the clear costs some tens of
   nanoseconds a call (384 word stores for AES-GCM and HMAC; 64 for a
   SHA-256, a Keccak, a ChaCha or a Poly1305 call, 128 for a SHA-512),
   which is most of the cost of hashing a few bytes (COST, below). On a Zero 2
   W measure a small AES-GCM record and an HMAC before and after
   (`tests/host/armcrypto_test.sh` prints speeds); if it matters for 9P
   over ssl's `aes_256_gcm`, lower `Gcmstack` to what step 2 measures.

5. **The timing test.** Done on a Pi 5 (Cortex-A76) and a Pi Zero 2 W
   (Cortex-A53), in the native kernel and under Linux, and on a Pi 4
   (Cortex-A72) under Linux: see TIMING, below. On an Apple M4 the
   post-quantum operations alone, on a desk in use. Left to do there:
   P-384 and SLH-DSA's tree, both too noisy to judge.

6. **DIT.** Arm cores promise data-independent timing for the instructions
   the constant-time code uses only while `PSTATE.DIT` is set. libsec's
   functions that are given a secret set it as they begin and put it back
   as they return (`DITON`, `include/dit.h`), and the native kernels set
   it on each core at start, where the core has it. No board here has: it is ARMv8.4's, and the Pis' A53, A72 and A76 and the
   Jetson Orin's A78AE are older. A run on them shows that the code added
   does no harm, not that DIT works; that needs an Apple M1 or later.

## TIMING

24 December 2026, in the native kernel, cycles by the processor's own
counter with interrupts off, each operation on inputs of many classes (a
secret of zeros, of ones, sparse, dense, half zero, random and so on)
interleaved with a fixed one; delays of 1, 4 and 16 cycles put in on
purpose show what a run could see.

**A Cortex-A53's 64-bit `mul` takes a cycle less when the upper half of
either number is 0.** One instruction timed alone: 1024 fewer cycles for
1024 multiplies; `umulh` and `adds` do not vary, and on the A76 none
does. No tool that follows branches and addresses sees it (valgrind,
steptaint and armtaint passed all of these). What it told, and now does
not:

| on the Zero 2 W | before | now |
|---|---|---|
| P-384 ECDH, key generation, signature | a scalar's digits that were 0 | no digit is 0 |
| P-256, secp256k1 | the same code | the same |
| Diffie-Hellman, 2048 bits | windows of the exponent that were 0: 3800 cycles of 8.1 million | worked modulo c\*m |
| Ed25519 signature | the signs of the limbs: 1000 cycles of 2.0 million, a key's own each time | 32-bit products |
| ML-DSA's transforms | the signs of the coefficients: 260 cycles of 64600 | 32-bit products |
| X25519 with the base point | the scalar's top four bits: 26 cycles of 715000, every key | 2p added to each number first |
| AES-256-GCM in C (GHASH, where there are no AES and PMULL instructions) | the hash key and the data: 10 cycles of 63300, one input 49 | a bit set above each number's own |
| ECDSA signature, P-256, P-384, secp256k1 | a key with limbs of 0, in Montgomery's form or out of it: 1/2 took 73 cycles less of 5.06 million on P-384; a random key has none | the key multiplied in two parts, by the nonce's inverse |

The last three were found under Linux, below, and not in the native
kernel, whose classes and limits missed them.

With the first five changes nothing varied with a secret beyond what a
run in the native kernel can see, on either board: P-384 (three operations), P-256 (two), secp256k1's
public key, Ed25519, X25519, Diffie-Hellman with the generator 2 and a
random base, ML-KEM-768 and -1024 encapsulation and decapsulation,
AES-256-GCM, HMAC-SHA-384, ML-DSA's transforms.

ML-KEM and ML-DSA key generation do vary, by the standards' rejection
sampling. On the Pi 5 the samplers timed alone on the same seeds go with
the whole (r 0.989 to 0.9995); on the Zero 2 W the counts of numbers
tried and refused account for 94 to 99.97% of the variance. ML-DSA's
signature varies with the number of its attempts, which is public.

**Under Linux**: the timing test (`ct_leak_test.sh -t`'s adapters and
runner) in a Linux 6.18 run from memory by `tryboot`, three cores
isolated, eight links of the code, gcc `-O`. The limit is the difference
a run would find nine times in ten. 25 December 2026, after the last of
the changes above and with `DITON` in the code: the Pi 5 and the Pi 4
(Cortex-A72, which has no AES, PMULL or SHA instructions: all of it is the
C) with 922b1f097, the Zero 2 W with e750196a5.

| | Pi 5: cycles, limit | Pi 4: cycles, limit | Zero 2 W: cycles, limit |
|---|---|---|---|
| P-384 ECDH | 5010329, 75 | 5818257, 24 | 11969236, 41 |
| P-384 signature | 2145720, 37 | 2460166, 54 | 5186507, 67 |
| P-384 key generation | 1694288, 27 | 1969341, 7.8 | 4156014, 41 |
| P-256 ECDH | 1747262, 54 | 2126165, 11 | 4478550, 35 |
| P-256 signature | 769854, 24 | 943469, 12 | 1945635, 54 |
| P-256 key generation | 618169, 14 | 754268, 2.3 | 1587235, 65 |
| secp256k1 signature | 1298145, 32 | 1688133, 44 | 3354299, 81 |
| secp256k1 public key | 1188581, 29 | 1535589, 2.9 | 3054559, 59 |
| Ed25519 signature | 935086, 27 | 1188580, 5.8 | 2447772, 300 |
| X25519 | 483418, 5.8 | 538959, 0.32 | 746830, 7.5 |
| X25519, base point | 483119, 5.5 | 538976, 0.17 | 748329, 5.9 |
| ML-KEM-768 encapsulation, decapsulation | 189923, 8.9; 249481, 21 | 273258, 18; 364132, 24 | 613489, 84; 772609, 150 |
| ML-KEM-1024 encapsulation, decapsulation | 280463, 16; 350057, 22 | 445103, 30; 536713, 45 | 860013, 140; 1109514, 200 |
| AES-256-GCM encryption, decryption | 11470, 0.87; 11595, 0.82 | 35246, 0.04; 35333, 0.044 | 64157, 4.6; 64242, 4.8 |
| ChaCha20-Poly1305 encryption, decryption | 4219, 0.27; 4272, 0.25 | 5613, 0.017; 5704, 0.014 | 11301, 0.48; 11479, 0.065 |
| HMAC-SHA-384 | 6532, 0.28 | 8137, 0.047 | 15987, 1 |

All pass. So do, on the three, Ed25519's public key, AES-256-CBC,
HMAC_DRBG, SHA-256, SHA-384, SHA-512, SHA3-256 and SHAKE256: 35 of 41
operations on the Pi 5 and the Pi 4, and the six that do not are the same
on both, key generation and signature below. The Zero ran 39, without
ML-DSA's whole signature: 35 pass, and the four are the key generations.
Its longest operations (the curves', ML-KEM-1024's decapsulation) were
judged for a shift of the time alone, or have no limit for a difference
that comes late in the run, as P-384 key generation on the Pi 4. (The
adapter's `aes256c`, meant for the C, is the instructions on a Pi 5: its
switch is x86-64's alone. The C was timed on the Pi 4 and the Zero.) The
Pi 5's and the Zero's runs of the day before found nothing else.
Decryption
is without the class of a bad tag, which is refused early: that it was
bad is the answer. Key generation in ML-KEM and ML-DSA differs, by the
rejection sampling; ML-DSA's whole signature is too noisy for this test
to judge (one attempt of it is judged below). The controls with a leak put in were found on every board. On
the Zero the control that has none was found to differ as well: its own
arithmetic (`a = a*b + c`) goes to 0 for one input in four, which the
core multiplies faster. With the top bit of a and b set it passes, at a
limit of 0.02 cycles.

**The post-quantum pieces**, 25 December 2026, crypto of e750196a5. A
whole ML-DSA signature is too noisy because its number of attempts, which
is public, varies; a whole SLH-DSA signature is too long. `adapter3.c`
has what is left when the public part is held still: a signature accepted
at its first attempt with the secret vectors as inputs, key generation
under one public matrix, decapsulation under a secret vector that is an
input, and SLH-DSA's parts that take the secret seeds, on small trees
(two FORS trees of sixteen leaves; a one-time signature with a Merkle tree
of four). The boards as above; the Apple M4 under macOS, on a desk in use.

| cycles, limit | Pi 5 | Pi 4 | Zero 2 W | Apple M4 |
|---|---|---|---|---|
| ML-DSA-65 signature, one attempt | 815376, 150 | 1184521, 220 | 2373401, 240 | 356297, 160 |
| ML-DSA-87 signature, one attempt | 1221902, 190 | 1892754, 350 | 3566365, 320 | 550127, 240 |
| ML-KEM-768 key generation | 160817, 12 | 256794, 16 | 495762, 51 | 71651, 7.4 |
| ML-KEM-768 decapsulation | 250437, 19 | 379163, 21 | 815972, 110 | 107779, 12 |
| ML-KEM-1024 key generation | 244744, 21 | 399624, 24 | 753683, 89 | 108964, 13 |
| ML-KEM-1024 decapsulation | 354655, 19 | 558600, 39 | 1109237, 150 | 154224, 22 |
| SLH-DSA-192s PRF | 1642, 0.11 | 3101, 0.027 | 4298, 0.13 | 833, 0.94 |
| SLH-DSA-192s message PRF | 1708, 0.14 | 3162, 0.0099 | 4524, 0.019 | 834, 1.1 |
| SLH-DSA-192s FORS | 160796, 10 | 296611, 1 | 413341, 11 | 77722, 16 |
| SLH-DSA-192s one-time signature, tree | 6056756, 130 | 11173089, 110 | 15440696, 54 | no verdict |
| SLH-DSA-256s PRF | 1674, 0.13 | 3152, 0.02 | 4397, 0.44 | 834, 1.1 |
| SLH-DSA-256s message PRF | 1736, 0.16 | 3272, 0.0095 | 4620, 0.021 | 834, 0.95 |
| SLH-DSA-256s FORS | 164339, 12 | 298790, 1.5 | 420773, 11 | 79379, 15 |
| SLH-DSA-256s one-time signature, tree | 8152713, 130 | 14744981, 25 | 20890677, 84 | no verdict |

All with a verdict pass: 14 of 14 on each Pi (the Zero's
XMSS rows for a shift of the time alone), 12 of 14 on the M4, where
the two long ones were too noisy (limits of 680 and 970 cycles with 60 s
samples). The ML-DSA rows judge a shift of the time alone, not its spread:
the challenge's sampling and the hint's packing, both public, still vary.
A leak planted after the signature, a step for each of the first 256
coefficients that has one value, is found on the three Pis at both sizes and on
the M4 at ML-DSA-65, the one tried there; so are the controls.

## COST

What the clears of the second round cost on x86-64, in instructions a
call (callgrind; the C paths, gcc `-O`), before and after:

| | before | after | |
|---|---|---|---|
| SHA-256 of 32 bytes | 5670 | 6099 | +7% |
| SHA-256 of 4K | 338762 | 339469 | +0.2% |
| SHA-512 of 32 bytes | 7270 | 7953 | +9% |
| SHA3-256 of 32 bytes | 7269 | 7672 | +5% |
| HMAC-SHA-384 of 32 bytes | 30041 | 33123 | +10% |
| ChaCha20-Poly1305, 64 bytes | 6061 | 8528 | +40% |
| ChaCha20-Poly1305, 4K | 181768 | 191795 | +5% |
| AES-256 key setup and CBC of 64 bytes | 9475 | 10149 | +7% |
| SLH-DSA-192s key generation | 3180 million | 3364 million | +5% |

The cost is by the call, so it is small messages that pay. ChaCha20-
Poly1305 pays most: each `poly1305_update` clears (five to a message)
as well as the whole. If a board shows it matters, clear in
`poly1305_finish` alone.

## SPEED

What was made faster with the notes in hand, and what is still to decide.
Times are one x86-64 server core (gcc `-O`), which says little about a
board: `tests/crypto_bench.b` is the thing to run on each board before and
after, and its numbers belong here.

**The board run** (a Pi 4 is still to do).  At the
board's console, from a card built from this branch and again from one
built from the commit before it (`d6be1038`):

	/dis/tests/crypto_bench.dis -t 5

It prints `sha384` and `hmac_sha384` in MB/s (what Venti's scores and
devssl's records cost) and, in microseconds an operation,
`mlkem1024_keygen`, `_encaps`, `_decaps`, `mldsa87_keygen`, `_sign`,
`_verify`, `p384_keygen`, `_ecdh`, `_sign`, `_verify`.  What the numbers
decide: whether the post-quantum operations cost enough on a board to be
worth bringing in the notes' code (below).  A handshake does one of each
ML-KEM operation between its two ends and a signature and a verification
or two; if those come to a few milliseconds, they are not what a user
waits for.

**Run, 24 December 2026** (the maintainer; native kernel, `-t 2`, two
passes, `d6be1038` against `4572572b`):

| | Pi 5 before | after | Zero 2 W before | after |
|---|---|---|---|---|
| sha384, MB/s | 226 | 338 | 49.6 | 87.5 |
| hmac_sha384, MB/s | 222 | 332 | 48.7 | 85.3 |
| sha256, MB/s | same | same | 29.9 | 55.0 |
| ssl hmac_sha384, MB/s | 49-51 | 70-75 | 38.9 | 59.1 |
| ssl aes_256_gcm, MB/s | 150 | 247-254 | 10.0 | 10.0 |
| aes256_gcm, MB/s | 369 | 360 | 10.5 | 10.5 |
| ML-KEM-1024 key, encaps, decaps, µs | 125, 122, 146 | 122, 120, 145 | 758, 862, 1058 | 738, 855, 1062 |
| ML-DSA-87 key, sign, verify, µs | 385, 1900, 412 | 385, 1900, 415 | 2062, 11500, 2297 | 2050, 10600, 2285 |
| P-384 key, µs | 2070 | 704 | 10542 | 3605 |
| P-384 ECDH, µs | 2057 | 2057 | 10492 | 10518 |
| P-384 sign, µs | 2257 | 888 | 11500 | 4537 |
| P-384 verify, µs | 4115 | 2747 | 20958 | 14062 |

What it says: SHA-384 is half as fast again on the Pi 5 and three quarters
faster on the Zero, and P-384's keys and signatures about three times.  The
reductions put in line gained nothing on ARM64 (the gain was gcc's on
x86-64).  The largest costs left are P-384 ECDH, which nothing here
changed (2 ms on a Pi 5, 10 ms on a Zero), and ML-DSA-87 signing on the
Zero (10 ms).  ML-KEM-1024 is a seventh of a millisecond an operation on a
Pi 5 and a millisecond on a Zero: not what a handshake waits for.  AES-GCM
alone read 2.5% slower on the Pi 5 (369 to 360); nothing here changed
AES-GCM, and it is not explained.

Also from that run: `tests/host/ctleak/accept` did not match armtaint's
output on AArch64 (its format, and gcc's `.constprop` names), so public
decisions in `ecc.c` and `secp256k1.c` showed as unaccepted there; it takes
both now (`ct_leak_arm64_test.sh`, above). Open: `ecc_test` and
`secp256k1_test`'s valgrind stages failed with clang on ARM64 Linux, on
master too (their allowance goes by function names; secp256k1's has since
been given the two functions clang's known-zero register shows in, which
are the two armtaint names under QEMU, and ecc.c is clean there with clang
18: run both again on the board).

Traced since, on x86-64, where scan says the same: scan's "the sizes of
heap or mappings follow the secret" of ML-DSA signing was the number of
rejections, which is public by design. `matvec_mul_dsa` allocated two
polynomials at each call, and signing calls it once for each attempt, so
the heap held two blocks more for each rejection. They are now two
polynomials of the caller's state, allocated once, and scan no longer
reports it, on AArch64 neither (`ct_leak_arm64_test.sh`, under QEMU).

For scale, the hosted emulator on a shared x86-64 server core, `-c1`,
this branch (noisy: other work was running): sha384 298 MB/s, hmac_sha384
248 MB/s; ML-KEM-1024 138, 141 and 89 µs; ML-DSA-87 301, 1142 and 313 µs;
P-384 353, 1434, 652 and 1951 µs.

| | before | after | how |
|---|---|---|---|
| SHA-384, SHA-512 | 100% | 73% of the instructions | rounds unrolled, 16-word schedule (`libsec/sha512block.c`) |
| SHA-256 in C (Pi 3, Pi 4: no SHA instructions) | 100% | 71% | the same (`libsec/sha256block.c`) |
| P-384 key generation | 0.63 ms | 0.22 ms | the base point's multiples are constants (`libsec/eccbase.h`, `ptbasemul`) |
| P-384 signature | 0.68 ms | 0.27 ms | the same |
| P-384 verification | 1.29 ms | 0.85 ms | the same, for its half on the base point |
| P-256 key generation, signature, verification | 0.28, 0.30, 0.56 ms | 0.09, 0.11, 0.35 ms | the same |
| P-384 ECDH | 0.62 ms | 0.62 ms | not changed: see below |
| ML-KEM-1024 (key, encapsulation, decapsulation) | 100% | 87% of the instructions | the reductions and the base multiplication put in line (`libsec/mlkem_ntt.c`) |
| ML-DSA-87 (signature, verification) | 100% | 95% | the reductions put in line (`libsec/mldsa_ntt.c`) |

Speed is wanted for CNSA 2.0's set (ML-KEM-1024, ML-DSA-87, SHA-384, AES-256)
and not for the legacy pieces; the P-256 and SHA-256 gains above came with
P-384's and SHA-384's, the code being shared or the same shape.

Half of ML-DSA-87's instructions, and two fifths of ML-KEM-1024's, are the
Keccak permutation, which is already about what portable C gives (written
with its 25 lanes in locals it is 9% fewer instructions with gcc on x86-64,
none with clang, and 6% smaller compiled for ARM64: not taken).  What would
cut it is not running it: in a signature or a verification half of the
permutations expand the public matrix from the key's seed, the same for
every use of a key.  A key kept expanded (the note's "prepared key") would
make the signer's own signatures and repeated verifications under one key
about twice as fast; it needs a place to keep it that several processes can
share, which libsec has not.

Not done, because each brings another body of code into the tree, which is
the owner's to decide (measured here against copies built from the notes):

- **P-384 as note 000002 has it** (`code/small`: C, with assembly for x86-64
  and AArch64). Its portable C makes a key in 23 µs, signs in 22 µs, does ECDH
  in 111 µs and verifies in 125 µs on the core above: 5 to 12 times what
  libsec does after the change, and its assembly 3 to 4 times that again.
  libsec's formulas are the complete ones (no exceptional case to reason
  about) and its field arithmetic is generic over the two curves; the note's
  is a comb with its own formulas, each with a proof.
- **ML-KEM, ML-DSA and SHA-3 as note 000003 has them** (`code`: C, with
  assembly for AVX2, AVX-512 and NEON). In C it is about what libsec is for
  ML-KEM and twice as fast for ML-DSA signing; its assembly is 10 to 20 times
  libsec on x86-64, and the note measures, on a Neoverse N1 (the kind of core
  a Pi 5 has), ML-KEM-1024 at 22 to 28 µs an operation and ML-DSA-87 at 98 µs
  a key or verification and 197 µs a signature.
- On a board, measure first: where the time of a login, a TLS handshake or a
  file read goes says which of these is worth its size.

## Not covered anywhere yet

- SLH-DSA signing under a stepper (key generation alone is 3,300
  million instructions). `slhdsa_test.sh` signs under valgrind with
  SK.seed marked secret: the only branches it reaches are the chain
  lengths of the nodes the one-time keys sign and the check that the
  signature verifies, both of values in the signature. Its parts that
  take the secret seeds are stepped and timed on small trees
  (`adapter3.c`; TIMING, above); a whole signature's time has not been
  measured. scan (x86-64) on key generation finds 72 bytes
  on the stack, the tree's nodes that `accept` lists for steptaint;
  on signing it compared too few calls to say. RSA key
  generation, and RSA's blinding number: it is inverted by libmp's
  general arithmetic, whose time and sizes follow it, and the test
  gives it as known. DSA, ElGamal and the rest of libmp are in their
  own tests (ctgrind, x86-64).
- Windows: `secureStackClear` covers the word under each return
  address with `__builtin_frame_address`, which MSVC has not; there the
  clear is as it is without it, and nothing has measured it.
- crypto-notes' valgrind tool (a patched Valgrind 3.27.1, from
  sourceware.org) was not built; steptaint covered the same ground on
  x86-64, and on AArch64 it is a second opinion beside armtaint.
- MXCSR: at `-O2` compilers vectorise the lattice arithmetic, and on
  some Intel cores a vector multiply's time depends on MXCSR unless it
  is 0x1fbf (Intel's guidance). The test sets it; nothing in the tree
  does. Only an x86-64 build at `-O2` is affected: the emulator is `-O`.
- Registers and vector registers hold values made from the secret when a
  call returns. C cannot clear them.
