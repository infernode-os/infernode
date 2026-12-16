#!/dis/sh.dis
#
# Many tool calls at once writing into one granted folder, for
# tests/host/overlay_race_test.sh (not a test: the runner runs every
# script in tests/inferno).  Every call starts the folder's overlay and
# stamps it; each call's stamping rewrote .cowmeta, and a call reading
# it mid-rewrite took the overlay for an earlier session's and set it
# aside, the agent's staged files with it.
#
load std
path=(/dis/veltro /dis/cmd /dis .)
w=$1
mkdir -p $w
echo base > $w/base
/dis/veltro/tools9p.dis read write list >[2] /tmp/r.tools9p &
sleep 2
echo bindpath $w rw > /mnt/toolctl/ctl
for(r in 1 2 3 4 5 6) {
	for(i in 1 2 3 4 5 6 7 8) {
		{echo $w^'/f'^$r^'_'^$i^' x' > /tool/write/ctl} &
		{echo $w > /tool/list/ctl} &
	}
	sleep 2
}
sleep 2
echo $w > /tool/list/ctl
cat /tool/list/ctl > /tmp/r.list
ls /tmp/veltro/cow > /tmp/r.cow
for(d in /tmp/veltro/cow/*) {ls $d > /tmp/r.ov}
ls $w > /tmp/r.base
echo R done
echo halt > /dev/sysctl
