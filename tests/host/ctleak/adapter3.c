/*
 * tests/host/ctleak/adapter3.c: the post-quantum algorithms again, for the
 * timing test (crypto-notes' run.py), in operations whose time should not
 * vary at all.  adapter.c and adapter2.c have them whole, as they are
 * called, and there most of the time that varies is public: how many
 * attempts an ML-DSA signature took, how many samples of a public matrix
 * were refused.  That hides anything smaller, and a whole SLH-DSA
 * signature is too long to be timed often enough.  Here
 *
 *   - an ML-DSA signature is of a message that is accepted at the first
 *     attempt, under one public matrix.  The secret vectors are inputs, so
 *     the test tries keys of all zeros, all ends of the range and so on,
 *     which no seed gives.  What still varies is the challenge's sampling
 *     and the packing of the hint, both in the signature: a few hundred
 *     cycles in millions (CT_VARIES).
 *   - an ML-KEM decapsulation is under a secret vector that is an input,
 *     and key generation is under one public matrix.
 *   - SLH-DSA is its parts that take the secret seeds: PRF, PRF_msg, two
 *     FORS trees of sixteen leaves and a one-time signature with a Merkle
 *     tree of four.  The set's own trees are more of the same leaves.  The
 *     values signed are the same in all calls: how long the chains to them
 *     are is in the signature.
 *
 * ct_open("planted") has the first signature with a leak of a few hundred
 * cycles put in after it, to show that the test would see one.
 */
#include "os.h"
#include <libsec.h>
#include "ct.h"

int	one_mldsa_sign_internal(int, uchar*, const uchar*, ulong, const uchar*, const uchar*, const uchar*);
int	one_mlkem768_keygen(uchar*, uchar*);
int	one_mlkem1024_keygen(uchar*, uchar*);
extern uchar onerho[32];

static const uchar *rnd; static int nrnd, rndoff;
void genrandom(uchar *p, int n) { int i; for (i = 0; i < n; i++) { p[i] = rnd[rndoff % nrnd]; rndoff++; } }
int genrandomtry(uchar *p, int n) { genrandom(p, n); return 0; }
static void feed(const uchar *p, int n) { rnd = p; nrnd = n; rndoff = 0; }

/*
 * n secret coefficients in the key's packing: each half byte of in, mod
 * 2*eta+1, is eta less the coefficient
 */
static void packeta(uchar *out, const uchar *in, int n, int eta) {
    int i, v, bits = eta == 4 ? 4 : 3;
    memset(out, 0, n * bits / 8);
    for (i = 0; i < n; i++) {
        v = (in[i / 2] >> (i % 2 * 4) & 15) % (2 * eta + 1);
        out[i * bits / 8] |= v << i * bits % 8;
        if (i * bits % 8 + bits > 8) out[i * bits / 8 + 1] |= v >> (8 - i * bits % 8);
    }
}

/*
 * ML-DSA-N, l and k polynomials of 256 coefficients in s1 and s2.
 * inputs seed=32,S1:l*128,S2:k*128,K:32,Rnd:32,msg:64   work: sk | msg | rnd
 * rho, tr and t0 are the seed's key's.  t0 is then not these s1's and
 * s2's, and the signature does not verify; no step of signing looks.
 */
#define DSA(N, ETA, l, k) \
static void dsa##N##_prep(const struct ct_op *op, uint8_t *w, uint8_t *sec, const uint8_t *in) { \
    static uchar pk[MLDSA##N##_PKLEN], sig[MLDSA##N##_SIGLEN]; \
    uchar *msg = w + MLDSA##N##_SKLEN; const uint8_t *s1 = in + 32, *s2 = s1 + l * 128, *key = s2 + k * 128; int i, eb = (ETA == 4 ? 128 : 96); (void)op; \
    mldsa_keygen_internal(N, pk, w, in); \
    packeta(w + 128, s1, l * 256, ETA); packeta(w + 128 + l * eb, s2, k * 256, ETA); \
    memmove(w + 32, key, 32); memmove(msg + 64, key + 32, 32); memmove(msg, key + 64, 64); \
    for (i = 0; i < 10000 && one_mldsa_sign_internal(N, sig, msg, 64, nil, msg + 64, w) != 0; i++) \
        if (++msg[0] == 0) msg[1]++; \
    memset(sec + 32, 1, 32); memset(sec + 128, 1, (l + k) * eb); memset(sec + MLDSA##N##_SKLEN + 64, 1, 32); \
} \
static int dsa##N##_run(const struct ct_op *op, uint8_t *out, const uint8_t *w) { \
    int r = mldsa_sign_internal(N, out, w + MLDSA##N##_SKLEN, 64, nil, w + MLDSA##N##_SKLEN + 64, w); \
    if (op->len) { /* planted: a step for each of the first 256 half bytes of s1 that is 0 */ \
        volatile int x = 0; int i; \
        for (i = 0; i < 128; i++) { if ((w[128 + i] & 15) == 0) x++; if (w[128 + i] >> 4 == 0) x++; } \
    } \
    return r; \
}
DSA(65, 4, 5, 6)
DSA(87, 2, 7, 8)

/*
 * ML-KEM-N, rank k.  Key generation: inputs seed=32,Rnd:64, the seed rho.
 * Decapsulation: inputs seed=64,S:k*512,m:32   work: sk | ct
 * S is the secret vector, 16 bits a coefficient, taken mod q; the rest of
 * the key is the seed's, and the ciphertext one that was made for it.
 */
#define KEM(N, k) \
static int kemkg##N##_run(const struct ct_op *op, uint8_t *out, const uint8_t *w) { \
    (void)op; memmove(onerho, w, 32); feed(w + 32, 64); return one_mlkem##N##_keygen(out, out + MLKEM##N##_PKLEN); \
} \
static void dec##N##_prep(const struct ct_op *op, uint8_t *w, uint8_t *sec, const uint8_t *in) { \
    static uchar pk[MLKEM##N##_PKLEN], ss[32]; const uint8_t *s = in + 64; int i; (void)op; \
    feed(in, 64); mlkem##N##_keygen(pk, w); \
    feed(s + k * 512, 32); mlkem##N##_encaps(w + MLKEM##N##_SKLEN, ss, pk); \
    for (i = 0; i < k * 128; i++) { \
        int a = (s[4 * i] | s[4 * i + 1] << 8) % 3329, b = (s[4 * i + 2] | s[4 * i + 3] << 8) % 3329; \
        w[3 * i] = a; w[3 * i + 1] = a >> 8 | b << 4; w[3 * i + 2] = b >> 4; \
    } \
    memset(sec, 1, k * 384); memset(sec + MLKEM##N##_SKLEN - 32, 1, 32); \
} \
static int dec##N##_run(const struct ct_op *op, uint8_t *out, const uint8_t *w) { (void)op; return mlkem##N##_decaps(out, w + MLKEM##N##_SKLEN, w); }
KEM(768, 3)
KEM(1024, 4)

/* SLH-DSA with n-byte hashes: n is op->len.  inputs Skseed:n,pkseed:n and, for what is signed, md=n */
static int prf_run(const struct ct_op *op, uint8_t *out, const uint8_t *w) {
    int n = op->len; uchar adrs[32];
    slhdsa_adrs_init(adrs); slhdsa_adrs_set_type(adrs, 5);
    slhdsa_PRF(out, n, w + n, n, w, n, adrs); return 0;
}
/* inputs Skprf:n,rnd:n,msg:64 */
static int prfmsg_run(const struct ct_op *op, uint8_t *out, const uint8_t *w) {
    int n = op->len; uchar pre[2] = {0, 0};
    slhdsa_PRF_msg(out, n, w, n, w + n, n, pre, 2, w + 2 * n, 64); return 0;
}
static int fors_run(const struct ct_op *op, uint8_t *out, const uint8_t *w) {
    int n = op->len; uchar adrs[32];
    slhdsa_adrs_init(adrs); slhdsa_adrs_set_type(adrs, 3); slhdsa_adrs_set_keypair(adrs, 1);
    return slhdsa_fors_sign(out, n, w + 2 * n, w + n, n, w, n, adrs, 2, 4);
}
static int xmss_run(const struct ct_op *op, uint8_t *out, const uint8_t *w) {
    int n = op->len;
    return slhdsa_xmss_sign(out, n, w + 2 * n, w + n, n, w, n, 0, 5, 2, 1);
}

#define OPS(planted) \
    {"mldsa65", planted "sign_once", "seed=32,S1:640,S2:768,K:32,Rnd:32,msg:64", MLDSA65_SIGLEN, CT_VARIES, MLDSA65_SKLEN + 96, dsa65_prep, dsa65_run, 0, sizeof planted > 1}, \
    {"mldsa87", planted "sign_once", "seed=32,S1:896,S2:1024,K:32,Rnd:32,msg:64", MLDSA87_SIGLEN, CT_VARIES, MLDSA87_SKLEN + 96, dsa87_prep, dsa87_run, 0, sizeof planted > 1}
static const struct ct_op ops[] = {
    OPS(""),
    {"mlkem768", "keygen_once", "seed=32,Rnd:64", MLKEM768_PKLEN + MLKEM768_SKLEN, 0, 0, 0, kemkg768_run, 0, 0},
    {"mlkem768", "decaps_vec", "seed=64,S:1536,m:32", 32, 0, MLKEM768_SKLEN + MLKEM768_CTLEN, dec768_prep, dec768_run, 0, 0},
    {"mlkem1024", "keygen_once", "seed=32,Rnd:64", MLKEM1024_PKLEN + MLKEM1024_SKLEN, 0, 0, 0, kemkg1024_run, 0, 0},
    {"mlkem1024", "decaps_vec", "seed=64,S:2048,m:32", 32, 0, MLKEM1024_SKLEN + MLKEM1024_CTLEN, dec1024_prep, dec1024_run, 0, 0},
    {"slhdsa192s", "prf", "Skseed:24,pkseed:24", 24, 0, 0, 0, prf_run, 0, 24},
    {"slhdsa192s", "prf_msg", "Skprf:24,rnd:24,msg:64", 24, 0, 0, 0, prfmsg_run, 0, 24},
    {"slhdsa192s", "fors", "Skseed:24,pkseed:24,md=24", 2 * 5 * 24, 0, 0, 0, fors_run, 0, 24},
    {"slhdsa192s", "xmss", "Skseed:24,pkseed:24,md=24", (51 + 2) * 24, 0, 0, 0, xmss_run, 0, 24},
    {"slhdsa256s", "prf", "Skseed:32,pkseed:32", 32, 0, 0, 0, prf_run, 0, 32},
    {"slhdsa256s", "prf_msg", "Skprf:32,rnd:32,msg:64", 32, 0, 0, 0, prfmsg_run, 0, 32},
    {"slhdsa256s", "fors", "Skseed:32,pkseed:32,md=32", 2 * 5 * 32, 0, 0, 0, fors_run, 0, 32},
    {"slhdsa256s", "xmss", "Skseed:32,pkseed:32,md=32", (67 + 2) * 32, 0, 0, 0, xmss_run, 0, 32},
};
static const struct ct_op opsplanted[] = { OPS("leak_") };
static const struct ct_lib lib = {CT_ABI, "libsec3", sizeof ops / sizeof *ops, ops};
static const struct ct_lib libplanted = {CT_ABI, "libsec3", sizeof opsplanted / sizeof *opsplanted, opsplanted};
const struct ct_lib *ct_open(const char *arg) {
    if (arg == 0 || arg[0] == 0) return &lib;
    if (strcmp(arg, "planted") == 0) return &libplanted;
    return 0;
}
