#!/dis/sh
# A venti store for certified callers alone (ventisrv(8), EXAMPLES).
#	sh front.sh cert address store
# listen(1) authenticates each, and passes what is said both ways.
load std
store=$3
listen -k $1 $2 {
	load std
	near=$net
	dial -A $store {
		{cat <[0=3]; echo hangup > $net/ctl} &
		cat >[1=3]
		echo hangup > $near/ctl
	} <[3=0]
}
