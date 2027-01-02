implement Gmake IMPL;

include "sys.m";
#2 include "relink.m";
include "gmake.m";

all: list of ref Item;
#2	oldItem: array of ref Item;

init()
{
	all = nil;
}

new(id: int, next: ref Item): ref Item
{
	i := ref Item;
	i.id = id;
	i.next = next;
#2	i.name = "new";
#2	i.n = -id;
	all = i :: all;
	return i;
}
#2 
#2 named(i: ref Item): string
#2 {
#2	return i.name;
#2 }
#2 
#2 relinked()
#2 {
#2	for(i := 0; i < len oldItem; i++){
#2		oldItem[i].name = "was " + string oldItem[i].id;
#2		oldItem[i].n = oldItem[i].id*10;
#2	}
#2 }
