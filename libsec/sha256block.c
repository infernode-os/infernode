#include "os.h"
#include <libsec.h>

int sha256arm64ok(void);
void sha256arm64blocks(u32int*, const uchar*, ulong);

enum {
	SHA256rounds =  64,
};

u32int sha256const[] = {
0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
};


/*
 * The compression function in C, FIPS 180-4 6.2.2, for the cores with
 * no SHA-256 instructions (a Raspberry Pi 3 or 4, x86-64): written as
 * sha512block.c is, which says why.
 */
static u32int
g32(uchar *p)
{
	return (u32int)p[0]<<24 | (u32int)p[1]<<16 | (u32int)p[2]<<8 | (u32int)p[3];
}

#define ROTR(n, x)	(((x)>>(n)) | ((x)<<(32-(n))))
#define SIGMA0(x)	(ROTR(2, x)^ROTR(13, x)^ROTR(22, x))
#define SIGMA1(x)	(ROTR(6, x)^ROTR(11, x)^ROTR(25, x))
#define sigma0(x)	(ROTR(7, x)^ROTR(18, x)^((x)>>3))
#define sigma1(x)	(ROTR(17, x)^ROTR(19, x)^((x)>>10))
#define CH(e, f, g)	((g) ^ ((e) & ((f) ^ (g))))
#define MAJ(a, b, c)	(((a) & (b)) | ((c) & ((a) | (b))))

#define RND(a, b, c, d, e, f, g, h, t, x) do{ \
	t1 = h + SIGMA1(e) + CH(e, f, g) + sha256const[t] + (x); \
	d += t1; \
	h = t1 + SIGMA0(a) + MAJ(a, b, c); \
}while(0)

#define W0(t)	w[(t)&15]
#define WN(t)	(w[(t)&15] += sigma1(w[((t)-2)&15]) + w[((t)-7)&15] + sigma0(w[((t)-15)&15]))

#define RND8(t, X) do{ \
	RND(a, b, c, d, e, f, g, h, (t)+0, X((t)+0)); \
	RND(h, a, b, c, d, e, f, g, (t)+1, X((t)+1)); \
	RND(g, h, a, b, c, d, e, f, (t)+2, X((t)+2)); \
	RND(f, g, h, a, b, c, d, e, (t)+3, X((t)+3)); \
	RND(e, f, g, h, a, b, c, d, (t)+4, X((t)+4)); \
	RND(d, e, f, g, h, a, b, c, (t)+5, X((t)+5)); \
	RND(c, d, e, f, g, h, a, b, (t)+6, X((t)+6)); \
	RND(b, c, d, e, f, g, h, a, (t)+7, X((t)+7)); \
}while(0)

void
_sha256block(SHA256state *s, uchar *buf)
{
	u32int w[16];
	u32int a, b, c, d, e, f, g, h, t1;
	int t;

	if(sha256arm64ok()){
		sha256arm64blocks(s->h32, buf, 1);
		return;
	}
	for(t = 0; t < 16; t++)
		w[t] = g32(buf + 4*t);

	a = s->h32[0];
	b = s->h32[1];
	c = s->h32[2];
	d = s->h32[3];
	e = s->h32[4];
	f = s->h32[5];
	g = s->h32[6];
	h = s->h32[7];

	RND8(0, W0);
	RND8(8, W0);
	for(t = 16; t < SHA256rounds; t += 16){
		RND8(t, WN);
		RND8(t+8, WN);
	}

	s->h32[0] += a;
	s->h32[1] += b;
	s->h32[2] += c;
	s->h32[3] += d;
	s->h32[4] += e;
	s->h32[5] += f;
	s->h32[6] += g;
	s->h32[7] += h;
}
