load std expr
port=$1
run /tests/inferno/storefactotum.rc

root=/tmp/brick-ft-test
mkdir -p /mnt/factotum $root/savebrick/config $root/saveprofile
# The keys already in the secstore cannot be read, so nothing may be saved
# over them.  Factotum starts empty, but sync must return that error.
auth/secstore-setup -k testpass123 -u keeper -s $root/savestore >/dev/null
echo damaged > $root/savestore/keeper/factotum
storefactotum $root/savestore $port
sleep 1
echo 3333333333333333333333333333333333333333333333333333333333333333 > $root/savebrick/config/spki
echo 'pub 4444444444444444444444444444444444444444444444444444444444444444' > $root/savebrick/config/sdg
echo D2-UNCHANGED > $root/savebrick/config/d2
echo PEER-UNCHANGED > $root/savebrick/config/peer
if {brick pair -d $root/saveprofile $root/savebrick} {
	echo BAD-SAVE-PAIR-SUCCEEDED
} {
	echo PAIR-SAVE-REFUSED
}
if {ftest -e $root/saveprofile/pair.lock} {echo BAD-SAVE-PAIR-LOCK} {echo NO-SAVE-PAIR-LOCK}
echo SAVE-PEER `{cat $root/savebrick/config/peer}
echo SAVE-SDG `{cat $root/savebrick/config/sdg}
echo SAVE-D2 `{cat $root/savebrick/config/d2}
echo FACTOTUM-SAVEFAIL-DONE
echo halt > '#c/sysctl'
