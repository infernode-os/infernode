/*
 * tests/host/ctleak/kemone.c: libsec's ML-KEM again, under other names,
 * making every key under one public matrix.  Key generation hashes its
 * seed (32 bytes and the rank: 33) to rho, which is public and whose
 * expansion takes a time of its own, and sigma, which is secret; here rho
 * is then replaced by onerho, so that what is left of the time to vary is
 * the secret's.
 */
#define sha3_512	one_sha3_512
#define mlkem768_keygen	one_mlkem768_keygen
#define mlkem768_encaps	one_mlkem768_encaps
#define mlkem768_decaps	one_mlkem768_decaps
#define mlkem1024_keygen	one_mlkem1024_keygen
#define mlkem1024_encaps	one_mlkem1024_encaps
#define mlkem1024_decaps	one_mlkem1024_decaps
#define mlkem768_checkek	one_mlkem768_checkek
#define mlkem768_checkdk	one_mlkem768_checkdk
#define mlkem1024_checkek	one_mlkem1024_checkek
#define mlkem1024_checkdk	one_mlkem1024_checkdk
#include "../../../libsec/mlkem.c"
#undef sha3_512

extern void	sha3_512(const uchar*, ulong, uchar*);
uchar	onerho[32];

void
one_sha3_512(const uchar *in, ulong n, uchar *out)
{
	sha3_512(in, n, out);
	if(n == 33)
		memmove(out, onerho, 32);
}
