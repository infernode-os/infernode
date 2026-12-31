implement Jspq;

#
# ML-KEM and ML-DSA as FIPS 203 and 204 write them, plainly: for the keys
# a page makes for itself.  What this machine or the browser protects is
# done by libsec, which takes care that its time tells nothing.
#

include "sys.m";
include "jspq.m";

Poly: type array of int;	# 256 coefficients, each from 0 to its q less one

# ---- SHA-3 ----

rc: array of big;
rot: array of int;	# how far each lane is turned, in pi's order
lane: array of int;	# and where it goes
low: array of big;	# that many low bits

Sponge: adt {
	a:	array of big;
	rate:	int;
	at:	int;	# in the block
	pad:	int;

	new:	fn(rate, pad: int): ref Sponge;
	put:	fn(s: self ref Sponge, d: array of byte);
	end:	fn(s: self ref Sponge);
	get:	fn(s: self ref Sponge, d: array of byte);
};

keccak(a: array of big)
{
	c := array[5] of big;
	for(r := 0; r < 24; r++) {
		for(x := 0; x < 5; x++)
			c[x] = a[x] ^ a[x+5] ^ a[x+10] ^ a[x+15] ^ a[x+20];
		for(x = 0; x < 5; x++) {
			u := c[(x+1)%5];
			d := c[(x+4)%5] ^ (u<<1 | u>>63 & big 1);
			a[x] ^= d;
			a[x+5] ^= d;
			a[x+10] ^= d;
			a[x+15] ^= d;
			a[x+20] ^= d;
		}
		t := a[1];
		for(i := 0; i < 24; i++) {
			j := lane[i];
			n := rot[i];
			u := a[j];
			a[j] = t<<n | t>>64-n & low[n];
			t = u;
		}
		for(y := 0; y < 25; y += 5) {
			u := a[y];
			v := a[y+1];
			a[y] ^= ~v & a[y+2];
			a[y+1] ^= ~a[y+2] & a[y+3];
			a[y+2] ^= ~a[y+3] & a[y+4];
			a[y+3] ^= ~a[y+4] & u;
			a[y+4] ^= ~u & v;
		}
		a[0] ^= rc[r];
	}
}

Sponge.new(rate, pad: int): ref Sponge
{
	return ref Sponge(array[25] of {* => big 0}, rate, 0, pad);
}

Sponge.put(s: self ref Sponge, d: array of byte)
{
	for(i := 0; i < len d; i++) {
		s.a[s.at>>3] ^= big d[i] << 8*(s.at&7);
		if(++s.at == s.rate) {
			keccak(s.a);
			s.at = 0;
		}
	}
}

Sponge.end(s: self ref Sponge)
{
	s.a[s.at>>3] ^= big s.pad << 8*(s.at&7);
	s.a[s.rate-1>>3] ^= big 16r80 << 56;
	s.at = s.rate;
}

Sponge.get(s: self ref Sponge, d: array of byte)
{
	for(i := 0; i < len d; i++) {
		if(s.at == s.rate) {
			keccak(s.a);
			s.at = 0;
		}
		d[i] = byte (s.a[s.at>>3] >> 8*(s.at&7));
		s.at++;
	}
}

SHAKE128: con 168;
SHAKE256: con 136;

xof(rate: int, l: list of array of byte): ref Sponge
{
	s := Sponge.new(rate, 16r1f);
	for(; l != nil; l = tl l)
		s.put(hd l);
	s.end();
	return s;
}

H(n: int, l: list of array of byte): array of byte
{
	r := array[n] of byte;
	xof(SHAKE256, l).get(r);
	return r;
}

sha3(n: int, d: array of byte): array of byte
{
	s := Sponge.new(200 - 2*n, 6);
	s.put(d);
	s.end();
	r := array[n] of byte;
	s.get(r);
	return r;
}

shake256(d: array of byte, n: int): array of byte
{
	return H(n, d :: nil);
}

sha3_256(d: array of byte): array of byte
{
	return sha3(32, d);
}

# ---- both ----

init()
{
	if(rc != nil)
		return;
	low = array[64] of big;
	for(i := 0; i < 64; i++)
		low[i] = (big 1 << i) - big 1;
	rot = array[24] of int;
	lane = array[24] of int;
	(x, y) := (1, 0);
	for(i = 0; i < 24; i++) {
		(x, y) = (y, (2*x + 3*y) % 5);
		lane[i] = x + 5*y;
		rot[i] = (i+1)*(i+2)/2 % 64;
	}
	zk = array[128] of int;
	gk = array[128] of int;
	for(i = 0; i < 128; i++) {
		zk[i] = power(17, brv(i, 7), KQ);
		gk[i] = power(17, 2*brv(i, 7) + 1, KQ);
	}
	zd = array[256] of int;
	for(i = 0; i < 256; i++)
		zd[i] = power(1753, brv(i, 8), DQ);
	r := array[24] of big;
	l := 1;
	for(i = 0; i < 24; i++) {
		r[i] = big 0;
		for(j := 0; j < 7; j++) {
			if(l & 1)
				r[i] |= big 1 << (1<<j) - 1;
			l <<= 1;
			if(l & 16r100)
				l ^= 16r171;
		}
	}
	rc = r;
}

brv(v, n: int): int
{
	r := 0;
	for(i := 0; i < n; i++)
		r = r<<1 | v>>i & 1;
	return r;
}

power(b, e, q: int): int
{
	r := 1;
	for(; e > 0; e >>= 1) {
		if(e & 1)
			r = int (big r * big b % big q);
		b = int (big b * big b % big q);
	}
	return r;
}

poly(): Poly
{
	return array[256] of {* => 0};
}

vector(n: int): array of Poly
{
	v := array[n] of Poly;
	for(i := 0; i < n; i++)
		v[i] = poly();
	return v;
}

# coefficients of n bits each, the lowest first, at b[at:]
pack(b: array of byte, at: int, f: Poly, n: int): int
{
	(v, have) := (0, 0);
	for(i := 0; i < 256; i++) {
		v |= f[i] << have;
		for(have += n; have >= 8; have -= 8) {
			b[at++] = byte v;
			v >>= 8;
		}
	}
	return at;
}

unpack(b: array of byte, at, n: int): (Poly, int)
{
	f := array[256] of int;
	(v, have) := (0, 0);
	for(i := 0; i < 256; i++) {
		for(; have < n; have += 8)
			v |= int b[at++] << have;
		f[i] = v & (1<<n) - 1;
		v >>= n;
		have -= n;
	}
	return (f, at);
}

join(l: list of array of byte): array of byte
{
	n := 0;
	for(m := l; m != nil; m = tl m)
		n += len hd m;
	r := array[n] of byte;
	n = 0;
	for(; l != nil; l = tl l) {
		r[n:] = hd l;
		n += len hd l;
	}
	return r;
}

same(a, b: array of byte): int
{
	d := len a ^ len b;
	for(i := 0; i < len a && i < len b; i++)
		d |= int a[i] ^ int b[i];
	return d == 0;
}

# ---- ML-KEM ----

KQ: con 3329;
zk, gk: array of int;

kset(k: int): (int, int, int)	# eta1, du, dv
{
	case k {
	2 =>	return (3, 10, 4);
	3 =>	return (2, 10, 4);
	}
	return (2, 11, 5);
}

kntt(f: Poly)
{
	i := 1;
	for(l := 128; l >= 2; l /= 2)
		for(s := 0; s < 256; s += 2*l) {
			z := zk[i++];
			for(j := s; j < s + l; j++) {
				t := z*f[j+l] % KQ;
				f[j+l] = (f[j] + KQ - t) % KQ;
				f[j] = (f[j] + t) % KQ;
			}
		}
}

kinv(f: Poly)
{
	i := 127;
	for(l := 2; l <= 128; l *= 2)
		for(s := 0; s < 256; s += 2*l) {
			z := zk[i--];
			for(j := s; j < s + l; j++) {
				t := f[j];
				f[j] = (t + f[j+l]) % KQ;
				f[j+l] = z*(f[j+l] + KQ - t) % KQ;
			}
		}
	for(i = 0; i < 256; i++)
		f[i] = f[i]*3303 % KQ;
}

# h += f g, each as kntt has it
kmul(h, f, g: Poly)
{
	for(i := 0; i < 128; i++) {
		(a, b, c, d) := (f[2*i], f[2*i+1], g[2*i], g[2*i+1]);
		h[2*i] = (h[2*i] + a*c + b*d % KQ * gk[i]) % KQ;
		h[2*i+1] = (h[2*i+1] + a*d + b*c) % KQ;
	}
}

kadd(f, g: Poly)
{
	for(i := 0; i < 256; i++)
		f[i] = (f[i] + g[i]) % KQ;
}

# the matrix's element: SampleNTT
kuniform(rho: array of byte, j, i: int): Poly
{
	f := array[256] of int;
	s := xof(SHAKE128, rho :: array[] of {byte j, byte i} :: nil);
	b := array[168] of byte;
	at := len b;
	for(n := 0; n < 256;) {
		if(at == len b) {
			s.get(b);
			at = 0;
		}
		d := int b[at] | (int b[at+1] & 15) << 8;
		e := int b[at+1] >> 4 | int b[at+2] << 4;
		at += 3;
		if(d < KQ)
			f[n++] = d;
		if(e < KQ && n < 256)
			f[n++] = e;
	}
	return f;
}

# SamplePolyCBD of PRF
knoise(eta: int, key: array of byte, n: int): Poly
{
	(p, nil) := unpack(H(64*eta, key :: array[] of {byte n} :: nil), 0, 2*eta);
	for(i := 0; i < 256; i++) {
		(v, x) := (p[i], 0);
		for(j := 0; j < eta; j++)
			x += (v>>j & 1) - (v>>j+eta & 1);
		p[i] = (x + KQ) % KQ;
	}
	return p;
}

squeeze(f: Poly, d: int): Poly
{
	g := array[256] of int;
	for(i := 0; i < 256; i++)
		g[i] = ((f[i] << d) + KQ/2) / KQ & (1<<d) - 1;
	return g;
}

unsqueeze(f: Poly, d: int)
{
	for(i := 0; i < 256; i++)
		f[i] = f[i]*KQ + (1 << d-1) >> d;
}

kemkey(k: int, seed: array of byte): (array of byte, array of byte)
{
	(eta, nil, nil) := kset(k);
	g := sha3(64, join(seed[0:32] :: array[] of {byte k} :: nil));
	(rho, sigma) := (g[0:32], g[32:]);
	s := array[k] of Poly;
	for(i := 0; i < k; i++)
		kntt(s[i] = knoise(eta, sigma, i));
	ek := array[384*k + 32] of byte;
	dk := array[768*k + 96] of byte;
	(at, dat) := (0, 0);
	for(i = 0; i < k; i++) {
		t := knoise(eta, sigma, k + i);
		kntt(t);
		for(j := 0; j < k; j++)
			kmul(t, kuniform(rho, j, i), s[j]);
		at = pack(ek, at, t, 12);
		dat = pack(dk, dat, s[i], 12);
	}
	ek[at:] = rho;
	dk[dat:] = ek;
	dk[dat + len ek:] = sha3(32, ek);
	dk[dat + len ek + 32:] = seed[32:64];
	return (ek, dk);
}

kemok(k: int, ek: array of byte): int
{
	if(len ek != 384*k + 32)
		return 0;
	at := 0;
	for(i := 0; i < k; i++) {
		f: Poly;
		(f, at) = unpack(ek, at, 12);
		for(j := 0; j < 256; j++)
			if(f[j] >= KQ)
				return 0;
	}
	return 1;
}

kencrypt(k: int, ek, m, r: array of byte): array of byte
{
	(eta, du, dv) := kset(k);
	y := array[k] of Poly;
	for(i := 0; i < k; i++)
		kntt(y[i] = knoise(eta, r, i));
	c := array[32*(du*k + dv)] of byte;
	at := 0;
	rho := ek[384*k:];
	for(i = 0; i < k; i++) {
		u := poly();
		for(j := 0; j < k; j++)
			kmul(u, kuniform(rho, i, j), y[j]);
		kinv(u);
		kadd(u, knoise(2, r, k + i));
		at = pack(c, at, squeeze(u, du), du);
	}
	v := poly();
	tat := 0;
	for(i = 0; i < k; i++) {
		t: Poly;
		(t, tat) = unpack(ek, tat, 12);
		kmul(v, t, y[i]);
	}
	kinv(v);
	kadd(v, knoise(2, r, 2*k));
	(b, nil) := unpack(m, 0, 1);
	unsqueeze(b, 1);
	kadd(v, b);
	pack(c, at, squeeze(v, dv), dv);
	return c;
}

kemenc(k: int, ek, m: array of byte): (array of byte, array of byte)
{
	g := sha3(64, join(m :: sha3(32, ek) :: nil));
	return (kencrypt(k, ek, m, g[32:]), g[0:32]);
}

kemdec(k: int, dk, c: array of byte): array of byte
{
	(nil, du, dv) := kset(k);
	if(len dk != 768*k + 96 || len c != 32*(du*k + dv))
		return nil;
	w := poly();
	(at, dat) := (0, 0);
	for(i := 0; i < k; i++) {
		u, s: Poly;
		(u, at) = unpack(c, at, du);
		(s, dat) = unpack(dk, dat, 12);
		unsqueeze(u, du);
		kntt(u);
		kmul(w, s, u);
	}
	kinv(w);
	(v, nil) := unpack(c, at, dv);
	unsqueeze(v, dv);
	for(i = 0; i < 256; i++)
		v[i] = (v[i] + KQ - w[i]) % KQ;
	m := array[32] of byte;
	pack(m, 0, squeeze(v, 1), 1);
	ek := dk[384*k:768*k + 32];
	g := sha3(64, join(m :: dk[768*k + 32:768*k + 64] :: nil));
	bad := H(32, dk[768*k + 64:] :: c :: nil);
	mask := byte 0;
	if(same(c, kencrypt(k, ek, m, g[32:])))
		mask = byte 16rff;
	r := array[32] of byte;
	for(i = 0; i < 32; i++)
		r[i] = g[i] & mask | bad[i] & ~mask;
	return r;
}

# ---- ML-DSA ----

DQ: con 8380417;
zd: array of int;

Set: adt {
	k, l, eta, tau, beta, g1bits, g2, omega, clen, zbits, etabits, wbits: int;
};

dset(set: int): Set
{
	case set {
	44 =>	return Set(4, 4, 2, 39, 78, 17, (DQ-1)/88, 80, 32, 18, 3, 6);
	65 =>	return Set(6, 5, 4, 49, 196, 19, (DQ-1)/32, 55, 48, 20, 4, 4);
	}
	return Set(8, 7, 2, 60, 120, 19, (DQ-1)/32, 75, 64, 20, 3, 4);
}

dntt(f: Poly)
{
	i := 1;
	q := big DQ;
	for(l := 128; l >= 1; l /= 2)
		for(s := 0; s < 256; s += 2*l) {
			z := big zd[i++];
			for(j := s; j < s + l; j++) {
				t := int (z * big f[j+l] % q);
				u := f[j];
				if((f[j] = u + t) >= DQ)
					f[j] -= DQ;
				if((f[j+l] = u - t) < 0)
					f[j+l] += DQ;
			}
		}
}

dinv(f: Poly)
{
	i := 255;
	q := big DQ;
	for(l := 1; l <= 128; l *= 2)
		for(s := 0; s < 256; s += 2*l) {
			z := big zd[i--];
			for(j := s; j < s + l; j++) {
				(t, u) := (f[j], f[j+l]);
				if((f[j] = t + u) >= DQ)
					f[j] -= DQ;
				f[j+l] = int (z * big (u + DQ - t) % q);
			}
		}
	for(i = 0; i < 256; i++)
		f[i] = int (big f[i] * big 8347681 % q);
}

# h += f g
dmul(h, f, g: Poly)
{
	for(i := 0; i < 256; i++)
		h[i] = int ((big h[i] + big f[i] * big g[i]) % big DQ);
}

dtimes(f, g: Poly): Poly	# their product, no longer transformed
{
	h := poly();
	dmul(h, f, g);
	dinv(h);
	return h;
}

dadd(f, g: Poly)
{
	for(i := 0; i < 256; i++)
		if((f[i] += g[i]) >= DQ)
			f[i] -= DQ;
}

dsub(f, g: Poly)
{
	for(i := 0; i < 256; i++)
		if((f[i] -= g[i]) < 0)
			f[i] += DQ;
}

# whether every coefficient, taken as from -q/2 to q/2, is under n
under(f: Poly, n: int): int
{
	for(i := 0; i < 256; i++)
		if(f[i] >= n && f[i] <= DQ - n)
			return 0;
	return 1;
}

le2(n: int): array of byte
{
	return array[] of {byte n, byte (n>>8)};
}

expanda(p: Set, rho: array of byte): array of array of Poly
{
	a := array[p.k] of array of Poly;
	b := array[168] of byte;
	for(r := 0; r < p.k; r++) {
		a[r] = array[p.l] of Poly;
		for(s := 0; s < p.l; s++) {
			f := a[r][s] = array[256] of int;
			x := xof(SHAKE128, rho :: array[] of {byte s, byte r} :: nil);
			at := len b;
			for(n := 0; n < 256;) {
				if(at == len b) {
					x.get(b);
					at = 0;
				}
				v := int b[at] | int b[at+1]<<8 | (int b[at+2] & 16r7f)<<16;
				at += 3;
				if(v < DQ)
					f[n++] = v;
			}
		}
	}
	return a;
}

# RejBoundedPoly
dshort(eta: int, seed: array of byte, r: int): Poly
{
	f := array[256] of int;
	x := xof(SHAKE256, seed :: le2(r) :: nil);
	b := array[1] of byte;
	for(n := 0; n < 256;) {
		x.get(b);
		v := int b[0];
		for(j := 0; j < 2 && n < 256; j++) {
			z := v & 15;
			v >>= 4;
			if(eta == 2 && z < 15)
				f[n++] = (2 - z%5 + DQ) % DQ;
			else if(eta == 4 && z < 9)
				f[n++] = (4 - z + DQ) % DQ;
		}
	}
	return f;
}

# f as top less each coefficient, and back
flip(f: Poly, top: int): Poly
{
	g := array[256] of int;
	for(i := 0; i < 256; i++)
		if((g[i] = top - f[i]) < 0)
			g[i] += DQ;
	return g;
}

apply(a: array of Poly, v: array of Poly): Poly	# a row of the matrix, by v
{
	h := poly();
	for(j := 0; j < len v; j++)
		dmul(h, a[j], v[j]);
	return h;
}

dsakey(set: int, seed: array of byte): (array of byte, array of byte)
{
	p := dset(set);
	h := H(128, seed :: array[] of {byte p.k, byte p.l} :: nil);
	(rho, rhop, key) := (h[0:32], h[32:96], h[96:]);
	a := expanda(p, rho);
	pk := array[32 + 320*p.k] of byte;
	sk := array[128 + 32*((p.k + p.l)*p.etabits + 13*p.k)] of byte;
	pk[0:] = rho;
	sk[0:] = rho;
	sk[32:] = key;
	(pat, at) := (32, 128);
	s := array[p.l] of Poly;
	for(i := 0; i < p.l; i++) {
		s[i] = dshort(p.eta, rhop, i);
		at = pack(sk, at, flip(s[i], p.eta), p.etabits);
		dntt(s[i]);
	}
	tat := at + 32*p.etabits*p.k;
	for(i = 0; i < p.k; i++) {
		t := apply(a[i], s);
		dinv(t);
		s2 := dshort(p.eta, rhop, p.l + i);
		at = pack(sk, at, flip(s2, p.eta), p.etabits);
		dadd(t, s2);
		t0 := array[256] of int;
		for(j := 0; j < 256; j++) {	# Power2Round
			hi := t[j] + (1<<12) - 1 >> 13;
			t0[j] = (1<<12) - (t[j] - (hi<<13));
			t[j] = hi;
		}
		pat = pack(pk, pat, t, 10);
		tat = pack(sk, tat, t0, 13);
	}
	sk[64:] = H(64, pk :: nil);
	return (pk, sk);
}

# SampleInBall, transformed
dball(p: Set, c: array of byte): Poly
{
	f := poly();
	x := xof(SHAKE256, c :: nil);
	b := array[8] of byte;
	x.get(b);
	one := array[1] of byte;
	for(i := 256 - p.tau; i < 256; i++) {
		do
			x.get(one);
		while(int one[0] > i);
		j := int one[0];
		f[i] = f[j];
		n := i + p.tau - 256;
		f[j] = 1;
		if(int b[n>>3] >> (n&7) & 1)
			f[j] = DQ - 1;
	}
	dntt(f);
	return f;
}

decompose(v, g2: int): (int, int)
{
	r0 := v % (2*g2);
	if(r0 > g2)
		r0 -= 2*g2;
	if(v - r0 == DQ - 1)
		return (0, r0 - 1);
	return ((v - r0) / (2*g2), r0);
}

message(tr, ctx, m: array of byte): array of byte
{
	return H(64, tr :: array[] of {byte 0, byte len ctx} :: ctx :: m :: nil);
}

dsasign(set: int, sk, m, ctx, rnd: array of byte): array of byte
{
	p := dset(set);
	if(len sk != 128 + 32*((p.k + p.l)*p.etabits + 13*p.k) || len ctx > 255)
		return nil;
	a := expanda(p, sk[0:32]);
	(s1, s2, t0) := (array[p.l] of Poly, array[p.k] of Poly, array[p.k] of Poly);
	at := 128;
	for(i := 0; i < p.l; i++) {
		(s1[i], at) = unpack(sk, at, p.etabits);
		dntt(s1[i] = flip(s1[i], p.eta));
	}
	for(i = 0; i < p.k; i++) {
		(s2[i], at) = unpack(sk, at, p.etabits);
		dntt(s2[i] = flip(s2[i], p.eta));
	}
	for(i = 0; i < p.k; i++) {
		(t0[i], at) = unpack(sk, at, 13);
		dntt(t0[i] = flip(t0[i], 1<<12));
	}
	mu := message(sk[64:128], ctx, m);
	seed := H(64, sk[32:64] :: rnd :: mu :: nil);
	g1 := 1<<p.g1bits;
	(y, yt) := (array[p.l] of Poly, array[p.l] of Poly);
	(w, hint) := (array[p.k] of Poly, array[p.k] of Poly);
	w1 := array[32*p.wbits*p.k] of byte;
Again:
	for(kappa := 0; kappa < 16r10000 - p.l; kappa += p.l) {
		for(i = 0; i < p.l; i++) {
			(y[i], nil) = unpack(H(32*p.zbits, seed :: le2(kappa + i) :: nil), 0, p.zbits);
			y[i] = flip(y[i], g1);
			yt[i] = array[256] of int;
			yt[i][0:] = y[i];
			dntt(yt[i]);
		}
		at = 0;
		hi := array[256] of int;
		for(i = 0; i < p.k; i++) {
			w[i] = apply(a[i], yt);
			dinv(w[i]);
			for(j := 0; j < 256; j++)
				(hi[j], nil) = decompose(w[i][j], p.g2);
			at = pack(w1, at, hi, p.wbits);
		}
		c := H(p.clen, mu :: w1 :: nil);
		ch := dball(p, c);
		for(i = 0; i < p.l; i++) {
			dadd(y[i], dtimes(ch, s1[i]));
			if(!under(y[i], g1 - p.beta))
				continue Again;
		}
		ones := 0;
		for(i = 0; i < p.k; i++) {
			dsub(w[i], dtimes(ch, s2[i]));
			ct := dtimes(ch, t0[i]);
			if(!under(ct, p.g2))
				continue Again;
			hint[i] = array[256] of int;
			for(j := 0; j < 256; j++) {
				(h0, r0) := decompose(w[i][j], p.g2);
				if(r0 >= p.g2 - p.beta || r0 <= p.beta - p.g2)
					continue Again;
				(h1, nil) := decompose((w[i][j] + ct[j]) % DQ, p.g2);
				ones += hint[i][j] = h0 != h1;
			}
		}
		if(ones > p.omega)
			continue;
		sig := array[p.clen + 32*p.zbits*p.l + p.omega + p.k] of {* => byte 0};
		sig[0:] = c;
		at = p.clen;
		for(i = 0; i < p.l; i++)
			at = pack(sig, at, flip(y[i], g1), p.zbits);
		n := 0;
		for(i = 0; i < p.k; i++) {
			for(j := 0; j < 256; j++)
				if(hint[i][j])
					sig[at + n++] = byte j;
			sig[at + p.omega + i] = byte n;
		}
		return sig;
	}
	return nil;
}

dsaverify(set: int, pk, m, ctx, sig: array of byte): int
{
	p := dset(set);
	if(len pk != 32 + 320*p.k || len sig != p.clen + 32*p.zbits*p.l + p.omega + p.k || len ctx > 255)
		return 0;
	g1 := 1<<p.g1bits;
	at := p.clen;
	z := array[p.l] of Poly;
	for(i := 0; i < p.l; i++) {
		(z[i], at) = unpack(sig, at, p.zbits);
		z[i] = flip(z[i], g1);
		if(!under(z[i], g1 - p.beta))
			return 0;
		dntt(z[i]);
	}
	hint := vector(p.k);
	n := 0;
	for(i = 0; i < p.k; i++) {
		e := int sig[at + p.omega + i];
		if(e < n || e > p.omega)
			return 0;
		for(first := n; n < e; n++) {
			if(n > first && int sig[at+n] <= int sig[at+n-1])
				return 0;
			hint[i][int sig[at+n]] = 1;
		}
	}
	for(; n < p.omega; n++)
		if(sig[at+n] != byte 0)
			return 0;
	a := expanda(p, pk[0:32]);
	mu := message(H(64, pk :: nil), ctx, m);
	c := dball(p, sig[0:p.clen]);
	w1 := array[32*p.wbits*p.k] of byte;
	(pat, wat, top) := (32, 0, (DQ-1)/(2*p.g2));
	for(i = 0; i < p.k; i++) {
		t: Poly;
		(t, pat) = unpack(pk, pat, 10);
		for(j := 0; j < 256; j++)
			t[j] <<= 13;
		dntt(t);
		w := apply(a[i], z);
		for(j = 0; j < 256; j++)
			if((w[j] -= int (big c[j] * big t[j] % big DQ)) < 0)
				w[j] += DQ;
		dinv(w);
		for(j = 0; j < 256; j++) {
			(r1, r0) := decompose(w[j], p.g2);
			if(hint[i][j])
				if(r0 > 0)
					r1 = (r1 + 1) % top;
				else
					r1 = (r1 + top - 1) % top;
			w[j] = r1;
		}
		wat = pack(w1, wat, w, p.wbits);
	}
	return same(sig[0:p.clen], H(p.clen, mu :: w1 :: nil));
}
