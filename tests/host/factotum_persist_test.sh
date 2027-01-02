#!/bin/sh
#
# tests/host/factotum_persist_test.sh
#
# auth/factotum's keys, saved to secstore and read back by another
# factotum:
#   - more than 64K of them.
#   - a value with a blank in it, a quote in it, and one that looks like
#     more attributes. Values were written bare, so each was read back as
#     a shorter value and attributes of its own invention.
#   - a key with a line break in it is refused: keys are kept a line each.
#
# Skips (exit 77) with no emulator.
#
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
[ -f "$ROOT/dis/auth/factotum.dis" ] || { echo "SKIP: dis/auth/factotum.dis not built"; exit 77; }

DIR="$ROOT/tmp/factotum_persist.$$"
GDIR="/tmp/factotum_persist.$$"
mkdir -p "$DIR"
trap 'rm -rf "$DIR"' EXIT

start="load std expr
run /tests/inferno/storefactotum.rc
storefactotum $GDIR/store $(freeport)"

# thirty keys of 3500 bytes each: 105K
long=$(awk 'BEGIN{for(i=0;i<3400;i++) printf "x"; print ""}')
{
	echo "$start"
	echo "sleep 1"
	i=0
	while [ $i -lt 30 ]; do
		echo "echo 'key proto=pass service=big$i user=u$i !password=$long' > /mnt/factotum/ctl"
		i=$((i+1))
	done
	cat <<'INFERNO'
echo 'key proto=pass service=blank user=''bob smith'' !password=''pass word''' > /mnt/factotum/ctl
echo 'key proto=pass service=quote user=''it''''s'' !password=x' > /mnt/factotum/ctl
echo 'key proto=pass service=inject user=''eve !password=evil role=admin'' !password=real' > /mnt/factotum/ctl
echo 'key proto=pass service=plain user=alice !password=x' > /mnt/factotum/ctl
echo 'key proto=pass service=brief user=alice save=no !password=x' > /mnt/factotum/ctl
echo '--- phase1 keys ---'
cat /mnt/factotum/ctl | sed 's/!password=x*/!password=X/'
echo 'sync' > /mnt/factotum/ctl
sleep 1
echo '--- phase1 done ---'
echo halt > '#c/sysctl'
INFERNO
} > "$DIR/phase1.sh"

cat > "$DIR/phase2.sh" <<INFERNO
$start
sleep 1
echo '--- phase2 keys ---'
cat /mnt/factotum/ctl
echo '--- phase2 done ---'
echo halt > '#c/sysctl'
INFERNO

OUT1=$(with_timeout 60 "$EMU" -r"$ROOT" -c1 sh "$GDIR/phase1.sh" 2>&1 < /dev/null || true)
rc=0
bad() { echo "FAIL: $1"; rc=1; }
ok() { echo "PASS: $1"; }

if echo "$OUT1" | grep -q -- '--- phase1 done ---'; then
	ok "thirty-four keys given to factotum and saved"
else
	bad "the first factotum did not finish: $(echo "$OUT1" | tail -3 | cut -c1-200)"
fi
size=$(wc -c < "$DIR/store/keeper/factotum" 2>/dev/null | tr -d ' ')
if [ "${size:-0}" -gt 65536 ]; then
	ok "the saved file is $size bytes, more than 64K"
else
	bad "the saved file is ${size:-missing} bytes: not the test it was meant to be"
fi

OUT2=$(with_timeout 60 "$EMU" -r"$ROOT" -c1 sh "$GDIR/phase2.sh" 2>&1 < /dev/null || true)
KEYS=$(echo "$OUT2" | awk '/^--- phase2 keys ---$/{f=1;next} /^--- phase2 done ---$/{f=0} f')
n=$(echo "$KEYS" | grep -c 'proto=pass')
if [ "$n" = 34 ]; then
	ok "a second factotum reads all 34 back"
else
	bad "a second factotum has $n keys of 34: $(echo "$OUT2" | grep -v 'proto=pass' | tail -3 | cut -c1-160)"
fi
line() { echo "$KEYS" | grep "service=$1 " | head -1; }
if line blank | grep -q "user='bob smith'" && [ "$(line blank | tr ' ' '\n' | grep -cx 'smith')" = 0 ]; then
	ok "a value with a blank in it is one value"
else
	bad "service=blank came back as: $(line blank | cut -c1-160)"
fi
if line quote | grep -q "user='it''s'"; then
	ok "a value with a quote in it is itself"
else
	bad "service=quote came back as: $(line quote | cut -c1-160)"
fi
if line inject | grep -q "user='eve !password=evil role=admin'" && [ "$(line inject | tr ' ' '\n' | grep -cx 'role=admin')" = 0 ]; then
	ok "a value that looks like attributes is a value"
else
	bad "service=inject came back as: $(line inject | cut -c1-200)"
fi
if echo "$OUT1" | grep -q 'service=brief' && ! line brief | grep -q .; then
	ok "a key with save=no is held and not saved"
else
	bad "service=brief: $(echo "$OUT1" | grep -c service=brief) held, came back as: $(line brief | cut -c1-160)"
fi
if line plain | grep -q "user=alice "; then
	ok "a plain value is written as it was"
else
	bad "service=plain came back as: $(line plain | cut -c1-160)"
fi

# A save that cannot be made is an answer. With no random numbers there
# is no nonce: the thread that saves raised an exception and ended, the
# writer of "sync" waited for an answer that never came, and factotum's
# one loop, waiting with it, served nothing more.
cat > "$DIR/phase3.sh" <<INFERNO
$start
sleep 1
bind /dev/null /dev/random
sleep 1
echo 'key proto=pass service=p3 user=u3 !password=x' > /mnt/factotum/ctl
echo sync > /mnt/factotum/ctl
echo P3-sync: \$status.
echo sync > /mnt/factotum/ctl
echo P3-again: \$status.
echo P3-keys: \`{cat /mnt/factotum/ctl}
echo '--- phase3 done ---'
echo halt > '#c/sysctl'
INFERNO
OUT3=$(with_timeout 30 "$EMU" -r"$ROOT" -c1 sh "$GDIR/phase3.sh" 2>&1 < /dev/null || true)
if echo "$OUT3" | grep -q '^P3-sync: ..*\.$' && echo "$OUT3" | grep -q '^P3-again: ..*\.$'; then
	ok "with no random numbers a sync is answered, with an error, each time"
else
	bad "sync with no /dev/random: $(echo "$OUT3" | grep -v fsqid | tail -3 | cut -c1-200 | tr '\n' '|')"
fi
if echo "$OUT3" | grep -q '^P3-keys: .*service=p3'; then
	ok "and factotum still serves its keys"
else
	bad "factotum after a save that failed: $(echo "$OUT3" | grep -v fsqid | tail -3 | cut -c1-200 | tr '\n' '|')"
fi
OUT2=$(with_timeout 60 "$EMU" -r"$ROOT" -c1 sh "$GDIR/phase2.sh" 2>&1 < /dev/null || true)
[ "$(echo "$OUT2" | grep -c "service=big")" = 30 ] && ok "and what was saved before is as it was" || bad "a save with no random numbers changed the store"

# Keys in the store that cannot be read are not written over.
F="$DIR/store/keeper/factotum"
cp "$F" "$DIR/whole"; head -c 40 "$DIR/whole" > "$F"; cp "$F" "$DIR/cut"
cat > "$DIR/phase4.sh" <<INFERNO
$start
sleep 1
echo 'key proto=pass service=new user=u !password=x' > /mnt/factotum/ctl
echo sync > /mnt/factotum/ctl
echo P4-sync: \$status.
echo P4-store: \`{cat /mnt/factotum/secstore}
echo P4-keys: \`{cat /mnt/factotum/ctl}
echo halt > '#c/sysctl'
INFERNO
OUT4=$(with_timeout 30 "$EMU" -r"$ROOT" -c1 sh "$GDIR/phase4.sh" 2>&1 < /dev/null || true)
cmp -s "$F" "$DIR/cut" && ok "keys that could not be read are not written over" || bad "the damaged file was written over"
echo "$OUT4" | grep -q '^factotum: secstore: .*nothing will be saved' && echo "$OUT4" | grep -q '^P4-sync: ..*\.$' && echo "$OUT4" | grep -q '^P4-store: notsaving' && ok "which is said at the start, by sync and by the secstore file" || bad "a damaged store: $(echo "$OUT4" | grep -v fsqid | tail -4 | cut -c1-200 | tr '\n' '|')"
echo "$OUT4" | grep -q '^P4-keys: .*service=new' && ok "and factotum still serves the keys it is given" || bad "factotum with a damaged store has no key"
exit $rc
