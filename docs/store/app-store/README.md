# App Store release pipeline (iOS and iPadOS)

How InferNode goes from this repo to TestFlight and App Store review.
Listing copy and form answers are in [listing.md](listing.md).

## What runs where

| Step | Where | Who |
|---|---|---|
| Build the device slice, SDL3, stage the Inferno root, generate the Xcode project, archive | `build-ios-appstore.sh` on macOS with Xcode 26 | CI (`ios-release.yml`) |
| Check the archive (Info.plist keys, iphoneos platform, privacy manifest, root tree, arm64, no simulator slice) | same script | CI |
| Sign (cloud-managed, team TJ448C32Q3) and upload to App Store Connect | `xcodebuild -exportArchive` with an App Store Connect API key | CI, on an InferNode release tag (`v*`) or a manual run |
| Screenshots (6.9" iPhone, 13" iPad) | `screenshots` job, pushed to the `ios-store-screenshots` branch | CI |
| App record, agreements, declarations, review submission | App Store Connect | Dr Finn (some steps we can prepare) |

Apple has required the iOS 26 SDK (Xcode 26) for uploads since 28 April
2026, and will require the iOS 27 SDK and an iOS 15 minimum from April
2027; the workflow picks the newest Xcode 26 or later on the runner, and
the script refuses an older SDK or a minimum below iOS 15.

## One-time setup (his steps)

1. **App record.** It exists (InferNode, SKU `infernode-ios`, Synectify
   Pte Ltd account, builds of version 0.1 uploaded 19 Nov 2026). Confirm
   in App Store Connect > Apps > InferNode > App Information that its
   bundle ID is `os.infernode.ios`; if it is another, set
   `PRODUCT_BUNDLE_IDENTIFIER` in project.yml to match.
2. **API key.** At appstoreconnect.apple.com, signed in to the Synectify
   Pte Ltd account: Users and Access > Integrations > App Store Connect
   API > Team Keys. The first time, the Account Holder presses
   **Request Access** and accepts the API terms. Then **Generate API
   Key** (the + button), any name, access **Admin** (cloud-managed
   signing needs Admin to create certificates and profiles). Note the
   **Key ID** in the row and the **Issuer ID** above the table, and
   **Download** the `AuthKey_<KEYID>.p8` file: Apple lets you download it
   only once.
3. **Repository secrets.** From a terminal with `gh` signed in as an
   admin of infernode-os/infernode:
   ```sh
   gh secret set APP_STORE_CONNECT_KEY_ID    -R infernode-os/infernode -b <KEYID>
   gh secret set APP_STORE_CONNECT_ISSUER_ID -R infernode-os/infernode -b <ISSUER-ID>
   gh secret set APP_STORE_CONNECT_KEY       -R infernode-os/infernode < ~/Downloads/AuthKey_<KEYID>.p8
   ```
   (or Settings > Secrets and variables > Actions > New repository secret,
   pasting the whole `.p8` text into `APP_STORE_CONNECT_KEY`). Then delete
   the downloaded `.p8` or keep it somewhere safe; anyone with it can act
   on the App Store account.
4. **Agreements.** Business > the Free Apps agreement must be active
   (the Paid Apps agreement only if it will ever cost money).

## Releasing

The iOS app has no tags of its own: it follows InferNode's release tags.
Pushing a release tag such as `v0.12.2` (the same tag that builds the
desktop releases) also archives, signs and uploads the iOS build to
TestFlight. Nothing goes to App Store review from a tag.

The tag's version (less the `v`) becomes CFBundleShortVersionString; the build number is
the UTC time (YYYYMMDDHHMM), the scheme the record's earlier uploads used,
so every upload is higher than the last. Or run
**Actions > iOS (App Store / TestFlight) > Run workflow** with a version, or with none to use the newest release tag.

The build shows in App Store Connect > TestFlight after Apple processes
it (usually under an hour). Internal testers can install it at once;
external testers need a one-time Beta App Review.

## Road to release (Dec 2026)

| # | Step | Who | Status |
|---|---|---|---|
| 1 | Signed archive of 0.12.1 uploaded to TestFlight | Claude (CI) | done 15 Dec: build 202612150738, processed by Apple |
| 2 | Install from TestFlight on a real iPhone and iPad; report what breaks | Dr Finn | after 1 |
| 3 | Decide: voip/location background modes; leave China out (CallKit); AI data consent screen; reviewer login (listing.md, open questions) | Dr Finn | open |
| 4 | Build whatever 3 decides | Claude | after 3 |
| 5 | Listing text, screenshots and review notes into App Store Connect | Claude (with the API key) or Dr Finn by hand | proposed |
| 6 | Declarations: export compliance, age rating, App Privacy, EU DSA trader status | Dr Finn | open |
| 7 | Submit for review, then release (manual or automatic) | Dr Finn | after 2-6 |

## Moving the app to NERV Systems LLC (decided 15 Dec 2026)

Dr Finn chose to publish InferNode from NERV Systems LLC (the US
company, not the Singapore one). Apple only transfers an app between
accounts after it has had a version released on the App Store
([transfer criteria](https://developer.apple.com/help/app-store-connect/transfer-an-app/app-transfer-criteria)),
and the record under Synectify Pte Ltd has never been released, so NERV
enrolls on its own and publishes from its own account. On 15 Dec 2026 we
asked Apple Developer Support (case 102991998866) whether the name
InferNode and the bundle ID `os.infernode.ios` can be freed for NERV;
waiting on their answer.

| # | Step | Who | Status |
|---|---|---|---|
| N1 | Enroll NERV Systems LLC in the Apple Developer Program as an organization ([what Apple asks for](https://developer.apple.com/help/account/membership/program-enrollment/)): legal entity name as D&B lists it, D-U-N-S number, a work email on nervsystems.com, the public nervsystems.com website, Apple Account with two-factor sign-in, 99 USD a year | Dr Finn | open |
| N2 | Apple's answer on freeing the name and bundle ID | Apple | asked 15 Dec |
| N3 | App record under NERV (name InferNode; bundle ID `os.infernode.ios` if freed, otherwise a new one) | Dr Finn, or Claude with a NERV API key | after N1, N2 |
| N4 | New App Store Connect API key on the NERV account; replace the three repository secrets | Dr Finn | after N1 |
| N5 | Set the repository variable `IOS_APPLE_TEAM` to NERV's team ID (the build script reads it; Synectify's team is the fallback), change the bundle ID in project.yml if Apple gives a new one, re-run the upload | Claude | after N3, N4 |
| N7 | macOS signing: a Developer ID Application certificate under NERV, then replace `APPLE_CERTIFICATE_P12`, `APPLE_CERTIFICATE_PASSWORD`, `APPLE_TEAM_ID` (and `APPLE_ID` / `APPLE_APP_PASSWORD` if notarization moves to another Apple Account) used by `release.yml`. Keep the Synectify membership paid until this is done, so desktop releases keep signing | Dr Finn makes the certificate, Claude the rest | after N1 |
| N6 | ANSSI declaration in the name of NERV Systems, LLC (france/), filed at least one month before the app is offered in France | Dr Finn signs and files | draft ready, gaps marked |

Settled 15 Dec 2026: Apple refuses to enroll NERV with the Apple Account
that is Account Holder for Synectify ("Your Apple Account is already
associated with the Account Holder of a membership"). So NERV enrolls
with a new Apple Account on pdf@nervsystems.com, and the existing
account is then invited to the NERV team as Admin, which is enough to
make API keys and manage the app day to day. Also not checked: whether D-U-N-S records
list the company under the exact name NERV will enroll with (Apple's
D-U-N-S lookup tool shows it).

## Submitting for review

In App Store Connect: fill the version page from listing.md, pick the
build, answer the declarations (export compliance, age rating, App
Privacy, DSA trader status), and press **Add for Review**, then
**Submit**. Submitting is his step.

## Running locally

On a Mac with Xcode 26 and xcodegen:

```sh
./build-ios-appstore.sh                    # unsigned archive + checks
ASC_KEY_ID=… ASC_ISSUER_ID=… ASC_KEY_PATH=~/AuthKey.p8 \
  UPLOAD=1 MARKETING_VERSION=0.12.1 ./build-ios-appstore.sh
```
