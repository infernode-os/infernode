#!/dis/sh.dis
#
# wm/settings's Updates panel, for tests/host/settings_updates_test.sh, under
# wm/wm: $1 is a state directory's kind.
#	new	a machine that is not set up: the line pasted, then typed wrong
#	on	one that is, a release waiting for a restart and another given up:
#		paused, resumed
#	strict, strict2	the same, with a password store of its own, on the port in /tmp/port
#		(settings_strict_test.sh builds the programs for it); 2: and a security key
#	stuck	the same, the watcher's file never answering
#	dev, dev2	the Trusted Developers panel, the same way
# lib/sh/enrol is a stand-in, updates_enrol.sh, that says what it was given
# (tests/host/enrol_test.sh has the real one); the watcher is a file as it posts it.  Shots in /tmp/NAME.img.
#
load std file2chan
fn ptr { echo m $1 $2 $3 > /dev/pointer }
fn click { ptr $1 $2 1; ptr $1 $2 0; sleep 1 }
# keys and clicks come by two files: a click at once is taken before the keys
fn type { echo -n $1 > /dev/keyboard; sleep 2 }
fn shot { scap /tmp/$1.img >[2] /dev/null }

distdir=/tmp/st
mkdir -p /tmp/st
bind /tests/wm/updates_enrol.sh /lib/sh/enrol
if {~ $1 on stuck strict strict2 dev dev2} {
	mkdir -p /tmp/st/a /tmp/st/b /tmp/st/seen /tmp/srv
	> /tmp/st/on; echo tcp!h!1 tcp!h!2 > /tmp/st/from
	echo a > /tmp/st/run
	for c in a b {echo whole > /tmp/st/$c/list}
	echo 4 > /tmp/st/a/release; > /tmp/st/a/ok; echo 5 > /tmp/st/b/release
	echo 3 > /tmp/st/bad
	echo 00 1 1798500000 > /tmp/st/seen/key1
	if {~ $1 stuck} {file2chan /tmp/srv/ctl {rblock} {rblock}} {file2chan /tmp/srv/ctl {rreadone 'connected
distwatch: release 5
'} {echo R ctl ${rget data}; rwrite}}
	post distwatch /tmp/srv &
}
if {~ $1 strict strict2 dev dev2} {
	bind -a '#I' /net >[2] /dev/null
	getlines {(from to)=`{echo $line}; bind $from $to} < /tmp/bins
	mkdir -p /tmp/sec
	auth/secstore-setup -s /tmp/sec -u `{cat /dev/user} -k 'right pass' > /tmp/setup >[2=1]
	auth/secstored -s /tmp/sec -a 'tcp!127.0.0.1!'^`{cat /tmp/port} > /tmp/secd >[2=1] &
	bind -c /tmp/sec /usr/inferno/secstore
	sleep 2
	if {~ $1 strict2 dev2} {/tmp/enrolkey.dis `{cat /dev/user} 'right pass'}
	if {~ $1 dev dev2} {/tmp/devkey.dis zoe /tmp/zoe.pub; /tmp/devkey.dis yan /tmp/yan.pub; echo junk > /tmp/junk}
}
panel=updates; if {~ $1 dev dev2} {panel=developers}
wm/settings -c $panel &
sleep 6
shot $1^0
run /tmp/steps.sh
echo R alive `{ps | grep ' Settings$' | wc -l}
echo R done
echo halt > '#c/sysctl'
