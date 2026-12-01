#!/dis/sh.dis
#
# wm/logon's unlock with the face or fingerprint, for
# tests/host/logon_bio_test.sh (not a test itself): run beside the boot
# with tests/fakebio.b as the phone's biometric store, $phase saying
# which step.  R lines say what it found; it halts the emu when done.
#
#	setpw	first boot: the password set (typed twice), the offer
#		shown and taken (Enter)
#	auto	nothing typed: the face accepted unlocks
#	deny	the face refused: the password typed, the offer shown again
#		and declined (Escape)
#	nobio	no biometrics: the password typed, no offer
#
load std expr
fn shot { sleep 1; scap /tmp/$1.img >[2] /dev/null; echo R shot $1 }
fn waitfor {
	what=$1
	cond=$2
	n=0
	while {! $cond} {
		if {~ $n 40} {echo R timeout $what; echo halt > '#c/sysctl'}
		sleep 1
		n=${expr $n 1 +}
	}
}
fn unlockedp { grep -s 'saving' /mnt/factotum/secstore }
fn typeline { echo -n $1 > /dev/keyboard; sleep 1; echo > /dev/keyboard }
pw=bioTest-pass1
sleep 10
if {~ $phase setpw} {
	typeline $pw
	sleep 2
	typeline $pw
	sleep 8
	shot offer
	echo > /dev/keyboard
}
if {~ $phase deny nobio} {
	shot field
	typeline $pw
	sleep 8
	shot offer
	if {~ $phase deny} {unicode -t 1b > /dev/keyboard}
}
waitfor unlock {unlockedp}
# and the login screen gone: an answer to the offer is acted on before it
# returns (the store written), and the unlock came before the offer
waitfor logon {! grep -s 'Logon' /prog/*/status}
echo R unlocked
# the flag as logon sees it, wherever the overlay put it (a /usr/$user
# the emu root already has is not the home's)
if {~ $phase setpw} {cp /usr/^`{cat /dev/user}^/lib/biounlock /tmp/flag >[2] /dev/null}
echo R done
echo halt > '#c/sysctl'
