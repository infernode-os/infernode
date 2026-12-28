#!/bin/bash
#
# tests/host/read_error_test.sh
#
# A file whose read fails part of the way has not ended there.  bufio(2)'s
# gets answers both with what it has, and then nil, and the commands made
# with it took a bad block for the end: sort, sed, awk, cut, limbo, yacc and
# more gave part of the answer and reported success, gzip and gunzip never
# returned, and the shell ran the half of a line it had read of a script
# ("rm -r /x/old" was "rm -r /x").  Each command is run on a file that ends
# (it must work) and on the same one failing after 8192 bytes, served by
# tests/readfault.b: it must return, say so and fail.
#
# Skips (exit 77) when there is no emulator.
#
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
[ -f "$ROOT/dis/tests/readfault.dis" ] || { echo "SKIP: tests not built"; exit 77; }
mkdir -p "$ROOT/tmp"
D=$(mktemp -d "$ROOT/tmp/rderr.XXXXXX")
trap 'rm -rf "$D"' EXIT
T=/tmp/${D##*/}

awk 'BEGIN { for(i = 0; i < 2000; i++) printf "%d word%d some more\n", i, i }' > "$D/text"
awk 'BEGIN { for(i = 0; i < 2000; i++) printf "# a comment, %d\n", i; print "echo end" }' > "$D/script"
{ echo 'implement X; include "sys.m"; include "draw.m";'
  cat "$D/script" | sed '$d'
  echo 'X: module { init: fn(nil: ref Draw->Context, nil: list of string); };'
  echo 'init(nil: ref Draw->Context, nil: list of string) { }'; } > "$D/prog"
{ echo '%{'; sed '$d' "$D/script"; echo '%}'
  echo '%module Y { init: fn(nil: ref Draw->Context, nil: list of string); }'
  echo '%token A'; echo '%%'; echo 'x: A ;'; echo '%%'; } > "$D/gram"
awk 'BEGIN { print ".TH X 1\n.SH NAME\nx"; for(i = 0; i < 900; i++) print ".PP\nsome text" }' > "$D/page"
# a line of a script cut at byte 8192, after the name of the directory above
# the one it removes
awk -v t="$T" 'BEGIN { l = "rm -r " t "/dir"; n = 8192 - length(l) - 1
	s = "#"; while(length(s) < n) s = s "p"; print s; print l "/old" }' > "$D/cut"
mkdir -p "$D/dir/old"; echo keep > "$D/dir/keep"
sed 's/^#/\//; $d' "$D/script" > "$D/slash"; echo 'metre #' >> "$D/slash"
{ sed '$d' "$D/script"; printf 'all:V:\n\techo made\n'; } > "$D/mkfile"
: > "$D/db.pag"; : > "$D/db.dir"
{ sed "\$d" "$D/script"; echo dis; } > "$D/dirs"
# a log of files installed and since removed
# (64 bytes an entry, so that the read fails between two of them)
awk 'BEGIN { for(i = 1; i < 400; i++) printf "1064889121 %d d %s%d - 664 sys sys 1064887847 0\n", 1000 + i, "ffffffffffffff", 1000 + i }' > "$D/ilog"
mkdir "$D/lc" "$D/ls"; : > "$D/lcl"; echo + > "$D/lp"
# not what gzip makes small
head -c 30000 /dev/urandom > "$D/noise"

# networks: examples, values with names, events; and a net of two layers,
# the first ending where the read fails
echo 1 > "$D/one"
awk 'BEGIN { for(i = 0; i < 3000; i++) printf "%07d\n", i > "'"$D"'/num"
	for(i = 0; i < 2048; i++) print "1 2" > "'"$D"'/ex"
	for(i = 0; i < 2000; i++) printf "k ev%03d\n", i%9 > "'"$D"'/ev" }'
printf 'nn 1\ninputs 1\ndense 1 linear\nw\n2\nb\n0\n' > "$D/one.nn"
{ cat "$D/one.nn"; awk 'BEGIN { for(i = 0; i < 8192-37; i++) printf "\n" }'; printf 'dense 1 linear\nw\n9\nb\n0\n'; } > "$D/net"

# file, then the command, its file F
cat > "$D/cmds" <<'E2'
num nn/apply one.nn F
ex nn/loss one.nn F
ex nn/fit -l '1 1' -n 1 OUT F
num nn/group F
num nn/odd F F
ev nn/events F
ev nn/pairs F < F
ev nn/window F F
net nn/apply F < one
text sort F
text esort F
text uniq F
text cut -f1 F
text fmt F
text stream F
text raw2iaf F
text sdr/rawiq -r 240000 < F
iaf auplay F
text tr a b < F
text freq F
text xd F
text wc F
text md/fmt F
text ns2mmd < F
text mc F
text m4 F
text sed s/a/b/ F
text awk '{print $1}' F
text grep word F
text look -n 1999 F
text diff F F
text comm F F
text cat F
text strings F
text gzip < F
text xargs echo < F
text getlines {echo $line} < F
page man2html F
script sh F
script run F
prog limbo -o OUT F
gram yacc -o OUT F
mkfile mk -f F
text timestamp < F
text getcsv {echo $line} < F
text dbm/store db < F
slash units F < /dev/null
dirs fs print {proto F}
ilog install/updatelog -p lp -r ls F
ilog install/applylog lcl lc ls < F
E2
{
	echo "load std; bind -b '#s' /chan"
	echo "cd $T"
	# for auplay, a sound and somewhere to play it
	echo "raw2iaf -o iaf text; mkdir dev; echo > dev/audio; echo > dev/audioctl; bind -b dev /dev"
	echo "/dis/tests/readfault.dis iaf 8192 bad.iaf"
	echo "gzip < noise > noise.gz"
	for f in text script prog gram page mkfile slash dirs ilog cut noise.gz; do
		echo "/dis/tests/readfault.dis $f 8192 bad.$f"
	done
	for f in num ex ev net; do echo "/dis/tests/readfault.dis $f 8192 bad.$f"; done
	n=0
	while read -r f c; do
		n=$((n+1))
		for w in good bad; do
			F=$f; [ $w = bad ] && F=/chan/bad.$f
			echo "echo start $n $w"
			echo "sh -c {load std csv; ${c//F/$F}} >out.$n.$w >[2]err.$n.$w; echo \$status > st.$n.$w" | sed "s/OUT/obj.$n.$w/"
		done
	done < "$D/cmds"
	echo "gunzip < noise.gz > out.gz.good; echo \$status > st.gz.good"
	echo "sh -c {gunzip < /chan/bad.noise.gz} > out.gz.bad >[2]err.gz.bad; echo \$status > st.gz.bad"
	echo "sh /chan/bad.cut >[2]err.cut"
	echo "echo finished; echo halt > '#c/sysctl'"
} > "$D/run.sh"
with_timeout 40 "$EMU" -c1 -r"$ROOT" /dis/sh.dis "$T/run.sh" < /dev/null > "$D/log" 2>&1

fails=0
bad() { echo "FAIL: $*"; fails=$((fails+1)); }
if ! grep -q '^finished' "$D/log"; then
	k=$(grep '^start' "$D/log" | tail -1 | awk '{print $2}')
	echo "FAIL: did not finish; the last command begun: $(sed -n "${k:-0}p" "$D/cmds" 2>/dev/null)"
	tail -5 "$D/log"
	exit 1
fi
n=0
while read -r f c; do
	n=$((n+1))
	[ -z "$(cat "$D/st.$n.good")" ] || bad "$c on a whole file: $(cat "$D/st.$n.good") $(head -1 "$D/err.$n.good")"
	if [ -z "$(cat "$D/st.$n.bad")" ]; then
		bad "$c on a file it could not read to its end: success"
	elif ! grep -q 'bad block' "$D/err.$n.bad"; then
		bad "$c does not say what failed: $(head -1 "$D/err.$n.bad")"
	fi
done < "$D/cmds"
cmp -s "$D/noise" "$D/out.gz.good" || bad "gunzip of a whole file"
[ -n "$(cat "$D/st.gz.bad")" ] || bad "gunzip of a file it could not read to its end: success"
[ -f "$D/dir/keep" ] || bad "the shell ran half of a script's line: the directory above was removed"
grep -q 'bad block' "$D/err.cut" || bad "sh does not say why the script stopped: $(cat "$D/err.cut")"
[ $fails = 0 ] || exit 1
echo "PASS: $n commands, gunzip and sh each tell a read error from the end of a file"
