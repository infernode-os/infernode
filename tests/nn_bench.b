implement NnBench;

#
# nn_bench - what nn(2) costs: not a test (the runner does not take it).
# For several shapes of net: a step of train, a forward pass, and the
# matrix products alone, in microseconds an example; and the text: a
# file of examples read, a net written and read.
#	nn_bench [-q]		-q: fewer rounds
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "math.m";
	math: Math;

include "nn.m";
	nn: Nn;
	Net, Examples: import nn;

NnBench: module
{
	init:	fn(nil: ref Draw->Context, argv: list of string);
};

rounds := 200;

fill(n: int): array of real
{
	a := array[n] of real;
	x := 12345;
	for(i := 0; i < n; i++){
		x = (x*1103515245 + 12345) & 16r7fffffff;
		a[i] = real (x % 2000) / 1000.0 - 1.0;
	}
	return a;
}

us(t0, t1, n: int): real
{
	return 1000.0 * real (t1 - t0) / real n;
}

bench(name: string, sizes: array of int, act, out, batch: int)
{
	nn->seed(1);
	net := Net.new(sizes, act, out);
	nin := sizes[0];
	nout := sizes[len sizes-1];
	x := fill(batch*nin);
	y := fill(batch*nout);
	if(out == Nn->Softmax){
		for(i := 0; i < len y; i++)
			y[i] = 0.0;
		for(s := 0; s < batch; s++)
			y[s*nout + s%nout] = 1.0;
	}
	for(i := 0; i < 5; i++)
		net.train(x, y, batch, 0.001);
	t0 := sys->millisec();
	for(i = 0; i < rounds; i++)
		net.train(x, y, batch, 0.001);
	t1 := sys->millisec();
	for(i = 0; i < rounds; i++)
		net.run(x, batch);
	t2 := sys->millisec();
	one := x[0:nin];
	for(i = 0; i < rounds*8; i++)
		net.run(one, 1);
	t3 := sys->millisec();
	# the products a step makes, alone
	most := 0;
	for(i = 0; i < len sizes; i++)
		if(sizes[i] > most)
			most = sizes[i];
	v := fill(most*batch);
	for(i = 0; i < rounds; i++)
		for(l := 0; l < len sizes-1; l++){
			a := sizes[l];
			b := sizes[l+1];
			z := array[b*batch] of real;
			w := net.layers[l].wt;
			math->gemm('N', 'N', b, batch, a, 1.0, w, b, v[0:a*batch], a, 0.0, z, b);
			g := array[a*b] of real;
			math->gemm('N', 'T', b, a, batch, 1.0, z, b, v[0:a*batch], a, 0.0, g, b);
			if(l > 0){
				p := array[a*batch] of real;
				math->gemm('T', 'N', a, batch, b, 1.0, w, b, z, b, 0.0, p, a);
			}
		}
	t4 := sys->millisec();
	n := rounds*batch;
	sys->print("%-22s %7d weights batch %3d  train %7.2f  forward %6.2f  one %7.2f  products %7.2f us/example\n",
		name, net.nweights(), batch, us(t0, t1, n), us(t1, t2, n), us(t2, t3, rounds*8), us(t3, t4, n));
}

text(nin, nout, lines, onehot: int)
{
	file := "/tmp/nn_bench." + string sys->pctl(0, nil) + "." + string sys->millisec();
	fd := sys->create(file, Sys->OWRITE, 8r644);
	v := fill(nin+nout);
	s := "";
	for(i := 0; i < nin+nout; i++)
		if(onehot)
			s += string (i % 41 == 7) + " ";
		else
			s += sys->sprint("%g ", v[i]);
	s += "# name\n";
	b := array of byte s;
	for(i = 0; i < lines; i++)
		sys->write(fd, b, len b);
	fd = nil;
	t0 := sys->millisec();
	(ex, e) := Examples.read(file :: nil, nin, nout);
	t1 := sys->millisec();
	if(ex == nil){
		sys->print("examples: %s\n", e);
		return;
	}
	kind := "17 digits each";
	if(onehot)
		kind = "0s and 1s";
	sys->print("%d examples of %d numbers (%s) read: %.1f us an example, %.2f us a number (%d MB of text a second)\n",
		lines, nin+nout, kind, us(t0, t1, lines), us(t0, t1, lines*(nin+nout)),
		int (real (len b * lines) / 1048576.0 / (real (t1-t0) / 1000.0)));
	sys->remove(file);

}

netfile()
{
	file := "/tmp/nn_bench." + string sys->pctl(0, nil) + "." + string sys->millisec();
	t0, t1, i: int;
	nn->seed(1);
	net := Net.new(array[] of {256, 256, 64}, Nn->Relu, Nn->Linear);
	t0 = sys->millisec();
	for(i = 0; i < 5; i++)
		net.write(file);
	t1 = sys->millisec();
	for(i = 0; i < 5; i++)
		Net.read(file);
	t2 := sys->millisec();
	sys->print("a net of %d weights: written in %d ms, read in %d ms\n", net.nweights(), (t1-t0)/5, (t2-t1)/5);
	sys->remove(file);
}

init(nil: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	math = load Math Math->PATH;
	nn = load Nn Nn->PATH;
	nn->init();
	if(argv != nil && tl argv != nil && hd tl argv == "-q")
		rounds = 40;
	bench("4-32-32-36 relu", array[] of {4, 32, 32, 36}, Nn->Relu, Nn->Linear, 32);
	bench("69-32-23 softmax", array[] of {69, 32, 23}, Nn->Relu, Nn->Softmax, 64);
	bench("2-8-1 sigmoid", array[] of {2, 8, 1}, Nn->Tanh, Nn->Sigmoid, 4);
	bench("256-256-64 relu", array[] of {256, 256, 64}, Nn->Relu, Nn->Linear, 32);
	bench("784-128-10 softmax", array[] of {784, 128, 10}, Nn->Relu, Nn->Softmax, 32);
	text(40, 0, 20000, 0);
	text(164, 0, 5000, 1);
	netfile();
}
