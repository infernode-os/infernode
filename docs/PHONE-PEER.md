# The phone as a peer: bench plan

Working notes for [#1337](https://github.com/infernode-os/infernode/issues/1337), the proposal of the phone apps as
a peer in the grid. The design, the name-space sketch and the three
phases are in the issue; this file is what the bench needs: the
hardware, the setup, each composition to try in order, and a place to
record what happened. Nothing here is run yet.

> **Since 2026-12-18 CNSA 2.0 comes from the name space, on every machine,
> phones included, and the mode flag is removed.** `CNSAMODE`, `CNSATLS`,
> `/env/cnsamode`, `/env/cnsatls`, a board's `/n/dos/cnsamode`, the native
> kernel's `cnsamode on` and the apps' `setenv("CNSAMODE")` are gone.
> InferNode's own protocols have one form, the one the mode used to choose
> (ML-KEM-1024, ML-DSA-87 over SHA-384, AES-256-GCM, 3072-bit groups), and
> TLS speaks what its name space holds: the directories it loads from hold CNSA
> 2.0's pieces alone as built (`/lib/sh/core` records them), and programs that must reach other peers are
> listed exceptions (legacy(2)). See
> [compliance/CNSA-2.0.md](compliance/CNSA-2.0.md). Where the records below say
> a machine was in CNSA mode, every machine now has that form; they are kept
> as they were made.

## Hardware

| Role | Device | Notes |
|-|-|-|
| Phone | iPhone 17 Pro | InferNode iOS app |
| Phone | Samsung Galaxy A55 | InferNode Android app |
| Node | Raspberry Pi Zero 2 W | Wi-Fi only (USB is OTG) |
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

- The phone's networks reach a board as files, not through a hotspot:
  the phone exports its cellular network (`#I1`, ip(3)), the board
  mounts it and dials through it, or binds it on `/net` for a name
  space of its own (PHONE-PEER-DEMOS, demo 3). How the board reaches
  the phone (the LAN, Wi-Fi) only carries the mount.
- Pi 4 and Pi 5 on the LAN, phone on the same Wi-Fi.

### 2. Enrolment, post-quantum

Inferno's own pieces only: nothing on the 9front compatibility layer
(`rcpu`, `rimport`, dp9ik), here or anywhere in this work.

- Today's path: certificates made on a computer (REMOTE-DESKTOP
  section 1), with an ML-DSA-87 signer (`auth/createsignerkey`, the one
  kind it makes).
  REMOTE-DESKTOP says this is not yet verified on a bare-metal node:
  verify it first, on both Pis.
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

## Demos

Each exercise that works, as a recipe to run again from nothing:
[PHONE-PEER-DEMOS.md](PHONE-PEER-DEMOS.md).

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

started as `wm/wm sh desk.sh`. All three live; each phone's camera made
30 frames a second, of which raw frames over Wi-Fi bring the Mac 3 to
3.5 (measured below). On the first launch the iPhone's window stayed black, with no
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
| H.264, MediaCodec, styxservers taking 32 KB messages | 29.7 |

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
(`osblock`, `emu/port/kproc-pthreads.c`, an experiment) does not reach
the kernel's wake path for short waits.

Why a frame cost so many hand-offs: vid9p's mount had agreed on 8 KB
messages (the frame file's iounit was 8192), so a frame was 56 round
trips. styxservers(2) took the client's Tversion size only up to
`Styx->DEFMSIZE`, 8 KB, whatever the mount proposed. With it taking up to
1 MB, the mount over a pipe proposes 32 KB (the pipe's limit, `Maxatomic`
in qio.c); with the mount's `MAXRPC`, the pipe's queue and `Maxatomic`
raised to 1 MB as well (an experiment), a frame is one message. No spin
in either:

| Galaxy, no spin | 8 KB messages | 32 KB | 1 MB |
|-|-|-|-|
| a held 460 KB frame | 54-64 ms | 18 ms (12 with 2 reads in flight) | 2.1 ms |
| H.264 to the Mac, frames a second | 15.7 | 29.7 (p95 53 ms) | 29.9 (p95 48 ms) |
| app CPU, feed served, nothing reading | | 63-71% | 63-70% |
| app CPU, streaming H.264 | | 137-171% | 108-121% |

The spin build streamed at 29.8 (p95 64-71 ms) using about 200%, and
63-73% at rest with the feed served; a 15% figure taken earlier was the
app at its login screen, with no camera or feed, and compares nothing.
Small round trips are still about 1 ms on the phone (30 µs on the Mac).

### 2026-12-02, exercise 5: the phone's GPS and camera on other machines

The phone running the Desktop (wm/wm; boot.sh offers it on phones now),
scripts pushed and run in its shell as before. The bench key on minipc
and hephaestus, copied over ssh.

GPS, read on minipc. On the phone:

```
listen -v -k /lib/keyring/serve-llm 'tcp!*!17080' {export '#o'} &
```

On minipc (`CNSAMODE=1`):

```
mount -k $key 'tcp!phone!17080' /n/phone
gpsfs
echo source /n/phone/nmea > /mnt/gps/ctl
cat /mnt/gps/fix
```

A 3D fix (`mode=3d q=gps`, `err=100.0`: the phone's own estimate) a
few seconds after the source was set.

The camera, detected on the Jetson (hephaestus), the boxes drawn on the
phone. On the phone:

```
mount {vid9p -w 30 -f '#Λ/y4m'} /mnt/video
listen -v -k /lib/keyring/serve-llm 'tcp!*!17071' {export /mnt/video/0} &
```

On hephaestus (`CNSAMODE=1`, a master worktree on orin-ssd):

```
mount -k $key 'tcp!phone!17071' /n/phone
visionfs load nano /tmp/models/yolox-nano
{
	id=`{read}
	echo src /n/phone > /mnt/vision/$id/ctl
	echo rate 3 > /mnt/vision/$id/ctl
	listen -v -k $key 'tcp!127.0.0.1!17090' {export /mnt/vision/$id/layer} &
	...
} < /mnt/vision/clone
```

Back on the phone:

```
mount -k /lib/keyring/serve-llm 'tcp!<mac>!17090' /tmp/vl
bind -a /tmp/vl /mnt/video/0/layer
wm/camera &
```

The boxes appear over the phone's own picture: the records carry the
feed's frame numbers, so they fall on their frames. YOLOX-nano on the
Jetson's CPU, 221 ms a picture; on its GPU (trtsrv mounted at
/mnt/trt, `engine /mnt/trt`, `place gpu`), 56-61 ms. Either way 1-2.6
pictures a second are looked at: the rest are skipped, as vision(4)
does, because raw frames (460 KB) over the phone's 2.4 GHz Wi-Fi arrive
about three a second. The Jetson has no H.264 decoder behind codec(3)
yet (the Linux bridge is the stub); with one, the phone's own encoder
(MediaCodec) would bring the feed at the camera's rate.

Found on the way:

- minipc's checkout was at #1311, before ML-DSA keys signed with
  SHA-384 in CNSA mode: the phone refused it ("the peer signed the
  exchange over a hash that is not SHA-384 or SHA-512"). Updated.
- hephaestus's firewall (ufw) dropped inbound connections from the LAN
  but for its own services, so the phone could not mount the layer from
  it (it came back through an ssh tunnel from the Mac until then). Its
  owner added `ufw allow from 192.168.1.0/24 to any port 17000:17199
  proto tcp`; the phone mounts it directly.
- hephaestus has no H.264 decoder (codec(3) is the stub on Linux), so
  it took raw frames.
- The two phones lie face down: a black picture is the table.

### 2026-12-04, exercises 3 and 4 from the phone's Desktop

The Galaxy running the Desktop (wm/wm and wm/osk), the Pi 4 in CNSA
mode, both listeners on a certificate from the bench signer (the Pi's
own key file is refused in CNSA mode: its Diffie-Hellman modulus has
2048 bits, and CNSA mode takes 3072 or more).

On the Pi:

```
listen -k key 'tcp!*!17070' {export /mnt/video} &
listen -k key 'tcp!*!17077' auxi/rstyxd &
```

The Pi's camera and shell in windows of the phone's wm/wm, from the
phone's shell:

```
@{ mount -k /lib/keyring/serve-llm 'tcp!pi!17070' /mnt/video; wm/camera } &
mkdir -p /tmp/cpux/dev /tmp/cpux/wmx
bind /dev /tmp/cpux/dev
mount {wmexport} /tmp/cpux/wmx
cpu -e /tmp/cpux 'tcp!pi!17077' wmimport -w /n/client/wmx sh -c 'wm/sh; sleep 100000' &
```

The camera live 0.6 s after the mount began; the shell's window 1.1 s
after `cpu`. Typed into by touch on wm/osk, `ls` listed the Pi's root.
`sh -c '...; sleep ...'` stands in for #1351 until the Pi has it:
wm/sh's init returns, and the Pi's wmimport ended the session with it.

What this found, each fixed with a test that fails without the fix:

- A turn to landscape and back left wm/osk dead (wm/wm told it to
  reshape before the new screen's size, then scaled its window inside
  out): `wm_screenchange_test`.
- A keyboard hidden altogether stayed on the screen, under everything
  drawn later (wmclient held the window wm/wm had let go of): the same
  test's last check.
- The Pi's window, low on the screen, was left under the keyboard and
  typed into unseen: wm/wm now moves the window with the keyboard focus
  clear of a docked keyboard, as a phone pans its app (`wm_dock_test`).

Still open: a remote program draws in the far machine's fonts, at the
size of its window, so a small window on the phone is hard to read; a
tap in the phone's shell puts the caret where it lands, so a command
typed after it goes into the middle of earlier output.

Exercise 4, the uplink, the phone's `/net` given to the Pi's session:

```
mkdir -p /tmp/cpun/net /tmp/cpun/dev
bind /dev /tmp/cpun/dev
bind /net /tmp/cpun/net
cpu -e /tmp/cpun 'tcp!pi!17077' sh -c 'mount -A tcp!mac!17099 /n/x;
	bind /net /n/localnet; bind /n/client/net /net; mount -A tcp!mac!17099 /n/x'
```

A listener on the Mac saw the first dial from the Pi's address and the
second from the phone's; the Pi's own listeners went on serving on its
own network. `cpu -e` refuses a tree with no `dev` in it, and the
session's output goes to the phone's console (its `/dev/cons` is the
phone's), not to the file `cpu`'s output was sent to.

The phone's own `/net` is its default network, Wi-Fi while Wi-Fi is up;
its cellular data is `#I1` (ip(3), #1363), served beside it. The iPhone
exported it with a file of its own, the Pi on the LAN mounted it over
Wi-Fi and dialled out through it:

```
# phone
mkdir -p /tmp/x/net
bind '#I1' /tmp/x/net
listen -k /lib/keyring/serve-llm 'tcp!*!17075' {export /tmp/x} &
# Pi
mount -k key 'tcp!phone!17075' /tmp/c
# a connection on /tmp/c/net/tcp, as on /net/tcp
```

A service that answers with the address it was reached from saw the
Pi's request through the phone come from the carrier's address, and
the Pi's own from the router's. The Galaxy has no data plan: its `#I1`
is refused, `cellular: no cellular data network (no SIM, data off, or
no signal)`.

Exercise 5, the phone's clock for a board with none: the Pi 4 just
booted, its clock at 1970. On the phone:

```
listen -v -k /lib/keyring/serve-llm 'tcp!*!17080' {export '#o'} &
```

On the Pi, in one shell (each of its console's shells has a name space
of its own, and its root has no `/mnt/gps` to mount on):

```
mkdir -p /tmp/phone /tmp/gps
mount -k key 'tcp!phone!17080' /tmp/phone
gpsfs -m /tmp/gps
echo source /tmp/phone/nmea > /tmp/gps/ctl
cat /tmp/gps/time
timesync /tmp/gps/time
```

`time=2026-12-04T13:56:00.28Z ... sync=yes` a few seconds after the
source was set; `timesync: clock slow by 1796374113.217618 s: set`,
and `date` the phone's. Run within 15 s of the source, `timesync` said
`no fix with a time yet` and set nothing, as it should: `-p` samples
again until a fix comes, the form for a board that boots with no clock.

Exercise 6, a pin of the board's driven from the phone (the Pi 4's
activity LED, BCM 42), on a kernel from master 7fe8621f7 (sha1
b7f0a3eb, booted once by tryboot, then made `infernode8.img`), which
has #1344: the pin's files are 0666, so what the phone may drive is
what the board exports to it. On the Pi:

```
mkdir -p /tmp/pin/42
bind /dev/gpio/42 /tmp/pin/42
listen -k key 'tcp!*!17076' {export /tmp/pin} &
```

On the phone:

```
mount -k /lib/keyring/serve-llm 'tcp!pi!17076' /tmp/pipin
echo 1 > /tmp/pipin/42/level
```

The LED on and off five times, the level read back each time as
written. A write on the open file took 9.7 ms from the Galaxy and 3.8
ms from the Mac (the LAN's ping 2.7 ms); `echo 1 >` the file, a walk,
open, write and clunk with the shell's own work, 63 ms from the Galaxy
(25 ms of it the same on a local file) and 24 ms from the Mac. The
Galaxy's extra 6 ms a message is its wake latency, as its video showed.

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
| 1 the phone's carrier mounted on a board | Pi 5: mounted in 227 ms, the carrier's address seen | no data plan: refused | the Pi 5 enrolled by `getauthinfo`; the Zero 2 W not run |
| 2 ML-DSA-87 handshake, Zero 2 W / Pi 4 | | Pi 4: 280-355 ms a mount | Pi 4 from the Mac: CNSA 165-172 ms, default 55-57 ms; from Linux 147-156 / 47-48 |
| 3 connect to first frame | | 1.1 s (wm/sh), camera 0.6 s | Desktop, wmimport over cpu |
| 3 window drag | moved by a finger held on its frame (#1381: it resized); the Pi's window placed 38-83 ms after the drop, a local one 1 ms | not measured (the Galaxy was released before it) | the drop to wm/wm listing the new place, timed on the phone; the drag itself is the phone's alone |
| 3 lock: session ended in | not ended (7 min watched); suspended, serving nothing, unless its location is read (then it serves on) | 6.6 s; with InfernodeService (#1363) not ended, and it serves on | a mount of the Pi 4, watched from the Pi |
| 4 uplink through cellular | the carrier's address seen | no data plan: refused | the phone's `#I1` exported to the Pi |
| 5 gpsfs sync / offset | | sync=yes, 1796374113 s | the Pi's clock from 1970, set by timesync |
| 6 GPIO round trip | | 9.7 ms a write, 63 ms `echo >` | Mac 3.8 / 24 ms; ping 2.7 ms |

### 2026-12-06, the phones' Desktop under random use, and mice

Random use of the Desktop on both phones, driven from the Mac (an
iPhone through WebDriverAgent's touches, a Galaxy through adb): keys,
strokes, shift, the symbols, delete, the keyboard hidden and shown,
taps and drags in the shell, two-finger scrolls, taps and holds, turns,
the app sent to the background and back. Every 15 actions a check: the
keyboard brought back, `run mark.sh <word>` typed on it, the word read
back from the file the shell wrote. 900 actions on each phone at the
end: the Galaxy 30 checks of 30, the iPhone 29 of 30.

What it found in InferNode, each fixed with a test (#1363):

- Delete went past the output point into the shell's output and its
  prompt; the command typed after it, glued to the output's line, was
  never sent (wm/sh, wm/shell; `wm_shell_test`).
- Typed with the caret put in old output by a tap, a command went into
  the output, never sent: on a phone, with no End key, every command
  after a tap in the window (wm/sh, wm/shell; `wm_shell_test`).
- The keyboard on the screen hidden left its keys on the screen though
  the screen's memory had the background: a window freed by a client
  that had it by name was not flushed (devdraw; `kernelpins_test`).
- A Bluetooth mouse is also announced as a keyboard, and the keyboard on
  the screen hid itself for it: a keyboard now hides it once it types
  (osk; `osk_lucifer_test`).
- With no login screen a phone with a keyboard attached started the
  Desktop (the CI simulator's boot, waiting for Lucifer; `interface_test`).

Open: once in 30 checks on the iPhone a command's first letter came out
a capital with shift shown off, after a turn and a hide; not yet
explained.

Mice. On Android a mouse is the app's own: all three buttons, a menu
held up while its button is held, chosen on release, in wm/wm's windows
and Xenith. On an iPhone an app gets no mouse (GCMouse sends nothing
without pointer lock, an iPad's): the mouse works through
AssistiveTouch, as touches. Left is a tap, right the long press (button
3, its menu held while the button is); the middle button can only be a
recorded gesture, replayed with its recorded timing (iOS never says
when the button is let go): a two-finger tap is button 2 now, held still
it is button 2 held, so the middle button clicks (Xenith runs the word)
but cannot hold a menu up. Two fingers on the screen do both.

### 2026-12-06, the Galaxy exiting as it opened its camera

Starting demo 1's export on the Galaxy, InferNode was gone a second
after the camera opened: no crash record, Android's exit record
`EXIT_SELF`, status 0. The app's Activity was being re-created for a
configuration change its manifest did not declare (density, colour
mode, touch screen, mcc/mnc and others), and SDL does not re-create an
Activity under a running emulator: it calls `System.exit(0)`. `adb
shell wm density` did the same every time. Every kind of change is now
declared (#1363), and two density changes leave the app running with
its Desktop drawn; the export started again was read from the Mac, 30
frames whole.

### 2026-12-06, the Pi 4's handshake, CNSA mode against the default

`kr->auth` alone (the mutual authentication `mount -k` and `listen -k`
do, before the cipher is pushed), timed by a probe that dials and
authenticates six times 300 ms apart, against the Pi 4's `listen -k`
on its pin export; the Pi rebooted with `cnsamode` on its card and
without, a certificate for each mode from a signer made in that mode
(CNSA: ML-DSA-87, a 3072-bit group; default, as createsignerkey made it
then: Ed25519, 2048 bits; it makes ML-DSA-87 now):

| Handshake with the Pi 4 | CNSA | default |
|-|-|-|
| from the Mac (hosted, macOS) | 165-172 ms | 55-57 ms |
| from minipc (hosted, Linux) | 147-156 ms | 47-48 ms |
| a whole `mount -k` from the Galaxy (ping 38-115 ms) | 280-355 ms | |

Dialling took 0-11 ms of each. A phone's mounts are CNSA-only: the apps
are in CNSA mode.

Ten mounts back to back gave four of about 150 ms and six of 4 ms, and
the 4 ms ones were refusals: `listen` takes at most half its `-R` rate
(8 a second) of handshakes from one address in a second, and hangs up
the rest. The "190 ms outliers" of earlier mounts were the handshakes;
the fast ones had not mounted. A script that mounts several of one
board's services at once from one machine meets the same limit
(`listen -R`).

### 2026-12-06, enrolment: getauthinfo from a phone and a board

A signer on the Mac in CNSA mode (`auth/createsignerkey`, `svc/auth`,
an account each made with `auth/changelogin`), and `getauthinfo enrol`
against it, as a person types it:

| From | Time | |
|-|-|-|
| the Galaxy's Desktop shell | 0.95 s | typed, then timed with the answers piped |
| the Pi 4's network console | 2.2 s | answers piped (`{echo signer; echo user; echo password; echo yes} \| getauthinfo enrol`) |

Each certificate then mounted an export served under a certificate the
same signer made, and a certificate from another signer was refused
(`pk doesn't match certificate`).

What was in the way, each fixed (#1363):

- On the Pi's console, `can't contact login service: '/net/net' file
  does not exist`: a console session's namespace is a copy of init's
  from before the boot's profile starts `ndb/cs`, so a dial of a name
  (`net!signer!inflogin`) found no connection server. The session now
  binds the posted `#scs` and `#sdns` in `/net`.
- On the Galaxy, `name or secret incorrect` for a right password: a
  hardware keyboard's Shift was dropped (`Gx4` arrived as `gx4`), as
  the app took the key's unmodified character. A Bluetooth keyboard
  could not type a capital.
- After a refusal getauthinfo asks again, the answers given as the
  defaults; a person sees why it failed, and Enter twice retries.

### 2026-12-06, a phone locked with a session on a board

Each phone mounted the Pi 4's pin export (`mount -k`), and the Pi's
console polled its connections twice a second while the phone was
locked:

- The Galaxy: the connection was gone 6.6 s after the lock, InferNode
  still running. Android closes the sockets of an app that loses the
  network in the background (the Pi sees the far end reset); InferNode
  does nothing of its own when it goes to the background.
- The iPhone: still established 6 min 40 s after the lock, when the
  watch ended. iOS suspends the app and its kernel goes on answering
  for the connection, so the board keeps the session until the phone
  goes away (then TCP's keepalive ends it, in about 12 minutes).

A phone running InferNode is a node others use, so it should go on
serving when it is locked, as a background service does, not end its
sessions. On Android the app now runs a foreground service with the
emulator (`InfernodeService`, #1363: type specialUse, with location and
camera when those are granted; its notification says InferNode is
running). Locked with it, a Galaxy kept its session on the Pi (watched
5 minutes) and served on: a file read from the Mac at 1, 2, 3 and 5
minutes, fresh position fixes from `#o` at 1 and 3 minutes (none before
location was among the service's types: a background app gets no
location), and its camera at 30 frames a second.

iOS has no such service: it suspends the app when the phone is locked.
Measured on the iPhone, serving a file read from the Mac: locked, a call
to it connects (the kernel answers) and then hangs, the mount giving up
after 40 s, at 1 and 3 minutes alike. Unlocked, the app answers again;
`listen` had exited, as the emulator took each call made during the lock
(iOS hands them back with no address) for the listener's own error, and
now goes on to the next (#1381).

The one background mode that fits is location: updates begun while the
app was in front go on while it is locked, and keep it running (#1381:
`UIBackgroundModes` location, the bridge allowing background updates).
With a Mac reading the iPhone's `#o` over the network, the locked iPhone
gave a fix a second through 4.6 minutes, and a fresh call for a file
every 30 s was answered each time. So a locked iPhone serves, everything
and not only its position, while something reads its location (demo 4);
iOS shows its location arrow meanwhile. With nothing reading it, it is
suspended. The camera is not had in the background on iOS at all.

### 2026-12-07, the Pi 5 on the iPhone's carrier, enrolled by getauthinfo

The Pi 5 (master kernel, CNSA mode turned on at its network console
with `echo cnsamode on > /dev/sysctl` and `/env/cnsamode`) enrolled
with `getauthinfo demo` against a signer on the Mac holding the demo
keys' signer key: 1.7 s from the password to the certificate, its
private key made on the board. The iPhone exported `#I1` and the
request file:

```
mkdir -p /tmp/x/net
bind '#I1' /tmp/x/net
cp req.txt /tmp/x/req
listen -k /usr/$user/keyring/demo 'tcp!*!17079' {export /tmp/x} &
```

The Pi 5 mounted it (227 ms, the Pi 4's 280-355 ms) and ran demo 3's
`fetch` both ways: through `/tmp/c/net` the carrier's address, through
its own `/net` the router's (the Mac's, through the router, the same).

Seen: `getauthinfo /usr/inferno/keyring/demo` put the certificate
under `/usr/inferno/keyring//usr/inferno/...` and failed: a keyname
starting with `/`, which getauthinfo(8) says is the file, never was.
Fixed in #1387; `twonode_auth_test.sh` enrols to a path.

### 2026-12-09, a board on the iPhone's hotspot

The hotspot is only a link: what the board uses is still the phone's
`#I1`, mounted over it. Joining it failed on the Pi 4 and the Pi 5 (2.4
GHz, channel 6). The board associated and installed every key, and then
no IP traffic arrived.

An over-the-air capture (a Mac's Wireless Diagnostics sniffer, on the
board's channel) of one re-association of the Pi 4:

| Time (s) | Frame | Result |
|---|---|---|
| 0 | message 1, replay counter 1 | message 2 back in 4 ms |
| 0.011 | message 3, counter 3 | ACKed by the radio; no message 4 |
| 1.04, 2.02 | message 3, counters 5 and 7 | ACKed; no message 4 |
| 3.03 | message 3, counter 9 | message 4 in 5 ms; the iPhone accepts it |

After message 4 the board sent only Null frames. It sent no DHCP and
no data, though the iPhone was waiting for it.

The supplicant's log said why: `stale replay counter 3`, 622 times. It
kept the last counter it had seen across associations. The iPhone
restarts its counter at each new association, so every new
association's message 3 was refused until the iPhone's counter passed
the old value. The counter belongs to one pairwise key (802.11-2016
12.7.2), and wpakey(2) now restarts it when a new association's message
3 verifies. Fixed in #1402, with `wpa_test`'s RejoinCounterRestarts.

With #1402's `wpakey.dis` and `wpa.dis` on its card, the Pi 4 rebooted.
Init joined the hotspot on its own, in one handshake. The iPhone's
DHCP offer and ACK, broadcast under the group key, arrived and the
lease was granted. Ping to the hotspot: 4/5 at boot (the first lost to
ARP) and 10/10 six minutes later.

To capture a board's frames, a Mac's sniffer must take its Wi-Fi off
the network. That also drops anything reaching the bench over it (an
overlay network, ssh): start the board's join from the board side
first.

### 2026-12-06, dragging a window

On the iPhone a window could not be moved by its frame: a finger is
button 1 until held 500 ms, and wm/wm took the press at once, so a
finger held on the frame and dragged reshaped the window (its right
edge followed). wm/wm now follows a button-1 press on a frame while it
stays where it was: becoming button 3 it moves the window, moving first
it reshapes (#1381, wm_test drives it). The menu's Move already worked
by touch.

The drag itself is wm/wm's alone (it moves the window's image on the
phone at each event), so a window from the Pi drags as a local one
does. What crosses the network is after the drop: the Pi's shell is
told its new place and draws there, and wm/wm lists the window once it
has. Timed on the phone (a program writing a held press and a drag of
200 pixels to `/dev/pointer`, then reading `/chan/wmwindows` every
10 ms): the Pi's window 38, 50 and 83 ms after the drop, a local
window 1 ms, four times. Once, while the iPhone's screen was being
streamed to the Mac at 30 frames a second, the Pi's window was still
not listed 3 s after the drop; not seen again.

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
