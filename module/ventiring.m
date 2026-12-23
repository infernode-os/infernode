# The keys sealed venti archives are under (venti(2), ventikeys(8)): a
# file of them, each wrapped under one secret factotum holds.  Include
# venti.m first.
Ventiring: module
{
	PATH:	con "/dis/lib/ventiring.dis";

	Day:	con big 86400;
	Maxdays:	con 36525;	# a hundred years

	# a rule: a new key each period days, each kept keep days after its
	# last use
	Class: adt {
		name:	string;
		period, keep:	int;
	};

	# a key, or the record that there was one (destroyed not 0)
	Key: adt {
		id:	string;	# as Venti->Sealkey.idtext gives it
		class:	string;
		from, till:	big;	# written with between these
		until:	big;	# kept until
		destroyed:	big;
		wrapped:	array of byte;
	};

	# what must not be destroyed: every key of a class, or one key
	Hold: adt {
		matter:	string;
		target:	string;
		when:	big;
	};

	Ring: adt {
		path:	string;
		id:	string;
		secret:	array of byte;
		saved:	big;
		classes:	list of ref Class;
		keys:	list of ref Key;	# oldest first
		holds:	list of ref Hold;
		lock:	ref Sys->FD;

		# the matters holding a key
		held:	fn(r: self ref Ring, k: ref Key): list of string;
		addkey:	fn(r: self ref Ring, class: string): (ref Key, string);
		destroy:	fn(r: self ref Ring, k: ref Key): string;
		# every key, those destroyed too (as Sealkey.lost)
		sealkeys:	fn(r: self ref Ring): (list of ref Venti->Sealkey, string);
		commit:	fn(r: self ref Ring): string;
		abandon:	fn(r: self ref Ring);
	};

	init:	fn(): string;
	# the ring's file: $ventikeys, nil if it is not set
	defpath:	fn(): string;
	# a new ring, its secret given to factotum
	create:	fn(path: string): (ref Ring, string);
	# recovery text, and back: the secret of a ring, checked and given
	# to factotum
	recovery:	fn(r: ref Ring): string;
	recover:	fn(path, text: string): string;
	# to read; and to change, held until commit or abandon
	open:	fn(path: string): (ref Ring, string);
	change:	fn(path: string): (ref Ring, string);

	# what an archiver needs: the key a class is written with now, made
	# if its period has ended; and every key, to read with
	writekey:	fn(path, class: string): (ref Venti->Sealkey, string);
	readkeys:	fn(path: string): (list of ref Venti->Sealkey, string);

	now:	fn(): big;
	date:	fn(t: big): string;	# yyyy-mm-dd, UTC, past 2038 too
};
