# Plan: the phone apps as peers — authentication, then sensors

## Context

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


#1337 proposes the existing InferNode phone apps (`emu/iOS`, `emu/Android`,
`android-app/`) as peers in a grid. Decided so far: authentication first,
sensors second, everything else (sdg, NAT rendezvous, USB gadget, engines)
deferred and documented. CNSA strict on the phones: InferNode talks to
InferNode; nothing from the 9front compatibility layer. Secstore on the phone
for now; secstore is already a network service by address, so a server is
not excluded. The signer is wherever `svc/auth` runs (laptop, server, or a
phone); no machine, and no phone, is a dependency.

The governing rule (docs/DESIGN-PRINCIPLES.md): almost all of this is
composition. Exporting a sensor or a board's pins is a mount, a bind and a
file server, done by the machine's owner in their shell or profile; CNSA
covers every connection's handshake and ssl, so there is no "CNSA export"
and no card switch. Code is written only where a primitive is missing, and
here the missing primitives are the ones only the app's own process can
reach (rung 4, as `#o` is), plus the apps' own start-up.

Work happens on a host with the phones attached; this plan is committed to
`claude/pensive-franklin-p0c54m` as `docs/PHONE-PEER-PLAN.md`.

## Phase 0 — bench baseline (composition, no code)

Run and record in docs/PHONE-PEER.md, from a desktop emulator to each Pi:
REMOTE-DESKTOP.md 3a and 3b; `getauthinfo` against a signer running
`svc/auth` (ML-DSA-87, `CNSAMODE=1` both ends; ML-DSA on bare metal is
unverified per REMOTE-DESKTOP section 6); a board's GPIO exported by its
owner from the console (`bind '#G' ...; listen -k key addr {export dir}`)
and mounted on the desktop. Nothing here is new; it establishes that the
pieces work before a phone is involved.

## Phase 1 — authentication on the apps

### 1.1 `/usr` durable on the phones (prerequisite)
- **Fact:** iOS `prepare_writable_root()` (`emu/iOS/app/main_ios_gui.m`
  ~258) `posix_rm_rf`s the whole emu root on every new build or update, so a
  secstore account (`/usr/inferno/secstore/<user>/PAK`) and keyring files are
  deleted. The durability contract (docs/PERSISTENCE.md) is met on desktops
  by `lib/sh/profile` ~48-80, which finds the host home with `os sh` —
  unavailable on both phones, so no overlay is made.
- The wipe is the app's own code, not iOS; and the root is in `Caches`,
  which iOS may also purge under storage pressure, so nothing durable may
  live there whatever the app does. The fix is the existing contract, not a
  secstore server and not the Secure Enclave (which protects keys, not
  files; it keeps its one job, sealing the password for 1.4): the system
  tree may be refreshed from the bundle on every update; `/usr` persists.
- **Change:** the app tells emu its durable home and the profile's existing
  overlay does the rest (no new mechanism, same on every platform). emu reflects it into the
  environment as Windows does with `$emuhomepath` (`emu/Nt/os.c:1173-1197`,
  called from `emu/port/main.c:434`); `lib/sh/profile` uses it for `ghome`
  when `os` is unavailable.
  - iOS: a directory under Application Support (survives updates, not
    purged), excluded from backup (`NSURLIsExcludedFromBackupKey`), passed
    before `emu_run`; `prepare_writable_root()` keeps refreshing the system
    tree in `Caches` as now.
  - Android: under `filesDir` (survives upgrades; `allowBackup="false"`
    already, AndroidManifest.xml:91).
- **Test:** extend `tests/host/profile_home_test.sh` with the
  emu-provided-home case.

### 1.2 Logon on
- iOS: drop `a_nolog` from `av` in `main_ios_gui.m` (~345-366; fix the `ac`
  arithmetic). Android: `DEV_SKIP_LOGON = false` in
  `InfernodeSDLActivity.kt:307`; `--no-logon` stays a debug-build option.
- `wm/logon` already makes a local version-6 secstore account on first run
  (`appl/wm/logon.b` ~569-614, `createsecstoreacct` ~1315) and runs with the
  on-screen keyboard (`logon_osk_test.sh`, `osk_logon_test.sh`).
- `boot.sh` (~238-239) keeps `interfaces=(Assistant)` on phones for now.

### 1.3 CNSA mode, strict
*Superseded (2026-12-18): the phone is CNSA 2.0 by its name space, with nothing to set; see the note at the top.*
- `setenv("CNSAMODE","1",1)` before `emu_run`: iOS in `main()` of
  `main_ios_gui.m`; Android in `SDL_main`
  (`android-app/app/src/main/cpp/jni-emu.c:356`). `emu/port/main.c:398-419`
  then sets `/env/cnsamode`; `libinterp/keyring.c:2269` reads it.
- InferNode to InferNode is full CNSA, with no exceptions.
- TLS (llmsrv's backend, Charon, webfs, mail9p) is CNSA's or refused, one
  way for every program and every server: tls(2) offers and accepts the
  mode alone, and the error of a server that will not says the mode is
  why. A phone in the mode reaches a model through an InferNode machine
  (a mounted `/mnt/llm`) or a backend that speaks CNSA's TLS. Test:
  `tls_cnsa_policy_test.sh`.

### 1.4 Biometric unlock of secstore (decided: allowed)
- In `appl/wm/logon.b`, using `appl/lib/bioauth.b`: after a password unlock,
  offer to seal the password in slot `secstore` (`bioauth->store`); at start,
  when `bioauth->available()` is OK and the slot exists, `retrieve` it and
  call the existing `unlock(addr, pass)` (~1042); on any failure, the
  password field. The password is never written to a file.
- An audit record for each biometric unlock and failure when `/mnt/audit` is
  there (DESIGN-PRINCIPLES "What the system already gives you").
- Conditions (in #1337): AES-256 wrap, invalidated on re-enrolment, this
  device only, password always sufficient.

### 1.5 Android `/phone/bio_*`
- `emu/Android/phonebridge.c:415-444` is a stub. Implement through Kotlin
  (`InfernodeBiometric.kt`, extended): an Android Keystore AES-256-GCM key,
  `setUserAuthenticationRequired(true)`, `BIOMETRIC_STRONG` only (the scaffold
  allows device credential: remove), `setInvalidatedByBiometricEnrollment(true)`,
  StrongBox where present; ciphertext in `noBackupFilesDir`.
- JNI in the shape of `emu/Android/locationbridge.c` (class cached in
  `JNI_OnLoad`, thread attached, work posted to the main looper) and
  `.claude/skills/emu-dev` rules (no blocking condition wait in a kproc;
  bounded poll; design for "never answers").
- iOS: `phonebridge.m:601-760` is real; confirm on the bench its Keychain
  wrap is AES-256.

### 1.6 Enrolment — no code
- A phone or board gets its certificate from whichever machine runs
  `svc/auth` (`appl/svc/auth.sh`), by `getauthinfo` (login(6)), typed in a
  shell: the phone's shell with the on-screen keyboard, a board's serial
  console. Flow exactly as `tests/host/twonode_auth_test.sh`.
- Noted for later, not done now: `wm/logon`'s `SECSTORE` constant
  (`tcp!127.0.0.1!5356`, logon.b:115) is the one place a secstore address is
  fixed rather than composed.

## Phase 2 — every sensor in the name space

Each is a missing primitive only the app's process can reach (rung 4, the
`#o` precedent, `emu/port/devlocation.c`). The file sketches go into #1337
before code (CLAUDE.md: a new service starts with its sketch in an issue).
Text per docs/9p-data-conventions.md. Each has a Linux/macOS stub with a fake
(the `emu/port/locationbridge-stub.c` shape: env var, generation-numbered
kproc, bounded sleep) and a host test in the shape of
`tests/host/location_test.sh`.

### 2.1 Heading and pressure altitude into `#o/nmea`
- gpsfs already reads HDT, HDG, HDM and `$PGRMZ` (`appl/lib/nmea.b`
  ~893-960) and shows `heading=`, `mheading=`, `baroalt=` in `/mnt/gps/fix`.
- Extend `LocFix` (`emu/port/locationbridge.h`) with optional true and
  magnetic heading and pressure altitude; `devlocation.c` emits HDT, HDM and
  PGRMZ in the same epoch as RMC/GST/GGA.
- Bridges: iOS `CLLocationManager startUpdatingHeading`, `CMAltimeter`
  (pressure to pressure altitude, standard atmosphere); Android rotation
  vector + `GeomagneticField` for declination, `TYPE_PRESSURE`. Info.plist
  `NSMotionUsageDescription`.
- Limit, documented: gpsfs ties heading and pressure to a position fix, so
  they show only with one. Hence 2.2.

### 2.2 A sensor device for what is not position
- New emu device (letter from docs/DEVICE-LETTERS.md, checked by
  `tools/devletters.py`): `status`; streaming `heading`, `pressure`, `motion`
  (one record per line, positional, time first; per-open queue, first open
  starts the sensor, last close stops it, as `#o/nmea`); `power` read whole
  (attr=value: battery, charging, thermal, low power).
- `emu/port/devsensor.c`, `emu/port/sensorbridge.h`,
  `emu/port/sensorbridge-stub.c`, `emu/iOS/sensorbridge.m` (CoreMotion,
  CMAltimeter, CLHeading, UIDevice battery, ProcessInfo thermalState),
  `emu/Android/sensorbridge.c` + `InfernodeSensorBridge.kt`; CONF lines in
  `emu/iOS/emu`, `emu/Android/emu`, `emu/Linux/emu`, `emu/MacOSX/emu`;
  `man/3/sensor`; `tests/host/sensor_test.sh`.

### 2.3 Cameras
- No phone camera code exists. The reader side exists: vid9p's schema
  (`man/4/vid9p`), which vision(4), `wm/camera`, layers and videnc read.
- A device giving the camera's frames as a live y4m stream (front/back,
  size, fps by ctl), and vid9p serving it (vid9p already serves y4m from a
  host command, `-c`; reading it from a file is an option of vid9p, not a
  new server). Stub fake: colour bars. iOS AVFoundation (+
  `NSCameraUsageDescription`), Android CameraX (+ `CAMERA`).
- Check at implementation: vid9p's handling of a size change (rotation);
  camsrv's "format changed" semantics are the reference.

### 2.4 Reaching them — composition, documented, run on the bench
- On the phone: `gpsfs source '#o/nmea'`; the sensor device and the camera
  feed bound where their consumers look.
- A node uses them either way, nothing written: the phone dials
  (`cpu -e tree tcp!node cmd`, `tree` holding `dev` and the sensor trees), or
  the phone serves (`listen -k key addr {export dir}`) where the network lets
  it. Examples go in the man pages and docs/PHONE-PEER.md.

## Phase 3 — the rest of phase 1 of #1337, as compositions

- Remote desktop from the phone: REMOTE-DESKTOP 3b inside Lucifer
  (`wmexport`, `wmimport`, `cpu -e`). Done on the bench: a Pi 4's
  `wm/clock` in the iPhone's workspace (`docs/PHONE-PEER.md`).
- The phone's uplink: `bind /net /n/localnet; bind /n/client/net /net` in the
  session (DESIGN-PRINCIPLES' VPN example, `net_import_test.sh`). Done on the bench
  the other way too: a Pi 4 dialling out through the iPhone's `/net`.
- A board's devices to the phone: the board's owner composes the export
  (Phase 0's lines); the phone mounts it. No boot change. Done on the bench:
  the Pi 4's camera in `wm/camera` on both phones; one GPIO pin read (a
  write refused: the pin is the owner's, see PHONE-PEER.md).
- Decision to put to the user, not taken here: offering Desktop on phones
  (`boot.sh` `interfaces` line) when a keyboard is attached.

## Phase 4 — documents

- `docs/PHONE-PEER.md`: the bench steps for each phase, results tables.
- `docs/GRID-ROLES.md`: remove the card switch and "node device export
  missing" (a composition), and other items that are compositions; keep the
  exclusions and the deferred list.
- #1337: the order, the decisions above, the device sketches.
- Man pages for each new device and option.

## Deferred (documented in GRID-ROLES.md section 11)

sdg as a CNSA, certificate-keyed transport or a reconnecting layer; NAT
rendezvous; USB gadget mode; phone LLM and vision engines; a serving mode for
the apps; remote factotum; remote Assistant; Desktop and remote desktops at
login.

## Verification

- Host, in CI, no phone: `profile_home_test.sh` (1.1); extended
  `location_test.sh` checking HDT/HDM/PGRMZ sentences and gpsfs's
  `heading=`/`baroalt=` (2.1); `sensor_test.sh` (2.2); a camera stub through
  vid9p read by `wm/camera`'s reader path (2.3); `tools/devletters.py
  --check`; `tools/verify-dis-build.sh` and `tools/dis-manifest.txt` for any
  new module; `tests/host/logon_unlock_test.sh` and `interface_test.sh`
  still pass with the logon changes.
- Bench, each phone (iPhone 17 Pro, Galaxy A55): first-run account, logon,
  biometric enable and unlock, re-enrolment invalidating it, app update
  keeping the account; CNSA handshake to a CNSA node; each sensor read on the
  phone and through a node's mount; camera feed read by `wm/camera` on a node.
  Results in docs/PHONE-PEER.md.
