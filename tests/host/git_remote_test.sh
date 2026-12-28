#!/bin/sh
#
# git_remote_test.sh -- the git commands (cmd/git, git(1)) against the
# host's git: tests/host/git_remote/serve.py serves a repository of its
# making over HTTP on the loopback, as a git server does, through
# "git upload-pack" and "git receive-pack".
#
#   - clone of a repository of 60 commits whose packs hold deltas of
#     deltas, branches with a slash, annotated and light tags: the host's
#     "git fsck --strict" finds nothing wrong in it, its work tree, HEAD,
#     branches and tags are the server's;
#   - fetch when there is nothing new, and of new commits; pull brings the
#     files, one removed there going from the work tree; into a clone of
#     one branch too;
#   - a commit pushed is the server's branch, and the server's fsck is clean;
#   - a push of a branch the server has moved on from is refused, the
#     server's as it was; after a merge is not possible here (three-way)
#     nothing is changed; a push with nothing new says so;
#   - a repository with nothing in it is cloned, committed to and pushed;
#   - a clone where there is a repository already is refused, that one as
#     it was.
#
# Skips where the host has no git.
#
set -eu

D=$(cd "$(dirname "$0")" && pwd)
ROOT=${ROOT:-$(cd "$D/../.." && pwd)}
command -v git >/dev/null 2>&1 || { echo "SKIP: no git on the host"; exit 77; }
if [ -z "${EMU:-}" ]; then
	case "$(uname -s)" in
	Darwin) EMU="$ROOT/emu/MacOSX/o.emu" ;;
	*) EMU="$ROOT/emu/Linux/o.emu" ;;
	esac
fi
[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
[ -f "$ROOT/dis/cmd/git/clone.dis" ] || { echo "SKIP: dis/cmd/git not built"; exit 77; }

mkdir -p "$ROOT/tmp"
exec python3 "$D/git_remote/serve.py" "$ROOT" "$EMU"
