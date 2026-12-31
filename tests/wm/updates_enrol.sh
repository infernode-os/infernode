#!/dis/sh.dis
# lib/sh/enrol's place in tests/wm/updates.sh: what it was given, and an answer
load std
echo R enrol $#* $* > /dev/cons
if {~ $2 bad*} {echo enrol: no certificate: name or secret incorrect >[1=2]; raise fail:enrol}
> $distdir/on
echo tcp!h!1 tcp!h!2 > $distdir/from
echo enrolled as abcd
