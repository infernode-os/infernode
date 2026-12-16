#!/dis/sh.dis
#
# The microphone key on a machine too busy to see its release in time;
# for tests/host/speech_test.sh.  Not a test itself.  /tmp is the
# test's directory; leaves talk after a tap and after a hold let go in
# /tmp/tap.tap and /tmp/tap.hold.
#
load std

mkdir -p /mnt/speechengine /mnt/speech
/tests/speechfake.dis /mnt/speechengine /tmp/script
/dis/veltro/speech9p.dis -E /mnt/speechengine -s /tmp/settings

/tests/mickeytap.dis tap > /tmp/tap.tap
sleep 2
/tests/mickeytap.dis hold > /tmp/tap.hold
echo R done tap
echo halt > /dev/sysctl
