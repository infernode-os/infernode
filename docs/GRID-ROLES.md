# Machines, roles and compositions in an InferNode grid

A working inventory for [#1337](https://github.com/infernode-os/infernode/issues/1337),
widened from "the phone and a Pi" to every kind of machine InferNode runs
on. It lists the machines, the roles each can play (a role is a resource
served as files), how the person at a screen meets them, how they are
linked, and then practical compositions, so that each one can be checked
against what exists. `have` means it exists in the tree today; `missing`
means a piece to write; `confirm` means a fact to check on the bench.
Nothing here has been run.

Everything is Inferno's own: `cpu`/`rstyxd`, `export`, `listen`,
Keyring certificates, login(6), factotum, secstore, registry(4). The
9front compatibility pieces (`rcpu`, `rimport`, dp9ik, draw scopes) are
not used, as a transport, a fallback or a fixture. Links are
post-quantum: CNSA 2.0's form (ML-DSA-87 certificates, ML-KEM-1024,
AES-256-GCM with SHA-384), the one form InferNode's own authentication has,
on every machine: the algorithms are libsec's own software. TLS is what
the name space holds, and as built that is CNSA 2.0's pieces alone
(`/lib/sh/core` records them).

## 1. The machines

| Class | Runs as | Has | Lacks |
|-|-|-|-|
| **Phone** (iPhone 17 Pro, Galaxy A55) | the InferNode apps (`emu/iOS`, `emu/Android`, `android-app/`) | a fast CPU, GPU and neural engine, memory, storage, screen, touch, audio, GNSS, heading, motion, pressure (confirm on the A55), cameras, cellular, Wi-Fi, Bluetooth, NFC, UWB (iPhone), secure hardware, **a battery** | **presence**: the OS suspends it; GPIO; a reachable address (carrier NAT); control of the background |
| **Raspberry Pi** (Zero 2 W, 3B+, 4, 5) | the native kernel, bare metal | GPIO, I2C, SPI, PWM, UART, CSI camera (Zero 2 W, Pi 4, Pi 5), USB host, touch panel, **always on**, a few watts | compute; a clock (the Pi 5 has a real-time clock when given a battery: confirm); the Zero 2 W has Wi-Fi only |
| **RISC-V boards** (BeagleV-Fire, Icicle), QEMU virt | the native kernel | as a board; QEMU for tests | as a board |
| **Jetson** | the Linux emulator, `trtsrv` | GPU and DLAs as a vision(4) engine | battery; it is a desk machine |
| **Laptop, desktop** (macOS, Linux, Windows) | the emulator | a big screen, keyboard, the user's files, development | presence (a laptop sleeps and travels) |
| **Server** (a Linux machine or VM, headless) | the emulator | **always on**, a public or stable address, storage; the services a grid shares: signer (`svc/auth`), secstored, logind, registry(4), httpd | a screen, sensors |

## 2. The roles

A role is something a machine serves as files and another binds. For
each, which machines can play it today.

| Role | Phone | Pi | Jetson | Laptop | Server |
|-|-|-|-|-|-|
| **Interface**: display, input, audio | have (cpu's `/dev`) | Pi touch panel: have | — | have | — |
| **Sensors**: GNSS, heading, pressure, motion | have: `#o` (GNSS, heading, pressure altitude), `#Θ` sensor(3) | GNSS by serial or USB receiver: have | — | — | — |
| **Camera** | have: `#Λ` video(3), `vid9p -f` | have (camsrv) | USB camera: have | USB camera: have | — |
| **Devices, actuators**: GPIO, I2C, SPI, PWM, UART | — | have; to others by an export the owner composes | — | — | — |
| **General compute** (a `cpu` target) | have, while in the foreground | have, small | have | have | have |
| **Inference**: LLM, vision | missing (engines) | too small | vision: have | LLM through llmsrv: have | LLM through llmsrv: have |
| **Storage** | have (`#U`) | card, USB disk: have | have | have | have |
| **Uplink** (`/net` lent to others) | have (cellular) | have | have | have | have |
| **Clock** | have, trust to decide | GNSS receiver: have | NTP | NTP | NTP |
| **Signer** (issues certificates) | possible; see 6 | possible (`svc/auth`) | — | have | have |
| **Secstore** (keeps factotum's keys) | have, but locked: see 5 | have | have | have | have |
| **Token**: approvals, a factotum others use | approvals missing; remote factotum missing | — | — | possible | — |
| **Presence**: jobs that must not stop | **no** | have | have | no (sleeps) | have |
| **Discovery** (registry(4)) | — | possible | — | possible | have |
| **Rendezvous** across NAT | — | — | — | — | missing |
| **Power** (physical) | **can power a Pi Zero**: see 8 | — | — | USB power | — |

The pattern: the phone is the strongest machine in a small grid for
compute, sensors and interface, and the weakest for presence. The Pi is
the reverse. The server is presence and the shared services. Every
composition below sorts work by that.

## 3. Which pairs, and which way

| Pair | Natural direction |
|-|-|
| phone, Pi | phone: interface, inference, uplink, clock, sensors, power. Pi: devices, camera, presence |
| phone, laptop | phone: sensors, camera, a second screen for laptop programs (`wmexport` on the phone, `wmimport` on the laptop), token. Laptop: desktop, storage |
| phone, server | server: signer, secstore, registry, rendezvous, presence (queued jobs). Phone: interface, inference while charging, token |
| phone, Jetson | Jetson: heavy vision. Phone: interface |
| phone, phone | sensors and files shared with no infrastructure: hotspot or Bluetooth (#1212) |
| Pi, server | server: services; Pi: devices. Both always on |
| Pi, laptop | the classic: REMOTE-DESKTOP.md |
| Pi, Jetson | Pi camera, Jetson vision |
| Pi, Pi | devices on one, presence and logging on another |
| laptop, server | the ordinary grid |

## 4. Interface modes

What the person holding a machine sees. The login screen chooses
(`lib/lucifer/boot.sh`).

| Mode | What | Today |
|-|-|-|
| **Assistant** | Lucia on this machine | have, everywhere |
| **Desktop, local** | `wm/wm` on this machine | have, except on phones: `interfaces=(Assistant)` when `$infmobile` |
| **Desktop, remote** | another machine's `wm/wm` filling this screen | possible with `cpu`; not offered at login |
| **Assistant, remote** | Lucia here, its agent and tools on another machine | not designed |
| **None** | this machine serves, nobody at its screen | a board: have (headless). A phone: no such mode |

Proposed:

- Offer Desktop on a phone by circumstance, not by kind: a keyboard and
  pointer attached, a tablet, an external display (iPhone over USB-C;
  Samsung DeX on the A55: confirm).
- Remote desktops as entries in the login screen's list ("Desktop on
  pi-zero"), each running `cpu tcp!node wm/wm` on the whole screen, with
  no Lucia under it. A configured list, not a new program.
- A serving mode for the apps (screen dimmed, app open), as far as each
  platform allows: see 7.

## 5. The phone apps' logon

**Done (branch `claude/pensive-franklin-p0c54m`, December 2026).** Both
apps start with `wm/logon`; `/usr` (the secstore account, keys) is in a
durable home the app names (`EMUHOME`), kept across updates; the apps
ran in CNSA mode, which was removed on 2026-12-18: authentication has
that form everywhere, and TLS is what the name space holds, the core
view from the login profile and listed exceptions (tls(2), legacy(2)); Face ID or a fingerprint
unlocks secstore (`/usr/<user>/lib/biounlock`, the password sealed in
the Keychain or the Keystore). Results on both phones in
`docs/PHONE-PEER.md`.

Separate authentication inside an app is normal for apps holding keys
(banking, password managers, authenticators): the phone's unlock says
who holds the phone; the app's says who may use the keys.

As proposed, and now built:

- The apps start with `wm/logon` (it already runs on touch screens with
  the keyboard on the screen: `osk_logon_test.sh`, `logon_osk_test.sh`).
- The password unlocks secstore, as on every InferNode. Face ID or a
  fingerprint may stand in for it, under the conditions in #1337: the
  password sealed by an AES-256 key bound to biometrics, invalidated on
  re-enrolment, on this device only, the password still sufficient and
  still what sets it up, each unlock audited. Android's is
  `InfernodeBiometric.kt`, the Keystore's AES-256-GCM.
- A first run with no account makes one: `wm/logon` creates a local
  version-6 secstore account and asks for the password twice.
- `--no-logon` stays a developer's build option, never a release's.
- Decided: the phone's secstore lives on the phone for now; a secstore
  server is not excluded (secstore is a service by address). Was open: On the phone (works offline),
  on the grid's server (one copy for all of a person's machines), or
  both, the phone's a cache of the server's.

## 6. Identity across the grid

- **One signer per grid**, wherever `svc/auth` runs: a laptop, a server
  or a phone; none is a dependency. Every machine and person gets a certificate from it (ML-DSA-87,
  with an expiry).
- **Enrolment** by login(6): a machine or person proves a password to
  `logind` and gets a certificate with `getauthinfo`, typed in the
  phone's shell or a board's serial console; no files copied.
- **The phone as token**: approvals (a payment, an agent's effectful
  action) on the phone with its biometric prompt. Further: another
  machine authenticating through the phone's factotum, the keys never
  leaving it. That is an export of factotum, a powerful grant, to be
  decided.
- **Several people on one machine**: each with their own certificate
  and user name; user identities are the process boundary
  (REMOTE-DESKTOP.md section 6).

## 7. A phone's states

Which roles survive which state. This bounds the phone as a server more
than anything in InferNode does.

| Role | Foreground | Screen locked | Background | Killed |
|-|-|-|-|-|
| Interface | yes | no | no | no |
| Inference, general compute | yes | iOS: no; Android: confirm | iOS: no; Android: with a foreground service, confirm | no |
| Sensors | yes | location: with the right permission, confirm | location: with "always" permission and a background mode, confirm | no |
| Uplink, storage | yes | sockets dropped soon after on iOS | iOS: no | no |
| Token (approvals) | yes | a notification can bring it forward: missing | same | same |

The design rule follows: nothing that must keep running depends on a
phone. Control loops, logging, interlocks and queues are on a Pi or a
server; the phone does bursts and the interface.

## 8. Links and physical compositions

| Link | Have? | Notes |
|-|-|-|
| LAN | have | |
| The phone's hotspot | have | the Zero 2 W joins it |
| Bluetooth LE | #647, #1212 | setup and rescue, small data |
| **USB cable, phone to Pi Zero** | missing | the Zero's USB data port as a USB Ethernet gadget, which iOS and Android take as a wired network (confirm each). Needs device mode in the native kernel's USB driver |
| Across the internet | missing | both ends behind NAT: a rendezvous on the server (it is reachable), or the server's `/net` lent to both |
| None (carry it) | have | the phone carries files between places with no link |

**The phone powering a Pi Zero 2 W.** One USB-C to micro-USB cable from
the phone to the Zero's USB data port can power the Zero (it can be
powered from that port: confirm), and with a gadget mode the same cable
is the network. The phone's battery is then the Zero's, and the phone's
power state (`/phone`, missing) tells the Zero when it is about to lose
it. To confirm on the bench: what each phone gives an accessory (the
iPhone's USB-C gives a few watts: confirm the figure; the A55's OTG
limit: confirm), what the Zero draws idle and loaded, and how long the
phone lasts. A power bank with pass-through, feeding both, is the other
shape, and the phone as the Zero's backup when its own supply fails.

## 9. Practical compositions

Each names its machines, the roles each plays, the interface mode, the
link, the phone states it survives, and what is missing.

1. **Pocket display for a headless board.** Phone (interface, uplink,
   clock) and Pi (compute, devices). Desktop, remote. Hotspot or LAN.
   Foreground only. Missing: remote desktop at login; the apps' logon.
2. **A desktop on the go.** Phone with a Bluetooth keyboard and mouse,
   maybe an external display; the desktop is the phone's own, or a
   laptop's or server's at home. Desktop, local or remote. Missing:
   Desktop offered on phones; reaching home across the internet.
3. **Field kit on one cable.** Phone and Pi Zero 2 W: the phone powers
   it, is its network, screen, clock, GNSS and inference; the Zero has
   the GPIO sensors and actuators and keeps logging when the phone is
   put away. Missing: USB gadget mode; the phone's power state; node
   device export.
4. **Camera on the board, inference on the phone.** Pi camera (camsrv)
   compressed by `videnc`, the phone's vision engine detecting, the
   boxes back to the Pi, the Pi acting on its pins, its own interlock
   deciding. Missing: the phone's vision engine.
5. **A model for a board's agent.** A Pi's agent session uses the
   phone's `/mnt/llm`. Missing: the phone's LLM engine.
6. **The phone as the grid's token.** A laptop's or server's agent asks
   for approval; the phone shows it and takes Face ID. Missing: an
   approval file the phone serves; a notification to bring it forward.
7. **Grid services on a server.** Signer, secstored, logind, registry
   and rendezvous on one always-on server; phones, Pis and laptops
   enrol and find each other there. Have, except rendezvous and
   enrolment of a phone (its logon).
8. **The phone as a laptop's peripheral.** Its camera (a document, a
   whiteboard), GNSS, or its screen as a second display for laptop
   programs. Missing: the camera bridge; the phone's Desktop mode for
   the second screen.
9. **Storage both ways.** The phone's files to a server or a Pi with a
   disk (backup, gefs snapshots); a Pi with a disk as the phone's file
   store; the phone carrying data between sites with no link. Have,
   with an export narrowed to what is shared.
10. **Opportunistic compute.** A server queues inference jobs; a phone
    on its charger at night takes them. Missing: the engines, and a
    queue (a file server) the phone polls only while charging.
11. **A team.** Several phones and a Pi or server hub sharing positions,
    sensors and files, each person with their own certificate. Missing:
    a shared tree of positions (gpsfs's `traffic` is ships and aircraft,
    not people).
12. **Two phones, nothing else.** Sensors and files shared over a
    hotspot or Bluetooth. Missing: #1212 for Bluetooth.
13. **The laptop drives a board's pins.** The classic composition.
    Nothing missing: the board's owner composes the export
    (`bind '#G' dir; listen -k key addr {export dir}`) and the phone or
    laptop mounts it. The connection's authentication is ML-KEM-1024 and ML-DSA-87, the one form.
14. **Bootstrap and rescue** of a board with no network: #647.
15. **Board on battery, phone as backup power.** A Pi whose supply fails
    runs on, powered from the phone, and says so. Missing: the phone's
    power state; a confirmed cable shape.

## 10. Missing pieces, gathered

**Order (decided).** Authentication first, sensors second, the rest
later:

1. The apps' logon, secstore and biometric unlock; CNSA 2.0's form in the
   apps (once a mode, now the only form); enrolment by login(6). Nothing is exported from a phone before
   this.
2. Every sensor mountable: GNSS (have), heading, pressure, motion,
   cameras, the phone's power state; each with a host test against a
   fake, as `location_test.sh` does for `#o`.
3. Later, as optimisation: sessions that survive sleep (sdg or a
   reconnecting layer), rendezvous across NAT, USB gadget mode, the
   engines, the serving mode, remote Assistant and factotum.

| Piece | Where | Size |
|-|-|-|
| The apps' logon, with biometric unlock of secstore | apps, `wm/logon` | done |
| CNSA 2.0's form for authentication everywhere (the apps' mode removed); TLS in the core, exceptions listed | keyring-auth(2), tls(2), legacy(2) | done |
| Desktop on phones by circumstance; remote desktops at login | `boot.sh`, `wm/logon`'s list | small |
| Heading and pressure into `#o` | location bridges | done |
| The phone's power and battery state | `#Θ/power` | done |
| A serving mode for the apps | apps | bounded by each platform |
| Camera bridge, served by vid9p | `#Λ`, `vid9p -f` | done |
| Motion sensors | `#Θ/motion` | done |
| Approvals and notifications | apps, `/phone` | medium |
| LLM and vision engines | apps | large; dependencies to decide |
| USB gadget mode (Ethernet over the Zero's data port) | native kernel | large |
| Rendezvous across NAT | server | large; a design of its own |
| Sessions that survive the phone sleeping: sdg(2) made post-quantum, CNSA and certificate-keyed, or a reconnecting layer under 9P over TCP | sdg, or new | a decision first |
| Remote factotum (the phone as a token for others) | factotum export | a decision first |
| Remote Assistant (Lucia here, agent there) | Lucia | a design of its own |
| A shared positions tree for a team | a file server | medium |
| Android `/phone/bio_*` | `phonebridge.c`, `InfernodeBiometric.kt` | done |

## 11. What is excluded, and by what

The question for each: does InferNode's architecture rule it out, or
only a platform, a network or a choice we made? An exclusion by the
architecture is permanent unless the architecture changes; the others
can be worked around, at a cost, and should be known.

### By InferNode's architecture

1. **Hard real time across a link.** 9P is request and reply over a
   reliable stream (TCP, or ssl over it). There is no deadline on a
   reply. A control loop whose safety depends on a reply arriving in
   time cannot be built across machines. By design: such loops stay on
   the machine with the pins (section 7's rule).
2. **A session outliving its connection.** Over TCP, a mount is its
   connection: when it drops, its fids, open files and the programs
   using them are gone, and `cpu` sessions are TCP. Plan 9's `aan` is
   not in the tree (it is named only as a word in 9export's handshake
   and as unsupported in docs/9FRONT.md). **sdg(2) is the tree's answer
   to this**, over datagrams: 9P one message per datagram under Noise
   IKpsk2, each request retransmitted until answered and never run
   twice, keepalives, a session that outlives outages, replies sent to
   where the last authenticated packet came from (confirm that this
   follows a phone from Wi-Fi to cellular), and sdgsrv(8) serving a
   directory with it. For the phone, what it lacks:
   - **Not post-quantum, and not CNSA**: X25519, ChaCha20-Poly1305,
     SHA-256. Its pre-shared key keeps recorded traffic private against
     a quantum attacker as long as the key stays secret (WireGuard's
     argument), but its algorithms are not CNSA's: it calls Keyring's
     primitives directly (listed in `tests/host/crypto_state/primitives`),
     and `brick`, its user, is an exception to the core (legacy(2)).
   - **One commander per server**, by key files copied by hand, not
     Keyring certificates from the grid's signer.
   - **State lasts a minute** with no word from the server; a phone
     locked longer loses its session, as over TCP.
   - **It carries a mount, not a `cpu` session**: no remote desktop
     over it yet.
   **Deferred** (decided): the first work is sensors mountable in the
   name space and authentication; session survival is an optimisation
   for later. Nothing in the first work depends on the transport.

   So: not an exclusion. Either sdg grows a post-quantum, CNSA,
   certificate-keyed handshake (a hybrid with ML-KEM, AES-256-GCM, the
   grid's ML-DSA-87 certificates) and a longer life, or a reconnecting
   layer is written under 9P over TCP. A decision, then work.
3. **Offline work on shared files.** The grid's rule is one copy,
   mounted. There is no replication, caching with coherence, or merge
   of changes made apart. A phone that works offline and syncs later is
   outside the model; anything that needs it (the phone's secstore as a
   cache of the server's, section 5) is a design of its own, with its
   own conflict rule.
4. **Remote display is the draw protocol.** A remote program sends draw
   operations; the viewer renders them. Ordinary 2D interfaces work well
   over a slow link. Video and anything that rewrites many pixels each
   frame are pixels over the wire (heavy on Wi-Fi, worse on cellular),
   and there is no remote 3D or GPU compositing. A phone's display at
   its native resolution makes images large.
5. **Every round trip counts.** 9P has no pipelining of dependent
   operations: a walk, an open, a read are each a round trip. On a link
   of 50 to 200 ms (cellular, satellite) interactive use is slow, and
   the draw protocol is interactive. Not excluded, but cellular remote
   desktop will feel it. Measure it on the bench.
6. **Identity is a user name, permissions are owner, group and other.**
   No per-file access lists. Fine sharing among many people on one node
   needs separate names, groups and narrowed exports, not finer
   permissions.
7. **Heavy computation is not Limbo.** Dis is a VM; the accelerators
   (GPU, neural engines) are reached only through host services in the
   app or on the machine, as `trtsrv` is on the Jetson. So each engine
   is native code per platform, served as files.
8. **64-bit only.** InferNode runs on 64-bit machines: the original
   Pi Zero, Zero W and Pi 1 are out (os/bcm2837/README.md).

### By the phone platforms

1. **No JIT on iOS.** The iOS app runs Dis interpreted (`-c0`;
   emu/iOS/README.md expects 3 to 9 times slower). The A55 runs the JIT
   (`-c1` on arm64). Limbo-heavy work on an iPhone is slow; its compute
   role is its native engines.
2. **Running code fetched from elsewhere, on iOS.** Programs run by
   `cpu` from a phone run on the node, which is fine. A phone executing
   Dis modules another machine sends it (the phone as a general compute
   server) may conflict with App Store rules on downloaded code: confirm
   before designing on it. Android has no such rule.
3. **Background execution.** Section 7. Neither platform gives an app a
   guaranteed place to run when it is not in front; iOS gives least.
4. **Inbound connections.** On cellular, carrier NAT makes a phone
   unreachable from outside; on a LAN, iOS asks permission for local
   network use. A phone dials out, or is reached through a rendezvous.
5. **USB on iOS.** An app cannot drive arbitrary USB devices. The cable
   link to a Pi works only if the Pi is a device class iOS handles
   itself (USB Ethernet). Android has a USB host API.
6. **Telephony on iOS.** An app cannot read SMS, and sends one only
   through the system's compose sheet with the user tapping Send
   (`phonebridge.m`). Calls go through the system. A phone as an
   automatic SMS gateway is Android only.
7. **Bluetooth classic on iOS.** LE only for apps (#647).
8. **Raw sensor data.** Raw GNSS measurements are Android only; neither
   gives the magnetometer and IMU at every rate.
9. **Power to accessories.** A phone's USB-C gives an accessory a few
   watts: enough for a Pi Zero 2 W (confirm), not a Pi 4 or 5.

### By choices made here

1. **No 9front pieces.** `rcpu`, `rimport`, dp9ik and draw scopes are not
   used. Talking to 9front machines is excluded from this work, by
   decision.
2. **No raw GPU or neural engine over 9P.** Services built on them only.
3. **CNSA 2.0's form.** Machines or peers that cannot speak it (old
   releases, other systems) are refused, by design: CNSA 2.0 is the
   name space every machine is built with, and there is no switch to
   turn it off.
4. **Nothing must-run on a phone.** A choice that follows from 3 above
   and section 7.

### Not excluded, though it may look it

- A phone as a server to other machines: possible while in front, by
  dialling out (it can serve over a connection it made).
- A session surviving a dropped link: sdg(2) does, today, for mounts (item 2 above).
- The phone and the Pi on one cable: needs USB device mode in the
  native kernel, which is work, not a limit.
- Across the internet: needs a rendezvous on a reachable server, which
  is work, not a limit.
- Several people on one node: separate certificates and names.
