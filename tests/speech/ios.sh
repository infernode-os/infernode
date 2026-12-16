#!/dis/sh.dis
#
# The speech engine in the iOS app: what #W says is built in, a sentence
# made by a built-in voice, and that sentence heard back by the
# recogniser if a model has been put in the bundle.  Run in the
# simulator by the headless app (INFERNODE_RUN); what it finds goes to
# the console, a line each beginning "speech:".
#
load std
echo speech: ctl `{cat '#W/ctl' | grep '^(stt|tts|model|voice)'}
echo speech: voices `{cat '#W/voices'}
{echo 'The quick brown fox jumps over the lazy dog.' >[1=0]; cat} <> '#W/tts' > /tmp/said.raw
echo speech: said `{wc -c < /tmp/said.raw} bytes
cat '#W/text' > /tmp/text &
sleep 1
for m in `{ls /lib/speech/models >[2] /dev/null | grep '\.(bin|onnx)$'} {
	m=`{basename $m}
	echo model $m > '#W/ctl'
	echo start > '#W/ctl'
	cat /tmp/said.raw > '#W/audio'
	echo end > '#W/ctl'
	sleep 20
	echo speech: $m heard `{tail -1 /tmp/text}
}
echo speech: done
echo halt > /dev/sysctl
