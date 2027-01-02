# The keys sealed venti archives are under (venti(2), ventikeys(8)): a
# file of them, each sealed to the ring's public key.  The private one
# opens with a person's secret, which keyslot(2)'s slots give; the machine
# has a secret of its own, in factotum, that opens the current keys alone.
# Include venti.m and keyslot.m first.
Ventiring: module
{
	PATH:	con "/dis/lib/ventiring.dis";

	Day:	con big 86400;
	Maxdays:	con 36525;	# a hundred years

	# a rule: a new key each period days, each kept keep days after its
	# last use.  With a period of 0 each archive has a key of its own,
	# which the machine never keeps.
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
		sealed:	string;	# to the public key, in hexadecimal
		local:	string;	# under the machine's secret; nil once its period has ended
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
		gen:	int;		# of the machine's secret
		machine:	array of byte;	# the machine's secret
		secret:	array of byte;	# a person's, nil unless it is unlocked
		saved:	big;
		pk:	array of byte;
		private:	string;	# the private key, under the person's secret
		sealedm:	string;	# the machine's secret, sealed to pk
		slots:	list of ref Keyslot->Slot;
		classes:	list of ref Class;
		keys:	list of ref Key;	# oldest first
		holds:	list of ref Hold;
		lock:	ref Sys->FD;
		dropped:	int;	# a local key was destroyed

		# the matters holding a key
		held:	fn(r: self ref Ring, k: ref Key): list of string;
		addkey:	fn(r: self ref Ring, class: string): (ref Key, ref Venti->Sealkey, string);
		destroy:	fn(r: self ref Ring, k: ref Key): string;
		# every key; those destroyed, and those a person is needed
		# for, as Sealkey.lost
		sealkeys:	fn(r: self ref Ring): (list of ref Venti->Sealkey, string);
		commit:	fn(r: self ref Ring): string;
		abandon:	fn(r: self ref Ring);
	};

	init:	fn(): string;
	# the ring's file: $ventikeys, nil if it is not set
	defpath:	fn(): string;
	# a new ring, unlocked, the machine's secret given to factotum; and
	# the text of its two recovery keys
	create:	fn(path: string): (ref Ring, list of string, string);
	# a ring's id and slots, without its secret: what they say is
	# checked only once one of them has opened it
	slots:	fn(path: string): (string, list of ref Keyslot->Slot, string);
	# the secret a slot gave, checked to be the ring's: the machine's own
	# is given to factotum again if it was not there, and this one held
	# there, never saved, until lock of the same tag (any, if nil)
	unlock:	fn(path: string, secret: array of byte, tag: string): string;
	hold:	fn(r: ref Ring, tag: string): string;
	lock:	fn(id, tag: string);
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
