# One soak for every Raspberry Pi — design

Status: agreed 2026-11-07; first cut of the runner in `tests/soak/soak.py`, to be test-run on the 3B+ once today's soaks end. It replaces three harnesses that drifted apart.

## Why

While the software was unstable, what mattered was comparing a soak with the last one on the same board, so each board's harness was kept frozen. Now that the software is settling, the question is "does this hold on every board?", and the current harnesses can't answer it:

| | 3B+ | Pi 4 | Pi 5 |
|---|---|---|---|
| harness | `soak/soak.py` + `radios.py` | `soak.py PIBOARD=pi4` + `extras.py` (+ `leak1107.py` today) | `pi5/soak5.py` + `soak5.sh` + `failwatch.py` |
| driven over | network console | network console | serial line |
| TLS | – | – | `tls_live_test` every 10 min (internet servers) |
| random numbers, RSA keys | – | – | yes |
| storage | `/tmp` churn only | `/tmp` churn | SD read/write, NVMe, kfs |
| buses, GPIO | GPIO jig (battery, daily) | – | SPI loopback, I2C, GPIO loop, PWM |
| radios | Wi-Fi push + Bluetooth (`radios.py`) | – | BLE scan + classic inquiry |
| VMs | – | `MULTIVM`, `VMSTRESS` options | jitbench in VMs 1–2, memtouch in VM 3 |
| USB gadget | – | disk/ncm/ecm/hid cycle | ncm traffic |
| network | 64 MB in every 10 min | in + out | in + out on wired, Wi-Fi, USB |
| memory sampled | `main` every 5 min | main, heap, image every minute | main, heap, image every 5 min |
| call sites | `/dev/memtags` hourly (`tagsnap.sh`) | – | – |
| heat | – | temp, throttle | temp, throttle, fan |
| failure output kept | battery logs only | partly | `bad.log` (was overwritten until today) |
| stop/alarm watcher | `soakwatch.py` | `soakwatch.py` | `soak5.py` stops on reboot or 3 timeouts |

Each harness was written by the session that brought up the board, for what that board could do then, and nothing ever merged them back. The result:

- **Coverage differs.** The Pi 5's TLS errors can't be checked on the other two boards, because nothing there makes a TLS connection.
- **Options go unrecorded.** VM stress on or off changes results, and the logs don't say which.
- **Samples and output differ.** Different sampling intervals, log formats and meanings of "failed" mean results can't be lined up.
- **None of it is versioned.** `~/pitools` lives outside git; the SSD failure on 2026-11-06 is a reminder.

## Principles

1. **One harness, in the repo** (`tests/soak/`), versioned and reviewed like any test. Board-specific behaviour comes from probing the board, never from `if board == ...`.
2. **A catalogue of loads.** Each load declares the resources it needs. The harness runs every load whose resources are present, skips the rest, and **flags each skip with its reason**. A skip never blocks the run.
3. **Resources are probed, at the start and throughout.** Is there an NVMe, is `/net/bt` up, does the gadget link answer, is the GPIO jig wired? If a resource goes away mid-run (the gadget cable moved to another board), that load is flagged *lost at t=...*, not failed, and the run goes on.
4. **The same core on every board.** A load the hardware allows runs the same way, for the same duration, with the same pass rule, on every board.
5. **Options, not forks.** VM stress, run length, sampling interval and load intensity are named options. They are printed in the run header and in the summary.
6. **Every failure is kept.** Each failure's output is saved with its time, never overwritten by the next run of the loop.
7. **One output format, and a ledger.** The same per-interval line, the same summary table and one ledger row per run, on every board.
8. **Shared host resources are reserved, not assumed.** The Jetson's NIC, its Bluetooth adapter, the USB gadget cable, minipc and the 6666 export are shared by every board's soak. Today the Pi 4's transfers ran at a third of their usual rate while the Pi 5's soak loaded the same Jetson NIC.

## Shape

```
tests/soak/
  soak.py           the runner: probe, start loads, sample, judge, summarise
  loads/            one file per load: needs(), start(), check(), stop()
  probes.py         resource probes (board side over the console, host side locally)
  samplers.py       memory, memtags, heap census, heat, interfaces
  hostres.py        reservations on the Jetson's shared resources (lock files)
  board/            the Limbo/sh pieces that run on the board (soakd.sh)
  README.md
~/soak/runs/<board>-<date>-<kernel>/   one directory per run (outside the repo,
                                       copied to the ledger's store at the end)
```

**Talking to the board.** Every load and sampler works over either transport. The network console is preferred: serial cables are scarce, and a console can hold several sessions at once. Serial is the fallback, for boards without a console or with a broken network. It always *reads* the serial line through the capture (`sercap.py`), never a second reader. The board-side loops (`soakd.sh`) run in a namespace of their own and stop when `/tmp/soak/run` goes (not `soak.py`'s `/tmp/soak.run`, so the two can never stop each other). That fixes the 2026-10-18 problem of loops outliving the soak. Each loop writes `tick`, `bad`, `.out` and `.err` files under `/tmp/soak/<load>/`, as `soak5.sh` does, but each failure goes to `/tmp/soak/<load>/fail-<n>`, so nothing is overwritten.

**Two board-side traps found on the first runs:**
- In Inferno's shell, `@{ }` does not fork the namespace. A bind inside one leaks into the loops' shared namespace, and the run's TLS CA replaced every trusted root. Use `sh -c '...'`, which forks the namespace by default.
- A braced block has its own arguments, so `$1` is empty inside it. Take arguments into variables first.

**Passes are counted, not iterations.** Each board loop iteration starts with `begin NAME`, which counts a run and sets `passok`. Any `bad` clears `passok`. The iteration ends with `done NAME`, which ticks a pass only if nothing in it failed. The summary shows runs, passes and fails. The runner refuses a load whose body does not end in exactly one `tick` it can turn into a `done`. Each loop keeps its two counts as numbers and overwrites `/tmp/soak/NAME/runs` and `ticks` with them, so the files stay a few bytes long. They used to get a line appended per iteration. `/tmp` is memfs, which keeps its data on the Dis heap, so on the Pi 5's 12 h run of 2026-11-12 the heap grew 0.6 MB an hour from the counters alone (3.3 to 10.4 MB, all of it given back when the two files were removed). A real leak of that size would have been hidden.

Before this fix every load ticked unconditionally, so failed iterations counted as passes. The Pi 5's I2C showed "490 passed" while every read failed.

**I2C needs a device.** The i2c load runs only if a device acknowledges at `--i2c-addr` (0x50 by default) on i2c1. A bus with nothing on it is absent hardware, skipped with that reason. A real test needs a device fitted, such as a 24Cxx EEPROM at 0x50. The Pi 5's header buses have none: infernode-63 found nothing acknowledging from 3 to 119.

**The TLS server** is shared: one CA and one server certificate in `~/soak/tls-cnsa`, both P-384 signed with SHA-384, and one httpd(8) serving TLS 1.3 from the hosted emulator (the tree's `emu/Linux/o.emu`) on the Jetson's port 8445, started by whichever run needs it first and left up for the others. The run checks it with the tree's own client (`tlsperf` in the emulator, against the run's CA) before the load is run. It was `openssl s_server` on 8444 (`~/soak/tls`, a P-256 certificate under an RSA-2048 CA); since the tree's TLS speaks CNSA 2.0's core alone (legacy(2)) and the Jetson's OpenSSL 3.0.2 has no ML-KEM, every handshake failed (544 in the Zero's soak of 2026-12-29, none of them the board's). The Jetson's firewall opens 8444 and 8445 to the LAN for these alone (8443 is the TAK web API's), so per-board ports would fail.

**Where the loads run.** The network sink and source, and the samplers, stay in VM 0. On a board with several VMs, the stress loops run in VM 1, once a probe shows that VM 1 sees `/tmp/soak`, `/n/dos` and `/net`. In VM 0 the loops share its interpreter with the sink. That cut a Pi 4's inbound rate from about 920 to about 150 Mbit/s on every kernel since 10-29 (infernode-e5's bisection, 2026-11-08). The old soaks' push rates therefore measured their own loops, not the network. The VM is recorded as `loopsvm`, and `--loops-vm` overrides it.

**Board identity** comes from `~/pitools/boards`, found by MAC through `boardip.py` and by serial port through its by-path name, never `ttyUSBn`. The runner records the kernel's size and sha1 from `/dev/bootimage` and the card's `/dis` state: md5s against the build, with the number that differ. A run on a stale card says so in its header ([[bench-card-dis-stale]]).

## The load catalogue

Core loads run on every board. Gated loads run where their resource exists.

| load | needs | from | what it does | pass |
|---|---|---|---|---|
| **fs** | – (core) | soak.py loops 0–3 | copy/ls/echo/cat churn on `/tmp` and `/dis`; `/dev/memory` reads | loops stay up |
| **proc** | – (core) | soak.py | process churn (spawn, exit, kill of its own children only) | no stuck processes |
| **net-in / net-out** | wired (core) | soak.py, extras, soak5 | 64 MB in and out every 10 min; rate logged | no failure; rate within its band |
| **net-frag** | wired + a fragment-carrying path (probed) | ethernet battery | fragmented echoes every hour | ≥ host baseline (measured host-to-host on the same path, since the path may lose fragments) |
| **tls** | wired + Jetson TLS server (core) | soak5 (made local) | handshake and a GET against httpd(8) in the emulator on the Jetson, every 2 min; TLS 1.3 with the CNSA 2.0 core at both ends (SecP384r1MLKEM1024, AES-256-GCM-SHA384, ECDSA P-384); verified with the run's P-384 CA; needs no internet | every handshake and read |
| **tls-live** | internet + a set clock (gated) | soak5 | the current `tls_live_test` against example.com and cloudflare.com, every 10 min | flagged, not judged: the internet is not ours |
| **rng** | – (core) | soak5 | `/dev/random` at 4 MB/min; two reads never equal | never equal |
| **rsa** | – (core) | soak5 | `auth/rsagen -b 1024` every minute | no error |
| **jit** | – (core) | extras | jitbench2 every cycle, timed | no crash; time within band |
| **vm** | multi-VM kernel (probed: `#X`) | soak5, extras | jitbench in VMs 1–2, memtouch in VM 3 | VMs advance |
| **vmstress** | option `--vmstress` + multi-VM | extras | vmstress(1): echo servers, allocators, kills across VMs | 0 failures, report advancing |
| **sd** | card (core) | soak5 | read 64 MB; write, verify, remove a 1 MB file on `/n/dos` | verified |
| **nvme** | `#S/nvme0` (gated) | soak5 | raw reads; raw write+verify only on a `--scratch nvme=PART` partition | verified; media errors 0 |
| **kfs** | `--scratch fs=PART` (an NVMe partition) | new | kfs(4) on the first GB of PART: 40 files of 8 KB written, read back and removed every 30 min, begun inside a network push; `kfscmd check` hourly; unmounted and started again every 6 h, a file written at the start compared | every cycle; the check reports nothing but its counts |
| **gefs** | `--scratch fs=PART` | new | gefs(4) on the second GB: the same files, synced and read back; a snapshot kept while its file changes, then deleted; `check` hourly; halted, `gefs -c` offline and started again every 6 h, a file written at the start compared | every cycle; checks `ok` |
| **video** | camsrv, videnc, feedrate on the card | new | `camsrv -t` (the simulated sensor, Bayer to I420, 288x162 at 30 fps) held for the run with videnc(1) beside it, exported on 8704; read whole as a live viewer reads it (`tests/feedrate`), a minute at a time | at least 100 frames a minute |
| **video-remote** | the Jetson's emulator and tree | new | the feed as JPEG on the Jetson: vidjpeg(1) over Ethernet, read as a live viewer 5 min every 30 min | at least 2 frames a second |
| **usbdisk** | gadget `disk` reservation (gated) | extras | copy + md5 of 4 MB on `/n/usb0` | verified |
| **usbnet** | gadget `ncm`/`ecm` reservation (gated) | extras, soak5 | 32 MB each way | no failure |
| **usbhid** | gadget `hid` reservation (gated) | extras | FunctionFS pointer; board must claim it | claimed every cycle |
| **wifi** | Wi-Fi associated (gated) | radios.py, soak5 | 32 MB push to its address | no failure |
| **bt** | `/net/bt` up + Jetson adapter reservation (gated) | radios.py, soak5 | l2ping, L2CAP 2000×600 B, RFCOMM 1000×500 B, inquiry, LE scan; links back to 0 | data intact, no leaks |
| **bt-data** | `/net/bt` up, the board's address, the Bluetooth peer's reservation (gated) | new | an RFCOMM echo of 512 KB from the Bluetooth peer (`--bt-host`, else the Jetson) to the board's bt9p (`listen` on `rfcomm3`, held beside the network sinks), every 10 min; the board's bt-scan loop is held off while it and bt run (an inquiry beside a live link dropped the Zero 2 W's links: 4 of 10 rounds against 0 of 10, 2026-12-31) | every byte echoed and equal |
| **hci** | `#H` (hci(3)) with bt9p on `/dev/hci0/data` (gated) | new | the radio line's status every 2 min | no framing, parity, overrun, dropped, bad-type or refused count risen; framing never lost; no reset; still open; rx moving while bt-scan runs |
| **gpio** | GPIO jig (gated, probed by loopback) | gpio battery, soak5 | toggle and read back each loop pair; PWM | every read |
| **spi / i2c** | `#Q` / `#J` with loopback/device (gated) | soak5 | SPI loopback compare; I2C reads | compare equal |
| **draw** | a display (gated) | soak5 | drawbench every 30 s | no error |
| **board** | per device (gated) | soak5 | RTC, fan, nvmestat, `#P` reads | no error |
| **console** | serial captured (core) | serialwatch.sh | hourly: the serial shell runs a command (the 2026-11-07 wedge) | runs |

Batteries (Ethernet, Bluetooth, GPIO) run at the start and the end of every run, whatever its length, and daily in long runs. That way a 12-hour run has before and after results, unlike today, where the daily battery never fires in 12 hours.

## Intensity, and not wearing out the hardware

The aim is to test the hardware, not wear it out. The rules:
- **Reads are cheap**, so they stay frequent.
- **Writes to flash are small, verified and budgeted.** Each run reports what it wrote to each device.
- **Raw block devices are never written** unless `--scratch DEV=PART` names a partition for it. The Pi 5's NVMe is a store with data on it.
- **What a soak needs from writes is that they keep happening, not volume.** It is for interactions and leaks: a write's DMA and interrupts meeting a network push, a file server's state over two days. Throughput and crash safety have tests of their own (`fsbench`, `tests/host/gefs_crash_test.sh`, `tests/host/kfscheck_test.sh`). So the file-system cycles are small and begin 1.5 s into a network push (the Wi-Fi one, the longest; the wired one without Wi-Fi), and a cycle with no push in 45 min goes anyway.
- **The card is the boot device**: it gets reads and one small file an hour, and no file system load.
- **The file-system loads take 2 GB at the start of the `--scratch fs=` partition** as two partitions made with `nvmepart` in `#S/sdctl` for the run; the disk's own partition table is not written. Each run reams them. On the Pi 5 that is `fs=nvme0p3`.
- **The file servers must not look like a leak.** gefs runs with a 4 MB cache (`-m 4`; its default 64 MB would fill for hours), filled at setup before the heap's baseline, and keeps its automatic snapshots 5 a minute and 2 an hour (`retain main 5@m 2@h`) so their number is steady within two hours. kfs's buffers are made at its start. The video servers run the whole soak, so the frame ring is in the baseline.

`--profile gentle|normal|stress` sets every area. `--stress storage,net,cpu,vm,fuzz` raises single areas to stress. Both are recorded in the header, summary and ledger.

| | gentle | normal | stress |
|---|---|---|---|
| SD raw reads | 16 MB / 10 min | 16 MB / 2 min | 64 MB / 30 s |
| SD file writes (verified, removed) | none | 1 MB / hour = 24 MB a day | 1 MB / 10 min = 144 MB a day |
| NVMe raw reads | 64 MB / 10 min | 64 MB / 2 min | 256 MB / 30 s |
| NVMe raw writes (`--scratch nvme=` only) | none | 1 MB / 5 min = 288 MB a day | 16 MB / min = 23 GB a day |
| kfs and gefs cycles (`--scratch fs=` only) | hourly | every 30 min: about 20 and 50 MB a day | every 10 min |
| network pushes | 16 MB / 30 min | 64 MB each way / 10 min | 64 MB each way / min |
| connection churn | 50 + 2 half-open | 200 + 8 half-open / 10 min | 1000 + 32 half-open |
| JIT, RSA keys, random | every 15 min / 10 min / 256 KB | 5 min / 1 min / 4 MB | 1 min / 10 s / 16 MB |
| sysfuzz | off | off | 10 min an hour, scratch in `/tmp` |

## Loads added for the security and fuzzing work

These cover what no harness exercised before:
- **churn:** TCP connects and closes, and half-open connections held for 60 s. The board's conversation count must come back down afterwards. This exercises the fixes for reaping half-open TCP state, bounding queues and pre-auth limits.
- **latency:** a ping every minute, average and maximum. #1033's problem was latency, and nothing measured it continuously.
- **tls:** handshakes and reads against a local server (above).
- **fuzz:** `sysfuzz` on the board, opt-in. It is the tool that found many of the bugs the kernel work fixed, and the boards never ran it.
- **samplers:** process count, TCP conversations and board-clock drift every minute. A slow growth in processes or conversations is a leak that pool sizes can hide.
- **serial detectors:** besides panics, the kernel's complaints (`out of memory`, `won't halt`, `ether0rx`, a full input queue, `wedged`) are counted in the summary.

## Samplers

The same intervals on every board:

- every minute: `main`, `heap`, `image` pools (`/dev/memory`); the heap's live objects; the kernel's size and sha1 (a fallback to the old kernel shows as a change).
- every 5 minutes: temperature, throttle word, fan; interface counters (in, out, errors, drops) for every interface; processes count.
- every hour: `/dev/memtags` (call sites, symbolised at the end with the run's own ELF); `ps` in full; `/dev/heapaudit` when the kernel has it.
- floors, not raw samples, for leak judgements: the minimum of the last 6 samples, as the Pi 4's camera soak did. Process churn makes single samples noisy.

## Judging

The runner stops and alarms (soakwatch's job, folded in) on:
- a panic or a fault on serial
- a reboot or a fallback to the old kernel
- the board not answering for `--outage-max` minutes (default 120). Three samples unanswered begin an **outage**, not an alarm: the run logs it, waits, and goes on when the board answers again, checking then that it did not reboot or change kernel. A board whose only link is Wi-Fi loses it whenever the router's Wi-Fi goes, which a home router's did for 79 min (2026-12-01) while the Zero 2 W rejoined by itself; the run had given up three minutes in. The summary lists the outages and their length; failures counted during one are the outage's
- heat past the soft limit (hard throttling, a capped clock, under-voltage, 85 °C)
- a core load failing twice in a row

A network push (net, wifi, usbnet) fails when it moves less than 1 MB in 15 s. It is followed until it moves again, or for 180 s, and then abandoned. The failure's file says which step it stopped in (connect, send, the board closing, receive), at which byte, and for how long. It also holds both ends' TCP view at 15 s and again afterwards: the host's `ss -ti` for the socket, and the board's conversations on the sink ports, `/net/tcp/stats` and `/net/ipifc/*/status`. If the board's console did not answer during the stall, the file says so and how long it waited. A single 15 s socket timeout used to end the push as `exception: timed out` and recorded nothing more.

At the end it writes a **summary**:
- **header:** board, kernel size and sha1, commit, card `/dis` state, options, host contention seen, network outages
- one row per load: ran / skipped (why) / lost (when); passes, failures, the first failure's file
- pool floors at the start and end, and the slope per hour
- the ten call sites that grew most, by bytes and blocks
- rates for each network path, with their band
- battery results before and after

It also appends one **ledger** row (board, date, kernel, options, length, result, the main and heap pools' slopes) to `~/soak/ledger.tsv`, so any two runs on any boards can be set side by side.

## Shared host resources

`hostres.py` takes a lock under `~/soak/locks/` for each of these: the Jetson NIC for bulk pushes, the Bluetooth adapter `hci0` (`hci0@HOST` for a `--bt-host`), the USB gadget, minipc, and the 6666 export.

**The Bluetooth peer.** `--bt-host HOST` runs the bt and bt-data loads from HOST's Bluetooth over ssh: `sudo -n l2ping` there, and the echo round (`BTECHO` in `soak.py`) sent as `python3 -`. HOST must be paired with the board and have passwordless sudo; the `btpeer` resource checks both. Use it: the Jetson's own Bluetooth, a Realtek RTL8822CE on Realtek's `rtk_btusb` 3.1 with `rtk_btcoex`, drops the link within seconds of a one-way upload. 512 KB uploaded to a Zero 2 W failed 20 of 22 rounds from the Jetson and 0 of 9 from minipc's Intel AX200, to the same board and kernel (1 Jan 2027; interleaved, 3 of 3 against 0 of 3). As the peer it measured itself: the 12-31 soak's 34 of 131 bt-data failures, each a supervision timeout after a Broadcom vendor event `ff 52 01`/`52 00` on the board. The Zero 2 W's soaks use `--bt-host mini`.

- **Bulk network pushes are staggered.** Two boards' 64 MB pushes never run at once: each run takes the NIC lock for its push.
- **Contention is recorded.** When another run holds a lock, the run waits, up to a bound. Every wait is logged and ends up in the summary as "host contention".
- **The gadget belongs to one board at a time.** Its lock records which board holds it and since when.
- Locks are advisory; sessions still ask each other before touching a board ([[ask-before-using-a-board]]).

## Board profiles today

Probed, not declared. The table shows only what each board would get as things stand.

| | core | gated loads available |
|---|---|---|
| 3B+ | all | bt, gpio (jig), wifi (if a `/n/dos/wifi` network is set), draw (HDMI) |
| Pi 4 | all | usb* (when it holds the gadget), bt, wifi, vm/vmstress, draw (DSI), camera (as a gated load, from today's camera soaks) |
| Pi 5 | all | nvme, kfs and gefs (`--scratch fs=nvme0p3`), video (simulated sensor; the Pi 5 has no camera driver yet), spi, i2c, gpio loop, pwm, bt, wifi, usbnet, vm, draw, board (RTC, fan) |

## Migration

1. **Wait for today's soaks to finish.** Collect their outputs; nothing is changed under them.
2. **Build the runner.** Port the loads one at a time, each with the pass rule it has now. TLS gets a local server. Then delete the parts of the old scripts that the runner replaces.
3. **Check equivalence.** Run the new harness on all three boards side by side for 2 hours each, with the old harness's loads switched on. Its rates, counts and pool slopes must match the old harness's on each board; where they don't, find out why before going on.
4. **Retire the old harnesses.** `soak.py`, `soak5.*`, `extras.py`, `radios.py`, `soakwatch.py`, `failwatch.py`, `tagsnap.sh` and `serialwatch.sh` go to `~/pitools/attic/`, with a note in the ledger of the run that replaced each.

## Keeping the boards busy

A board that is powered and answering should be soaking, not waiting for someone to remember it. `tests/soak/keepbusy.py` does that from a timer on the bench host (`tests/soak/systemd/`, every 30 minutes). Each time, every board in `~/pitools/boards` is in one of five states:

| state | meaning | what it does |
|---|---|---|
| soaking | a `soak.py --board` for it is running here | nothing |
| held | the latest line about it in `~/bt-device-coord.md` gives it to another session | nothing ([[ask-before-using-a-board]]) |
| unreachable | no address from `boardip.py`, or no answer on 17010 | nothing: it is off or unplugged |
| idle | none of these | runs the update hook, starts a soak, writes a claim |

- **It never takes a board from anyone.** A line naming the board ("Pi 5" matches `pi5`) that does not say free, released, idle or available, and is not its own `keepbusy:` claim, holds the board. To take a board back: kill the pid in the claim and write your own line. "pi5 free" hands it back.
- **It never stops a soak and never writes a kernel itself.** The latest build goes on through `~/soak/hooks/update BOARD`, an executable the bench host provides, run before each soak; it must use the candidate-first install (AGENTS.md). A failed update is reported in the status and the soak runs on the kernel the board has.
- **Per-board options** (the Pi 5's `--scratch fs=nvme0p3`, `--batteries`) go in `~/soak/keepbusy.conf`, one board to a line. The default is a 12-hour `normal` soak, so a board comes free twice a day.
- **What it reports:** `~/soak/keepbusy/status.txt`, one line per board with its state and its newest ledger row; `--dry` prints the same and changes nothing.

## The debug probe

There will be one SWD/JTAG debug probe. It is a reserved resource like the gadget cable: one board holds it, and the holder is recorded in the run header. The runner doesn't use it in normal running. When a board panics, hangs or stops answering, the run that holds the probe first takes a capture: registers and stacks of every core. Only then does anything reset the board.

Wiring the probe up is a gated item in each board's profile:
- 3B+ and Pi 4: JTAG on the GPIO header (`enable_jtag_gpio=1`).
- Pi 5: its debug connector.

Each board's support is confirmed on the board when the probe arrives, not assumed.

## The ledger

The pi-store is offline. The ledger goes in a small private repository of its own (`infernode-bench`, to be made), together with each run's `summary.txt` and memtags diff. That is small text only; raw logs stay on the Jetson. Each run pushes when it ends, so the record is off this machine at once. Bench details such as MACs and home-network addresses stay out of the public repo, and run churn stays out of master's history. Until that repository exists, the runner writes `~/soak/ledger.tsv` and the run directories, and they are copied to minipc as a second copy.

## Validation so far

On the 3B+, master c7d892104, 2026-11-07, the old `soak.py` (12 h) and this runner (2.2 h):

| | old soak.py | tests/soak/soak.py |
|---|---|---|
| inbound 64 MB push, median | 83.9 Mbit/s (69 pushes) | 83.8 Mbit/s (11) |
| batteries | Ethernet 14/2, Bluetooth 22/0, GPIO 21/0 | the same, before and after |
| main pool | flat, about 9.4 MB | falling (-0.55 MB/h), about 13.4 MB |

The pool level differs because the runner loads more: TLS, draw, the VM loads and Bluetooth scans. Where both harnesses measure the same thing, they agree.

The Pi 4 has had one run (2.6 h, no alarm), before the TLS fixes. The Pi 5 has had none yet. The stress loops in VM 1 have not yet run on a board.

The runner's first runs found the inbound TCP resets that #1110 fixes.

## Open questions

- ~~What should the TLS server be: OpenSSL `s_server` on the Jetson, or the tree's own TLS server in emu, which would test both ends?~~ The tree's own, since 2026-12-30: OpenSSL 3.0.2 cannot speak the CNSA core.
- Which of today's ad-hoc probes become loads: `bootloop.py` (boot counts per run), `flood.py` (console flood as a load, `--flood`)?
