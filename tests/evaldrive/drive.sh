#!/dis/sh
# drive.sh [taskdir]
# The eval scripts with no model: every task of /tests/eval passes with
# its own solution as the agent and fails with an agent that does nothing;
# eval/score, eval/gate and eval/veltrostat on the records; a setting
# from the config file, and one made here over it.
load std
fail=0
fn bad {echo FAIL: $*; fail=1}
evalout=/tmp/evaltest
d=/tmp/evaltest.d
rm -rf $d; mkdir -p $d
dir=/tests/eval
args=$*
if {! ~ $#args 0} {dir=${hd $args}}
cd $dir
for t in * {
	eval/run $t $dir/$t/solution >> $d/ok
	eval/run $t cat >> $d/no
}
n=`{ls | wc -l}
if {! ~ `{grep 'pass=1' $d/ok | wc -l} $n} {bad a solution does not pass its check; grep 'pass=0' $d/ok}
if {! ~ `{grep 'pass=0' $d/no | wc -l} $n} {bad a check passes an agent that did nothing; grep 'pass=1' $d/no}

# score: two runs, one of them failing, are runs=2 pass=1
cat $d/ok $d/no | eval/score > $d/score
if {! ~ `{grep 'runs=2 pass=1$' $d/score | wc -l} $n} {bad score; cat $d/score}

# gate: nothing lost against itself or going up, everything lost going down
if {! eval/gate $d/ok $d/ok > $d/g1} {bad gate same}
if {! eval/gate $d/no $d/ok > $d/g2} {bad gate up}
if {eval/gate $d/ok $d/no > $d/g3} {bad gate down passed}
if {! ~ `{wc -l < $d/g3} $n} {bad gate did not name every task; cat $d/g3}

# settings: from /lib/eval/config, unless set where run is called
echo 'evalout=/tmp/evaltest.cfg' > $d/cfg
t1=`{ls | sed 1q}
@{pctl forkns; bind $d/cfg /lib/eval/config; evalout=(); eval/run $t1 cat > /dev/null}
if {! ftest -d /tmp/evaltest.cfg/$t1} {bad a setting in the config file not taken}
rm -rf /tmp/evaltest.cfg
evalout=/tmp/evaltest
@{pctl forkns; bind $d/cfg /lib/eval/config; eval/run $t1 cat > /dev/null}
if {ftest -d /tmp/evaltest.cfg} {bad the config file taken over a setting made here}

# veltrostat: counts from a trajectory, records with no log as they came
{
	echo 'step 1: read {"path":"/x"} -> error: no such file'
	echo 'step 2: read {"path":"/y"} -> ok'
	echo 'step 2: list {"path":"/"} -> y'
} > $d/log
{echo task'='a pass'='1 secs'='3 log'='$d/log; echo task'='b pass'='0 secs'='1} | eval/veltrostat > $d/stat
if {! grep -s '^task=a .*steps=2 calls=3 toolerr=1$' $d/stat} {bad veltrostat; cat $d/stat}
if {! grep -s '^task=b pass=0 secs=1$' $d/stat} {bad veltrostat changed a record with no log; cat $d/stat}

rm -rf $d $evalout
if {~ $fail 0} {echo EVAL_PASS}
echo DRIVER_DONE
