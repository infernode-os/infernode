#!/bin/sh
#
# pieces_test.sh -- the catalogue of pieces names pieces that exist
#
# docs/PIECES.md is the tree's commands, file servers and modules by the
# job they do, for "Compose before you write" (docs/DESIGN-PRINCIPLES.md):
# an agent that does not know a piece exists writes it again.  It names
# manual pages as name(n).  A page removed or renamed leaves the catalogue
# sending its reader to nothing, so:
#
#   - tools/whatis prints a line for every page, each with a description;
#   - every name(n) in docs/PIECES.md, docs/DESIGN-PRINCIPLES.md and
#     docs/COMPOSITION-CASES.md is a page tools/whatis lists;
#   - every command PIECES.md marks "no page" is still in appl/cmd and
#     still has none (given a page, it is cited as one);
#   - every man page has a NAME section;
#   - every title a section's INDEX lists is a page that is there (the
#     pages of Tk's section 9 and of dialog(2), selectfile(2) and tabs(2)
#     were lost and stayed listed);
#   - every command of appl/cmd has a page, unless tools/whatis lists it
#     as not a piece (a benchmark, a probe, unfinished).
#
# No emulator needed.
#
set -u
ROOT="${ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}"
W="$ROOT/tools/whatis"
P="$ROOT/docs/PIECES.md"
D="$ROOT/docs/DESIGN-PRINCIPLES.md"
[ -x "$W" ] && [ -f "$P" ] || { echo "pieces_test: SKIP (no tools/whatis or docs/PIECES.md)"; exit 77; }

fails=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; fails=$((fails+1)); }

all=$(ROOT="$ROOT" "$W") || { echo "FAIL: tools/whatis did not run"; exit 1; }
n=$(printf '%s\n' "$all" | wc -l)
[ "$n" -gt 300 ] && pass "tools/whatis lists $n pieces" || fail "tools/whatis lists only $n lines"

bad=$(printf '%s\n' "$all" | grep '(no NAME section)')
[ -z "$bad" ] && pass "every page has a NAME section" || fail "pages with no NAME section: $(echo $bad)"

lost=$(cd "$ROOT/man" && for i in */INDEX; do
	awk -v s="${i%/INDEX}" 'NF == 2 { print s "/" $1, s "/" $2 }' "$i"
done | while read -r title page; do [ -f "$page" ] || echo "$title"; done)
[ -z "$lost" ] && pass "every title in a section's INDEX has its page" ||
	fail "INDEX lists titles with no page: $(echo $lost)"

# every command of appl/cmd has a page, or is on whatis's list of
# programs that are not pieces: a command with no page is not found by
# anyone working down "Compose before you write", and is written again
nopage=$(printf '%s\n' "$all" | grep 'no manual page' | cut -f1)
[ -z "$nopage" ] && pass "every command in appl/cmd has a manual page" ||
	fail "commands with no manual page (write man/1/NAME): $(echo $nopage)"

pages=$(printf '%s\n' "$all" | cut -f1)
for doc in "$P" "$D" "$ROOT/docs/COMPOSITION-CASES.md"; do
	missing=
	for ref in $(grep -o '[a-z0-9][a-z0-9-]*([1-9])' "$doc" | sort -u); do
		printf '%s\n' "$pages" | grep -qxF -- "$ref" || missing="$missing $ref"
	done
	[ -z "$missing" ] && pass "${doc##*/}: every page named exists" ||
		fail "${doc##*/} names pages that do not exist:$missing"
done

# "`cmd` (*no page*" : still a command, still without a page
for c in $(grep -o '`[a-z0-9]*` (\*no page\*' "$P" | sed 's/`\([a-z0-9]*\)`.*/\1/' | sort -u); do
	if [ ! -f "$ROOT/appl/cmd/$c.b" ]; then
		fail "PIECES.md: $c is not in appl/cmd"
	elif printf '%s\n' "$all" | grep -q "^$c(-)"; then
		pass "$c: in appl/cmd, no page, as PIECES.md says"
	else
		fail "PIECES.md says $c has no page, and it has one: cite it"
	fi
done

[ "$fails" -eq 0 ] && { echo "pieces_test: all passed"; exit 0; }
echo "pieces_test: $fails failed"; exit 1
