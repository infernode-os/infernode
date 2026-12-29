implement Dbmkeys;

include "sys.m";
	sys: Sys;

include "draw.m";

include "dbm.m";
	dbm: Dbm;
	Datum, Dbf: import dbm;

Dbmkeys: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	dbm = load Dbm Dbm->PATH;

	dbm->init();

	if(len args != 2){
		sys->fprint(sys->fildes(2), "usage: dbm/keys database\n");
		raise "fail:usage";
	}
	args = tl args;
	{
		keysdb(args);
	}exception e{
	"dbm:*" =>
		sys->fprint(sys->fildes(2), "dbm/keys: %s: %s\n", hd args, e);
		raise "fail:dbm";
	}
}

keysdb(args: list of string)
{
	db := Dbf.open(hd args, Sys->OREAD);
	if(db == nil){
		sys->fprint(sys->fildes(2), "dbm/keys: %s: %r\n", hd args);
		raise "fail:open";
	}
	for(key := db.firstkey(); key != nil; key = db.nextkey(key))
		if(sys->print("%s\n", string key) < 0){
			sys->fprint(sys->fildes(2), "dbm/keys: write error: %r\n");
			raise "fail:write error";
		}
}
