# env.sh: sourced by the other scripts.  ROOT is the tree this file is in;
# the native tools are put on PATH; G is the scratch directory for runs
# (tmp/grind, not tracked); W, if not set, is the WPT checkout tools/ref/wpt-fetch.sh made.
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
case $(uname -m) in
aarch64|arm64) OBJTYPE=arm64;;
*) OBJTYPE=amd64;;
esac
case $(uname) in
Darwin) SYSHOST=MacOSX;;
*) SYSHOST=Linux;;
esac
export ROOT PATH="$ROOT/$SYSHOST/$OBJTYPE/bin:$PATH" SDL_VIDEODRIVER=dummy
G=$ROOT/tmp/grind
W=${W:-$ROOT/tmp/wptsrc}
mkdir -p "$G"
cd "$ROOT"
