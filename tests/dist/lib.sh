#!/dis/sh
# One boot of a machine with things of its own in the lib it was shipped
# with, for tests/host/distboot_test.sh.  $1: state directory; $2: that lib;
# $3 $4: a tree and its release's name, installed at the end.  Prints what is
# seen of them in /lib.
load std
distdir=$1; inst=$2; rel=$3; name=$4
bind -c $inst /lib
run /lib/sh/distboot start
echo lib `{cat /lib/distlib >[2] /dev/null}
for f in ndb/local dict/words speech/models/big.bin speech/voices/v matrix/compositions/mine {
	if {ftest -f /lib/$f} {echo there $f} {echo not there $f}
}
echo catalog `{wc -l < /lib/speech/catalog}
if {ftest -f /lib/certs/site.pem} {echo site cert there} {echo site cert no}
# fetched now, as speechmodel(1) does
if {ftest -d /mnt/dist/lib} {echo new > /lib/speech/models/new^$#rel^.bin}
sh -c 'echo x > /lib/certs/scribble' >[2] /dev/null
if {ftest -f /lib/certs/scribble} {echo lib written}
run /lib/sh/distboot done
if {! ~ $#rel 0} {run /lib/sh/distboot install $rel $name}
run /lib/sh/distboot status
