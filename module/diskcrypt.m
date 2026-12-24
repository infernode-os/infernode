# An encrypted volume on a device, partition or file: diskcrypt(2),
# diskcrypt(4).  Include sys.m, keyring.m and keyslot.m first.
Diskcrypt: module
{
	PATH:	con "/dis/lib/diskcrypt.dis";

	Hdrsize:	con 65536;		# of each copy of the header
	Unit:	con 4096;		# a data unit of XTS
	Dataoff:	con 1024*1024;	# where the data begins
	Minsize:	con 4*1024*1024;	# the least a device may be
	Maxslots:	con 16;

	# What the device's header says.  Until a Vol is opened with the
	# secret it is whatever was written there by anybody.
	Header: adt {
		id:	string;		# the volume, 16 hexadecimal digits
		gen:	int;		# counts the header's changes
		unit:	int;
		dataoff:	big;
		datalen:	big;
		backup:	big;		# where the second copy is
		slots:	list of ref Keyslot->Slot;
		check:	string;
	};

	Vol: adt {
		dev:	string;
		fd:	ref Sys->FD;
		hdr:	ref Header;
		xts:	ref Keyring->AESXTSstate;
		rdonly:	int;

		# n bytes at off of the data, in clear; the count, or -1 and
		# the error string
		read:	fn(v: self ref Vol, buf: array of byte, n: int, off: big): int;
		write:	fn(v: self ref Vol, buf: array of byte, n: int, off: big): int;
		# the header again with these slots, both copies
		setslots:	fn(v: self ref Vol, secret: array of byte, slots: list of ref Keyslot->Slot): string;
	};

	init:	fn(): string;

	# A new volume on dev: its secret, and the text of its two recovery
	# keys.  A device that is not empty is refused unless force.
	create:	fn(dev: string, force: int): (ref Vol, array of byte, list of string, string);

	# the header's copies that can be read, the newer first
	# How a volume is to be opened: by a recovery key or a password, a
	# line read from the standard input, by a device's slot (the one
	# named, or any), or, with none of them and unless nokept, by the
	# key factotum keeps.
	How: adt {
		recov:	int;
		slot:	string;
		nokept:	int;
		wait:	int;	# seconds a device is given
		rdonly:	int;
		pass:	int;
	};
	# a line of the standard input, without its newline, read a byte at
	# a time so that what follows it is left
	secretline:	fn(): string;
	unlock:	fn(dev: string, how: ref How): (ref Vol, array of byte, string, string);
	headers:	fn(dev: string): (list of ref Header, string);

	# the volume, if secret is its secret
	open:	fn(dev: string, secret: array of byte, rdonly: int): (ref Vol, string);

	# the secret kept in factotum for a volume, so that it opens with
	# nobody there
	haskept:	fn(id: string): int;
	kept:	fn(id: string): array of byte;
	keep:	fn(id: string, secret: array of byte): string;
	forget:	fn(id: string): string;
};
