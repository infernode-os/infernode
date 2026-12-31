#!/bin/sh
#
# test262-fetch.sh DIR - test262 (the JavaScript language's own test
# suite) at the commit tools/ref/test262-commit names, into DIR.  Fetched
# by its hash, which git checks every object against: the pin is the check.
#
set -eu
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
DIR=${1:?usage: test262-fetch.sh DIR}
URL=${TEST262_URL:-https://github.com/tc39/test262.git}
SHA=$(tr -d ' \n' < "$ROOT/tools/ref/test262-commit")
case "$SHA" in
*[!0-9a-f]*|"") echo "test262-fetch: tools/ref/test262-commit is not a commit hash" >&2; exit 1 ;;
esac
[ ${#SHA} -eq 40 ] || { echo "test262-fetch: tools/ref/test262-commit is not a whole commit hash" >&2; exit 1; }
mkdir -p "$DIR"
cd "$DIR"
[ -d .git ] || git init -q
if [ "$(git rev-parse -q --verify HEAD 2>/dev/null || true)" != "$SHA" ]; then
	git fetch -q --depth 1 "$URL" "$SHA"
	git -c advice.detachedHead=false checkout -q "$SHA"
fi
[ "$(git rev-parse HEAD)" = "$SHA" ] || { echo "test262-fetch: checked out $(git rev-parse HEAD), not $SHA" >&2; exit 1; }
echo "test262 $SHA in $DIR"
