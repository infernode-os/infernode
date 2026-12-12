#
# What the AES-GCM cipher suites of TLS (tlssuite.m) have in common:
# a record sealed and opened with Keyring's AES-GCM (the key's length
# says which AES), and the count of records RFC 8446 allows a key.
#

Tlsgcm: module {

	PATH: con "/dis/lib/crypt/tlsgcm.dis";

	init:	fn(): string;		# nil, or why it cannot be used

	TAGLEN:		con 16;

	# Records under one key in TLS 1.3.  RFC 8446 5.5: with AES-GCM
	# 2^24.5 full records keep the margin its analysis wants, and
	# "implementations SHOULD do a key update before reaching these
	# limits".  At KEYSOFT a writer changes its key and a reader
	# asks its peer to; at KEYHARD a reader that has been sent that
	# many under one key stops.
	KEYSOFT:	con big (1<<23);
	KEYHARD:	con big 23000000;

	# The ciphertext of plaintext and its tag, in one array.  A key
	# that is not 16, 24 or 32 bytes, or an empty nonce, is Keyring's
	# exception, here as it was when tls.b called Keyring itself.
	seal:	fn(key, nonce, aad, plaintext: array of byte): array of byte;
	# The plaintext of what seal gave; nil if it is too short to
	# hold a tag, or the tag is wrong.
	open:	fn(key, nonce, aad, ciphertext: array of byte): array of byte;
};
