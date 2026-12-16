# sdg.sh -- 9P over sdg(2) (Noise IKpsk2 over UDP) on this machine's
# loopback: sdgsrv(8) serving an export of #c, keys made in /tmp/xb/sdgk
# by sdgsrv -g the first time.
load std
k=/tmp/xb/sdgk
mkdir -p $k /tmp/xb/cc
ftest -e $k/sdgsrv.key || sdgsrv -g $k
bind '#c' /tmp/xb/cc
sdgsrv $k 'udp!127.0.0.1!17481' /tmp/xb/cc &
sleep 2
/tmp/xb/crossbench.dis sdg $k 'udp!127.0.0.1!17481' /tmp/xb/xs ', sdg (UDP) loopback'
echo sdgdone
