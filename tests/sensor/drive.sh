#!/dis/sh.dis
#
# #Θ, the phone's sensors, for tests/host/sensor_test.sh (not a test:
# the runner runs every script in tests/inferno).  $1 is the test's
# directory; what each step gives is written beside it.  The emulator
# is started with or without $INFERNODE_SENSOR_FAKE.
#
load std
d=$1
ls '#Θ' > $d/ls
cat '#Θ/status' > $d/status
if {~ $2 fake} {
	cat '#Θ/power' > $d/power
	cat '#Θ/heading' > $d/heading &
	hpid=$apid
	cat '#Θ/heading' > $d/heading2 &
	h2pid=$apid
	cat '#Θ/pressure' > $d/pressure &
	ppid=$apid
	cat '#Θ/motion' > $d/motion &
	mpid=$apid
	sleep 3
	kill $hpid $h2pid $ppid $mpid
} {
	sh -c 'cat ''#Θ/heading''' >[2] $d/err.heading
	sh -c 'cat ''#Θ/power''' >[2] $d/err.power
}
echo R done
echo halt > '#c/sysctl'
