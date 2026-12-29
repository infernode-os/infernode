load std expr
port=$1
run /tests/inferno/storefactotum.rc

root=/tmp/brick-ft-test
mkdir -p /mnt/factotum
storefactotum $root/store $port
sleep 1
echo RELOAD-PIN
brick key -d $root/profile
cat /mnt/factotum/ctl
echo FACTOTUM-RELOAD-DONE
echo halt > '#c/sysctl'
