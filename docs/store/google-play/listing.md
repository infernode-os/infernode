# Google Play listing — InferNode

Draft store-listing copy and submission notes. Review/edit before entering into
the Play Console. Character limits are Play's hard maximums.

---

## Restricted permissions and Play Console declarations (Dec 2026)

The release build ships texting, location, the camera and InfernodeService
(serving while the phone is locked). Each needs a declaration under
Play Console > App content before Google reviews an update:

- **SMS and Call Log** (`SEND_SMS`, `RECEIVE_SMS`, `READ_SMS`): core
  functionality **Default Assistant handler**. The app shows its disclosure
  (`InfernodeDisclosure`), asks to become the digital assistant app
  (`InfernodeAssistantRole`), and only then asks for the SMS permissions;
  every send and receive checks that the role is still held.
- **Foreground service**: camera = background camera streaming; location =
  user-initiated location sharing; special use = other, with the
  description below. Each needs a demo video link.
- **Location permissions**: foreground only (no background location).

Special-use description entered in the Console:

> InferNode is a node of a distributed operating system. When the user starts
> InferNode, other machines the user has authorised connect to the phone over
> the network and use its resources (files, clock, cellular connection, and,
> when the user has granted them, camera and location). The foreground service
> keeps those user-started sessions alive while the screen is locked, and
> shows an ongoing "InferNode running" notification the whole time. It runs
> only while the user has InferNode open and stops when the user closes
> InferNode. The work cannot be paused or restarted: a remote session is a
> live network connection, and when Android suspends a locked phone's
> background network the connection drops and the remote program fails
> mid-task. No other foreground service type covers serving an
> operating-system node to the user's own machines.

Demo video (one video can serve every field): open InferNode on a fresh
install, show the disclosure and tap Continue, accept "make InferNode your
digital assistant", allow SMS, location and camera, have the agent send a
text, then lock the phone while another machine reads the camera or
location, showing the "InferNode running" notification.

---

## Title (≤30 chars)

InferNode

## Short description (≤80 chars)

Inferno OS for the AI age: a namespace agent environment for your phone.

## Full description (≤4000 chars)

InferNode is a 64-bit build of the Inferno® distributed operating system —
originally developed at Bell Labs — packaged to run as an app on your device.

It is a self-contained computing environment, not a thin client. The whole
runtime lives on your phone: a graphical shell (Lucia), a concurrent
programming runtime (Dis), and a namespace model in which everything —
devices, services, even remote machines — is a file you can mount and compose.

Highlights:

• Namespace-based agent environment. The Veltro agent operates over a 9P
  filesystem interface, so its tools and capabilities are mountable files you
  can inspect and control.

• Bring your own model. Connect the agent to a language-model endpoint you
  choose — a server on your own network, or a third-party API you configure.
  Your keys are stored in an on-device encrypted keyring, optionally unlocked
  with biometrics.

• 9P networking. Mount remote InferNode services over your LAN or VPN and treat
  them as local files.

• Voice and telephony features. Optional microphone, dialing, and (on supported
  distributions) messaging integration, each gated behind a permission you
  grant explicitly.

• Private by design. There is no advertising, no third-party analytics, and no
  developer-operated server collecting your data. Everything runs locally except
  the endpoints you point it at.

InferNode is aimed at developers, operators, and the technically curious. It
assumes familiarity with command-line and operating-system concepts.

Inferno® is a trademark of Vita Nuova®. InferNode is an independent build and
is not affiliated with or endorsed by the trademark owner.

## Category

Tools

## Tags / keywords (guidance)

operating system, developer tools, agent, terminal, 9P, Inferno

## Contact

- Support: https://github.com/infernode-os/infernode/issues
- Privacy policy URL: https://infernode.io/privacy/
- Support URL: https://infernode.io/support/

---

## Content rating (IARC questionnaire)

You complete this in the Console. The app has no violent/sexual/gambling
content; the honest answers point to an "Everyone / PEGI 3" outcome. Note: the
app does provide unrestricted user-controlled computing and network access —
answer the "user-generated content / unrestricted internet" items truthfully.

## Data safety form (guidance — you submit the final answers)

Play's Data Safety form asks what data is *collected* (sent off the device) and
*shared*. InferNode itself operates no collection backend, but data you direct
to a configured model endpoint counts as collected/shared **by the app** for
form purposes. Suggested answers (SMS, location and camera ship in the Play build, see
above):

- **Does your app collect or share user data?** Yes (conditionally — only data
  the user sends to a model endpoint they configure).
- **Messages (SMS) / audio / app activity** sent to a configured model endpoint:
  mark as collected, purpose "App functionality", transmitted off-device,
  not sold, optionally encrypted in transit (depends on the endpoint).
- **Location, photos/videos (camera)**: shared only with machines the user
  authorises; declare as shared for app functionality if the form asks.
- **No** advertising or third-party analytics data types.
- **Data is not used for tracking** across apps/sites.

Be conservative and accurate; mismatches between this form and observed
behavior are a common rejection cause.
