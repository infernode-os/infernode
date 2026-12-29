#!/dis/sh.dis
#
# Driven beside the boot by tests/host/upgrade_test.sh (not a test
# itself), in an emulator of the last release or of this tree: types at
# the login screen and does what a user does there.  $phase says which
# step; R lines say what was found; it halts the emulator when done.
# In the last release's shell too: nothing newer than 0.12.1 is used.
#
#	first	(old) the password set, keys added, settings and files made
#	used	(old) the next login: the audit log and stores written to
#	new	(new) a wrong password, the right one, everything looked at
#	back	(either) the password typed, a key added
#
load std expr
fn waitfor {
	what=$1
	cond=$2
	n=0
	while {! $cond} {
		if {~ $n 45} {echo R timeout $what; echo halt > '#c/sysctl'; sleep 5}
		sleep 1
		n=${expr $n 1 +}
	}
}
fn typeline { echo -n $1 > /dev/keyboard; sleep 1; echo > /dev/keyboard }
fn unlocked { grep -s saving /mnt/factotum/secstore }
fn finish { echo R done; echo halt > '#c/sysctl'; sleep 5 }
pw=upgradeTest-1
ctl=/mnt/factotum/ctl
u=`{cat /dev/user}
waitfor logon {grep -s Logon /prog/*/status}
sleep 6

if {~ $phase first} {
	typeline $pw
	sleep 2
	typeline $pw
	waitfor unlock {unlocked}
	echo 'key proto=pass service=anthropic user=apikey !password=sk-ant-test123' > $ctl
	echo 'key proto=pass service=imap dom=mail.example.com user=me@example.com !password=''two words and ''''quote''''''' > $ctl
	echo 'key proto=dp9ik dom=nine.example user=glenda !password=9frontpw' > $ctl
	echo 'key proto=wpapsk essid=HomeNet !password=wifipassphrase' > $ctl
	echo 'key proto=pass service=utf8 user=ünï !password=pässwörd' > $ctl
	echo 'key proto=p9sk1 dom=old.example user=glenda !password=oldnine' > $ctl
	# taken by 0.12.1, not by the factotum after it
	{echo -n 'key proto=pass service=esckey user=win !password=ab'; unicode -t 1b; echo -n cd} > /tmp/esc
	cat /tmp/esc > $ctl
	rm /tmp/esc
	echo 'genkey proto=sign service=audit alg=mldsa87' > $ctl
	echo 'genkey proto=sign service=oldsign alg=ed25519' > $ctl
	echo sync > $ctl
	echo R keys `{wc -l < $ctl}
	auth/createsignerkey -f /lib/keyring/signerkey me
	auth/mkauthinfo -k 'key=/lib/keyring/signerkey' $u /lib/keyring/serve-llm
	echo hello crypt > /tmp/plain
	crypt -k testkey < /tmp/plain > /usr/inferno/cryptfile
	{echo 'mode=local'; echo 'backend=openai'; echo 'url=http://127.0.0.1:9/v1'; echo 'model=mymodel'} > /lib/ndb/llm
	echo glenda > /lib/lucifer/theme/current
	echo my own prompt > /lib/veltro/meta.txt
	echo precious > /usr/inferno/precious
	echo '# an edit of my own' >> /usr/inferno/lib/profile
	mkdir -p /usr/inferno/snapshots /usr/inferno/audit
	touch /usr/inferno/snapshots/on /usr/inferno/audit/on
	finish
}
if {~ $phase used} {
	typeline $pw
	waitfor unlock {unlocked}
	echo 'test ev one two' > /mnt/audit/log
	echo checkpoint > /mnt/audit/ctl
	vacput -a tcp!127.0.0.1!17040 /usr/inferno/lib
	vacput -a tcp!127.0.0.1!17034 /usr/inferno/lib
	finish
}
if {~ $phase new} {
	typeline not-the-password
	sleep 6
	if {unlocked} {echo R wrongpassword taken} {echo R wrongpassword refused}
	echo > /dev/keyboard
	sleep 1
	typeline $pw
	waitfor unlock {unlocked}
	echo R keys `{wc -l < $ctl}
	echo 'key proto=pass service=added user=new !password=new' > $ctl
	echo sync > $ctl
	echo R crypt `{crypt -d -k testkey < /usr/inferno/cryptfile >[2] /dev/null}
	echo R theme `{cat /lib/lucifer/theme/current}
	echo R prompt `{cat /lib/veltro/meta.txt}
	echo R llm `{cat /lib/ndb/llm}
	echo R auditverify `{auditverify /usr/inferno/audit/log >[2=1]}
	mkdir -p /tmp/m
	# a key file of the last release: refused, and told what to do
	{listen -k /lib/keyring/serve-llm 'tcp!127.0.0.1!17999' {export /tmp} >[2] /dev/null} &
	sleep 1
	echo R keyfile `{mount -k /lib/keyring/serve-llm 'tcp!127.0.0.1!17999' /tmp/m >[2=1]}
	waitfor snapshot {grep -s '^ok' /usr/inferno/snapshots/status}
	echo R snapshot `{cat /usr/inferno/snapshots/status}
	finish
}
if {~ $phase back} {
	typeline $pw
	waitfor unlock {unlocked}
	echo R keys `{wc -l < $ctl}
	echo 'key proto=pass service=later user=x !password=y' > $ctl
	echo sync > $ctl
	finish
}
