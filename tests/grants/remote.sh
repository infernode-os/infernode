#!/dis/sh.dis
#
# Grants of another machine's tree, for tests/host/remote_grant_test.sh
# (not a test: the runner runs every script in tests/inferno).  A tree is
# exported over an authenticated, encrypted connection, mounted at
# /n/branch and granted to an agent's tools; the harness is started with
# its grants in two -p options and asked one thing with a provenance
# store there.  $port is the export's, $vport the store's, $llm the
# scripted model's address.  Each result is a file in /tmp.
#
load std expr
run /tests/inferno/serveon.rc
path=(/dis/veltro /dis/cmd /dis .)
bind -a '#I' /net >[2] /dev/null
ndb/cs

mkdir -p /tmp/k /tmp/branch/sub /tmp/branch/usr/bob/keyring /tmp/branch/usr/bob/doc
mkdir -p /tmp/second /tmp/ungranted
echo note > /tmp/branch/note.txt
echo deep > /tmp/branch/sub/deep.txt
echo secret > /tmp/branch/usr/bob/keyring/default
echo letter > /tmp/branch/usr/bob/doc/letter
echo second > /tmp/second/s.txt
echo private > /tmp/ungranted/p.txt

auth/createsignerkey -f /tmp/k/signer test-signer
auth/mkauthinfo -k 'key=/tmp/k/signer' `{cat /dev/user} /tmp/k/default
fn exportsrv { listen -k /tmp/k/default -a aes_256_gcm $1 {export /tmp/branch} }
announce $port exportsrv
bport=$port
fn secondsrv { listen -A $1 {export /tmp/second} }
announce ${expr $bport 1 +} secondsrv
sport=$port

# mount points made as they are named, and none left in the tree
mount -A {mntgen} /n
mount -A {mntgen} /mnt
mount -k /tmp/k/default -C aes_256_gcm tcp!127.0.0.1!^$bport /n/branch
mount -A tcp!127.0.0.1!^$sport /n/second
bind /tmp/ungranted /n/ungranted
cat /n/branch/note.txt > /tmp/r.operator

tools9p read list write &
sleep 2

# in a shell of its own: a refused write ends the shell it is in
fn call { sh -c 'echo '^${quote $3}^' > /tool/'^$2^'/ctl' >[2] /tmp/err.$1; cat /tool/$2/ctl > /tmp/r.$1 >[2=1] }
fn ctl { echo $* > /mnt/toolctl/ctl }

call before read /n/branch/note.txt

ctl bindpath /n/branch ro
call ro read /n/branch/note.txt
call rolist list /n
call rowrite write '/n/branch/note.txt changed'
call rocreate write '/n/branch/new.txt made'
call rocred read /n/branch/usr/bob/keyring/default
call rodoc read /n/branch/usr/bob/doc/letter
call ungranted read /n/ungranted/p.txt
nsaudit /tool > /tmp/a.ro
nsaudit -m /tool > /tmp/a.ro.m

ctl unbindpath /n/branch
call after read /n/branch/note.txt

ctl bindpath /n/branch/sub ro
call deep read /n/branch/sub/deep.txt
call deeptop list /n/branch
ctl unbindpath /n/branch/sub

ctl bindpath /n/branch rw
call rwwrite write '/n/branch/note.txt staged'
call rwread read /n/branch/note.txt
ctl unbindpath /n/branch

# grants no tool call has: a file that is not there, and the host's root
# by another case of its name
ctl bindpath /n/second/absent ro
ctl bindpath /n/Local ro
nsaudit /tool > /tmp/a.absent
nsaudit -m /tool > /tmp/a.absent.m
nsaudit -m /tool /n/second/absent > /tmp/a.reach.m
ctl unbindpath /n/second/absent
ctl unbindpath /n/Local

# the harness, its grants in two -p options, its turn recorded
mkdir -p /tmp/venti /tmp/usr/inferno/audit
bind -c /tmp/usr /usr
echo -n > /tmp/venti/data
echo -n > /tmp/venti/index
fn store { ventisrv -d /tmp/venti/data -i /tmp/venti/index -w $1 33554432 8192 }
serveon $vport store
auditventi=tcp!127.0.0.1!$port
mount {auditfs} /mnt/audit
llmsrv -b openai -u $llm -M mock &
sleep 2
veltrosrv -t read -t list -p /n/branch:ro -p /n/second:ro
cat /tool/paths > /tmp/r.paths
cat /tool/tools > /tmp/r.tools
id=`{cat /mnt/veltro/new}
echo 'SCENARIO:text_only go' > /mnt/veltro/$id/input
cat /mnt/veltro/$id/text > /tmp/r.text
cat /mnt/audit/chain > /tmp/chain
for ev in nscaps sysprompt {
	score=`{awk -v 'ev='^$ev '$4 == ev { for(i = 5; i <= NF; i++) if($i ~ /^content=/) print substr($i, 9) }' /tmp/chain}
	auditget $score > /tmp/p.$ev
}

echo R done
echo halt > '#c/sysctl'
