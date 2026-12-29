#!/dis/sh.dis
#
# wm/keyring driven at factotum's keys, for tests/host/wm_keyring_test.sh:
# the case in $1.  Prints the keys left as factotum lists them (K ...)
# and the secret factotum gives for the one typed (P ...); the screen in
# /tmp/s.img.  Not a test: the runner runs every script in tests/inferno.
#
load std
sleep 1
fn ptr { echo m $1 $2 $3 > /dev/pointer }
fn click { ptr $1 $2 0; ptr $1 $2 1; ptr $1 $2 0; sleep 1 }
fn key { unicode -t $1 > /dev/keyboard; sleep 1 }
fn add { echo key proto'='pass $* '!password=p' > /mnt/factotum/ctl }

case=$1
auth/factotum
if {~ $case shared} {
	add 'service=web' 'user=u'
	add 'service=web' 'dom=other.com' 'user=u'
}
if {~ $case blank} {
	add 'service=''two words''' 'user=u'
	add 'service=other' 'user=u'
}
if {~ $case unsaved} {
	add 'service=one' 'user=u'
	add 'service=other' 'user=u'
}
if {~ $case accent} {
	# the second key's note lies across 8192 bytes of factotum's list,
	# with one of its two-byte characters cut there
	add 'service=web' 'user=u' 'note='^`{cat /tmp/note1}
	add 'service=mail' 'user=u' 'note='^`{cat /tmp/note2}
}
wm/keyring &
sleep 5
if {~ $case shared blank unsaved} {
	click 40 14
	key 007f
}
if {~ $case accent} {
	click 40 34
	key 007f
}
if {~ $case typed} {
	# button 2's menu, Add API Key; Tab to its secret
	ptr 200 150 0; ptr 200 150 2; sleep 1
	ptr 230 182 2; ptr 230 182 0; sleep 1
	key 0009
	echo -n 'it''s a pass=word {x}' > /dev/keyboard; sleep 1
	key 000a
	echo P `{getkey 'proto=pass service=anthropic'}
}
sleep 1
scap /tmp/s.img
sed 's/^/K /' /mnt/factotum/ctl
echo halt > '#c/sysctl'
