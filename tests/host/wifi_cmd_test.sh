#!/bin/sh
#
# wifi_cmd_test.sh -- wifi(1) and a network's name, with no radio.
#
# A name says nothing of who runs a network: anyone in range can offer
# an open one under a name this machine holds a key for, and stronger.
# wifi(1) is run on files laid out as ether4330 and IP serve them
# (ifstats, a clone, the conversation's data with scan's lines, ipifc)
# bound over /net, with a factotum holding a key for "Home Net":
#
#  - scan lists "Home Net" twice, protected and open, where a stronger
#    open access point of that name made the one row read "open";
#  - -n join of the name the key is for is refused, saying why, and the
#    driver is told nothing (it associated in clear); -n -f joins it, and
#    an open network there is no key for is joined as before;
#  - a name with a control character in it is no row of scan, is refused
#    by join and forget, and -r writes no /n/dos/wifi for it (a line
#    break in a name was lines of that file: another passphrase);
#  - a name past 32 bytes is refused.
#
# Runs on any emulator build, headless included.

. "$(dirname "$0")/common.sh"
cd "$ROOT"

[ -x "$EMU" ] || { echo "wifi_cmd_test: SKIP (no emu)"; exit 77; }
[ -f "$ROOT/dis/wifi.dis" ] || { echo "wifi_cmd_test: SKIP (no dis/wifi.dis)"; exit 77; }

dir=$(mktemp -d "$ROOT/.wificmd.XXXXXX")
trap 'rm -rf "$dir"' EXIT
name=${dir##*/}
W="$dir/net"
mkdir -p "$W/ether1/0" "$W/ipifc/0"
printf 'radio: present\nchannel: 5\nessid: Home Net\ncrypt: none\nstatus: associated\n' > "$W/ether1/ifstats"
printf '0\n' > "$W/ether1/clone"
{
	printf '6620e31bd936 5 -31 0 wpa2 Home Net\n'
	printf 'feedface0001 5 -20 0 open Home Net\n'		# the imitation, stronger
	printf 'feedface0002 5 -60 0 open Home Net\n'
	printf 'deadbeef0001 6 -55 0 open Cafe\n'
	printf 'deadbeef0002 1 -40 0 open Bad\033[2JName\n'
	printf 'deadbeef0003 1 -41 0 open Bad\rName\n'
	printf 'deadbeef0004 1 -42 0 wpa2 a-name-of-thirty-three-bytes-long\n'
} > "$W/ether1/0/data"
printf 'device /net/ether1 maxtu 1514\n\t192.168.1.149 /120 192.168.1.0 1 1\n' > "$W/ipifc/0/status"

out=$(with_timeout 150 "$EMU" -c1 -r"$ROOT" /dis/sh.dis -c "
load std
memfs /n
mkdir /n/dos
bind -b /$name/net /net
auth/factotum
echo 'key proto=wpapsk role=client essid=''Home Net'' !password=a-good-passphrase' > /mnt/factotum/ctl
nl='
'
fn ctl { echo R \$1 \`{cat /$name/net/ether1/clone}; echo 0 > /$name/net/ether1/clone }

echo SCAN; wifi scan 1; echo SCANEND
echo 0 > /$name/net/ether1/clone
echo R known \`{wifi known >[2=1]}

echo R open-known \`{wifi -n join Home Net >[2=1]}
ctl ctl-refused
echo R open-forced \`{wifi -n -f join Home Net >[2=1]}
ctl ctl-forced

echo R nl-join \`{echo a-good-passphrase | wifi -r join 'Net'^\$nl^'password theirs' >[2=1]}
echo R nl-open \`{wifi -n join 'Net'^\$nl^'essid Other' >[2=1]}
echo R nl-forget \`{wifi forget 'Net'^\$nl^'x' >[2=1]}
echo R long \`{wifi -n join a-name-of-thirty-three-bytes-long >[2=1]}
echo R wififile \`{ls /n/dos >[2=1]}
ctl ctl-names
echo R force-alone \`{wifi -f join Home Net >[2=1]}

sed 's/Home Net/Cafe/' /$name/net/ether1/ifstats > /tmp/ifs; cp /tmp/ifs /$name/net/ether1/ifstats
echo R open-unknown \`{wifi -n join Cafe >[2=1]}
echo halt > /dev/sysctl" 2>&1 < /dev/null)

fail=0
ok()  { echo "PASS: $1"; }
bad() { echo "FAIL: $1"; fail=1; }
line() { printf '%s\n' "$out" | grep -a "^R $1 " | head -1; }
scan=$(printf '%s\n' "$out" | sed -n '/^SCAN$/,/^SCANEND$/p' | cat -v)

case "$scan" in *"wpa2 Home Net"*) ok "scan: the protected Home Net has a row" ;; *) bad "scan: no protected row for Home Net" ;; esac
case "$scan" in *"-20 5 open Home Net"*) ok "scan: the open one of that name a row of its own, its strongest" ;; *) bad "scan: no open row for Home Net" ;; esac
[ "$(printf '%s\n' "$scan" | grep -c 'Home Net')" = 2 ] && ok "scan: two rows for the name, no more" || bad "scan: rows for Home Net: $(printf '%s\n' "$scan" | grep -c 'Home Net')"
case "$scan" in *Bad*|*thirty-three*) bad "scan: a name that is none listed" ;; *) ok "scan: names with a control character or past 32 bytes not listed" ;; esac
case "$scan" in *"open Cafe"*) ok "scan: an open network there is no key for listed" ;; *) bad "scan: Cafe not listed" ;; esac

case "$(line known)" in *"Home Net"*) ok "factotum holds the key for Home Net" ;; *) bad "wifi known: $(line known)" ;; esac
case "$(line open-known)" in *"holds a key"*) ok "-n join of a name the key is for: refused, saying why" ;; *) bad "-n join of a known name: $(line open-known)" ;; esac
[ "$(line ctl-refused)" = "R ctl-refused 0" ] && ok "and the driver told nothing" || bad "the driver was told: $(line ctl-refused)"
case "$(line open-forced)" in *"joined Home Net"*) ok "-n -f joins it" ;; *) bad "-n -f: $(line open-forced)" ;; esac
case "$(line ctl-forced)" in *"essid"*"Home Net"*) ok "and the driver is told the name" ;; *) bad "-n -f told the driver: $(line ctl-forced)" ;; esac
for t in nl-join nl-open nl-forget; do
	case "$(line $t)" in *"no control character"*) ok "$t: a name with a line break refused" ;; *) bad "$t: $(line $t)" ;; esac
done
case "$(line long)" in *"1 to 32 bytes"*) ok "a name of 33 bytes refused" ;; *) bad "long name: $(line long)" ;; esac
printf '%s\n' "$out" | grep -aqx 'R wififile' && ok "no /n/dos/wifi written for a name that is none" || bad "/n/dos holds: $(printf '%s\n' "$out" | grep -a '^R wififile')"
[ "$(line ctl-names)" = "R ctl-names 0" ] && ok "and the driver told nothing of them" || bad "the driver was told: $(line ctl-names)"
case "$(line force-alone)" in *usage*) ok "-f without -n is usage" ;; *) bad "-f alone: $(line force-alone)" ;; esac
case "$(line open-unknown)" in *"joined Cafe"*) ok "-n join of a name with no key: joined, as before" ;; *) bad "-n join Cafe: $(line open-unknown)" ;; esac

[ $fail = 0 ] || printf '%s\n' "$out" | cat -v | tail -40
exit $fail
