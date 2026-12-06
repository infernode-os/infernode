# The phone as a peer: demos

Each demo is a composition of pieces that already exist: a device's
files exported by one machine and mounted by another. Nothing is
installed for any of them but the InferNode app on the phone and
InferNode on the other machines. Each was run on a Galaxy A55, an
iPhone 17 Pro Max, a Raspberry Pi 4 running the native kernel, a Mac
and a Jetson; [PHONE-PEER.md](PHONE-PEER.md) has the results and what
was found on the way. Section 0's keys were made and installed as
written here, and demos 1 to 5 run with them on the iPhone and the Pi
(demo 1 read from the Mac without a window: the feed's status and its
frames); demo 6 ran with a bench certificate from another signer, and
differs here only in the key file named.

Names in the commands stand for addresses: `phone`, `pi`, `mac`,
`jetson`. Dial strings take an address (`tcp!192.168.1.111!17079`).

- [0. Keys, once](#0-keys-once)
- [1. A phone's camera on the desktop](#1-a-phones-camera-on-the-desktop)
- [2. A board's camera and shell in the phone's windows](#2-a-boards-camera-and-shell-in-the-phones-windows)
- [3. The phone's carrier as a board's uplink](#3-the-phones-carrier-as-a-boards-uplink)
- [4. The phone's position and clock for a board](#4-the-phones-position-and-clock-for-a-board)
- [5. A board's pin driven from the phone](#5-a-boards-pin-driven-from-the-phone)
- [6. A phone's camera looked at by a GPU](#6-a-phones-camera-looked-at-by-a-gpu)

On the phone, commands go into a shell on its Desktop: choose
**Desktop** on the login screen, and type on InferNode's keyboard. A
longer one can be put in a file in the app's home and run with `run
file` (Android: `adb push` then `adb shell run-as io.infernode cp`;
iOS: Finder's or Xcode's view of the app's files, or `xcrun devicectl
device copy to`).

## 0. Keys, once

Every connection here is authenticated and encrypted with certificates
from one signer, as [REMOTE-DESKTOP.md](REMOTE-DESKTOP.md) section 1
makes them. The phone apps are in CNSA mode, so the signer and every
machine that talks to a phone must be too: an ML-DSA-87 signer, and
`CNSAMODE=1` (or `/n/dos/cnsamode` on a board).

On the Mac, in an InferNode shell started with `CNSAMODE=1`, one line
at a time (`'key=signer'` quoted: unquoted the shell takes it for an
assignment):

```
mkdir -p /usr/$user/keyring
auth/createsignerkey -a mldsa87 -f /usr/$user/keyring/signer $user^-signer
auth/mkauthinfo -k 'key=signer' $user /usr/$user/keyring/default
auth/mkauthinfo -k 'key=signer' iphone /usr/$user/keyring/node-iphone
auth/mkauthinfo -k 'key=signer' galaxy /usr/$user/keyring/node-galaxy
auth/mkauthinfo -k 'key=signer' pi4 /usr/$user/keyring/node-pi4
```

The signer stays where it is. Each machine gets its one certificate,
named `demo` in its keyring here; the host path of `/usr/$user` is
`~/.infernode/usr/$user` on a Mac.

- **Android** (the app's user is `u0_a…`; `ls files/home/.infernode/usr` names it; a
  developer's build is `io.infernode.dev`):

  ```
  adb push node-galaxy /data/local/tmp/demo
  adb shell run-as io.infernode cp /data/local/tmp/demo files/home/.infernode/usr/u0_a395/keyring/demo
  adb shell run-as io.infernode chmod 600 files/home/.infernode/usr/u0_a395/keyring/demo
  adb shell rm /data/local/tmp/demo
  ```

- **iOS** (the app's user is `mobile`):

  ```
  xcrun devicectl device copy to --device <id> --domain-type appDataContainer \
      --domain-identifier os.infernode.ios --source node-iphone \
      --destination 'Library/Application Support/InferNode/.infernode/usr/mobile/keyring/demo'
  ```

- **A board**: on its card as `usr/inferno/keyring/demo` (or copied
  over the network: mount an export of a directory holding it, `cp`,
  then take the export down), and CNSA mode on: an empty file `cnsamode`
  on the card's boot partition, then reboot. A board's own
  `keyring/default` is refused in CNSA mode if it was made outside it
  (its Diffie-Hellman modulus has 2048 bits; CNSA takes 3072 or more).

On the phone the certificate is `/usr/$user/keyring/demo`; on a board,
`/usr/inferno/keyring/demo`; on the Mac, `/usr/$user/keyring/default`.
Below, `key` stands for the one on the machine the command is typed on.

## 1. A phone's camera on the desktop

The phone's camera as a feed (vid9p(4) over video(3)), exported; the
desktop mounts it where wm/camera looks.

Phone:

```
mkdir -p /tmp/feed
mount {vid9p -w 30 -f '#Λ/y4m'} /tmp/feed
listen -k key 'tcp!*!17071' {export /tmp/feed} &
```

Mac, in an InferNode `wm/wm` started with `CNSAMODE=1`:

```
@{ mount -k key 'tcp!phone!17071' /mnt/video; wm/camera } &
```

Seen: the phone's camera live in a window. Raw frames (460 KB each at
640x480) cross Wi-Fi at 3 to 3.5 a second from a Galaxy, whose Wi-Fi
answers a ping in 65 to 130 ms; the camera makes 30. For 30 on the
desktop the phone encodes H.264 and the desktop decodes it (vidcodec,
codec(3); PHONE-PEER.md, "the Galaxy's camera as H.264"). Several
phones and a board at once: one such line each, each in a name space
of its own.

## 2. A board's camera and shell in the phone's windows

The board serves its camera (camsrv, `/mnt/video` from boot) and
cpu(1)'s server. The phone mounts the one and runs a shell on the board
through the other, its window in the phone's window manager
(wmexport/wmimport, REMOTE-DESKTOP 3b).

Board:

```
listen -k key 'tcp!*!17070' {export /mnt/video} &
listen -k key 'tcp!*!17077' auxi/rstyxd &
```

Phone (Desktop). cpu(1) takes `/usr/$user/keyring/<the address dialled>`
before `default`, so the certificate is given that name once:

```
cp /usr/$user/keyring/demo /usr/$user/keyring/'tcp!pi!17077'
@{ mount -k key 'tcp!pi!17070' /mnt/video; wm/camera } &
mkdir -p /tmp/cpux/dev /tmp/cpux/wmx
bind /dev /tmp/cpux/dev
mount {wmexport} /tmp/cpux/wmx
cpu -e /tmp/cpux 'tcp!pi!17077' wmimport -w /n/client/wmx wm/sh &
```

Seen: the board's camera in a window within a second; the board's shell
in another (`ls /` lists its root, `osinit.dis` among it), typed into
on the phone's keyboard; shown, the keyboard moves the window typed
into above it. `cat /dev/sysname` there says the phone's name: cpu gives
the session the phone's `/dev`.

Until the board has #1351, wm/sh's window closes as it opens (its init
returns and wmimport went with it); `sh -c 'wm/sh; sleep 100000'` in its
place keeps it.

## 3. The phone's carrier as a board's uplink

The phone's cellular data is `#I1` (ip(3)), a network beside the one
its `/net` uses (Wi-Fi while Wi-Fi is up). The phone exports it; the
board mounts it over Wi-Fi and dials through it. A phone with no data
plan refuses `#I1`, saying so.

To see which way a connection left, `req` is an HTTP request for a
service that answers with the address it was reached from (here
`api.ipify.org`, 104.26.12.205), with CR LF line ends:

```
GET / HTTP/1.0
Host: api.ipify.org
Connection: close
```

Phone (with `req` in its home):

```
mkdir -p /tmp/x/net
bind '#I1' /tmp/x/net
cp req /tmp/x/req
listen -k key 'tcp!*!17079' {export /tmp/x} &
```

Board:

```
mkdir -p /tmp/c
mount -k key 'tcp!phone!17079' /tmp/c
fn fetch {
	net=$1
	<> $net/tcp/clone {
		n=`{read}
		echo connect 104.26.12.205!80 > $net/tcp/$n/ctl
		cat /tmp/c/req > $net/tcp/$n/data
		cat $net/tcp/$n/data | tail -1
	}
}
fetch /tmp/c/net
fetch /net
```

Seen: through the phone, the carrier's address; through the board's
own `/net`, the router's. For every program on the board to go that
way, `bind /tmp/c/net /net` (in a name space of its own: the board's
services keep theirs).

## 4. The phone's position and clock for a board

The phone's location (`#o`, NMEA) exported; on the board gpsfs(4) reads
it as a receiver, and timesync(8) sets a clock that has never been set
(a board with no battery clock boots at 1970).

The phone may be locked while the board reads it: a Galaxy keeps
serving through its foreground service, an iPhone through iOS's
location background mode, which keeps the app running while its
location is read (PHONE-PEER.md, a phone locked).

Phone:

```
listen -k key 'tcp!*!17080' {export '#o'} &
```

Board, in one shell (a board's network console gives each connection a
name space of its own):

```
mkdir -p /tmp/phone /tmp/gps
mount -k key 'tcp!phone!17080' /tmp/phone
gpsfs -m /tmp/gps
echo source /tmp/phone/nmea > /tmp/gps/ctl
cat /tmp/gps/fix
cat /tmp/gps/time
timesync -p 10 /tmp/gps/time &
```

Seen: a fix a few seconds after the source is set, `sync=yes` in
`time`, and `timesync: clock slow by 1796374113.217618 s: set`; `date`
the phone's. Without `-p` timesync refuses while there is no fix yet,
and says so.

## 5. A board's pin driven from the phone

The board exports a tree holding the one pin it lends (its activity
LED, BCM 42): what the phone may drive is what the board exports.
Needs a board kernel with #1344 (its pins' files 0666).

Board:

```
mkdir -p /tmp/pin/42
bind /dev/gpio/42 /tmp/pin/42
listen -k key 'tcp!*!17076' {export /tmp/pin} &
```

Phone:

```
mkdir -p /tmp/pipin
mount -k key 'tcp!pi!17076' /tmp/pipin
cat /tmp/pipin/42/ctl
echo 1 > /tmp/pipin/42/level
echo 0 > /tmp/pipin/42/level
```

Seen: the LED on and off, `level` reading back what was written. A
write on the open file is 9.7 ms from a Galaxy, 3.8 from a Mac (LAN
ping 2.7 ms).

## 6. A phone's camera looked at by a GPU

The phone's camera exported to a Jetson; vision(4) there follows the
feed and serves its detections as a layer; the phone mounts the layer
over its own feed, and wm/camera draws the boxes on the picture.

Phone:

```
mount {vid9p -w 30 -f '#Λ/y4m'} /mnt/video
listen -k key 'tcp!*!17071' {export /mnt/video/0} &
```

Jetson (`CNSAMODE=1`; a model as vision(4) describes):

```
mount -k key 'tcp!phone!17071' /n/phone
visionfs load nano /tmp/models/yolox-nano
{
	id=`{read}
	echo src /n/phone > /mnt/vision/$id/ctl
	echo rate 3 > /mnt/vision/$id/ctl
	listen -k key 'tcp!*!17090' {export /mnt/vision/$id/layer} &
	sleep 100000
} < /mnt/vision/clone
```

Phone:

```
mount -k key 'tcp!jetson!17090' /tmp/vl
bind -a /tmp/vl /mnt/video/0/layer
wm/camera &
```

Seen: boxes over the phone's own picture, on the frames they were found
in. With trtsrv on the Jetson's GPU (`engine /mnt/trt`, `place gpu`),
56-61 ms a picture.

Run again on 2026-12-06 with the keys of section 0 (the Jetson's
certificate made by the same signer, `mkauthinfo ... jetson`): the
iPhone's camera followed on the Jetson's GPU at 61-64 ms a picture
(p50; 70-82 ms p95), and its boxes drawn over the iPhone's picture in
wm/camera. A listener left from an earlier run held 17090 with another
key: the Jetson's `listen` said `Address already in use`, and the
phone's mount reached the old one, `pk doesn't match certificate`.
Take a run down before starting another (Taking it down).

## Taking it down

Each `listen` is a process of the shell it was started in: `kill`
it (or leave the app). The certificates stay in the keyrings; to end
them, delete the files, or make them with `-e ddmmyyyy` to begin with.
A board's CNSA mode goes with `/n/dos/cnsamode` and a reboot.
