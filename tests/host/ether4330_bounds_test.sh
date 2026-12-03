#!/bin/sh
# The Pi's Wi-Fi radio is a computer of its own, and what its firmware
# sends up is its word.  A control response's command header is where the
# response's own header says only if that much was received; a response is
# a command's answer only if it carries that command's id, which is 16 bits
# on the wire and in the driver; a file named as firmware is uploaded only
# as far as the radio's RAM goes.
#
# rspcmdoff and fwfits are extracted from os/bcm/ether4330.c and run; the
# rest is checked in the source.  No emulator has this radio.

ROOT=${ROOT:-$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)}
SRCFILE=$ROOT/os/bcm/ether4330.c
PASSED=0
FAILED=0

pass() { echo "PASS: $1"; PASSED=$((PASSED+1)); }
fail() { echo "FAIL: $1"; FAILED=$((FAILED+1)); }

[ -f "$SRCFILE" ] || { echo "ERROR: $SRCFILE not found" >&2; exit 1; }
CC=$(command -v cc 2>/dev/null || command -v clang 2>/dev/null)
if [ -z "$CC" ]; then
	echo "SKIP: no C compiler"
	exit 0
fi

BUILD=$(mktemp -d)
trap 'rm -rf "$BUILD"' EXIT HUP INT TERM

{ echo 'static int'; awk '/^fwfits\(/,/^}/' "$SRCFILE"
  echo 'static int'; awk '/^rspcmdoff\(/,/^}/' "$SRCFILE"; } > "$BUILD/fw.inc"
{ awk '/^struct Sdpcm$/,/^};/' "$SRCFILE"; awk '/^struct Cmd$/,/^};/' "$SRCFILE"; } > "$BUILD/wire.inc"

if grep -q 'fwfits' "$BUILD/fw.inc" && grep -q 'rspcmdoff' "$BUILD/fw.inc"; then
	cat > "$BUILD/test.c" <<'EOF'
#include <stdio.h>
typedef unsigned char uchar;
typedef unsigned int u32int;
typedef unsigned long long uvlong;
typedef struct Sdpcm Sdpcm;
typedef struct Cmd Cmd;
#include "wire.inc"
#include "fw.inc"
int
main(void)
{
	long blen, need;
	int doff, bad = 0, got, want;
	enum { H = sizeof(Sdpcm), C = sizeof(Cmd) };

	if(H != 12 || C != 16){ printf("  wire structures are %d and %d bytes\n", (int)H, (int)C); bad++; }

	/* every block length, every offset a byte can hold, several answers */
	for(blen = 0; blen <= 2048; blen++)
	for(doff = 0; doff <= 255; doff++)
	for(need = 0; need <= 256; need += 127){
		got = rspcmdoff(blen, doff, need);
		want = (doff >= H && blen >= doff + C + need) ? doff : -1;
		if(got != want){ if(bad++ < 5) printf("  block %ld offset %d need %ld: %d\n", blen, doff, need, got); }
		/* whatever it returns, the Cmd and the answer lie inside the block */
		if(got >= 0 && got + C + need > blen){ if(bad++ < 5) printf("  past the block\n"); }
	}
	if(rspcmdoff(2048, 12, -1) != -1){ printf("  negative need accepted\n"); bad++; }

	/* firmware against a 512K dongle */
	{
		u32int ram = 512*1024;
		if(!fwfits(ram, 0, 2048) || !fwfits(ram, ram-2048, 2048) || fwfits(ram, ram-2047, 2048)
		|| fwfits(ram, ram, 4) || !fwfits(ram, ram, 0) || fwfits(ram, -4, 8) || fwfits(ram, 0, -1)
		|| fwfits(ram, 0x7FFFFFFF, 0x7FFFFFFF) || fwfits(0, 0, 4)){
			printf("  fwfits edges\n"); bad++;
		}
	}
	return bad != 0;
}
EOF
	if "$CC" -std=c99 -Wall -Wno-unused-function -I"$BUILD" -o "$BUILD/test" "$BUILD/test.c" 2> "$BUILD/cc.err" &&
	   "$BUILD/test" > "$BUILD/run.out" 2>&1; then
		pass "a response's command header and answer lie inside what was received; an upload inside the RAM"
	else
		fail "rspcmdoff/fwfits: $(cat "$BUILD/cc.err" "$BUILD/run.out" 2>/dev/null | head -4 | tr '\n' ' ')"
	fi
else
	fail "ether4330.c has no rspcmdoff/fwfits: the firmware's offsets and a file's length are taken as given"
fi

awk '/^wlcmd\(/,/^}/' "$SRCFILE" > "$BUILD/wlcmd.c"
awk '/^rproc\(/,/^}/' "$SRCFILE" > "$BUILD/rproc.c"
awk '/^upload\(/,/^}/' "$SRCFILE" > "$BUILD/upload.c"
awk '/^wlreadpkt\(/,/^}/' "$SRCFILE" > "$BUILD/readpkt.c"

# wlcmd checks the answer before it reads status or copies the result.
chk=$(grep -n 'rspcmdoff(BLEN(v.b), p->doffset, write? 0 : rlen)' "$BUILD/wlcmd.c" | head -1 | cut -d: -f1)
st=$(grep -n 'q->status\[0\]' "$BUILD/wlcmd.c" | head -1 | cut -d: -f1)
cp=$(grep -n 'memmove(res, q + 1, rlen)' "$BUILD/wlcmd.c" | head -1 | cut -d: -f1)
idc=$(grep -n '!= id)' "$BUILD/wlcmd.c" | head -1 | cut -d: -f1)
if [ -n "$chk" ] && [ -n "$st" ] && [ -n "$cp" ] && [ -n "$idc" ] && [ "$chk" -lt "$st" ] && [ "$idc" -lt "$cp" ]; then
	pass "wlcmd bounds the answer and matches its id before using it"
else
	fail "wlcmd reads the firmware's answer at an unchecked offset"
fi

# a parked answer is discarded before a command is sent, and replaced under a lock.
snd=$(grep -n 'packetrw(1, v.b->rp, len)' "$BUILD/wlcmd.c" | head -1 | cut -d: -f1)
dis=$(grep -n 'ctl->rsp = nil;' "$BUILD/wlcmd.c" | head -1 | cut -d: -f1)
if [ -n "$snd" ] && [ -n "$dis" ] && [ "$dis" -lt "$snd" ] &&
   grep -q 'lock(&ctl->rsplock)' "$BUILD/rproc.c" && grep -q 'freeb(ob)' "$BUILD/rproc.c"; then
	pass "a late or second answer is never taken for the next command's"
else
	fail "a late answer stays parked for the next command"
fi

# rproc finds the Cmd by the response's own offset, and the id is 16 bits both sides.
if grep -q 'rspcmdoff(BLEN(b), p->doffset, 0)' "$BUILD/rproc.c" &&
   grep -qE '^[[:space:]]*ushort[[:space:]]+reqid;' "$SRCFILE" &&
   ! grep -qE '^[[:space:]]*short[[:space:]]+reqid;' "$SRCFILE"; then
	pass "the request id is unsigned 16 bits, as on the wire"
else
	fail "the request id is a signed short: commands stop matching after 32767"
fi

# the NVRAM buffer has room for what condense appends; firmware is bounded by RAM.
if grep -q 'malloc(isconfig? Cfgmax+8 : Uploadsz)' "$BUILD/upload.c" &&
   [ "$(grep -c 'fwfits(ctl->socramsize, off,' "$BUILD/upload.c")" -eq 2 ]; then
	pass "upload leaves room for the NVRAM's terminators and stops at the end of RAM"
else
	fail "upload writes past its buffer or past the radio's RAM"
fi

# no wait on the radio is unbounded.
if ! grep -qE 'while\(cfgr\(Rfrmcnt(\+1)?\) > 0\)' "$BUILD/readpkt.c" &&
   [ "$(grep -c 'i < Sbpolls && cfgr(Rfrmcnt' "$BUILD/readpkt.c")" -eq 2 ]; then
	pass "wlreadpkt's drains after a bad header are bounded"
else
	fail "wlreadpkt spins without bound after a bad header"
fi

# a join made over a live association that fails tells the supplicant
# the association is gone; one that succeeds does not (its handshake
# goes on): else a failed join leaves the supplicant reading a queue
# nobody ends, and a supplicant's own re-join cost it its handshake
awk '/^wljoin1\(/,/^}/' "$SRCFILE" > "$BUILD/join.c"
awk '/^joinlost\(/,/^}/' "$SRCFILE" > "$BUILD/joinlost.c"
awk '/^joinfailed\(/,/^}/' "$SRCFILE" > "$BUILD/joinfailed.c"
nf=$(grep -c 'joinfailed(ctl, wasup,' "$BUILD/join.c")
if grep -q 'wasup = ctl->status == Connected;' "$BUILD/join.c" &&
   ! grep -q 'linkdown(ctl)' "$BUILD/join.c" && [ "$nf" -eq 4 ] &&
   grep -q 'if(wasup)' "$BUILD/joinlost.c" && grep -q 'linkgone(ctl);' "$BUILD/joinlost.c" &&
   grep -q 'joinlost(ctl, wasup);' "$BUILD/joinfailed.c" &&
   ! grep -q 'ctl->status = Disconnected;' "$BUILD/join.c"; then
	pass "a failed join over a live association tells the supplicant; a successful one does not"
else
	fail "wljoin1's failures do not all tell the supplicant, or a successful join does"
fi

# a join that raises before its answer leaves no "connecting": its
# handler is joinlost, set after Connecting and popped before the result
h=$(grep -n 'if(waserror()){' "$BUILD/join.c" | head -1 | cut -d: -f1)
c=$(grep -n 'ctl->status = Connecting;' "$BUILD/join.c" | cut -d: -f1)
pe=$(grep -n 'poperror();' "$BUILD/join.c" | awk -F: -v c="$c" '$1>c{print $1; exit}')
sw=$(grep -n 'switch(r)' "$BUILD/join.c" | cut -d: -f1)
if [ -n "$h" ] && [ -n "$c" ] && [ -n "$pe" ] && [ -n "$sw" ] && [ "$c" -lt "$h" ] && [ "$pe" -lt "$sw" ] &&
   sed -n "$h,$((h+3))p" "$BUILD/join.c" | grep -q 'joinlost(ctl, wasup);'; then
	pass "a join that raises before its answer sets the status back (joinlost), once"
else
	fail "a join that raises before its answer can leave the status connecting"
fi

# the firmware's death is told (fwfail in ifstats), and "reset" brings the
# radio back to where a firmware load can start: locks held, the
# supplicant told, the reader and scan timer off the chip meanwhile
awk '/^radioreset\(/,/^}/' "$SRCFILE" > "$BUILD/reset.c"
awk '/^rproc\(/,/^}/' "$SRCFILE" > "$BUILD/rproc.c"
if grep -q 'ctl->fwfail++;' "$SRCFILE" && [ "$(grep -c 'ctl->fwfail++;' "$SRCFILE")" -eq 2 ] &&
   grep -q 'ctl->fwfail = 0;	/\* it answered' "$SRCFILE" &&
   grep -q '"fwfail: %d' "$SRCFILE" &&
   grep -q '{CMreset,	"reset",	1}' "$SRCFILE" &&
   grep -q 'ctl->running = 0;' "$BUILD/reset.c" && grep -q 'linkgone(ctl);' "$BUILD/reset.c" &&
   grep -q 'radiocycle();' "$BUILD/reset.c" && grep -q 'sdioinit() < 0 || sbinit(ctl) < 0' "$BUILD/reset.c" &&
   grep -q 'if(ctl->fwbytes == 0){' "$BUILD/rproc.c" && ! grep -q 'if(!ctl->running){' "$BUILD/rproc.c" &&
   grep -q 'ctl->fwbytes = 0;' "$BUILD/reset.c" &&
   grep -q 'ctlr->scansecs == 0 || !ctlr->running' "$SRCFILE"; then
	pass "a dead firmware is counted in ifstats, and reset power-cycles the radio with nothing on its bus"
else
	fail "no way to see a dead firmware or bring the radio back without a reboot"
fi
if awk '/case CMreset:/,/break;/' "$SRCFILE" | tr -d '\t' | grep -c '^qlock(&ctl->\(alock\|joinlock\|cmdlock\|pktlock\));' | grep -qx 4; then
	pass "reset takes the attach, join, command and packet locks"
else
	fail "reset can run beside a join, a command or a packet"
fi

# a Zero 2 W's radio is power-cycled on its own pin, BCM GPIO 41: the
# expander's 129 is a 3B+'s and changes nothing on a Zero
awk '/^radiocycle\(/,/^}/' "$SRCFILE" > "$BUILD/cycle.c"
if grep -q 'Wlregonz2w	= 41,' "$SRCFILE" && grep -q 'boardtype() == Btzero2w' "$BUILD/cycle.c" &&
   grep -q 'gpioout(Wlregonz2w, 0);' "$BUILD/cycle.c" && grep -q 'gpioout(Wlregonz2w, 1);' "$BUILD/cycle.c"; then
	pass "a Zero 2 W's radio is power-cycled on GPIO 41"
else
	fail "a Zero 2 W's radio reset toggles the expander's pin, which it does not have"
fi

echo "Passed: $PASSED  Failed: $FAILED"
[ "$FAILED" -eq 0 ]
