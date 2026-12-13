# App Store release pipeline (iOS and iPadOS)

How InferNode goes from this repo to TestFlight and App Store review.
Listing copy and form answers are in [listing.md](listing.md).

## What runs where

| Step | Where | Who |
|---|---|---|
| Build the device slice, SDL3, stage the Inferno root, generate the Xcode project, archive | `build-ios-appstore.sh` on macOS with Xcode 26 | CI (`ios-release.yml`) |
| Check the archive (Info.plist keys, iphoneos platform, privacy manifest, root tree, arm64, no simulator slice) | same script | CI |
| Sign (cloud-managed, team TJ448C32Q3) and upload to App Store Connect | `xcodebuild -exportArchive` with an App Store Connect API key | CI, on an `ios-v*` tag or a manual run |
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
2. **API key.** Users and Access > Integrations > App Store Connect API >
   Team Keys > Generate, access **Admin** (cloud-managed signing needs
   Admin to create certificates and profiles). Download the `.p8` once.
3. **Repository secrets** (infernode-os/infernode > Settings > Secrets
   and variables > Actions):
   - `APP_STORE_CONNECT_KEY_ID`: the key's ID
   - `APP_STORE_CONNECT_ISSUER_ID`: the issuer ID shown above the keys
   - `APP_STORE_CONNECT_KEY`: the whole text of the `.p8` file
4. **Agreements.** Business > the Free Apps agreement must be active
   (the Paid Apps agreement only if it will ever cost money).

## Releasing

```sh
git tag ios-v0.1.0 && git push origin ios-v0.1.0
```

The tag's version becomes CFBundleShortVersionString; the build number is
the UTC time (YYYYMMDDHHMM), the scheme the record's earlier uploads used,
so every upload is higher than the last. Or run
**Actions > iOS (App Store / TestFlight) > Run workflow** with a version.

The build shows in App Store Connect > TestFlight after Apple processes
it (usually under an hour). Internal testers can install it at once;
external testers need a one-time Beta App Review.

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
  UPLOAD=1 MARKETING_VERSION=0.1 ./build-ios-appstore.sh
```
