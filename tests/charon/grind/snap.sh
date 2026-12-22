#!/bin/sh
# snap.sh: before fullrun.sh, keep a copy of every changed source (git
# diff against HEAD) in tmp/grind/gate, so that gate.sh can show what is
# committed is what was gated.
. "$(dirname "$0")/env.sh"
rm -rf "$G/gate"
git diff --name-only HEAD | while read f; do
	mkdir -p "$G/gate/$(dirname "$f")"
	cp "$f" "$G/gate/$f"
done
(cd "$G/gate" 2>/dev/null && find . -type f)
