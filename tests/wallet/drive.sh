#!/dis/sh.dis
#
# wm/wallet under wm/wm on a wallet of files, for
# tests/host/wm_wallet_test.sh: drive.sh dir.  bob's balance is a plain
# file, alice's takes two seconds to answer, and ctl refuses everything.
#
load std file2chan
D=$1
W=/mnt/wallet

mkdir -p $W
memfs $W
for(a in alice bob) {
	mkdir $W/$a
	echo ethereum > $W/$a/chain
	echo 0x^$a > $W/$a/address
	echo -n > $W/$a/history
}
{echo alice; echo bob} > $W/accounts
echo -n > $W/pending
echo '2 USDC,2 ETH' > $W/bob/balance
echo 'name Base' > $W/network
# nothing can be made in a directory once file2chan has a file in it
file2chan $W/alice/balance {sleep 2; rreadone '1 USDC,1 ETH'} {rerror 'read only'}
file2chan $W/ctl {rreadone ''} {rerror 'permission denied'}

fn click { echo m $1 $2 1 > /dev/pointer; echo m $1 $2 0 > /dev/pointer; sleep 1 }
fn alice { click 60 16 }
fn bob { click 60 38 }
fn shot { scap $D/$1.img; echo R $1 }

wm/wallet &
sleep 3
bob; shot base
echo 'name Ethereum Sepolia' > $W/network
bob; shot sepolia
# another network chosen from the menu, which ctl refuses
echo m 340 22 1 > /dev/pointer; sleep 1
echo m 340 40 1 > /dev/pointer; sleep 1
echo m 340 40 0 > /dev/pointer; sleep 1
echo m 60 300 0 > /dev/pointer; sleep 1; shot refused
# alice's balance comes after bob is chosen
alice; bob
sleep 3; shot late
echo R done
echo halt > '#c/sysctl'
