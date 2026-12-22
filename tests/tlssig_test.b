implement TlssigTest;

#
# The signature schemes of TLS and X.509 (tlssig.m), each a module of
# its own in /dis/lib/crypt/sig, as tls.b and x509.b load them.  For
# every one that is there: a signature made for it here, with Keyring
# and an encoder of the test's own, verifies, and one made by a scheme
# that signs verifies; a changed byte of the message or of the
# signature, a cut signature and another key's are refused; a key of
# another kind, on another curve or under the scheme's size is refused
# by key and by verify, each saying why, as is one that is no key
# (a curve not named, a point not of its curve, an RSA key without its
# NULL, an exponent past 32 bits); a signature for one scheme is no
# other's.  Known answers: RFC 6979's ECDSA signatures (the ones
# tls_crypto_test.b gives libsec), OpenSSL's RSA-PSS and PKCS #1
# signatures by the test's keys, the certificates of tests/certs under
# their issuers' keys and every self-signed root of /lib/certs under
# its own.  Encodings: an ECDSA signature that is not the one DER of
# its numbers, a PKCS #1 block of another shape, a PSS salt of another
# length, each refused.
#

include "sys.m";
	sys: Sys;

include "legacy.m";

include "draw.m";

include "keyring.m";
	keyring: Keyring;
	IPint: import keyring;

include "asn1.m";
	asn1: ASN1;
	Oid: import asn1;

include "pkcs.m";

include "x509.m";
	x509: X509;
	Signed, Certificate, Name: import x509;

include "readdir.m";
	readdir: Readdir;

include "tlssig.m";

include "testing.m";
	testing: Testing;
	T: import testing;

TlssigTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/tlssig_test.b";

passed := 0;
failed := 0;
skipped := 0;

run(name: string, testfn: ref fn(t: ref T))
{
	t := testing->newTsrc(name, SRCFILE);
	{
		testfn(t);
	} exception e {
	"fail:fatal" =>
		;
	"fail:skip" =>
		;
	"*" =>
		t.error("exception: " + e);
	}

	if(testing->done(t))
		passed++;
	else if(t.skipped)
		skipped++;
	else
		failed++;
}

# What is known of each scheme the tree builds
Known: adt {
	name:	string;
	id:	int;
	oid:	string;
	tls13:	int;
	curve:	int;	# an EC key's scalar length, 32 or 48; 0: an RSA key
	minbits:	int;	# the least RSA modulus it takes; 0: an EC key
	hash:	int;	# its digest's length
	pss:	int;	# RSA-PSS, not PKCS #1 v1.5
	signs:	int;
	cnsa:	int;	# CNSA's (RFC 9151 5): one the core holds
};

ECDSA256: con "1.2.840.10045.4.3.2";
ECDSA384: con "1.2.840.10045.4.3.3";
ECDSA512: con "1.2.840.10045.4.3.4";
RSA256: con "1.2.840.113549.1.1.11";
RSA384: con "1.2.840.113549.1.1.12";
RSA512: con "1.2.840.113549.1.1.13";

known := array[] of {
	Known("ecdsa-p256-sha256", 16r0403, ECDSA256, 1, 32, 0, 32, 0, 1, 0),
	Known("ecdsa-p256-sha384", 16r0503, ECDSA384, 0, 32, 0, 48, 0, 0, 0),
	Known("ecdsa-p256-sha512", 16r0603, ECDSA512, 0, 32, 0, 64, 0, 0, 0),
	Known("ecdsa-p384-sha256", 16r0403, ECDSA256, 0, 48, 0, 32, 0, 0, 0),
	Known("ecdsa-p384-sha384", 16r0503, ECDSA384, 1, 48, 0, 48, 0, 1, 1),
	Known("ecdsa-p384-sha512", 16r0603, ECDSA512, 0, 48, 0, 64, 0, 0, 1),
	Known("rsa-pkcs1-sha256", 16r0401, RSA256, 0, 0, 2048, 32, 0, 0, 0),
	Known("rsa-pkcs1-sha384", 16r0501, RSA384, 0, 0, 2048, 48, 0, 0, 0),
	Known("rsa-pkcs1-sha384-3072", 16r0501, RSA384, 0, 0, 3072, 48, 0, 0, 1),
	Known("rsa-pkcs1-sha512", 16r0601, RSA512, 0, 0, 2048, 64, 0, 0, 0),
	Known("rsa-pkcs1-sha512-3072", 16r0601, RSA512, 0, 0, 3072, 64, 0, 0, 1),
	Known("rsa-pss-sha256", 16r0804, nil, 1, 0, 2048, 32, 1, 0, 0),
	Known("rsa-pss-sha384", 16r0805, nil, 1, 0, 2048, 48, 1, 0, 0),
	Known("rsa-pss-sha384-3072", 16r0805, nil, 1, 0, 3072, 48, 1, 0, 1),
};

Piece: adt {
	name:	string;
	m:	Tlssig;
	k:	ref Known;	# nil: a scheme this test knows nothing of
};

pieces: list of ref Piece;	# in the order of their names

loadpieces(): string
{
	(dirs, nil) := readdir->init(Tlssig->DIR, Readdir->NAME|Readdir->COMPACT);
	for(i := len dirs - 1; i >= 0; i--) {
		n := dirs[i].name;
		if(len n <= 4 || n[len n-4:] != ".dis")
			continue;
		m := load Tlssig Tlssig->DIR + "/" + n;
		if(m == nil)
			return sys->sprint("cannot load %s/%s: %r", Tlssig->DIR, n);
		e := m->init();
		if(e != nil)
			return n + ": init: " + e;
		p := ref Piece(n[0:len n-4], m, nil);
		for(j := 0; j < len known; j++)
			if(known[j].name == p.name)
				p.k = ref known[j];
		pieces = p :: pieces;
	}
	return nil;
}

piece(t: ref T, name: string): ref Piece
{
	for(l := pieces; l != nil; l = tl l)
		if((hd l).name == name)
			return hd l;
	t.fatal("no " + name + " in " + Tlssig->DIR);
	return nil;
}

# ================================================================
# Bytes
# ================================================================

hex(s: string): array of byte
{
	a := array[len s / 2] of byte;
	for(i := 0; i < len a; i++)
		a[i] = byte (hexval(s[2*i]) << 4 | hexval(s[2*i+1]));
	return a;
}

hexval(c: int): int
{
	if(c >= '0' && c <= '9')
		return c - '0';
	if(c >= 'a' && c <= 'f')
		return c - 'a' + 10;
	return c - 'A' + 10;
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

copy(a: array of byte): array of byte
{
	b := array[len a] of byte;
	b[0:] = a;
	return b;
}

cat(a, b: array of byte): array of byte
{
	c := array[len a + len b] of byte;
	c[0:] = a;
	c[len a:] = b;
	return c;
}

contains(s, sub: string): int
{
	for(i := 0; i + len sub <= len s; i++)
		if(s[i:i+len sub] == sub)
			return 1;
	return 0;
}

digest(msg: array of byte, hash: int): array of byte
{
	d := array[hash] of byte;
	case hash {
	32 =>	keyring->sha256(msg, len msg, d, nil);
	48 =>	keyring->sha384(msg, len msg, d, nil);
	64 =>	keyring->sha512(msg, len msg, d, nil);
	}
	return d;
}

# DER, made here: none of it is the schemes' own
tlv(tag: int, body: array of byte): array of byte
{
	n := len body;
	h: array of byte;
	if(n < 16r80)
		h = array[] of {byte tag, byte n};
	else if(n < 16r100)
		h = array[] of {byte tag, byte 16r81, byte n};
	else
		h = array[] of {byte tag, byte 16r82, byte (n >> 8), byte n};
	return cat(h, body);
}

# an INTEGER for the unsigned big-endian b
derint(b: array of byte): array of byte
{
	for(i := 0; i < len b - 1 && b[i] == byte 0; i++)
		;
	b = b[i:];
	if(int b[0] & 16r80)
		b = cat(array[] of {byte 0}, b);
	return tlv(16r02, b);
}

bitstring(b: array of byte): array of byte
{
	return tlv(16r03, cat(array[] of {byte 0}, b));
}

O_RSA: con "06092a864886f70d010101";	# rsaEncryption
O_EC: con "06072a8648ce3d0201";		# id-ecPublicKey
O_P256: con "06082a8648ce3d030107";	# prime256v1
O_P384: con "06052b81040022";		# secp384r1
O_P521: con "06052b81040023";		# secp521r1
O_K256: con "06052b8104000a";		# secp256k1
NULL: con "0500";

# a SubjectPublicKeyInfo: the algorithm's object identifier and
# parameters (hex DER), and the key's bits
spki(alg, params: string, bits: array of byte): array of byte
{
	return tlv(16r30, cat(tlv(16r30, hex(alg + params)), bitstring(bits)));
}

ecspki(point: array of byte): array of byte
{
	if(len point == 65)
		return spki(O_EC, O_P256, point);
	return spki(O_EC, O_P384, point);
}

rsaspki(n, e: array of byte): array of byte
{
	return spki(O_RSA, NULL, tlv(16r30, cat(derint(n), derint(e))));
}

# ECDSA-Sig-Value from r || s
dersig(raw: array of byte): array of byte
{
	n := len raw / 2;
	return tlv(16r30, cat(derint(raw[0:n]), derint(raw[n:])));
}

# ================================================================
# Keys, and signatures made here
# ================================================================

# RSA keys of 2048 and 3072 bits made with OpenSSL for this test
# (public exponent 65537): the modulus and the private exponent.  They
# sign nothing else.
N2048: con
	"aa9d2c554f307c1ab45175d4858f17dbbfc31cf6d36d2650f8234ff09381f98f8d4508cf93f7c1c4d202c5e6945e8a8b" +
	"3346ec76a8640334929cd26efc7f7e16d6c4938a6087d3f520cfbadbe42261f206285a14f80fd9a0f4ceeeda60c7c3fa" +
	"ec904dfe978230cb23cde4bf4b72bd730b86cf55b4a73905dfb941ee6d24622a0e4f900e2cf4fb282b6f8d4bbb068f6b" +
	"a44ea255e346a2673249ee071e2b65cbaca1c289b07596e7b818a858ab16a3493dc401d6edb4d707bd1928ad2f96b3a4" +
	"7525ef94fb6c87c86866c0d866e47a515454cf0d0e0c81e682308cc0b5077f379df4f05c0ff3e7ac0fe26a3f05a754b1" +
	"f7e81cab069b2b775aa211cb756d2445";
D2048: con
	"0a52f9fa8c90f0c595e94301d1f62b79acf433d5bccc03504d7fa787f5891d2ea25c0dd12fd1437cb33f9f35997f520f" +
	"63d2341f6707ac48fb61397ba5545aaf2b9e58163ccaa359173bf2c0f9205a80707e731b073ac04ed4d98bcb13a5aaf6" +
	"8d679b0c9fa2ed6c71757554dd0e2ba82147ae56af9899e300db7f419c01a25df35220f9e401b0a957102cf77378f845" +
	"e2a6da86a77b68eda4acc6eae1d00a8043a3998251bf0607892500da637d6cfe852cb1e7b2eed071f4e26c1e50940af1" +
	"4e0758b2e1e37c4cda0f5b536e9f5afcbe83856ee30d00c99f954458ecb8258da7cefc6f816226156e34c217df44591a" +
	"9d6794c0646759d9acbc5295178bd639";
PSS2048: con
	"1497ad5997c2e377a79e16c80f9ebe30daf13a7c44fc9ed29bcefa2511b417c7428cbb2502a1c2df77c41c4f77a160b3" +
	"55726e454196e787e9621a3f185129cfe999313999fb868fc6fe13058c766028fd08a7808dfe73b66fe4271f25e72cf6" +
	"af55fea9146954e8b0087e5a255f5e3b6cf032bc15e955a24b7593a8ceb24882f7ced6e795117fe412d22c0864657c05" +
	"b987d585115c71409b4e301cc98810e97a588b86430481e052bcc7bb6d00e4020929e7fa9d3a4fbf6390259616af6cb0" +
	"9cd49fdbef0bd8ce96005cbde7a378c862f760f5e1016d23a75908cc41d39e59a3de264d6692b3b5db8d0cad7ec69b84" +
	"e4eccb94c503e33888c597e4bf61e87e";
PKCS2048: con
	"a8b62cc69eef24df467deddbacd97aec6319dd2712706d4037b8644cabf87be6d1f6e107b0539369471919875efa265d" +
	"d5102b13f55f7ba00c182103a8eb877da18e6eb263a64f5ab172dbb4416381984509ffb62d7297aac7d9959a80542292" +
	"f8510ec19474fd84d0aefd7941cf97a4b0cf12f22b78d7d06731a575b54ef91791f4e8c6e0a7cbd42477a7fa7099f853" +
	"1ba049e5e710a9d19e2235d1b7287db8b7ded79ab8d271b556cfb9100ff7b6dc2dfe948b558759c4a963a9241ce7e864" +
	"acb7e7b1240bdaaf6d3fe868696da2dfb1608569e9fff4d872b18a3983ab1498e792970e4beeefacc2dee7c1ee914ec9" +
	"8dddedbb01e10dc2a0647a22d3632280";
N3072: con
	"ce41ce9dfcff7e40cad0cfa99cc9d059b94e5b5ea63816e1e30c3c80800f822f16fe255f45d999d10ee370dece2ae0f7" +
	"1bd0ab3b70701504a2b6eceea639eeddc87f184e1c6f5de815567d4f9559b218d393cdcb2b54d6795b79c20803841b73" +
	"09bf6b002ae1c0dc878d7c59c27fe00f0ed1fe3efcb87d75c400e614c3dab88395cf7a34beff2cafc1082a466f068f22" +
	"a907bea73a768824234078ac01f4b6c004461c3712d7b636d7778ca5932ab8de39311d450282eabf6cff466ad3cdfb8e" +
	"57be90dabc89d499e9f9d97e5c5208d5fcd83e1c14fa6051a6432412fcd11624bcc1d2618919899934b2ee57eb3fefa7" +
	"3d654add97b8949a6a5e3f441411fd8d88026fdb9d232805f3378307e06b8945c9287e78807e4763b6b222e8d94cc855" +
	"2e31dc7bfabfe6d24f7ca8799f04288a0a205c013e40ee0ad722e772be6bc65291109286772ea6fef54ec61aae31891a" +
	"a2b4bc4361bf25dda5ea0d520a2e80d893dbb7f7165b7b46c9d002ea428d914911993842bf24b3eea4030f4fe8588fa7";
D3072: con
	"42ac511f0f0684086bc75e2984ee53f47d0b504be34d645036b5e0e4e5009e639c7a2118901acc372129f275838da6d5" +
	"1a5fb4ca6d093e32166b2d61e3c7fc682304ba959d697ea0a42d262ad0ab82ffb57d24dc1530c277ce53289eb08c46d7" +
	"44026593534950afb8fdca81b576e2b5db63945d46125933f55d19030360b39e8d91d8fe2df38cbd6f97b51ab98f143b" +
	"ef09fade51eeb9097d7fbcc2558b867bc1a5ec3efd4f4faea0ae1b7ff677abf4e1e5f78134539f90abaa455809099fd4" +
	"09b1029c23d8078ac8ff218c04204daf38dc99db7894405f4741cda79eaa9eb7c0c94fdca0a4d0e295af40f384bad453" +
	"b9536b26d18ede0947fdbb7438bafcc8a7942c4ce94afddde1302bc9ab45367391700af66a82b035f0272aa289d932b8" +
	"a79cfee09f4f03c059da349dcb78593d56a9f260d5b1eb892c7c51c12cc4f68548ae5886995098d317dc48fbfaf63284" +
	"df712da8d4d33fd68849753da16794402a0049b8960f7f80083d14986d4234262ae3138ac571e8968051aae3ea459a99";
PSS3072: con
	"3348b26b35d0b1ca08394dd1d3e5321b4e0f70f4bd88e9a30f9fb82e77f733ee28722f8df694d782cdfac8f8587cf31e" +
	"ff46da94aa389b7c761580e7fc2a90c6f889383b8ea912dcfe16ed289bd0c87751b9e8f16bfe3fa123f8762c97f0bb41" +
	"e3496fb570ade828c4f5b3f83ddb123553d59440ec35ae4a102965048da105c859905ee78d01fb01fde59dafc32c4497" +
	"a966379d0d7b01c13cdf7c534700069723801ea87344dc31e9e52f7ce57db53a50f5598d26e15c1397fc742183f33d2c" +
	"b66e2c181f79f9bf293fbce628894e4e6e6086faf7747ebfb986dee6f44ebe55d67168896d78b213555602ef3c620ee1" +
	"a682e6bfea1664633abebe9d2b4991dc86b2bd1ae1e921900b5d8523280873cc06e48e05dc533c8c7a7dd1504a49cc25" +
	"d517887745c0c6362c93117ea649c30b00dbf374f670c17ad2c55b74eb3495afe978b5b79fe14482b43df0b5fb5ccf3e" +
	"0c59e91da67998104cd53097272e70f561b46eedb3720895d19f0983419a5b222b9cebf5c636a08f7d73d16960282595";
PKCS3072: con
	"8b9bc34888708298673864401b4197e0d6163323e49e22996dd04e0cae9b0b2fed0d4135e95223b37de9062e4543a93d" +
	"4056e147098bd4282917bc9371a37cd5651c242db9e580505344feb5770f586b34270db8649b94f77d6d82f604d4baaf" +
	"a5f2c13f70157f21ecefadf4c1406f8fa87c770601b2d7dc85005da34658432cde10320ffba7762ff412ded48210dba1" +
	"e11207686e03ea250583395d27e346ca3aa98aac19390e97accfd9a1ed49a721505075da1c9ff3917b6f2227710fd7e5" +
	"46910e2cce71574aad10c69f19fdecd35089997794ad242c28d89d28ce9a79a4386dd3933ecfa03bbe6d5b94486352cf" +
	"95168d36963881175b1529456078c0d91023b9f3f049cff2568b85d92ab9f69b04bcf566a4ed054b1b07c7662f93b442" +
	"9278e49cdd5d8fa4249d93a8ce9352175ad09f4f7f1a40b8d086df8c180186e87195b2a9920d81ca4b5cbaac5ca365c5" +
	"f3ee6aa1383060612b6e733931d668dfae3d7d469dad3209f27bf4aea1220136f4e36e87f429c0d2e9df2fef7b83c6a9";

E65537 := array[] of {byte 1, byte 0, byte 1};

# OpenSSL's signatures of KAMSG by those keys: RSA-PSS with SHA-256 by
# the first and SHA-384 by the second, MGF1 with the same hash and a
# salt of the digest's length; PKCS #1 v1.5 with the same hashes
KAMSG: con "InferNode tlssig_test: a known answer";

Key: adt {
	what:	string;
	curve:	int;		# 32, 48; 0: RSA
	bits:	int;		# an RSA modulus's
	spki:	array of byte;
	priv:	array of byte;	# EC: the scalar
	n, d:	ref IPint;	# RSA
};

keys: array of ref Key;		# P-256, P-384, RSA 2048, RSA 3072
others: array of ref Key;	# another of each EC kind

eckey(curve: int): ref Key
{
	k := ref Key;
	k.curve = curve;
	if(curve == 32) {
		(priv, pub) := keyring->p256_keygen();
		k.what = "a P-256 key";
		k.priv = priv;
		k.spki = ecspki(keyring->p256_point_bytes(pub));
	} else {
		(priv, pub) := keyring->p384_keygen();
		k.what = "a P-384 key";
		k.priv = priv;
		k.spki = ecspki(pub);
	}
	return k;
}

rsakey(bits: int, n, d: string): ref Key
{
	k := ref Key;
	k.what = sys->sprint("an RSA key of %d bits", bits);
	k.bits = bits;
	k.n = IPint.bebytestoip(hex(n));
	k.d = IPint.bebytestoip(hex(d));
	k.spki = rsaspki(hex(n), E65537);
	return k;
}

makekeys()
{
	keys = array[] of {eckey(32), eckey(48), rsakey(2048, N2048, D2048), rsakey(3072, N3072, D3072)};
	others = array[] of {eckey(32), eckey(48)};
}

# the first of the keys a scheme takes
keyfor(k: ref Known): ref Key
{
	for(i := 0; i < len keys; i++)
		if(takes(k, keys[i]))
			return keys[i];
	return nil;
}

takes(k: ref Known, key: ref Key): int
{
	if(k.curve != 0)
		return key.curve == k.curve;
	return key.curve == 0 && key.bits >= k.minbits;
}

# DigestInfo's bytes before the digest (RFC 8017 9.2 note 1)
diprefix(hash: int): array of byte
{
	case hash {
	48 =>	return hex("3041300d060960864801650304020205000430");
	64 =>	return hex("3051300d060960864801650304020305000440");
	}
	return hex("3031300d060960864801650304020105000420");
}

# the RSA private operation on an encoded message, as a signature of
# the modulus's length
rsaop(key: ref Key, em: array of byte): array of byte
{
	s := IPint.bebytestoip(em).expmod(key.d, key.n).iptobebytes();
	k := key.bits / 8;
	sig := array[k] of {* => byte 0};
	sig[k - len s:] = s;
	return sig;
}

# EMSA-PKCS1-v1_5 (RFC 8017 9.2): 00 01 FF.. 00 DigestInfo
pkcs1em(k: int, di: array of byte): array of byte
{
	em := array[k] of {* => byte 16rFF};
	em[0] = byte 0;
	em[1] = byte 1;
	em[k - len di - 1] = byte 0;
	em[k - len di:] = di;
	return em;
}

mgf1(seed: array of byte, n, hash: int): array of byte
{
	mask := array[0] of byte;
	for(c := 0; len mask < n; c++)
		mask = cat(mask, digest(cat(seed, array[] of {byte (c >> 24), byte (c >> 16), byte (c >> 8), byte c}), hash));
	return mask[0:n];
}

# EMSA-PSS (RFC 8017 9.1.1) for a modulus of k bytes with its top bit
# set, a salt of saltlen bytes and trailer as its last byte
pssem(k: int, msg: array of byte, hash, saltlen, trailer: int): array of byte
{
	salt := array[saltlen] of {* => byte 16r5A};
	h := digest(cat(cat(array[8] of {* => byte 0}, digest(msg, hash)), salt), hash);
	db := array[k - hash - 1] of {* => byte 0};
	db[len db - saltlen - 1] = byte 1;
	db[len db - saltlen:] = salt;
	mask := mgf1(h, len db, hash);
	for(i := 0; i < len db; i++)
		db[i] ^= mask[i];
	db[0] &= byte 16r7F;
	return cat(cat(db, h), array[] of {byte trailer});
}

# A signature of msg for scheme k by key, made here
sigfor(k: ref Known, key: ref Key, msg: array of byte): array of byte
{
	if(k.curve != 0) {
		d := digest(msg, k.hash);
		if(key.curve == 32)
			return dersig(keyring->p256_ecdsa_sign(key.priv, d));
		return dersig(keyring->p384_ecdsa_sign(key.priv, d));
	}
	if(k.pss)
		return rsaop(key, pssem(key.bits / 8, msg, k.hash, k.hash, 16rBC));
	return rsaop(key, pkcs1em(key.bits / 8, cat(diprefix(k.hash), digest(msg, k.hash))));
}

MSG: con "what a scheme is given to sign: a TLS transcript's hash in its frame, or a certificate's body";

# ================================================================
# Tests
# ================================================================

# CNSA's schemes (RFC 9151 5), as the common profile names them for
# the core
CNSASIGS: con "ecdsa-p384-sha384 ecdsa-p384-sha512 rsa-pkcs1-sha384-3072 rsa-pkcs1-sha512-3072 rsa-pss-sha384-3072";

# every scheme the tree builds is there, under its name, with its id,
# algorithm and place in TLS 1.3; and CNSA's are all there
testPresent(t: ref T)
{
	for(i := 0; i < len known; i++) {
		k := ref known[i];
		p := piece(t, k.name);
		t.asserteq(p.m->id(), k.id, k.name + ": its id");
		t.assertseq(p.m->oid(), k.oid, k.name + ": its X.509 algorithm");
		t.asserteq(p.m->tls13(), k.tls13, k.name + ": whether a TLS 1.3 CertificateVerify may use it");
		t.asserteq(named(CNSASIGS, k.name), k.cnsa, k.name + ": whether it is CNSA's");
	}
	n := 0;
	for(l := pieces; l != nil; l = tl l) {
		if((hd l).k == nil)
			t.log((hd l).name + ": a scheme this test knows nothing of");
		n += named(CNSASIGS, (hd l).name);
	}
	t.asserteq(n, 5, "CNSA's five schemes are there");
}

named(s, word: string): int
{
	for(i := 0; i < len s; i++) {
		for(j := i; j < len s && s[j] != ' '; j++)
			;
		if(s[i:j] == word)
			return 1;
		i = j;
	}
	return 0;
}

# Each scheme verifies a signature made for it, and refuses it once
# anything is changed
testVerify(t: ref T)
{
	msg := array of byte MSG;
	for(l := pieces; l != nil; l = tl l) {
		p := hd l;
		if(p.k == nil)
			continue;
		key := keyfor(p.k);
		sig := sigfor(p.k, key, msg);
		t.assertnil(p.m->key(key.spki), p.name + " takes " + key.what);
		t.assertnil(p.m->verify(key.spki, msg, sig), p.name + ": a signature made for it verifies");
		for(i := 0; i < len msg; i += 17) {
			m := copy(msg);
			m[i] ^= byte 1;
			t.assertnotnil(p.m->verify(key.spki, m, sig), sys->sprint("%s: byte %d of the message changed", p.name, i));
		}
		t.assertnotnil(p.m->verify(key.spki, msg[0:len msg - 1], sig), p.name + ": the message a byte short");
		t.assertnotnil(p.m->verify(key.spki, array[0] of byte, sig), p.name + ": an empty message");
		for(i = 0; i < len sig; i += 1 + len sig / 23) {
			s := copy(sig);
			s[i] ^= byte 16r10;
			t.assertnotnil(p.m->verify(key.spki, msg, s), sys->sprint("%s: byte %d of the signature changed", p.name, i));
		}
		s := copy(sig);
		s[len s - 1] ^= byte 1;
		t.assertnotnil(p.m->verify(key.spki, msg, s), p.name + ": the signature's last bit changed");
		t.assertnotnil(p.m->verify(key.spki, msg, sig[0:len sig - 1]), p.name + ": the signature a byte short");
		t.assertnotnil(p.m->verify(key.spki, msg, cat(sig, array[] of {byte 0})), p.name + ": a byte after the signature");
		t.assertnotnil(p.m->verify(key.spki, msg, array[0] of byte), p.name + ": an empty signature");
		t.assertnotnil(p.m->verify(key.spki, msg, nil), p.name + ": no signature");
		t.assertnotnil(p.m->verify(nil, msg, sig), p.name + ": no key");
		if(p.k.curve != 0) {
			o := others[p.k.curve == 48];
			t.assertnotnil(p.m->verify(o.spki, msg, sig), p.name + ": another key of its curve");
			t.assertnil(p.m->verify(o.spki, msg, sigfor(p.k, o, msg)), p.name + ": which has signatures of its own");
		}
	}
}

# The schemes that sign: their signature verifies, by them and by the
# libsec verifier directly; two of one message differ or not, but
# both verify; the others sign with nothing
testSign(t: ref T)
{
	msg := array of byte MSG;
	nsign := 0;
	for(l := pieces; l != nil; l = tl l) {
		p := hd l;
		if(p.k == nil)
			continue;
		if(!p.k.signs) {
			for(i := 0; i < 2; i++) {
				t.asserteq(p.m->signs(keys[i].priv), 0, p.name + " signs with no " + keys[i].what[2:]);
				t.assert(p.m->sign(keys[i].priv, msg) == nil, p.name + ": and gives no signature");
			}
			continue;
		}
		nsign++;
		key := keyfor(p.k);
		t.asserteq(p.m->signs(key.priv), 1, p.name + " signs with " + key.what);
		sig := p.m->sign(key.priv, msg);
		if(sig == nil) {
			t.error(p.name + ": no signature");
			continue;
		}
		t.assertnil(p.m->verify(key.spki, msg, sig), p.name + ": its signature verifies");
		sig2 := p.m->sign(key.priv, msg);
		t.assert(sig2 != nil && p.m->verify(key.spki, msg, sig2) == nil, p.name + ": and a second");
		m := copy(msg);
		m[0] ^= byte 16r80;
		t.assertnotnil(p.m->verify(key.spki, m, sig), p.name + ": not of another message");
		t.assertnotnil(p.m->verify(others[p.k.curve == 48].spki, msg, sig), p.name + ": not under another key");
		s := copy(sig);
		s[len s / 2] ^= byte 4;
		t.assertnotnil(p.m->verify(key.spki, msg, s), p.name + ": not with a bit changed");
		# the other curve's scalar, a short one, a long one, none
		other := keys[p.k.curve == 32].priv;
		t.asserteq(p.m->signs(other), 0, p.name + " does not sign with the other curve's key");
		t.assert(p.m->sign(other, msg) == nil, p.name + ": and gives no signature with it");
		short := key.priv[0:len key.priv - 1];
		long := cat(key.priv, array[] of {byte 1});
		t.assert(!p.m->signs(short) && p.m->sign(short, msg) == nil, p.name + ": nor with a key a byte short");
		t.assert(!p.m->signs(long) && p.m->sign(long, msg) == nil, p.name + ": nor a byte long");
		t.assert(!p.m->signs(nil) && p.m->sign(nil, msg) == nil, p.name + ": nor with none");
	}
	t.asserteq(nsign, 2, "two schemes sign: ECDSA by P-256 with SHA-256 and by P-384 with SHA-384");
}

# A key of another kind, on another curve or under the scheme's size:
# key says why not, and verify the same, of a signature that would be
# good under a key the scheme takes
testWrongKey(t: ref T)
{
	msg := array of byte MSG;
	for(l := pieces; l != nil; l = tl l) {
		p := hd l;
		if(p.k == nil)
			continue;
		sig := sigfor(p.k, keyfor(p.k), msg);
		for(i := 0; i < len keys; i++) {
			key := keys[i];
			e := p.m->key(key.spki);
			if(takes(p.k, key)) {
				t.assertnil(e, p.name + " takes " + key.what);
				continue;
			}
			t.assertnotnil(e, p.name + " does not take " + key.what);
			t.assertseq(p.m->verify(key.spki, msg, sig), e, p.name + ": nor verify with it, for the same reason");
			# a signature of the key's own kind, under the scheme's hash
			if(key.curve != 0 && p.k.curve != 0) {
				own := *p.k;
				own.curve = key.curve;
				t.assertseq(p.m->verify(key.spki, msg, sigfor(ref own, key, msg)), e,
					p.name + ": nor a signature that key did make");
			}
		}
		if(p.k.curve != 0) {
			t.assert(contains(p.m->key(keys[2].spki), "not an EC key"), p.name + ": an RSA key is not an EC key");
			t.assert(contains(p.m->key(keys[p.k.curve == 32].spki), sys->sprint("not on P-%d", 8 * p.k.curve)),
				p.name + ": the other curve's key is not on its curve");
		} else {
			t.assert(contains(p.m->key(keys[0].spki), "not an RSA key"), p.name + ": an EC key is not an RSA key");
			if(p.k.minbits > 2048)
				t.assert(contains(p.m->key(keys[2].spki), sys->sprint("under %d bits", p.k.minbits)),
					p.name + ": a key of 2048 bits is under its size");
		}
	}
}

# What is no key, or no key any scheme takes: refused by every scheme,
# each time for a reason.  The last of each is whether it is an RSA
# key in its form, whose fault only a scheme for RSA keys finds.
testNoKey(t: ref T)
{
	msg := array of byte MSG;
	n := hex(N2048);
	p256 := array[65] of {* => byte 7};
	p256[0] = byte 4;
	(nil, pub) := keyring->p384_keygen();
	(nil, q) := keyring->p256_keygen();
	pt := keyring->p256_point_bytes(q);
	compressed := copy(pt[0:33]);
	compressed[0] = byte 2;
	hybrid := copy(pt);
	hybrid[0] = byte 6;
	rsabits := tlv(16r30, cat(derint(n), derint(E65537)));
	even := copy(n);
	even[len even - 1] &= byte 16rFE;
	bad := array[] of {
		("no bytes", array[0] of byte, "syntax", 0),
		("bytes that are no DER", array[40] of {* => byte 16rA5}, "syntax", 0),
		("a SEQUENCE of one", tlv(16r30, tlv(16r30, hex(O_RSA + NULL))), "syntax", 0),
		("a SubjectPublicKeyInfo with a byte after it", cat(keys[0].spki, array[] of {byte 0}), "syntax", 0),
		("a bit string with unused bits", tlv(16r30, cat(tlv(16r30, hex(O_EC + O_P256)), tlv(16r03, cat(array[] of {byte 1}, pt)))), "syntax", 0),
		("an RSA key without NULL parameters", spki(O_RSA, "", rsabits), "NULL", 0),
		("an RSA key with a curve for parameters", spki(O_RSA, O_P256, rsabits), "NULL", 0),
		("an RSA key of 1024 bits", rsaspki(n[0:128], E65537), "under 2048", 1),
		("an RSA key with an even modulus", rsaspki(even, E65537), "even modulus", 1),
		("an RSA key with exponent 1", rsaspki(n, array[] of {byte 1}), "exponent", 1),
		("an RSA key with an even exponent", rsaspki(n, array[] of {byte 1, byte 0, byte 0}), "exponent", 1),
		("an RSA key with an exponent of 33 bits", rsaspki(hex(N3072), array[] of {byte 1, byte 0, byte 0, byte 0, byte 1}), "exponent past 32 bits", 1),
		("an RSA key with a negative modulus", spki(O_RSA, NULL, tlv(16r30, cat(tlv(16r02, n), derint(E65537)))), "rsa public key", 1),
		("an RSA key under RSASSA-PSS's identifier", spki("06092a864886f70d01010a", "", rsabits), "unsupported algorithm", 0),
		("an EC key with no curve named", spki(O_EC, "", pt), "no curve", 0),
		("an EC key with NULL for a curve", spki(O_EC, NULL, pt), "named curve", 0),
		("an EC key on secp256k1", spki(O_EC, O_K256, pt), "unsupported curve", 0),
		("an EC key on P-521", spki(O_EC, O_P521, array[133] of {* => byte 4}), "unsupported curve", 0),
		("a P-384 point named P-256", spki(O_EC, O_P256, pub), "point of its curve", 0),
		("a P-256 point named P-384", spki(O_EC, O_P384, pt), "point of its curve", 0),
		("a compressed point", spki(O_EC, O_P256, compressed), "point of its curve", 0),
		("a point in hybrid form", spki(O_EC, O_P256, hybrid), "point of its curve", 0),
		("an EC key under ECDSA's identifier", spki("06082a8648ce3d040302", O_P256, pt), "unsupported algorithm", 0),
	};
	for(l := pieces; l != nil; l = tl l) {
		p := hd l;
		if(p.k == nil)
			continue;
		sig := sigfor(p.k, keyfor(p.k), msg);
		for(i := 0; i < len bad; i++) {
			(what, b, why, rsa) := bad[i];
			# an RSA key that is none is, to an ECDSA scheme, not an EC key
			if(rsa && p.k.curve != 0)
				why = "not an EC key";
			e := p.m->key(b);
			t.assert(contains(e, why), sys->sprint("%s refuses %s, saying why: %s", p.name, what, e));
			t.assertseq(p.m->verify(b, msg, sig), e, p.name + ": and verify the same, of " + what);
		}
		t.assertnotnil(p.m->key(nil), p.name + " refuses no key at all");
		# a point of the right length that is not on the curve is a
		# key by its bytes, and verifies nothing
		if(p.k.curve == 32) {
			t.assertnil(p.m->key(spki(O_EC, O_P256, p256)), p.name + ": a point's bytes are not checked by key");
			t.assertnotnil(p.m->verify(spki(O_EC, O_P256, p256), msg, sig), p.name + ": and one off the curve verifies nothing");
		}
	}
}

# A signature for one scheme is another's only if they are one scheme
# with two rules for the key and both take it
testCross(t: ref T)
{
	msg := array of byte MSG;
	for(l := pieces; l != nil; l = tl l) {
		a := hd l;
		if(a.k == nil)
			continue;
		for(i := 0; i < len keys; i++) {
			key := keys[i];
			if(!takes(a.k, key))
				continue;
			sig := sigfor(a.k, key, msg);
			for(m := pieces; m != nil; m = tl m) {
				b := hd m;
				if(b.k == nil)
					continue;
				same := (a.k.curve != 0) == (b.k.curve != 0) && a.k.hash == b.k.hash && a.k.pss == b.k.pss;
				e := b.m->verify(key.spki, msg, sig);
				if(same && takes(b.k, key))
					t.assertnil(e, sys->sprint("%s's signature by %s is %s's too", a.name, key.what, b.name));
				else
					t.assertnotnil(e, sys->sprint("%s's signature by %s is not %s's", a.name, key.what, b.name));
			}
		}
	}
}

# ================================================================
# Known answers
# ================================================================

# RFC 6979 A.2.5 and A.2.6, as tls_crypto_test.b has them for libsec:
# the key's point, the message, r || s
Rfc6979: adt {
	scheme:	string;
	point:	string;
	msg:	string;
	sig:	string;
};

Q256: con "04" +
	"60fed4ba255a9d31c961eb74c6356d68c049b8923b61fa6ce669622e60f29fb6" +
	"7903fe1008b8bc99a41ae9e95628bc64f2f1b20c2d7e9f5177a3c294d4462299";
Q384: con "04" +
	"ec3a4e415b4e19a4568618029f427fa5da9a8bc4ae92e02e06aae5286b300c64def8f0ea9055866064a254515480bc13" +
	"8015d9b72d7d57244ea8ef9ac0c621896708a59367f9dfb9f54ca84b3f1c9db1288b231c3ae0d4fe7344fd2533264720";

rfc6979 := array[] of {
	Rfc6979("ecdsa-p256-sha256", Q256, "sample",
		"efd48b2aacb6a8fd1140dd9cd45e81d69d2c877b56aaf991c34d0ea84eaf3716" +
		"f7cb1c942d657c41d436c7a1b6e29f65f3e900dbb9aff4064dc4ab2f843acda8"),
	Rfc6979("ecdsa-p256-sha256", Q256, "test",
		"f1abb023518351cd71d881567b1ea663ed3efcf6c5132b354f28d3b0b7d38367" +
		"019f4113742a2b14bd25926b49c649155f267e60d3814b4c0cc84250e46f0083"),
	Rfc6979("ecdsa-p384-sha384", Q384, "sample",
		"94edbb92a5ecb8aad4736e56c691916b3f88140666ce9fa73d64c4ea95ad133c81a648152e44acf96e36dd1e80fabe46" +
		"99ef4aeb15f178cea1fe40db2603138f130e740a19624526203b6351d0a3a94fa329c145786e679e7b82c71a38628ac8"),
	Rfc6979("ecdsa-p384-sha384", Q384, "test",
		"8203b63d3c853e8d77227fb377bcf7b7b772e97892a80f36ab775d509d7a5feb0542a7f0812998da8f1dd3ca3cf023db" +
		"ddd0760448d42d8a43af45af836fce4de8be06b485e9b61b827c2f13173923e06a739f040649a667bf3b828246baa5a5"),
};

testRFC6979(t: ref T)
{
	for(i := 0; i < len rfc6979; i++) {
		v := rfc6979[i];
		p := piece(t, v.scheme);
		key := ecspki(hex(v.point));
		sig := dersig(hex(v.sig));
		what := sys->sprint("%s: RFC 6979's signature of \"%s\"", v.scheme, v.msg);
		t.assertnil(p.m->verify(key, array of byte v.msg, sig), what);
		t.assertnotnil(p.m->verify(key, array of byte (v.msg + "s"), sig), what + ", not of another message");
		# and no other scheme's: another hash, or the other curve
		for(l := pieces; l != nil; l = tl l)
			if((hd l).name != v.scheme && (hd l).k != nil)
				t.assertnotnil((hd l).m->verify(key, array of byte v.msg, sig), what + " is not " + (hd l).name + "'s");
	}
}

# OpenSSL's RSA signatures by the test's keys
testOpenSSLRSA(t: ref T)
{
	msg := array of byte KAMSG;
	vec := array[] of {
		("rsa-pss-sha256", 2, PSS2048, 1),
		("rsa-pss-sha384", 3, PSS3072, 1),
		("rsa-pss-sha384-3072", 3, PSS3072, 1),
		("rsa-pkcs1-sha256", 2, PKCS2048, 1),
		("rsa-pkcs1-sha384", 3, PKCS3072, 1),
		("rsa-pkcs1-sha384-3072", 3, PKCS3072, 1),
		# the same signatures, asked of the wrong scheme
		("rsa-pss-sha384", 2, PSS2048, 0),
		("rsa-pss-sha256", 3, PSS3072, 0),
		("rsa-pkcs1-sha256", 2, PSS2048, 0),
		("rsa-pss-sha256", 2, PKCS2048, 0),
		("rsa-pkcs1-sha512", 3, PKCS3072, 0),
		("rsa-pkcs1-sha384", 2, PKCS2048, 0),
	};
	for(i := 0; i < len vec; i++) {
		(name, k, sig, good) := vec[i];
		p := piece(t, name);
		e := p.m->verify(keys[k].spki, msg, hex(sig));
		if(good)
			t.assertnil(e, name + ": OpenSSL's signature by " + keys[k].what);
		else
			t.assertnotnil(e, name + ": a signature OpenSSL made for another scheme");
	}
}

readfile(path: string): array of byte
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return nil;
	(ok, d) := sys->fstat(fd);
	if(ok < 0)
		return nil;
	buf := array[int d.length] of byte;
	n := sys->readn(fd, buf, len buf);
	if(n <= 0)
		return nil;
	return buf[0:n];
}

# A certificate's signature, as a scheme is asked of it: the issuer's
# SubjectPublicKeyInfo, the signed bytes, the algorithm and the
# signature out of its BIT STRING
Cert: adt {
	spki:	array of byte;	# its own key
	issuer, subject:	string;
	tbs:	array of byte;
	oid:	string;
	sig:	array of byte;
};

cert(der: array of byte): ref Cert
{
	if(der == nil)
		return nil;
	(serr, s) := Signed.decode(der);
	if(serr != nil)
		return nil;
	(cerr, c) := Certificate.decode(s.tobe_signed);
	if(cerr != nil || len s.signature < 2 || s.signature[0] != byte 0)
		return nil;
	return ref Cert(c.subject_pkinfo.der, c.issuer.tostring(), c.subject.tostring(),
		s.tobe_signed, s.alg.oid.tostring(), s.signature[1:]);
}

# c's signature under the key in spki: the schemes with its algorithm
# that take the key verify it, the others with it do not, and at
# least one does.  The number that verified.
certsig(t: ref T, what: string, c: ref Cert, spki: array of byte): int
{
	n := 0;
	for(l := pieces; l != nil; l = tl l) {
		p := hd l;
		if(p.m->oid() != c.oid)
			continue;
		e := p.m->verify(spki, c.tbs, c.sig);
		if(p.m->key(spki) == nil) {
			t.assertnil(e, what + ": " + p.name + " verifies it");
			n++;
		} else
			t.assertnotnil(e, what + ": " + p.name + " does not take its key");
		tbs := copy(c.tbs);
		tbs[len tbs / 2] ^= byte 1;
		t.assertnotnil(p.m->verify(spki, tbs, c.sig), what + ": " + p.name + " does not verify it changed");
	}
	return n;
}

# The certificates the tree keeps for the X.509 tests, each under its
# issuer's key: the algorithms a chain is signed with
testCertificates(t: ref T)
{
	pki := "/tests/certs/pki/";
	total := "/tests/certs/total/";
	vec := array[] of {
		(pki + "leaf.der", pki + "inter.der", "ecdsa-p256-sha256"),
		(pki + "inter.der", pki + "root.der", "ecdsa-p256-sha256"),
		(pki + "eleaf.der", pki + "eroot.der", "ecdsa-p384-sha256"),
		(pki + "rleaf.der", pki + "rroot.der", "rsa-pkcs1-sha512"),
		(total + "rsaleaf.der", total + "rsaroot.der", "rsa-pkcs1-sha256"),
	};
	for(i := 0; i < len vec; i++) {
		(child, issuer, scheme) := vec[i];
		c := cert(readfile(child));
		ic := cert(readfile(issuer));
		if(c == nil || ic == nil) {
			t.error("cannot read " + child + " or " + issuer);
			continue;
		}
		p := piece(t, scheme);
		t.assertseq(c.oid, p.m->oid(), child + " is signed with " + scheme + "'s algorithm");
		t.assertnil(p.m->verify(ic.spki, c.tbs, c.sig), child + ": " + scheme + " verifies it under its issuer's key");
		t.assert(certsig(t, child, c, ic.spki) >= 1, child + ": verified");
		# and not under its own key, which did not sign it
		t.assertnotnil(p.m->verify(c.spki, c.tbs, c.sig), child + ": not under its own key");
	}
}

# Every root of /lib/certs signed itself: by the algorithm it names,
# under its own key.  A root no scheme has the algorithm or the key
# for (SHA-1, P-521) is passed over.
testRoots(t: ref T)
{
	dir := "/lib/certs";
	(dirs, nil) := readdir->init(dir, Readdir->NAME|Readdir->COMPACT);
	nroot := 0;
	nok := 0;
	count: list of (string, int);
	for(i := 0; i < len dirs; i++) {
		n := dirs[i].name;
		if(len n <= 4 || n[len n-4:] != ".der")
			continue;
		c := cert(readfile(dir + "/" + n));
		if(c == nil || c.issuer != c.subject)
			continue;
		nroot++;
		took := 0;
		for(l := pieces; l != nil; l = tl l)
			if((hd l).m->oid() == c.oid && (hd l).m->key(c.spki) == nil) {
				took = 1;
				count = bump(count, (hd l).name);
			}
		if(!took) {
			t.log(n + ": no scheme for " + c.oid + " and its key");
			continue;
		}
		if(certsig(t, n, c, c.spki) >= 1)
			nok++;
	}
	for(; count != nil; count = tl count)
		t.log(sys->sprint("%s: %d roots", (hd count).t0, (hd count).t1));
	t.log(sys->sprint("%d self-signed roots, %d verified", nroot, nok));
	if(nroot == 0)
		t.skip("no roots in " + dir);
	t.assert(nok >= nroot / 2, sys->sprint("most roots of %s verify under their own keys: %d of %d", dir, nok, nroot));
}

bump(l: list of (string, int), name: string): list of (string, int)
{
	r: list of (string, int);
	found := 0;
	for(; l != nil; l = tl l) {
		(s, n) := hd l;
		if(s == name) {
			n++;
			found = 1;
		}
		r = (s, n) :: r;
	}
	if(!found)
		r = (name, 1) :: r;
	return r;
}

# ================================================================
# Encodings
# ================================================================

# An ECDSA signature is the one DER of its two numbers
testECDSAEncoding(t: ref T)
{
	msg := array of byte MSG;
	for(l := pieces; l != nil; l = tl l) {
		p := hd l;
		if(p.k == nil || p.k.curve == 0)
			continue;
		key := keyfor(p.k);
		n := p.k.curve;
		raw: array of byte;
		d := digest(msg, p.k.hash);
		# a signature whose r and s both have their top bits clear, so
		# that each case below changes the encoding and not the numbers
		for(;;) {
			if(n == 32)
				raw = keyring->p256_ecdsa_sign(key.priv, d);
			else
				raw = keyring->p384_ecdsa_sign(key.priv, d);
			if((int raw[0] & 16r80) == 0 && (int raw[n] & 16r80) == 0 && raw[0] != byte 0 && raw[n] != byte 0)
				break;
		}
		r := tlv(16r02, raw[0:n]);
		s := tlv(16r02, raw[n:]);
		t.assertnil(p.m->verify(key.spki, msg, tlv(16r30, cat(r, s))), p.name + ": the signature in DER");
		zero := array[] of {byte 0};
		long := cat(array[] of {byte 16r30, byte 16r81, byte (len r + len s)}, cat(r, s));
		rlong := cat(array[] of {byte 16r02, byte 16r81, byte n}, raw[0:n]);
		neg := copy(raw[0:n]);
		neg[0] |= byte 16r80;
		wide := cat(array[] of {byte 1}, raw[0:n]);
		bad := array[] of {
			("r padded with a zero byte", tlv(16r30, cat(tlv(16r02, cat(zero, raw[0:n])), s))),
			("s padded with two", tlv(16r30, cat(r, tlv(16r02, cat(zero, cat(zero, raw[n:])))))),
			("the SEQUENCE's length in the long form", long),
			("r's length in the long form", tlv(16r30, cat(rlong, s))),
			("a byte after the SEQUENCE", cat(tlv(16r30, cat(r, s)), zero)),
			("a byte after s, inside it", tlv(16r30, cat(cat(r, s), zero))),
			("three INTEGERs", tlv(16r30, cat(cat(r, s), tlv(16r02, array[] of {byte 1})))),
			("one INTEGER", tlv(16r30, r)),
			("r and s bare, as libsec takes them", raw),
			("a negative r", tlv(16r30, cat(tlv(16r02, neg), s))),
			("an r longer than the curve", tlv(16r30, cat(tlv(16r02, wide), s))),
			("an OCTET STRING for r", tlv(16r30, cat(tlv(16r04, raw[0:n]), s))),
			("a SET, not a SEQUENCE", tlv(16r31, cat(r, s))),
			("an empty r", tlv(16r30, cat(tlv(16r02, array[0] of byte), s))),
		};
		for(i := 0; i < len bad; i++) {
			(what, sig) := bad[i];
			e := p.m->verify(key.spki, msg, sig);
			t.assert(contains(e, "ECDSA signature"), sys->sprint("%s: %s refused as no signature: %s", p.name, what, e));
		}
		# r and s swapped is DER, and not the signature
		e := p.m->verify(key.spki, msg, tlv(16r30, cat(s, r)));
		t.assert(e != nil && !contains(e, "ECDSA signature:"), p.name + ": s and r swapped does not verify: " + e);
	}
}

# RSA PKCS #1 v1.5: the block is 00 01, FF to fill, 00 and the
# DigestInfo with its NULL, and the signature a number under the
# modulus, of its length
testPKCS1Encoding(t: ref T)
{
	msg := array of byte MSG;
	for(l := pieces; l != nil; l = tl l) {
		p := hd l;
		if(p.k == nil || p.k.curve != 0 || p.k.pss)
			continue;
		key := keyfor(p.k);
		k := key.bits / 8;
		di := cat(diprefix(p.k.hash), digest(msg, p.k.hash));
		good := pkcs1em(k, di);
		t.assertnil(p.m->verify(key.spki, msg, rsaop(key, good)), p.name + ": the block as RFC 8017 has it");
		# DigestInfo with no NULL after the hash's identifier: two
		# bytes fewer, the lengths that count them less by two
		nonull := cat(copy(di[0:17 - 2]), di[17:]);
		nonull[1] -= byte 2;
		nonull[3] -= byte 2;
		type2 := copy(good);
		type2[1] = byte 2;
		type0 := copy(good);
		type0[1] = byte 0;
		ff := copy(good);
		ff[10] = byte 16rFE;
		early := copy(good);
		early[10] = byte 0;
		first := copy(good);
		first[0] = byte 1;
		# the padding eight bytes short and the digest's bytes moved
		# up, garbage after them: what a verifier that reads the
		# block instead of rebuilding it takes
		moved := array[k] of {* => byte 16r11};
		moved[0:] = good[0:k - len di - 9];
		moved[k - len di - 9] = byte 0;
		moved[k - len di - 8:] = di;
		other := pkcs1em(k, cat(diprefix(p.k.hash), digest(array of byte "another message", p.k.hash)));
		bad := array[] of {
			("a DigestInfo with no NULL", pkcs1em(k, nonull)),
			("the digest alone, no DigestInfo", pkcs1em(k, digest(msg, p.k.hash))),
			("block type 2", type2),
			("block type 0", type0),
			("a padding byte that is not FF", ff),
			("a zero byte in the padding", early),
			("a first byte that is not zero", first),
			("the DigestInfo moved up, bytes after it", moved),
			("another message's block", other),
		};
		for(i := 0; i < len bad; i++) {
			(what, em) := bad[i];
			t.assertnotnil(p.m->verify(key.spki, msg, rsaop(key, em)), p.name + ": " + what);
		}
		rsalengths(t, p, key, msg, rsaop(key, good));
	}
}

# A signature is as long as the modulus and a number below it
rsalengths(t: ref T, p: ref Piece, key: ref Key, msg, sig: array of byte)
{
	zero := array[] of {byte 0};
	t.assertnotnil(p.m->verify(key.spki, msg, cat(zero, sig)), p.name + ": a zero byte before the signature");
	if(sig[0] == byte 0)
		t.assertnotnil(p.m->verify(key.spki, msg, sig[1:]), p.name + ": the signature without its leading zero");
	# the same number plus the modulus: the same residue, another signature
	plus := IPint.bebytestoip(sig).add(key.n).iptobebytes();
	if(len plus == len sig)
		t.assertnotnil(p.m->verify(key.spki, msg, plus), p.name + ": the signature plus the modulus");
	t.assertnotnil(p.m->verify(key.spki, msg, key.n.iptobebytes()), p.name + ": the modulus as a signature");
	t.assertnotnil(p.m->verify(key.spki, msg, array[len sig] of {* => byte 0}), p.name + ": zero as a signature");
	t.assertnotnil(p.m->verify(key.spki, msg, array[len sig] of {* => byte 16rFF}), p.name + ": a signature of FF bytes");
}

# RSA-PSS: the salt is as long as the digest, the trailer BC, the mask
# and the padding whole
testPSSEncoding(t: ref T)
{
	msg := array of byte MSG;
	for(l := pieces; l != nil; l = tl l) {
		p := hd l;
		if(p.k == nil || !p.k.pss)
			continue;
		key := keyfor(p.k);
		k := key.bits / 8;
		h := p.k.hash;
		good := pssem(k, msg, h, h, 16rBC);
		t.assertnil(p.m->verify(key.spki, msg, rsaop(key, good)), p.name + ": a salt of the digest's length");
		otherhash := 32 + 48 - h;
		top := copy(good);
		top[0] |= byte 16r80;
		bad := array[] of {
			("a salt of no bytes", pssem(k, msg, h, 0, 16rBC)),
			("a salt a byte short", pssem(k, msg, h, h - 1, 16rBC)),
			("a salt a byte long", pssem(k, msg, h, h + 1, 16rBC)),
			("a salt of 20 bytes", pssem(k, msg, h, 20, 16rBC)),
			("a salt as long as fits", pssem(k, msg, h, k - h - 2, 16rBC)),
			("trailer CC", pssem(k, msg, h, h, 16rCC)),
			("another message's block", pssem(k, array of byte "another message", h, h, 16rBC)),
			("the other hash", pssem(k, msg, otherhash, otherhash, 16rBC)),
			("a PKCS #1 v1.5 block", pkcs1em(k, cat(diprefix(h), digest(msg, h)))),
		};
		for(i := 0; i < len bad; i++) {
			(what, em) := bad[i];
			t.assertnotnil(p.m->verify(key.spki, msg, rsaop(key, em)), p.name + ": " + what);
		}
		# the block's top bit, which the modulus's length leaves no room for
		if(IPint.bebytestoip(top).cmp(key.n) < 0)
			t.assertnotnil(p.m->verify(key.spki, msg, rsaop(key, top)), p.name + ": the block's top bit set");
		rsalengths(t, p, key, msg, rsaop(key, good));
	}
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	# every piece, as an exception has them (legacy(2)): a bare
	# emulator is in the core
	legacy := load Legacy Legacy->PATH;
	if(legacy == nil || (lerr := legacy->bind()) != nil)
		raise sys->sprint("fail:legacy pieces: %s: %r", lerr);
	keyring = load Keyring Keyring->PATH;
	readdir = load Readdir Readdir->PATH;
	asn1 = load ASN1 ASN1->PATH;
	x509 = load X509 X509->PATH;
	testing = load Testing Testing->PATH;
	if(testing == nil) {
		sys->fprint(sys->fildes(2), "cannot load testing module: %r\n");
		raise "fail:cannot load testing";
	}
	if(keyring == nil || readdir == nil || asn1 == nil || x509 == nil) {
		sys->fprint(sys->fildes(2), "tlssig_test: cannot load Keyring, Readdir, ASN1 or X509: %r\n");
		raise "fail:cannot load";
	}
	testing->init();
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);

	e := x509->init();
	if(e == nil)
		e = loadpieces();
	if(e != nil) {
		sys->fprint(sys->fildes(2), "tlssig_test: %s\n", e);
		raise "fail:cannot load the schemes";
	}
	makekeys();

	run("Present", testPresent);
	run("Verify", testVerify);
	run("Sign", testSign);
	run("WrongKey", testWrongKey);
	run("NoKey", testNoKey);
	run("Cross", testCross);
	run("RFC6979", testRFC6979);
	run("OpenSSLRSA", testOpenSSLRSA);
	run("Certificates", testCertificates);
	run("Roots", testRoots);
	run("ECDSAEncoding", testECDSAEncoding);
	run("PKCS1Encoding", testPKCS1Encoding);
	run("PSSEncoding", testPSSEncoding);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
