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
	# stopped while its maker is in a frame and started at once at a
	# larger size, four times, then a stream at a size of its own,
	# whole.  (The stub's maker read the size again as it went: one
	# still in a frame at the old size could fill, at the new, the
	# buffer it made at the old.  As gcc compiles it the size is read
	# once a frame, so this did not fail before; it is here so that
	# restarting stays tried, under tools/sanemu's emulator too.)
	echo fps 120 > '#Λ/ctl'
	for i in 1 2 3 4 {
		echo size 2880 2160 > '#Λ/ctl'
		cat '#Λ/y4m' > /dev/null &
		pid=$apid
		sleep 1
		echo size 4096 4096 > '#Λ/ctl'
		kill $pid
		read -o 0 64 < '#Λ/y4m' > /dev/null
	}
	echo size 32 16 > '#Λ/ctl'
	echo fps 10 > '#Λ/ctl'
	echo camera back > '#Λ/ctl'
	cat '#Λ/y4m' > $d/after.y4m &
	pid=$apid
	sleep 1
	kill $pid
	sleep 1
	echo size 64 48 > '#Λ/ctl'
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
