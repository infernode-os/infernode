/*
 * Included before ecc.c, secp256k1.c or x25519.c in a build with
 * -DSMALLOPS, counts the small numbers the multiplier is given.  A core
 * may multiply by 0, or by a number whose upper half is 0, faster
 * (Cortex-A53 does), so the count in a scalar multiplication must be the
 * same whatever the scalar.  With digits that could be 0, and the identity
 * added for them, it was not.
 */
static long smallops;
#ifdef SMALLOPS
#define u64int unsigned long long
#include "../../../libsec/uint128.h"
static u128
countedmul(unsigned long long a, unsigned long long b)
{
	smallops += (a>>32 == 0) + (b>>32 == 0);
	return MUL128(a, b);
}
#undef u64int
#undef MUL128
#define MUL128(a, b) countedmul(a, b)
#endif
