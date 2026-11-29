# sdgserve.sh PORT -- serve #c over sdg to other machines, with sdg.sh's
# keys (run sdg.sh first).  The commander's side of the keys, sdg.key,
# sdg.brick and sdg.psk in /tmp/xb/sdgk, is copied to the client, which runs
#	crossbench sdg KEYDIR 'udp!THISHOST!PORT' MNT LABEL
load std
k=/tmp/xb/sdgk
mkdir -p /tmp/xb/cc
bind '#c' /tmp/xb/cc
sdgsrv $k 'udp!*!'^$1 /tmp/xb/cc &
echo sdgserving
