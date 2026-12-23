#
# jsv8math.b - Math.pow (and **), Math.cbrt and Math.log2 as V8 computes
# them, so a page gets Chrome's last bit.  Included by js.b.
#
# V8 12.4's src/base/ieee754.cc (FreeBSD's msun, from fdlibm), written
# again in Limbo: its pow, cbrt and log2 give node's answers bit for bit
# (checked on 60,000 random arguments, compiled from that source), and
# so do these (tests/js_engine_test.b, tools/jsdiff).  The standard
# leaves these functions approximate; the engine's own integer powers
# were correctly rounded and V8's are not (10 ** -5 is
# 0.000009999999999999999 in Chrome), and a page's numbers should be
# Chrome's.  The other Math functions are fdlibm's in both and agreed
# already.
#
# The notice of the code these are made from:
#
#	Copyright (C) 1993 by Sun Microsystems, Inc. All rights reserved.
#
#	Developed at SunSoft, a Sun Microsystems, Inc. business.
#	Permission to use, copy, modify, and distribute this
#	software is freely granted, provided that this notice
#	is preserved.
#
# A real's words: hiw is its high 32 bits as a signed int, low its low
# 32 bits' pattern (an int, compared only with 0 or another pattern).

hiw(x: real): int
{
	return int (math->realbits64(x) >> 32);
}

low(x: real): int
{
	return int (math->realbits64(x) & big 16rFFFFFFFF);
}

mkreal(hi, lo: int): real
{
	return math->bits64real((big hi << 32) | (big lo & big 16rFFFFFFFF));
}

sethi(x: real, hi: int): real
{
	return mkreal(hi, low(x));
}

setlo(x: real, lo: int): real
{
	return mkreal(hiw(x), lo);
}

# lo >> s, the bits as unsigned (C's uint32_t)
lsr(lo, s: int): int
{
	return int ((big lo & big 16rFFFFFFFF) >> s);
}

v8pow(x, y: real): real
{
	bp := array[] of {1.0, 1.5};
	dp_h := array[] of {0.0, 5.84962487220764160156e-01};
	dp_l := array[] of {0.0, 1.35003920212974897128e-08};
	zero := 0.0;
	one := 1.0;
	two := 2.0;
	two53 := 9007199254740992.0;
	huge := 1.0e300;
	tiny := 1.0e-300;
	L1 := 5.99999999999994648725e-01;
	L2 := 4.28571428578550184252e-01;
	L3 := 3.33333329818377432918e-01;
	L4 := 2.72728123808534006489e-01;
	L5 := 2.30660745775561754067e-01;
	L6 := 2.06975017800338417784e-01;
	P1 := 1.66666666666666019037e-01;
	P2 := -2.77777777770155933842e-03;
	P3 := 6.61375632143793436117e-05;
	P4 := -1.65339022054652515390e-06;
	P5 := 4.13813679705723846039e-08;
	lg2 := 6.93147180559945286227e-01;
	lg2_h := 6.93147182464599609375e-01;
	lg2_l := -1.90465429995776804525e-09;
	ovt := 8.0085662595372944372e-17;
	cp := 9.61796693925975554329e-01;
	cp_h := 9.61796700954437255859e-01;
	cp_l := -7.02846165095275826516e-09;
	ivln2 := 1.44269504088896338700e+00;
	ivln2_h := 1.44269502162933349609e+00;
	ivln2_l := 1.92596299112661746887e-08;

	z, ax, z_h, z_l, p_h, p_l, y1, t1, t2, r, s, t, u, v, w: real;
	i, j, k, yisint, n: int;

	hx := hiw(x);
	lx := low(x);
	hy := hiw(y);
	ly := low(y);
	ix := hx & 16r7fffffff;
	iy := hy & 16r7fffffff;

	if((iy | ly) == 0)
		return one;
	if(ix > 16r7ff00000 || ix == 16r7ff00000 && lx != 0 || iy > 16r7ff00000 || iy == 16r7ff00000 && ly != 0)
		return x + y;

	yisint = 0;
	if(hx < 0) {
		if(iy >= 16r43400000)
			yisint = 2;
		else if(iy >= 16r3ff00000) {
			k = (iy >> 20) - 16r3ff;
			if(k > 20) {
				j = lsr(ly, 52 - k);
				if((j << (52 - k)) == ly)
					yisint = 2 - (j & 1);
			} else if(ly == 0) {
				j = iy >> (20 - k);
				if((j << (20 - k)) == iy)
					yisint = 2 - (j & 1);
			}
		}
	}

	if(ly == 0) {
		if(iy == 16r7ff00000) {
			if(((ix - 16r3ff00000) | lx) == 0)
				return nan;	# V8's y - y, y infinite
			else if(ix >= 16r3ff00000) {
				if(hy >= 0)
					return y;
				return zero;
			} else {
				if(hy < 0)
					return -y;
				return zero;
			}
		}
		if(iy == 16r3ff00000) {
			if(hy < 0)
				return one / x;
			return x;
		}
		if(hy == 16r40000000)
			return x * x;
		if(hy == 16r3fe00000 && hx >= 0)
			return math->sqrt(x);
	}

	ax = math->fabs(x);
	if(lx == 0) {
		if(ix == 16r7ff00000 || ix == 0 || ix == 16r3ff00000) {
			z = ax;
			if(hy < 0)
				z = one / z;
			if(hx < 0) {
				if(((ix - 16r3ff00000) | yisint) == 0)
					z = nan;
				else if(yisint == 1)
					z = -z;
			}
			return z;
		}
	}

	n = (hx >> 31) + 1;
	if((n | yisint) == 0)
		return nan;
	s = one;
	if((n | (yisint - 1)) == 0)
		s = -one;

	if(iy > 16r41e00000) {
		if(iy > 16r43f00000) {
			if(ix <= 16r3fefffff) {
				if(hy < 0)
					return huge * huge;
				return tiny * tiny;
			}
			if(ix >= 16r3ff00000) {
				if(hy > 0)
					return huge * huge;
				return tiny * tiny;
			}
		}
		if(ix < 16r3fefffff) {
			if(hy < 0)
				return s * huge * huge;
			return s * tiny * tiny;
		}
		if(ix > 16r3ff00000) {
			if(hy > 0)
				return s * huge * huge;
			return s * tiny * tiny;
		}
		t = ax - one;
		w = (t * t) * (0.5 - t * (0.3333333333333333333333 - t * 0.25));
		u = ivln2_h * t;
		v = t * ivln2_l - w * ivln2;
		t1 = u + v;
		t1 = setlo(t1, 0);
		t2 = v - (t1 - u);
	} else {
		ss, s2, s_h, s_l, t_h, t_l: real;
		n = 0;
		if(ix < 16r00100000) {
			ax *= two53;
			n -= 53;
			ix = hiw(ax);
		}
		n += (ix >> 20) - 16r3ff;
		j = ix & 16r000fffff;
		ix = j | 16r3ff00000;
		if(j <= 16r3988E)
			k = 0;
		else if(j < 16rBB67A)
			k = 1;
		else {
			k = 0;
			n += 1;
			ix -= 16r00100000;
		}
		ax = sethi(ax, ix);

		u = ax - bp[k];
		v = one / (ax + bp[k]);
		ss = u * v;
		s_h = ss;
		s_h = setlo(s_h, 0);
		t_h = zero;
		t_h = sethi(t_h, ((ix >> 1) | 16r20000000) + 16r00080000 + (k << 18));
		t_l = ax - (t_h - bp[k]);
		s_l = v * ((u - s_h * t_h) - s_h * t_l);
		s2 = ss * ss;
		r = s2 * s2 * (L1 + s2 * (L2 + s2 * (L3 + s2 * (L4 + s2 * (L5 + s2 * L6)))));
		r += s_l * (s_h + ss);
		s2 = s_h * s_h;
		t_h = 3.0 + s2 + r;
		t_h = setlo(t_h, 0);
		t_l = r - ((t_h - 3.0) - s2);
		u = s_h * t_h;
		v = s_l * t_h + t_l * ss;
		p_h = u + v;
		p_h = setlo(p_h, 0);
		p_l = v - (p_h - u);
		z_h = cp_h * p_h;
		z_l = cp_l * p_h + p_l * cp + dp_l[k];
		t = real n;
		t1 = ((z_h + z_l) + dp_h[k]) + t;
		t1 = setlo(t1, 0);
		t2 = z_l - (((t1 - t) - dp_h[k]) - z_h);
	}

	y1 = setlo(y, 0);
	p_l = (y - y1) * t1 + y * t2;
	p_h = y1 * t1;
	z = p_l + p_h;
	j = hiw(z);
	i = low(z);
	if(j >= 16r40900000) {
		if(((j - 16r40900000) | i) != 0)
			return s * huge * huge;
		if(p_l + ovt > z - p_h)
			return s * huge * huge;
	} else if((j & 16r7fffffff) >= 16r4090cc00) {
		if(((j - -1064252416) | i) != 0)	# 0xc090cc00
			return s * tiny * tiny;
		if(p_l <= z - p_h)
			return s * tiny * tiny;
	}

	i = j & 16r7fffffff;
	k = (i >> 20) - 16r3ff;
	n = 0;
	if(i > 16r3fe00000) {
		n = j + (16r00100000 >> (k + 1));
		k = ((n & 16r7fffffff) >> 20) - 16r3ff;
		t = zero;
		t = sethi(t, n & ~(16r000fffff >> k));
		n = ((n & 16r000fffff) | 16r00100000) >> (20 - k);
		if(j < 0)
			n = -n;
		p_h -= t;
	}
	t = p_l + p_h;
	t = setlo(t, 0);
	u = t * lg2_h;
	v = (p_l - (t - p_h)) * lg2 + t * lg2_l;
	z = u + v;
	w = v - (z - u);
	t = z * z;
	t1 = z - t * (P1 + t * (P2 + t * (P3 + t * (P4 + t * P5))));
	r = (z * t1) / ((t1 - two) - (w + z * w));
	z = one - (r - z);
	j = hiw(z);
	j += n << 20;
	if((j >> 20) <= 0)
		z = math->scalbn(z, n);
	else
		z = sethi(z, hiw(z) + (n << 20));
	return s * z;
}

v8cbrt(x: real): real
{
	B1 := 715094163;
	B2 := 696219795;
	P0 := 1.87595182427177009643;
	P1 := -1.88497979543377169875;
	P2 := 1.621429720105354466140;
	P3 := -0.758397934778766047437;
	P4 := 0.145996192886612446982;

	t := 0.0;
	hx := hiw(x);
	lo := low(x);
	sign := hx & int 16r80000000;
	hx ^= sign;
	if(hx >= 16r7FF00000)
		return x + x;
	if(hx < 16r00100000) {
		if((hx | lo) == 0)
			return x;
		t = sethi(t, 16r43500000);
		t *= x;
		high := hiw(t);
		t = mkreal(sign | ((high & 16r7FFFFFFF) / 3 + B2), 0);
	} else
		t = mkreal(sign | (hx / 3 + B1), 0);

	r := (t * t) * (t / x);
	t = t * ((P0 + r * (P1 + r * P2)) + ((r * r) * r) * (P3 + r * P4));

	bits := math->realbits64(t);
	bits = (bits + big 16r80000000) & ~big 16r3FFFFFFF;
	t = math->bits64real(bits);

	s := t * t;
	r = x / s;
	w := t + t;
	r = (r - t) / (w + r);
	t = t + t * r;
	return t;
}

v8log2(x: real): real
{
	two54 := 1.80143985094819840000e+16;
	ivln2hi := 1.44269504072144627571e+00;
	ivln2lo := 1.67517131648865118353e-10;

	hx := hiw(x);
	lx := low(x);
	k := 0;
	if(hx < 16r00100000) {
		if(((hx & 16r7FFFFFFF) | lx) == 0)
			return -inf;
		if(hx < 0)
			return nan;
		k -= 54;
		x *= two54;
		hx = hiw(x);
	}
	if(hx >= 16r7FF00000)
		return x + x;
	if(hx == 16r3FF00000 && lx == 0)
		return 0.0;
	k += (hx >> 20) - 1023;
	hx &= 16r000FFFFF;
	i := (hx + 16r95F64) & 16r100000;
	x = sethi(x, hx | (i ^ 16r3FF00000));
	k += i >> 20;
	y := real k;
	f := x - 1.0;
	hfsq := 0.5 * f * f;
	r := klog1p(f);

	hi := f - hfsq;
	hi = setlo(hi, 0);
	lo := (f - hi) - hfsq + r;
	val_hi := hi * ivln2hi;
	val_lo := (lo + hi) * ivln2lo + lo * ivln2hi;

	w := y + val_hi;
	val_lo += (y - w) + val_hi;
	val_hi = w;
	return val_lo + val_hi;
}

klog1p(f: real): real
{
	Lg1 := 6.666666666666735130e-01;
	Lg2 := 3.999999999940941908e-01;
	Lg3 := 2.857142874366239149e-01;
	Lg4 := 2.222219843214978396e-01;
	Lg5 := 1.818357216161805012e-01;
	Lg6 := 1.531383769920937332e-01;
	Lg7 := 1.479819860511658591e-01;

	s := f / (2.0 + f);
	z := s * s;
	w := z * z;
	t1 := w * (Lg2 + w * (Lg4 + w * Lg6));
	t2 := z * (Lg1 + w * (Lg3 + w * (Lg5 + w * Lg7)));
	R := t2 + t1;
	hfsq := 0.5 * f * f;
	return s * (hfsq + R);
}
