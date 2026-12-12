/*
 * libmath's square root by the processor's instruction against the
 * one fdlibm works out bit by bit: the same bits for every input.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>

double __ieee754_sqrt(double);
double __ieee754_softsqrt(double);

static uint64_t
bits(double x)
{
	uint64_t b;

	memcpy(&b, &x, 8);
	return b;
}

static double
frombits(uint64_t b)
{
	double x;

	memcpy(&x, &b, 8);
	return x;
}

static uint64_t s = 0x9e3779b97f4a7c15ULL;

static uint64_t
rnd(void)
{
	s ^= s << 13;
	s ^= s >> 7;
	s ^= s << 17;
	return s;
}

static int fails;

static void
check(uint64_t b)
{
	double x, h, f;

	x = frombits(b);
	h = __ieee754_sqrt(x);
	f = __ieee754_softsqrt(x);
	if(h != h && f != f)
		return;		/* both no number: which one is not the question */
	if(bits(h) != bits(f)){
		if(fails++ < 10)
			printf("FAIL sqrt(%.17g = %016llx): %016llx by the instruction, %016llx bit by bit\n",
				x, (unsigned long long)b, (unsigned long long)bits(h), (unsigned long long)bits(f));
	}
}

int
main(int argc, char **argv)
{
	long i, n;
	uint64_t e, m;
	static uint64_t edge[] = {
		0, 0x8000000000000000ULL,		/* +0, -0 */
		1, 2, 0x000fffffffffffffULL,		/* the least and the greatest denormals */
		0x0010000000000000ULL, 0x0010000000000001ULL,	/* the least normal */
		0x3ff0000000000000ULL, 0x3fefffffffffffffULL, 0x3ff0000000000001ULL,	/* about 1 */
		0x4000000000000000ULL, 0x4010000000000000ULL,	/* 2, 4 */
		0x7fefffffffffffffULL,			/* the greatest */
		0x7ff0000000000000ULL, 0xfff0000000000000ULL,	/* infinities */
		0x7ff8000000000000ULL, 0x7ff0000000000001ULL,	/* NaNs */
		0xbff0000000000000ULL, 0x8000000000000001ULL,	/* -1, the least negative */
	};

	n = 20000000;
	if(argc > 1)
		n = atol(argv[1]);
	for(i = 0; i < (long)(sizeof edge/sizeof edge[0]); i++)
		check(edge[i]);
	/* every exponent, with mantissas of all zeros, all ones and near them */
	for(e = 0; e < 0x7ff; e++)
		for(m = 0; m < 4; m++){
			check(e<<52 | m);
			check(e<<52 | (0x000fffffffffffffULL - m));
			check(e<<52 | (0x0008000000000000ULL + m));
		}
	/* perfect squares and their neighbours: ties and exact results */
	for(i = 1; i < 200000; i++){
		double q = (double)i * (double)i;
		check(bits(q));
		check(bits(q) + 1);
		check(bits(q) - 1);
	}
	for(i = 0; i < n; i++)
		check(rnd());
	for(i = 0; i < n/4; i++)
		check(rnd() & 0x000fffffffffffffULL);	/* denormals */
	if(fails){
		printf("%d differ\n", fails);
		return 1;
	}
	printf("ok   the same bits for %ld inputs\n", n + n/4 + 3*200000 + 12*0x7ff + (long)(sizeof edge/sizeof edge[0]));
	return 0;
}
