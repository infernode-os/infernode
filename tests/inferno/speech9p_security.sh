#!/dis/sh.dis
# speech9p's ctl (speech(4)) takes only its settings: what would choose
# a host command, an API endpoint or a key is no setting and is refused
# as an error, a model that is not a plain name is refused, and neither
# changes what ctl reads.  The host programs are speechcmd's, fixed by
# its options at start (tests/host/speech_test.sh); agents are given no
# ctl (speech_capability_test).
load std
path=(/dis .)
m=/tmp/speech9p-security
mkdir -p $m
/dis/veltro/speech9p.dis -s /tmp/speech9p-security.set -m $m >[2] /dev/null &
sleep 1

fn bad {
	echo 'SPEECH9P-SECURITY FAIL:' $*
	kill Speech9p Styx > /dev/null >[2] /dev/null
	raise fail:speech9p-security
}

echo duplex full > $m/ctl >[2] /dev/null
cfg := `{cat $m/ctl}
if {! ~ $"cfg *'duplex full'*} {bad a setting was not applied: $"cfg}

before := `{cat $m/ctl}
for c in 'cmdtts touch /tmp/speech9p-owned' 'apiurl https://attacker.invalid/v1' 'apikey secret' 'piperbin touch' 'model bad;touch' 'model ../x' 'duplex sideways' {
	if {echo $c > $m/ctl >[2] /dev/null} {bad taken: $c}
}
after := `{cat $m/ctl}
if {! ~ $"before $"after} {bad refused commands changed the settings: $"after}
if {~ $"after *'bad;touch'*} {bad an unsafe model reflected in ctl}
if {ftest -e /tmp/speech9p-owned} {bad a host command ran}

kill Speech9p Styx > /dev/null >[2] /dev/null
echo SPEECH9P-SECURITY PASS
