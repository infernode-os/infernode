implement NnFit;

#
# nn-fit - Matrix service: fit a network to a file of examples
#
# service nn-fit <mount> in=<file> layers=<n,n,...> [act=<name>]
#	[out=<name>] [epochs=<n>] [batch=<n>] [rate=<r>] [seed=<n>]
#	[every=<seconds>]
#
# A thin face on nn(2): Examples.read and Net.pass do the work.  The
# examples are the file in= names under the mount, as nn(1) has them.
# It fits when the file is first there and again whenever it changes,
# and writes in its output directory net.nn (nn(6)), loss (a line for
# each pass: its number and mean loss) and status (one line).
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "matrix.m";

include "nn.m";
	nn: Nn;
	Net, Examples: import nn;

NnFit: module
{
	init:	fn(mount: string, outdir: string): string;
	run:	fn();
	shutdown:	fn();
};

infile, out: string;
sizes: array of int;
act := Nn->Tanh;
outact := Nn->Linear;
epochs := 100;
batch := 32;
rate := 0.001;
seed := 1;
every := 5;
running: int;

init(mount: string, outdir: string): string
{
	sys = load Sys Sys->PATH;
	nn = load Nn Nn->PATH;
	if(nn == nil)
		return sys->sprint("cannot load %s: %r", Nn->PATH);
	nn->init();
	out = outdir;
	in := "";
	for(pl := params(outdir); pl != nil; pl = tl pl){
		(k, v) := hd pl;
		case k {
		"in" =>
			in = v;
		"layers" =>
			(n, l) := sys->tokenize(v, ",");
			if(n < 2)
				return "layers: the inputs and the outputs at least";
			sizes = array[n] of int;
			for(i := 0; l != nil; l = tl l){
				sizes[i] = int hd l;
				if(sizes[i] < 1)
					return "layers: " + hd l + " is no size";
				i++;
			}
		"act" =>
			act = nn->actnum(v);
			if(act < 0 || act == Nn->Softmax)
				return "act: " + v + " is none for hidden layers";
		"out" =>
			outact = nn->actnum(v);
			if(outact < 0)
				return "out: " + v + " is none";
		"epochs" =>
			epochs = int v;
		"batch" =>
			batch = int v;
		"rate" =>
			rate = real v;
		"seed" =>
			seed = int v;
		"every" =>
			every = int v;
		* =>
			return "unknown parameter " + k;
		}
	}
	if(in == "" || in[0] == '/')
		return "in=file needed, a name under the mount";
	if(sizes == nil)
		return "layers=n,n,... needed";
	if(epochs < 1 || batch < 1 || rate <= 0.0 || every < 1)
		return "epochs, batch, rate and every are more than nothing";
	infile = mount + "/" + in;
	running = 1;
	return nil;
}

# the words of outdir/params, each key=value
params(outdir: string): list of (string, string)
{
	fd := sys->open(outdir + "/params", Sys->OREAD);
	if(fd == nil)
		return nil;
	buf := array[8192] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return nil;
	(nil, words) := sys->tokenize(string buf[0:n], " \t\r\n");
	l: list of (string, string);
	for(; words != nil; words = tl words){
		w := hd words;
		for(i := 0; i < len w && w[i] != '='; i++)
			;
		if(i < len w)
			l = (w[0:i], w[i+1:]) :: l;
		else
			l = (w, "") :: l;
	}
	return l;
}

# what tells one state of a file from the next; "" if it is not there
stamp(file: string): string
{
	(ok, d) := sys->stat(file);
	if(ok < 0)
		return "";
	return sys->sprint("%d %d %bd", d.qid.vers, d.mtime, d.length);
}

put(name, s: string)
{
	fd := sys->create(out + "/" + name, Sys->OWRITE, 8r644);
	if(fd != nil)
		sys->fprint(fd, "%s", s);
}

run()
{
	last := "";
	put("status", "waiting for " + infile + "\n");
	while(running){
		s := stamp(infile);
		if(s != "" && s != last){
			last = s;
			{
				fit();
			} exception e {
			"nn:*" or "out of memory*" =>
				put("status", "error: " + e + "\n");
			}
		}
		for(i := 0; i < every*4 && running; i++)
			sys->sleep(250);
	}
}

fit()
{
	(ex, err) := Examples.read(infile :: nil, sizes[0], sizes[len sizes-1]);
	if(ex == nil){
		put("status", "error: " + err + "\n");
		return;
	}
	nn->seed(seed);
	net := Net.new(sizes, act, outact);
	losses := "";
	l := 0.0;
	for(e := 1; e <= epochs; e++){
		if(!running)
			return;
		l = net.pass(ex, batch, rate);
		losses += sys->sprint("%d %g\n", e, l);
		if(e % 10 == 0)
			put("status", sys->sprint("fitting pass %d of %d loss %g\n", e, epochs, l));
	}
	err = net.write(out + "/net.nn");
	if(err != nil){
		put("status", "error: " + err + "\n");
		return;
	}
	put("loss", losses);
	put("status", sys->sprint("fitted %d examples %d passes loss %g\n", ex.n, epochs, l));
}

shutdown()
{
	running = 0;
}
