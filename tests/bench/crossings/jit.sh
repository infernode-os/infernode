# jit.sh -- jitbench (v1) and jitbench2 (v2) as docs/arm64-jit's board
# files measure them: three runs with the JIT, then one interpreted
# (/dev/jit 0 before the module loads; native kernel).  Hosted, run each
# under emu -c1 and -c0 instead.  Output in /tmp/xb/j1.* and j2.*.
load std
mkdir -p /tmp/xb
for i in 1 2 3 { jitbench > /tmp/xb/j1.$i.txt >[2=1] }
for i in 1 2 3 { jitbench2 > /tmp/xb/j2.$i.txt >[2=1] }
echo 0 > /dev/jit
jitbench > /tmp/xb/j1.i.txt >[2=1]
jitbench2 > /tmp/xb/j2.i.txt >[2=1]
echo 1 > /dev/jit
echo jitdone > /tmp/xb/jitdone
