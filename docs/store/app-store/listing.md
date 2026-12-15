# App Store listing — InferNode (iOS and iPadOS)

Draft copy and form answers for App Store Connect. The text is ours to
edit; every answer marked **his declaration** is Dr Finn's to give, and
every item under **Open questions** needs his decision before review.
Limits are Apple's maximums. Facts below were checked against the code
on master (5efa994a4, 13 Dec 2026); anything not checked says so.

---

## App record

| Field | Value |
|---|---|
| Name (≤30) | InferNode |
| Bundle ID | os.infernode.ios (team TJ448C32Q3) |
| SKU | infernode-ios |
| Primary language | English (U.S.) |
| Primary category | Developer Tools |
| Secondary category | Utilities |
| Platforms | iPhone and iPad (universal); iOS 15.0 or later |
| Price | Free (his decision; no in-app purchases in the build) |

The record exists. App Store Connect mail of 19 Nov 2026 shows an iOS app
named InferNode, SKU infernode-ios, under the Synectify Pte Ltd account
(team TJ448C32Q3, the team project.yml signs with), with several version
0.1 builds uploaded and processed that day. Not confirmed from the mail:
that the record's bundle ID is os.infernode.ios.

What Apple said about those builds, and where this branch stands:

| Apple's note (19 Nov 2026) | This branch |
|---|---|
| ITMS-90683: missing NSCameraUsageDescription | Present in Info.plist on master and here |
| ITMS-90683: missing NSBluetoothAlwaysUsageDescription (SDL3 links CoreBluetooth) | Added; the archive check requires it |
| ITMS-90068: targets iOS 14.0; iOS 15.0 required from April 2027 | Raised to 15.0; the archive check refuses lower |
| ITMS-90725: built with the iOS 26.2 SDK; iOS 27 SDK required from April 2027 | CI picks the newest Xcode 26 or later on the runner |

Build numbers: those uploads used timestamps (YYYYMMDDHHMM) under version
0.1, and App Store Connect needs each new build of a version numbered
above the last, so the pipeline keeps that scheme (UTC).

## Subtitle (≤30)

Inferno OS with an agent shell

## Promotional text (≤170)

A complete Inferno operating system on your iPhone and iPad: a graphical
shell, the Dis runtime, 9P networking and an AI agent that works through
files you can see.

## Description (≤4000)

InferNode is a 64-bit build of the Inferno® distributed operating system,
originally developed at Bell Labs, packaged as an app for iPhone and iPad.

It is a self-contained computing environment, not a remote client. The whole
system runs on your device: a graphical shell (Lucia), the Dis virtual
machine, and the namespace model in which everything (devices, services,
other machines) is a file you can mount and combine.

What you can do with it:

• Work in a real operating system. A shell, an editor, the Limbo compiler
and the standard Inferno tools, with their source on the device to read,
change and rebuild.

• Use an agent you can see into. The Veltro agent works through a 9P file
interface, so every tool it can use is a file you can inspect, restrict
or remove.

• Bring your own model. Point the agent at a language-model service you
choose: a server on your own network, or a provider whose address and key
you enter. Keys stay in an encrypted keyring on the device and can be
locked behind Face ID or Touch ID.

• Mount other machines. Connect to InferNode and Plan 9 services on your
network or VPN and use them as local files. Other machines you authorise
can use this device's files, clock, camera and location the same way,
each only after you grant the permission.

• Phone features, on your terms. Optional microphone, dialling and
message-composing through the system sheets, each behind its own
permission.

Private by design: no advertising, no analytics, no account with us and no
server of ours. Nothing leaves the device except to the services you
configure.

InferNode is for developers, operators and the technically curious, and
assumes you are comfortable with command lines and operating-system ideas.

Inferno® is a trademark of Vita Nuova®. InferNode is an independent build and
is not affiliated with or endorsed by the trademark owner.

## Keywords (≤100, comma separated, no spaces needed)

inferno,plan9,9p,operating system,shell,terminal,limbo,agent,llm,developer,unix

## URLs

| Field | Value |
|---|---|
| Support URL | https://infernode.io/support/ |
| Marketing URL | https://infernode.io/ |
| Privacy Policy URL | https://infernode.io/privacy/ |

Both infernode.io pages are the same ones the Google Play listing uses
(docs/store/privacy.html, support.html). Not checked here: that they are
live at those addresses today.

## Copyright

© 2026 NERV Systems (confirm the legal entity name he wants shown)

---

## Screenshots

Apple needs one set for the 6.9-inch iPhone (1320×2868 or 1290×2796) and
one for the 13-inch iPad (2064×2752 or 2048×2732); smaller sizes scale
from these. The `screenshots` job in `.github/workflows/ios-release.yml`
takes them on the simulator and pushes them to the
`ios-store-screenshots` branch: first launch (login screen), the Lucia
desktop, and the desktop in dark mode. Choose 3 to 10 per device.

App preview video: optional. Not needed for review unless Apple asks.

---

## Age rating (his declaration)

Apple's 2025 questionnaire. Suggested honest answers from what the app is:

| Question | Answer |
|---|---|
| Violence, sexual content, profanity, horror, drugs, gambling, contests | None |
| Medical or treatment information | No |
| Unrestricted web access | **Yes**: the user can reach any network service and the agent can fetch arbitrary content |
| User-generated content / messaging between users | Messages leave only through the system Messages sheet; no in-app social features. Answer No unless he sees it otherwise |
| Parental controls / age assurance in the app | No |

Unrestricted web access usually leads to an 18+ rating under the 2025
scheme (previously 17+). That suits the audience; he confirms.

## App Privacy ("nutrition label") — his declaration

From the code and docs/store/PRIVACY.md: the app has no analytics, ads,
tracking SDKs or developer server. Apple counts data as **collected** when
it leaves the device to the developer *or a third party the app sends it
to*. Data the user chooses to send to a model provider they configured is
the grey area:

- Strict reading (safest for review, our suggestion): declare **User
  Content → Other User Content**, *not linked to identity*, *not used for
  tracking*, purpose **App Functionality**, collected only when the user
  configures a third-party model service.
- Narrow reading: "Data Not Collected", since the developer receives
  nothing and the user picks the endpoint. Apple has rejected AI apps on
  5.1.2(i) with this answer.

Tracking: No. `PrivacyInfo.xcprivacy` declares no tracking and one
required-reason API (file timestamps; reasons DDA9.1, C617.1, 3B52.1).

## Export compliance (encryption) — his declaration

Facts: the app implements its own standard cryptography in `libsec`
(AES and AES-GCM, ChaCha20-Poly1305, RSA, DSA, elliptic curves, ML-KEM,
ML-DSA, SHA-2) for TLS, 9P authentication (dp9ik) and the keyring, in
addition to iOS's own. The full source is public (MIT licence) on GitHub.

All of it is published standards (NIST, IETF), none proprietary. The
dp9ik login uses SPAKE2 (RFC 9382) over Ed448 (RFC 8032) with Elligator 2
(RFC 9380); RC4 and MD5 are old but standard.

How to answer in App Store Connect (TestFlight > build > Manage):
1. Type of encryption algorithms → **Standard encryption algorithms
   instead of, or in addition to, using or accessing the encryption
   within Apple's operating system.**
2. Available on the App Store in France? → **No** needs no documents, but
   France must then be left out of the app's availability. **Yes** needs
   the French encryption declaration (ANSSI) uploaded first.
3. US: standard algorithms need no CCATS upload (Apple's table). US law
   may still call for an annual self-classification report to BIS for
   mass-market encryption; check whether InferNode's public source takes
   it outside that (EAR 734.3(b)(3), 742.15(b)).

We left `ITSAppUsesNonExemptEncryption` **out** of Info.plist so nothing
is declared for him.

## EU Digital Services Act trader status — his declaration

Required to distribute in the EU. A company account (NERV Systems) is a
trader; Apple then shows its address, phone and email on the EU listing.

---

## App Review information

Sign-in: InferNode opens on a local login screen (the Inferno keyring,
not an online account). Review needs a way past it. Options, his choice:
(a) give the reviewer a demo user and password in the review notes;
(b) ship a "Continue without login" path (the code already has
`--no-logon`, used by CI via `INFERNODE_SKIPLOGON=1`).

Contact: his name, phone and email (his to enter).

### Notes for the reviewer (draft, ≤4000)

InferNode is a port of the Inferno operating system (Bell Labs, open
source) for developers. Everything runs on the device; there is no
account with us and no server of ours.

To start: [login instructions per the choice above]. The desktop (Lucia)
opens. The agent pane needs a language-model endpoint the user supplies;
without one, the rest of the system works normally. [If he provides a
test key or endpoint, describe it here.]

Executable code (Guideline 2.5.2): the app runs Inferno's Dis bytecode
in an interpreter only (no JIT, no writable executable memory). Programs
are written in Limbo and compiled on the device, like Swift Playgrounds
or Pythonista; the full source of the system is included in the app and
can be viewed and edited by the user. No code is downloaded to change
the app's features.

Background modes: [to be written once he decides, see below].

Permissions: each permission (camera, microphone, location, contacts,
local network, motion, Face ID) is asked for only when a feature that
uses it is first opened, with the purpose string shown.

---

## Open questions for review (his decisions)

1. **Background modes.** Info.plist declares `audio`, `voip` and
   `location`. Commit f49361dd2 uses location updates to keep InferNode
   serving while the phone is locked. Apple's 2.5.4 allows each mode only
   for its stated purpose, and `voip` without PushKit/CallKit calling is
   a common rejection. Options: (a) remove `voip` and `location`, keep
   `audio` only if the agent plays audio in the background, and accept
   that serving stops when locked; (b) keep them and explain them in the
   notes, accepting a likely first rejection; (c) ship v1 with no
   background modes and add them later.
2. **CallKit.** The app uses CXCallObserver (to report call state to the
   agent). Apple does not allow CallKit apps in the China storefront, so
   China mainland must be left out of the availability list, or the
   observer removed.
3. **AI data disclosure (5.1.2(i)).** Apple requires the app to say
   which data goes to a third-party AI and get the user's permission
   first. The agent sends prompts to the endpoint the user configures.
   Is there already an in-app disclosure (Android has
   `InfernodeDisclosure`)? If not, a one-time consent screen before the
   first agent request is the fix.
4. **Reviewer access** to the login screen and to a working model, as above.
5. **Minimum functionality (4.2) and 2.5.2.** Low risk with the notes
   above, listed so it isn't a surprise.
6. **Price and availability**: free, which countries.
