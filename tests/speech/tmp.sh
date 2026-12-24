#!/dis/sh.dis
#
# speechcmd(4)'s engine files with stand-ins for the host's programs
# ($sttcmd, $ttscmd: host paths the test wrote), as the host named in
# $ashost if there is one (MacOSX: the synthesiser is say, which writes
# a file).  Two utterances with a hint of two words, then a sentence
# said.  For tests/host/speechcmd_tmp_test.sh; not a test itself.
# /tmp is the test's directory.
#
load std

mkdir -p /mnt/speechengine
if {! ~ $#ashost 0} {emuhost=$ashost}
/dis/veltro/speechcmd.dis -t $ttscmd -s $sttcmd
cat /mnt/speechengine/ctl > /tmp/t.ctl
cat /mnt/speechengine/text > /tmp/t.text &
sleep 1
echo hint call Sarah > /mnt/speechengine/ctl
for i in 1 2 {
	echo start > /mnt/speechengine/ctl
	cat /tmp/utter.raw > /mnt/speechengine/audio
	echo end > /mnt/speechengine/ctl
	sleep 3
}
{echo hello there >[1=0]; cat} <> /mnt/speechengine/tts > /tmp/t.tts.raw
echo R done
