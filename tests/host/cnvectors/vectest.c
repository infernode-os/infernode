/*
 * tests/host/cnvectors/vectest.c: libsec against the vectors of
 * crypto-notes' standards note, as convert.py writes them (which says
 * what the cases are and what is left out).  tests/host/cn_vectors_test.sh
 * builds and runs it.
 *
 *	vectest cases
 *
 * A line is "op arg ... => result ...", hex throughout, - for no bytes
 * and ! for a refusal.  AES and AES-GCM are run through aes.c's and
 * aesgcm.c's own C and again through the processor's instructions
 * where it has them.  Keyring's Ed25519 is glue and arithmetic in one
 * file, included here as tests/host/ed25519/edtest.c includes it.
 */
#include <stdio.h>
#include "../../../libkeyring/ed25519alg.c"

void	aesamd64use(int);
void	ghashamd64use(int);

int	fprint(int fd, char *fmt, ...) { USED(fd); USED(fmt); return 0; }
void*	mallocz(ulong n, int clr) { USED(clr); return calloc(1, n); }
void	sysfatal(char *fmt, ...) { fprintf(stderr, "vectest: sysfatal: %s\n", fmt); exit(3); }
void	werrstr(char *fmt, ...) { USED(fmt); }

/* genrandom gives what a case queued: ML-KEM's seeds and message */
static uchar rndq[128];
static int nrnd, rndoff;
void
genrandom(uchar *p, int n)
{
	if(rndoff + n > nrnd){
		fprintf(stderr, "vectest: genrandom asked for bytes no case gave\n");
		exit(3);
	}
	memmove(p, rndq + rndoff, n);
	rndoff += n;
}
int	genrandomtry(uchar *p, int n) { genrandom(p, n); return 0; }
void	prng(uchar *p, int n) { genrandom(p, n); }

enum { Maxargs = 12, Maxline = 1<<17, Maxbytes = 1<<15 };

typedef struct Arg Arg;
struct Arg {
	uchar	*p;
	int	n;
	int	refused;	/* "!" */
};

static int fails, checks, lineno;
static char *curop;

static void
fail(char *what)
{
	fails++;
	if(fails <= 20)
		printf("FAIL: line %d: %s: %s\n", lineno, curop, what);
}

static int
unhex(char *s, Arg *a)
{
	int n, c, i, v;

	a->refused = 0;
	a->n = 0;
	a->p = malloc(strlen(s)/2 + 1);
	if(strcmp(s, "-") == 0)
		return 0;
	if(strcmp(s, "!") == 0){
		a->refused = 1;
		return 0;
	}
	for(n = 0; s[0] != 0 && s[1] != 0; s += 2, n++){
		v = 0;
		for(i = 0; i < 2; i++){
			c = s[i];
			v <<= 4;
			if(c >= '0' && c <= '9')
				v |= c - '0';
			else if(c >= 'a' && c <= 'f')
				v |= c - 'a' + 10;
			else if(c >= 'A' && c <= 'F')
				v |= c - 'A' + 10;
			else
				return -1;
		}
		a->p[n] = v;
	}
	if(s[0] != 0)
		return -1;
	a->n = n;
	return 0;
}

static void
same(uchar *got, int ngot, Arg *want, char *what)
{
	checks++;
	if(want->refused || ngot != want->n || memcmp(got, want->p, ngot) != 0)
		fail(what);
}

static void
is(int ok, char *what)
{
	checks++;
	if(!ok)
		fail(what);
}

/* a case's number: a count, or the bits of an answer */
static long
number(Arg *a)
{
	long v;
	int i;

	v = 0;
	for(i = 0; i < a->n; i++)
		v = v<<8 | a->p[i];
	return v;
}

static void
gcm(int enc, Arg *a, Arg *r)
{
	AESGCMstate s;
	uchar *buf, tag[16];
	int n, hw, rv;

	if(a[0].n != 16 && a[0].n != 24 && a[0].n != 32){
		is(r->refused, "a key of no AES length was to be refused");	/* nothing takes one */
		return;
	}
	for(hw = 0; hw < 2; hw++){
		aesamd64use(hw);
		ghashamd64use(hw);
		setupAESGCMstate(&s, a[0].p, a[0].n, a[1].p, a[1].n);
		if(enc){
			n = a[3].n;
			buf = malloc(n + 16);
			memmove(buf, a[3].p, n);
			rv = aesgcm_encrypt(buf, n, a[2].p, a[2].n, buf + n, &s);
			if(r->refused)
				is(rv != 0, "encryption was to be refused");
			else{
				is(rv == 0, "encryption refused");
				same(buf, n + 16, r, hw ? "ciphertext and tag (instructions)" : "ciphertext and tag (C)");
			}
		}else{
			n = a[3].n - 16;
			if(n < 0){
				is(r->refused, "a text shorter than a tag was to be refused");
				continue;
			}
			buf = malloc(n + 1);
			memmove(buf, a[3].p, n);
			memmove(tag, a[3].p + n, 16);
			rv = aesgcm_decrypt(buf, n, a[2].p, a[2].n, tag, &s);
			if(r->refused)
				is(rv != 0, hw ? "a bad text was taken (instructions)" : "a bad text was taken (C)");
			else{
				is(rv == 0, "a good text was refused");
				same(buf, n, r, hw ? "plaintext (instructions)" : "plaintext (C)");
			}
		}
		free(buf);
	}
	aesamd64use(1);
	ghashamd64use(1);
}

static void
ccp(int enc, Arg *a, Arg *r)
{
	uchar *buf, tag[16];
	int n, rv;

	if(enc){
		n = a[3].n;
		buf = malloc(n + 16);
		memmove(buf, a[3].p, n);
		ccpoly_encrypt(buf, n, a[2].p, a[2].n, buf + n, a[0].p, a[1].p);
		same(buf, n + 16, r, "ciphertext and tag");
	}else{
		n = a[3].n - 16;
		buf = malloc(n + 1);
		memmove(buf, a[3].p, n);
		memmove(tag, a[3].p + n, 16);
		rv = ccpoly_decrypt(buf, n, a[2].p, a[2].n, tag, a[0].p, a[1].p);
		if(r->refused)
			is(rv != 0, "a bad text was taken");
		else{
			is(rv == 0, "a good text was refused");
			same(buf, n, r, "plaintext");
		}
	}
	free(buf);
}

static void
aesblock(int enc, Arg *a, Arg *r)
{
	AESstate s;
	uchar buf[16], iv[16];
	int hw;

	for(hw = 0; hw < 2; hw++){
		aesamd64use(hw);
		memset(iv, 0, sizeof iv);
		setupAESstate(&s, a[0].p, a[0].n, iv);
		memmove(buf, a[1].p, 16);
		if(enc)
			aesCBCencrypt(buf, 16, &s);	/* one block under an IV of zeros is the cipher */
		else
			aesCBCdecrypt(buf, 16, &s);
		same(buf, 16, r, hw ? "block (instructions)" : "block (C)");
	}
	aesamd64use(1);
}

static void
ecdh256(Arg *a, Arg *r)
{
	ECpoint q;
	uchar ss[32];
	int rv;

	memmove(&q, a[1].p, 64);
	rv = p256_ecdh(ss, a[0].p, &q);
	if(r->refused)
		is(rv != 0, "a point not of the curve was taken");
	else{
		is(rv == 0, "a good point was refused");
		same(ss, 32, r, "shared secret");
	}
}

/* the point is of the curve if 1*Q is made of it and is Q */
static void
valid(int bits, Arg *a, Arg *r)
{
	uchar one[48], ss[48];
	ECpoint q;
	ECpoint384 q3;
	int n, rv, want;

	n = bits/8;
	want = number(r);
	memset(one, 0, sizeof one);
	one[n-1] = 1;
	if(bits == 256){
		memmove(q.x, a[0].p, 32);
		memmove(q.y, a[1].p, 32);
		rv = p256_ecdh(ss, one, &q);
	}else{
		memmove(q3.x, a[0].p, 48);
		memmove(q3.y, a[1].p, 48);
		rv = p384_ecdh(ss, one, &q3);
	}
	if(want)
		is(rv == 0 && memcmp(ss, a[0].p, n) == 0, "a point of the curve was refused");
	else
		is(rv != 0, "a point not of the curve was taken");
}

static void
ecdsaverify(int bits, Arg *a, Arg *r)
{
	uchar sig[96];
	ECpoint q;
	ECpoint384 q3;
	int n, rv;

	n = bits/8;
	memmove(sig, a[3].p, n);
	memmove(sig + n, a[4].p, n);
	if(bits == 256){
		memmove(q.x, a[0].p, 32);
		memmove(q.y, a[1].p, 32);
		rv = p256_ecdsa_verify(sig, &q, a[2].p, a[2].n);
	}else{
		memmove(q3.x, a[0].p, 48);
		memmove(q3.y, a[1].p, 48);
		rv = p384_ecdsa_verify(sig, &q3, a[2].p, a[2].n);
	}
	is((rv == 1) == (number(r) != 0), number(r) ? "a good signature was refused" : "a bad signature was taken");
}

static void
mlkem(int set, Arg *a, Arg *r)
{
	static uchar pk[MLKEM1024_PKLEN], sk[MLKEM1024_SKLEN], ct[MLKEM1024_CTLEN];
	uchar ss[32];
	int rv;

	memmove(rndq, a[0].p, 32);
	memmove(rndq + 32, a[1].p, 32);
	nrnd = 64;
	rndoff = 0;
	rv = set == 1024 ? mlkem1024_keygen(pk, sk) : mlkem768_keygen(pk, sk);
	is(rv == 0, "key generation refused");
	same(pk, r[0].n, &r[0], "encapsulation key");
	same(sk, r[1].n, &r[1], "decapsulation key");
	memmove(rndq, a[2].p, 32);
	nrnd = 32;
	rndoff = 0;
	rv = set == 1024 ? mlkem1024_encaps(ct, ss, pk) : mlkem768_encaps(ct, ss, pk);
	is(rv == 0, "encapsulation refused");
	same(ct, r[2].n, &r[2], "ciphertext");
	same(ss, 32, &r[3], "shared secret");
	rv = set == 1024 ? mlkem1024_decaps(ss, ct, sk) : mlkem768_decaps(ss, ct, sk);
	is(rv == 0, "decapsulation refused");
	same(ss, 32, &r[3], "decapsulated secret");
}

static void
docase(char *op, Arg *a, int na, Arg *r, int nr)
{
	uchar out[Maxbytes], pk[32], pt[32];
	long i, n;
	int rv;

	USED(na); USED(nr);
	if(strcmp(op, "gcm-enc") == 0)
		gcm(1, a, r);
	else if(strcmp(op, "gcm-dec") == 0)
		gcm(0, a, r);
	else if(strcmp(op, "ccp-enc") == 0)
		ccp(1, a, r);
	else if(strcmp(op, "ccp-dec") == 0)
		ccp(0, a, r);
	else if(strcmp(op, "aes-enc") == 0)
		aesblock(1, a, r);
	else if(strcmp(op, "aes-dec") == 0)
		aesblock(0, a, r);
	else if(strcmp(op, "ed-verify") == 0){
		/*
		 * the answer is two bits, the first RFC 8032's check
		 * and the second the one that multiplies by the
		 * cofactor.  Where they differ (a point of small order
		 * in the key or R) either is an answer: the count of
		 * each is printed
		 */
		rv = ed25519_raw_verify(a[2].p, a[0].p, a[1].p, a[1].n);
		n = number(r);
		if(n == 0x11)
			is(rv == 1, "a good signature was refused");
		else if(n == 0)
			is(rv == 0, "a bad signature was taken");
		else
			printf("note: line %d: the checks differ (%02lx): libsec %s\n", lineno, n, rv ? "takes it" : "refuses it");
	}else if(strcmp(op, "ed-sign") == 0){
		ed25519_raw_sign(out, a[0].p, a[1].p, a[1].n);
		same(out, 64, r, "signature");
	}else if(strcmp(op, "ed-pub") == 0){
		ed25519_raw_pubkey(pk, a[0].p);
		same(pk, 32, r, "public key");
	}else if(strcmp(op, "x25519") == 0){
		x25519(out, a[0].p, a[1].p);
		same(out, 32, r, "result");
	}else if(strcmp(op, "x25519-iter") == 0){
		/* RFC 7748 5.2: k and u begin the same; the result is the next k, the old k the next u */
		memmove(out, a[1].p, 32);
		memmove(pt, a[1].p, 32);
		n = number(&a[0]);
		for(i = 0; i < n; i++){
			x25519(pk, out, pt);
			memmove(pt, out, 32);
			memmove(out, pk, 32);
		}
		same(out, 32, r, "result");
	}else if(strcmp(op, "ecdh256") == 0)
		ecdh256(a, r);
	else if(strcmp(op, "valid256") == 0)
		valid(256, a, r);
	else if(strcmp(op, "valid384") == 0)
		valid(384, a, r);
	else if(strcmp(op, "ecdsa256-verify") == 0)
		ecdsaverify(256, a, r);
	else if(strcmp(op, "ecdsa384-verify") == 0)
		ecdsaverify(384, a, r);
	else if(strcmp(op, "sha256") == 0){
		sha256(a[0].p, a[0].n, out, nil);
		same(out, 32, r, "digest");
	}else if(strcmp(op, "sha384") == 0){
		sha384(a[0].p, a[0].n, out, nil);
		same(out, 48, r, "digest");
	}else if(strcmp(op, "sha512") == 0){
		sha512(a[0].p, a[0].n, out, nil);
		same(out, 64, r, "digest");
	}else if(strcmp(op, "sha3-256") == 0){
		sha3_256(a[0].p, a[0].n, out);
		same(out, 32, r, "digest");
	}else if(strcmp(op, "sha3-512") == 0){
		sha3_512(a[0].p, a[0].n, out);
		same(out, 64, r, "digest");
	}else if(strcmp(op, "shake128") == 0 || strcmp(op, "shake256") == 0){
		n = number(&a[1]);
		if(n > Maxbytes){
			fail("more output than the test has room for");
			return;
		}
		if(op[5] == '1')
			shake128(a[0].p, a[0].n, out, n);
		else
			shake256(a[0].p, a[0].n, out, n);
		same(out, n, r, "output");
	}else if(strcmp(op, "mlkem1024") == 0)
		mlkem(1024, a, r);
	else if(strcmp(op, "mlkem768") == 0)
		mlkem(768, a, r);
	else if(strcmp(op, "mlkem1024-dec") == 0 || strcmp(op, "mlkem768-dec") == 0){
		rv = op[5] == '1' ? mlkem1024_decaps(out, a[1].p, a[0].p) : mlkem768_decaps(out, a[1].p, a[0].p);
		is(rv == 0, "decapsulation refused");
		same(out, 32, r, "the secret of a ciphertext that is not the key's");
	}else
		fail("an operation the test does not know");
}

int
main(int argc, char **argv)
{
	static char line[Maxline];
	Arg a[Maxargs], r[Maxargs];
	char *w, *op;
	FILE *f;
	int na, nr, after, bad, i, cases;

	if(argc != 2 || (f = fopen(argv[1], "r")) == nil){
		fprintf(stderr, "usage: vectest cases\n");
		return 2;
	}
	cases = 0;
	while(fgets(line, sizeof line, f) != nil){
		lineno++;
		op = strtok(line, " \n");
		if(op == nil)
			continue;
		curop = op;
		na = nr = after = bad = 0;
		while((w = strtok(nil, " \n")) != nil){
			if(strcmp(w, "=>") == 0){
				after = 1;
				continue;
			}
			if(na >= Maxargs || nr >= Maxargs){
				bad = 1;
				break;
			}
			if(unhex(w, after ? &r[nr] : &a[na]) < 0)
				bad = 1;
			if(after)
				nr++;
			else
				na++;
		}
		if(bad || nr == 0)
			fail("a line that is no case");
		else{
			cases++;
			docase(op, a, na, r, nr);
		}
		for(i = 0; i < na; i++)
			free(a[i].p);
		for(i = 0; i < nr; i++)
			free(r[i].p);
	}
	printf("%d cases, %d checks, %d failed\n", cases, checks, fails);
	return fails != 0;
}
