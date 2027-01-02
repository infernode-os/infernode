# tests/relink/gmake.b's: what gmake makes, and guse has refs to (tests/host/relink_grow_test.sh)
Item: adt {
	id:	int;
	next:	cyclic ref Item;
#2	name:	string;
#2	n:	int;
};

Gmake: module
{
	init:	fn();
	new:	fn(id: int, next: ref Item): ref Item;
#2	named:	fn(i: ref Item): string;
};
