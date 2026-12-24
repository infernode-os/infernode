# A secret wrapped once for each thing that may open it: keyslot(2).
Keyslot: module
{
	PATH:	con "/dis/lib/keyslot.dis";

	Secretsize:	con 32;		# of the secret, and of a recovery key
	Least:	con 2;		# slots a secret should have: one lost must not lose it
	Passmin:	con 8;		# characters of a password, at least
	Passiter:	con 200000;	# iterations for a new password slot

	Slot: adt {
		name:	string;
		kind:	string;		# "device", "recovery" or "password"
		made:	big;		# seconds since 1970
		pin:	int;		# the device is to be given a PIN
		dir:	string;		# whose derive is asked, as /mnt/2fa (device)
		cred:	string;		# the credential there (device); the iterations (password)
		salt:	array of byte;	# what derive is given; the password's salt
		part:	array of byte;	# what it is not given: kept with the slot
		wrapped:	array of byte;

		# one line, with no newline, and back
		text:	fn(s: self ref Slot): string;
		parse:	fn(line: string): ref Slot;
	};

	init:	fn(): string;

	# new slots for a volume's secret.  device enrols a credential with
	# the device whose files are in dir; recovery makes a key to be
	# written down, given as text.  ms is how long a device may take.
	device:	fn(vol, name, dir: string, secret: array of byte, pin: string, ms: int): (ref Slot, string);
	recovery:	fn(vol, name: string, secret: array of byte): (ref Slot, string, string);
	# a password's slot: PBKDF2-HMAC-SHA-384, Passiter iterations.  A
	# password is the weakest of the three: what opens the slot is as
	# strong as it is, and it can be guessed at by whoever has the slot.
	password:	fn(vol, name, pass: string, secret: array of byte): (ref Slot, string);

	# the secret, by the device (pin nil if it takes none) or by the
	# recovery key's text; nil and why
	open:	fn(s: ref Slot, vol, pin: string, ms: int): (array of byte, string);
	recover:	fn(s: ref Slot, vol, text: string): (array of byte, string);
	passopen:	fn(s: ref Slot, vol, pass: string): (array of byte, string);

	# d sealed to an ML-KEM-1024 public key (Keyring's), by whoever has
	# that alone, and opened with the private one; what says what it is,
	# and it opens as nothing else
	seal:	fn(pk: array of byte, what: string, d: array of byte): (array of byte, string);
	unseal:	fn(sk: array of byte, what: string, c: array of byte): (array of byte, string);

	# HKDF-SHA-384 (RFC 5869), n at most 48
	hkdf:	fn(salt, ikm: array of byte, info: string, n: int): array of byte;
	clear:	fn(d: array of byte);
};
