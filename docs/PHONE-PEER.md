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

### 2. Enrolment, post-quantum

Inferno's own pieces only: nothing on the 9front compatibility layer
(`rcpu`, `rimport`, dp9ik), here or anywhere in this work.

- Today's path: certificates made on a computer (REMOTE-DESKTOP
  section 1), but with an ML-DSA-87 signer in CNSA mode:
  `CNSAMODE=1` on every machine, `auth/createsignerkey -a mldsa87`.
  REMOTE-DESKTOP says this is not yet verified on a bare-metal node:
  verify it first, on both Pis.
- The apps in CNSA mode: they do not set `CNSAMODE` today (`emu/port/main.c`
  reads it from the host). Record how it was set for the bench.
- Time the handshake on the Pi Zero 2 W (no ARMv8 crypto
  instructions) and the Pi 4, CNSA mode against the default.
- Enrolment: `getauthinfo` against the machine running `svc/auth`, from
  the phone's shell and a board's serial console. Record how long it took
  and what was confusing.

### 3. Terminal

- From the phone's shell, 3a's shape if the app can give a bare
  window, else 3b's in Lucifer:
  `cpu -e /tmp/peer tcp!node wmimport -w /n/client/wmx wm/wm &`
- Time: connect to first frame; dragging a window; opening `wm/sh`.
- Touch only; then a Bluetooth keyboard and mouse paired **to the phone**.
- Lock the phone. Record what the node does (the session should end
  within seconds, and what it started with it).

### 4. Uplink

- In the session: `bind /net /n/localnet; bind /n/client/net /net`;
  fetch something only reachable from the phone's cellular side (turn
  the phone's Wi-Fi off). Confirm the node's own services still use
  `/n/localnet`.

### 5. Sensors and clock

- The phone's `#o` in the tree; on the node,
  `gpsfs source /n/client/loc/nmea` and `cat /mnt/gps/time`.
- Record `sync=` and `offset=`. Then `timesync` on a node whose clock
  is wrong (a Pi just booted with no network time).

### 6. Node devices to the phone

- From the node's console, as its owner composes any export: an export of a
  tree holding only `gpio`, then from the phone mount it and toggle an
  LED. Note the round trip.

## Results

### 2026-12-01, phones and a board (phase 3)

A Pi 4 (native kernel, CNSA mode, wired), the two phones on the same LAN,
all three holding certificates from one signer (the bench's ML-DSA-87
signer; the Pi's key in its memory file system, not its card). Every mount
below is `mount -k` against `listen -k`: CNSA, each end authenticated.

The board's camera on a phone:

	# Pi
	mount -A {camsrv -r 90} /mnt/video
	listen -k key 'tcp!*!17070' {export /mnt/video &}
	# phone
	mount -k /lib/keyring/serve-llm 'tcp!pi!17070' /mnt/video
	wm/camera &

Live in Lucifer's workspace on the Galaxy and the iPhone (needed two
fixes: `$I420` in the phones' builds, `/mnt/video` in the tree).

A phone's camera and sensors on the board:

	# phone
	mount {vid9p -w 30 -f '#Λ/y4m'} /tmp/feed
	listen -k /lib/keyring/serve-llm 'tcp!*!17071' {export /tmp/feed} &
	listen -k /lib/keyring/serve-llm 'tcp!*!17072' {export '#Θ'} &
	# Pi
	mount -k key 'tcp!phone!17071' /tmp/pf

The Pi read the Galaxy's feed's status (640x480, 30 a second), a whole
frame at its offset (460800 bytes), its power and heading (needed one fix:
the Android runtime was 0600, so a peer authenticated as itself could load
no module).

One of the board's pins on a phone (the Pi 4's activity LED, BCM 42):

	# Pi
	bind /dev/gpio/42 /tmp/pin/42
	listen -k key 'tcp!*!17076' {export /tmp/pin} &

The iPhone sees `42` alone and reads its level. A write was refused
(`permission denied`): the export serves the phone as its own user, and the
pin's files were mode 0664, the board owner's. That was a permission bit
doing the name space's job: what the phone may drive is what the board
exports to it. #1344 makes the board's device files 0666, so the export
alone decides.

The phone as the board's uplink:

	# phone
	listen -k /lib/keyring/serve-llm 'tcp!*!17075' {export /net} &
	# Pi
	mount -k key 'tcp!phone!17075' /tmp/phonenet
	bind /tmp/phonenet /net
	dial -A 'tcp!host!port' {...}

A listener on the Mac saw the board's connection arrive from the iPhone's
address; dialled before the bind, from the board's own.

A board's program in a window of the phone's Lucifer (REMOTE-DESKTOP 3b,
untested in Lucifer until now):

	# Pi
	listen -k key 'tcp!*!17077' auxi/rstyxd &
	# phone, in a shell in Lucifer's workspace; cpu(1) takes
	# /usr/$user/keyring/<address> before default
	cp /lib/keyring/serve-llm /usr/$user/keyring/'tcp!pi!17077'
	mkdir -p /tmp/cpuexport/dev /tmp/cpuexport/wmx
	bind /dev /tmp/cpuexport/dev
	mount {wmexport} /tmp/cpuexport/wmx
	cpu -e /tmp/cpuexport 'tcp!pi!17077' wmimport -w /n/client/wmx wm/clock &

`wm/clock` ran on the Pi as `mobile` (the iPhone's user) and drew in a
window among the iPhone's workspace's, a strip of it beside the shell and
the camera.

### 2026-12-01, three cameras on a desktop

A hosted emulator on the Mac (`wm/wm`, CNSA mode, a certificate from the
same signer) showing the Pi 4's camera, the iPhone's and the Galaxy's at
once, each `wm/camera` in a name space of its own with its feed at
`/mnt/video`:

	@{ mount -k $k 'tcp!pi!17070' /mnt/video; wm/camera } &
	@{ mount -k $k 'tcp!iphone!17071' /mnt/video; wm/camera } &
	@{ mount -k $k 'tcp!galaxy!17071' /mnt/video; wm/camera } &

started as `wm/wm sh desk.sh`. All three live, the phones at 30 frames a
second each. On the first launch the iPhone's window stayed black, with no
error, though its feed was streaming and a frame read from it whole was the
camera's picture; launched again, it drew. Not yet explained.

The Mac's own routes sent the LAN to a VPN that claims 192.168.1/24, so its
dials went through ssh forwards to a host on the LAN; the 9P connections
were still authenticated and encrypted end to end inside them.

### 2026-12-02, the video paths measured

Every machine but the Pis on one ZeroTier network as well as the LAN; the
Pis have no ZeroTier client. Feeds are read from the Mac by
`tests/ninep_bench.b` in feed mode, which reads a feed as wm/camera does
(newest frame first, each frame whole at its offset, `-p` reads in
flight):

	# Mac, a hosted emulator of its own, a key from the bench's signer
	o.emu -c1 -r. /dis/sh.dis -c "bind '#U*' /n;
		/dis/tests/ninep_bench.dis -D /tmp -k $key -m 65536 -c 1 -f 15 -p 8 -n 1 'tcp!host!port' /0"

`/0` because vid9p and camsrv serve the feed one directory down
(`0/fmt`, `0/frame`, `0/status`). `-A` in place of `-k` for an
unauthenticated listener.

Starting a phone's feed (the Galaxy: a script pushed into the app's home,
then run in a shell in Lucifer's workspace, typed by `adb shell input`):

	# files/home/g.sh
	load std
	mkdir -p /tmp/feed
	mount {vid9p -w 30 -f '#Λ/y4m'} /tmp/feed
	listen -v -k /lib/keyring/serve-llm 'tcp!*!17071' {export /tmp/feed} > g.out >[2=1] &

	adb push g.sh /data/local/tmp/g.sh
	adb shell run-as io.infernode.dev cp /data/local/tmp/g.sh files/home/g.sh
	adb shell input text 'run%sg.sh'; adb shell input keyevent 66

Starting a board's (the Pi 4, through its network console from hephaestus,
`netcons.py` in `~/pitools`; each console session has a name space of its
own, so the mount and the listener go in one command, and the listener is
put in the background inside it so the session's end does not kill it;
output after a pause is not read, so it goes to a file read by a second
command):

	PIHOST=$(PIBOARD=pi4 ./boardip.py) ./netcons.py \
		"mkdir -p /tmp/cam; {mount -A {camsrv} /tmp/cam;
		listen -A 'tcp!*!17079' {export /tmp/cam} & ; echo started} > /tmp/c.out >[2=1] &"

`netcons.py` talks to 192.168.1.104 (the Pi 3B+) unless `PIHOST` says
otherwise; `PIBOARD` alone does not change it. Check which board answered
(`cat /net/ipifc/*/status` gives its address).

JPEG on the hop (videnc(1) beside the feed on the phone, vidjpeg on the
Mac). The phone's listener serves the name space it had when it started,
so videnc is mounted first and the listener started (or restarted) after:

	# phone
	mount -a {videnc /tmp/feed/0} /tmp/feed/0
	kill Listen
	listen -v -k /lib/keyring/serve-llm 'tcp!*!17071' {export /tmp/feed} &
	# Mac: vidjpeg's frames served on the loopback for the bench
	mount -k $key 'tcp!galaxy!17071' /tmp/x
	mount {vidjpeg /tmp/x/0} /tmp/j
	listen -A 'tcp!127.0.0.1!17090' {export /tmp/j} &
	/dis/tests/ninep_bench.dis -D /tmp -A -m 65536 -c 1 -f 15 -p 8 -n 1 'tcp!127.0.0.1!17090' /0

One frame's encode on the phone, timed from the Mac: the record of a frame
two ahead of the newest read from `jpeg/index` (it waits for the frame,
then encodes it), beside a read of `fmt` for the round trip.

Results, 640x480 I420 (460800 bytes a frame), the phone camera at 30 a
second, msize 32512 (the most an encrypted mount takes), 15 s each:

| Path | RTT (ping) | Reads in flight | Frames/s | Frame read p50 / p95 |
|---|---|---|---|---|
| Galaxy, ZeroTier | 75-98 ms | 1 | 2.1 | 452 / 673 ms |
| Galaxy, ZeroTier | | 4 | 2.8 | 351 / 471 ms |
| Galaxy, ZeroTier | | 8 | 3.2 | 320 / 450 ms |
| Galaxy, ssh forward through a LAN host | | 8 | 3.0 | 316 / 441 ms |
| Galaxy, LAN | 5-112 ms | 8 | 3.5 | 280 / 487 ms |
| Galaxy, LAN, JPEG (videnc/vidjpeg) | | 1 | 5.5 | 177 / 224 ms |
| Galaxy, LAN, JPEG | | 8 | 5.8 | 167 / 224 ms |
| Pi 4, wired, 576x324 (279936 bytes), not encrypted | 3-123 ms | 1 | 29.6 | 33 / 37 ms |
| Pi 4, same | | 8 | 29.3 | 33 / 36 ms |

Raw, the phone's camera makes 30 a second and the reader gets 3: about
1.5 MB/s of the 13.8 a raw feed needs, through the phone's Wi-Fi, whose
round trip swings from 5 to 112 ms (its power saving). ZeroTier between two
machines on one LAN went through a relay (75-98 ms) rather than directly.
The Pi 4, wired, gives every frame: the reader and the Mac are not the
limit.

As JPEG a frame is 6 KB, and the link no longer matters: each frame is one
after another, index record, encode on the phone, data, decode, nothing
overlapping. A round trip (a read of `fmt`) took 53-104 ms; a record two
frames ahead 187-294 ms, so an encode on the phone is about 100-200 ms at
640x480 (`jpegenc` under the JIT, the app's Lucifer running beside it).
videnc has four encoders (`NWORK`), but vidjpeg asks for a frame only when
its reader does, so one works at a time. Reading ahead in vidjpeg (the
next frames' records asked for while one is fetched) would keep the four
busy.

Found on the way:

- A phone app put in the background stops serving: the Galaxy's listener
  refused connections until the app was brought to the front.
- After that, the Galaxy's feed never moved again: Android took the camera
  away while the app was in the background (`InfernodeVideoBridge`'s
  `onDisconnected` closes the device and nothing opens it again), and the
  readers still open on `#Λ/y4m` kept the device from starting it afresh.
  A reader waited for ever on a frame that never came. Starting the feed
  again needed every old reader killed first (`kill -g` on the old vid9p's
  group).
- The Pi 4's CNSA key had been put in its memory file system, so a power
  cycle lost it; its card's key is the old kind (a 2048-bit group), which
  CNSA mode refuses, so its feed was measured unauthenticated. There is no
  authenticated way to put a CNSA key on a board that has only the old one.
- On the Pi 3B+, a listener killed left its port announced (`::!17070` in
  `/net/tcp/*/local`) and refusing connections; another listener on it was
  "address in use".
- The Pi 3B+'s camera: `camsrv: nothing answers at the sensor's address`.
- A phone's listener serves the name space it had when it started: a mount
  made after (videnc's `jpeg/`) is not seen by its clients until it is
  restarted.


### 2026-12-02, the Galaxy's camera as H.264 (vidcodec, #1346)

A test build with #1346 (codec(3) over Android's MediaCodec, vidcodec)
merged in, as `io.infernode.dev`. On the phone, in the app's shell (a
script pushed as before, `run h.sh`):

```
load std
bind -a '#Ψ' /dev
cat /dev/codec/offers                  # h264 encode hardware, h264 decode hardware
mkdir -p /tmp/hfeed
mount {vid9p -w 30 -f '#Λ/y4m'} /tmp/hfeed
mount -a {vidcodec -e /tmp/hfeed/0} /tmp/hfeed/0
listen -v -k /lib/keyring/serve-llm 'tcp!*!17071' {export /tmp/hfeed/0} &
```

On the Mac (`CNSAMODE=1`, the bench key as before), decoded with
VideoToolbox and measured as a feed:

```
bind -a '#Ψ' /dev
mount -k $key 'tcp!192.168.1.175!17071' /tmp/x
mount {vidcodec /tmp/x} /tmp/v
listen -A 'tcp!127.0.0.1!17090' {export /tmp/v} &
/dis/tests/ninep_bench.dis -D /tmp -A -m 65536 -c 1 -f 15 -p 8 -n 1 'tcp!127.0.0.1!17090' /0
```

| Path, Galaxy to Mac over Wi-Fi | frames a second |
|-|-|
| raw | 3.1-3.5 |
| JPEG (videnc, Limbo) | 5.8 |
| H.264, MediaCodec | 15.7 |
| H.264, MediaCodec, with the emulator's threads spinning before they sleep (experiment) | 29.8 |

The camera makes 30. At 15.7 the phone's encoder was the limit: index
records appeared 15 a second while the camera's frame count rose by 30.
The hardware encoder takes 3 ms a frame (60 frames written and out in
200 ms); the time went in reading each frame from the local vid9p mount,
54-64 ms for 460 KB with nothing to wait for (frames already held), 1.4 ms
on the Mac. Everything that hands the Dis VM from one thread to another
is that much slower on the phone, small or large:

| | Galaxy | Galaxy, spinning 100 µs | Mac |
|-|-|-|-|
| 1-byte pipe write, a reader waiting | 227 µs | 8 µs | 5.6 µs |
| 1-byte 9P read through a mount | 1.0 ms | 0.05-0.3 ms | 0.03 ms |
| 64 KB 9P read | 8 ms | 0.4 ms | 0.17 ms |
| a held 460 KB frame | 54-64 ms | 13 ms (1.1 with 2 reads in flight) | 1.4 ms |

Not the JIT (a compute loop is 2.5 times the Mac's, a 460 KB copy 0.03
ms on both) and not the copying: each system call gives up the VM and
another OS thread is woken (`sem_post`) for it, and a thread waiting for
the VM sleeps in `sem_wait`. On the phone each sleep and wake costs about
200 µs: its cores idle deep and the governor keeps short, bursty threads
slow (eight shell loops keeping every core busy made it 35% faster, no
more). A waiter that tries the semaphore for 100 µs before it sleeps
(`osblock`, `emu/port/kproc-pthreads.c`, the experiment) does not reach
the kernel's wake path for short waits. Its cost is CPU: the app at rest,
the camera running, used 70% of a core against 15% without it; the CPU
streaming H.264 without it is still to be measured.

### 2026-12-01, the sensors (phase 2)

Galaxy A55, read in a shell on the phone:
- `#o/nmea` through gpsfs: `heading=347.1 mheading=348.4 magvar=-1.3`, from
  the rotation vector and GeomagneticField; no `baroalt` (no barometer).
- `#Θ` (sensor(3)): `heading present`, `pressure absent` (an open says "no
  pressure sensor on this host"), `motion present`, `power present`; power
  `battery=1.00 charging=yes thermal=nominal lowpower=yes`; heading lines on
  each change; motion about 41 a second (the accelerometer's events come 8 ms
  apart; thinned to 20 ms).
- `#Λ` (video(3)): the back camera streaming 640x480; `vid9p -f '#Λ/y4m'`
  served it at 30 frames a second; a recorded frame is the camera's picture.

iPhone 17 Pro Max, the same way (its agent through the Mac's Claude CLI over
CNSA 9P on the LAN, as the Galaxy's):
- `#Θ`: heading, pressure, motion and power all present; heading `268.2 269.2`
  (true, magnetic) with an accuracy of 89; pressure `970.23` hPa with the
  altimeter's relative height; motion in m/s² and rad/s; power
  `battery=0.80 charging=yes thermal=nominal lowpower=no`. The first read of
  pressure asks for Motion & Fitness, as the usage string says.
- `#o/nmea`: HDT and PGRMZ beside RMC, whose variation is filled in (1.0 W).
- `#Λ`: the back camera, 640x480; `vid9p -f '#Λ/y4m'` served 54 frames in
  1.8 s (30 a second). A reader that opens the stream while the capture
  session is first being made waits for its first frame (here more than 3 s).

### 2026-12-01, unlock with the face or fingerprint (1.4, 1.5)

- Galaxy A55 (258fa87be): after a password unlock, "Unlock with face or
  fingerprint?"; Yes, the fingerprint touched at the system's prompt, the
  password sealed (Keystore AES-256-GCM, strong biometric per use,
  invalidated on re-enrolment, `no_backup/bio/secstore`, 37 bytes); the next
  start unlocked by the fingerprint with nothing typed.
- iPhone 17 Pro Max: the same offer; Yes stored the password in the Keychain
  (biometryCurrentSet, this device only, no prompt to store); the next start
  unlocked by Face ID with nothing typed.
- The flag `/usr/<user>/lib/biounlock` holds `slot secstore` and nothing else.

### 2026-12-01, the Galaxy's LLM from the Mac, over CNSA 9P

- The Mac: `tools/claude-gate` (the Claude CLI's login) on 127.0.0.1:11435; an
  emulator with `CNSAMODE=1` and a home of its own: `auth/createsignerkey -a
  mldsa87`, `auth/mkauthinfo` for itself, `u0_a395` (the Galaxy's user) and
  `mobile` (the iPhone's); `llmsrv -b openai -u http://127.0.0.1:11435/v1 -M
  sonnet`; `listen -s -k keyring/default 'tcp!*!5640' {export /mnt/llm &}`.
- The Galaxy: its certificate as `lib/keyring/serve-llm` and `lib/ndb/llm` with
  `mode=remote dial=tcp!<mac>!5640 auth=keyring`, both in its durable home
  (copied with `run-as`, standing in for `getauthinfo`, which needs a shell the
  app has not). A chat message answered by Claude.
- The iPhone was on 5G, not the Mac's network: not yet tried.
- Seen (Android, key events): Shift is lost ("Reply" arrives "reply", ":" as ";").

### 2026-12-01, iPhone 17 Pro Max, dev build `os.infernode.ios` (team TJ448C32Q3) at e2fee3578

- 1.1 durable `/usr`: the account in `Library/Application Support/InferNode/.infernode/usr`
  (excluded from backup); a new build, which rebuilt the Caches root, kept it and the
  same password unlocked it.
- 1.2 logon: first run made the account (`mobile`); each launch asks for it.
- 1.3 CNSA: with `/lib/ndb/llm` pointing at `https://api.openai.com/v1`, a chat
  message raised the question for `api.openai.com` in the Workspace; Allow tapped;
  the same message reached the API (its 401 for no key).
- Driven from the Mac by WebDriverAgent (XCUITest, built under the team) over a
  USB port forward (pymobiledevice3 `usbmux forward`): screenshots, taps, a long
  press held and slid to a menu item. Text goes through InferNode's keyboard
  (taps on its keys); XCUITest's typing does not reach it.
- Seen: InferNode's keyboard did not appear for Keyring's API key field (it does
  for the login field and the chat): nothing raised it for a form's field
  since Tk. Tk now asks for it on focus (16a451761); on the Galaxy Keyring's
  form opens with the keyboard below it, and it goes with the form.
- Seen: `project.yml` does not link (no CoreLocation); a development profile was
  made through it, the app built and signed by `build-ios-app.sh` with
  `IOS_PROFILE`.

### 2026-12-01, Galaxy A55 (Android 17), dev build `io.infernode.dev` from `claude/pensive-franklin-p0c54m` at e2fee3578

- 1.1 durable `/usr`: the profile's overlay made in `filesDir/home/.infernode/usr`;
  the secstore account (`usr/inferno/secstore/<user>/PAK`) there; an app update
  (`adb install -r`) kept it and the same password unlocked it.
- 1.2 logon: first run made the account; each launch since asks for it;
  "logged in — secstore keys are in factotum".
- 1.3 CNSA: a chat message with an Anthropic key (a dummy) made llmsrv reach
  `api.anthropic.com`; the question opened in the Workspace (its own tab, the
  zone opened), Allow tapped, the same message reached the API (its 401 for
  the dummy key), the question gone.
- Seen: at the login screen the first key typed after the field is tapped was
  lost (7 dots for 8 keys). wm/logon emptied its field when the keyboard on
  the screen hid (5eaa993bc); 8 dots for 8 keys since.
- Seen: launched while the phone lay on its side, the login screen drew in a
  portrait strip with no field; upright it is right.


| Step | iPhone 17 Pro | Galaxy A55 | Notes |
|-|-|-|-|
| 1 hotspot, Zero 2 W | | | |
| 2 ML-DSA-87 handshake, Zero 2 W / Pi 4 | | | |
| 3 connect to first frame | | | |
| 3 window drag | | | |
| 3 lock: session ended in | | | |
| 4 uplink through cellular | | | |
| 5 gpsfs sync / offset | | | |
| 6 GPIO round trip | | | |

## Sensors to confirm on each phone

| | iPhone 17 Pro | Galaxy A55 |
|-|-|-|
| Barometer present | yes | no |
| Heading available, true and magnetic | yes | yes (true from the fix's declination) |
| GNSS dual-frequency | | |
| Raw GNSS measurements (Android) | n/a | |
| `/phone/bio_status` (an optional unlock of secstore, never required) | available | available |
| Biometric unlock wrapped by AES-256, invalidated on re-enrolment, device-only | Keychain, biometryCurrentSet, ThisDeviceOnly | Keystore AES-256-GCM, invalidated, StrongBox where present |
| Location in background with the app as shipped | | |
