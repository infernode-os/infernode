/*
 * libsec's XTS-AES-256 (aesxts.c) and the whole-block functions under
 * it (aes.c's aesECBencrypt, aesECBdecrypt), through aes.c's C and
 * through the processor's AES instructions.  Built by
 * tests/host/armcrypto_test.sh.
 *
 *	xtstest vectors.txt	the known answers (OpenSSL's, and a
 *			reference from IEEE 1619: gen.py), both ways, in
 *			place; whole blocks against a block at a time; the C
 *			against the instructions on random units; a unit
 *			a function of its number; what is refused; speeds
 *	xtstest ct [hw]	a key and data valgrind is told are secret
 *			(-DCTGRIND): any branch or address that depends
 *			on them is reported
 */
#include "../../../libsec/aesxts.c"

int aesarm64ok(void);
int aesamd64ok(void);

#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#ifdef CTGRIND
#include <valgrind/memcheck.h>
#else
#define VALGRIND_MAKE_MEM_UNDEFINED(p, n)	USED(p)
#define VALGRIND_MAKE_MEM_DEFINED(p, n)	USED(p)
#endif

void aesarm64use(int);
void aesamd64use(int);

static void
hwuse(int on)
{
	aesarm64use(on);
	aesamd64use(on);
}

static int
hwok(void)
{
	return aesarm64ok() || aesamd64ok();
}

static int failed, cases;

static void
fail(const char *path, const char *what, long n)
{
	printf("FAIL: %s: %s (%ld)\n", path, what, n);
	failed = 1;
}

static int
unhex(const char *s, uchar *b, int max)
{
	int n;
	unsigned v;

	for(n = 0; s[2*n] != 0 && s[2*n+1] != 0 && n < max; n++){
		if(sscanf(s + 2*n, "%2x", &v) != 1)
			return -1;
		b[n] = v;
	}
	return n;
}

enum { Max = 16384 };
static char line[4*Max + 400], kh[200], ph[2*Max + 2], ch[2*Max + 2];
static uchar pt[Max], ct[Max], buf[Max + 32];

static void
vectors(const char *file, const char *path)
{
	FILE *f;
	uchar key[64];
	unsigned long long unit;
	AESXTSstate s;
	int n;

	f = fopen(file, "r");
	if(f == NULL){
		fail(path, "cannot open the vectors", 0);
		return;
	}
	while(fgets(line, sizeof line, f) != NULL){
		if(sscanf(line, "xts %199s %llu %32769s %32769s", kh, &unit, ph, ch) != 4)
			continue;
		n = unhex(ph, pt, Max);
		if(unhex(kh, key, 64) != 64 || n <= 0 || unhex(ch, ct, Max) != n){
			fail(path, "a malformed vector", cases);
			continue;
		}
		cases++;
		if(setupAESXTSstate(&s, key, 64) != 0){
			fail(path, "key refused", cases);
			continue;
		}
		/* guard bytes either side: nothing outside the unit is touched */
		memset(buf, 0xa5, sizeof buf);
		memcpy(buf + 16, pt, n);
		if(aesXTSencrypt(&s, unit, buf + 16, n) != 0 || memcmp(buf + 16, ct, n) != 0)
			fail(path, "encryption is not the vector's", n);
		if(aesXTSdecrypt(&s, unit, buf + 16, n) != 0 || memcmp(buf + 16, pt, n) != 0)
			fail(path, "decryption is not the vector's", n);
		for(int i = 0; i < 16; i++)
			if(buf[i] != 0xa5 || buf[16 + n + i] != 0xa5){
				fail(path, "wrote outside the unit", n);
				break;
			}
	}
	fclose(f);
}

static void
rnd(uchar *p, int n)
{
	while(n-- > 0)
		*p++ = rand() >> 7;
}

/* whole blocks are the block function on each */
static void
ecb(const char *path)
{
	uchar key[32], a[70*16], b[70*16], iv[16];
	AESstate s, d;
	int n, i;

	for(n = 0; n <= 70; n++){
		rnd(key, 32);
		rnd(a, n*16);
		memset(iv, 0, 16);
		setupAESstate(&s, key, 32, iv);
		for(i = 0; i < n; i++)
			aesEncryptBlock(&s, a + 16*i, b + 16*i);
		memcpy(buf, a, n*16);
		aesECBencrypt(buf, n, &s);
		if(memcmp(buf, b, n*16) != 0)
			fail(path, "aesECBencrypt is not the block function", n);
		/* a block decrypted is what CBC with a zero IV gives its first block */
		for(i = 0; i < n; i++){
			memset(iv, 0, 16);
			setupAESstate(&d, key, 32, iv);
			memcpy(a + 16*i, b + 16*i, 16);
			aesCBCdecrypt(a + 16*i, 16, &d);
		}
		aesECBdecrypt(buf, n, &s);
		if(memcmp(buf, a, n*16) != 0)
			fail(path, "aesECBdecrypt is not the inverse block function", n);
	}
}

/* random units: the C and the instructions give the same bytes */
static void
cross(void)
{
	static uchar a[Max], b[Max];
	uchar key[64];
	AESXTSstate s;
	unsigned long long unit;
	int i, n;

	for(i = 0; i < 300; i++){
		rnd(key, 64);
		n = 16 * (1 + rand() % (i < 280 ? 80 : Max/16));
		rnd(a, n);
		memcpy(b, a, n);
		unit = (unsigned long long)rand() << 40 ^ (unsigned long long)rand() << 17 ^ rand();
		hwuse(0);
		setupAESXTSstate(&s, key, 64);
		aesXTSencrypt(&s, unit, a, n);
		hwuse(1);
		setupAESXTSstate(&s, key, 64);
		aesXTSencrypt(&s, unit, b, n);
		if(memcmp(a, b, n) != 0)
			fail("C against the instructions", "encryption differs", n);
		aesXTSdecrypt(&s, unit, a, n);	/* the C's ciphertext, by the instructions */
		hwuse(0);
		setupAESXTSstate(&s, key, 64);
		aesXTSdecrypt(&s, unit, b, n);
		if(memcmp(a, b, n) != 0)
			fail("C against the instructions", "decryption differs", n);
	}
	hwuse(1);
}

static void
properties(const char *path)
{
	uchar key[64], a[4096], b[4096], c[4096];
	AESXTSstate s, z;
	int i;

	rnd(key, 64);
	rnd(a, sizeof a);
	setupAESXTSstate(&s, key, 64);
	memcpy(b, a, sizeof a);
	memcpy(c, a, sizeof a);
	aesXTSencrypt(&s, 7, b, sizeof b);
	aesXTSencrypt(&s, 8, c, sizeof c);
	for(i = 0; i < 4096; i += 16)
		if(memcmp(b + i, c + i, 16) == 0 || memcmp(b + i, a + i, 16) == 0)
			fail(path, "a block the same in two units, or not encrypted", i);
	/* a unit is its blocks, each by its place: the second half alone is not the half of the whole */
	memcpy(c, a + 2048, 2048);
	aesXTSencrypt(&s, 7, c, 2048);
	if(memcmp(c, b + 2048, 2048) == 0)
		fail(path, "a block's place in its unit does not matter", 0);
	/* one bit of ciphertext changed: that block is noise, the rest is as it was */
	b[1000] ^= 1;
	aesXTSdecrypt(&s, 7, b, sizeof b);
	for(i = 0; i < 4096; i += 16)
		if((memcmp(b + i, a + i, 16) == 0) == (i == 992))
			fail(path, "a changed bit: the wrong blocks changed", i);

	/* refused */
	memcpy(key + 32, key, 32);
	if(setupAESXTSstate(&z, key, 64) == 0)
		fail(path, "a key of two equal halves taken", 0);
	rnd(key, 64);
	if(setupAESXTSstate(&z, key, 32) == 0 || setupAESXTSstate(&z, key, 48) == 0 ||
	   setupAESXTSstate(&z, key, 63) == 0 || setupAESXTSstate(&z, key, 0) == 0 || setupAESXTSstate(&z, nil, 64) == 0)
		fail(path, "a key that is not 64 bytes taken", 0);
	memset(b, 0x5a, 64);
	if(aesXTSencrypt(&z, 1, b, 32) == 0)
		fail(path, "a state not set up used", 0);
	for(i = 0; i < 32; i++)
		if(b[i] != 0){
			fail(path, "a refusal left the data as it was", i);
			break;
		}
	if(aesXTSencrypt(&s, 1, b, 0) == 0 || aesXTSencrypt(&s, 1, b, 15) == 0 || aesXTSencrypt(&s, 1, b, 17) == 0 ||
	   aesXTSdecrypt(&s, 1, b, 31) == 0)
		fail(path, "a unit that is not whole blocks taken", 0);
	if(aesXTSencrypt(&s, 1, nil, AESXTSmaxunit + 16) == 0)
		fail(path, "a unit past 2^20 blocks taken", 0);
}

static double
speed(int dec)
{
	static uchar d[4096];
	uchar key[64];
	AESXTSstate s;
	clock_t t0;
	long n;

	rnd(key, 64);
	setupAESXTSstate(&s, key, 64);
	n = 0;
	t0 = clock();
	while(clock() - t0 < CLOCKS_PER_SEC/3){
		if(dec)
			aesXTSdecrypt(&s, n, d, sizeof d);
		else
			aesXTSencrypt(&s, n, d, sizeof d);
		n++;
	}
	return n * (double)sizeof d / 1e6 / ((double)(clock() - t0) / CLOCKS_PER_SEC);
}

static void
ct1(void)
{
	static uchar d[4096];
	uchar key[64];
	AESXTSstate s;
	int i;

	for(i = 0; i < 64; i++)
		key[i] = 3*i + 1;
	memset(d, 0x42, sizeof d);
	/* the halves' comparison is of the key with itself, made public by design: done first */
	setupAESXTSstate(&s, key, 64);
	VALGRIND_MAKE_MEM_UNDEFINED(&s.data, sizeof s.data);
	VALGRIND_MAKE_MEM_UNDEFINED(&s.tweak, sizeof s.tweak);
	VALGRIND_MAKE_MEM_DEFINED(&s.data.setup, sizeof s.data.setup);
	VALGRIND_MAKE_MEM_DEFINED(&s.data.rounds, sizeof s.data.rounds);
	VALGRIND_MAKE_MEM_DEFINED(&s.tweak.setup, sizeof s.tweak.setup);
	VALGRIND_MAKE_MEM_DEFINED(&s.tweak.rounds, sizeof s.tweak.rounds);
	VALGRIND_MAKE_MEM_UNDEFINED(d, sizeof d);
	aesXTSencrypt(&s, 5, d, sizeof d);
	aesXTSdecrypt(&s, 6, d, sizeof d);
	VALGRIND_MAKE_MEM_DEFINED(d, sizeof d);
}

int
main(int argc, char **argv)
{
	double ce, cd;

	if(argc > 1 && strcmp(argv[1], "ct") == 0){
		if(argc > 2){
			hwuse(1);
			if(!hwok())
				return 2;
		}else
			hwuse(0);
		ct1();
		return 0;
	}
	if(argc < 2){
		fprintf(stderr, "usage: xtstest vectors.txt | xtstest ct [hw]\n");
		return 1;
	}
	srand(1619);
	hwuse(0);
	vectors(argv[1], "C");
	ecb("C");
	properties("C");
	ce = speed(0);
	cd = speed(1);
	if(cases < 90)
		fail("C", "too few vectors read", cases);
	hwuse(1);
	if(hwok()){
		cases = 0;
		vectors(argv[1], "instructions");
		ecb("instructions");
		properties("instructions");
		cross();
		printf("XTS-AES-256 MB/s, 4096-byte units: C %.0f encrypt %.0f decrypt; instructions %.0f encrypt %.0f decrypt\n",
			ce, cd, speed(0), speed(1));
	}else
		printf("XTS-AES-256 MB/s, 4096-byte units: C %.0f encrypt %.0f decrypt; SKIP: no AES instructions here\n", ce, cd);
	if(!failed)
		printf("PASS: XTS-AES-256: %d known answers both ways on every path, whole blocks, refusals\n", cases);
	return failed;
}
