#!/dis/sh.dis
#
# wm/shell's and wm/sh's faults as wmshell_fuzz.b found them, then
# wmshell_fuzz.b itself, for tests/host/wmshell_fuzz_test.sh, which
# compares what is left in /tmp.  prog (wm/shell or wm/sh) and fuzz (the
# fuzzer's options) are set in /tmp/args.
#
load std
run /tmp/args

fn ptr { echo m $1 $2 $3 > /dev/pointer }
# a window running a command, and the keyboard its
fn win {
	$prog -c $1 &
	sleep 3
	ptr 300 200 1; ptr 300 200 0
	sleep 1
}

sleep 1
if {~ $prog wm/shell} {
	# characters cut by a write's end; a NUL after \n\r
	win 'cat /tmp/runes /tmp/nul; mount -A ''#sshell/fs'' /tmp/m; cat /tmp/m/body > /tmp/body'
}
# a paste longer than the transcript is kept, a program printing before
# it reads: button 1 held, 3 pastes
cp /tmp/lines /chan/snarf
win 'sleep 7; echo OUT; sleep 1; cat > /tmp/pasted'
ptr 300 200 1; ptr 300 200 5; ptr 300 200 0
sleep 6
unicode -t 0004 > /dev/keyboard
sleep 1
# a line typed when a reader before this one was killed
win 'load std; cat > /tmp/none & sleep 1; echo kill > /prog/$apid/ctl; sleep 1; read > /tmp/line'
echo first > /dev/keyboard
sleep 2
win '/dis/tests/wmshell_fuzz.dis '^$"fuzz^' /tmp/fuzz'
for i in `{seq 1 60} {
	if {! grep -s '^fuzz' /tmp/fuzz >[2] /dev/null} { sleep 1 }
}
echo R done
echo halt > '#c/sysctl'
