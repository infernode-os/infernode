implement Tlsgcm;

#
# What the AES-GCM cipher suites of TLS have in common (tlsgcm.m).
# The suites themselves are in suite/, a module each (tlssuite.m):
# each is its id, its version, its hash, its key's length and a call
# here.  This was in tls.b's record layer, beside ChaCha20-Poly1305.
#

include "sys.m";

include "keyring.m";
	keyring: Keyring;

include "tlsgcm.m";

init(): string
{
	keyring = load Keyring Keyring->PATH;
	if(keyring == nil)
		return "tlsgcm: cannot load " + Keyring->PATH;
	return nil;
}

seal(key, nonce, aad, plaintext: array of byte): array of byte
{
	(ct, tag) := keyring->aesgcmencrypt(keyring->aesgcmsetup(key, nonce), plaintext, aad);
	if(ct == nil || tag == nil)
		return nil;
	r := array [len ct + TAGLEN] of byte;
	r[0:] = ct;
	r[len ct:] = tag;
	return r;
}

open(key, nonce, aad, ciphertext: array of byte): array of byte
{
	n := len ciphertext - TAGLEN;
	if(n < 0)
		return nil;
	return keyring->aesgcmdecrypt(keyring->aesgcmsetup(key, nonce), ciphertext[0:n], aad, ciphertext[n:]);
}
