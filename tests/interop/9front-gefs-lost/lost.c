/*
 * lost dir seed cycles [maxfiles]: on a gefs, files made while many
 * others are removed must stay.  Files are made in dir/a and dir/z by
 * the thousand, and removed in order; a few in dir/m come and go
 * meanwhile, and after every step those that should be there must be.
 */
#include <u.h>
#include <libc.h>

enum { Nhot = 3 };
char *dir;
int there[Nhot];
vlong nops;

static void
mk(char *f)
{
	int fd;

	if((fd = create(f, OWRITE, 0664)) < 0)
		sysfatal("create %s after %lld operations: %r", f, nops);
	close(fd);
	nops++;
}

static void
rm(char *f)
{
	if(remove(f) < 0)
		sysfatal("remove %s after %lld operations: %r", f, nops);
	nops++;
}

static void
hot(char *what)
{
	char f[256];
	int i, bad;
	Dir d;

	i = nrand(Nhot);
	snprint(f, sizeof f, "%s/m/c%d", dir, i);
	if(there[i] && nrand(3) == 0)
		rm(f);
	else if(!there[i])
		mk(f);
	else{
		nulldir(&d);
		d.mtime = nrand(1<<30);
		if(dirwstat(f, &d) < 0){
			print("LOST: wstat %s after %lld operations, %s: %r\n", f, nops, what);
			exits("lost");
		}
		nops++;
		i = -1;
	}
	if(i >= 0)
		there[i] = !there[i];
	bad = 0;
	for(i = 0; i < Nhot; i++){
		snprint(f, sizeof f, "%s/m/c%d", dir, i);
		if((access(f, AEXIST) == 0) != there[i]){
			print("LOST: %s should %sbe there, after %lld operations, %s: %r\n", f, there[i]? "": "not ", nops, what);
			bad = 1;
		}
	}
	if(bad)
		exits("lost");
}

void
main(int argc, char **argv)
{
	char f[256], *d;
	int c, i, n, min, max, cycles;

	if(argc < 4)
		sysfatal("usage: lost dir seed cycles [maxfiles]");
	dir = argv[1];
	srand(atoi(argv[2]));
	cycles = atoi(argv[3]);
	max = argc > 4? atoi(argv[4]): 50000;
	min = 2*max/5;
	for(i = 0; i < 3; i++){
		snprint(f, sizeof f, "%s/%c", dir, "amz"[i]);
		close(create(f, OREAD, DMDIR|0775));
	}
	for(c = 0; c < cycles; c++){
		d = nrand(2)? "a": "z";
		n = min + nrand(max-min);
		for(i = 0; i < n; i++){
			snprint(f, sizeof f, "%s/%s/r%.8d", dir, d, i);
			mk(f);
			if(nrand(10) != 0)
				hot("filling");
		}
		for(i = 0; i < n; i++){
			snprint(f, sizeof f, "%s/%s/r%.8d", dir, d, i);
			rm(f);
			if(nrand(50) == 0)
				hot("emptying");
		}
		print("cycle %d: %d files in %s, %lld operations\n", c, n, d, nops);
	}
	print("KEPT: nothing lost in %lld operations\n", nops);
	exits(nil);
}
