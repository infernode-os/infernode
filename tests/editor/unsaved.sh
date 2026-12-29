#!/dis/sh.dis
#
# wm/editor asked to go, or to take another file, with changes not saved,
# for tests/host/editor_unsaved_test.sh (not a test: the runner runs every
# script in tests/inferno).  After each step it prints R, the step's name
# and what /edit/index says: "1 name dirty", or nothing with no editor.
# With an argument (the directory a.txt is in), Lucifer is up and the editor is an app in its zone.
#
load std expr

fn ptr { echo m $1 $2 $3 > /dev/pointer }
fn click { ptr $1 $2 1; ptr $1 $2 0; sleep 1 }
fn code { unicode -t $1 > /dev/keyboard; sleep 1 }
fn show { sleep 2; echo R $1 `{cat $E/index >[2] /dev/null} }

if {~ $#* 0} {
	E=/edit
	# wm/wm's Delete: its menu, then the window
	fn delete { ptr 900 700 4; ptr 900 760 4; ptr 900 760 0; sleep 1; ptr 300 300 4; ptr 300 300 0; sleep 1 }

	wm/editor /tmp/a.txt &
	sleep 4
	click 300 300
	echo -n TYPED > /dev/keyboard
	show typed
	echo -n open /tmp/b.txt > /edit/ctl; echo R open.status $status
	echo -n new > /edit/ctl; echo R new.status $status
	echo -n new > /edit/ctl; echo R new.again $status
	show asked
	scap /tmp/before.img
	delete
	show deleted
	scap /tmp/after.img
	delete
	show deleted.again

	# refused, then changed: refused anew
	wm/editor /tmp/a.txt &
	sleep 4
	click 300 300
	echo -n TYPED > /dev/keyboard
	code 0011
	show quit
	echo -n MORE > /dev/keyboard
	code 0011
	show quit.changed
	code 0011
	show quit.again
	wm/editor /tmp/a.txt &
	sleep 4
	code 0011
	show quit.clean
} {
	E=$1/ed
	ui=/mnt/ui/activity/0/presentation
	d=$1
	while {! ftest -e /mnt/ui/activity/0/presentation/ctl} {sleep 1}
	sleep 8
	fn start {
		echo 'create id=editor type=app label=editor dis=/dis/wm/editor.dis data='^$d^/a.txt > $ui/ctl
		echo 'center id=editor' > $ui/ctl
		sleep 6
		mount -A '#seditor/fs' $E
		echo -n TYPED > $E/1/body
	}
	fn tab { echo R $1 `{ls $ui | grep '/editor$'} }
	# button 3 on its tab, after Tasks: Close
	fn close { ptr 468 56 4; ptr 490 70 4; ptr 490 70 0; sleep 1 }
	start
	close
	show close
	tab close.tab
	sleep 11
	close
	sleep 4
	tab close.later
	unmount $E
	start
	close
	close
	sleep 5
	tab close.twice
	unmount $E
	start
	echo 'kill id=editor' > $ui/ctl
	sleep 5
	tab kill
	echo R kill.procs `{ps | grep 'Editor\['}
}
echo R done
echo halt > '#c/sysctl'
