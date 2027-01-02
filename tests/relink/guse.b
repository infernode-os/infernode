implement Guse;

include "sys.m";
	sys: Sys;
include "gmake.m";
	gmake: Gmake;

Guse: module
{
	init:	fn(path: string): string;
	add:	fn(id: int);
	show:	fn(): string;
};

mine: ref Item;		# none is made here
tab: array of ref Item;

init(path: string): string
{
	sys = load Sys Sys->PATH;
	gmake = load Gmake path;
	if(gmake == nil)
		return sys->sprint("%r");
	gmake->init();
	tab = array[4] of ref Item;
	return nil;
}

add(id: int)
{
	mine = gmake->new(id, mine);
	tab[id%4] = mine;
}

show(): string
{
	s := "";
	for(i := mine; i != nil; i = i.next){
		s += string i.id;
#2		s += "," + i.name + "," + string i.n + "," + gmake->named(tab[i.id%4]);
		s += " ";
	}
	return s;
}
