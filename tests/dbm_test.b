implement DbmTest;

#
# dbm(2): a value too large to replace another leaves the one there was;
# keys of one hash that no longer fit in a block are refused.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "testing.m";
	testing: Testing;
	T: import testing;
include "dbm.m";
	dbm: Dbm;
	Dbf, Datum: import dbm;

DbmTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/dbm_test.b";
FILE: con "/tmp/dbm_test";

passed := 0;
failed := 0;
skipped := 0;

run(name: string, testfn: ref fn(t: ref T))
{
	t := testing->newTsrc(name, SRCFILE);
	{
		testfn(t);
	}exception{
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

val(n, c: int): Datum
{
	return array[n] of {* => byte c};
}

replaceTooLarge(t: ref T)
{
	db := Dbf.create(FILE, 8r600);
	if(db == nil)
		t.fatal(sys->sprint("create: %r"));
	# both keys are in the one block there is
	t.asserteq(db.store(array of byte "a", val(100, 'a'), 0), 0, "store");
	t.assert(db.store(array of byte "a", val(600, 'z'), 1) < 0, "too large a value is refused");
	t.asserteq(db.store(array of byte "b", val(10, 'b'), 0), 0, "store");
	db = Dbf.open(FILE, Sys->OREAD);
	d := db.fetch(array of byte "a");
	t.assert(len d == 100 && int d[0] == 'a', "the old value is there");
}

# pieces that each bring the hash's state back to where it began:
# in any order, one hash
sameHash(t: ref T)
{
	p := array[] of {"uozq", "moep", "pzcr", "zejw", "wevn", "asyc"};
	db := Dbf.create(FILE, 8r600);
	if(db == nil)
		t.fatal(sys->sprint("create: %r"));
	n := 0;
	keys := array[36] of string;
	for(i := 0; i < len keys; i++){
		q := array[6] of string;
		q[0:] = p;
		(q[0], q[i%6]) = (q[i%6], q[0]);
		(q[1], q[1+i/6%5]) = (q[1+i/6%5], q[1]);
		if(i >= 30)
			(q[4], q[5]) = (q[5], q[4]);
		keys[i] = q[0]+q[1]+q[2]+q[3]+q[4]+q[5];
	}
	other := db.store(array of byte "other", array of byte "v", 0);
	t.asserteq(other, 0, "store");
	refused := 0;
	for(i = 0; i < len keys; i++)
		case db.store(array of byte keys[i], val(20, 'a'), 0) {
		0 =>	n++;
		1 =>	;
		* =>	refused++;
		}
	t.assert(refused > 0, "what does not fit is refused");
	t.assert(n > 5, "what fits is stored");
	m := 0;
	for(k := db.firstkey(); k != nil; k = db.nextkey(k))
		m++;
	t.asserteq(m, n+1, "what was stored is there");
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	dbm = load Dbm Dbm->PATH;
	if(testing == nil || dbm == nil){
		sys->fprint(sys->fildes(2), "cannot load modules: %r\n");
		raise "fail:cannot load";
	}
	testing->init();
	dbm->init();
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);
	run("ReplaceTooLarge", replaceTooLarge);
	run("SameHash", sameHash);
	sys->remove(FILE+".pag");
	sys->remove(FILE+".dir");
	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
