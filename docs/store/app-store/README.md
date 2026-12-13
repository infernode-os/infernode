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
2026; the workflow picks the newest Xcode 26 on the runner and the script
refuses an older SDK.

## One-time setup (his steps)

1. **App record.** In App Store Connect > Apps, create (or confirm) the
   app: iOS, name InferNode, bundle ID `os.infernode.ios`, SKU
   `infernode-ios`. If the bundle ID isn't registered yet, the first
   signed CI build registers it (cloud signing with an Admin key does).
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
the commit count, so every upload is higher than the last. Or run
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
  UPLOAD=1 MARKETING_VERSION=0.1.0 ./build-ios-appstore.sh
```
