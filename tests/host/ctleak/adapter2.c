/*
 * tests/host/ctleak/adapter2.c: the rest of libsec, libmp's part in it
 * and Keyring's Ed25519, described for the leak tools of crypto-notes
 * as adapter.c describes the core: P-256, secp256k1, Ed25519, X25519's
 * base-point form, ChaCha20-Poly1305, AES-256 by aes.c's own C (what a
 * processor with no AES instructions runs: the Pi 3 and 4, RISC-V) in
 * GCM and CBC, CBC by the instructions, RSA's private operation, DSA's
 * signature, HMAC_DRBG, the digests of a secret message, and SLH-DSA's
 * key generation and signature.
 *
 * Keyring's Ed25519 is glue and arithmetic in one file, included here
 * as tests/host/ed25519/edtest.c includes it.
 *
 * genrandom hands out the bytes an operation queued (feed), which are
 * an input and secret; while a key is being prepared, which is not
 * tested, it is SHAKE256 of the operation's seed (feedx).
 */
#include "../../../libkeyring/ed25519alg.c"
#include "ct.h"

void	aesamd64use(int);
void	ghashamd64use(int);

/* Keyring's glue's needs of lib9, which nothing here reaches; libmp's */
int	fprint(int fd, char *fmt, ...) { USED(fd); USED(fmt); return 0; }
void*	mallocz(ulong n, int clr) { USED(clr); return calloc(1, n); }
void	sysfatal(char *fmt, ...) { USED(fmt); abort(); }
void	werrstr(char *fmt, ...) { USED(fmt); }

static const uchar *rnd; static int nrnd, rndoff, rndx;
static SHA3state xs;
void genrandom(uchar *p, int n) { int i; if (rndx) { shake256_squeeze(&xs, p, n); return; } for (i = 0; i < n; i++) { p[i] = rnd[rndoff % nrnd]; rndoff++; } }
int genrandomtry(uchar *p, int n) { genrandom(p, n); return 0; }
void prng(uchar *p, int n) { genrandom(p, n); }
int prngtry(uchar *p, int n) { genrandom(p, n); return 0; }
static void feed(const uchar *p, int n) { rnd = p; nrnd = n; rndoff = 0; rndx = 0; }
static void feedx(const uchar *p, int n) { shake256_init(&xs); shake256_absorb(&xs, p, n); shake256_finalize(&xs); rndx = 1; }

/* a scalar in 1..2^255-1, whatever the input */
static void scalar(uchar *d, const uchar *in) { int i, z = 0; memmove(d, in, 32); d[0] &= 0x7f; for (i = 0; i < 32; i++) z |= d[i]; if (!z) d[31] = 1; }

/* P-256, as adapter.c has P-384 */
static void ecdh_prep(const struct ct_op *op, uint8_t *w, uint8_t *sec, const uint8_t *in) {
    uchar d[32], s[32]; ECpoint q; (void)op;
    scalar(w, in); memset(sec, 1, 32);
    scalar(s, in + 32); feed(s, 32); p256_keygen(d, &q); memmove(w + 32, &q, 64);
}
static int ecdh_run(const struct ct_op *op, uint8_t *out, const uint8_t *w) { (void)op; return p256_ecdh(out, (uchar *)w, (ECpoint *)(w + 32)); }
static void sign_prep(const struct ct_op *op, uint8_t *w, uint8_t *sec, const uint8_t *in) {
    (void)op; scalar(w, in); memmove(w + 32, in + 32, 32 + 64); memset(sec, 1, 32); memset(sec + 64, 1, 64);
}
static int sign_run(const struct ct_op *op, uint8_t *out, const uint8_t *w) { (void)op; feed(w + 64, 64); return p256_ecdsa_sign(out, (uchar *)w, (uchar *)w + 32, 32); }
static void kg_prep(const struct ct_op *op, uint8_t *w, uint8_t *sec, const uint8_t *in) { (void)op; scalar(w, in); memset(sec, 1, 32); }
static int kg_run(const struct ct_op *op, uint8_t *out, const uint8_t *w) { (void)op; feed(w, 32); return p256_keygen(out, (ECpoint *)(out + 32)); }

/* secp256k1: the signature's nonce is RFC 6979's, of the key and the hash.  inputs Priv:32,hash:32 */
static void k1_prep(const struct ct_op *op, uint8_t *w, uint8_t *sec, const uint8_t *in) { (void)op; scalar(w, in); memmove(w + 32, in + 32, 32); memset(sec, 1, 32); }
static int k1sign_run(const struct ct_op *op, uint8_t *out, const uint8_t *w) { (void)op; return secp256k1_sign(out, (uchar *)w, (uchar *)w + 32, 32); }
static int k1pub_run(const struct ct_op *op, uint8_t *out, const uint8_t *w) { (void)op; return secp256k1_pubkey(out, (uchar *)w); }

/* Ed25519.  inputs Seed:32,msg:64 */
static int edsign_run(const struct ct_op *op, uint8_t *out, const uint8_t *w) { (void)op; ed25519_raw_sign(out, w, w + 32, 64); return 0; }
static int edpub_run(const struct ct_op *op, uint8_t *out, const uint8_t *w) { (void)op; ed25519_raw_pubkey(out, w); return 0; }

/* X25519 with the base point.  inputs Scalar:32 */
static int xbase_run(const struct ct_op *op, uint8_t *out, const uint8_t *w) { (void)op; x25519_base(out, (uchar *)w); return 0; }

/* ChaCha20-Poly1305.  inputs Key:32,nonce:12,aad:16,Dat:80 */
static int cc_run(const struct ct_op *op, uint8_t *out, const uint8_t *w) {
    (void)op; memmove(out, w + 60, 80);
    ccpoly_encrypt(out, 80, (uchar *)w + 44, 16, out + 80, (uchar *)w, (uchar *)w + 32);
    return 0;
}
/* inputs Case:good|badtag,Key:32,nonce:12,aad:16,Dat:80   work: key nonce aad ct tag */
static void ccd_prep(const struct ct_op *op, uint8_t *w, uint8_t *sec, const uint8_t *in) {
    (void)op; memmove(w, in + 1, 140); ccpoly_encrypt(w + 60, 80, w + 44, 16, w + 140, w, w + 32);
    if (in[0]) w[155] ^= 1;
    memset(sec, 1, 32);
}
static int ccd_run(const struct ct_op *op, uint8_t *out, const uint8_t *w) {
    (void)op; memmove(out, w + 60, 80);
    out[80] = ccpoly_decrypt(out, 80, (uchar *)w + 44, 16, (uchar *)w + 140, (uchar *)w, (uchar *)w + 32) != 0;
    ct_public(out + 80, 1);
    return 0;
}

/* AES-256: op->len 0 is aes.c's and aesgcm.c's own C, 1 the processor's instructions */
/* The switch asks the processor what it has (CPUID), and asked in a run it loses the taint of the */
/* registers CPUID writes: it is asked when the library is loaded, and again only on a change. */
static int hwcur = -1;
__attribute__((constructor)) static void hwfirst(void) { aesamd64use(1); ghashamd64use(1); hwcur = 1; }
static void hw(const struct ct_op *op) { if (hwcur != op->len) { aesamd64use(op->len); ghashamd64use(op->len); hwcur = op->len; } }
static int gcm_run(const struct ct_op *op, uint8_t *out, const uint8_t *w) {
    AESGCMstate s; int r;
    hw(op); setupAESGCMstate(&s, (uchar *)w, 32, (uchar *)w + 32, 12);
    memmove(out, w + 60, 80);
    r = aesgcm_encrypt(out, 80, (uchar *)w + 44, 16, out + 80, &s); secureZero(&s, sizeof s); return r;
}
static void gcmd_prep(const struct ct_op *op, uint8_t *w, uint8_t *sec, const uint8_t *in) {
    AESGCMstate s;
    hw(op); memmove(w, in + 1, 140); setupAESGCMstate(&s, w, 32, w + 32, 12); aesgcm_encrypt(w + 60, 80, w + 44, 16, w + 140, &s);
    if (in[0]) w[155] ^= 1;
    memset(sec, 1, 32);
}
static int gcmd_run(const struct ct_op *op, uint8_t *out, const uint8_t *w) {
    AESGCMstate s;
    hw(op); setupAESGCMstate(&s, (uchar *)w, 32, (uchar *)w + 32, 12);
    memmove(out, w + 60, 80);
    out[80] = aesgcm_decrypt(out, 80, (uchar *)w + 44, 16, (uchar *)w + 140, &s) != 0;
    secureZero(&s, sizeof s);
    ct_public(out + 80, 1);
    return 0;
}
/* CBC.  inputs Key:32,iv:16,Dat:80; decryption is of what is given */
static int cbc_run(const struct ct_op *op, uint8_t *out, const uint8_t *w) {
    AESstate s;
    hw(op); setupAESstate(&s, (uchar *)w, 32, (uchar *)w + 32); memmove(out, w + 48, 80);
    if (op->arg) aesCBCdecrypt(out, 80, &s); else aesCBCencrypt(out, 80, &s);
    secureZero(&s, sizeof s); return 0;
}

/* HMAC_DRBG.  inputs K:64,V:64 */
static int drbg_run(const struct ct_op *op, uint8_t *out, const uint8_t *w) {
    uchar kv[128]; (void)op;
    memmove(kv, w, 128); hmacdrbggen(kv, kv + 64, out, 100); memmove(out + 100, kv, 128); secureZero(kv, sizeof kv); return 0;
}
/* inputs K:64,V:64,Entropy:64 */
static int drbgseed_run(const struct ct_op *op, uint8_t *out, const uint8_t *w) {
    uchar kv[128]; (void)op;
    memmove(kv, w, 128); hmacdrbgreseed(kv, kv + 64, (uchar *)w + 128, 64); memmove(out, kv, 128); secureZero(kv, sizeof kv); return 0;
}

/* the digests of a secret.  inputs Msg:150 */
static int sha256_run(const struct ct_op *op, uint8_t *out, const uint8_t *w) { (void)op; sha256((uchar *)w, 150, out, nil); return 0; }
static int sha384_run(const struct ct_op *op, uint8_t *out, const uint8_t *w) { (void)op; sha384((uchar *)w, 150, out, nil); return 0; }
static int sha512_run(const struct ct_op *op, uint8_t *out, const uint8_t *w) { (void)op; sha512((uchar *)w, 150, out, nil); return 0; }
static int sha3_run(const struct ct_op *op, uint8_t *out, const uint8_t *w) { (void)op; sha3_256(w, 150, out); return 0; }
static int shake_run(const struct ct_op *op, uint8_t *out, const uint8_t *w) { (void)op; shake256(w, 150, out, 200); return 0; }
static int hmac256_run(const struct ct_op *op, uint8_t *out, const uint8_t *w) { (void)op; hmac_sha256((uchar *)w + 32, 100, (uchar *)w, 32, out, nil); return 0; }

/*
 * RSA's private operation, 2048 bits.  inputs seed=32,c:256,rnd:300 (the seed one for a process;
 * the blinding number known: tests/host/ctleak/accept says why)
 * work: the key's numbers as bytes, each Rlen long, then c, then what
 * genrandom gives the blinding.  n and e are public.
 */
enum { Rlen = 256, Rn = 0, Re, Rd, Rp, Rq, Rkp, Rkq, Rc2, Rc, Rrnd, Rwork = Rrnd*Rlen + 300 };
static void be(mpint *b, uint8_t *p) { uchar t[Rlen]; int n; n = mptobe(b, t, Rlen, nil); memset(p, 0, Rlen); memmove(p + Rlen - n, t, n); secureZero(t, sizeof t); }
static void rsa_prep(const struct ct_op *op, uint8_t *w, uint8_t *sec, const uint8_t *in) {
    static uint8_t key[Rc*Rlen]; static int have; RSApriv *k; (void)op;
    if (!have) {	/* one key a process: the tools give the seed once, and libmp is not called between tested calls */
        feedx(in, 32);
        for (;;) {	/* as Keyring does: a modulus of the bits asked for */
            k = rsagen(2048, 17, 8);
            if (mpsignif(k->pub.n) == 2048) break;
            rsaprivfree(k);
        }
        be(k->pub.n, key + Rn*Rlen); be(k->pub.ek, key + Re*Rlen); be(k->dk, key + Rd*Rlen); be(k->p, key + Rp*Rlen); be(k->q, key + Rq*Rlen);
        be(k->kp, key + Rkp*Rlen); be(k->kq, key + Rkq*Rlen); be(k->c2, key + Rc2*Rlen);
        rsaprivfree(k); have = 1;
    }
    memmove(w, key, sizeof key);
    memmove(w + Rc*Rlen, in + 32, Rlen); w[Rc*Rlen] &= 0x3f;	/* below n */
    memmove(w + Rrnd*Rlen, in + 32 + Rlen, 300);
    { int i; for (i = 7; i < 300; i += 8) w[Rrnd*Rlen + i] |= 1; }	/* a blinding number that is not 0, whatever the input */
    memset(sec + Rd*Rlen, 1, 6*Rlen);
}
static int rsa_run(const struct ct_op *op, uint8_t *out, const uint8_t *w) {
    RSApriv k; mpint *c, *m; int r; (void)op;
    k.pub.n = betomp((uchar *)w + Rn*Rlen, Rlen, nil); k.pub.ek = betomp((uchar *)w + Re*Rlen, Rlen, nil);
    k.dk = betomp((uchar *)w + Rd*Rlen, Rlen, nil); k.p = betomp((uchar *)w + Rp*Rlen, Rlen, nil); k.q = betomp((uchar *)w + Rq*Rlen, Rlen, nil);
    k.kp = betomp((uchar *)w + Rkp*Rlen, Rlen, nil); k.kq = betomp((uchar *)w + Rkq*Rlen, Rlen, nil); k.c2 = betomp((uchar *)w + Rc2*Rlen, Rlen, nil);
    c = betomp((uchar *)w + Rc*Rlen, Rlen, nil);
    feed(w + Rrnd*Rlen, 300);
    m = rsadecrypt(&k, c, nil);
    r = m == nil;
    if (m != nil) { be(m, out); mpfree(m); }
    mpfree(c); mpfree(k.pub.n); mpfree(k.pub.ek); mpfree(k.dk); mpfree(k.p); mpfree(k.q); mpfree(k.kp); mpfree(k.kq); mpfree(k.c2);
    return r;
}

/* SLH-DSA-SHA2-192s.  key generation: inputs Skseed:24,Skprf:24,pkseed:24 */
static int slhkg_run(const struct ct_op *op, uint8_t *out, const uint8_t *w) { (void)op; return slhdsa_keygen_internal(192, out, out + SLHDSA192S_PKLEN, w, w + 24, w + 48); }
/* signature.  inputs Skseed:24,Skprf:24,pkseed:24,msg:64,rnd:24   work: sk | msg | rnd */
static void slhsign_prep(const struct ct_op *op, uint8_t *w, uint8_t *sec, const uint8_t *in) {
    static uchar pk[SLHDSA192S_PKLEN]; (void)op;
    slhdsa_keygen_internal(192, pk, w, in, in + 24, in + 48); memmove(w + SLHDSA192S_SKLEN, in + 72, 88);
    memset(sec, 1, 48);
}
static int slhsign_run(const struct ct_op *op, uint8_t *out, const uint8_t *w) {
    (void)op; return slhdsa_sign_internal(192, out, w + SLHDSA192S_SKLEN, 64, w + SLHDSA192S_SKLEN + 64, w);
}

static const struct ct_op ops[] = {
    {"p256", "ecdh", "Priv:32,peer:32", 32, 0, 96, ecdh_prep, ecdh_run, 0, 0},
    {"p256", "ecdsa_sign", "Priv:32,hash:32,Rnd:64", 64, 0, 128, sign_prep, sign_run, 0, 0},
    {"p256", "keygen", "Rnd:32", 96, 0, 32, kg_prep, kg_run, 0, 0},
    {"secp256k1", "sign", "Priv:32,hash:32", 65, 0, 64, k1_prep, k1sign_run, 0, 0},
    {"secp256k1", "pubkey", "Priv:32,unused:32", 65, 0, 64, k1_prep, k1pub_run, 0, 0},
    {"ed25519", "sign", "Seed:32,msg:64", 64, 0, 0, 0, edsign_run, 0, 0},
    {"ed25519", "pubkey", "Seed:32", 32, 0, 0, 0, edpub_run, 0, 0},
    {"x25519", "base", "Scalar:32", 32, 0, 0, 0, xbase_run, 0, 0},
    {"chacha20poly1305", "encrypt", "Key:32,nonce:12,aad:16,Dat:80", 96, 0, 0, 0, cc_run, 0, 0},
    {"chacha20poly1305", "decrypt", "Case:good|badtag,Key:32,nonce:12,aad:16,Dat:80", 81, 0, 156, ccd_prep, ccd_run, 0, 0},
    {"aes256c", "gcm_encrypt", "Key:32,iv:12,aad:16,Dat:80", 96, 0, 0, 0, gcm_run, 0, 0},
    {"aes256c", "gcm_decrypt", "Case:good|badtag,Key:32,iv:12,aad:16,Dat:80", 81, 0, 156, gcmd_prep, gcmd_run, 0, 0},
    {"aes256c", "cbc_encrypt", "Key:32,iv:16,Dat:80", 80, 0, 0, 0, cbc_run, 0, 0},
    {"aes256c", "cbc_decrypt", "Key:32,iv:16,Dat:80", 80, 0, 0, 0, cbc_run, "d", 0},
    {"aes256", "cbc_encrypt", "Key:32,iv:16,Dat:80", 80, 0, 0, 0, cbc_run, 0, 1},
    {"aes256", "cbc_decrypt", "Key:32,iv:16,Dat:80", 80, 0, 0, 0, cbc_run, "d", 1},
    {"hmacdrbg", "generate", "K:64,V:64", 228, 0, 0, 0, drbg_run, 0, 0},
    {"hmacdrbg", "reseed", "K:64,V:64,Entropy:64", 128, 0, 0, 0, drbgseed_run, 0, 0},
    {"sha256", "digest", "Msg:150", 32, 0, 0, 0, sha256_run, 0, 0},
    {"sha256", "hmac", "Key:32,msg:100", 32, 0, 0, 0, hmac256_run, 0, 0},
    {"sha384", "digest", "Msg:150", 48, 0, 0, 0, sha384_run, 0, 0},
    {"sha512", "digest", "Msg:150", 64, 0, 0, 0, sha512_run, 0, 0},
    {"sha3", "sha3_256", "Msg:150", 32, 0, 0, 0, sha3_run, 0, 0},
    {"sha3", "shake256", "Msg:150", 200, 0, 0, 0, shake_run, 0, 0},
    {"rsa2048", "decrypt_key", "seed=32,c:256,rnd:300", Rlen, CT_VARIES, Rwork, rsa_prep, rsa_run, 0, 1},
    {"slhdsa192s", "keygen", "Skseed:24,Skprf:24,pkseed:24", SLHDSA192S_PKLEN + SLHDSA192S_SKLEN, 0, 0, 0, slhkg_run, 0, 0},
    {"slhdsa192s", "sign", "Skseed:24,Skprf:24,pkseed:24,msg:64,rnd:24", SLHDSA192S_SIGLEN, CT_VARIES, SLHDSA192S_SKLEN + 88, slhsign_prep, slhsign_run, 0, 0},
};
static const struct ct_lib lib = {CT_ABI, "libsec2", sizeof ops / sizeof *ops, ops};
const struct ct_lib *ct_open(const char *arg) { return arg[0] == 0 ? &lib : NULL; }
