# client.sh HOST PLAINPORT ENCPORT LABEL -- mount serve.sh's exports on
# HOST and measure them.  LABEL is one word (it is printed in each line).
load std
k=/tmp/xb/keys/default
mkdir -p /tmp/xb/xp /tmp/xb/xe
mount -k $k -C none 'tcp!'^$1^'!'^$2 /tmp/xb/xp
mount -k $k 'tcp!'^$1^'!'^$3 /tmp/xb/xe
/tmp/xb/crossbench.dis remote /tmp/xb/xp ', '^$4^', plain'
/tmp/xb/crossbench.dis remote /tmp/xb/xe ', '^$4^', AES-256-GCM'
unmount /tmp/xb/xp
unmount /tmp/xb/xe
echo clientdone
