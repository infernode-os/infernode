#!/bin/sh
#
# macrun.sh - the agent grind's web-research comparison on a Mac with
# the internet and the Claude CLI signed in (the grind's container has
# neither): the research tasks of research.py three ways --
#
#	api      websearch (Brave Search) and webfetch
#	charon   Charon alone: the agent searches through a search engine's pages
#	both     Charon with websearch
#
# then the local site's fifteen tasks with the charon tool. Prints the
# summary; everything is in tmp/agentgrind/mac-*.
#
#	tests/charon/agent/macrun.sh BRAVE_KEY [model]
#
# The key is written to a file only this user reads, given to each run's
# factotum, and removed at the end.  Runs bill the Agent SDK credit of the
# CLI's account.
#
set -e
[ $# -ge 1 ] || { echo "usage: $0 BRAVE_KEY [model]"; exit 1; }
KEY=$1
MODEL=${2:-sonnet}
cd "$(dirname "$0")/../../.."
ROOT=$PWD
case $(uname -m) in arm64) OBJ=arm64;; *) OBJ=amd64;; esac
command -v claude >/dev/null || { echo "the Claude CLI is not on PATH"; exit 1; }

if [ ! -x emu/MacOSX/o.emu ]; then
	echo "== building InferNode (headless)"
	./build-macos-headless.sh
fi
export ROOT PATH="$ROOT/MacOSX/$OBJ/bin:$PATH"
echo "== building dis"
for d in appl appl/mpeg appl/veltro tests; do (cd $d && mk install) > /dev/null; done

echo "== python for the gate and the runner"
[ -x tmp/agentvenv/bin/python ] || python3 -m venv tmp/agentvenv
tmp/agentvenv/bin/pip -q install -r tools/claude-gate/requirements.txt
PY=tmp/agentvenv/bin/python

mkdir -p tmp/agentgrind
K=tmp/agentgrind/brave.key
( umask 077; printf '%s\n' "$KEY" > "$K" )
trap 'rm -f "$K"' EXIT INT TERM

R=tests/charon/agent/run.py
echo "== research: websearch + webfetch"
$PY $R --set research -m $MODEL -t websearch,webfetch --brave $K --tag mac-research-api
echo "== research: Charon alone"
$PY $R --set research -m $MODEL -t charon --tag mac-research-charon
echo "== research: Charon + websearch"
$PY $R --set research -m $MODEL -t charon,websearch --brave $K --tag mac-research-both
echo "== local site: charon tool"
$PY $R -m $MODEL --addr 127.0.0.1 --tag mac-site-charon || true

$PY tests/charon/agent/summary.py mac-research-api mac-research-charon mac-research-both mac-site-charon
