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
