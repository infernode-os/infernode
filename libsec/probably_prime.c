#include "os.h"
#include <mp.h>
#include <libsec.h>

/* Miller-Rabin probabilistic primality testing */
/*	Knuth (1981) Seminumerical Algorithms, p.379 */
/*	Menezes et al () Handbook, p.39 */
/* 0 if composite; 1 if almost surely prime, Pr(err)<1/4**nrep */
/* -1 if stop (which may be nil) said to give up: see genprime.c */
int
probably_primestop(mpint *n, int nrep, int (*stop)(void))
{
	int k;

	if(n->sign < 0)
		sysfatal("negative prime candidate");

	k = mptoi(n);
	/*
	 * 3 as well: the witnesses below are from 2 to n-2, and for 3
	 * there is none; the search for one never ended
	 */
	if(k == 2 || k == 3)	/* 2 and 3 are prime */
		return 1;
	if(k < 2)		/* 1 is not prime */
		return 0;
	if((n->p[0] & 1) == 0)	/* even is not prime */
		return 0;

	/* test against small prime numbers */
	if(smallprimetest(n) < 0)
		return 0;

	return probably_primesieved(n, nrep, stop);
}

/*
 * the same of an odd n past the small primes that none of them divides,
 * as genprime has found: it is not divided by them all again
 */
int
probably_primesieved(mpint *n, int nrep, int (*stop)(void))
{
	int j, k, rep, nbits, isprime;
	mpint *nm1, *q, *x, *y, *r;

	if(nrep <= 0)
		nrep = 18;
	if(nrep > 256)
		nrep = 256;	/* an error of 4**-256 is as sure as arithmetic is */

	/* fermat test, 2^n mod n == 2 if p is prime */
	x = uitomp(2, nil);
	y = mpnew(0);
	if(mpexpstop(x, n, n, y, stop) < 0){
		mpfree(x);
		mpfree(y);
		return -1;
	}
	k = mptoi(y);
	if(k != 2){
		mpfree(x);
		mpfree(y);
		return 0;
	}

	nbits = mpsignif(n);
	nm1 = mpnew(nbits);
	mpsub(n, mpone, nm1);	/* nm1 = n - 1 */
	k = mplowbits0(nm1);
	q = mpnew(0);
	mpright(nm1, k, q);	/* q = (n-1)/2**k */

	for(rep = 0; rep < nrep; rep++){
		for(;;){
			/* find x = random in [2, n-2] */
			r = mprand(nbits, prng, nil);
			mpmod(r, nm1, x);
			mpfree(r);
			if(mpcmp(x, mpone) > 0)
				break;
		}

		/* y = x**q mod n */
		if(mpexpstop(x, q, n, y, stop) < 0){
			isprime = -1;
			goto done;
		}

		if(mpcmp(y, mpone) == 0 || mpcmp(y, nm1) == 0)
			continue;

		for(j = 1;; j++){
			if(j >= k) {
				isprime = 0;
				goto done;
			}
			mpmul(y, y, x);
			mpmod(x, n, y);	/* y = y*y mod n */
			if(mpcmp(y, nm1) == 0)
				break;
			if(mpcmp(y, mpone) == 0){
				isprime = 0;
				goto done;
			}
		}
	}
	isprime = 1;
done:
	mpfree(y);
	mpfree(x);
	mpfree(q);
	mpfree(nm1);
	return isprime;
}

int
probably_prime(mpint *n, int nrep)
{
	return probably_primestop(n, nrep, nil);
}
