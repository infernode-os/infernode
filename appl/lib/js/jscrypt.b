#
# jscrypt.b - what crypto.subtle (lib/js/subtle.js) asks of Keyring.
# Included by js.b.
#
# N.crypt(op, [name,] bytes...): bytes, or null when the operation says no
# (a tag that is not the text's, a signature that is none).  The lengths
# are looked at by the script beside it; Keyring refuses what is no key.
# ML-KEM and ML-DSA are jspq(.b)'s.
# These are a page's own algorithms on the page's own data: none is used
# for what this machine or the browser protects.
#

dn_crypt(nil: V, a, n: int, nil: V, nil: int): V
{
	kr := ip();
	op := jsarg(a, n, 0);
	name := "";
	k := 1;
	v := arg(a, n, 1);
	if(v.t == Tstr) {
		name = tostring(v);
		k = 2;
	}
	b := array[8] of {* => array[0] of byte};
	for(i := 0; i < len b && k + i < n; i++)
		b[i] = bytesarg(arg(a, n, k + i));
	r: array of byte;
	{
		r = cryptop(kr, op, name, b);
	} exception e {
	"bad *" =>
		throwerr(Error, "crypt " + op + ": " + e);
	}
	if(r == nil)
		return null;
	return u8array(r);
}

cryptop(kr: Keyring, op, name: string, b: array of array of byte): array of byte
{
	case op {
	"hash" =>
		return digestof(kr, name, b[0]);
	"hmac" =>
		return hmacof(kr, name, b[0], b[1]);
	"pbkdf2" =>
		return pbkdf2(kr, name, b[0], b[1], get4(b[2]), get4(b[3]));
	"cbc+" or "cbc-" =>
		dir := Keyring->Encrypt;
		if(op == "cbc-")
			dir = Keyring->Decrypt;
		kr->aescbc(kr->aessetup(b[0], b[1]), b[2], len b[2], dir);
		return b[2];
	"ctr" =>
		return aesctr(kr, b[0], b[1], int b[2][0], b[3]);
	"gcm+" =>
		(ct, tag) := kr->aesgcmencrypt(kr->aesgcmsetup(b[0], b[1]), b[3], b[2]);
		return joined(ct, tag);
	"gcm-" =>
		m := len b[3] - 16;
		if(m < 0)
			return nil;
		return kr->aesgcmdecrypt(kr->aesgcmsetup(b[0], b[1]), b[3][0:m], b[2], b[3][m:]);
	"ccp+" =>
		(ct, tag) := kr->ccpolyencrypt(b[3], b[2], b[0], b[1]);
		return joined(ct, tag);
	"ccp-" =>
		m := len b[3] - 16;
		if(m < 0)
			return nil;
		return kr->ccpolydecrypt(b[3][0:m], b[2], b[3][m:], b[0], b[1]);
	"kw+" =>
		return keywrap(kr, b[0], b[1]);
	"kw-" =>
		return keyunwrap(kr, b[0], b[1]);
	"expmod" =>
		return IPint.bebytestoip(b[0]).expmod(IPint.bebytestoip(b[1]), IPint.bebytestoip(b[2])).iptobebytes();
	"rsa" =>	# n e d p q, and what is raised to d
		sk := RSAsk.fill(IPint.bebytestoip(b[0]), IPint.bebytestoip(b[1]), IPint.bebytestoip(b[2]), IPint.bebytestoip(b[3]), IPint.bebytestoip(b[4]));
		if(sk == nil)
			return nil;
		m := sk.decrypt(IPint.bebytestoip(b[5]));
		if(m == nil)
			return nil;
		return m.iptobebytes();
	"primes" =>	# an RSA key's two, for a modulus of so many bits, as long as each other
		sk := RSAsk.gen(get4(b[0]), 17, 18);
		p := sk.p.iptobebytes();
		q := sk.q.iptobebytes();
		if(len p < len q)
			p = joined(array[len q - len p] of {* => byte 0}, p);
		else if(len q < len p)
			q = joined(array[len p - len q] of {* => byte 0}, q);
		return joined(p, q);
	"x25519" =>
		return kr->x25519(b[0], b[1]);
	"edsign" =>
		return kr->ed25519_sign(b[0], b[1]);
	"edverify" =>
		if(kr->ed25519_verify(b[0], b[1], b[2]))
			return array[1] of {byte 1};
		return nil;
	"shake256" =>
		return pq()->shake256(b[0], get4(b[1]));
	"sha3-256" =>
		return pq()->sha3_256(b[0]);
	# ML-KEM and ML-DSA, name the k or the set (jspq.m)
	"kemkey" =>
		return pair(pq()->kemkey(int name, b[0]));
	"kemok" =>
		return yes(pq()->kemok(int name, b[0]));
	"kem+" =>
		return pair(pq()->kemenc(int name, b[0], b[1]));
	"kem-" =>
		return pq()->kemdec(int name, b[0], b[1]);
	"dsakey" =>
		return pair(pq()->dsakey(int name, b[0]));
	"dsasign" =>
		return pq()->dsasign(int name, b[0], b[1], b[2], b[3]);
	"dsaverify" =>
		return yes(pq()->dsaverify(int name, b[0], b[1], b[2], b[3]));
	"ecgen" =>
		if(name == "P-256") {
			(priv, pub) := kr->p256_keygen();
			return joined(priv, kr->p256_point_bytes(pub));
		}
		(priv, pub) := kr->p384_keygen();
		return joined(priv, pub);
	"ecdh" =>
		if(name == "P-256")
			return kr->p256_ecdh(b[0], kr->p256_make_point(b[1]));
		return kr->p384_ecdh(b[0], b[1]);
	"ecsign" =>
		if(name == "P-256")
			return kr->p256_ecdsa_sign(b[0], b[1]);
		return kr->p384_ecdsa_sign(b[0], b[1]);
	"ecverify" =>
		ok: int;
		if(name == "P-256")
			ok = kr->p256_ecdsa_verify(kr->p256_make_point(b[0]), b[1], b[2]);
		else
			ok = kr->p384_ecdsa_verify(b[0], b[1], b[2]);
		if(ok)
			return array[1] of {byte 1};
		return nil;
	}
	return nil;
}

pq(): Jspq
{
	if(jspq == nil)
		raise "bad module";
	jspq->init();
	return jspq;
}

pair(p: (array of byte, array of byte)): array of byte
{
	return joined(p.t0, p.t1);
}

yes(ok: int): array of byte
{
	if(ok)
		return array[1] of {byte 1};
	return nil;
}

get4(b: array of byte): int
{
	return int b[0]<<24 | int b[1]<<16 | int b[2]<<8 | int b[3];
}

joined(a, b: array of byte): array of byte
{
	r := array[len a + len b] of byte;
	r[0:] = a;
	r[len a:] = b;
	return r;
}

digestof(kr: Keyring, name: string, d: array of byte): array of byte
{
	r: array of byte;
	case name {
	"SHA-1" =>
		r = array[Keyring->SHA1dlen] of byte;
		kr->sha1(d, len d, r, nil);
	"SHA-256" =>
		r = array[Keyring->SHA256dlen] of byte;
		kr->sha256(d, len d, r, nil);
	"SHA-384" =>
		r = array[Keyring->SHA384dlen] of byte;
		kr->sha384(d, len d, r, nil);
	"SHA-512" =>
		r = array[Keyring->SHA512dlen] of byte;
		kr->sha512(d, len d, r, nil);
	}
	return r;
}

# HMAC with a key of any length (Keyring's take one no longer than a block)
hmacof(kr: Keyring, name: string, key, d: array of byte): array of byte
{
	return hmacshort(kr, name, shortkey(kr, name, key), d);
}

shortkey(kr: Keyring, name: string, key: array of byte): array of byte
{
	bs := 64;
	if(name == "SHA-384" || name == "SHA-512")
		bs = 128;
	if(len key > bs)
		return digestof(kr, name, key);
	if(len key == 0)
		return array[1] of {byte 0};	# (the same key: it is filled out with zeros)
	return key;
}

hmacshort(kr: Keyring, name: string, key, d: array of byte): array of byte
{
	r: array of byte;
	case name {
	"SHA-1" =>
		r = array[Keyring->SHA1dlen] of byte;
		kr->hmac_sha1(d, len d, key, r, nil);
	"SHA-256" =>
		r = array[Keyring->SHA256dlen] of byte;
		kr->hmac_sha256(d, len d, key, r, nil);
	"SHA-384" =>
		r = array[Keyring->SHA384dlen] of byte;
		kr->hmac_sha384(d, len d, key, r, nil);
	"SHA-512" =>
		r = array[Keyring->SHA512dlen] of byte;
		kr->hmac_sha512(d, len d, key, r, nil);
	}
	return r;
}

# PBKDF2 (RFC 8018 5.2)
pbkdf2(kr: Keyring, name: string, pass, salt: array of byte, rounds, n: int): array of byte
{
	key := shortkey(kr, name, pass);
	r := array[n] of byte;
	at := 0;
	for(k := 1; at < n; k++) {
		u := hmacshort(kr, name, key, joined(salt, array[] of {byte (k>>24), byte (k>>16), byte (k>>8), byte k}));
		t := array[len u] of byte;
		t[0:] = u;
		for(i := 1; i < rounds || rounds < 0 && i > 0; i++) {
			u = hmacshort(kr, name, key, u);
			for(j := 0; j < len t; j++)
				t[j] ^= u[j];
		}
		for(j := 0; j < len t && at < n; j++)
			r[at++] = t[j];
	}
	return r;
}

# AES's counter mode, the counter the last bits bits of the block.  A block
# is enciphered alone by CBC with what it will be xored with taken out first.
aesctr(kr: Keyring, key, ctr: array of byte, bits: int, d: array of byte): array of byte
{
	st := kr->aessetup(key, array[16] of {* => byte 0});
	c := array[16] of byte;
	c[0:] = ctr;
	prev := array[16] of {* => byte 0};
	for(at := 0; at < len d; at += 16) {
		for(i := 0; i < 16; i++)
			prev[i] ^= c[i];
		kr->aescbc(st, prev, 16, Keyring->Encrypt);
		for(i = 0; i < 16 && at + i < len d; i++)
			d[at+i] ^= prev[i];
		left := bits;
		for(i = 15; i >= 0 && left > 0; i--) {
			mask := 16rff;
			if(left < 8)
				mask = (1<<left) - 1;
			v := (int c[i] & mask) + 1;
			c[i] = byte (int c[i] & ~mask | v & mask);
			if(v <= mask)
				break;
			left -= 8;
		}
	}
	return d;
}

# AES key wrap (RFC 3394)
keywrap(kr: Keyring, key, d: array of byte): array of byte
{
	n := len d / 8;
	r := joined(array[8] of {* => byte 16ra6}, d);
	b := array[16] of byte;
	zero := array[16] of {* => byte 0};
	for(j := 0; j < 6; j++)
		for(i := 1; i <= n; i++) {
			b[0:] = r[0:8];
			b[8:] = r[8*i:8*i+8];
			kr->aescbc(kr->aessetup(key, zero), b, 16, Keyring->Encrypt);
			t := n*j + i;
			for(k := 0; k < 4; k++)
				b[7-k] ^= byte (t >> 8*k);
			r[0:] = b[0:8];
			r[8*i:] = b[8:];
		}
	return r;
}

keyunwrap(kr: Keyring, key, d: array of byte): array of byte
{
	n := len d / 8 - 1;
	r := array[len d] of byte;
	r[0:] = d;
	b := array[16] of byte;
	zero := array[16] of {* => byte 0};
	for(j := 5; j >= 0; j--)
		for(i := n; i >= 1; i--) {
			t := n*j + i;
			b[0:] = r[0:8];
			for(k := 0; k < 4; k++)
				b[7-k] ^= byte (t >> 8*k);
			b[8:] = r[8*i:8*i+8];
			kr->aescbc(kr->aessetup(key, zero), b, 16, Keyring->Decrypt);
			r[0:] = b[0:8];
			r[8*i:] = b[8:];
		}
	bad := 0;
	for(k := 0; k < 8; k++)
		bad |= int r[k] ^ 16ra6;
	if(bad)
		return nil;
	return r[8:];
}
