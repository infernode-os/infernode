implement Nn;

#
# Small fully connected networks, trained by backpropagation with Adam.
# Matrices are column-major, as Math->gemm has them: a batch is a
# matrix with an example in each column, so an example's values are
# contiguous, and a layer's weights are sizes[l+1] by sizes[l].
#

include "sys.m";
	sys: Sys;

include "math.m";
	math: Math;

include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;

include "nn.m";

B1: con 0.9;
B2: con 0.999;
Eps: con 1e-8;
Maxunits: con 1<<16;		# in a layer read from a file
Maxweights: con 1<<24;	# in a net read from a file

rstate := big 88172645463325252;
ostate := big 16r9e3779b97f4a7c15 ^ (big 1 << 24);	# the order of a pass

names := array[] of {"linear", "tanh", "relu", "sigmoid", "softmax"};

init()
{
	sys = load Sys Sys->PATH;
	math = load Math Math->PATH;
	bufio = load Bufio Bufio->PATH;
}

seed(s: int)
{
	rstate = (big s << 20) ^ big 88172645463325252;
	if(rstate == big 0)
		rstate = big 1;
	ostate = big 16r9e3779b97f4a7c15 ^ (big s << 24);
	if(ostate == big 0)
		ostate = big 1;
}

rnd(n: int): int
{
	x := ostate;
	x ^= x << 13;
	x ^= (x >> 7) & big 16r01ffffffffffffff;
	x ^= x << 17;
	ostate = x;
	return int ((x >> 16) & big 16r7fffffff) % n;
}

isnum(s: string): int
{
	c := s[0];
	return c >= '0' && c <= '9' || c == '-' || c == '+' || c == '.';
}

# 10**i, each exactly a real
p10 := array[] of {
	1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11,
	1e12, 1e13, 1e14, 1e15, 1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22,
};

numbers(s: string, a: array of real): (int, string)
{
	n := 0;
	i := 0;
	ns := len s;
	for(;;){
		while(i < ns && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r'))
			i++;
		if(i >= ns)
			return (n, "");
		c := s[i];
		if(c == '#'){
			i++;
			while(i < ns && (s[i] == ' ' || s[i] == '\t'))
				i++;
			j := ns;
			while(j > i && (s[j-1] == '\n' || s[j-1] == '\r' || s[j-1] == ' ' || s[j-1] == '\t'))
				j--;
			return (n, s[i:j]);
		}
		# most numbers are a few digits with a point among them: such
		# a one is its digits as an integer over a power of ten, both
		# exact, so one division gives the nearest real, as real(string)
		# does at twenty times the cost
		start := i;
		neg := 0;
		if(c == '-' || c == '+'){
			neg = c == '-';
			i++;
		}
		mant := big 0;
		nd := 0;
		frac := -1;
		for(; i < ns; i++){
			c = s[i];
			if(c >= '0' && c <= '9'){
				mant = mant*big 10 + big (c - '0');
				nd++;
				if(frac >= 0)
					frac++;
			}else if(c == '.' && frac < 0)
				frac = 0;
			else
				break;
		}
		v: real;
		if(nd > 0 && nd <= 15 && (i >= ns || s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r')){
			v = real mant;
			if(frac > 0)
				v /= p10[frac];
			if(neg)
				v = -v;
		}else{
			# anything else (an exponent, many digits, a word)
			for(i = start; i < ns && !(s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r'); i++)
				;
			if(!isnum(s[start:i]))
				return (-1, "");
			v = real s[start:i];
		}
		if(n < len a)
			a[n] = v;
		n++;
	}
}

Examples.read(files: list of string, nin, nout: int): (ref Examples, string)
{
	if(nin < 1 || nout < 0)
		return (nil, "examples of no inputs");
	rows: list of array of real;
	names: list of string;
	nex := 0;
	for(; files != nil; files = tl files){
		f := bufio->open(hd files, Sys->OREAD);
		if(f == nil)
			return (nil, sys->sprint("%s: %r", hd files));
		for(lno := 1; (s := f.gets('\n')) != nil; lno++){
			a := array[nin+nout] of real;
			(n, name) := numbers(s, a);
			if(n == 0)
				continue;
			if(n < 0){
				(nil, l) := sys->tokenize(s, " \t\r\n");
				for(; l != nil && isnum(hd l); l = tl l)
					;
				w := "a word";
				if(l != nil)
					w = hd l;
				return (nil, sys->sprint("%s:%d: %s is no number", hd files, lno, w));
			}
			if(n != nin + nout)
				return (nil, sys->sprint("%s:%d: %d numbers, not %d", hd files, lno, n, nin+nout));
			rows = a :: rows;
			names = name :: names;
			nex++;
		}
		if(f.flush() == Bufio->ERROR)
			return (nil, sys->sprint("%s: read error: %r", hd files));
		f.close();
	}
	if(nex == 0)
		return (nil, "no examples");
	ex := ref Examples(nex, nin, nout, array[nex*nin] of real, array[nex*nout] of real,
		array[nex] of string, array[nex] of int);
	for(i := nex-1; i >= 0; i--){
		a := hd rows;
		ex.x[i*nin:] = a[0:nin];
		ex.y[i*nout:] = a[nin:];
		ex.names[i] = hd names;
		ex.order[i] = i;
		rows = tl rows;
		names = tl names;
	}
	return (ex, nil);
}

Net.pass(n: self ref Net, ex: ref Examples, batch: int, rate: real): real
{
	nin := ex.nin;
	nout := ex.nout;
	if(nin != n.nin() || nout != n.nout())
		raise "nn: examples not of the net's shape";
	if(batch > ex.n)
		batch = ex.n;
	if(batch < 1)
		raise "nn: no examples to a step";
	o := ex.order;
	for(i := ex.n-1; i > 0; i--){
		j := rnd(i+1);
		t := o[i];
		o[i] = o[j];
		o[j] = t;
	}
	bx := array[batch*nin] of real;
	by := array[batch*nout] of real;
	sum := 0.0;
	nb := 0;
	for(i = 0; i + batch <= ex.n; i += batch){
		for(k := 0; k < batch; k++){
			e := o[i+k];
			bx[k*nin:] = ex.x[e*nin:(e+1)*nin];
			by[k*nout:] = ex.y[e*nout:(e+1)*nout];
		}
		sum += n.train(bx, by, batch, rate);
		nb++;
	}
	return sum / real nb;
}

# xorshift64: the same numbers on every machine
uniform(): real
{
	x := rstate;
	x ^= x << 13;
	x ^= (x >> 7) & big 16r01ffffffffffffff;
	x ^= x << 17;
	rstate = x;
	return real ((x >> 11) & big 16r1fffffffffffff) / 9007199254740992.0;
}

actname(act: int): string
{
	if(act < 0 || act >= len names)
		return nil;
	return names[act];
}

actnum(name: string): int
{
	for(i := 0; i < len names; i++)
		if(names[i] == name)
			return i;
	return -1;
}

Net.new(sizes: array of int, hidden, out: int): ref Net
{
	nl := len sizes - 1;
	if(nl < 1)
		raise "nn: a net has two layers at least";
	n := Net.empty(sizes[0]);
	for(l := 1; l <= nl; l++){
		act := hidden;
		if(l == nl)
			act = out;
		n.dense(sizes[l], act);
	}
	return n;
}

Net.empty(inputs: int): ref Net
{
	if(inputs < 1)
		raise "nn: a net of no inputs";
	return ref Net(inputs, array[0] of ref Layer, 0);
}

append(n: ref Net, l: ref Layer)
{
	if(l.act < 0 || l.act >= len names)
		raise "nn: unknown activation";
	if(l.nin != n.nout())
		raise sys->sprint("nn: a layer of %d inputs after %d values", l.nin, n.nout());
	if(l.nout < 1)
		raise "nn: a layer of no units";
	if(len n.layers > 0 && n.layers[len n.layers - 1].act == Softmax)
		raise "nn: a layer after softmax";
	nl := array[len n.layers + 1] of ref Layer;
	nl[0:] = n.layers;
	nl[len n.layers] = l;
	n.layers = nl;
}

# weights between -r and r: Glorot's range, He's for a layer that
# keeps half its sums
draw(l: ref Layer, nw, fin, fout: int)
{
	r := math->sqrt(6.0 / real (fin+fout));
	if(l.act == Relu)
		r = math->sqrt(6.0 / real fin);
	l.wt = array[nw] of real;
	for(i := 0; i < nw; i++)
		l.wt[i] = (2.0*uniform() - 1.0) * r;
}

Net.dense(n: self ref Net, units, act: int)
{
	if(units < 1)
		raise "nn: a layer of no units";
	fin := n.nout();
	if(units > Maxweights/fin)
		raise "nn: too large";
	l := ref Layer;
	l.kind = Dense;
	l.act = act;
	l.nin = fin;
	l.nout = units;
	if(act >= 0 && act < len names)
		draw(l, fin*units, fin, units);
	l.b = array[units] of {* => 0.0};
	append(n, l);
}

gridok(h, w, c, kh, kw: int)
{
	if(h < 1 || w < 1 || c < 1 || kh < 1 || kw < 1 || kh > h || kw > w)
		raise "nn: bad grid or window";
	# the cells counted in a big: 65536 by 32769 is past an int, was
	# negative there and so not too large, and the products made of it
	# after were whatever was left of them
	if(h > Maxunits || w > Maxunits || c > Maxunits || big h * big w * big c > big Maxweights)
		raise "nn: too large";
}

Net.conv(n: self ref Net, h, w, c, kh, kw, filters, act: int)
{
	gridok(h, w, c, kh, kw);
	if(filters < 1 || filters > Maxunits || act == Softmax)
		raise "nn: bad filters";
	# no more than h*w*c, which gridok has held to Maxweights
	k := kh*kw*c;
	if(filters > Maxweights/k || (h-kh+1)*(w-kw+1) > Maxweights/filters)
		raise "nn: too large";
	l := ref Layer;
	l.kind = Conv;
	l.act = act;
	l.nin = h*w*c;
	l.h = h;
	l.w = w;
	l.c = c;
	l.kh = kh;
	l.kw = kw;
	l.oc = filters;
	l.nout = (h-kh+1)*(w-kw+1)*filters;
	if(act >= 0 && act < len names)
		draw(l, filters*k, k, filters);
	l.b = array[filters] of {* => 0.0};
	append(n, l);
}

Net.pool(n: self ref Net, h, w, c, kh, kw: int)
{
	gridok(h, w, c, kh, kw);
	if(h%kh != 0 || w%kw != 0)
		raise "nn: tiles do not cover the grid";
	l := ref Layer;
	l.kind = Pool;
	l.act = Linear;
	l.nin = h*w*c;
	l.h = h;
	l.w = w;
	l.c = c;
	l.kh = kh;
	l.kw = kw;
	l.nout = (h/kh)*(w/kw)*c;
	append(n, l);
}

Net.copy(n: self ref Net): ref Net
{
	c := ref Net(n.inputs, array[len n.layers] of ref Layer, 0);
	for(i := 0; i < len n.layers; i++){
		l := ref *n.layers[i];
		if(l.wt != nil){
			l.wt = array[len l.wt] of real;
			l.wt[0:] = n.layers[i].wt;
			l.b = array[len l.b] of real;
			l.b[0:] = n.layers[i].b;
		}
		l.mw = l.vw = l.mb = l.vb = nil;
		c.layers[i] = l;
	}
	return c;
}

Net.nin(n: self ref Net): int
{
	return n.inputs;
}

Net.nout(n: self ref Net): int
{
	if(len n.layers == 0)
		return n.inputs;
	return n.layers[len n.layers - 1].nout;
}

Net.nweights(n: self ref Net): int
{
	t := 0;
	for(i := 0; i < len n.layers; i++)
		t += len n.layers[i].wt + len n.layers[i].b;
	return t;
}

Net.blend(n: self ref Net, o: ref Net, k: real)
{
	if(len o.layers != len n.layers)
		raise "nn: nets of different shapes";
	for(i := 0; i < len n.layers; i++){
		w := n.layers[i].wt;
		ow := o.layers[i].wt;
		b := n.layers[i].b;
		ob := o.layers[i].b;
		if(len w != len ow || len b != len ob)
			raise "nn: nets of different shapes";
		for(j := 0; j < len w; j++)
			w[j] += k*(ow[j] - w[j]);
		for(j = 0; j < len b; j++)
			b[j] += k*(ob[j] - b[j]);
	}
}

# the windows of m grids as the columns of a matrix, a window's
# values in the order of a filter's weights
im2col(l: ref Layer, a: array of real, m: int): array of real
{
	oh := l.h - l.kh + 1;
	ow := l.w - l.kw + 1;
	run := l.kw * l.c;
	wc := l.w * l.c;
	cols := array[l.kh*run*oh*ow*m] of real;
	o := 0;
	for(s := 0; s < m; s++){
		base := s*l.nin;
		for(y := 0; y < oh; y++)
			for(x := 0; x < ow; x++){
				src := base + y*wc + x*l.c;
				for(dy := 0; dy < l.kh; dy++){
					cols[o:] = a[src:src+run];
					o += run;
					src += wc;
				}
			}
	}
	return cols;
}

# and back: each grid value the sum of its places in the windows
col2im(l: ref Layer, cols: array of real, m: int): array of real
{
	oh := l.h - l.kh + 1;
	ow := l.w - l.kw + 1;
	run := l.kw * l.c;
	wc := l.w * l.c;
	a := array[l.nin*m] of {* => 0.0};
	o := 0;
	for(s := 0; s < m; s++){
		base := s*l.nin;
		for(y := 0; y < oh; y++)
			for(x := 0; x < ow; x++){
				src := base + y*wc + x*l.c;
				for(dy := 0; dy < l.kh; dy++){
					for(i := 0; i < run; i++)
						a[src+i] += cols[o+i];
					o += run;
					src += wc;
				}
			}
	}
	return a;
}

pool(l: ref Layer, a: array of real, m: int): array of real
{
	ow := l.w / l.kw;
	c := l.c;
	z := array[l.nout*m] of {* => 0.0};
	k := 1.0 / real (l.kh*l.kw);
	for(s := 0; s < m; s++){
		ib := s*l.nin;
		ob := s*l.nout;
		for(y := 0; y < l.h; y++){
			orow := ob + (y/l.kh)*ow*c;
			for(x := 0; x < l.w; x++){
				o := orow + (x/l.kw)*c;
				for(j := 0; j < c; j++)
					z[o+j] += a[ib++];
			}
		}
	}
	for(i := 0; i < len z; i++)
		z[i] *= k;
	return z;
}

unpool(l: ref Layer, d: array of real, m: int): array of real
{
	ow := l.w / l.kw;
	c := l.c;
	a := array[l.nin*m] of real;
	k := 1.0 / real (l.kh*l.kw);
	for(s := 0; s < m; s++){
		ib := s*l.nin;
		ob := s*l.nout;
		for(y := 0; y < l.h; y++){
			orow := ob + (y/l.kh)*ow*c;
			for(x := 0; x < l.w; x++){
				o := orow + (x/l.kw)*c;
				for(j := 0; j < c; j++)
					a[ib++] = k*d[o+j];
			}
		}
	}
	return a;
}

# each layer's outputs for the batch, the inputs' first; and for each
# convolution the windows it saw
forward(n: ref Net, x: array of real, m: int): (array of array of real, array of array of real)
{
	if(m < 1 || len x < m*n.inputs)
		raise "nn: fewer inputs than examples";
	nl := len n.layers;
	if(nl == 0)
		raise "nn: a net of no layers";
	a := array[nl+1] of array of real;
	cols := array[nl] of array of real;
	a[0] = x;
	for(i := 0; i < nl; i++){
		l := n.layers[i];
		z: array of real;
		case l.kind {
		Dense =>
			z = array[l.nout*m] of real;
			for(s := 0; s < m; s++)
				z[s*l.nout:] = l.b;
			math->gemm('N', 'N', l.nout, m, l.nin, 1.0, l.wt, l.nout, a[i], l.nin, 1.0, z, l.nout);
			activate(z, l.act, l.nout, m);
		Conv =>
			k := l.kh*l.kw*l.c;
			np := (l.nout/l.oc)*m;
			cols[i] = im2col(l, a[i], m);
			z = array[l.nout*m] of real;
			for(s := 0; s < np; s++)
				z[s*l.oc:] = l.b;
			math->gemm('N', 'N', l.oc, np, k, 1.0, l.wt, l.oc, cols[i], k, 1.0, z, l.oc);
			activate(z, l.act, l.nout, m);
		Pool =>
			z = pool(l, a[i], m);
		}
		a[i+1] = z;
	}
	return (a, cols);
}

activate(z: array of real, act, fout, m: int)
{
	nz := fout*m;
	case act {
	Tanh =>
		for(i := 0; i < nz; i++)
			z[i] = math->tanh(z[i]);
	Relu =>
		for(i := 0; i < nz; i++)
			if(z[i] < 0.0)
				z[i] = 0.0;
	Sigmoid =>
		for(i := 0; i < nz; i++)
			z[i] = 1.0/(1.0 + math->exp(-z[i]));
	Softmax =>
		for(s := 0; s < m; s++){
			o := s*fout;
			max := z[o];
			for(i := 1; i < fout; i++)
				if(z[o+i] > max)
					max = z[o+i];
			sum := 0.0;
			for(i = 0; i < fout; i++){
				z[o+i] = math->exp(z[o+i] - max);
				sum += z[o+i];
			}
			for(i = 0; i < fout; i++)
				z[o+i] /= sum;
		}
	}
}

Net.run(n: self ref Net, x: array of real, m: int): array of real
{
	(a, nil) := forward(n, x, m);
	return a[len a - 1];
}

lastact(n: ref Net): int
{
	return n.layers[len n.layers - 1].act;
}

lossof(n: ref Net, out, y: array of real, m: int): real
{
	fout := n.nout();
	if(len y < fout*m)
		raise "nn: fewer targets than examples";
	sum := 0.0;
	if(lastact(n) == Softmax){
		for(i := 0; i < fout*m; i++)
			if(y[i] > 0.0)
				sum -= y[i]*math->log(out[i] + 1e-300);
		return sum / real m;
	}
	for(i := 0; i < fout*m; i++){
		d := out[i] - y[i];
		sum += d*d;
	}
	return sum / real (fout*m);
}

Net.loss(n: self ref Net, x, y: array of real, m: int): real
{
	return lossof(n, n.run(x, m), y, m);
}

Net.train(n: self ref Net, x, y: array of real, m: int, rate: real): real
{
	nl := len n.layers;
	(a, cols) := forward(n, x, m);
	out := a[nl];
	fout := n.nout();
	loss := lossof(n, out, y, m);

	# the loss's slope at the last layer's sums
	d := array[fout*m] of real;
	if(lastact(n) == Softmax){
		for(i := 0; i < fout*m; i++)
			d[i] = (out[i] - y[i]) / real m;
	}else{
		k := 2.0 / real (fout*m);
		for(i := 0; i < fout*m; i++)
			d[i] = k*(out[i] - y[i]);
		slope(d, out, lastact(n));
	}

	n.t++;
	c1 := 1.0 - math->pow(B1, real n.t);
	c2 := 1.0 - math->pow(B2, real n.t);
	step := rate * math->sqrt(c2) / c1;

	for(i := nl-1; i >= 0; i--){
		l := n.layers[i];
		gw, gb, pd: array of real;
		case l.kind {
		Dense =>
			gw = array[len l.wt] of real;
			math->gemm('N', 'T', l.nout, l.nin, m, 1.0, d, l.nout, a[i], l.nin, 0.0, gw, l.nout);
			gb = colsum(d, l.nout, m);
			# the slope at the layer before, by the weights as they were
			if(i > 0){
				pd = array[l.nin*m] of real;
				math->gemm('T', 'N', l.nin, m, l.nout, 1.0, l.wt, l.nout, d, l.nout, 0.0, pd, l.nin);
			}
		Conv =>
			k := l.kh*l.kw*l.c;
			np := (l.nout/l.oc)*m;
			gw = array[len l.wt] of real;
			math->gemm('N', 'T', l.oc, k, np, 1.0, d, l.oc, cols[i], k, 0.0, gw, l.oc);
			gb = colsum(d, l.oc, np);
			if(i > 0){
				dc := array[k*np] of real;
				math->gemm('T', 'N', k, np, l.oc, 1.0, l.wt, l.oc, d, l.oc, 0.0, dc, k);
				pd = col2im(l, dc, m);
			}
		Pool =>
			if(i > 0)
				pd = unpool(l, d, m);
		}
		if(pd != nil)
			slope(pd, a[i], n.layers[i-1].act);
		if(gw != nil){
			if(l.mw == nil){
				l.mw = array[len l.wt] of {* => 0.0};
				l.vw = array[len l.wt] of {* => 0.0};
				l.mb = array[len l.b] of {* => 0.0};
				l.vb = array[len l.b] of {* => 0.0};
			}
			adam(l.wt, gw, l.mw, l.vw, step);
			adam(l.b, gb, l.mb, l.vb, step);
		}
		d = pd;
	}
	return loss;
}

# the sum of each row of a matrix of rows by cols
colsum(d: array of real, rows, ncols: int): array of real
{
	g := array[rows] of {* => 0.0};
	o := 0;
	for(s := 0; s < ncols; s++)
		for(i := 0; i < rows; i++)
			g[i] += d[o++];
	return g;
}

# d, the slope at a layer's outputs, made the slope at its sums
slope(d, out: array of real, act: int)
{
	case act {
	Tanh =>
		for(i := 0; i < len d; i++)
			d[i] *= 1.0 - out[i]*out[i];
	Relu =>
		for(i := 0; i < len d; i++)
			if(out[i] <= 0.0)
				d[i] = 0.0;
	Sigmoid =>
		for(i := 0; i < len d; i++)
			d[i] *= out[i]*(1.0 - out[i]);
	}
}

adam(w, g, m, v: array of real, step: real)
{
	for(i := 0; i < len w; i++){
		gi := g[i];
		mi := B1*m[i] + (1.0-B1)*gi;
		vi := B2*v[i] + (1.0-B2)*gi*gi;
		m[i] = mi;
		v[i] = vi;
		w[i] -= step * mi / (math->sqrt(vi) + Eps);
	}
}

#
# nn(6):
#	nn 1
#	inputs 288
#	conv 24 12 1 3 3 16 relu
#	w
#	<numbers, blank separated, any number a line>
#	b
#	<numbers>
#	pool 22 10 16 22 1
#	dense 64 relu
#	w
#	...
#
# written beside it and renamed: a reader, here or on another machine
# through a mount, has the old net or the new, never part of one
Net.write(n: self ref Net, file: string): string
{
	tmp := file + ".new";
	e := writenet(n, tmp);
	if(e != nil){
		sys->remove(tmp);
		return e;
	}
	(nil, base) := basename(file);
	d := sys->nulldir;
	d.name = base;
	if(sys->wstat(tmp, d) < 0){
		# a server that will not rename over a file
		sys->remove(file);
		if(sys->wstat(tmp, d) < 0){
			e = sys->sprint("%s: %r", file);
			sys->remove(tmp);
			return e;
		}
	}
	return nil;
}

basename(file: string): (string, string)
{
	for(i := len file - 1; i >= 0; i--)
		if(file[i] == '/')
			return (file[0:i+1], file[i+1:]);
	return ("", file);
}

writenet(n: ref Net, file: string): string
{
	f := bufio->create(file, Sys->OWRITE, 8r664);
	if(f == nil)
		return sys->sprint("%s: %r", file);
	f.puts(sys->sprint("nn 1\ninputs %d\n", n.inputs));
	for(i := 0; i < len n.layers; i++){
		l := n.layers[i];
		case l.kind {
		Dense =>
			f.puts(sys->sprint("dense %d %s\n", l.nout, actname(l.act)));
		Conv =>
			f.puts(sys->sprint("conv %d %d %d %d %d %d %s\n", l.h, l.w, l.c, l.kh, l.kw, l.oc, actname(l.act)));
		Pool =>
			f.puts(sys->sprint("pool %d %d %d %d %d\n", l.h, l.w, l.c, l.kh, l.kw));
			continue;
		}
		f.puts("w\n");
		putreals(f, l.wt);
		f.puts("b\n");
		putreals(f, l.b);
	}
	if(f.flush() == Bufio->ERROR){
		e := sys->sprint("%s: %r", file);
		f.close();
		return e;
	}
	f.close();
	return nil;
}

putreals(f: ref Iobuf, a: array of real)
{
	for(i := 0; i < len a; i++){
		f.puts(sys->sprint("%.17g", a[i]));
		if(i%8 == 7 || i == len a - 1)
			f.puts("\n");
		else
			f.puts(" ");
	}
}

fields(f: ref Iobuf): list of string
{
	for(;;){
		s := f.gets('\n');
		if(s == nil)
			return nil;
		(nf, l) := sys->tokenize(s, " \t\r\n");
		if(nf > 0)
			return l;
	}
}

isint(s: string): int
{
	if(len s == 0 || len s > 9)
		return 0;
	for(i := 0; i < len s; i++)
		if(s[i] < '0' || s[i] > '9')
			return 0;
	return 1;
}

getreals(f: ref Iobuf, a: array of real): int
{
	i := 0;
	while(i < len a){
		l := fields(f);
		if(l == nil)
			return 0;
		for(; l != nil; l = tl l){
			if(i >= len a)
				return 0;
			s := hd l;
			c := s[0];
			if(!(c >= '0' && c <= '9' || c == '-' || c == '+' || c == '.'))
				return 0;
			a[i] = real s;
			if(!math->finite(a[i]))
				return 0;
			i++;
		}
	}
	return 1;
}

Net.read(file: string): (ref Net, string)
{
	f := bufio->open(file, Sys->OREAD);
	if(f == nil)
		return (nil, sys->sprint("%s: %r", file));
	n: ref Net;
	e: string;
	{
		(n, e) = readnet(f);
	} exception x {
	"nn:*" =>
		n = nil;
		e = x[4:];
	}
	if(f.flush() == Bufio->ERROR)
		return (nil, sys->sprint("%s: read error: %r", file));
	f.close();
	if(e != nil)
		return (nil, file + ": " + e);
	return (n, nil);
}

readnet(f: ref Iobuf): (ref Net, string)
{
	l := fields(f);
	if(len l != 2 || hd l != "nn" || hd tl l != "1")
		return (nil, "not a net");
	l = fields(f);
	if(len l != 2 || hd l != "inputs" || !isint(hd tl l))
		return (nil, "no inputs");
	v := int hd tl l;
	if(v < 1 || v > Maxweights)
		return (nil, "bad inputs");
	n := Net.empty(v);
	total := 0;
	while((l = fields(f)) != nil){
		if(len n.layers >= 64)
			return (nil, "too many layers");
		kind := hd l;
		l = tl l;
		a := array[len l] of int;
		na := 0;
		for(; l != nil && tl l != nil; l = tl l){
			if(!isint(hd l))
				return (nil, "bad " + kind + " layer");
			a[na++] = int hd l;
		}
		act := Linear;
		if(kind == "pool"){
			if(l == nil || !isint(hd l))
				return (nil, "bad pool layer");
			a[na++] = int hd l;
		}else{
			if(l == nil || (act = actnum(hd l)) < 0)
				return (nil, "bad " + kind + " layer");
		}
		case kind {
		"dense" =>
			if(na != 1)
				return (nil, "bad dense layer");
			n.dense(a[0], act);
		"conv" =>
			if(na != 6)
				return (nil, "bad conv layer");
			n.conv(a[0], a[1], a[2], a[3], a[4], a[5], act);
		"pool" =>
			if(na != 5)
				return (nil, "bad pool layer");
			n.pool(a[0], a[1], a[2], a[3], a[4]);
			continue;
		* =>
			return (nil, "unknown layer " + kind);
		}
		ly := n.layers[len n.layers - 1];
		nw := ly.nin*ly.nout;
		if(ly.kind == Conv)
			nw = ly.oc*ly.kh*ly.kw*ly.c;
		total += nw;
		if(total > Maxweights)
			return (nil, "too large");
		w := fields(f);
		if(len w != 1 || hd w != "w")
			return (nil, "no weights for layer " + string len n.layers);
		ly.wt = array[nw] of real;
		if(!getreals(f, ly.wt))
			return (nil, "bad weights for layer " + string len n.layers);
		w = fields(f);
		if(len w != 1 || hd w != "b")
			return (nil, "no biases for layer " + string len n.layers);
		if(!getreals(f, ly.b))
			return (nil, "bad biases for layer " + string len n.layers);
	}
	if(len n.layers == 0)
		return (nil, "no layers");
	return (n, nil);
}
