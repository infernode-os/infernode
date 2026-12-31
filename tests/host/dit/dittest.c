/*
 * include/dit.h and the functions that use it.  libsec/sha2.c and
 * hmac.c are linked with block functions of this file's own, which say
 * whether PSTATE.DIT is set while they run.
 */
#include <stdio.h>
#include <stdint.h>
#include "os.h"
#include <libsec.h>
#include <dit.h>
#include <pthread.h>

static int bad, seen, unset;
#define CK(c, m) do{ if(!(c)){ printf("FAIL: %s\n", m); bad++; } }while(0)

#ifdef DITGET
static int
is(void)
{
	unsigned long long v;

	DITGET(v);
	return (v & DITBIT) != 0;
}

#else
static int is(void) { return 0; }
#endif

/* on every machine: sha2.c is linked without its own */
static void look(void) { seen++; if(!is()) unset++; }
void _sha256block(SHA256state *s, uchar *p) { USED(s); USED(p); look(); }
int sha256arm64ok(void) { return 0; }
void sha256arm64blocks(u32int *h, const uchar *p, ulong n) { USED(h); USED(p); USED(n); look(); }
void _sha512block(SHA512state *s, uchar *p) { USED(s); USED(p); look(); }

#ifdef DITGET
static int inner(void) { DITON; return is(); }
static int outer(int way) { DITON; if(way == 0) return inner() && is(); if(way == 1){ inner(); return is(); } return is(); }
static void *thread(void *a) { USED(a); return (void*)(uintptr_t)(is() | inner()<<1 | is()<<2); }

int
main(void)
{
	uchar d[64], k[32] = {1}, m[300] = {2};
	void *r;
	pthread_t t;
	int i;

	if(!dithas()){
		CK(!ditenter(), "no DIT, and it was set");
		printf("NODIT\n");
		return bad;
	}
	CK(!is(), "set before anything asked");
	for(i = 0; i < 3; i++){
		CK(outer(i), "not set inside, or lost by a call that also sets it");
		CK(!is(), "left set by a return");
	}
	DITSET(DITBIT);
	CK(outer(0) && is(), "cleared for a caller who had it set");
	DITSET(0);
	/*
	 * a thread's is its own: made by one that has it clear, as every
	 * thread of emu is (Linux gives a new thread its maker's, macOS
	 * clears it; nothing here makes one inside a DITON)
	 */
	pthread_create(&t, nil, thread, nil);
	pthread_join(t, &r);
	CK((uintptr_t)r == 2, "a thread of its own: clear, set inside, clear");
	sha256(m, sizeof m, d, nil);
	sha384(m, sizeof m, d, nil);
	hmac_sha256(m, sizeof m, k, sizeof k, d, nil);
	hmac_sha384(m, sizeof m, k, sizeof k, d, nil);
	CK(seen > 8, "the block functions were not called");
	CK(unset == 0, "a block hashed without it");
	CK(!is(), "left set by libsec");
	printf("%d blocks, each with it set\n", seen);
	return bad != 0;
}
#else
int main(void) { DITON; printf("NODIT\n"); return bad + seen + unset; }
#endif
