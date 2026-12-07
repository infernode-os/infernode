# Releasing InferNode

A release is a tag. `.github/workflows/release.yml` runs on a `v*` tag,
builds and tests every package, signs them and makes a **draft** GitHub
release; a person checks the draft and publishes it. The version comes
from the tag (it is stamped into `include/version.h` at build time), so
there is no version to bump in the tree.

## 1. Before the tag

- **master's CI is green**, `verify-dis-build` included (it runs with
  `-s`: a module built and not in `tools/dis-manifest.txt` fails).
  Known open as of 2026-12: Windows' test suite ends now and then in
  `panic: alloc:D2B`, a Dis heap block freed twice (both frees in
  `destroy()`, `libinterp/heap.c`), after whichever test happens to be
  running (#1364); it does not happen under `tools/sanemu` on Linux. A
  Windows package from a run that hit it says nothing about the package;
  the bug itself is a release blocker until it is understood.
- **A dry run of the release.** Run `release.yml` by hand
  (`workflow_dispatch`) on master. It builds every package (Linux,
  macOS, Windows, the Raspberry Pi cards), runs their checks (the
  ring-fence, `release-scrub.sh`, the Windows clean-host and root-path
  tests, `piromcheck.py` and `piimage_boot_test.sh` on each card) and
  stops before publishing. It uses macOS and Windows runners, so it
  costs Actions minutes; it is the only check of the packages before a
  tag.
- **The bench pass** on the boards:
  [HARDWARE-REGRESSION.md](HARDWARE-REGRESSION.md) "Before a release",
  and its table of changes since the last release. The Pi 5 has no CI
  boot: the bench is all that checks it. Move anything still open to
  that document's "Open on hardware".
- **CHANGELOG.md:** the `[Unreleased]` section begins with Highlights
  and, where behaviour changes under users, Upgrading. Rename it
  `## [X.Y.Z] - YYYY-MM-DD` and start a new empty `## [Unreleased]`
  above it, in the commit that is tagged.

## 2. Tag

```sh
git checkout master; git pull
git tag -a vX.Y.Z -m 'InferNode X.Y.Z'
git push origin vX.Y.Z
```

`release.yml` then builds the packages again from the tag, makes the
SBOM, `SHA256SUMS.txt`, a Sigstore bundle (`.sigstore`) for each file,
SLSA provenance, and `os_list_infernode.json` (Raspberry Pi Imager's
entry, from `tools/mkimagerjson.py`), and opens the draft.

## 3. Check the draft, then publish

- Every package in the body's tables is attached, with its `.sigstore`,
  and `SHA256SUMS.txt`, the SBOM and `os_list_infernode.json` are there.
- Spot-check one download: `sha256sum -c SHA256SUMS.txt --ignore-missing`
  and `cosign verify-blob --bundle FILE.sigstore ... FILE`.
- Put the CHANGELOG's Highlights and Upgrading above the generated
  notes in the body.
- Publish. Raspberry Pi Imager reads
  `releases/latest/download/os_list_infernode.json`, which follows the
  latest *published* release, so the Imager listing moves only now
  (`docs/store/rpi-imager/`).

## 4. After

- Download one card image from the published release and boot it on a
  board (the first-boot row of HARDWARE-REGRESSION.md).
- The phone apps are not in the GitHub release: they go through their
  stores (`docs/store/google-play/READINESS.md`, `docs/IOS.md`).
