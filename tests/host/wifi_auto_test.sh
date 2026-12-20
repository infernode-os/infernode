#!/bin/sh
#
# wifi_auto_test.sh -- wifi(1)'s auto, and the address after a join to
# another network, with no radio.
#
# wifi(1) is run on files laid out as ether4330 and IP serve them
# (ifstats, a clone, the conversation's data with scan's lines, an IP
# interface on ether1 with an address and a ctl) bound over /net, with
# tests/wifi_fakewpa.b bound over /dis/ip/wpa.dis as the supplicant, and
# a factotum:
#
#  - with no key in factotum, auto joins nothing and says so;
#  - with the radio joined, auto leaves it, and writes nothing to it;
#  - with a supplicant at work on a network in range, auto leaves it to
#    it (two supplicants on one radio and neither finishes);
#  - with one at work on a network not in range, auto joins the
#    strongest protected network in range a key is held for: not a
#    stronger network there is no key for, not an open one under the
#    known name; the old supplicant stopped; the IP interface the last
#    network gave unbound and the DHCP client holding its ctl stopped;
#  - a join to the network the radio holds keeps the interface and its
#    client; a join to another drops them;
#  - with no known network in range, auto joins nothing and says so.
#
# Runs on any emulator build, headless included.

. "$(dirname "$0")/common.sh"
cd "$ROOT"

[ -x "$EMU" ] || { echo "wifi_auto_test: SKIP (no emu)"; exit 77; }
for f in dis/wifi.dis dis/tests/wifi_fakewpa.dis dis/auth/factotum.dis dis/memfs.dis; do
	[ -f "$ROOT/$f" ] || { echo "wifi_auto_test: SKIP (no $f)"; exit 77; }
done

dir=$(mktemp -d "$ROOT/.wifiauto.XXXXXX")
trap 'rm -rf "$dir"' EXIT
name=${dir##*/}
W="$dir/net"
mkdir -p "$W/ether1/0" "$W/ipifc/0"
printf 'radio: present\nchannel: 5\nessid: Home Net\ncrypt: ccmp\nstatus: associated\n' > "$dir/assoc"
printf 'radio: present\nchannel: 0\nessid: \ncrypt: none\nstatus: unassociated\n' > "$dir/unassoc"
cp "$dir/unassoc" "$W/ether1/ifstats"
printf '0\n' > "$W/ether1/clone"
{
	printf '6620e31bd936 5 0 -31 wpa2 Home Net\n'
	printf 'feedface0001 5 0 -20 open Home Net\n'		# an imitation, stronger
	printf 'cafe00000001 11 0 -15 wpa2 Stranger\n'		# stronger, no key
	printf '6620e31bd937 36 0 -45 wpa2 Work\n'
} > "$dir/inrange"
{
	printf 'feedface0001 5 0 -20 open Home Net\n'
	printf 'cafe00000001 11 0 -15 wpa2 Stranger\n'
} > "$dir/away"
cp "$dir/inrange" "$W/ether1/0/data"
printf 'device /net/ether1 maxtu 1514\n\t10.9.9.149 /120 10.9.9.0 1 1\n' > "$W/ipifc/0/status"
: > "$W/ipifc/0/ctl"
mkdir -p "$ROOT/tmp"	# memfs mounts on it; a fresh tree has none

N=/$name/net
out=$(with_timeout 300 "$EMU" -c1 -r"$ROOT" /dis/sh.dis -c "
load std
memfs /tmp
bind -b $N /net
bind /dis/tests/wifi_fakewpa.dis /dis/ip/wpa.dis
auth/factotum
fn reset { echo 0 > $N/ether1/clone; cp /$name/\$1 $N/ether1/ifstats }
fn alive { if {ftest -e /prog/\$1/status} {echo yes} {echo no} }

reset unassoc
echo R nokeys \`{wifi auto >[2=1]}

echo 'key proto=wpapsk role=client essid=''Home Net'' !password=a-good-passphrase' > /mnt/factotum/ctl
echo 'key proto=wpapsk role=client essid=Work !password=another-passphrase' > /mnt/factotum/ctl

reset assoc
echo R already \`{wifi auto >[2=1]}
echo R already-ctl \`{cat $N/ether1/clone}

reset unassoc
echo -n > $N/ether1/hang
/dis/ip/wpa.dis -s 'Home Net' /net/ether1 >[2] /tmp/wpa.log &
busy=\$apid
sleep 1
echo R busy \`{wifi auto >[2=1]}
echo R busy-alive \`{alive \$busy}
kill \$busy >[2] /dev/null

reset unassoc
/dis/ip/wpa.dis -s Elsewhere /net/ether1 >[2] /tmp/wpa.log &
away=\$apid
sleep 1
rm $N/ether1/hang
sleep 3600 < $N/ipifc/0/ctl &
holder=\$apid
sleep 1
echo AUTO; wifi auto >[2=1]; echo AUTOEND
echo R joined-essid \`{grep essid $N/ether1/ifstats}
echo R away-alive \`{alive \$away}
echo R holder-alive \`{alive \$holder}
echo R ipifc-ctl \`{cat $N/ipifc/0/ctl}

echo -n > $N/ipifc/0/ctl
echo 0 > $N/ether1/clone
sleep 3600 < $N/ipifc/0/ctl &
holder2=\$apid
sleep 1
echo R same \`{echo | wifi join Home Net >[2=1]}
echo R same-ctl \`{cat $N/ipifc/0/ctl}
echo R same-holder \`{alive \$holder2}

echo 0 > $N/ether1/clone
echo R other \`{echo | wifi join Work >[2=1]}
echo R other-ctl \`{cat $N/ipifc/0/ctl}
echo R other-holder \`{alive \$holder2}

kill Wpa >[2] /dev/null
cp /$name/away $N/ether1/0/data
reset unassoc
echo R none \`{wifi auto >[2=1]}
echo R none-essid \`{grep status $N/ether1/ifstats}
echo halt > /dev/sysctl" 2>&1 < /dev/null)

fail=0
ok()  { echo "PASS: $1"; }
bad() { echo "FAIL: $1"; fail=1; }
line() { printf '%s\n' "$out" | grep -a "^R $1 " | head -1; }
auto=$(printf '%s\n' "$out" | sed -n '/^AUTO$/,/^AUTOEND$/p')

case "$(line nokeys)" in *"no network known"*) ok "no key in factotum: nothing joined, said" ;; *) bad "no keys: $(line nokeys)" ;; esac
case "$(line already)" in *"joined Home Net already"*) ok "the radio joined: left as it is" ;; *) bad "joined: $(line already)" ;; esac
[ "$(line already-ctl)" = "R already-ctl 0" ] && ok "and nothing written to it" || bad "written to the radio: $(line already-ctl)"
case "$(line busy)" in *"leaving Home Net to the supplicant"*) ok "a supplicant at work on a network in range: left to it" ;; *) bad "busy: $(line busy)" ;; esac
[ "$(line busy-alive)" = "R busy-alive yes" ] && ok "and that supplicant still running" || bad "the supplicant at work: $(line busy-alive)"

case "$auto" in *"joining Home Net (signal -31)"*) ok "auto: the strongest protected network a key is held for chosen" ;; *) bad "auto chose: $auto" ;; esac
case "$auto" in *Stranger*) bad "auto tried a network there is no key for" ;; *) ok "auto: a stronger network with no key not tried" ;; esac
case "$auto" in *"signal -20"*) bad "auto tried the open imitation" ;; *) ok "auto: the open network under the known name not tried" ;; esac
case "$auto" in *"joined Home Net"*) ok "auto: joined" ;; *) bad "auto did not join: $auto" ;; esac
case "$auto" in *"dropped the last network's address"*) ok "auto: the last network's address dropped" ;; *) bad "auto kept the old address: $auto" ;; esac
case "$(line joined-essid)" in *"Home Net"*) ok "the radio holds Home Net" ;; *) bad "the radio holds: $(line joined-essid)" ;; esac
[ "$(line away-alive)" = "R away-alive no" ] && ok "the supplicant for a network not in range stopped" || bad "the old supplicant: $(line away-alive)"
[ "$(line holder-alive)" = "R holder-alive no" ] && ok "the DHCP client holding the old interface stopped" || bad "the holder of the old interface: $(line holder-alive)"
case "$(line ipifc-ctl)" in *unbind*) ok "the old IP interface unbound" ;; *) bad "the old interface was told: $(line ipifc-ctl)" ;; esac

case "$(line same)" in *"joined Home Net"*) ok "a join to the network held: joined" ;; *) bad "same network: $(line same)" ;; esac
printf '%s\n' "$out" | grep -aqx 'R same-ctl' && ok "and its interface kept" || bad "same network, interface told: $(printf '%s\n' "$out" | grep -a '^R same-ctl')"
[ "$(line same-holder)" = "R same-holder yes" ] && ok "and its DHCP client kept" || bad "same network, client: $(line same-holder)"
case "$(line other)" in *"joined Work"*"dropped"*) ok "a join to another network: the interface dropped" ;; *) bad "other network: $(line other)" ;; esac
case "$(line other-ctl)" in *unbind*) ok "and unbound" ;; *) bad "other network, interface told: $(line other-ctl)" ;; esac
[ "$(line other-holder)" = "R other-holder no" ] && ok "and its DHCP client stopped" || bad "other network, client: $(line other-holder)"

case "$(line none)" in *"no known network in range"*) ok "no known network in range: nothing joined, said" ;; *) bad "none in range: $(line none)" ;; esac
case "$(line none-essid)" in *unassociated*) ok "and the radio left unjoined" ;; *) bad "none in range, radio: $(line none-essid)" ;; esac

[ $fail = 0 ] || printf '%s\n' "$out" | tail -60
exit $fail
