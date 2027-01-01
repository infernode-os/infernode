#!/bin/sh
# The release workflows (.github/workflows/release.yml, ios-release.yml,
# android-release.yml, publish.yml) held to the rules a release rests on,
# over their text, with nothing of GitHub's and no network: the steps'
# own scripts are taken out of the files and run here under bash, as the
# runner runs them, in scratch directories and scratch git repositories.
#
# Nothing an outsider chooses (a ref's name, a manual run's inputs, a
# step's output made from them) is pasted into a script: GitHub puts the
# value of ${{ }} into the script's text before the shell reads it, and a
# tag named v1$(...) ran its command in eight jobs and again in the job
# that signs.  Every step that makes a version refuses a tag that is no
# version and a manual run's input that is none.
#
# A pull request, or a push to a branch that is not master, meets no
# secret in a job that runs the tree's scripts (the App Store Connect key
# was written for both), no checkout leaves the token in .git/config, and
# no job that may write to the repository runs a script of the tree.
#
# A tag run is of a commit on master: each workflow has one step that
# asks, before anything secret, and it is run here on a tag on master, a
# tag on a commit that is not, shallow checkouts of both, and one whose
# history cannot be had.  The jobs with signing or publishing secrets
# name the environment "release".  The Developer ID certificate is
# imported after the last step that runs a script of the tree.  The
# container's :latest and :<major.minor> move forward only.
#
# The release's own test step: its verdict is run on the output of a run
# cut off after its first test file, of a run with a failing test, and of
# a whole passing run.  It passed all three.
#
# And: the verification the release notes give names this workflow at
# this tag, the Imager list is in SHA256SUMS.txt and signed, tarballs are
# root's, a bundle signed with a key that is not the upload key is
# refused, a run that is to upload to the App Store with no key fails,
# screenshots are not pushed with one missing.
#
# No emulator needed.  Skips (77) without python3, bash or git.

ROOT=${ROOT:-$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)}

for c in python3 bash git; do
	if ! command -v $c >/dev/null 2>&1; then
		echo "SKIP: no $c"
		exit 77
	fi
done
WF=${WORKFLOWS:-$ROOT/.github/workflows}
if [ ! -d "$WF" ]; then
	echo "ERROR: $WF not found" >&2
	exit 1
fi
TMPDIR=${TMPDIR:-/tmp}
export TMPDIR
exec python3 "$ROOT/tests/host/release_workflow/check.py" "$WF"
