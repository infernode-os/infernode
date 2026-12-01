# loop.sh -- 9P over TCP on this machine's loopback, authenticated, plain
# (-a none) and encrypted (AES-256-GCM, the default): an export of #c
# served by listen(1), mounted, and measured by crossbench remote.
load std
k=/tmp/xb/keys/default
listen -k $k -a none 'tcp!127.0.0.1!17461' {export '#c'}
listen -k $k 'tcp!127.0.0.1!17462' {export '#c'}
sleep 1
mkdir -p /tmp/xb/xp /tmp/xb/xe
mount -k $k -C none 'tcp!127.0.0.1!17461' /tmp/xb/xp
mount -k $k 'tcp!127.0.0.1!17462' /tmp/xb/xe
/tmp/xb/crossbench.dis remote /tmp/xb/xp ', TCP loopback, plain'
/tmp/xb/crossbench.dis remote /tmp/xb/xe ', TCP loopback, AES-256-GCM'
echo loopdone
