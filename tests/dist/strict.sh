#!/dis/sh
# tests/host/dist_strict_test.sh: a machine that takes releases, and runs each line
# of dir/req as a command in the login shell's place.  $1: its state directory; $2:
# that fifo; $3: a module that is signed by nobody
load std
distdir=$1
run /lib/sh/distboot start
run /lib/sh/core
bind -a '#I' /net
run /lib/sh/distboot done
echo up mark `{cat /dis/distmark >[2] /dev/null}
run /lib/sh/distboot watch 1
fn mark {echo mark `{cat /dis/distmark}}
fn status {sh /lib/sh/dist $distdir status}
fn try {if {$1 > /dev/null} {echo $1 ran} {echo $1 refused}}
fn addkey {if {cat $1 > '#Σ/signerkey'} {echo key added} {echo key refused}}
getlines {l=`{echo $line}; echo '>' $l; $l; echo did $l} < $2
