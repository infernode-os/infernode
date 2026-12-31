#!/dis/sh
# Releases 1 and 2 installed on a running machine, under what is bound
# over /dis and a program that is running, for
# tests/host/distboot_test.sh.  $1: state directory; $2: the directory
# with venti and score1 to 3.
load std
distdir=$1
rel=$2; port=$3
rm -f $rel/ready $rel/go	# of a run before this, on another file system
run /lib/sh/distboot start
run /lib/sh/core
run /lib/sh/distboot done
ventisrv -b -d $rel/venti/data -i $rel/venti/index -r 'tcp!127.0.0.1!'^$port^5 -w 'tcp!127.0.0.1!'^$port^6 8589934592 8192 >[2] /dev/null
mkdir -p $rel/m1 $rel/m2 $rel/m3
for r in 1 2 3 {mount {vacfs -a 'tcp!127.0.0.1!'^$port^5 `{cat $rel/score$r}} $rel/m$r}

# as Plan 9's contrib was used: a tree bound into one's own name space
{pctl forkns; bind -b $rel/m2/dis /dis; echo contrib-mine `{cat /dis/distmark}} &

sleep 1
echo contrib-others `{cat /dis/distmark >[2] /dev/null}

run /lib/sh/distboot install $rel/m1 1
fn look {
	echo $1 mark `{cat /dis/distmark}
	echo $1 lib `{cat /lib/distlib} script `{sh /lib/sh/distnote}
	if {ftest -f /lib/certs/gone.pem} {echo $1 cert there} {echo $1 cert no}
	echo $1 agent-lib `{cat /tmp/agentlib/distlib >[2] /dev/null}
	echo $1 suites `{ls /dis/lib/crypt/suite | sed 's,.*/,,'} groups `{ls /dis/lib/crypt/group | sed 's,.*/,,'}
	echo $1 piece `{wc -b < /dis/lib/crypt/suite/aes-256-gcm-sha384.dis}
	if {ftest -f /dis/win.dis} {echo $1 union yes} {echo $1 union no}
	if {ftest -f /dis/gone.dis} {echo $1 gone there} {echo $1 gone no}
}
bind -b /acme/dis /dis
# as an agent has it: a bind of the directory elsewhere
mkdir -p /tmp/agentlib; bind /lib /tmp/agentlib
look before
echo -n > $rel/distmod.dis
/dis/tests/distview.dis $rel/ready $rel/go $rel/distmod.dis &
for i in 1 2 3 4 5 6 7 8 9 10 {if {! ftest -f $rel/ready} {sleep 1}}
run /lib/sh/distboot install $rel/m2 2
echo go > $rel/go
sleep 2
look after
run /lib/sh/distboot install $rel/m3 3
echo after3 mark `{cat /dis/distmark}
run /lib/sh/distboot status
