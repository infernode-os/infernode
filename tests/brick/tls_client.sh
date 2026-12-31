load std expr

root=$1
profile=$2
cert=$3
pin=$4
addr=$5
port=$6
run /tests/inferno/storefactotum.rc
mkdir -p /mnt/factotum
storefactotum $root/store $port
sleep 1
if {~ $profile -} {
	/dis/tests/tlspinclient.dis -p $pin $addr
} {
	if {~ $cert -} {
		/dis/tests/tlspinclient.dis -d $profile -p $pin $addr
	} {
		/dis/tests/tlspinclient.dis -d $profile -c $cert -p $pin $addr
	}
}
echo halt > '#c/sysctl'
