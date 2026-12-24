implement Tlssuite;

#
# A "patched" TLS_AES_256_GCM_SHA384 for tests/hotpatch_test.b: the
# suite in appl/lib/crypt/suite, the same on the wire, with one
# difference a test can see: each record it seals or opens appends a
# byte to MARKS.  A connection whose records add bytes runs this code;
# one whose records add none runs the module it was made with.
#
# Built by tests/host/hotpatch_test.sh into $ROOT/tmp/hotpatch/patch,
# never into dis/: it is the content of an update, not of the tree.
#

include "sys.m";
	sys: Sys;

include "tlsgcm.m";
	gcm: Tlsgcm;

include "tlssuite.m";

MARKS: con "/tmp/hotpatch/marks";

init(): string
{
	sys = load Sys Sys->PATH;
	gcm = load Tlsgcm Tlsgcm->PATH;
	if(gcm == nil)
		return "aes-256-gcm-sha384 (patched): cannot load " + Tlsgcm->PATH;
	return gcm->init();
}

mark(c: int)
{
	fd := sys->open(MARKS, Sys->OWRITE);
	if(fd == nil)
		return;
	sys->seek(fd, big 0, Sys->SEEKEND);
	b := array[] of {byte c};
	sys->write(fd, b, 1);
}

id(): int
{
	return 16r1302;
}

tls13(): int
{
	return 1;
}

kex(): int
{
	return 0;
}

hash(): int
{
	return SHA384;
}

keylen(): int
{
	return 32;
}

ivlen(): int
{
	return 12;
}

explicitlen(): int
{
	return 0;
}

taglen(): int
{
	return Tlsgcm->TAGLEN;
}

keysoft(): big
{
	return Tlsgcm->KEYSOFT;
}

keyhard(): big
{
	return Tlsgcm->KEYHARD;
}

seal(key, nonce, aad, plaintext: array of byte): array of byte
{
	mark('s');
	return gcm->seal(key, nonce, aad, plaintext);
}

open(key, nonce, aad, ciphertext: array of byte): array of byte
{
	mark('o');
	return gcm->open(key, nonce, aad, ciphertext);
}
