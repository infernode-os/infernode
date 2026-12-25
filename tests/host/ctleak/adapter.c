/*
 * tests/host/ctleak/adapter.c: libsec's core primitives described for the
 * leak tools of crypto-notes (tools/ct, whose ct.h says what an adapter
 * is); tests/host/ct_leak_test.sh builds and runs it.
 *
 * An operation lists its inputs; a name in upper case is a secret.  Where
 * there is a prepare function it builds, untested, the bytes the
 * operation reads (a key pair from a seed, a ciphertext) and marks which
 * of them are secret.
 *
 * genrandom is the adapter's: it hands out the bytes an operation
 * queued, which are an input, and secret.
 *
 * ct_open("") varies ML-KEM's key with the secrets, for the tools that
 * follow secrets.  ct_open("fixedkey") keeps one key for a process, for
 * the timing test: the time to expand the public matrix follows the
 * public seed rho, which comes of the key's seed.
 */
#include "os.h"
#include <libsec.h>
#include "ct.h"

static const uchar *rnd; static int nrnd, rndoff;
void genrandom(uchar *p, int n) { int i; for (i = 0; i < n; i++) { p[i] = rnd[rndoff % nrnd]; rndoff++; } }
int genrandomtry(uchar *p, int n) { genrandom(p, n); return 0; }
static void feed(const uchar *p, int n) { rnd = p; nrnd = n; rndoff = 0; }

/* a scalar in 1..2^383-1, whatever the input */
static void scalar(uchar *d, const uchar *in) { int i, z = 0; memmove(d, in, 48); d[0] &= 0x7f; for (i = 0; i < 48; i++) z |= d[i]; if (!z) d[47] = 1; }

/* P-384 ECDH.  inputs Priv:48,peer:48   work: priv 48 | peer point 96 */
static void ecdh_prep(const struct ct_op *op, uint8_t *w, uint8_t *sec, const uint8_t *in) {
    uchar d[48], s[48]; ECpoint384 q; (void)op;
    scalar(w, in); memset(sec, 1, 48);
    scalar(s, in + 48); feed(s, 48); p384_keygen(d, &q); memmove(w + 48, &q, 96);
}
static int ecdh_run(const struct ct_op *op, uint8_t *out, const uint8_t *w) { (void)op; return p384_ecdh(out, (uchar *)w, (ECpoint384 *)(w + 48)); }

/* P-384 ECDSA.  inputs Priv:48,hash:48,Rnd:64   work the same, priv made a scalar */
static void sign_prep(const struct ct_op *op, uint8_t *w, uint8_t *sec, const uint8_t *in) {
    (void)op; scalar(w, in); memmove(w + 48, in + 48, 48 + 64); memset(sec, 1, 48); memset(sec + 96, 1, 64);
}
static int sign_run(const struct ct_op *op, uint8_t *out, const uint8_t *w) { (void)op; feed(w + 96, 64); return p384_ecdsa_sign(out, (uchar *)w, (uchar *)w + 48, 48); }

/* P-384 key generation.  inputs Rnd:48 */
static void kg_prep(const struct ct_op *op, uint8_t *w, uint8_t *sec, const uint8_t *in) { (void)op; scalar(w, in); memset(sec, 1, 48); }
static int kg_run(const struct ct_op *op, uint8_t *out, const uint8_t *w) { (void)op; feed(w, 48); return p384_keygen(out, (ECpoint384 *)(out + 48)); }

/* ML-KEM-768 and -1024 (N the name's number, K the rank) */
#define KEM(N, K) \
static int kemkg##N##_run(const struct ct_op *op, uint8_t *out, const uint8_t *w) { (void)op; feed(w, 64); return mlkem##N##_keygen(out, out + MLKEM##N##_PKLEN); } \
/* inputs seed:64,M:32   work: pk | m */ \
static void enc##N##_prep(const struct ct_op *op, uint8_t *w, uint8_t *sec, const uint8_t *in) { \
    static uchar sk[MLKEM##N##_SKLEN]; (void)op; \
    feed(in, 64); mlkem##N##_keygen(w, sk); memmove(w + MLKEM##N##_PKLEN, in + 64, 32); memset(sec + MLKEM##N##_PKLEN, 1, 32); \
} \
static int enc##N##_run(const struct ct_op *op, uint8_t *out, const uint8_t *w) { (void)op; feed(w + MLKEM##N##_PKLEN, 32); return mlkem##N##_encaps(out, out + MLKEM##N##_CTLEN, w); } \
/* inputs Case:good|changed|garbage,Seed:64,m:32   work: sk | ct.  In sk the encapsulation key and its hash are public. */ \
static void dec##N##_prep(const struct ct_op *op, uint8_t *w, uint8_t *sec, const uint8_t *in) { \
    static uchar pk[MLKEM##N##_PKLEN], ss[32]; uchar *ct = w + MLKEM##N##_SKLEN; int i; (void)op; \
    feed(in + 1, 64); mlkem##N##_keygen(pk, w); \
    feed(in + 65, 32); mlkem##N##_encaps(ct, ss, pk); \
    if (in[0] == 1) ct[MLKEM##N##_CTLEN - 1] ^= 1; \
    if (in[0] == 2) for (i = 0; i < MLKEM##N##_CTLEN; i++) ct[i] = in[65 + i % 32] + i; \
    memset(sec, 1, K * 384); memset(sec + MLKEM##N##_SKLEN - 32, 1, 32); \
} \
static int dec##N##_run(const struct ct_op *op, uint8_t *out, const uint8_t *w) { (void)op; return mlkem##N##_decaps(out, w + MLKEM##N##_SKLEN, w); }
KEM(768, 3)
KEM(1024, 4)

/* ML-DSA-65 and -87 */
#define DSA(N) \
static int dsakg##N##_run(const struct ct_op *op, uint8_t *out, const uint8_t *w) { (void)op; return mldsa_keygen_internal(N, out, out + MLDSA##N##_PKLEN, w); } \
/* inputs Xi:32,msg:64,Rnd:32   work: sk | msg | rnd.  In sk rho (32) and tr (64, after K) are public. */ \
static void dsasign##N##_prep(const struct ct_op *op, uint8_t *w, uint8_t *sec, const uint8_t *in) { \
    static uchar pk[MLDSA##N##_PKLEN]; (void)op; \
    mldsa_keygen_internal(N, pk, w, in); memmove(w + MLDSA##N##_SKLEN, in + 32, 96); \
    memset(sec + 32, 1, 32); memset(sec + 128, 1, MLDSA##N##_SKLEN - 128); memset(sec + MLDSA##N##_SKLEN + 64, 1, 32); \
} \
static int dsasign##N##_run(const struct ct_op *op, uint8_t *out, const uint8_t *w) { \
    (void)op; return mldsa_sign_internal(N, out, w + MLDSA##N##_SKLEN, 64, nil, w + MLDSA##N##_SKLEN + 64, w); \
}
DSA(65)
DSA(87)

/* AES-256-GCM.  inputs Key:32,iv:12,aad:16,Dat:80 */
static int gcm_run(const struct ct_op *op, uint8_t *out, const uint8_t *w) {
    AESGCMstate s; (void)op;
    setupAESGCMstate(&s, (uchar *)w, 32, (uchar *)w + 32, 12);
    memmove(out, w + 60, 80);
    { int r = aesgcm_encrypt(out, 80, (uchar *)w + 44, 16, out + 80, &s); secureZero(&s, sizeof s); return r; }
}
/* decryption of what was encrypted.  inputs Case:good|badtag,Key:32,iv:12,aad:16,Dat:80   work: key iv aad ct tag */
static void gcmd_prep(const struct ct_op *op, uint8_t *w, uint8_t *sec, const uint8_t *in) {
    AESGCMstate s; (void)op;
    memmove(w, in + 1, 140); setupAESGCMstate(&s, w, 32, w + 32, 12); aesgcm_encrypt(w + 60, 80, w + 44, 16, w + 140, &s);
    if (in[0]) w[155] ^= 1;
    memset(sec, 1, 32);
}
static int gcmd_run(const struct ct_op *op, uint8_t *out, const uint8_t *w) {
    AESGCMstate s; (void)op;
    setupAESGCMstate(&s, (uchar *)w, 32, (uchar *)w + 32, 12);
    memmove(out, w + 60, 80);
    out[80] = aesgcm_decrypt(out, 80, (uchar *)w + 44, 16, (uchar *)w + 140, &s) != 0;
    secureZero(&s, sizeof s);
    ct_public(out + 80, 1);
    return 0;
}

/* HMAC-SHA-384.  inputs Key:48,msg:100 */
static int hmac_run(const struct ct_op *op, uint8_t *out, const uint8_t *w) { (void)op; hmac_sha384((uchar *)w + 48, 100, (uchar *)w, 48, out, nil); return 0; }

/* X25519.  inputs Scalar:32,point:32 */
static int x_run(const struct ct_op *op, uint8_t *out, const uint8_t *w) { (void)op; x25519(out, (uchar *)w, (uchar *)w + 32); return 0; }

static const struct ct_op ops[] = {
    {"p384", "ecdh", "Priv:48,peer:48", 48, 0, 144, ecdh_prep, ecdh_run, 0, 0},
    {"p384", "ecdsa_sign", "Priv:48,hash:48,Rnd:64", 96, 0, 160, sign_prep, sign_run, 0, 0},
    {"p384", "keygen", "Rnd:48", 144, 0, 48, kg_prep, kg_run, 0, 0},
    {"mlkem768", "keygen", "Rnd:64", MLKEM768_PKLEN + MLKEM768_SKLEN, 0, 0, 0, kemkg768_run, 0, 0},
    {"mlkem768", "encaps", "seed:64,M:32", MLKEM768_CTLEN + 32, 0, MLKEM768_PKLEN + 32, enc768_prep, enc768_run, 0, 0},
    {"mlkem768", "decaps", "Case:good|changed|garbage,Seed:64,m:32", 32, 0, MLKEM768_SKLEN + MLKEM768_CTLEN, dec768_prep, dec768_run, 0, 0},
    {"mlkem1024", "keygen", "Rnd:64", MLKEM1024_PKLEN + MLKEM1024_SKLEN, 0, 0, 0, kemkg1024_run, 0, 0},
    {"mlkem1024", "encaps", "seed:64,M:32", MLKEM1024_CTLEN + 32, 0, MLKEM1024_PKLEN + 32, enc1024_prep, enc1024_run, 0, 0},
    {"mlkem1024", "decaps", "Case:good|changed|garbage,Seed:64,m:32", 32, 0, MLKEM1024_SKLEN + MLKEM1024_CTLEN, dec1024_prep, dec1024_run, 0, 0},
    {"mldsa65", "keygen", "Xi:32", MLDSA65_PKLEN + MLDSA65_SKLEN, 0, 0, 0, dsakg65_run, 0, 0},
    {"mldsa65", "sign", "Xi:32,msg:64,Rnd:32", MLDSA65_SIGLEN, CT_VARIES, MLDSA65_SKLEN + 96, dsasign65_prep, dsasign65_run, 0, 0},
    {"mldsa87", "keygen", "Xi:32", MLDSA87_PKLEN + MLDSA87_SKLEN, 0, 0, 0, dsakg87_run, 0, 0},
    {"mldsa87", "sign", "Xi:32,msg:64,Rnd:32", MLDSA87_SIGLEN, CT_VARIES, MLDSA87_SKLEN + 96, dsasign87_prep, dsasign87_run, 0, 0},
    {"aes256gcm", "encrypt", "Key:32,iv:12,aad:16,Dat:80", 96, 0, 0, 0, gcm_run, 0, 0},
    {"aes256gcm", "decrypt", "Case:good|badtag,Key:32,iv:12,aad:16,Dat:80", 81, 0, 156, gcmd_prep, gcmd_run, 0, 0},
    {"sha384", "hmac", "Key:48,msg:100", 48, 0, 0, 0, hmac_run, 0, 0},
    {"x25519", "x25519", "Scalar:32,point:32", 32, 0, 0, 0, x_run, 0, 0},
};
static const struct ct_op opsfixed[] = {
    {"p384", "ecdh", "Priv:48,peer:48", 48, 0, 144, ecdh_prep, ecdh_run, 0, 0},
    {"p384", "ecdsa_sign", "Priv:48,hash:48,Rnd:64", 96, 0, 160, sign_prep, sign_run, 0, 0},
    {"p384", "keygen", "Rnd:48", 144, 0, 48, kg_prep, kg_run, 0, 0},
    {"mlkem768", "keygen", "Rnd:64", MLKEM768_PKLEN + MLKEM768_SKLEN, 0, 0, 0, kemkg768_run, 0, 0},
    {"mlkem768", "encaps", "seed=64,M:32", MLKEM768_CTLEN + 32, 0, MLKEM768_PKLEN + 32, enc768_prep, enc768_run, 0, 0},
    {"mlkem768", "decaps", "Case:good|changed|garbage,seed=64,M:32", 32, 0, MLKEM768_SKLEN + MLKEM768_CTLEN, dec768_prep, dec768_run, 0, 0},
    {"mlkem1024", "keygen", "Rnd:64", MLKEM1024_PKLEN + MLKEM1024_SKLEN, 0, 0, 0, kemkg1024_run, 0, 0},
    {"mlkem1024", "encaps", "seed=64,M:32", MLKEM1024_CTLEN + 32, 0, MLKEM1024_PKLEN + 32, enc1024_prep, enc1024_run, 0, 0},
    {"mlkem1024", "decaps", "Case:good|changed|garbage,seed=64,M:32", 32, 0, MLKEM1024_SKLEN + MLKEM1024_CTLEN, dec1024_prep, dec1024_run, 0, 0},
    {"mldsa65", "keygen", "Xi:32", MLDSA65_PKLEN + MLDSA65_SKLEN, 0, 0, 0, dsakg65_run, 0, 0},
    {"mldsa65", "sign", "Xi:32,msg:64,Rnd:32", MLDSA65_SIGLEN, CT_VARIES, MLDSA65_SKLEN + 96, dsasign65_prep, dsasign65_run, 0, 0},
    {"mldsa87", "keygen", "Xi:32", MLDSA87_PKLEN + MLDSA87_SKLEN, 0, 0, 0, dsakg87_run, 0, 0},
    {"mldsa87", "sign", "Xi:32,msg:64,Rnd:32", MLDSA87_SIGLEN, CT_VARIES, MLDSA87_SKLEN + 96, dsasign87_prep, dsasign87_run, 0, 0},
    {"aes256gcm", "encrypt", "Key:32,iv:12,aad:16,Dat:80", 96, 0, 0, 0, gcm_run, 0, 0},
    {"aes256gcm", "decrypt", "Case:good|badtag,Key:32,iv:12,aad:16,Dat:80", 81, 0, 156, gcmd_prep, gcmd_run, 0, 0},
    {"sha384", "hmac", "Key:48,msg:100", 48, 0, 0, 0, hmac_run, 0, 0},
    {"x25519", "x25519", "Scalar:32,point:32", 32, 0, 0, 0, x_run, 0, 0},
};
static const struct ct_lib lib = {CT_ABI, "libsec", sizeof ops / sizeof *ops, ops};
static const struct ct_lib libfixed = {CT_ABI, "libsec", sizeof opsfixed / sizeof *opsfixed, opsfixed};
const struct ct_lib *ct_open(const char *arg) {
    if (arg == 0 || arg[0] == 0) return &lib;
    if (strcmp(arg, "fixedkey") == 0) return &libfixed;
    return 0;
}
