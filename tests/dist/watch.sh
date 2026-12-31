#!/dis/sh
# tests/host/distwatch_test.sh: a machine that takes releases as they are
# published, until it is killed.  $1: its state directory; $2: the
# watcher's seconds; $3: a file that is the emulator's version, as built on
# another day; $4: what is run once the first release is, a program that
# goes on through those after it.
load std
if {! ~ $"3 ''} {bind $3 /dev/sysctl}
distdir=$1
if {ftest -e $distdir/audit} {mount {auditfs -f $distdir/audit} /mnt/audit}	# a log of its own, if it is to have one
run /lib/sh/distboot start
run /lib/sh/core
bind -a '#I' /net	# where the login profile does
run /lib/sh/distboot done
echo up: _dist $"_dist mark `{cat /dis/distmark >[2] /dev/null}
run /lib/sh/distboot watch $2
# what a program started now would load, as it changes
was=none
while {} {
	m=`{cat /dis/distmark >[2] /dev/null}
	if {! ~ $"m $was} {was=$"m; echo runs $was; run /lib/sh/distboot status; if {~ $was release1 && ! ~ $#4 0} {sh -c $4 &}}
	sleep 1
}
