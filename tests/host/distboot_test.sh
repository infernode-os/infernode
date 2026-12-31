#!/bin/sh
#
# tests/host/distboot_test.sh
#
# A machine's own copies of the system tree (dist(8), lib/sh/distboot,
# docs/UPDATES.md): a release put into a running machine, and the copy to
# fall back to.  The releases are copies of the built /dis and /lib (each with a
# file distmark and a tests/distmod.dis that answers with its number)
# archived into a real ventisrv; each boot is an emulator of its own on
# one state directory, as a machine's restarts are.
#  F  a machine that has not asked: the tree shipped, nothing made
#  S  the first start: the tree shipped copied, and /dis is the copy,
#     read-only, nothing bound over its core; one that cannot be put over
#     /dis said, and the application's own tree run
#  P  the login profile itself (sh -l), as every session has it: a release
#     tried is good once the profile is through, a second login shell of
#     the machine changes nothing, and the name server is the release's
#  L  releases 1 and 2 installed while it runs (tests/dist/live.sh): what
#     is bound over /dis stays (the core, an agent's two tools, Acme's
#     commands); the next load of a module is the new one, by its name and
#     through a bind of the old; one already loaded goes on; an open file
#     is the old one; a patched piece is the core's; a file the release
#     has dropped is gone; a release without a piece of the core is not
#     installed; a release bound by one process for itself is seen by it
#     alone, with no install
#  M  a machine with things of its own in the /lib it was shipped with:
#     names, a dictionary, speech models, a composition stay in sight and
#     are not copied; a certificate put there goes, and is said
#  B  release 2 does not finish booting, three times: the last release
#     that did is booted, said, and release 2 not installed again
#  D  a file added to the new copy, or both copies damaged: said, and
#     the other copy, or the tree shipped again
#  C  the same as L on a FAT card, as a board has it (dossrv(4))
#  N  a file system where a file cannot be put in another's place under what
#     is bound from it (gefs): installed for the next restart, and booted
#     then, the release before it kept to fall back to; and a card with no
#     room for a second copy
#  R  a tree that cannot be read whole: not installed
#  K P L F  killed at random moments, the power gone, a release the
#     installer's own commands cannot run from, the disk full: dist_cuts.py
# The core is over /dis in every boot.
#
# An argument runs one mode alone (1 or 0).  Skips (exit 77) when there
# is no emulator or compiler.
#
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
LIMBO=$(command -v limbo)
[ -n "$LIMBO" ] || LIMBO=$(ls "$ROOT/$EMUHOST"/*/bin/limbo 2>/dev/null | head -1)
[ -x "$LIMBO" ] || { echo "SKIP: no native limbo (on PATH or under $ROOT/$EMUHOST)"; exit 77; }

rc=0
more=$(sed -n 's/^\([a-z]*\)$/\1/p' "$ROOT/lib/dist/parts" | grep -vE '^(dis|lib|mnt)$')	# dist_parts_test.sh has mnt
for c in ${1:-1 0}; do
	S=$ROOT/tmp/distboot$c
	I=/tmp/distboot$c
	D="'#U*$S/st'"	# by the device's own name (dist(8))
	rm -rf "$S"
	mkdir -p "$S/st"
	aes=lib/crypt/suite/aes-256-gcm-sha384.dis
	for r in 1 2 3; do
		mkdir -p "$S/rel$r"
		for d in dis lib $more; do cp -r "$ROOT/$d" "$S/rel$r/$d"; done
		echo "lib$r" > "$S/rel$r/lib/distlib"; echo "echo note$r" > "$S/rel$r/lib/sh/distnote"
		rm -f "$S/rel$r/dis/xenith/render/.gitkeep"	# as a card's tree is
		echo "release$r" > "$S/rel$r/dis/distmark"
		sed "s/return 0/return $r/" "$ROOT/tests/distmod.b" > "$S/distmod.b"
		"$LIMBO" -I"$ROOT/tests" -o "$S/rel$r/dis/tests/distmod.dis" "$S/distmod.b" || { echo "FAIL: distmod does not compile"; exit 1; }
	done
	echo gone > "$S/rel1/dis/gone.dis"; echo gone > "$S/rel1/lib/certs/gone.pem"
	printf patched >> "$S/rel2/dis/$aes"
	mv "$S/rel3/dis/$aes" "$S/rel3/dis/lib/crypt/suite/renamed.dis"
	size=$(($(wc -c < "$S/rel1/dis/$aes")))	# macOS's wc pads it

	emu() {	# shell command
		with_timeout 240 "$EMU" -c$c -r"$ROOT" /dis/sh.dis -c "$1; echo halt > /dev/sysctl" 2>&1 < /dev/null
	}
	check() {	# label, pattern
		if echo "$out" | grep -qE "$2"; then echo "PASS: -c$c: $1"; else echo "FAIL: -c$c: $1"; echo "$out" | grep -vE 'fsqid' | tail -12; rc=1; fi
	}
	core() {
		check "$1: nothing bound over the core" '^core-binds 0$'
		check "$1: one suite, one group" '^suites aes-256-gcm-sha384.dis groups secp384r1mlkem1024.dis$'
		check "$1: its suite whole" '^piece whole$'
	}

	out=$(emu "sh /tests/dist/setup.sh $I 170$((c+3))")
	for r in 1 2 3; do
		grep -qE '^vac:[0-9a-f]{96}$' "$S/score$r" || { echo "FAIL: -c$c: setting up the releases:"; echo "$out" | tail -5; exit 1; }
	done

	out=$(emu "sh /tests/dist/boot.sh $D done")
	check "F: the tree shipped" '^mark$'
	if [ -z "$(ls "$S/st")" ]; then echo "PASS: -c$c: F: nothing made"; else echo "FAIL: -c$c: F: made $(ls "$S/st")"; rc=1; fi
	core F

	touch "$S/st/on"
	out=$(emu "sh /tests/dist/boot.sh $D done")
	check "S: running the copy of the tree shipped" '^running a shipped$'
	check "S: a copy to fall back to made as the boot ends" '^good b shipped$'
	check "S: a program loaded from it runs" '^date-ran [1-9]'
	if [ -e "$S/st/a/dis/scribble" ] || [ -e "$ROOT/dis/scribble" ]; then rm -f "$ROOT/dis/scribble"; echo "FAIL: -c$c: S: /dis can be written"; rc=1; else echo "PASS: -c$c: S: /dis is read-only"; fi
	core S

	# a directory with nothing in it is part of a release (the core's proto,
	# which legacy(2) binds on)
	if [ -d "$S/st/a/dis/lib/crypt/proto" ] && [ -d "$S/st/b/dis/lib/crypt/proto" ]; then echo "PASS: -c$c: S: an empty directory copied"; else echo "FAIL: -c$c: S: an empty directory not copied"; rc=1; fi
	out=$(emu "load std; bind /dis/echo.dis /dis/post.dis; sh /tests/dist/boot.sh $D done")
	check "S: a copy that cannot be put over /dis: said" 'copy a cannot be put over /dis and /lib: the tree of this application runs'
	check "S: the application's own tree instead" '^mark$'
	check "S: and nothing said to be running" '^running the tree shipped$'
	rm -f "$ROOT/dis/scribble"	# boot.sh tries to write: there /dis is the tree itself

	mkdir -p "$S/home/.infernode/usr/inferno/dist"; touch "$S/home/.infernode/usr/inferno/dist/on"
	login() {	# shell command: a login shell's; its services go on, so halted
		out=$(HOME="$S/home" with_timeout 100 "$EMU" -c$c -r"$ROOT" /dis/sh.dis -l -c "$1; echo halt > /dev/sysctl" 2>&1 < /dev/null)
	}
	login "run /lib/sh/distboot status; run /lib/sh/distboot install $I/rel1 1"
	check "P: a login runs the copy of the tree shipped" '^running a shipped$'
	check "P: and marks it good" '^good a shipped$'
	echo mine > "$S/home/.infernode/lib/veltro/meta.txt"
	echo k > "$S/home/.infernode/lib/keyring/k"
	login "echo keys \`{ls /lib/keyring}; echo prompt \`{cat /lib/veltro/meta.txt}; echo lib \`{cat /lib/distlib}; echo mark \`{cat /dis/distmark}; sh -l -c {run /lib/sh/distboot status; echo mounts \`{ns | grep ' ''?/dis''?$' | wc -l}}"
	check "P: the release installed, live" '^mark release1$'
	check "P: good once the profile was through, a second login changing nothing" '^good a 1$'
	check "P: the user's own prompt over the release's /lib" '^prompt mine$'
	check "P: and the user's keys, which the release has a place for" '^keys .*/lib/keyring/k'
	check "P: beside what the release has" '^lib lib1$'
	check "P: put over /dis once" '^mounts 1$'
	if echo "$out" | grep -q 'is over it'; then echo "FAIL: -c$c: P: a prompt taken for a rule"; rc=1; fi
	mkdir -p "$S/home/.infernode/lib/veltro/nsaudit/rules"
	login "echo in"
	check "P: rules of the user's own that hide the release's: said" '/lib/veltro/nsaudit/.* is not release 1.s: something of this machine.s own is over it'
	if awk '/^run .*distboot start/ {d=NR} /^ndb\/cs/ {c=NR} /^run .*distboot done/ {e=NR} /^run .*distboot watch/ {w=NR} END {exit !(d && d<c && c<e && e<w)}' "$ROOT/lib/sh/profile"; then
		echo "PASS: -c$c: P: started before the name server, done and watch at the end"
	else echo "FAIL: -c$c: P: the profile's order"; rc=1; fi

	live() {	# where; what live.sh said is in $out
		check "$1: a release bound by one process is its own" '^contrib-mine release2$'
		check "$1: and nobody else's" '^contrib-others$'
		check "$1: release 1 installed while running" '^before mark release1$'
		check "$1: release 2 after it" '^after mark release2$'
		check "$1: the core still over /dis" '^after suites aes-256-gcm-sha384.dis groups secp384r1mlkem1024.dis$'
		check "$1: a file of /lib, and a script, were release 1's" '^before lib lib1 script note1$'
		check "$1: and are release 2's" '^after lib lib2 script note2$'
		check "$1: a certificate release 1 trusted" '^before cert there$'
		check "$1: release 2 does not" '^after cert no$'
		check "$1: and in a name space where /lib is bound elsewhere" '^after agent-lib lib2$'
		check "$1: the core's suite was release 1's" "^before piece $size\$"
		check "$1: and is release 2's (a patch reaches it)" "^after piece $((size + 7))\$"
		check "$1: Acme's commands still in front" '^after union yes$'
		check "$1: a file release 1 had" '^before gone there$'
		check "$1: is gone with release 2" '^after gone no$'
		check "$1: an agent given two tools has them" '^agent-before (read.dis list.dis|list.dis read.dis)$'
		check "$1: and no more after" '^agent-after (read.dis list.dis|list.dis read.dis)$'
		check "$1: an agent given one name of /lib has it, and no more after" '^agentlib-before distlib$'
		check "$1: still" '^agentlib-after distlib$'
		check "$1: a running program had release 1's module" '^module-before 1$'
		check "$1: goes on with the one it loaded" '^module-held 1$'
		check "$1: loads release 2's next" '^module-loaded 2$'
		check "$1: through a bind of the old one too" '^module-bound 2$'
		check "$1: an open file is release 1's" '^open-file release1$'
		check "$1: a release without a piece of the core refused" "release 3 has no dis/$aes: not installed"
		check "$1: and release 2 left as it was" '^after3 mark release2$'
		check "$1: kept to fall back to, the last that booted" '^good b shipped$'
	}
	out=$(emu "sh /tests/dist/live.sh $D $I 170$((c+3))")
	live L

	# M: a machine with things of its own in the lib it was shipped with
	mkdir -p "$S/mst"; touch "$S/mst/on"
	cp -r "$ROOT/lib" "$S/inst"
	mkdir -p "$S/inst/speech/voices"
	for f in ndb/local dict/words speech/models/big.bin speech/voices/v matrix/compositions/mine certs/site.pem; do echo mine > "$S/inst/$f"; done
	M="sh /tests/dist/lib.sh '#U*$S/mst' $I/inst"
	out=$(emu "$M $I/rel1 1")
	check "M: the tree shipped runs, a certificate of the site's in it" '^site cert there$'
	check "M: gone with the first release, and said" 'release 1 has not .*/lib/certs/site.pem .*put there by hand'
	if echo "$out" | grep -q '^lib written$'; then echo "FAIL: -c$c: M: /lib can be written"; rc=1; else echo "PASS: -c$c: M: /lib is read-only"; fi
	if ls "$S/mst/a/lib/dict/words" "$S/mst/b/lib/speech/models/big.bin" "$S/mst/b/lib/speech/voices/v" > /dev/null 2>&1; then echo "FAIL: -c$c: M: models and dictionaries copied"; rc=1; else echo "PASS: -c$c: M: models and dictionaries not copied"; fi
	out=$(emu "$M")
	check "M: the release's /lib" '^lib lib1$'
	for f in ndb/local dict/words speech/models/big.bin speech/voices/v matrix/compositions/mine; do check "M: the machine's $f still there" "^there $f\$"; done
	check "M: the certificate not" '^site cert no$'
	if [ -f "$S/inst/speech/models/new0.bin" ]; then echo "PASS: -c$c: M: a model fetched goes where they are kept"; else echo "FAIL: -c$c: M: a model fetched is lost"; rc=1; fi

	out=$(emu "load std; distdir=$D; run /lib/sh/distboot install $I/nosuch 5; run /lib/sh/distboot install $I/rel2 'two words'; load file2chan; file2chan $I/rel2/dis/unread {rerror ioerr} {}; run /lib/sh/distboot install $I/rel2 5; run /lib/sh/distboot status")
	check "R: no such tree: refused" 'release 5 has no '
	check "R: a file that cannot be read: refused" 'release 5: its tree cannot be read'
	check "R: a release's name of two words" 'name is one word'
	check "R: what there was, left" '^new a 2'

	for t in 1 2 3; do
		out=$(emu "sh /tests/dist/boot.sh $D crash")
		check "B: release 2 tried, $t" "^new a 2 tries $t\$"
		check "B: and served" '^mark release2$'
	done
	core B
	out=$(emu "sh /tests/dist/boot.sh $D done $I/rel2 2")
	check "B: given up, said" 'release 2 did not finish booting in 3 tries: given up'
	check "B: the last that booted, instead" '^running b shipped$'
	check "B: release 2 not installed again" 'release 2 did not boot here'

	# D: both copies the same release first
	cp -r "$S/rel2" "$S/rel4"; echo release4 > "$S/rel4/dis/distmark"
	out=$(emu "sh /tests/dist/boot.sh $D done $I/rel4 4")
	out=$(emu "sh /tests/dist/boot.sh $D done")
	check "D: release 4 booted and good" '^good b 4$'
	for x in a b; do printf x | dd of="$S/st/$x/dis/date.dis" bs=1 seek=20 conv=notrunc 2>/dev/null; done
	out=$(emu "sh /tests/dist/boot.sh $D done")
	check "D: a damaged file, said" 'release 4: dis/date.dis is not as in the release'
	check "D: the tree shipped copied again" '^running a shipped$'
	core D
	out=$(emu "sh /tests/dist/boot.sh $D done $I/rel4 4")
	echo extra > "$S/st/a/lib/veltro/nsaudit/rules/extra"
	out=$(emu "sh /tests/dist/boot.sh $D done")
	check "D: a file that is not the release's, said" 'release 4: lib/veltro/nsaudit/rules/extra is not as in the release: not booted'
	check "D: the copy fallen back to" '^running b shipped$'

	if command -v python3 >/dev/null 2>&1; then
		cp -r "$ROOT/dis" "$S/shipped"; rm -f "$S/shipped/xenith/render/.gitkeep"
		mkdir -p "$S/seed/st"; touch "$S/seed/st/on"
		python3 "$ROOT/tools/mkcard.py" "$S/card.img" 256 /dist="$S/seed" >/dev/null || { echo "FAIL: -c$c: C: no card"; rc=1; }
		card="load std; mkdir -p $I/card; dossrv -f $I/card.img -m $I/card"
		out=$(emu "$card; sh /tests/dist/boot.sh $I/card/dist/st done")
		check "C: a FAT card: running the copy of the tree shipped" '^running a shipped$'
		out=$(emu "$card; sh /tests/dist/live.sh $I/card/dist/st $I 170$((c+3))")
		live C

		# a file system where a file put in another's place is not that one for who has it bound
		dd if=/dev/zero of="$S/gefs.img" bs=1048576 count=0 seek=700 2>/dev/null
		out=$(emu "load std; mkdir -p $I/k $I/ka; disk/gefs -r \`{cat /dev/user} $I/gefs.img; disk/gefs -M main:$I/k -M adm:$I/ka $I/gefs.img; mkdir $I/k/st; > $I/k/st/on; echo halt > $I/ka/ctl")
		halt="echo halt > $I/ka/ctl"
		# echo of the shell's own: /dis can be on the gefs that $halt ends,
		# and an echo to halt the emulator could not be loaded from it then
		card="load std echo; bind $I/shipped /dis; disk/gefs -M main:$I/k -M adm:$I/ka $I/gefs.img; fn b {run /tests/dist/boot.sh $I/k/st done \$*; $halt}; b"
		out=$(emu "$card $I/rel1 1")
		check "N: on gefs, the tree shipped, not a copy" '^running the tree shipped$'
		check "N: release 1 for the next restart" '^release 1 starts at the next restart$'
		out=$(emu "$card")
		check "N: and booted then" '^mark release1$'
		check "N: good" '^good a 1$'
		core N
		out=$(emu "$card $I/rel2 2")
		out=$(emu "$card")
		check "N: the next in the other copy" '^running b 2$'
		out=$(emu "$card"); emu "load std; disk/gefs -M main:$I/k -M adm:$I/ka $I/gefs.img; echo x >> $I/k/st/b/dis/date.dis; $halt" >/dev/null
		check "N: booted again, the newer of two good" '^running b 2$'
		check "N: the one before it kept" '^good a 1$'
		out=$(emu "$card $I/rel2 2")
		check "N: the newer damaged, said" 'release 2: dis/date.dis is not as in the release: not booted'
		check "N: and the one before it runs, not the tree shipped" '^running a 1$'
		out=$(emu "$card")
		check "N: the newer had again, and runs" '^running b 2$'
		# a card with room for one copy: what was put of the other goes, and the first runs on
		card="load std; bind $I/shipped /dis; mkdir -p $I/card; dossrv -f $I/card.img -m $I/card; run /tests/dist/boot.sh $I/card/dist/st done"
		python3 "$ROOT/tools/mkcard.py" "$S/card.img" 64 /dist="$S/seed" >/dev/null || { echo "FAIL: -c$c: N: no small card"; rc=1; }
		out=$(emu "$card $I/rel1 1")
		check "N: a card with no room for a second: said" '^dist: the disk is full$'
		out=$(emu "$card; if {! ftest -e $I/card/dist/st/b} {echo only a}")
		check "N: and the first still runs" '^running a shipped$'
		check "N: the other's part gone" '^only a$'
		python3 "$ROOT/tests/host/dist_cuts.py" "$EMU" "$ROOT" "$S" $c || { echo "FAIL: -c$c: dist_cuts.py, by a FAIL above or its own end"; rc=1; }
	else
		echo "SKIP: -c$c: N, K: no python3"
	fi
	rm -rf "$S"
done
exit $rc
