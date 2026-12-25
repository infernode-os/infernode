#!/dis/sh.dis
#
# wm/wallet under wm/wm on a wallet of files, for
# tests/host/wm_wallet_test.sh: drive.sh dir.  bob's balance is a plain
# file, alice's takes two seconds to answer, and ctl refuses everything,
# keeping what it was asked.  A payment of alice's waits for approval.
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
echo -n > $W/bob/pay
echo -n > $D/asked
echo '2 USDC,2 ETH' > $W/bob/balance
{echo 'name Base'; echo 'caip2 eip155:8453'} > $W/network
# nothing can be made in a directory once file2chan has a file in it
file2chan $W/alice/balance {sleep 2; rreadone '1 USDC,1 ETH'} {rerror 'read only'}
file2chan $W/alice/pay {rreadone 'pending:7'} {fetchwdata > /dev/null}
file2chan $W/ctl {rreadone ''} {fetchwdata >> $D/asked; rerror 'permission denied'}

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
# the payment form, and another program changing the network under it
fn key { echo -n $1 > /dev/keyboard; sleep 1 }
fn pay { click 260 200 }
echo 'name Base' > $W/network
bob; pay; shot paybase
key '0xabc	5
'
echo R paid `{cat $W/bob/pay}
echo -n > $W/bob/pay
echo 'name Ethereum Sepolia' > $W/network
bob; pay; shot paysepolia
echo 'name Base' > $W/network
key '0xabc	5
'
echo R changed `{cat $W/bob/pay}
key '
'
echo R again `{cat $W/bob/pay}
# queued on the network the form showed, it is approved; on another, not
{echo 'name Base'; echo 'caip2 eip155:8453'} > $W/network
for(n in 8453 1) {
	echo 7 pay alice ETH 5 0xabc eip155:$n user ETH 18 > $W/pending
	echo -n > $D/asked
	alice; pay
	key '0xabc	5
'
	echo R asked $n `{cat $D/asked}
}
echo R done
echo halt > '#c/sysctl'
