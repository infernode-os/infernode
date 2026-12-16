#!/bin/sh
#
# TCP's resequencing queue (os/ip/tcp.c, addreseq) on a lossy link, the
# function extracted and run against stub structures:
#
#  - a window's worth of segments after a hole is kept whole;
#  - the peer resending segments the queue already holds adds nothing
#    and loses nothing (each copy was counted: a Zero 2 W on Wi-Fi had
#    66995 bytes "queued" in a 65535-byte window, and the whole queue,
#    already SACKed, was thrown away: the peer resent it only at its
#    retransmission timeout, doubling, a stall of about 20 s);
#  - new data past the window costs the queue its far end only, and the
#    segment next to the hole is kept;
#  - a FIN of no length at the end is queued, though data covers its
#    sequence number.
#
# REFSRC=file runs the checks against another tcp.c (the code before).
# No emulator needed.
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

for fn in seq_lt seq_le seq_gt seq_ge addreseq; do
	if ! grep -q "^$fn(" "$SRCFILE"; then
		echo "FAIL: tcp.c has no $fn to run"
		echo "Passed: 0  Failed: 1"
		exit 1
	fi
	{ echo 'static int'; awk "/^$fn\\(/,/^}/" "$SRCFILE"; } >> "$BUILD/fns.inc"
done

cat > "$BUILD/t.c" <<'EOF'
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdarg.h>
#define nil ((void*)0)
typedef unsigned int u32int;
typedef unsigned short ushort;
typedef unsigned char uchar;
typedef unsigned long ulong;
enum { FIN = 0x01, SYN = 0x02, OutOfOrder = 3 };
typedef struct Block Block;
struct Block { u32int seq; };
typedef struct Tcp Tcp;
struct Tcp { u32int seq; uchar flags; };
typedef struct Reseq Reseq;
struct Reseq { Reseq *next; Tcp seg; Block *bp; ushort length; };
typedef struct Tcpctl Tcpctl;
struct Tcpctl { Reseq *reseq; int nreseq; int reseqlen; ulong window; ushort mss; u32int sacklast; };
typedef struct Tcppriv Tcppriv;
struct Tcppriv { ulong stats[16]; };
static int nfreed, nprint, now;
#define NOW (now += 10)
static int reseqsaid;
static void freeblist(Block *b) { free(b); nfreed++; }
static int print(char *fmt, ...) { nprint++; return 0; }
#include "fns.inc"

static int passed, failed;
static void ck(int ok, char *what) { if(ok){ printf("PASS: %s\n", what); passed++; } else { printf("FAIL: %s\n", what); failed++; } }

/* a segment of len bytes at seq */
static int add(Tcpctl *t, Tcppriv *p, u32int seq, int len, int flags)
{
	Tcp s; Block *b = malloc(sizeof *b);
	s.seq = seq; s.flags = flags; b->seq = seq;
	return addreseq(t, p, &s, b, len);
}
static int has(Tcpctl *t, u32int seq)
{
	Reseq *r;
	for(r = t->reseq; r != nil; r = r->next)
		if(r->seg.seq == seq)
			return 1;
	return 0;
}
static int sorted(Tcpctl *t)
{
	Reseq *r; int n = 0, b = 0;
	for(r = t->reseq; r != nil; r = r->next){
		if(r->next && (int)(r->next->seg.seq - r->seg.seq) < 0) return 0;
		n++; b += r->length;
	}
	return n == t->nreseq && b == t->reseqlen;
}

int main(void)
{
	Tcpctl t; Tcppriv p; u32int nxt = 1000000; int i, r, mss = 1460;
	int win = 65535, n = win / mss;	/* 44 whole segments fit */

	memset(&t, 0, sizeof t); memset(&p, 0, sizeof p);
	t.window = win; t.mss = mss;
	/* the segment at nxt was lost; the next n arrive */
	for(i = 1, r = 0; i <= n; i++)
		r |= add(&t, &p, nxt + i*mss, mss, 0);
	ck(r == 0 && t.nreseq == n && sorted(&t), "a window's worth after a hole is kept whole");

	/* the peer resends all it has not seen acknowledged, twice */
	for(i = 1, r = 0; i <= n; i++)
		r |= add(&t, &p, nxt + i*mss, mss, 0);
	for(i = 1; i <= n; i++)
		r |= add(&t, &p, nxt + i*mss, mss, 0);
	ck(r == 0 && t.nreseq == n && t.reseqlen == n*mss && has(&t, nxt + mss) && sorted(&t),
		"segments the queue holds, resent twice, add nothing and lose nothing");

	/* a part of one held segment resent alone */
	r = add(&t, &p, nxt + 3*mss + 100, 500, 0);
	ck(r == 0 && t.nreseq == n && sorted(&t), "part of a held segment resent adds nothing");

	/* new data past the window: only the far end goes */
	r = 0;
	for(i = n+1; i <= n+5; i++)
		r |= add(&t, &p, nxt + i*mss, mss, 0);
	ck(has(&t, nxt + mss) && has(&t, nxt + 2*mss) && t.reseqlen <= win && t.nreseq <= (win+mss-1)/mss && sorted(&t),
		"past the window the queue gives up its far end; the segment next to the hole is kept");
	ck(nprint <= 1, "its limit is reported, and not for each segment");

	/* a FIN of no length at the end, inside what is held */
	memset(&t, 0, sizeof t); t.window = win; t.mss = mss;
	add(&t, &p, nxt + mss, mss, 0);
	add(&t, &p, nxt + 2*mss, mss, 0);
	r = add(&t, &p, nxt + 2*mss, 0, FIN);
	ck(r == 0 && t.nreseq == 3 && sorted(&t), "a FIN of no length is queued for its flag");

	printf("Passed: %d  Failed: %d\n", passed, failed);
	return failed != 0;
}
EOF
if ! $CC -w -o "$BUILD/t" -I"$BUILD" "$BUILD/t.c" 2> "$BUILD/cc.err"; then
	echo "FAIL: the extracted addreseq did not compile"
	cat "$BUILD/cc.err"
	echo "Passed: 0  Failed: 1"
	exit 1
fi
"$BUILD/t"
