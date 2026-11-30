# The phone as a peer: bench plan

Working notes for [#1337](https://github.com/infernode-os/infernode/issues/1337), the proposal of the phone apps as
a peer in the grid. The design, the name-space sketch and the three
phases are in the issue; this file is what the bench needs: the
hardware, the setup, each composition to try in order, and a place to
record what happened. Nothing here is run yet.

## Hardware

| Role | Device | Notes |
|-|-|-|
| Phone | iPhone 17 Pro | InferNode iOS app |
| Phone | Samsung Galaxy A55 | InferNode Android app |
| Node | Raspberry Pi Zero 2 W | Wi-Fi only (USB is OTG); joins the phone's hotspot |
| Node | Raspberry Pi 4 | on the bench LAN; GPIO, USB host, CSI camera |
| Viewer for comparison | a Mac or Linux emulator | the desktop path that already works |

Record the build of each: app version, the node's card image, the branch
and commit.

## Before the phones: the desktop path

Run docs/REMOTE-DESKTOP.md 3a and 3b from a desktop emulator to each
node first. If this does not work, nothing below will.

## Phase 1, in order

Each step names what to type, what should happen, and what to time.
The sketch lines are the issue's.

### 1. Network

- Pi Zero 2 W joins the iPhone's Personal Hotspot, then the A55's
  hotspot. Note the address the phone gives it and whether the phone
  can reach it (`nc -vz` equivalent from the app's shell: `dial`).
- Pi 4 on the LAN, phone on the same Wi-Fi.

### 2. Enrolment

Today: certificates made on a computer (REMOTE-DESKTOP section 1).
Record how long that took and what was confusing; that is the case
for the `logind` one-time-password path.

### 3. Terminal

- From the phone's shell, 3a's shape if the app can give a bare
  window, else 3b's in Lucifer:
  `cpu -e /tmp/peer tcp!node wmimport -w /n/client/wmx wm/wm &`
- Time: connect to first frame; dragging a window; opening `wm/sh`.
- Touch only; then a Bluetooth keyboard and mouse paired **to the phone**.
- Lock the phone. Record what the node does (the session should end
  within seconds, and what it started with it).

### 4. 9front

- `rcpu` from each phone to a 9front cpu server; a graphical program.

### 5. Uplink

- In the session: `bind /net /n/localnet; bind /n/client/net /net`;
  fetch something only reachable from the phone's cellular side (turn
  the phone's Wi-Fi off). Confirm the node's own services still use
  `/n/localnet`.

### 6. Sensors and clock

- The phone's `#o` in the tree; on the node,
  `gpsfs source /n/client/loc/nmea` and `cat /mnt/gps/time`.
- Record `sync=` and `offset=`. Then `timesync` on a node whose clock
  is wrong (a Pi just booted with no network time).

### 7. Node devices to the phone

- By hand from the node's console (no boot switch yet): an export of a
  tree holding only `gpio`, then from the phone mount it and toggle an
  LED. Note the round trip.

## Results

| Step | iPhone 17 Pro | Galaxy A55 | Notes |
|-|-|-|-|
| 1 hotspot, Zero 2 W | | | |
| 3 connect to first frame | | | |
| 3 window drag | | | |
| 3 lock: session ended in | | | |
| 4 rcpu to 9front | | | |
| 5 uplink through cellular | | | |
| 6 gpsfs sync / offset | | | |
| 7 GPIO round trip | | | |

## Sensors to confirm on each phone

| | iPhone 17 Pro | Galaxy A55 |
|-|-|-|
| Barometer present | | |
| Heading available, true and magnetic | | |
| GNSS dual-frequency | | |
| Raw GNSS measurements (Android) | n/a | |
| Hardware key store (Secure Enclave / Knox Vault, StrongBox) | | |
| Location in background with the app as shipped | | |
