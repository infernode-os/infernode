#!/dis/sh.dis
#
# Changes of an agent's grants while it runs, and the audit log's record
# of each, for tests/host/grant_audit_test.sh (not a test: the runner runs
# every script in tests/inferno).  $port is an export's, reached at
# $relay through a relay that stops when /tmp/stall is there.  Each
# result is a file in /tmp.
#
load std expr
run /tests/inferno/serveon.rc
path=(/dis/veltro /dis/cmd /dis .)
bind -a '#I' /net >[2] /dev/null
ndb/cs

mkdir -p /tmp/began /tmp/branch /tmp/usr/inferno/audit
echo note > /tmp/branch/note.txt
echo note > /tmp/began/note.txt
mkdir '/tmp/branch/x%20y'
bind -c /tmp/usr /usr
mount -A {mntgen} /n
mount -A {mntgen} /mnt
bind /tmp/branch /n/branch
bind /tmp/began /n/began

fn call { sh -c 'echo '^${quote $3}^' > /tool/'^$2^'/ctl' >[2] /tmp/err.$1; cat /tool/$2/ctl > /tmp/r.$1 >[2=1] }

# a path granted as the server starts, with no permission named
tools9p -p /n/began read list &
sleep 2

# no audit sink: a change is made as ever, and nothing said
echo bindpath /n/branch ro > /mnt/toolctl/ctl
cat /tool/paths > /tmp/r.nosink
echo unbindpath /n/branch > /mnt/toolctl/ctl

# auditing required and no sink: refused, and not made
echo on > /usr/inferno/audit/on
sh -c 'echo bindpath /n/branch ro > /mnt/toolctl/ctl' >[2] /tmp/e.required
sh -c 'echo add write > /mnt/toolctl/ctl' >[2] /tmp/e.requiredtool
cat /tool/paths /tool/tools > /tmp/r.required

mount {auditfs} /mnt/audit
cat /tool/paths > /tmp/r.began
call first read /n/began/note.txt
echo setperm /n/began rw > /mnt/toolctl/ctl
echo unbindpath /n/began > /mnt/toolctl/ctl
cat /tool/paths > /tmp/r.beganend
call ended read /n/began/note.txt
echo bindpath /n/branch ro > /mnt/toolctl/ctl
call granted read /n/branch/note.txt
echo setperm /n/branch rw > /mnt/toolctl/ctl
echo unbindpath /n/branch > /mnt/toolctl/ctl
call revoked read /n/branch/note.txt
echo bindpath /n/branch/absent ro > /mnt/toolctl/ctl
echo unbindpath /n/branch/absent > /mnt/toolctl/ctl
echo 'bindpath /n/branch/x%20y' > /mnt/toolctl/ctl
echo 'unbindpath /n/branch/x%20y' > /mnt/toolctl/ctl
echo add Write > /mnt/toolctl/ctl
echo remove write > /mnt/toolctl/ctl
echo budget-add write > /mnt/toolctl/ctl
echo budget-remove write > /mnt/toolctl/ctl
sh -c 'echo bindpath /mnt/factotum > /mnt/toolctl/ctl' >[2] /tmp/e.privileged
sh -c 'echo add nosuchtool > /mnt/toolctl/ctl' >[2] /tmp/e.nosuch
sh -c 'echo setperm /n/branch ro > /mnt/toolctl/ctl' >[2] /tmp/e.notbound
cat /tool/paths /tool/tools > /tmp/r.end
cat /mnt/audit/chain > /tmp/chain.grants

# a grant on a machine that has stopped answering: recorded as unknown,
# the server answering meanwhile, and the grant taken back
fn farsrv { listen -A $1 {export /tmp/branch} }
announce $port farsrv
echo $port > /tmp/farport
mount -A tcp!127.0.0.1!^$relay /n/far
cat /n/far/note.txt > /tmp/r.far
echo > /tmp/stall
{echo bindpath /n/far/note.txt ro > /mnt/toolctl/ctl; echo done > /tmp/r.fardone} &
sleep 1
cat /tool/tools > /tmp/r.meanwhile
if {ftest -e /tmp/r.fardone} {echo early > /tmp/r.early}
echo unbindpath /n/far/note.txt > /mnt/toolctl/ctl
cat /tool/paths > /tmp/r.farend
cat /mnt/audit/chain > /tmp/chain.far

echo R done
echo halt > '#c/sysctl'
