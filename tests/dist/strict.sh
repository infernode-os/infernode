#!/dis/sh
# tests/host/dist_strict_test.sh: a machine that takes releases, and runs each line
# of dir/req as a command in the login shell's place.  $1: its state directory; $2:
# that fifo; $3: a module that is signed by nobody
load std
user=`{cat /dev/user}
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
# the owner's secstore, on port $1, and what Settings and the login do with it
fn secstore {
	sec=tcp!127.0.0.1!$1; s_=$distdir/../sec; mkdir -p $s_
	if {! ftest -e $s_/$user} {auth/secstore-setup -s $s_ -u $user -k rightpass > /dev/null >[2=1]}
	auth/secstored -s $s_ -a $sec >[2] /dev/null &
	bind -c $s_ /usr/inferno/secstore
	auth/factotum
	sleep 2
	echo secstore there
}
fn developer {/dis/tests/logon_unlock.dis developer $distdir $sec $user $*}
fn login {/dis/tests/logon_unlock.dis direct $sec $1}
fn addkey {if {cat $1 > '#Σ/signerkey'} {echo key added} {echo key refused}}
getlines {l=`{echo $line}; echo '>' $l; $l; echo did $l} < $2
