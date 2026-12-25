#!/dis/sh.dis
#
# Names from outside a program shown in its window, one of them a Tk
# command if it is not quoted, for tests/host/wm_names_test.sh: the case
# in $1, its window's place printed after N, the screen in /tmp/s.img.
# Not a test: the runner runs every script in tests/inferno.
#
load std
sleep 1
bad='x}; . configure -width 300 -height 200; label .q -text {'
fn ptr { echo m $1 $2 $3 > /dev/pointer }

case=$1
if {~ $case keyring} {
	auth/factotum
	# its attributes are shown with blanks between them
	echo 'key proto=pass service=};destroy dom=.top user=u !password=p' > /mnt/factotum/ctl
	wm/keyring &
}
if {~ $case wallet} {
	mkdir -p /mnt/wallet
	memfs /mnt/wallet
	{echo $bad; echo plain} > /mnt/wallet/accounts
	wm/wallet &
}
if {~ $case models} {
	mkdir -p /mnt/llm
	memfs /mnt/llm
	echo $bad > /mnt/llm/models
	wm/settings &
}
if {~ $case paths} {
	mkdir -p /tool
	memfs /tool
	echo $bad > /tool/paths
	wm/settings &
}
if {~ $case matrix} {
	mkdir /tmp/c
	bind -ac /tmp/c /lib/matrix/compositions
	> /tmp/c/^$bad
	wm/matrix &
}
sleep 5
if {~ $case paths} {ptr 40 82 0; ptr 40 82 1; ptr 40 82 0; sleep 2}
echo N `{cat /chan/wmwindows}
scap /tmp/s.img
echo halt > '#c/sysctl'
