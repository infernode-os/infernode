implement Sigalg;

#
# What the signature schemes of TLS and X.509 have in common
# (sigalg.m).  The schemes themselves are in sig/, a module each
# (tlssig.m): each is its id, its rule for the key and a call here.
# This was in tls.b and, PKCS #1 v1.5 a second time, in x509.b.
#

include "sys.m";
	sys: Sys;

include "keyring.m";
	keyring: Keyring;
	IPint: import keyring;

include "asn1.m";
	asn1: ASN1;
	Elem, Oid: import asn1;

include "pkcs.m";
	pkcs: PKCS;
	RSAKey: import PKCS;

include "sigalg.m";

# the object identifiers of keys and curves, as text and in DER
OID_RSA:	con "1.2.840.113549.1.1.1";	# rsaEncryption
OID_EC:		con "1.2.840.10045.2.1";	# id-ecPublicKey
OID_P256:	con "1.2.840.10045.3.1.7";	# prime256v1
OID_P384:	con "1.3.132.0.34";		# secp384r1
DER_RSA := array [] of {
	byte 16r06, byte 16r09, byte 16r2A, byte 16r86, byte 16r48, byte 16r86,
	byte 16rF7, byte 16r0D, byte 16r01, byte 16r01, byte 16r01 };
DER_EC := array [] of {
	byte 16r06, byte 16r07, byte 16r2A, byte 16r86, byte 16r48, byte 16rCE,
	byte 16r3D, byte 16r02, byte 16r01 };
DER_P256 := array [] of {
	byte 16r06, byte 16r08, byte 16r2A, byte 16r86, byte 16r48, byte 16rCE,
	byte 16r3D, byte 16r03, byte 16r01, byte 16r07 };
DER_P384 := array [] of {
	byte 16r06, byte 16r05, byte 16r2B, byte 16r81, byte 16r04, byte 16r00, byte 16r22 };
DERNULL := array [] of {byte 16r05, byte 16r00};

# an RSA key a signature is worth checking with: a peer's key, or a
# chain's, may be made to cost, and one with a huge exponent takes
# seconds a signature
RSAMAXBITS:	con 8192;
RSAMAXEXPBITS:	con 32;

init(): string
{
	sys = load Sys Sys->PATH;
	keyring = load Keyring Keyring->PATH;
	if(keyring == nil)
		return sys->sprint("sigalg: cannot load %s: %r", Keyring->PATH);
	asn1 = load ASN1 ASN1->PATH;
	if(asn1 == nil)
		return sys->sprint("sigalg: cannot load %s: %r", ASN1->PATH);
	asn1->init();
	pkcs = load PKCS PKCS->PATH;
	if(pkcs == nil)
		return sys->sprint("sigalg: cannot load %s: %r", PKCS->PATH);
	if((e := pkcs->init()) != nil)
		return "sigalg: pkcs: " + e;
	return nil;
}

# ================================================================
# Keys
# ================================================================

# The header and content lengths of the DER value at a[i:], which
# asn1 has decoded: its tag is one byte (a universal type below 31)
# and its length the one encoding DER has.
tlv(a: array of byte, i: int): (int, int)
{
	n := int a[i+1];
	if((n & 16r80) == 0)
		return (2, n);
	k := n & 16r7F;
	n = 0;
	for(j := 0; j < k; j++)
		n = (n << 8) | int a[i+2+j];
	return (2 + k, n);
}

# SubjectPublicKeyInfo ::= SEQUENCE {
#	algorithm	AlgorithmIdentifier { OBJECT IDENTIFIER, parameters OPTIONAL },
#	subjectPublicKey	BIT STRING }
# as X509 reads one in a certificate: DER (asn1 takes nothing else),
# the algorithm with at most one value of parameters, a bit string
# with no unused bits.
spkikey(spki: array of byte): (string, int, array of byte)
{
	bad := "subject public key: syntax error";
	if(spki == nil)
		return (bad, 0, nil);
	(err, e) := asn1->decode(spki);
	if(err != "" || e == nil)
		return (bad, 0, nil);
	(ok, el) := e.is_seq();
	if(!ok || len el != 2)
		return (bad, 0, nil);
	al: list of ref Elem;
	(ok, al) = (hd el).is_seq();
	if(!ok || al == nil || len al > 2)
		return (bad, 0, nil);
	oid: ref Oid;
	(ok, oid) = (hd al).is_oid();
	if(!ok)
		return (bad, 0, nil);
	unused: int;
	bits: array of byte;
	(ok, unused, bits) = (hd tl el).is_bitstring();
	if(!ok || unused != 0)
		return (bad, 0, nil);
	# the parameters' own bytes: what follows the object identifier
	# in the algorithm
	params: array of byte;
	if(tl al != nil) {
		(h, nil) := tlv(spki, 0);
		(ah, an) := tlv(spki, h);
		(oh, on) := tlv(spki, h + ah);
		params = spki[h + ah + oh + on: h + ah + an];
	}
	return keyof(oid.tostring(), params, bits);
}

keyof(oid: string, params, bits: array of byte): (string, int, array of byte)
{
	case oid {
	OID_RSA =>
		# RFC 3279 2.3.1: "the parameters field MUST have ASN.1 type
		# NULL for this algorithm identifier".  (The OIDs of three
		# signature algorithms, MD2, MD4 and MD5 with RSA, were taken
		# for a key's as well.)
		if(!eq(params, DERNULL))
			return ("subject public key: rsaEncryption without NULL parameters", 0, nil);
		return (nil, RSA, bits);
	OID_EC =>
		# RFC 5480 2.1.1: the parameters are the curve's name
		# (namedCurve: "implicitCurve and specifiedCurve MUST NOT be
		# used in PKIX"), and 2.2: the key is a point of it,
		# uncompressed here.  The curve was not read: a point was
		# taken to be on whichever curve its length suggested, P-256
		# for 65 bytes and P-384 for 97, whatever the certificate
		# said.  The named curve is the rule, and a point of another
		# length is refused.
		if(params == nil)
			return ("subject public key: EC key with no curve named", 0, nil);
		(err, e) := asn1->decode(params);
		curve: ref Oid;
		ok := 0;
		if(err == "" && e != nil)
			(ok, curve) = e.is_oid();
		if(!ok)
			return ("subject public key: EC parameters are not a named curve", 0, nil);
		need := 0;
		case curve.tostring() {
		OID_P256 =>	need = 2*P256 + 1;
		OID_P384 =>	need = 2*P384 + 1;
		* =>
			return ("subject public key: unsupported curve " + curve.tostring(), 0, nil);
		}
		if(len bits != need || bits[0] != byte 4)
			return ("subject public key: not an uncompressed point of its curve", 0, nil);
		return (nil, EC, bits);
	}
	return ("subject public key: unsupported algorithm " + oid, 0, nil);
}

# The RSA key in spki, held to the rule (sigalg.m's rsakey)
rsapub(spki: array of byte, minbits: int): (ref RSAKey, string)
{
	(e, kind, bits) := spkikey(spki);
	if(e != nil)
		return (nil, e);
	if(kind != RSA)
		return (nil, "not an RSA key");
	(err, k) := pkcs->decode_rsapubkey(bits);
	if(err != "")
		return (nil, "subject public key: " + err);
	if(k == nil || k.modulus == nil || k.exponent == nil)
		return (nil, "RSA key missing");
	if(k.modulus.bits() < minbits)
		return (nil, sys->sprint("an RSA key under %d bits", minbits));
	if(k.modulus.bits() > RSAMAXBITS)
		return (nil, sys->sprint("an RSA key past %d bits", RSAMAXBITS));
	if(k.exponent.bits() > RSAMAXEXPBITS)
		return (nil, sys->sprint("an RSA key with an exponent past %d bits", RSAMAXEXPBITS));
	return (k, nil);
}

rsakey(spki: array of byte, minbits: int): string
{
	(nil, e) := rsapub(spki, minbits);
	return e;
}

# The point in spki, of the curve whose scalars are curve bytes
ecpub(spki: array of byte, curve: int): (array of byte, string)
{
	(e, kind, pt) := spkikey(spki);
	if(e != nil)
		return (nil, e);
	if(kind != EC)
		return (nil, "not an EC key");
	if(len pt != 2*curve + 1)
		return (nil, sys->sprint("an EC key not on P-%d", 8*curve));
	return (pt, nil);
}

eckey(spki: array of byte, curve: int): string
{
	(nil, e) := ecpub(spki, curve);
	return e;
}

rsaspki(modulus, exponent: array of byte): array of byte
{
	if(modulus == nil || exponent == nil)
		return nil;
	key := der(16r30, cat(derposint(modulus), derposint(exponent)));
	return der(16r30, cat(der(16r30, cat(DER_RSA, DERNULL)), bitstring(key)));
}

ecspki(point: array of byte): array of byte
{
	curve: array of byte;
	case len point {
	2*P256 + 1 =>	curve = DER_P256;
	2*P384 + 1 =>	curve = DER_P384;
	* =>
		return nil;
	}
	return der(16r30, cat(der(16r30, cat(DER_EC, curve)), bitstring(point)));
}

# ================================================================
# RSA
# ================================================================

hashof(msg: array of byte, hash: int): array of byte
{
	d := array [hash] of byte;
	case hash {
	SHA256 =>	keyring->sha256(msg, len msg, d, nil);
	SHA384 =>	keyring->sha384(msg, len msg, d, nil);
	SHA512 =>	keyring->sha512(msg, len msg, d, nil);
	* =>
		return nil;
	}
	return d;
}

# DigestInfo's bytes before the digest, for SHA-256, SHA-384 and
# SHA-512 (RFC 8017 9.2 note 1)
digestinfoprefix(hash: int): array of byte
{
	h := byte 16r01;
	l := byte 16r31;
	case hash {
	SHA384 =>	h = byte 16r02; l = byte 16r41;
	SHA512 =>	h = byte 16r03; l = byte 16r51;
	}
	return array [] of {
		byte 16r30, l, byte 16r30, byte 16r0d, byte 16r06, byte 16r09,
		byte 16r60, byte 16r86, byte 16r48, byte 16r01, byte 16r65, byte 16r03,
		byte 16r04, byte 16r02, h, byte 16r05, byte 16r00,
		byte 16r04, byte hash };
}

pkcs1verify(spki: array of byte, minbits, hash: int, msg, sig: array of byte): string
{
	(k, e) := rsapub(spki, minbits);
	if(e != nil)
		return e;
	digest := hashof(msg, hash);
	if(digest == nil)
		return "RSA PKCS #1: unsupported hash";
	if(!emsapkcs1(sig, k, cat(digestinfoprefix(hash), digest)))
		return "RSA signature verification failed";
	return nil;
}

# EMSA-PKCS1-v1_5 verification (RFC 8017 8.2.2): recompute the whole
# encoded message 00 01 FF..FF 00 DigestInfo and compare it exactly.
# Comparing only a suffix, or accepting short or non-FF padding,
# admits Bleichenbacher-style forgeries.
emsapkcs1(sig: array of byte, key: ref RSAKey, digestinfo: array of byte): int
{
	k := key.modlen;
	if(sig == nil || len sig != k || len digestinfo > k - 11)
		return 0;
	x := IPint.bebytestoip(sig);
	if(x.cmp(key.modulus) >= 0)
		return 0;
	yb := x.expmod(key.exponent, key.modulus).iptobebytes();
	if(len yb > k)
		return 0;
	em := array [k] of {* => byte 0};
	em[k - len yb:] = yb;
	if(em[0] != byte 0 || em[1] != byte 1)
		return 0;
	pad := k - 3 - len digestinfo;
	for(i := 2; i < 2 + pad; i++)
		if(em[i] != byte 16rFF)
			return 0;
	if(em[2 + pad] != byte 0)
		return 0;
	return eq(em[3 + pad:], digestinfo);
}

pssverify(spki: array of byte, minbits, hash: int, msg, sig: array of byte): string
{
	(k, e) := rsapub(spki, minbits);
	if(e != nil)
		return e;
	if(hash != SHA256 && hash != SHA384)
		return "PSS: unsupported hash";
	if(sig == nil)
		return "PSS: bad signature length";
	return emsapss(hashof(msg, hash), sig, k);
}

# MGF1 (RFC 8017 B.2.1) with SHA-256 or SHA-384
mgf1(seed: array of byte, masklen, hash: int): array of byte
{
	mask := array [masklen] of byte;
	off := 0;
	for(c := 0; off < masklen; c++) {
		in := array [len seed + 4] of byte;
		in[0:] = seed;
		in[len seed] = byte (c >> 24);
		in[len seed + 1] = byte (c >> 16);
		in[len seed + 2] = byte (c >> 8);
		in[len seed + 3] = byte c;
		d := hashof(in, hash);
		n := len d;
		if(off + n > masklen)
			n = masklen - off;
		mask[off:] = d[0:n];
		off += n;
	}
	return mask;
}

# RSA-PSS verification (PKCS#1 v2.1, EMSA-PSS; SHA-256 or SHA-384 by
# the length of msghash, MGF1 with the same hash, salt length = hash length
# as TLS requires). RFC 8017 §8.1.2 + §9.1.2
emsapss(msghash, sig: array of byte, rsakey: ref RSAKey): string
{
	hashlen := len msghash;
	saltlen := hashlen;
	if(len sig != rsakey.modlen)
		return "PSS: bad signature length";
	# RFC 8017 5.2.2: the signature is a number below the modulus (and
	# the modulus one that can be divided by: the key's reader refuses
	# a modulus that is not one, but the arithmetic is here)
	if(rsakey.modulus.bits() < 2 || IPint.bebytestoip(sig).cmp(rsakey.modulus) >= 0)
		return "PSS: signature representative out of range";

	# Step 1: raw RSA public-key operation (modular exponentiation).
	# The block is not PKCS#1 v1.5's: no padding to strip.
	# RFC 8017 §8.1.2 step 2.
	em: array of byte;
	{
		x := IPint.bebytestoip(sig);
		y := x.expmod(rsakey.exponent, rsakey.modulus);
		ybytes := y.iptobebytes();
		k := rsakey.modlen;
		ylen := len ybytes;
		if(ylen < k) {
			em = array[k] of {* => byte 0};
			em[k-ylen:] = ybytes[0:];
		} else
			em = ybytes;
	}

	embits := rsakey.modlen * 8 - 1;
	emlen := (embits + 7) / 8;

	# Pad EM to emLen if needed
	if(len em < emlen) {
		padded := array [emlen] of {* => byte 0};
		padded[emlen - len em:] = em;
		em = padded;
	} else if(len em > emlen) {
		em = em[len em - emlen:];
	}

	# Step 3: check rightmost byte is 0xBC
	if(int em[emlen - 1] != 16rBC)
		return "PSS: invalid trailer";

	# Step 4: separate maskedDB and H
	dblen := emlen - hashlen - 1;
	if(dblen <= saltlen)
		return "PSS: encoded message too short";
	maskeddb := em[0:dblen];
	h := em[dblen:dblen + hashlen];

	# Step 5: check top bits are zero
	topbits := 8 * emlen - embits;
	if(topbits > 0 && (int maskeddb[0] & (16rFF << (8 - topbits))) != 0)
		return "PSS: non-zero top bits";

	# Step 6: MGF1 to unmask DB
	dbmask := mgf1(h, dblen, hashlen);

	# Step 7: DB = maskedDB XOR dbMask
	db := array [dblen] of byte;
	for(i := 0; i < dblen; i++)
		db[i] = maskeddb[i] ^ dbmask[i];

	# Step 8: clear top bits
	if(topbits > 0)
		db[0] &= byte (16rFF >> topbits);

	# Step 9: check padding (zeros followed by 0x01)
	pslen := dblen - saltlen - 1;
	for(j := 0; j < pslen; j++)
		if(int db[j] != 0)
			return "PSS: non-zero padding";
	if(int db[pslen] != 1)
		return "PSS: missing 0x01 separator";

	# Step 10: extract salt
	salt := db[dblen - saltlen:];

	# Step 11: compute M' = 0x00..00 (8 bytes) || mHash || salt
	mprime := array [8 + hashlen + saltlen] of byte;
	for(j = 0; j < 8; j++)
		mprime[j] = byte 0;
	mprime[8:] = msghash;
	mprime[8 + hashlen:] = salt;

	# Step 12: H' = Hash(M')
	hprime := hashof(mprime, hashlen);

	# Step 13: compare H and H'
	if(!eq(h, hprime))
		return "PSS: hash mismatch";

	return nil;
}

# ================================================================
# ECDSA
# ================================================================

# ECDSA takes the hash truncated or zero-extended to the curve size;
# the libsec verifiers do that for any hash length.
ecdsaverify(spki: array of byte, curve, hash: int, msg, sig: array of byte): string
{
	(pt, e) := ecpub(spki, curve);
	if(e != nil)
		return e;
	raw: array of byte;
	(e, raw) = ecdsader(sig, curve);
	if(e != nil)
		return e;
	digest := hashof(msg, hash);
	if(digest == nil)
		return "ECDSA: unsupported hash";
	ok := 0;
	{
		case curve {
		P256 =>
			ecpt := keyring->p256_make_point(pt);
			if(ecpt == nil)
				return "bad P-256 key";
			ok = keyring->p256_ecdsa_verify(ecpt, digest, raw);
		P384 =>
			ok = keyring->p384_ecdsa_verify(pt, digest, raw);
		* =>
			return "ECDSA: unsupported curve";
		}
	} exception ex {
	"*" =>
		return sys->sprint("ECDSA P-%d verification failed: %s", 8*curve, ex);
	}
	if(!ok)
		return sys->sprint("ECDSA P-%d verification failed", 8*curve);
	return nil;
}

# An ECDSA signature, the DER of ECDSA-Sig-Value ::= SEQUENCE { r
# INTEGER, s INTEGER } (RFC 5480 appendix A), as r and s of curve
# bytes each.
#
# DER, and only that: the two INTEGERs in the fewest bytes (asn1), both
# positive, nothing after them.  A signature in a second encoding of
# the same two numbers (a padded r, a longer length) verified, so a
# certificate's bytes could be changed without its signature failing.
ecdsader(sig: array of byte, curve: int): (string, array of byte)
{
	if(sig == nil)
		return ("ECDSA signature: none", nil);
	(err, e) := asn1->decode(sig);
	if(err != "" || e == nil)
		return ("ECDSA signature: " + err, nil);
	(ok, el) := e.is_seq();
	if(!ok || len el != 2)
		return ("ECDSA signature: not a SEQUENCE of two", nil);
	raw := array [2 * curve] of {* => byte 0};
	for(k := 0; k < 2; k++) {
		b: array of byte;
		(ok, b) = (hd el).is_bigint();
		el = tl el;
		# positive: the first byte's top bit clear, and a leading 00
		# only where the next byte needs it (asn1 has refused others)
		if(!ok || len b == 0 || (int b[0] & 16r80))
			return ("ECDSA signature: r or s not a positive INTEGER", nil);
		if(b[0] == byte 0)
			b = b[1:];
		if(len b > curve)
			return ("ECDSA signature: r or s too large", nil);
		raw[(k+1)*curve - len b:] = b;
	}
	return (nil, raw);
}

ecdsasign(key: array of byte, curve, hash: int, msg: array of byte): array of byte
{
	if(key == nil || len key != curve)
		return nil;
	digest := hashof(msg, hash);
	if(digest == nil)
		return nil;
	raw: array of byte;
	{
		case curve {
		P256 =>	raw = keyring->p256_ecdsa_sign(key, digest);
		P384 =>	raw = keyring->p384_ecdsa_sign(key, digest);
		}
	} exception {
	"*" =>
		raw = nil;
	}
	if(raw == nil || len raw != 2*curve)
		return nil;
	# r and s are at most 49 bytes each in DER: the short form of length
	return der(16r30, cat(derposint(raw[0:curve]), derposint(raw[curve:])));
}

# ================================================================
# DER, made
# ================================================================

# tag, length and content
der(tag: int, body: array of byte): array of byte
{
	n := len body;
	h := 2;
	if(n >= 16r80)
		for(m := n; m > 0; m >>= 8)
			h++;
	a := array [h + n] of byte;
	a[0] = byte tag;
	if(n < 16r80)
		a[1] = byte n;
	else {
		a[1] = byte (16r80 | (h - 2));
		for(i := h - 1; i >= 2; i--) {
			a[i] = byte n;
			n >>= 8;
		}
	}
	a[h:] = body;
	return a;
}

# A minimal DER INTEGER for the unsigned big-endian b.
derposint(b: array of byte): array of byte
{
	i := 0;
	while(i < len b - 1 && b[i] == byte 0)
		i++;
	pad := 0;
	if(len b == 0 || (int b[i] & 16r80))
		pad = 1;
	v := array [pad + len b - i] of {* => byte 0};
	v[pad:] = b[i:];
	return der(16r02, v);
}

# a BIT STRING with no unused bits
bitstring(b: array of byte): array of byte
{
	v := array [1 + len b] of byte;
	v[0] = byte 0;
	v[1:] = b;
	return der(16r03, v);
}

cat(a, b: array of byte): array of byte
{
	c := array [len a + len b] of byte;
	c[0:] = a;
	c[len a:] = b;
	return c;
}

eq(a, b: array of byte): int
{
	if(a == nil || b == nil || len a != len b)
		return 0;
	for(i := 0; i < len a; i++)
		if(a[i] != b[i])
			return 0;
	return 1;
}
