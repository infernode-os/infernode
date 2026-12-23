#!/dis/sh
# One boot for tests/host/distboot_test.sh.  $1: state directory; $2: done
# or crash (whether the boot completes); $3 $4: a tree and its release's
# name, installed at the end.  Prints what /dis is.
load std
distdir=$1
run /lib/sh/distboot start
run /lib/sh/core
echo mark `{cat /dis/distmark >[2] /dev/null}
# a program loaded from /dis now
echo date-ran `{date >[2] /dev/null | wc -w}
if {~ $2 done} {run /lib/sh/distboot done}
# the core over whatever /dis is, once: its four binds, its one suite
echo core-binds `{ns | grep ' ''?/dis/lib/crypt/[a-z]+''?$' | wc -l}
echo suites `{ls /dis/lib/crypt/suite | sed 's,.*/,,'} groups `{ls /dis/lib/crypt/group | sed 's,.*/,,'}
if {! ~ `{wc -b < /dis/lib/crypt/suite/aes-256-gcm-sha384.dis} 0} {echo piece whole}
if {ftest -f $distdir/on} {sh -c 'echo x > /dis/scribble' >[2] /dev/null}
if {! ~ $#4 0} {run /lib/sh/distboot install $3 $4}
if {ftest -f $distdir/on} {run /lib/sh/distboot status}
