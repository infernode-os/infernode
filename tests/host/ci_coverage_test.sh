#!/bin/sh
#
# tests/host/ci_coverage_test.sh
#
# Every host test is run by CI, or says why not.  A test no workflow names
# is a test nobody runs: by 2026-12 there were 67, and two had been failing
# for weeks unseen (gateway_dependencies_test, whose pins Dependabot had
# moved, and genrandom_test, of a generator replaced a month before).
#
# A tests/host/*_test.sh or *_test.ps1 passes if its name (without the
# extension) appears in a file under .github/workflows, or is listed in
# tests/host/not-in-ci.txt with a reason.  The list is checked too: a name
# there must be a test that exists, must have a reason, and must not also be
# run by a workflow (then it is in CI and the line is stale).
#
# No emulator needed.
#

set -u
ROOT="${ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}"
cd "$ROOT" || exit 1
LIST=tests/host/not-in-ci.txt
fail=0
no() { echo "FAIL: $1"; fail=1; }

[ -f "$LIST" ] || { echo "FAIL: $LIST is missing"; exit 1; }

# name<TAB or blanks>reason; # comments and blank lines ignored
listed() { grep -Ev '^[[:space:]]*(#|$)' "$LIST" | awk '{print $1}'; }

ran=0 excused=0
for f in tests/host/*_test.sh tests/host/*_test.ps1; do
	[ -f "$f" ] || continue
	b=$(basename "$f"); s=${b%.*}
	if grep -rqwF -- "$s" .github/workflows; then
		ran=$((ran+1))
	elif listed | grep -qxF -- "$s"; then
		excused=$((excused+1))
	else
		no "$b is run by no workflow and not in $LIST: add it to a CI job, or list it with the reason it cannot run there"
	fi
done

grep -Ev '^[[:space:]]*(#|$)' "$LIST" | while read -r name reason; do
	if [ ! -f "tests/host/$name.sh" ] && [ ! -f "tests/host/$name.ps1" ]; then
		echo "FAIL: $LIST names $name, which is not a test in tests/host"; echo x
	elif [ -z "$reason" ]; then
		echo "FAIL: $LIST gives no reason for $name"; echo x
	elif grep -rqwF -- "$name" .github/workflows; then
		echo "FAIL: $name is run by a workflow: take it out of $LIST"; echo x
	fi
done > "${TMPDIR:-/tmp}/ci_coverage.$$"
if grep -q '^FAIL' "${TMPDIR:-/tmp}/ci_coverage.$$"; then grep '^FAIL' "${TMPDIR:-/tmp}/ci_coverage.$$"; fail=1; fi
rm -f "${TMPDIR:-/tmp}/ci_coverage.$$"

[ $fail = 0 ] && echo "PASS: $ran host tests run by CI, $excused listed in $LIST with a reason"
exit $fail
