#
# A TLS cipher suite (tls(2)): one module for each, loaded by tls.b
# from DIR by whatever name it has there.  A suite is its id, the
# version of TLS it belongs to, its hash and its AEAD.  One whose
# file is not in the name space is not offered, accepted or chosen;
# and a version of TLS is spoken only where a suite of that version
# is there.
#

Tlssuite: module {

	DIR: con "/dis/lib/crypt/suite";

	init:	fn(): string;			# nil, or why it cannot be used
	id:	fn(): int;			# the TLS CipherSuite
	tls13:	fn(): int;			# a TLS 1.3 suite; else a TLS 1.2 one

	# A TLS 1.2 suite's key exchange: ECDHE, the server's share in a
	# ServerKeyExchange it signs (RFC 8422), or RSA, the secret
	# enciphered to the key in its certificate (RFC 5246 7.4.7.1).
	# 0 for a TLS 1.3 suite, whose key exchange is its group's
	# (tlsgroup.m).
	ECDHE, RSA: con iota + 1;
	kex:	fn(): int;

	# Its hash, by the length of the digest: of the transcript, and
	# under HMAC in the key schedule (TLS 1.3) or the PRF (TLS 1.2).
	SHA256:	con 32;
	SHA384:	con 48;
	hash:	fn(): int;

	# The AEAD's lengths: its key; the part of a nonce that comes
	# with the key (TLS 1.3's write_iv, RFC 8446 5.3; TLS 1.2's
	# fixed IV); the part a TLS 1.2 record carries before its
	# ciphertext (RFC 5246 6.2.3.3: AES-GCM's eight bytes, RFC
	# 5288), 0 if the whole nonce is the first part with the
	# record's number XORed in (every TLS 1.3 suite; RFC 7905);
	# and its tag.
	keylen:	fn(): int;
	ivlen:	fn(): int;
	explicitlen:	fn(): int;
	taglen:	fn(): int;

	# TLS 1.3 (RFC 8446 5.5): the records a key may seal before its
	# writer replaces it, and may open before its reader gives up,
	# having asked for another past the first count.  keyhard 0:
	# the AEAD has no count short of the sequence number's end, and
	# its reader asks for nothing.  Both 0 for a TLS 1.2 suite.
	keysoft:	fn(): big;
	keyhard:	fn(): big;

	# One record.  seal gives the ciphertext with its tag after it,
	# or nil; open the plaintext of such, or nil if the tag is not
	# the one for the key, nonce, associated data and ciphertext.
	# The nonce and the associated data are the caller's to form,
	# as its version of TLS has them.  tls.b gives a key of keylen
	# and a nonce of ivlen and explicitlen together; what a suite
	# does with any other is its own affair (Keyring's AEADs raise
	# an exception, which ends the connection).
	seal:	fn(key, nonce, aad, plaintext: array of byte): array of byte;
	open:	fn(key, nonce, aad, ciphertext: array of byte): array of byte;

	# CNSA mode, until a later change removes it: the suites the
	# mode takes, by the names of their files, and what an error
	# calls them.  In the mode tls.b offers and takes these alone.
	# This is the one thing that knows the mode's suites; it goes
	# when the mode does.
	CNSA: con "aes-256-gcm-sha384";
	CNSAWHAT: con "TLS_AES_256_GCM_SHA384";
};
