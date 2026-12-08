#!/dis/sh.dis
#
# Tool calls made at once on a folder granted writable, for
# tests/host/overlay_concurrent_test.sh (not a test: the runner runs
# every script in tests/inferno).  One call stages a file; then, twenty
# times, three calls that read and one that writes are made together.
# The overlay's record and the directory of overlays are written under
# /tmp for the host test to check.  $1 is the folder.
#
load std

path=(/dis/veltro /dis/cmd /dis .)
t=$1
tools9p -m /tool read list write grep &
sleep 2
echo bindpath $t > /mnt/toolctl/ctl
echo $t/first kept > /tool/write/ctl
cat /tool/write/ctl > /tmp/r.first
for(i in `{seq 1 20}) {
	{echo $t/first > /tool/read/ctl; cat /tool/read/ctl > /tmp/r.read.$i} &
	{echo $t > /tool/list/ctl; cat /tool/list/ctl > /tmp/r.list.$i} &
	{echo hello $t > /tool/grep/ctl; cat /tool/grep/ctl > /tmp/r.grep.$i} &
	sh -c 'echo '^$t^'/f'^$i^' y > /tool/write/ctl' >[2] /tmp/err.write.$i
	cat /tool/write/ctl > /tmp/r.write.$i
	sleep 1
}
echo $t/first > /tool/read/ctl
cat /tool/read/ctl > /tmp/r.last
ls /tmp/veltro/cow > /tmp/r.cow
cat /tmp/veltro/cow/0-*/.cowmeta > /tmp/r.meta

echo R done
echo halt > '#c/sysctl'
