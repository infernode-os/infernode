implement NnTest;

include "sys.m";
	sys: Sys;

include "draw.m";

include "math.m";
	math: Math;

include "testing.m";
	testing: Testing;
	T: import testing;

include "nn.m";
	nn: Nn;
	Net, Layer, Examples: import nn;

NnTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/nn_test.b";

passed := 0;
failed := 0;
skipped := 0;

run(name: string, testfn: ref fn(t: ref T))
{
	t := testing->newTsrc(name, SRCFILE);
	{
		testfn(t);
	} exception {
	"fail:fatal" =>
		;
	"fail:skip" =>
		;
	* =>
		t.failed = 1;
	}

	if(testing->done(t))
		passed++;
	else if(t.skipped)
		skipped++;
	else
		failed++;
}

# the same seed makes the same net, another seed another
testSeed(t: ref T)
{
	nn->seed(7);
	a := Net.new(array[] of {3, 5, 2}, Nn->Tanh, Nn->Linear);
	nn->seed(7);
	b := Net.new(array[] of {3, 5, 2}, Nn->Tanh, Nn->Linear);
	nn->seed(8);
	c := Net.new(array[] of {3, 5, 2}, Nn->Tanh, Nn->Linear);
	same := 1;
	differ := 0;
	for(i := 0; i < len a.layers[0].wt; i++){
		if(a.layers[0].wt[i] != b.layers[0].wt[i])
			same = 0;
		if(a.layers[0].wt[i] != c.layers[0].wt[i])
			differ = 1;
	}
	t.assert(same, "same seed, same weights");
	t.assert(differ, "another seed, other weights");
	t.asserteq(a.nin(), 3, "nin");
	t.asserteq(a.nout(), 2, "nout");
	t.asserteq(a.nweights(), 3*5+5+5*2+2, "nweights");
}

# run's arithmetic against the sums written out
testForward(t: ref T)
{
	n := Net.new(array[] of {2, 2, 1}, Nn->Relu, Nn->Linear);
	n.layers[0].wt[0:] = array[] of {1.0, -1.0, 2.0, 0.5};	# columns: from input 0, from input 1
	n.layers[0].b[0:] = array[] of {0.5, 0.0};
	n.layers[1].wt[0:] = array[] of {3.0, -2.0};
	n.layers[1].b[0:] = array[] of {1.0};
	# two examples: (1,1) and (2,-1)
	y := n.run(array[] of {1.0, 1.0, 2.0, -1.0}, 2);
	# (1,1): h = relu(1+2+.5, -1+.5) = (3.5, 0); y = 10.5+1 = 11.5
	# (2,-1): h = relu(2-2+.5, -2-.5) = (.5, 0); y = 1.5+1 = 2.5
	t.assert(math->fabs(y[0] - 11.5) < 1e-12, sys->sprint("first example: %g", y[0]));
	t.assert(math->fabs(y[1] - 2.5) < 1e-12, sys->sprint("second example: %g", y[1]));
}

# Adam's first step moves each weight against its gradient by the
# rate: so every weight must move the way a numerical slope says
gradcheck(t: ref T, n: ref Net, what: string)
{
	m := 5;
	nin := n.nin();
	nout := n.nout();
	x := array[nin*m] of real;
	y := array[nout*m] of {* => 0.0};
	for(i := 0; i < len x; i++)
		x[i] = math->sin(real (i*7+1));
	for(s := 0; s < m; s++){
		if(n.layers[len n.layers - 1].act == Nn->Softmax)
			y[s*nout + s%nout] = 1.0;
		else
			for(i = 0; i < nout; i++)
				y[s*nout+i] = 0.5*math->cos(real (s*nout+i));
	}
	after := n.copy();
	after.train(x, y, m, 1e-3);
	checked := 0;
	wrong := 0;
	h := 1e-6;
	for(l := 0; l < len n.layers; l++){
		for(pass := 0; pass < 2; pass++){
			w := n.layers[l].wt;
			aw := after.layers[l].wt;
			if(pass){
				w = n.layers[l].b;
				aw = after.layers[l].b;
			}
			for(i = 0; i < len w; i++){
				old := w[i];
				w[i] = old + h;
				lp := n.loss(x, y, m);
				w[i] = old - h;
				lm := n.loss(x, y, m);
				w[i] = old;
				g := (lp - lm)/(2.0*h);
				if(math->fabs(g) < 1e-5)
					continue;
				checked++;
				moved := aw[i] - old;
				if(g > 0.0 && moved >= 0.0 || g < 0.0 && moved <= 0.0)
					wrong++;
				else if(math->fabs(math->fabs(moved) - 1e-3) > 1e-5)
					wrong++;
			}
		}
	}
	t.assert(checked > 40, sys->sprint("%s: %d weights checked", what, checked));
	t.asserteq(wrong, 0, what + ": weights moved against the numerical slope");
}

dense3(hidden, out: int): ref Net
{
	nn->seed(3);
	return Net.new(array[] of {4, 6, 5, 3}, hidden, out);
}

testGradTanh(t: ref T)
{
	gradcheck(t, dense3(Nn->Tanh, Nn->Linear), "tanh, linear");
}

testGradSigmoid(t: ref T)
{
	gradcheck(t, dense3(Nn->Sigmoid, Nn->Sigmoid), "sigmoid, sigmoid");
}

testGradSoftmax(t: ref T)
{
	gradcheck(t, dense3(Nn->Tanh, Nn->Softmax), "tanh, softmax");
}

testGradRelu(t: ref T)
{
	gradcheck(t, dense3(Nn->Relu, Nn->Tanh), "relu, tanh");
}

# two convolutions (the second of several values a cell, its window
# not square), tiles averaged, then dense: every kind of layer, each
# with a layer below it to pass the slope to
convnet(): ref Net
{
	nn->seed(4);
	n := Net.empty(6*5*2);
	n.conv(6, 5, 2, 3, 3, 4, Nn->Tanh);	# 4 by 3 of 4
	n.conv(4, 3, 4, 1, 2, 3, Nn->Tanh);	# 4 by 2 of 3
	n.pool(4, 2, 3, 2, 1);			# 2 by 2 of 3
	n.dense(5, Nn->Tanh);
	n.dense(2, Nn->Linear);
	return n;
}

testGradConv(t: ref T)
{
	n := convnet();
	t.asserteq(n.nin(), 60, "nin");
	t.asserteq(n.layers[0].nout, 48, "first convolution's values");
	t.asserteq(n.layers[2].nout, 12, "the tiles' values");
	gradcheck(t, n, "conv, conv, pool, dense");
}

# a convolution's arithmetic against the sums written out, and the
# tiles' means
testConvForward(t: ref T)
{
	n := Net.empty(3*3);
	n.conv(3, 3, 1, 2, 2, 2, Nn->Linear);
	l := n.layers[0];
	# filter 0 adds the window's top left and bottom right; filter 1
	# is the bottom left less the top right, and 10
	l.wt[0:] = array[] of {1.0, 0.0,  0.0, -1.0,  0.0, 1.0,  1.0, 0.0};
	l.b[0:] = array[] of {0.0, 10.0};
	n.pool(2, 2, 2, 2, 2);
	x := array[] of {1.0, 2.0, 3.0,  4.0, 5.0, 6.0,  7.0, 8.0, 9.0};
	y := n.run(x, 1);
	# filter 0: 1+5, 2+6, 4+8, 5+9: mean 10; filter 1: 4-2, 5-3, 7-5, 8-6, and 10: 12
	t.asserteq(len y, 2, "values out");
	t.assert(math->fabs(y[0] - 10.0) < 1e-12, sys->sprint("filter 0: %g", y[0]));
	t.assert(math->fabs(y[1] - 12.0) < 1e-12, sys->sprint("filter 1: %g", y[1]));
}

# a pattern found wherever it is: which of two shapes is somewhere in
# a grid, learned from some places and asked of the others
testConvLearn(t: ref T)
{
	nn->seed(6);
	n := Net.empty(6*6);
	n.conv(6, 6, 1, 2, 2, 4, Nn->Relu);
	n.pool(5, 5, 4, 5, 5);
	n.dense(1, Nn->Sigmoid);
	nex := 2*25;
	x := array[nex*36] of {* => 0.0};
	y := array[nex] of real;
	for(p := 0; p < 25; p++){
		py := p/5;
		px := p%5;
		# a diagonal one way, and the other
		a := x[(2*p)*36:];
		a[py*6+px] = 1.0;
		a[(py+1)*6+px+1] = 1.0;
		y[2*p] = 1.0;
		b := x[(2*p+1)*36:];
		b[py*6+px+1] = 1.0;
		b[(py+1)*6+px] = 1.0;
		y[2*p+1] = 0.0;
	}
	# learn from the even places
	tx := array[26*36] of real;
	ty := array[26] of real;
	k := 0;
	for(p = 0; p < 25; p += 2){
		tx[k*36:] = x[(2*p)*36:(2*p+2)*36];
		ty[k] = y[2*p];
		ty[k+1] = y[2*p+1];
		k += 2;
	}
	for(i := 0; i < 1500; i++)
		n.train(tx, ty, 26, 0.02);
	o := n.run(x, nex);
	right := 0;
	for(i = 0; i < nex; i++)
		if((o[i] > 0.5) == (y[i] > 0.5))
			right++;
	t.asserteq(right, nex, "the shape told at every place, those not learned from too");
}

# exclusive or, which no single layer computes
testXor(t: ref T)
{
	nn->seed(1);
	n := Net.new(array[] of {2, 8, 1}, Nn->Tanh, Nn->Sigmoid);
	x := array[] of {0.0, 0.0, 0.0, 1.0, 1.0, 0.0, 1.0, 1.0};
	y := array[] of {0.0, 1.0, 1.0, 0.0};
	first := n.loss(x, y, 4);
	loss := first;
	for(i := 0; i < 2000; i++)
		loss = n.train(x, y, 4, 0.01);
	t.log(sys->sprint("loss %g to %g", first, loss));
	t.assert(loss < 0.01, sys->sprint("xor learned: loss %g", loss));
	o := n.run(x, 4);
	for(i = 0; i < 4; i++)
		t.assert(math->fabs(o[i] - y[i]) < 0.2, sys->sprint("example %d: %g", i, o[i]));
}

# three classes by which input is largest
testClassify(t: ref T)
{
	nn->seed(2);
	n := Net.new(array[] of {3, 12, 3}, Nn->Relu, Nn->Softmax);
	m := 60;
	x := array[3*m] of real;
	y := array[3*m] of {* => 0.0};
	for(s := 0; s < m; s++){
		best := 0;
		for(i := 0; i < 3; i++){
			x[s*3+i] = math->sin(real (s*3+i)*1.7);
			if(x[s*3+i] > x[s*3+best])
				best = i;
		}
		y[s*3+best] = 1.0;
	}
	for(i := 0; i < 1500; i++)
		n.train(x, y, m, 0.01);
	o := n.run(x, m);
	right := 0;
	for(s = 0; s < m; s++){
		best := 0;
		sum := 0.0;
		for(i = 0; i < 3; i++){
			sum += o[s*3+i];
			if(o[s*3+i] > o[s*3+best])
				best = i;
		}
		if(math->fabs(sum - 1.0) > 1e-9)
			t.error(sys->sprint("example %d: probabilities sum to %g", s, sum));
		if(y[s*3+best] == 1.0)
			right++;
	}
	t.assert(right >= 57, sys->sprint("%d of %d classified", right, m));
}

testFile(t: ref T)
{
	nn->seed(5);
	n := Net.new(array[] of {3, 4, 2}, Nn->Relu, Nn->Tanh);
	file := "/tmp/nn_test." + string sys->pctl(0, nil);
	e := n.write(file);
	t.assertnil(e, "write");
	(r, re) := Net.read(file);
	t.assertnil(re, "read");
	if(r == nil)
		t.fatal("no net read");
	t.asserteq(len r.layers, 2, "layers");
	t.asserteq(r.layers[0].act, Nn->Relu, "hidden act");
	t.asserteq(r.layers[1].act, Nn->Tanh, "out act");
	t.assert(samenet(n, r), "weights read back bit for bit");

	c := convnet();
	t.assertnil(c.write(file), "write a net with convolutions");
	(cr, ce) := Net.read(file);
	t.assertnil(ce, "read it");
	if(cr == nil)
		t.fatal("no net read");
	t.asserteq(len cr.layers, 5, "its layers");
	t.asserteq(cr.layers[1].kw, 2, "a window");
	t.asserteq(cr.layers[2].kind, Nn->Pool, "the tiles");
	t.assert(samenet(c, cr), "its weights read back bit for bit");
	cx := array[60] of {* => 0.25};
	t.assert(c.run(cx, 1)[1] == cr.run(cx, 1)[1], "and the same outputs");

	bad := array[] of {
		"",
		"nn 2\ninputs 2\ndense 1 linear\nw\n1 2\nb\n0\n",
		"nn 1\ninputs 2\n",
		"nn 1\ninputs 0\ndense 1 linear\nw\n1 2\nb\n0\n",
		"nn 1\ninputs -2\ndense 1 linear\nw\n1 2\nb\n0\n",
		"nn 1\ninputs 2\ndense 0 linear\n",
		"nn 1\ninputs 2\ndense 1 wavy\nw\n1 2\nb\n0\n",
		"nn 1\ninputs 2\ndense 1 linear\nw\n1\nb\n0\n",
		"nn 1\ninputs 2\ndense 1 linear\nw\n1 2 3\nb\n0\n",
		"nn 1\ninputs 2\ndense 1 linear\nw\n1 x\nb\n0\n",
		"nn 1\ninputs 2\ndense 1 linear\nw\n1 2\n",
		"nn 1\ninputs 60000\ndense 60000 linear\n",
		"nn 1\ninputs 2\ndense 1 linear\nw\n1 1e999\nb\n0\n",
		"nn 1\ninputs 2\nwarp 1 linear\n",
		"nn 1\ninputs 9\nconv 3 3 1 4 4 1 linear\n",
		"nn 1\ninputs 8\nconv 3 3 1 2 2 1 linear\n",
		"nn 1\ninputs 9\nconv 3 3 1 2 2 1 softmax\n",
		"nn 1\ninputs 9\nconv 3 3 1 2 2 linear\n",
		"nn 1\ninputs 9\npool 3 3 1 2 2\n",
		"nn 1\ninputs 9\npool 3 3 1 0 3\n",
		"nn 1\ninputs 4\nconv 65537 65537 1 1 1 1 linear\n",
		"nn 1\ninputs 4\ndense 99999999999 linear\n",
		"nn 1\ninputs 131072\nconv 65536 32769 2 65536 32769 1 linear\n",
		"nn 1\ninputs 131072\npool 65536 32769 2 65536 32769\n",
	};
	for(i := 0; i < len bad; i++){
		fd := sys->create(file, Sys->OWRITE, 8r664);
		b := array of byte bad[i];
		sys->write(fd, b, len b);
		fd = nil;
		(x, xe) := Net.read(file);
		t.assert(x == nil && xe != nil, sys->sprint("bad file %d refused", i));
	}
	sys->remove(file);
	(x, xe) := Net.read(file);
	t.assert(x == nil && xe != nil, "a missing file is an error");
}

samenet(a, b: ref Net): int
{
	if(len a.layers != len b.layers)
		return 0;
	for(l := 0; l < len a.layers; l++){
		x := a.layers[l];
		y := b.layers[l];
		if(x.kind != y.kind || x.act != y.act || len x.wt != len y.wt || len x.b != len y.b)
			return 0;
		for(i := 0; i < len x.wt; i++)
			if(x.wt[i] != y.wt[i])
				return 0;
		for(i = 0; i < len x.b; i++)
			if(x.b[i] != y.b[i])
				return 0;
	}
	return 1;
}

# Examples from files as nn(1) has them, and a pass through them
testExamples(t: ref T)
{
	file := "/tmp/nn_test.ex." + string sys->pctl(0, nil);
	fd := sys->create(file, Sys->OWRITE, 8r644);
	if(fd == nil)
		t.fatal(sys->sprint("cannot create %s: %r", file));
	sys->fprint(fd, "# a comment\n0 0 0 # first one\n\n0 1 1\n1 0 1 #third\n1 1 0\n");
	fd = nil;
	(ex, e) := Examples.read(file :: nil, 2, 1);
	if(ex == nil)
		t.fatal("examples not read: " + e);
	t.asserteq(ex.n, 4, "four examples; comments and empty lines none");
	t.assert(ex.x[2] == 0.0 && ex.x[3] == 1.0 && ex.y[1] == 1.0, "the second's inputs and output");
	t.assertseq(ex.names[0], "first one", "a name, its blanks kept");
	t.assertseq(ex.names[1], "", "no name");
	t.assertseq(ex.names[2], "third", "a name close to its #");
	(two, nil) := Examples.read(file :: file :: nil, 2, 1);
	t.assert(two != nil && two.n == 8, "two files, one after the other");

	(nil, e) = Examples.read(file :: nil, 3, 1);
	t.assert(e != nil && len e > len file && e[0:len file] == file, "a line of the wrong length refused, the file named: " + e);
	(nil, e) = Examples.read("/tmp/nonesuch.nn_test" :: nil, 2, 1);
	t.assert(e != nil, "a file that is not there refused");
	fd = sys->create(file, Sys->OWRITE, 8r644);
	sys->fprint(fd, "0 x 0\n");
	fd = nil;
	(nil, e) = Examples.read(file :: nil, 2, 1);
	t.assert(e != nil, "a word that is no number refused: " + e);
	fd = sys->create(file, Sys->OWRITE, 8r644);
	sys->fprint(fd, "# nothing\n");
	fd = nil;
	(nil, e) = Examples.read(file :: nil, 2, 1);
	t.assertseq(e, "no examples", "a file of none refused");
	sys->remove(file);

	# passes learn exclusive or; the same seed, the same losses
	nn->seed(3);
	a := Net.new(array[] of {2, 8, 1}, Nn->Tanh, Nn->Sigmoid);
	first := a.pass(ex, 4, 0.05);
	last := first;
	for(i := 0; i < 600; i++)
		last = a.pass(ex, 4, 0.05);
	t.assert(last < first/10.0, sys->sprint("passes learn: %g to %g", first, last));
	nn->seed(3);
	b := Net.new(array[] of {2, 8, 1}, Nn->Tanh, Nn->Sigmoid);
	for(i = 0; i < 4; i++)
		ex.order[i] = i;
	t.assert(b.pass(ex, 4, 0.05) == first, "the same seed, the same first pass");
	{
		wide := Net.new(array[] of {3, 1}, Nn->Tanh, Nn->Linear);
		wide.pass(ex, 4, 0.05);
		t.error("examples of another shape taken");
	} exception x {
	"nn:*" =>
		t.log("refused: " + x);
	}
}

testBlend(t: ref T)
{
	nn->seed(1);
	a := Net.new(array[] of {2, 3, 1}, Nn->Tanh, Nn->Linear);
	b := Net.new(array[] of {2, 3, 1}, Nn->Tanh, Nn->Linear);
	w0 := a.layers[0].wt[0];
	a.blend(b, 0.25);
	t.assert(math->fabs(a.layers[0].wt[0] - (0.75*w0 + 0.25*b.layers[0].wt[0])) < 1e-12, "a quarter of the way");
	a.blend(b, 1.0);
	t.assert(math->fabs(a.layers[1].wt[2] - b.layers[1].wt[2]) < 1e-12, "all the way");
}

testRefuse(t: ref T)
{
	n := Net.new(array[] of {2, 1}, Nn->Tanh, Nn->Linear);
	ok := 0;
	{
		n.run(array[3] of {* => 0.0}, 2);
	} exception {
	"nn:*" =>
		ok = 1;
	}
	t.assert(ok, "fewer inputs than examples refused");
	ok = 0;
	{
		n.train(array[4] of {* => 0.0}, array[1] of {* => 0.0}, 2, 0.001);
	} exception {
	"nn:*" =>
		ok = 1;
	}
	t.assert(ok, "fewer targets than examples refused");
	ok = 0;
	{
		Net.new(array[] of {2}, Nn->Tanh, Nn->Linear);
	} exception {
	"nn:*" =>
		ok = 1;
	}
	t.assert(ok, "a net of one layer refused");
	ok = 0;
	{
		e := Net.empty(10);
		e.conv(3, 3, 1, 2, 2, 1, Nn->Relu);
	} exception {
	"nn:*" =>
		ok = 1;
	}
	t.assert(ok, "a grid that is not what came before refused");
	ok = 0;
	{
		e := Net.empty(12);
		e.pool(3, 4, 1, 2, 2);
	} exception {
	"nn:*" =>
		ok = 1;
	}
	t.assert(ok, "tiles that do not cover the grid refused");
	ok = 0;
	{
		e := Net.empty(4);
		e.dense(3, Nn->Softmax);
		e.dense(1, Nn->Linear);
	} exception {
	"nn:*" =>
		ok = 1;
	}
	t.assert(ok, "a layer after softmax refused");
	# 65536 by 32769 cells is past an int: the product was negative, so
	# not too large, and twice it is 131072, which the inputs then were
	ok = 0;
	{
		e := Net.empty(131072);
		e.conv(65536, 32769, 2, 65536, 32769, 1, Nn->Linear);
	} exception {
	"nn:*" =>
		ok = 1;
	}
	t.assert(ok, "a grid whose cells are past an int refused (conv)");
	ok = 0;
	{
		e := Net.empty(131072);
		e.pool(65536, 32769, 2, 65536, 32769);
	} exception {
	"nn:*" =>
		ok = 1;
	}
	t.assert(ok, "a grid whose cells are past an int refused (pool)");
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	math = load Math Math->PATH;
	testing = load Testing Testing->PATH;
	nn = load Nn Nn->PATH;

	if(testing == nil){
		sys->fprint(sys->fildes(2), "cannot load testing module: %r\n");
		raise "fail:cannot load testing";
	}
	if(nn == nil){
		sys->fprint(sys->fildes(2), "cannot load %s: %r\n", Nn->PATH);
		raise "fail:cannot load nn";
	}

	testing->init();
	nn->init();

	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);

	run("Seed", testSeed);
	run("Forward", testForward);
	run("GradTanh", testGradTanh);
	run("GradSigmoid", testGradSigmoid);
	run("GradSoftmax", testGradSoftmax);
	run("GradRelu", testGradRelu);
	run("GradConv", testGradConv);
	run("ConvForward", testConvForward);
	run("ConvLearn", testConvLearn);
	run("Xor", testXor);
	run("Classify", testClassify);
	run("File", testFile);
	run("Examples", testExamples);
	run("Blend", testBlend);
	run("Refuse", testRefuse);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
