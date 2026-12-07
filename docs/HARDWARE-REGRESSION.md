# Hardware regressions: what CI holds, and the bench checklist

A board finds bugs no emulator can: QEMU has no caches, no DMA to go
stale, no bus that NAKs, no watchdog that counts, no radio and no
Raspberry Pi 5 (`.github/workflows/baremetal.yml`, its header). This page
says what CI checks for each board, what only the bench can, and the
checks to run on each board before a release. Its purpose is that a fix
found on the bench stays fixed.

## The rule: a bench fix leaves something in CI

A fix that only a board shows is held in CI in one of three ways, in
order of preference:

1. **Run the function on the host.** Extract it from the kernel source
   and drive it with inputs the board gave, under ASan and UBSan. The
   `*_bounds_test.sh`, `*_guard_test.sh` and `*_rxlen_test.sh` tests do
   this (for example `genet_rxlen_test.sh`, `ether4330_bounds_test.sh`
   and `devhci_frame_test.sh`).
2. **Boot it under QEMU.** If the machine model can show it, add a
   check to `tests/host/baremetal_test.sh` (or the RISC-V harness).
3. **Read the source.** `tests/host/kernelpins_test.sh` holds the
   things only a loaded board shows (a lock window, a run queue's bit,
   an interrupt that must be acknowledged) by requiring the line that
   fixed them.

Whichever you use, **check that the pin fails against the code before
the fix**. Then add the bench check that found the bug to the
board's list below. `tests/host/ci_coverage_test.sh` makes sure every
host test runs in a CI job or is listed in `tests/host/not-in-ci.txt`
with the reason.

## What CI checks

| Machine | Where | What runs | Gate |
|---|---|---|---|
| QEMU virt (`os/virt`) | `baremetal.yml`, on `os/**` and the kernel libraries | `baremetal_test.sh`: about 100 checks (GICv2 and v3, virtio, xHCI devices, hot-plug, rngassess, VMs and vmstress, the desktop from a card) | at least 100 passed, none skipped, `PASS: virt: Lucifer draws the desktop on the ramfb screen` |
| Pi 3B+ (`os/bcm2837`) | `baremetal.yml`, QEMU `raspi3b` | about 260 checks: SMP, JIT against the interpreter, USB hot-plug, both SD controllers, FAT16 and FAT32, DHCP and TCP over USB Ethernet, the framebuffer, tryboot, the kernel installing itself, fault handling | at least 240 passed, `PASS: eight refused verbs left the interface exactly as they found it`; then the release card is built, passed through `piromcheck.py` and booted (`piimage_boot_test.sh`) |
| Pi 4 (`os/bcm2711`) | `baremetal.yml`, QEMU 9.2.4 `raspi4b` | 38 or more: SMP, EMMC2, USB through the Pi 3's controller, the desktop on the firmware framebuffer. Not GENET, PCIe and the VL805, or the RNG200 (QEMU lacks them) | `PASS: bcm2711: Lucifer draws the desktop on the firmware framebuffer`; the card built, checked and booted |
| Pi Zero 2 W | `release.yml` only | the `rpizero2w` card checked by `piromcheck.py` and booted on QEMU `raspi3ap` | the release job |
| **Pi 5 (`os/bcm2712`)** | `baremetal.yml`, `release.yml` | **build only** (no emulator models a Pi 5); `piromcheck.py rpi5` on the release card | `PASS: bcm2712: kernel cross-builds for aarch64-elf` |
| RISC-V virt and PolarFire (`os/riscvvirt`, `os/mpfs`) | `baremetal.yml`, distribution QEMU and patched 9.2.4 | `baremetal_riscv64_test.sh`: harts, virtio, the JIT's tests, the graphical logon, U-Boot `booti`; mpfs's SD card, GEM and PHY, TRNG refusal, MMUART1 console, eMMC (patched QEMU) | the `last:` lines in `baremetal.yml` |
| Every board, by source | `ci.yml` (shard 2) | `kernelpins_test.sh`, and the host-extracted driver tests (USB dwc and xHCI, GENET, ether4330, devether RNDIS, netif, devsd partitions, devhci framing, os/ip) | each must pass; a skip fails |
| Phones | `android-apk.yml`, `ci.yml` (`ios`) | the Android emulator launch smoke; the iOS simulator build | no real device |

Nothing in CI runs `hcistress`, the soak, `nativefuzz`, the acceptance
batteries, the entropy assessment or the benchmarks. Those need a person
and a board.

## Before a release: the bench pass

One step of [RELEASING.md](RELEASING.md).

Run this on every board the release supports, using the release's own
card image (from `tools/mkpiimage.sh`, which is what users flash), with
a serial capture running. A panic or fault on serial fails the board,
whatever else passed.

### Every Raspberry Pi

1. **The card.** Run `python3 tools/piromcheck.py <board> card.img`
   (and `--firmware` for a release). Write the card, boot it and check
   it file by file:
   `tests/acceptance/card.py --board IP --root <tree>`.
2. **First boot.** Watch the board's boot lines on serial. The Pi 4's
   expected lines, in order, are in docs/BAREMETAL.md (the first-boot
   table). Look for:
   - a capital `NO` anywhere: that is a bug;
   - `boot OK`;
   - the logon screen, which makes the secstore account on a first
     boot.
3. **Acceptance batteries**, from the tester (`tests/acceptance/README.md`;
   the Jetson has the tools):
   - `tests/acceptance/ethernet.py --board IP --serial-log <capture>`
   - `tests/acceptance/bluetooth.py --board IP --bdaddr <board's>`
   - `tests/acceptance/wifi.py`, with `sudo tests/acceptance/wifi-ap.sh <iface>` on the tester
   - `tests/acceptance/gpio.py --board IP`, on the loopback jig

   Compare each `Passed:/Failed:` line with the board's last recorded
   run. A new failure is a regression.
4. **Soak**: `tests/soak/soak.py --board <name> --hours 2 --batteries --card --elf $BUILD/<soc>-kernel.elf`
   (`docs/SOAK.md`).
   - The run must end with no stop or alarm. Stops are a panic or
     fault, a reboot, an outage, heat or under-voltage, or a core load
     failing twice in a row.
   - Every load's pass rule must hold (the table in SOAK.md).
   - A board profile's loads that were SKIP or LOST are named in
     `summary.txt`.
5. **Clock and heat**: `cat '#P/cputemp' '#P/maxtemp' '#P/throttled'`
   should report `ok` after the soak. The boot line should show the
   board's full clock (3B+ 1400 MHz, Pi 4 1800 MHz).
6. **Tryboot** (an A/B install), as docs/BAREMETAL.md gives it:
   - copy the candidate to `/n/dos/tryboot.img`, then
     `echo tryboot > /dev/sysctl`;
   - expect `boot: command line: tryboot`, `wdog: armed, 90 s boot budget`,
     `CANDIDATE kernel`, then `wdog: released after N ms`.

### Raspberry Pi 5

The Pi 5's kernel is only ever built in CI. Everything below is checked
on the bench and nowhere else.

| Check | How | Pass |
|---|---|---|
| Bluetooth controller through `#H` | `bind -a '#H' /dev; bt9p -t /dev/hci0/data; echo firmware /n/dos/firmware/BCM4345C0.hcd > /net/bt/ctl; echo up > /net/bt/ctl` (hci(3)) | `/net/bt/status` up; an inquiry finds devices; LE scan finds neighbours |
| `#H` under churn (#1368) | on a card with no `/n/dos/bt` (the radio free): `hcistress churn 400`, `hcistress churnopen 400`, `hcistress killonly 400`, `hcistress loss`, `hcistress fuzz 60` (`tests/hcistress.b`) | every round completes; the board answers after; no core stuck in interrupts. Before #1368 churn hung the board within 0 to 210 rounds |
| Radio power cycle | `#H`'s ctl reset, several times, then HCI_Reset and Read Local Version | the controller answers every time (it used to come up autobauding and answer nothing after HCI_Reset) |
| RFCOMM bulk | `hcistress bulk ADDR!CH MB`, against a peer running an echo | data checked; record the MB/s |
| HDMI sound, both ports | `tone -d '#A/audio' left`, `right`, `both`, `sweep`, then `#A1`; `echo 'rate 32000' > '#A/audioctl'`, `rate 48000` | heard clean on both ports at 32, 44.1 and 48 kHz; `audiostat` says `mode hdmi`; no underruns over 10 minutes |
| Ethernet throughput | plain 9P bulk from another machine | about 37 MB/s or better (31 with EEE on). Record it; a fall is a regression |
| Wi-Fi | 5 GHz WPA2 join, as on every board | DHCP address, then traffic |
| GPIO, I2C, camera, fan from another machine | export the pin's directory and write `level` from the far side (docs/PHONE-PEER-DEMOS.md, demo 5) | the write takes (#1344: it read and did not write) |
| NVMe | `mount -c {disk/kfs -n nv '#S/nvme0p3'} /n/nvme`, then the soak's `nvme`, `kfs` and `gefs` loads | the loads pass |
| Soak | the Pi 5 profile in SOAK.md (`--scratch fs=nvme0p3`) | no stop. This profile **has not yet had a run** with the new runner |
| Entropy, once per kernel change to `random.c` | docs/ENTROPY-ASSESSMENT.md | `VERDICT: PASS`. The Pi 5 passed on 2026-12-01, crediting 6.480 bits per byte |

### Raspberry Pi 4

| Check | How | Pass |
|---|---|---|
| GENET, PCIe, VL805, RNG200 (not in QEMU) | the first-boot lines in docs/BAREMETAL.md: `genet: … link up, 1000Mbit/s`, `pci: bcmstb bridge`, `usbxhci: … 1106:3483`, no `NO RNG200 AT ITS ADDRESS` | all present. Ethernet battery 17/0; netbench about 930 Mbit/s in and 890 out |
| The jack and HDMI0 by ear | `tone -d '#A/audio' left`, `right`; `tone -d '#A1/audio' -s 20 both`, `left 440`, `right 660`; `echo 'rate 48000' > '#A1/audioctl'` | each ear correct; the right pitch; 10 minutes over the network with no underruns (`audioring_test.sh`'s bugs were found this way) |
| HDMI1 (`#A2`) | as HDMI0, with the 7" panel unplugged | **open**: nothing has been heard on HDMI1 yet |
| Bluetooth, Wi-Fi | the batteries | Bluetooth 20/0; WPA2 about 47 Mbit/s |
| Entropy | as above | passed on 2026-11-23, crediting 6.638 |

### Raspberry Pi 3B+

| Check | How | Pass |
|---|---|---|
| Batteries | as above | Ethernet 16/0, Bluetooth 18/2 or better (two RFCOMM reconnect-storm cases are known), GPIO 45/45 |
| Wi-Fi with WPA2 | `echo 'key proto=wpapsk role=client essid=<name> !password=<secret>' >/mnt/factotum/ctl; ip/wpa -s '<name>' /net/ether1 &` (docs/WIFI-WPA2.md) | five `wpa:` lines in order, DHCP, ping; with the AP down for 10 s, `wpa: link lost; re-associating`, then it rejoins (#1342) |
| Bluetooth from the boot card | `/n/dos/bt` names the firmware | `up 1`, `firmware … (uploaded 323 records)` |
| HDMI sound | `tone -d '#A1/audio' both` | **open**: never run on a 3B+ |
| Watchdog | `bootwatchdog wdogtest` on `cmdline.txt` (os/bcm2837/README.md) | the board resets at 90 s and `pm: rsts` shows bit 0x20 |
| Entropy | as above | **not yet run** |

### Raspberry Pi Zero 2 W

| Check | How | Pass |
|---|---|---|
| Boot | serial | `mbox: board rev … 902120 (Raspberry Pi Zero 2 W)`, `now 1000 MHz` |
| Wi-Fi at boot | a card with `/n/dos/wifi` | `init: radio: firmware brcmfmac43436-sdio loaded`, `init: wifi: authenticated to …`, a DHCP address. `cat '#l1/ether1/ifstats'` shows the radio's variant (`rev 2` for the 43436, `rev 1` for the 43436s) |
| Bluetooth | `/n/dos/bt` naming `SYN43430B0.hcd` | `init: bt: …`; an inquiry finds devices; an LE mouse stays connected past 30 s (`bt_le_peer_test.sh` is the mock of it) |
| Camera Module 2 | boot | `init: camera: /mnt/video 410 308 i420 30`, camsrv `sensor=imx219` |
| HDMI sound | `tone -d '#A/audio' left`, `right`, `both`, `sweep` | heard; `audiostat` says `mode hdmi` |
| Soak, entropy | | **neither has a profile or a run yet** |

### RISC-V (BeagleV-Fire, Icicle Kit)

**Never booted on a real board.** All of it is proved only under QEMU
(os/riscv64/README.md). The first-boot capture to make, with the
U-Boot commands and the kernel lines to look for, is in that README.

### The Jetson (hosted emulator) and phones

- **Jetson.** CI's `linux-arm64` job runs on GitHub's arm64 runners,
  not on a Jetson.
  - `trtsrv_test.sh` (GPU and DLAs) runs only on the Jetson.
  - `vision_test.sh` and `visnet_test.sh` need a model's weights.

  Run all three there before a release that touches vision, trtsrv or
  the arm64 JIT.
- **Phones.** CI builds and launches the apps on emulators only.
  - On a real iPhone and a real Android phone, check:
    - the login screen;
    - unlock with the face or fingerprint;
    - sensors (`#Θ`), the camera (`#Λ`) and location (`#o`);
    - serving while locked (#1381).
  - iOS's SMS, dial and CallKit checks are in docs/HELLAPHONE.md.
  - The phone-peer demos (docs/PHONE-PEER-DEMOS.md) are the end-to-end
    check.
  - Since #1380 a phone is in CNSA mode with no exception. It reaches no
    TLS server that does not speak CNSA's TLS, so a phone's agent needs
    another machine for its model.

## Changes since 0.12.0 to recheck on the bench

Each of these was found or proved on a board, and the CI pin listed
holds only the code shape. The bench check is the one above.

| Change | Board | CI pin | Bench check |
|---|---|---|---|
| Run-queue bit cleared by its queue (#1368) | Pi 5 (every native board) | `kernelpins_test.sh` | `hcistress churn 400`; the soak |
| Bluetooth UART: empty receive timeout, LCR busy detect (#1368, #1369) | Pi 5 | `kernelpins_test.sh` | `hcistress` all modes |
| BT_ON switched with CTS held off (#1386) | Pi 5 | `kernelpins_test.sh` | radio power cycle |
| `#H`, devhci (#1330, #1367, #1371) | Pi 5 | `devhci_frame_test.sh`, `bt_hcidev_test.sh` | `#H` bring-up, `hcistress` |
| RP1 PHY EEE off (#1326) | Pi 5 | `kernelpins_test.sh` | 9P bulk throughput |
| HDMI sound (#1269, #1365) and 32000 (#1366) | Zero 2 W, 3B+, Pi 4, Pi 5 | `kernelpins_test.sh` (rate table), `audiolevel_test.sh`, `audioring_test.sh` | tones on each port at 32, 44.1 and 48 kHz |
| Board device files 0666 (#1344) | every Pi | `kernelpins_test.sh` | GPIO written from another machine |
| Wi-Fi rejoin on link down (#1342) | every Pi with a radio | `ether4330_bounds_test.sh` | AP down for 10 s, then rejoin |
| LE peers that ask first or wake late (#1336) | Zero 2 W | `bt_le_peer_test.sh` | an LE mouse stays connected |
| `progdebug`, `svc/debug` (#1327) | every native board | `progdebug_test.sh`, `debug_remote_auth_test.sh` | `svc/debug -k` on a board, a breakpoint hit from another machine |
| A network console session has `/net/cs` (#1381) | Pi 4 | `kernelpins_test.sh` | `getauthinfo` from the board's network console |

## Open on hardware

These items are known and not yet settled. Each needs a board.

- **Pi 4 HDMI1** has not been heard. The next test is with the 7"
  panel unplugged.
- **HDMI sound on a 3B+** has never been run.
- The **Pi 5's HDMI D0 MAI_THR** layout is written but has not run on a
  D0 chip.
- The **Zero 2 W, 3B+ and Pi 4** still reach their radios through `#t`'s
  `eia0`, not `#H` (hci(3), BUGS).
- A rare pause of about **480 ms on the Pi 5's LAN** happens on both
  kernels.
- There is no **soak run for the Pi 5** with the new runner, and no
  profile at all for the Zero 2 W.
- **Entropy** has not been assessed on the 3B+, the Zero 2 W, the
  BeagleV-Fire or the Icicle Kit.
- The **RISC-V boards** have never been booted.
