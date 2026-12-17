#
# A TLS key-exchange group (tls(2)): one module for each, loaded by
# tls.b from DIR by whatever name it has there.  A group whose file
# is not in the name space is not offered, accepted or chosen.
# /dis holds SecP384r1MLKEM1024; the rest come with the bridges an
# image carries (bridge(6)).
#

Tlsgroup: module {

	DIR: con "/dis/lib/crypt/group";

	init:	fn(): string;			# nil, or why it cannot be used
	id:	fn(): int;			# the TLS NamedGroup
	clientlen:	fn(): int;		# length of a client's share
	serverlen:	fn(): int;		# length of a server's share
	# A client's key: (private, client share); (nil, nil) on failure.
	# The private value is the group's own business, and the
	# caller's to wipe.
	keygen:	fn(): (array of byte, array of byte);
	# A client's secret from its private value and the server's
	# share; nil if the share is refused.
	finish:	fn(priv, share: array of byte): array of byte;
	# A server's (share, secret) from the client's share; (nil, nil)
	# if it is refused.
	answer:	fn(share: array of byte): (array of byte, array of byte);
};
