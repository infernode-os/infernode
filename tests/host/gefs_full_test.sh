#!/bin/sh
#
# gefs_full_test.sh -- a full disk/gefs says so, and goes on working:
# commits succeed, what is there is whole, files can be removed, and the
# room comes back. It went read only at the first commit, or its server
# died in the middle of a remove, for want of the blocks those take.
#
#	big	filled with big files, twice over
#	small	filled with small files and directories
#	snap	removed files held by a snapshot, until it is deleted
#
# That the room comes back takes "retain none" being heeded at once, too:
# the automatic snapshots hold what is removed.
#
# Each in a 256 MB file, at the same time.

. "$(dirname "$0")/common.sh"
cd "$ROOT"

[ -x "$EMU" ] || { echo "gefs_full_test: SKIP (no emu)"; exit 77; }
[ -f "$ROOT/dis/disk/gefs.dis" ] || { echo "gefs_full_test: SKIP (no dis/disk/gefs.dis)"; exit 77; }

dir=$(mktemp -d "$ROOT/.gefsfull.XXXXXX")
trap 'rm -rf "$dir"' EXIT
head -c 10000000 /dev/urandom > "$dir/ten"

# run NAME SCRIPT
run() {
	d=$dir/$1; n=/${dir##*/}/$1
	mkdir -p "$d/m" "$d/a" "$d/d"
	truncate -s 256M "$d/g.img" 2>/dev/null || dd if=/dev/zero of="$d/g.img" bs=1048576 count=0 seek=256 2>/dev/null
	cat > "$d/s.sh" <<EOF
load std
n=$n
ten=/${dir##*/}/ten
fn up { disk/gefs -M main:\$n/m -M adm:\$n/a -M dump:\$n/d \$n/g.img }
fn used { echo \$1 \`{grep '^usage' \$n/a/status | sed 's/\..*//; s/[^0-9]//g'} }
# copies of ten called \$1, until there is no room
fn fill {
	p=\$1
	i=(1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30)
	full=no
	for(k in \$i) { if {~ \$full no} { if {! cp \$ten \$n/m/\$p\$k >[2] \$n/err} { full=\$k; rm \$n/m/\$p\$k } } }
	echo FILL \$p \$full \`{cat \$n/err}
}
disk/gefs -r \`{cat /dev/user} \$n/g.img
up
# no automatic snapshots, to hold what is removed
echo retain main none > \$n/a/ctl
echo retain adm none > \$n/a/ctl
$2
echo halt > \$n/a/ctl
echo HALT \$status
unmount \$n/m; unmount \$n/a; unmount \$n/d
disk/gefs -c \$n/g.img
echo SCRIPT^DONE
EOF
	cat > "$d/many.sh" <<'EOF'
# small files until there is no room, which ends it
load std
for(i in `{seq 1 60}) { mkdir $1/$i; for(j in `{seq 1 400}) { echo data $i $j > $1/$i/$j } }
EOF
	# a script that fails is ended, and must not leave emu waiting
	with_timeout 200 "$EMU" -c1 -r"$ROOT" /dis/sh.dis -c "sh $n/s.sh; echo halt > /dev/sysctl" > "$d/out" 2>&1 < /dev/null
}

run big '
fill a
echo sync > $n/a/ctl; echo SYNC1 $status
cmp $ten $n/m/a1; echo WHOLE1 $status
sleep 6
rm $n/m/a2 $n/m/a3; echo RM $status
echo sync > $n/a/ctl; echo SYNC2 $status
cp $ten $n/m/again; echo AGAIN $status
cmp $ten $n/m/again; echo WHOLE2 $status
fill b
rm $n/m/*; echo RMALL $status
echo sync > $n/a/ctl; echo sync > $n/a/ctl
used EMPTY
fill c
cmp $ten $n/m/c20; echo WHOLE3 $status' &
run small '
mkdir $n/m/s
sh $n/many.sh $n/m/s >[2] /dev/null
echo FILLED $status
echo sync > $n/a/ctl; echo SYNC1 $status
cat $n/m/s/7/7
rm -r $n/m/s; echo RMALL $status
echo sync > $n/a/ctl; echo sync > $n/a/ctl
used EMPTY' &
run snap '
for(i in 1 2 3 4 5 6 7 8 9 10 11 12) { cp $ten $n/m/h$i }
echo snap main hold > $n/a/ctl; echo SNAP $status
fill c
rm $n/m/h*; echo RMHELD $status
echo sync > $n/a/ctl; echo SYNC1 $status
if {cp $ten $n/m/no >[2] /dev/null} {echo NO^ROOM^USED} {echo NO^ROOM}
rm $n/m/*; echo RMALL $status
cmp $ten $n/d/hold/h7; echo HELD $status
echo delsnap hold > $n/a/ctl; echo DELSNAP $status
echo sync > $n/a/ctl; echo sync > $n/a/ctl
used EMPTY
fill e' &
wait

fail=0
# want NAME LINE: a line of its output, an extended regular expression
want() {
	if grep -Eqx "$2" "$dir/$1/out"; then
		echo "PASS: gefs_full: $1: $2"
	else
		echo "FAIL: gefs_full: $1: no '$2'"; fail=1; bad="$bad $1"
	fi
}
bad=
full='cp: error writing .*file system full'
for w in "FILL a [0-9]+ $full" 'SYNC1 ' 'WHOLE1 ' 'RM ' 'SYNC2 ' 'AGAIN ' 'WHOLE2 ' "FILL b [0-9]+ $full" 'RMALL ' 'EMPTY [0-4]' "FILL c 2[0-9] $full" 'WHOLE3 '; do want big "$w"; done
for w in 'FILLED .+' 'SYNC1 ' 'data 7 7' 'RMALL ' 'EMPTY [0-4]'; do want small "$w"; done
for w in 'SNAP ' "FILL c [0-9]+ $full" 'RMHELD ' 'SYNC1 ' 'NOROOM' 'RMALL ' 'HELD ' 'DELSNAP ' 'EMPTY [0-4]' "FILL e 2[0-9] $full"; do want snap "$w"; done
for t in big small snap; do
	want $t 'HALT '; want $t ok; want $t SCRIPTDONE
	if grep -Eq 'Broken|read only|lost' "$dir/$t/out"; then echo "FAIL: gefs_full: $t: the server failed"; fail=1; bad="$bad $t"; fi
done
for t in $(printf '%s\n' $bad | sort -u); do echo "--- $t"; grep -v '^	' "$dir/$t/out" | tail -30; done
exit $fail
