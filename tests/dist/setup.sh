#!/dis/sh
# tests/host/distboot_test.sh: its releases ($1/rel1 to rel3, each with a
# dis) archived into a venti of the test's own.  Writes $1/score1 to 3.
load std
d=$1
mkdir -p $d/venti
touch $d/venti/data $d/venti/index
ventisrv -b -d $d/venti/data -i $d/venti/index -r 'tcp!127.0.0.1!17035' -w 'tcp!127.0.0.1!17036' 8589934592 8192 >[2] /dev/null
for r in 1 2 3 {
	cd $d/rel$r
	vacput -a 'tcp!127.0.0.1!17036' dis > $d/score$r
}
