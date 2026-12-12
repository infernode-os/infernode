implement NnLoss;

#
# nn-loss - Matrix service: how far a network is from each example
#
# service nn-loss <mount> net=<file> in=<file> [each=1] [every=<seconds>]
#
# A thin face on nn(2).  net= and in= name files under the mount: a
# network (nn(6)) and examples as nn(1) has them.  When both are there,
# and again whenever either changes, it writes in its output directory
# loss, a line for each example as nn/loss prints it (the loss, or
# with each=1 each output's squared error, then "# name" where the
# example has one), and status: the examples, their mean loss and the
# greatest, with the name of the example that has it.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "matrix.m";

include "nn.m";
	nn: Nn;
	Net, Examples: import nn;

NnLoss: module
{
	init:	fn(mount: string, outdir: string): string;
	run:	fn();
	shutdown:	fn();
};

netfile, infile, out: string;
each := 0;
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
	net := "";
	in := "";
	for(pl := params(outdir); pl != nil; pl = tl pl){
		(k, v) := hd pl;
		case k {
		"net" =>	net = v;
		"in" =>	in = v;
		"each" =>	each = int v;
		"every" =>	every = int v;
		* =>
			return "unknown parameter " + k;
		}
	}
	if(net == "" || net[0] == '/' || in == "" || in[0] == '/')
		return "net=file and in=file needed, names under the mount";
	if(every < 1)
		return "every is a second at least";
	netfile = mount + "/" + net;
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
	put("status", "waiting for " + netfile + " and " + infile + "\n");
	while(running){
		a := stamp(netfile);
		b := stamp(infile);
		if(a != "" && b != "" && a + "|" + b != last){
			last = a + "|" + b;
			{
				judge();
			} exception e {
			"nn:*" or "out of memory*" =>
				put("status", "error: " + e + "\n");
			}
		}
		for(i := 0; i < every*4 && running; i++)
			sys->sleep(250);
	}
}

judge()
{
	(net, err) := Net.read(netfile);
	if(net == nil){
		put("status", "error: " + err + "\n");
		return;
	}
	nin := net.nin();
	nout := net.nout();
	ex: ref Examples;
	(ex, err) = Examples.read(infile :: nil, nin, nout);
	if(ex == nil){
		put("status", "error: " + err + "\n");
		return;
	}
	fd := sys->create(out + "/loss.new", Sys->OWRITE, 8r644);
	if(fd == nil){
		put("status", sys->sprint("error: %s/loss.new: %r\n", out));
		return;
	}
	sum := 0.0;
	worst := -1.0;
	wname := "";
	text := "";
	for(i := 0; i < ex.n && running; i++){
		x := ex.x[i*nin:(i+1)*nin];
		y := ex.y[i*nout:(i+1)*nout];
		l := net.loss(x, y, 1);
		sum += l;
		if(l > worst){
			worst = l;
			wname = ex.names[i];
		}
		if(each){
			p := net.run(x, 1);
			for(j := 0; j < nout; j++){
				d := p[j] - y[j];
				text += sys->sprint("%g ", d*d);
			}
		}else
			text += sys->sprint("%g ", l);
		if(ex.names[i] != "")
			text += "# " + ex.names[i];
		text += "\n";
		if(len text > 8192){
			sys->fprint(fd, "%s", text);
			text = "";
		}
	}
	sys->fprint(fd, "%s", text);
	fd = nil;
	if(!running)
		return;
	# the new losses in the old ones' place, whole
	sys->remove(out + "/loss");
	d := sys->nulldir;
	d.name = "loss";
	if(sys->wstat(out + "/loss.new", d) < 0){
		put("status", sys->sprint("error: %s/loss: %r\n", out));
		return;
	}
	put("status", sys->sprint("judged %d examples mean %g greatest %g %s\n", ex.n, sum / real ex.n, worst, wname));
}

shutdown()
{
	running = 0;
}
