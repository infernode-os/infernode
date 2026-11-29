# serve.sh PLAINPORT ENCPORT -- serve an export of #c to other machines,
# authenticated, plain and AES-256-GCM, for client.sh.  The listeners stay;
# kill them by their pids (ps) when done: they are in process group 1.
load std
k=/tmp/xb/keys/default
listen -k $k -a none 'tcp!*!'^$1 {export '#c'}
listen -k $k 'tcp!*!'^$2 {export '#c'}
echo serving
