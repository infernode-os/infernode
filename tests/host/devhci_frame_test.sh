#!/bin/sh
# The HCI device's framing (os/port/devhci.c, hci(3), #1330): what the
# controller sends, cut anywhere by the UART, read back as whole
# packets, and what a program writes refused unless it is one.
#
# The packet code is extracted from the source and run against a
# scripted line (a qread that hands out the bytes in pieces of random
# size): every H4 type, ACL up to its 16-bit length, ISO's 14 bits under
# its flags; a read interrupted half way through a packet losing
# nothing; a buffer shorter than the packet refused and the packet kept;
# a type byte that is none, or an error the UART counted, refusing
# every read until a reset, and the reads after it whole; a reset while
# a read waits discarding the part it had; a write of one packet taken
# and anything else (an event, a length that disagrees, a type that is
# none, nothing) refused. No emulator needed.

ROOT=${ROOT:-$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)}
SRCFILE=$ROOT/os/port/devhci.c
PASSED=0
FAILED=0

pass() { echo "PASS: $1"; PASSED=$((PASSED+1)); }
fail() { echo "FAIL: $1"; FAILED=$((FAILED+1)); }

if [ ! -f "$SRCFILE" ]; then
	echo "ERROR: $SRCFILE not found" >&2
	exit 1
fi
CC=$(command -v cc 2>/dev/null || command -v clang 2>/dev/null)
if [ -z "$CC" ]; then
	echo "SKIP: no C compiler"
	exit 0
fi

BUILD=$(mktemp -d)
trap 'rm -rf "$BUILD"' EXIT HUP INT TERM

# the first enum (Q* and packet types, sizes), struct Hci, and the functions
awk '/^enum$/{n++} n==1 && /^enum$/,/^};/' "$SRCFILE" > "$BUILD/enum.inc"
awk '/^struct Hci$/,/^};/' "$SRCFILE" > "$BUILD/hci.inc"
for f in hdrlen bodylen uarterrs hciread1 ispacket; do
	awk "/^$f\\(/{p=1; print prev} p{print} p && /^}/{exit} {prev=\$0}" "$SRCFILE" >> "$BUILD/fn.inc"
done
grep '^static char Elost' "$SRCFILE" > "$BUILD/elost.inc"
for f in hdrlen bodylen uarterrs hciread1 ispacket; do
	if ! grep -q "^$f(" "$BUILD/fn.inc"; then
		fail "devhci.c has no $f to run"
		echo "Passed: $PASSED  Failed: $FAILED"
		exit 1
	fi
done
if ! [ -s "$BUILD/enum.inc" ] || ! [ -s "$BUILD/hci.inc" ] || ! [ -s "$BUILD/elost.inc" ]; then
	fail "devhci.c's enum, struct Hci or Elost not found"
	echo "Passed: $PASSED  Failed: $FAILED"
	exit 1
fi

cat > "$BUILD/test.c" <<'EOT'
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <setjmp.h>

#define nil NULL
typedef unsigned char uchar;
typedef unsigned long ulong;
typedef long long vlong;
typedef struct { int x; } QLock;
typedef struct { int held; } Lock;
static int lockbad;
static void lock(Lock *l) { if(l->held) lockbad++; l->held = 1; }
static void unlock(Lock *l) { if(!l->held) lockbad++; l->held = 0; }
typedef struct Queue Queue;
typedef struct PhysUart PhysUart;
typedef struct Hcitransport Hcitransport;
typedef struct Hci Hci;
typedef struct Uart {
	int	ferr, oerr, perr, berr, serr;
	ulong	nread;
	Queue*	iq;
} Uart;

static jmp_buf errjmp;
static const char *errmsg;
static Lock *errlk;
static void
error(const char *s)
{
	if(errlk != NULL && errlk->held)
		lockbad++;
	errmsg = s;
	longjmp(errjmp, 1);
}
static void memmove_(void *d, const void *s, long n) { memmove(d, s, n); }

/* the scripted line */
static uchar *line;
static long linelen, linepos;
static int maxpiece = 7;
static long interruptat = -1;	/* the qread call that is interrupted */
static long qcalls;
static void (*duringread)(void);	/* what happens while a read waits */

static long
qread(Queue *q, void *buf, long n)
{
	long m;

	(void)q;
	qcalls++;
	if(duringread != NULL){
		void (*f)(void) = duringread;
		duringread = NULL;
		f();
	}
	if(qcalls == interruptat)
		error("interrupted");
	if(linepos >= linelen)
		return 0;
	m = 1 + rand() % maxpiece;
	if(m > n)
		m = n;
	if(m > linelen - linepos)
		m = linelen - linepos;
	memcpy(buf, line + linepos, m);
	linepos += m;
	return m;
}

#undef memmove
#define memmove memmove_
#include "enum.inc"
#include "hci.inc"
#include "elost.inc"
#include "fn.inc"
#undef memmove

static Uart uart;
static Hci hci;
static int bad;

static void
check(int ok, const char *what)
{
	if(!ok){
		printf("  wrong: %s\n", what);
		bad++;
	}
}

/* a packet of a type and body length, the body numbered by seed */
static long
mkpkt(uchar *p, int type, int len, int seed, int isoflags)
{
	int h, i;

	p[0] = type;
	switch(type){
	case Tcmd: case Tsco:
		p[1] = seed; p[2] = seed>>8; p[3] = len; h = 4; break;
	case Tacl:
		p[1] = seed; p[2] = 0x20; p[3] = len; p[4] = len>>8; h = 5; break;
	case Tiso:
		p[1] = seed; p[2] = 0; p[3] = len; p[4] = (len>>8) | isoflags; h = 5; break;
	default:
		p[1] = seed; p[2] = len; h = 3; break;
	}
	for(i = 0; i < len; i++)
		p[h+i] = seed + i;
	return h + len;
}

/* read: returns length, -1 for an error (its message in errmsg) */
static long
readone(uchar *buf, long n)
{
	if(setjmp(errjmp))
		return -1;
	return hciread1(&hci, buf, n);
}

static void
fresh(uchar *bytes, long n)
{
	line = bytes;
	linelen = n;
	linepos = 0;
	qcalls = 0;
	interruptat = -1;
	duringread = NULL;
	memset(&uart, 0, sizeof uart);
	static uchar *pkt, *rbuf;	/* one of each for every case: LeakSanitizer */

	if(pkt == NULL){
		pkt = malloc(Maxpkt);
		rbuf = malloc(Rbuf);
	}
	memset(&hci, 0, sizeof hci);
	hci.u = &uart;
	hci.pkt = pkt;
	hci.rbuf = rbuf;
	hci.gen = 1;
	errlk = &hci.lk;
}

static void
reset(void)
{
	hci.uerr = uarterrs(&uart);
	hci.lost = 0;
	hci.gen++;
}

static long resetpos;
/* a reset begins while a read waits: what the read gets is from before it */
static void resetbegins(void) { hci.resetting = 1; hci.gen++; }
/* and ends: the line is at the controller's next packet */
static void resetends(void) { reset(); hci.resetting = 0; linepos = resetpos; }

int
main(void)
{
	static uchar stream[4<<20], got[Maxpkt];
	static long off[600], len[600];
	static const int types[] = {Tevent, Tacl, Tsco, Tevent, Tiso, Tcmd};
	int i, k, n, read = 0;
	long s, m;

	srand(1);

	/* 1: 600 packets of every type and length, cut anywhere */
	for(k = 0; k < 3; k++){
		maxpiece = k == 0 ? 1 : k == 1 ? 7 : 3000;
		s = 0;
		for(i = 0; i < 600; i++){
			int t = types[i % 6], l;
			switch(t){
			case Tacl: l = i == 5 ? 0xFFFF : rand() % 1100; break;
			case Tiso: l = i == 4 ? 0x3FFF : rand() % 600; break;
			default: l = i < 6 ? 255 : rand() % 256; break;
			}
			off[i] = s;
			len[i] = mkpkt(stream + s, t, l, i, t == Tiso ? 0xC0 : 0);
			s += len[i];
		}
		fresh(stream, s);
		for(i = 0; i < 600; i++){
			m = readone(got, Maxpkt);
			if(m != len[i] || memcmp(got, stream + off[i], m) != 0){
				printf("  packet %d (type %d) read as %ld bytes, %ld sent, pieces to %d\n",
					i, stream[off[i]], m, len[i], maxpiece);
				bad++;
				break;
			}
			read++;
		}
		check(readone(got, Maxpkt) == 0, "end of the line read as 0");
		check(hci.rx == 600, "rx counts the packets");
	}
	if(bad == 0)
		printf("PASS: %d packets of all five types, cut into pieces of 1, 1-7 and 1-3000 bytes, read whole\n", read);
	else
		printf("FAIL: packets read whole\n");
	n = bad;

	/* 2: an interrupted read keeps what it had */
	maxpiece = 3;
	s = mkpkt(stream, Tacl, 200, 9, 0);
	s += mkpkt(stream + s, Tevent, 12, 10, 0);
	fresh(stream, s);
	interruptat = 5;
	check(readone(got, Maxpkt) == -1 && strcmp(errmsg, "interrupted") == 0, "the interrupt reaches the reader");
	m = readone(got, Maxpkt);
	check(m == 205 && memcmp(got, stream, 205) == 0, "the interrupted packet read whole after");
	m = readone(got, Maxpkt);
	check(m == 15 && memcmp(got, stream + 205, 15) == 0, "and the next");
	printf(bad == n ? "PASS: a read interrupted half way through a packet loses nothing\n" : "FAIL: interrupted read\n");
	n = bad;

	/* 3: a short buffer is refused and the packet kept */
	fresh(stream, s);
	check(readone(got, 100) == -1 && strstr(errmsg, "shorter") != NULL, "a 100-byte buffer refused for 205");
	m = readone(got, Maxpkt);
	check(m == 205 && memcmp(got, stream, 205) == 0, "the packet read after");
	printf(bad == n ? "PASS: a buffer shorter than the packet refused, the packet kept\n" : "FAIL: short buffer\n");
	n = bad;

	/* 4: a type that is none loses framing until a reset */
	s = mkpkt(stream, Tevent, 4, 1, 0);
	stream[s++] = 0x09;
	stream[s++] = 0x01;
	m = s;
	s += mkpkt(stream + s, Tevent, 6, 2, 0);
	fresh(stream, s);
	check(readone(got, Maxpkt) == 7, "the packet before");
	check(readone(got, Maxpkt) == -1 && strcmp(errmsg, Elost) == 0, "type 9 refused as lost framing");
	check(hci.badtype == 1, "badtype counted");
	check(readone(got, Maxpkt) == -1 && strcmp(errmsg, Elost) == 0, "and the read after");
	linepos = m;		/* what the reset's flush leaves: the next packet */
	reset();
	m = readone(got, Maxpkt);
	check(m == 9 && got[0] == Tevent && got[1] == 2, "a whole packet after the reset");
	printf(bad == n ? "PASS: a type byte that is none refuses reads until reset, and reads after it are whole\n" : "FAIL: bad type\n");
	n = bad;

	/* 5: an error the UART counted loses framing too */
	s = mkpkt(stream, Tevent, 4, 1, 0);
	s += mkpkt(stream + s, Tevent, 4, 2, 0);
	fresh(stream, s);
	check(readone(got, Maxpkt) == 7, "first read");
	uart.oerr++;
	check(readone(got, Maxpkt) == -1 && strcmp(errmsg, Elost) == 0, "an overrun refuses the next read");
	reset();
	check(readone(got, Maxpkt) == 7, "read after the reset");
	uart.berr++;
	check(readone(got, Maxpkt) == -1, "a byte dropped for want of room refuses");
	printf(bad == n ? "PASS: an overrun or a dropped byte the UART counted refuses reads until reset\n" : "FAIL: UART errors\n");
	n = bad;

	/* 6: a reset while a read waits: the part it had and what the line
	 * brings during the reset are dropped; what comes after is new */
	maxpiece = 1;
	s = mkpkt(stream, Tacl, 10, 1, 0);
	m = s;
	s += mkpkt(stream + s, Tevent, 3, 2, 0);
	fresh(stream, s);
	interruptat = 4;
	check(readone(got, Maxpkt) == -1, "interrupted with part of a packet");
	resetpos = m;		/* the event, the controller's first after the reset */
	duringread = resetends;
	m = readone(got, Maxpkt);
	check(m == 6 && got[0] == Tevent && got[1] == 2, "the part discarded, what came after the reset whole");
	/* bytes while the reset empties the line are its */
	s = mkpkt(stream, Tacl, 10, 1, 0);
	m = s;
	s += mkpkt(stream + s, Tevent, 3, 2, 0);
	fresh(stream, s);
	linepos = 3;		/* mid-ACL: stale */
	duringread = resetbegins;
	interruptat = 2;	/* the reader's next call is interrupted, as the reset ends */
	check(readone(got, Maxpkt) == -1, "a read while the reset runs");
	resetpos = m;
	resetends();
	m = readone(got, Maxpkt);
	check(m == 6 && got[1] == 2 && hci.badtype == 0, "the stale byte dropped, the next packet whole");
	printf(bad == n ? "PASS: a reset while a read waits drops the part it had and what the line brought meanwhile; what comes after is a new packet\n" : "FAIL: reset while reading\n");
	n = bad;

	/* 6b: the first read after a reset can bring several packets; all kept */
	maxpiece = 3000;
	s = mkpkt(stream, Tacl, 1000, 1, 0);
	m = s;
	for(i = 0; i < 20; i++)
		s += mkpkt(stream + s, Tevent, i, 100 + i, 0);
	fresh(stream, s);
	linepos = 0;
	maxpiece = 5;		/* the ACL's header and a little of its body */
	interruptat = 3;
	check(readone(got, Maxpkt) == -1, "interrupted in the ACL's body");
	maxpiece = 3000;
	resetpos = m;
	duringread = resetends;
	for(i = 0; i < 20; i++){
		long l = readone(got, Maxpkt);
		if(l != 3 + i || got[0] != Tevent || got[1] != (uchar)(100 + i)){
			printf("  event %d after the reset read as %ld bytes, type %d, seed %d\n", i, l, got[0], got[1]);
			bad++;
			break;
		}
	}
	check(qcalls < 10, "the 20 events came in few reads of the line");
	printf(bad == n ? "PASS: the first read after a reset brings 20 packets in one piece; each read whole, in order\n" : "FAIL: packets past the first after a reset\n");
	n = bad;

	check(lockbad == 0, "the packet's lock held across an error, or unbalanced");
	printf(lockbad == 0 ? "PASS: no error raised with the packet's lock held\n" : "FAIL: lock\n");
	n = bad;

	/* 7: writes */
	{
		uchar p[Maxpkt];
		long l;
		int ok = 1;

		for(i = 0; i < 5; i++){
			int t = types[i+1 < 6 ? i+1 : 0];
			l = mkpkt(p, t, t == Tacl ? 1021 : 40, i, t == Tiso ? 0x40 : 0);
			if(ispacket(p, l) != (t != Tevent)){
				printf("  type %d of %ld bytes: %d\n", t, l, ispacket(p, l));
				ok = 0;
			}
			if(ispacket(p, l-1) || ispacket(p, l+1)){
				printf("  type %d one byte short or over taken\n", t);
				ok = 0;
			}
		}
		l = mkpkt(p, Tcmd, 0, 3, 0);
		ok &= ispacket(p, l) == 1;
		ok &= ispacket(p, 0) == 0;
		ok &= ispacket(p, 2) == 0;
		p[0] = 0; ok &= ispacket(p, 4) == 0;
		p[0] = 6; ok &= ispacket(p, 4) == 0;
		p[0] = 0xFF; ok &= ispacket(p, 4) == 0;
		check(ok, "writes");
		printf(bad == n ? "PASS: a write is one command, ACL, SCO or ISO packet, its length its header's; an event, a type that is none, a length that disagrees and nothing refused\n" : "FAIL: writes\n");
	}

	return bad != 0;
}
EOT

if ! "$CC" -std=c99 -Wall -Wno-unused-function -O1 -fsanitize=address,undefined -I"$BUILD" -o "$BUILD/test" "$BUILD/test.c" 2> "$BUILD/cc.log"; then
	if ! "$CC" -std=c99 -Wall -Wno-unused-function -O1 -I"$BUILD" -o "$BUILD/test" "$BUILD/test.c" 2>> "$BUILD/cc.log"; then
		cat "$BUILD/cc.log"
		fail "the extracted framing code compiles"
		echo "Passed: $PASSED  Failed: $FAILED"
		exit 1
	fi
fi
"$BUILD/test" > "$BUILD/out" 2>&1
rc=$?
cat "$BUILD/out"
PASSED=$((PASSED + $(grep -c '^PASS:' "$BUILD/out")))
FAILED=$((FAILED + $(grep -c '^FAIL:' "$BUILD/out")))
if [ $rc -ne 0 ] && [ $(grep -c '^FAIL:' "$BUILD/out") -eq 0 ]; then
	fail "the framing test ran to its end (exit $rc)"
fi
echo "Passed: $PASSED  Failed: $FAILED"
[ "$FAILED" -eq 0 ]
