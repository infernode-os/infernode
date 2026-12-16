#!/dis/sh.dis
#
# A talk that ends at the talker's pause, in a room where others go on
# talking; for tests/host/speech_test.sh.  Not a test itself.  /tmp is
# the test's directory: room.*.raw are the microphone (48 kHz stereo),
# made there; the case named (a run each: what one leaves in the
# microphone's queue is not the next one's) leaves the engine's ctl in
# /tmp/pause.<case> and what talk was two, five and nine seconds on.
#
load std

mkdir -p /mnt/speechengine /mnt/speech
/tests/speechfake.dis /mnt/speechengine /tmp/script
/dis/veltro/speech9p.dis -E /mnt/speechengine -s /tmp/settings

c=$1
# the microphone kept as it came (ctl's keep), in the quiet room
if {~ $c quiet} {
	echo keep /tmp/kept.raw > /mnt/speech/ctl
	grep '^keep' /mnt/speech/ctl > /tmp/kept.ctl
}
echo start > /mnt/speech/talk
echo pause > /mnt/speech/talk
cp /tmp/room.$c.raw '#A/fakein'
sleep 2
grep '^talk' /mnt/speech/ctl > /tmp/pause.$c.at2
sleep 3
grep '^talk' /mnt/speech/ctl > /tmp/pause.$c.at5
sleep 4
grep '^talk' /mnt/speech/ctl > /tmp/pause.$c.at9
echo stop > /mnt/speech/talk
sleep 1
if {~ $c quiet} {
	echo keep off > /mnt/speech/ctl
	grep '^keep' /mnt/speech/ctl > /tmp/kept.off
}
cat /mnt/speechengine/ctl > /tmp/pause.$c
echo R done $c
echo halt > /dev/sysctl
