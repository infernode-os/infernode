#!/dis/sh.dis
#
# wm/settings's Snapshots panel, for
# tests/host/settings_snapshots_test.sh (not a test: the runner runs
# every script in tests/inferno).  /tmp is the test's directory; a
# store is served at the snapshots' address and snapshots are off.  The
# steps are /tmp/steps.sh, written by the host test, in the functions
# below: shot NAME (a screenshot, /tmp/NAME.img), click X Y, type TEXT,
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
mkdir -p $home/lib /tmp/usr/inferno/snapshots /tmp/store /tmp/usb /tmp/vault /tmp/tree
bind /tmp/usr /usr
touch /tmp/store/data /tmp/store/index
# a machine whose factotum saves its keys (it has a login password):
# only such a one can seal with nobody there after a restart
echo 'tcp!127.0.0.1!5356' > /tmp/saves
bind /tmp/saves /mnt/factotum/secstore
ventistore=/tmp/store
ventikeys=/tmp/ring
ventisrv -b -d /tmp/store/data -i /tmp/store/index -w 'tcp!127.0.0.1!17034' 67108864 8192 >[2] /dev/null
echo a file > /usr/inferno/afile
wm/settings -c snapshots &
sleep 6
echo R open `{cat /chan/wmwindows}
run /tmp/steps.sh
echo R alive `{ps | grep Settings | grep -v Sh | wc -l}
echo R done
echo halt > '#c/sysctl'
