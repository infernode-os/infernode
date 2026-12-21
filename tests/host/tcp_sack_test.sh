#!/bin/sh
#
# TCP's SACK scoreboard (os/ip/tcp.c, RFC 6675): sbadd, sbtrim, sbskip,
# sbroom and sbheld extracted and run against a byte map of what the
# peer holds, sequence numbers either side of the wrap:
#
#  - the blocks are in order, apart, inside snd.una..snd.nxt, and hold
#    nothing the peer did not SACK; while there are no more ranges than
#    the board keeps, they are exactly what it SACKed;
#  - sbskip never stops inside a block, sbroom reaches the next one,
#    sbheld counts what the blocks hold below a point;
#  - snd.una passing a block drops or clips it.
#
# And by the source: a fast retransmit with a scoreboard sets the window
# to ssthresh, not a segment; a timeout clears the scoreboard and ends
# recovery; tcpoutput limits by what is in flight (pipe), skips what the
# peer holds and stops at a hole's end. Before, a burst lost on the Zero
# 2 W's Wi-Fi was repaired a segment a round trip: 45 KB/s for 10 s.
#
# REFSRC=file runs the checks against another tcp.c. No emulator needed.
#
ROOT=${ROOT:-$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)}
SRCFILE=${REFSRC:-$ROOT/os/ip/tcp.c}
CC=$(command -v cc 2>/dev/null || command -v clang 2>/dev/null)
if [ -z "$CC" ]; then
	echo "SKIP: no C compiler"
	exit 0
fi
BUILD=$(mktemp -d)
trap 'rm -rf "$BUILD"' EXIT HUP INT TERM
pass=0; fail=0
ok() { echo "PASS: $1"; pass=$((pass+1)); }
no() { echo "FAIL: $1"; fail=$((fail+1)); }

missing=""
for fn in seq_lt:int seq_le:int seq_gt:int seq_ge:int sbclear:void sbtrim:void sbadd:void sbskip:u32int sbroom:u32int sbheld:u32int; do
	name=${fn%%:*}; ty=${fn#*:}
	if ! grep -q "^$name(" "$SRCFILE"; then
		missing="$missing $name"
		continue
	fi
	{ echo "static $ty"; awk "/^$name\\(/,/^}/" "$SRCFILE"; } >> "$BUILD/fns.inc"
done
if [ -n "$missing" ]; then
	no "tcp.c has no scoreboard to run:$missing"
	echo "Passed: $pass  Failed: $fail"
	exit 1
fi

cat > "$BUILD/t.c" <<'EOF'
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
typedef unsigned int u32int;
enum { Nsb = 8 };
typedef struct Tcpctl Tcpctl;
struct Tcpctl { struct { u32int una, nxt; u32int sbl[Nsb], sbr[Nsb]; int nsb; } snd; };
#include "fns.inc"

enum { Span = 4096 };
static unsigned char held[Span];	/* byte i: una0+i SACKed */
static u32int una0;
static int bad;
#define B(x) ((u32int)((x) - una0))

static void
check(Tcpctl *t, int exact, const char *what)
{
	int i, n;
	u32int p, l, r;

	for(i = 0; i < t->snd.nsb; i++){
		l = t->snd.sbl[i]; r = t->snd.sbr[i];
		if(!seq_lt(l, r) || seq_lt(l, t->snd.una) || seq_gt(r, t->snd.nxt)){ printf("block %d outside una..nxt (%s)\n", i, what); bad++; return; }
		if(i > 0 && !seq_lt(t->snd.sbr[i-1], l)){ printf("blocks %d,%d not in order and apart (%s)\n", i-1, i, what); bad++; return; }
		for(p = l; p != r; p++)
			if(!held[B(p)]){ printf("block holds %u the peer did not SACK (%s)\n", B(p), what); bad++; return; }
	}
	/* sbskip, sbroom, sbheld at every point */
	for(p = t->snd.una; p != t->snd.nxt; p++){
		u32int q = sbskip(t, p), rm = sbroom(t, p), h = sbheld(t, p), want = 0;
		for(i = 0; i < t->snd.nsb; i++){
			if(seq_le(t->snd.sbl[i], q) && seq_lt(q, t->snd.sbr[i])){ printf("sbskip(%u) = %u, inside a block (%s)\n", B(p), B(q), what); bad++; return; }
			if(seq_lt(t->snd.sbl[i], p))
				want += (seq_lt(t->snd.sbr[i], p) ? t->snd.sbr[i] : p) - t->snd.sbl[i];
		}
		if(h != want){ printf("sbheld(%u) = %u, want %u (%s)\n", B(p), h, want, what); bad++; return; }
		if(rm != ~0u){
			for(i = 0; i < t->snd.nsb && !seq_gt(t->snd.sbl[i], p); i++)
				;
			if(i == t->snd.nsb || t->snd.sbl[i] - p != rm){ printf("sbroom(%u) = %u wrong (%s)\n", B(p), rm, what); bad++; return; }
		}
	}
	if(exact){
		/* the byte map's ranges inside una..nxt */
		n = 0;
		for(p = t->snd.una; p != t->snd.nxt; ){
			if(!held[B(p)]){ p++; continue; }
			l = p;
			while(p != t->snd.nxt && held[B(p)]) p++;
			if(n >= t->snd.nsb || t->snd.sbl[n] != l || t->snd.sbr[n] != p){ printf("range %u..%u not kept as SACKed (%s)\n", B(l), B(p), what); bad++; return; }
			n++;
		}
		if(n != t->snd.nsb){ printf("%d blocks for %d ranges (%s)\n", t->snd.nsb, n, what); bad++; }
	}
}

static int
nranges(Tcpctl *t)
{
	int n = 0; u32int p;
	for(p = t->snd.una; p != t->snd.nxt; p++)
		if(held[B(p)] && (p == t->snd.una || !held[B(p-1)]))
			n++;
	return n;
}

int
main(int argc, char **argv)
{
	Tcpctl t;
	int round, k, i, exactseen = 0;
	u32int l, r;

	srand(argc > 1 ? atoi(argv[1]) : 1);
	for(round = 0; round < 3000 && !bad; round++){
		una0 = round & 1 ? 0xfffffc00u + (rand() & 0xff) : (u32int)rand();
		memset(&t, 0, sizeof t);
		memset(held, 0, sizeof held);
		t.snd.una = una0;
		t.snd.nxt = una0 + 1024 + rand() % 2048;
		for(k = 0; k < 40 && !bad; k++){
			int op = rand() % 10;
			if(op < 7){
				/* a block: mostly inside, some below una, some past nxt */
				l = t.snd.una + (u32int)(rand() % 2600) - 100;
				r = l + 1 + rand() % 200;
				sbadd(&t, l, r);
				if(seq_lt(l, t.snd.una)) l = t.snd.una;
				if(!seq_gt(r, t.snd.nxt) && seq_lt(l, r))
					for(; l != r; l++)
						held[B(l)] = 1;
			}else if(op < 9){
				/* una advances; the peer's view below it is gone */
				u32int a = t.snd.una + rand() % 200;
				if(seq_gt(a, t.snd.nxt)) a = t.snd.nxt;
				for(l = t.snd.una; l != a; l++) held[B(l)] = 0;
				t.snd.una = a;
				sbtrim(&t);
			}else{
				/* more sent */
				u32int n2 = t.snd.nxt + rand() % 300;
				if(B(n2) < Span) t.snd.nxt = n2;
			}
			/* a dropped block's bytes are no longer known: forget them */
			if(nranges(&t) > Nsb){
				memset(held, 0, sizeof held);
				for(i = 0; i < t.snd.nsb; i++)
					for(l = t.snd.sbl[i]; l != t.snd.sbr[i]; l++) held[B(l)] = 1;
			}
			check(&t, 1, "random");
			exactseen++;
		}
		sbclear(&t);
		if(t.snd.nsb != 0){ printf("sbclear left blocks\n"); bad++; }
	}
	if(bad) return 1;
	printf("ok %d states\n", exactseen);
	return 0;
}
EOF
if ! "$CC" -O1 -w -o "$BUILD/t" "$BUILD/t.c" -I"$BUILD" 2> "$BUILD/cc.err"; then
	no "the scoreboard did not compile: $(head -3 "$BUILD/cc.err" | tr '\n' ' ')"
else
	out=$("$BUILD/t" 2>&1)
	if [ $? -eq 0 ]; then ok "the scoreboard is what the peer SACKed, in order and apart, through una's advance, a full board and the sequence wrap ($out)"
	else no "the scoreboard: $(echo "$out" | head -3 | tr '\n' ' ')"; fi
fi

rx=$(awk '/^tcprxmit\(Conv \*s, int timeout\)/,/^}/' "$SRCFILE")
to=$(awk '/^tcptimeout\(void \*arg\)/,/^}/' "$SRCFILE")
if echo "$rx" | grep -q 'cwind = tcb->ssthresh' && echo "$rx" | grep -q 'sbclear(tcb)' \
   && echo "$rx" | grep -q 'snd.recovery = 0' && echo "$to" | grep -q 'tcprxmit(s, 1)' \
   && grep -q 'tcprxmit(s, 0)' "$SRCFILE"; then
	ok "a fast retransmit with SACK keeps half the window; a timeout clears the scoreboard and ends recovery"
else
	no "tcprxmit does not tell a fast retransmit from a timeout (window, scoreboard, recovery)"
fi
out=$(awk '/^tcpoutput\(Conv \*s\)/,/^}/' "$SRCFILE")
if echo "$out" | grep -q 'sbskip(tcb, tcb->snd.ptr)' && echo "$out" | grep -q 'usable -= pipe;' \
   && echo "$out" | grep -q 'pipe -= sbheld' && echo "$out" | grep -q 'ssize = room;'; then
	ok "tcpoutput resends only the holes, by what is in flight, each stopping where the peer's data begins"
else
	no "tcpoutput resends what the peer holds, or counts it in flight"
fi
upd=$(awk '/^update\(Conv \*s, Tcp \*seg\)/,/^}/' "$SRCFILE")
if echo "$upd" | grep -q 'sbadd(tcb, seg->rsackl\[i\], seg->rsackr\[i\])' && echo "$upd" | grep -q 'sbtrim(tcb)' \
   && [ "$(grep -c 'tcph->rsackl\[tcph->nrsack\] = nhgetl(optr+i);' "$SRCFILE")" -eq 2 ]; then
	ok "each ACK's SACK blocks, both edges, go on the scoreboard, and snd.una's advance trims it"
else
	no "the SACK blocks an ACK brings are not kept"
fi
echo "Passed: $pass  Failed: $fail"
[ "$fail" -eq 0 ]
