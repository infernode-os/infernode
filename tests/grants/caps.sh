#!/dis/sh.dis
#
# The capabilities in force at each turn, for
# tests/host/grant_audit_test.sh: a harness whose agent's grants change
# between its turns and in the middle of one, its records in the audit
# log and a provenance store.  $llm is the scripted model's address,
# $vport the store's.  Each result is a file in /tmp.
#
load std expr
run /tests/inferno/serveon.rc
path=(/dis/veltro /dis/cmd /dis .)
bind -a '#I' /net >[2] /dev/null
ndb/cs

mkdir -p /tmp/usr/agentloop /tmp/usr/inferno/audit /tmp/venti
echo alpha > /tmp/usr/agentloop/a.txt
bind -c /tmp/usr /usr
mount -A {mntgen} /mnt
echo -n > /tmp/venti/data
echo -n > /tmp/venti/index
fn store { ventisrv -d /tmp/venti/data -i /tmp/venti/index -w $1 33554432 8192 }
serveon $vport store
auditventi=tcp!127.0.0.1!$port
mount {auditfs} /mnt/audit
llmsrv -b openai -u $llm -M mock &
sleep 2
tools9p read write &
sleep 2
veltrosrv
id=`{cat /mnt/veltro/new}
v=/mnt/veltro/$id
fn turn { echo SCENARIO:$1 go > $v/input; cat $v/text > /dev/null }

turn text_only
turn text_only
echo bindpath /usr/agentloop ro > /mnt/toolctl/ctl
turn single_read
echo unbindpath /usr/agentloop > /mnt/toolctl/ctl

echo SCENARIO:grant_midturn go > $v/input
a=()
while {~ $#a 0} { a=`{cat $v/approve} }
echo bindpath /usr/agentloop ro > /mnt/toolctl/ctl
echo deny ${index 1 $a} > $v/approve
cat $v/text > /tmp/r.text
cat /mnt/audit/chain > /tmp/chain
n=0
for score in `{awk '$4 == "nscaps" { for(i = 5; i <= NF; i++) if($i ~ /^content=/) print substr($i, 9) }' /tmp/chain} {
	n=${expr $n 1 +}
	auditget $score > /tmp/caps.$n
}

echo R done
echo halt > '#c/sysctl'
