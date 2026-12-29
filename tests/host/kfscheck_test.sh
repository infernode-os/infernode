#!/bin/sh
#
# kfscheck_test.sh -- "disk/kfscmd check" returns.
#
# kfscmd writes "check" to /chan/kfs.NAME.cmd and reads the report until
# end of file. When the check ended, a read already waiting for more of
# it was never answered, so kfscmd -- and on a console, the shell it ran
# in -- waited for ever after printing the whole report. Found on a Pi 5,
# where it looked like a frozen machine.
#
# Reams a 64 MB kfs in a file, checks it twice, and fails if either
# check does not come back. Runs on any emulator build, headless included.

. "$(dirname "$0")/common.sh"
cd "$ROOT"

[ -x "$EMU" ] || { echo "kfscheck_test: SKIP (no emu)"; exit 77; }

dir=$(mktemp -d "$ROOT/.kfscheck.XXXXXX")
trap 'rm -rf "$dir"' EXIT
name=${dir##*/}
dd if=/dev/zero of="$dir/k.img" bs=1048576 count=64 2>/dev/null

out=$(with_timeout 60 "$EMU" -c0 -r"$ROOT" /dis/sh.dis -c "
load std
mkdir /$name/mnt
mount -c {disk/kfs -r -n kfscheck /$name/k.img} /$name/mnt
echo hello > /$name/mnt/a
disk/kfscmd -n kfscheck check
echo FIRST^CHECK^RETURNED
disk/kfscmd -n kfscheck check
echo SECOND^CHECK^RETURNED
echo x | dd -of /$name/mnt/b -bs 1024 -oseek 2097157
echo again > /$name/mnt/b
cat /$name/mnt/b | sed 's/^/AFTERFARWRITE /'
dd -if /$name/mnt/a -bs 1024 -iseek 2097157 -count 1 | wc -c | sed 's/^ */FARREAD /'
unmount /$name/mnt
sleep 1
mount -c {disk/kfs -R -n kfscheck /$name/k.img} /$name/mnt
for(f in c d f t w){ disk/kfscmd -n kfscheck 'check '^\$f; echo RONLY \$f '='^\$status }
disk/kfscmd -n kfscheck 'check q'
cat /$name/mnt/b | sed 's/^/AFTERRONLY /'
echo halt > /dev/sysctl" 2>&1)

fail=0
# five kilobytes past 2^31: the write was refused with the file's entry
# held, and everything that used the file after it waited for ever; the
# read asked for 2 GB of memory and kfs died
for w in 'AFTERFARWRITE again' 'FARREAD 0'; do
    if printf '%s\n' "$out" | grep -qx "$w"; then
        echo "PASS: kfs past 2 GB in a small file: $w"
    else
        echo "FAIL: kfs past 2 GB in a small file: no '$w'"
        fail=1
    fi
done
for w in FIRSTCHECKRETURNED SECONDCHECKRETURNED; do
    if printf '%s\n' "$out" | grep -q "$w"; then
        echo "PASS: kfscheck: $w"
    else
        echo "FAIL: kfscheck: $w -- kfscmd check did not return"
        fail=1
    fi
done
# mounted read only, a check that writes ended kfs, and was success
for w in 'RONLY c =error' 'RONLY d =error' 'RONLY f =error' 'RONLY t =error' 'RONLY w =error' 'AFTERRONLY again'; do
    if printf '%s\n' "$out" | grep -qx "$w"; then
        echo "PASS: kfscheck, read only: $w"
    else
        echo "FAIL: kfscheck, read only: no '$w'"
        fail=1
    fi
done
if printf '%s\n' "$out" | grep -q "free blocks"; then
    echo "PASS: kfscheck: the check reported"
else
    echo "FAIL: kfscheck: no check report"; fail=1
fi
[ $fail = 0 ] || printf '%s\n' "$out" | tail -20
exit $fail
