#!/dis/sh.dis
#
# For tests/host/speech_room_test.sh; not a test itself.  /tmp is the
# test's directory.
#
#	room.sh voices		the engine's own voices saying a question and a
#				long sentence, as sound for the host to mix
#				(/tmp/talker.raw, /tmp/other.raw: 16 kHz mono)
#	room.sh pieces		what speech(4) gives its engine to say for an
#				answer as an agent writes one (/tmp/pieces)
#
load std
if {~ $1 voices} {
	echo voice slt > '#W/ctl'
	{echo 'What is on my calendar today?' >[1=0]; cat} <> '#W/tts' > /tmp/talker.raw
	{echo 'What time is it?' >[1=0]; cat} <> '#W/tts' > /tmp/short.raw
	echo voice rms > '#W/ctl'
	{echo 'If no file is found, then the shell searches the directories in the path for the script, and a login shell is one whose first character of argument zero is a dash, or one started with the login option.' >[1=0]; cat} <> '#W/tts' > /tmp/other.raw
	grep '^tts' '#W/ctl' > /tmp/voices.tts
}
if {~ $1 pieces} {
	mkdir -p /mnt/speechengine /mnt/speech
	/tests/speechfake.dis /mnt/speechengine /tmp/script
	/dis/veltro/speech9p.dis -E /mnt/speechengine -s /tmp/settings
	echo 'Your calendar is empty today (2026-12-13). **Lunch** costs £5.50 at `noon`, and it is 21°C outside. See https://www.example.com/menu for more.' > /mnt/speech/say
	sleep 4
	grep '^said' /mnt/speechengine/ctl > /tmp/pieces
}
echo R done $1
echo halt > /dev/sysctl
