#!/dis/sh.dis
#
# #Λ, a phone's camera, for tests/host/video_test.sh (not a test: the
# runner runs every script in tests/inferno).  $1 is the test's
# directory; what each step gives is written beside it.  The emulator
# is started with or without $INFERNODE_VIDEO_FAKE.
#
load std
d=$1
ls '#Λ' > $d/ls
cat '#Λ/ctl' > $d/ctl.before
if {~ $2 fake} {
	echo size 64 48 > '#Λ/ctl'
	echo fps 10 > '#Λ/ctl'
	sh -c 'echo size 63 48 > ''#Λ/ctl''' >[2] $d/err.size
	sh -c 'echo camera side > ''#Λ/ctl''' >[2] $d/err.camera
	cat '#Λ/ctl' > $d/ctl.set
	cat '#Λ/y4m' > $d/back.y4m &
	pid=$apid
	sleep 1
	cat '#Λ/ctl' > $d/ctl.streaming
	kill $pid
	sleep 1
	echo camera front > '#Λ/ctl'
	cat '#Λ/y4m' > $d/front.y4m &
	pid=$apid
	sleep 1
	kill $pid
	sleep 1
	mkdir -p /tmp/videotest
	mount {vid9p -f '#Λ/y4m'} /tmp/videotest
	sleep 2
	cat /tmp/videotest/0/fmt > $d/fmt
	cat /tmp/videotest/0/status > $d/status
	unmount /tmp/videotest
} {
	sh -c 'cat ''#Λ/y4m''' >[2] $d/err.open
}
echo R done
echo halt > '#c/sysctl'
