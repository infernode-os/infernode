#
# gefs_tree.b -- gefs's tree against a model of it, for gefs_tree_test.sh,
# which puts this after gefs.b, whose init it takes the place of.
#
# Two long runs of keys are filled, and emptied again in order, as files
# are written and removed; between them lie a few keys that are made,
# changed and removed all the time. After each change those, and after
# the last one all, must be as the model has them.
#
#	gefs_tree disk seed nops
#	gefs_tree disk names	the check sees a directory's name lost
#
init(nil: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	daytime = load Daytime Daytime->PATH;
	styx = load Styx Styx->PATH;
	styx->init();
	argv = tl argv;
	if(hd tl argv == "names"){
		names(hd argv);
		return;
	}
	fuzz(hd argv, int hd tl argv, int hd tl tl argv);
}

seed: int;
rnd(n: int): int
{
	seed = seed*1103515245 + 12345;
	return ((seed>>8) & 16r7fffff) % n;
}

# keys: runs 0 and 2, long, which are filled and emptied; 1, a few between them
NRUN: con 60000;
NHOT: con 8;
NK: con 2*NRUN+NHOT;
val: array of int;
fkey(i: int): array of byte
{
	b := array[Keymax] of byte;
	if(i < NRUN) return b[0:packdkey(b, 0, len b, big 10, sys->sprint("r%.8d", i))];
	if(i < 2*NRUN) return b[0:packdkey(b, 0, len b, big 5000, sys->sprint("r%.8d", i))];
	return b[0:packdkey(b, 0, len b, big 1000, sys->sprint("c%d", i-2*NRUN))];
}
fmsg(i, op, v: int): Msg
{
	k := fkey(i);
	case op {
	Odelete or Oclobber => return Msg(op, k, array[0] of byte);
	Owstat => b := array[9] of byte; b[0] = byte Owsize; p64(b, 1, big v); return Msg(Owstat, k, b);
	}
	d := fillxdir(big i, "x", 0, 8r664, big v);
	b := array[Kvmax] of byte;
	return Msg(Oinsert, k, b[0:packdval(b, 0, len b, d)]);
}
verify(t: ref Tree, i: int, n: int, what: string)
{
	kv := btlookup(t, fkey(i)); got := -1;
	if(kv != nil) got = int kv2dir(*kv).length;
	if(got != val[i]){ sys->print("FUZZFAIL op %d %s key %d: have %d, want %d, ht %d\n", n, what, i, got, val[i], t.ht); raise "fail:fuzz"; }
}
fuzz(dev: string, sd, nops: int)
{
	seed = sd;
	initfs(8, 0, dev);
	reamfs(dev);
	initfs(8, 0, dev);
	loadfs(dev);
	flushinit();
	mnt := getmount("main"); mnt.cron = nil;
	val = array[NK] of {* => -1};
	maxht := 0; cycles := 0;
	pos := 0; end := 0; fill := 0; run := 0;
	for(n := 1; n <= nops; n++){
		m: list of Msg; ks: list of int;
		if(pos >= end){	# the next run: filled, or emptied
			fill = !fill; cycles++;
			if(fill){ run = rnd(2)*NRUN; pos = run; end = run + 2000 + rnd(NRUN-2000); } else pos = run;
		}
		if(fill) for(j := 0; j < 3 && pos < end; j++){ v := rnd(1000000); m = fmsg(pos, Oinsert, v) :: m; val[pos] = v; ks = pos++ :: ks; }
		else for(j = 0; j < 20 && pos < end; j++){ m = fmsg(pos, Oclobber, 0) :: m; val[pos] = -1; ks = pos++ :: ks; }
		upsert(mnt, l2a(m)); quiesce(); m = nil;
		if(rnd(3) == 0){
			i := 2*NRUN + rnd(NHOT); v := rnd(1000000);
			if(val[i] < 0){ m = fmsg(i, Oinsert, v) :: m; val[i] = v; }
			else if(rnd(3) == 0){ m = fmsg(i, Odelete, 0) :: m; val[i] = -1; }
			else { m = fmsg(i, Owstat, v) :: m; val[i] = v; }
			upsert(mnt, l2a(m)); quiesce();
		}
		fs.snap.dirty = 1;
		verify(mnt.root, hd ks, n, "just written");
		for(i := 2*NRUN; i < NK; i++) verify(mnt.root, i, n, "hot");
		if(mnt.root.ht > maxht) maxht = mnt.root.ht;
		if(n % 2000 == 0) syncfs();
	}
	for(i := 0; i < NK; i++) verify(mnt.root, i, n, "end");
	a := ref Amsg;
	a.op = AOsync;
	fs.snap.dirty = 1;
	runamsg(a);
	sys->print("FUZZOK seed %d ops %d cycles %d height %d\n", sd, nops, cycles, maxht);
}

names(dev: string)
{
	initfs(8, 0, dev);
	reamfs(dev);
	initfs(8, 0, dev);
	loadfs(dev);
	flushinit();
	mnt := getmount("main");
	mnt.cron = nil;
	x := dir2kv(big Qmainroot, fillxdir(big 1000, "d", Sys->QTDIR, Sys->DMDIR|8r775, big 0));
	k := array[Upksz] of byte;
	packsuper(k, 0, big 1000);
	upsert(mnt, array[] of {Msg(Oinsert, x.k, x.v), Msg(Oinsert, k, x.k)});
	quiesce();
	fs.snap.dirty = 1;
	syncfs();
	whole := checkfs();
	# its name alone, as the tree once lost it
	upsert(mnt, array[] of {Msg(Odelete, x.k, array[0] of byte)});
	quiesce();
	fs.snap.dirty = 1;
	syncfs();
	lost := checkfs();
	sys->print("NAMES whole %d lost %d\n", whole, lost);
}
