/*
 * tests/host/ctleak/dsaone.c: libsec's ML-DSA again, under other names,
 * giving up after one round of the rejection loop.  adapter3.c looks with
 * it for messages that are signed at the first attempt; what it then
 * tests is libsec's own mldsa.o.
 */
#define MLDSA_MAXROUNDS	1
#define mldsa65_keygen	one_mldsa65_keygen
#define mldsa65_sign	one_mldsa65_sign
#define mldsa65_sign_ctx	one_mldsa65_sign_ctx
#define mldsa65_verify	one_mldsa65_verify
#define mldsa65_verify_ctx	one_mldsa65_verify_ctx
#define mldsa87_keygen	one_mldsa87_keygen
#define mldsa87_sign	one_mldsa87_sign
#define mldsa87_sign_ctx	one_mldsa87_sign_ctx
#define mldsa87_verify	one_mldsa87_verify
#define mldsa87_verify_ctx	one_mldsa87_verify_ctx
#define mldsa_keygen_internal	one_mldsa_keygen_internal
#define mldsa_sign_internal	one_mldsa_sign_internal
#define mldsa_verify_internal	one_mldsa_verify_internal
#include "../../../libsec/mldsa.c"
