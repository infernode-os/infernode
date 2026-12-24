#!/dis/sh.dis
#
# wm/settings's Disks panel, for tests/host/settings_disks_test.sh (not
# a test: the runner runs every script in tests/inferno).  /tmp is the
# test's directory, with empty files a.img and n.img; a volume is made
# of a.img and listed before Settings starts.  The steps are
# /tmp/steps.sh, written by the host test, in the functions below:
# shot NAME (a screenshot, /tmp/NAME.img), click X Y, type TEXT,
# check NAME COMMAND (an R line of its output).
#
load std
fn ptr { echo m $1 $2 $3 > /dev/pointer }
fn click { ptr $1 $2 1; ptr $1 $2 0; sleep 1 }
fn shot { scap /tmp/$1.img >[2] /dev/null; echo R shot $1 }
# (keys are taken one at a time: a click that follows at once overtakes them)
fn type { echo -n $1 > /dev/keyboard; sleep 2 }
fn check { n=$1; *=${tl $*}; c=$"*; echo R $n `{sh -c $c >[2=1]} }

auth/factotum -m /mnt/factotum
home=/tmp/home
mkdir -p $home
sh -n /lib/sh/volumes new /tmp/a.img /tmp/ma > /tmp/akeys >[2] /dev/null
sleep 2
wm/settings -c disks &
sleep 6
echo R open `{cat /chan/wmwindows}
run /tmp/steps.sh
echo R alive `{ps | grep Settings | grep -v Sh | wc -l}
echo R done
echo halt > '#c/sysctl'
