load std expr

root=$1
port=$2
run /tests/inferno/storefactotum.rc
mkdir -p /mnt/factotum $root
storefactotum $root/store $port
sleep 1
brick key -d $root/k
brick key -d $root/other
echo TLS-KEYGEN-DONE
echo halt > '#c/sysctl'
