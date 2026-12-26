#!/dis/sh.dis
#
# Lucifer's microphone (mickey.m and speech(4)'s talk), for
# tests/host/dictate_test.sh; not a test itself: run in the shell that
# booted Lucifer, once it is up, with the fake audio hardware.  The
# fake engine (tests/speechfake.b) is made speech's engine through its
# ctl.  The screen is captured at each step as /tmp/<step>.img.
#
load std

fn mic { cp /tmp/tone.raw '#A/fakein' }
fn shot { sleep 2; scap /tmp/$1.img; echo R $1 }
fn ctrlspace { cat /tmp/ctrlspace > /dev/keyboard }	# Ctrl+Space: a NUL, as the emulator sends it
fn tapmic { echo m 1004 20 1 > /dev/pointer; echo m 1004 20 0 > /dev/pointer }

while {! ftest -e /mnt/speech/talk} {sleep 1}
mkdir -p /mnt/fakeengine
/tests/speechfake.dis /mnt/fakeengine /tmp/script
echo engine /mnt/fakeengine > /mnt/speech/ctl
cat /mnt/speech/ctl > /tmp/ctl.start
# the pointer over the chat, so typing goes there; what the chat sends
# read here (a message an open), its agent's bridge stopped (with no
# model it keeps nothing)
fn sent { cat /mnt/ui/activity/0/conversation/input > /tmp/sent.$1 & }
echo m 200 400 0 > /dev/pointer
kill Lucibridge >[2] /dev/null
shot off

# Ctrl+Space: the microphone on until the speaker pauses, and what was
# said sent (not typed, nothing more to press)
sent key
ctrlspace
sleep 1
cat /mnt/speech/ctl > /tmp/ctl.key
shot on
mic
sleep 4
cat /mnt/speech/ctl > /tmp/ctl.keyend
echo R key

# a tap on it does the same
sent tap
tapmic
sleep 1
cat /mnt/speech/ctl > /tmp/ctl.tap
mic
sleep 4
cat /mnt/speech/ctl > /tmp/ctl.tapend
echo R tap

# held: on while it is held, off and sent when it is let go, with no
# pause waited for
sent hold
echo m 1004 20 1 > /dev/pointer
sleep 1
cat /mnt/speech/ctl > /tmp/ctl.hold
mic
echo m 1004 20 0 > /dev/pointer
cat /mnt/speech/ctl > /tmp/ctl.holdend
sleep 3
echo R hold

# an agent asks: the microphone lit; a tap answers it, nothing sent
{echo start 20000 >[1=0]; cat} <> /mnt/speech/ask > /tmp/ask.words &
shot asked
sent ask
tapmic
sleep 1
cat /mnt/speech/ctl > /tmp/ctl.answer
mic
sleep 4
shot after

# the wake phrase (opt-in): the microphone yellow while it listens; a
# command said after it is the activity's next message
echo wake hey veltro > /mnt/speech/ctl
sent wake
shot wake
mic
sleep 4
cat /mnt/speech/ctl > /tmp/ctl.wake
echo wake off > /mnt/speech/ctl
shot wakeoff
echo R done
