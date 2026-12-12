#
# nn - small neural networks, made, run and trained in Limbo: layers
# of units each joined to all of the layer before, and layers that
# look at a grid through a small window with the same weights
# everywhere (convolutions), trained by gradient descent (Adam) on
# batches of examples.  Arithmetic only: no files but read and write,
# no processes.  Math's gemm does the products.
#
# A batch of m examples is one array, example after example: example
# s of a batch x for a net with nin inputs is x[s*nin:(s+1)*nin].
# A grid of h rows, w columns and c values to a cell is h*w*c values,
# row after row, a cell's values together: the value k of the cell in
# row y, column x is at (y*w + x)*c + k.
#
Nn: module
{
	PATH:	con "/dis/lib/nn.dis";

	# what a layer does to its sums
	Linear, Tanh, Relu, Sigmoid, Softmax: con iota;

	# kinds of layer
	Dense, Conv, Pool: con iota;

	init:	fn();
	# the generator weights are first drawn from; the same seed, the
	# same net
	seed:	fn(s: int);
	actname:	fn(act: int): string;
	actnum:	fn(name: string): int;		# -1 if it names none

	Layer: adt {
		kind:	int;
		act:	int;
		nin, nout:	int;	# values in and out, to an example
		h, w, c:	int;	# Conv, Pool: the grid in
		kh, kw:	int;	# the window
		oc:	int;	# Conv: values to a cell out
		# Dense: wt[i + nout*j] is the weight to unit i from input j.
		# Conv: wt[f + oc*((dy*kw + dx)*c + k)] is filter f's weight
		# for value k of the window's cell dy down and dx across.
		wt:	array of real;
		b:	array of real;	# nout of them, or oc

		# Adam's two averages of each gradient
		mw, vw, mb, vb:	array of real;
	};

	# The numbers of a line of text, blank separated, into a (those
	# that fit); a # ends them, and what follows it, less the blanks
	# about it, is the line's name.  How many numbers the line has,
	# or -1 if a word of it is no number; and the name.
	numbers:	fn(s: string, a: array of real): (int, string);

	# Examples as nn(1) has them in a file: lines of numbers, a net's
	# inputs then the outputs wanted, and after a # the example's
	# name.  Example i's inputs are x[i*nin:(i+1)*nin], its outputs
	# y[i*nout:(i+1)*nout].
	Examples: adt {
		n:	int;
		nin, nout:	int;
		x, y:	array of real;
		names:	array of string;	# "" for one with none
		order:	array of int;		# the order of the last pass

		# all the examples of the files; nil and why ("file:line: ...")
		# if a line is not nin+nout numbers, a file cannot be read, or
		# there are none
		read:	fn(files: list of string, nin, nout: int): (ref Examples, string);
	};

	Net: adt {
		inputs:	int;
		layers:	array of ref Layer;
		t:	int;		# Adam's steps so far

		# a net of dense layers of these sizes (two at least, the
		# inputs' first), hidden layers doing hidden and the last
		# doing out
		new:	fn(sizes: array of int, hidden, out: int): ref Net;

		# or a net of no layers yet, and layers added to it, each
		# taking the outputs of the one before.  Each raises "nn: ..."
		# if it does not fit.
		empty:	fn(inputs: int): ref Net;
		# units each joined to every value before
		dense:	fn(n: self ref Net, units, act: int);
		# what comes before, as a grid h by w of c values, seen
		# through a window kh by kw at each place it fits: a grid
		# h-kh+1 by w-kw+1 of filters values
		conv:	fn(n: self ref Net, h, w, c, kh, kw, filters, act: int);
		# the grid cut into tiles kh by kw, each cell out the mean
		# of a tile: a grid h/kh by w/kw of c values
		pool:	fn(n: self ref Net, h, w, c, kh, kw: int);

		copy:	fn(n: self ref Net): ref Net;
		nin:	fn(n: self ref Net): int;
		nout:	fn(n: self ref Net): int;
		nweights:	fn(n: self ref Net): int;

		# the outputs for m examples
		run:	fn(n: self ref Net, x: array of real, m: int): array of real;

		# one step towards the targets y for the m examples x, at
		# this rate (0.001 is usual); the loss before the step.  The
		# loss is the mean squared error, or for a Softmax output the
		# cross entropy, y then being probabilities.
		train:	fn(n: self ref Net, x, y: array of real, m: int, rate: real): real;
		# the loss alone
		loss:	fn(n: self ref Net, x, y: array of real, m: int): real;
		# once through the examples in a new order (seed's generator
		# gives it), batch of them to a step of train; the mean of
		# the steps' losses.  Examples left over from the last whole
		# batch wait for another pass's order.
		pass:	fn(n: self ref Net, ex: ref Examples, batch: int, rate: real): real;

		# towards another net of the same shape: w = (1-k)*w + k*o.w
		blend:	fn(n: self ref Net, o: ref Net, k: real);

		# as text, nn(6); Adam's averages are not kept
		write:	fn(n: self ref Net, file: string): string;
		read:	fn(file: string): (ref Net, string);
	};
};
