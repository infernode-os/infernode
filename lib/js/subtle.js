// The Web Cryptography API (W3C, level 2): crypto.subtle.  The arithmetic
// is Keyring's, by N.crypt (jscrypt.b); what is here is what surrounds
// it: algorithms' names and parameters, the keys, their formats.  P-521,
// which Keyring has not, is done here with BigInt; ML-KEM and ML-DSA (the
// community group's "modern algorithms") are jspq.b's.  Put into dom.js.

const {CryptoKey, SubtleCrypto, SUBTLECRYPTO, keyagain} = (() => {

const nosuch = (m) => domerr('NotSupportedError', m), opfailed = (m) => domerr('OperationError', m || 'The operation failed for an operation-specific reason');
const baddata = (m) => domerr('DataError', m || 'The key data is not valid.'), noaccess = (m) => domerr('InvalidAccessError', m), badusage = (m) => domerr('SyntaxError', m || 'Cannot create a key using the specified key usages.');
const crypt = (...a) => {
	const r = N.crypt(...a);
	return r === null || r === undefined ? null : r instanceof Uint8Array ? r : Uint8Array.from(r);
};
const cat = (...l) => {
	const r = new Uint8Array(l.reduce((n, x) => n + x.length, 0));
	let at = 0;
	for (const x of l) {
		r.set(x, at);
		at += x.length;
	}
	return r;
};
const eqbytes = (a, b) => {
	let d = a.length ^ b.length;
	for (let k = 0; k < a.length && k < b.length; k++)
		d |= a[k] ^ b[k];
	return d === 0;
};
const u32 = (n) => new Uint8Array([n >>> 24, n >>> 16, n >>> 8, n]);
const hexof = (b) => { let s = ''; for (const x of b) s += (x < 16 ? '0' : '') + x.toString(16); return s; };
const toint = (b) => b.length ? BigInt('0x' + hexof(b)) : 0n;
function frint(v, n) {	// n bytes of v, or as many as it needs
	let s = v.toString(16);
	if (s.length & 1)
		s = '0' + s;
	const l = s.length / 2, r = new Uint8Array(n === undefined ? l : n);
	for (let k = 0; k < l; k++)
		r[r.length - l + k] = parseInt(s.slice(2 * k, 2 * k + 2), 16);
	return r;
}
const B64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';
function tob64(b) {
	let s = '';
	for (let k = 0; k < b.length; k += 3) {
		const v = b[k] << 16 | (b[k + 1] || 0) << 8 | (b[k + 2] || 0);
		s += B64[v >> 18] + B64[v >> 12 & 63] + (k + 1 < b.length ? B64[v >> 6 & 63] : '') + (k + 2 < b.length ? B64[v & 63] : '');
	}
	return s;
}
function unb64(s, what) {
	if (typeof s !== 'string' || !/^[-_A-Za-z0-9]*$/.test(s) || s.length % 4 === 1)
		throw baddata(`The JWK member "${what}" could not be base64url decoded or contained padding.`);
	const r = new Uint8Array(Math.floor(s.length * 3 / 4));
	let v = 0, n = 0, at = 0;
	for (const c of s) {
		v = v << 6 | B64.indexOf(c);
		n += 6;
		if (n >= 8) {
			n -= 8;
			r[at++] = v >> n & 255;
			v &= (1 << n) - 1;
		}
	}
	return r;
}

// ---- what algorithms there are, and what each is asked with (18.2.2) ----

const HASHES = {'SHA-1': [20, 64], 'SHA-256': [32, 64], 'SHA-384': [48, 128], 'SHA-512': [64, 128]};
const bs = (v, what) => {
	if (!(v instanceof ArrayBuffer) && !ArrayBuffer.isView(v))
		throw new TypeError(`${what}: Not a BufferSource`);
	const w = ArrayBuffer.isView(v);
	if (!v.byteLength)	// (one that has been given away, too)
		return new Uint8Array(0);
	return new Uint8Array(w ? v.buffer : v, w ? v.byteOffset : 0, v.byteLength).slice();
};
const isbs = (v, what) => { if (!(v instanceof ArrayBuffer) && !ArrayBuffer.isView(v)) throw new TypeError(`${what}: Not a BufferSource`); return v; };	// (what is in it is read once the algorithm has been)
const within = (max) => (v, what) => {
	const n = Number(v);
	if (!Number.isFinite(n) || Math.trunc(n) < 0 || Math.trunc(n) > max)
		throw new TypeError(`${what}: Outside of numeric range`);
	return Math.trunc(n) + 0;
};
const octet = within(255), ushort = within(65535), ulong = within(0xffffffff);
const bigint = (v, what) => { if (!(v instanceof Uint8Array)) throw new TypeError(`${what}: Not a Uint8Array`); return v.slice(); };
const iskey = (v, what) => { if (!(v instanceof CryptoKey)) throw new TypeError(`${what}: Not a CryptoKey`); return v; };
const hashid = (v) => v;	// (looked for once the rest has been read)
// a member's name with ! must be there; those of a dictionary's parent first, else by name
const PARAMS = {
	none: [], context: [['context', bs]], cbc: [['iv!', bs]], ctr: [['counter!', bs], ['length!', octet]], gcm: [['additionalData', bs], ['iv!', bs], ['tagLength', octet]],
	oaep: [['label', bs]], pss: [['saltLength!', ulong]], hash: [['hash!', hashid]], dh: [['public!', iskey]],
	hkdf: [['hash!', hashid], ['info!', bs], ['salt!', bs]], pbkdf2: [['hash!', hashid], ['iterations!', ulong], ['salt!', bs]],
	rsagen: [['modulusLength!', ulong], ['publicExponent!', bigint], ['hash!', hashid]], curve: [['namedCurve!', str]],
	aeslen: [['length!', ushort]], hmac: [['hash!', hashid], ['length', ulong]],
};
const RSAOPS = {sign: 'none', verify: 'none', generateKey: 'rsagen', importKey: 'hash', exportKey: 'none'};
const AESOPS = (p) => ({encrypt: p, decrypt: p, generateKey: 'aeslen', importKey: 'none', exportKey: 'none', 'get key length': 'aeslen'});
const ALGS = {
	'RSASSA-PKCS1-v1_5': RSAOPS, 'RSA-PSS': {...RSAOPS, sign: 'pss', verify: 'pss'},
	'RSA-OAEP': {encrypt: 'oaep', decrypt: 'oaep', generateKey: 'rsagen', importKey: 'hash', exportKey: 'none'},
	ECDSA: {sign: 'hash', verify: 'hash', generateKey: 'curve', importKey: 'curve', exportKey: 'none'},
	ECDH: {deriveBits: 'dh', generateKey: 'curve', importKey: 'curve', exportKey: 'none'},
	Ed25519: {sign: 'none', verify: 'none', generateKey: 'none', importKey: 'none', exportKey: 'none'},
	X25519: {deriveBits: 'dh', generateKey: 'none', importKey: 'none', exportKey: 'none'},
	'AES-CTR': AESOPS('ctr'), 'AES-CBC': AESOPS('cbc'), 'AES-GCM': AESOPS('gcm'),
	'ChaCha20-Poly1305': {encrypt: 'gcm', decrypt: 'gcm', generateKey: 'none', importKey: 'none', exportKey: 'none', 'get key length': 'none'},
	'AES-KW': {wrapKey: 'none', unwrapKey: 'none', generateKey: 'aeslen', importKey: 'none', exportKey: 'none', 'get key length': 'aeslen'},
	HMAC: {sign: 'none', verify: 'none', generateKey: 'hmac', importKey: 'hmac', exportKey: 'none', 'get key length': 'hmac'},
	'SHA-1': {digest: 'none'}, 'SHA-256': {digest: 'none'}, 'SHA-384': {digest: 'none'}, 'SHA-512': {digest: 'none'},
	HKDF: {deriveBits: 'hkdf', importKey: 'none', 'get key length': 'none'}, PBKDF2: {deriveBits: 'pbkdf2', importKey: 'none', 'get key length': 'none'},
};
// the post-quantum ones: ML-KEM's k and ML-DSA's set, and the hybrids, a
// curve's exchange beside ML-KEM (draft-irtf-cfrg-concrete-hybrid-kems)
const KEMS = {
	'ML-KEM-512': {k: 2, id: 1}, 'ML-KEM-768': {k: 3, id: 2}, 'ML-KEM-1024': {k: 4, id: 3},
	'MLKEM768-P256': {k: 3, curve: 'P-256', seed: 128, n: 65, label: 'MLKEM768-P256'},
	'MLKEM768-X25519': {k: 3, curve: 'X25519', seed: 32, n: 32, label: '\\.//^\\'},
	'MLKEM1024-P384': {k: 4, curve: 'P-384', seed: 48, n: 97, label: 'MLKEM1024-P384'},
};
const DSAS = {'ML-DSA-44': {set: 44, id: 17, pub: 1312}, 'ML-DSA-65': {set: 65, id: 18, pub: 1952}, 'ML-DSA-87': {set: 87, id: 19, pub: 2592}};
const KEMUSES = ['encapsulateKey', 'encapsulateBits', 'decapsulateKey', 'decapsulateBits'], iskem = (n) => Object.hasOwn(KEMS, n), isdsa = (n) => Object.hasOwn(DSAS, n);
for (const k in KEMS)
	ALGS[k] = {encapsulateBits: 'none', decapsulateBits: 'none', generateKey: 'none', importKey: 'none', exportKey: 'none'};
for (const k in DSAS)
	ALGS[k] = {sign: 'context', verify: 'context', generateKey: 'none', importKey: 'none', exportKey: 'none'};
const ALGNAMES = new Map(Object.keys(ALGS).map((k) => [k.toUpperCase(), k]));
function normalized(alg, op) {
	if (!isobj(alg))
		alg = {name: str(alg)};
	const given = alg.name;
	if (given === undefined)
		throw new TypeError('Algorithm: name: Missing or not a string');
	const name = ALGNAMES.get(str(given).replace(/[a-z]+/g, (s) => s.toUpperCase()));
	if (!name || !Object.hasOwn(ALGS[name], op))
		throw nosuch('Algorithm: Unrecognized name');
	const r = {name};
	for (const [k, of] of PARAMS[ALGS[name][op]]) {
		const must = k.endsWith('!'), m = must ? k.slice(0, -1) : k, v = alg[m];
		if (v === undefined) {
			if (must)
				throw new TypeError(`${name}: ${m}: Missing required property`);
			continue;
		}
		r[m] = of(v, `${name}: ${m}`);
	}
	if (r.hash !== undefined)
		r.hash = {name: normalized(r.hash, 'digest').name};
	return r;
}

// ---- keys ----

const USAGES = ['encrypt', 'decrypt', 'sign', 'verify', 'deriveKey', 'deriveBits', 'wrapKey', 'unwrapKey', ...KEMUSES];
class CryptoKey {
	#k; #alg; #use;
	constructor(k, type, extractable, algorithm, usages, data) {
		if (k !== KEY)
			throw new TypeError('Illegal constructor');
		this.#k = {type, extractable, algorithm, usages: USAGES.filter((u) => usages.includes(u)), data};
	}
	static _of(x) { return x.#k; }
	get type() { return this.#k.type; }
	get extractable() { return this.#k.extractable; }
	get algorithm() {
		if (!this.#alg) {
			const a = {...this.#k.algorithm};
			if (a.hash)
				a.hash = {...a.hash};
			if (a.publicExponent)
				a.publicExponent = a.publicExponent.slice();
			this.#alg = a;
		}
		return this.#alg;
	}
	get usages() { return this.#use || (this.#use = this.#k.usages.slice()); }
}
const slots = CryptoKey._of;
delete CryptoKey._of;
const keyagain = (x) => { const k = slots(x); return new CryptoKey(KEY, k.type, k.extractable, k.algorithm, k.usages, k.data); };	// (a clone's)
// what a key of each may be used for: public's, private's (or a secret's)
const MAY = {
	'RSASSA-PKCS1-v1_5': [['verify'], ['sign']], 'RSA-PSS': [['verify'], ['sign']], ECDSA: [['verify'], ['sign']], Ed25519: [['verify'], ['sign']],
	'RSA-OAEP': [['encrypt', 'wrapKey'], ['decrypt', 'unwrapKey']], ECDH: [[], ['deriveKey', 'deriveBits']], X25519: [[], ['deriveKey', 'deriveBits']],
	HMAC: [[], ['sign', 'verify']], 'AES-KW': [[], ['wrapKey', 'unwrapKey']], HKDF: [[], ['deriveKey', 'deriveBits']], PBKDF2: [[], ['deriveKey', 'deriveBits']],
};
for (const k of ['AES-CTR', 'AES-CBC', 'AES-GCM', 'ChaCha20-Poly1305'])
	MAY[k] = [[], ['encrypt', 'decrypt', 'wrapKey', 'unwrapKey']];
for (const k in KEMS)
	MAY[k] = [['encapsulateKey', 'encapsulateBits'], ['decapsulateKey', 'decapsulateBits']];
for (const k in DSAS)
	MAY[k] = [['verify'], ['sign']];
const within2 = (us, l) => { if (us.some((u) => !l.includes(u))) throw badusage(); };

// ---- DER ----

function der(tag, ...body) {
	const b = cat(...body), n = b.length;
	return cat(n < 128 ? [tag, n] : n < 256 ? [tag, 0x81, n] : n < 65536 ? [tag, 0x82, n >> 8, n & 255] : [tag, 0x83, n >> 16, n >> 8 & 255, n & 255], b);
}
const derint = (v) => { const b = frint(v); return der(2, b[0] & 0x80 ? [0] : [], b); };
class DER {	// strict: what is not DER is bad data
	constructor(b) { this.b = b; this.at = 0; }
	get more() { return this.at < this.b.length; }
	peek() { return this.b[this.at]; }
	next(tag) {
		const b = this.b;
		if (this.at + 2 > b.length || b[this.at] !== tag)
			throw baddata();
		let n = b[this.at + 1], at = this.at + 2;
		if (n & 0x80) {
			let k = n & 0x7f;
			if (k < 1 || k > 3 || at + k > b.length || b[at] === 0)
				throw baddata();
			for (n = 0; k > 0; k--)
				n = n * 256 + b[at++];
			if (n < 128)
				throw baddata();
		}
		if (at + n > b.length)
			throw baddata();
		this.at = at + n;
		return b.subarray(at, at + n);
	}
	in(tag) { return new DER(this.next(tag)); }
	int() {
		const b = this.next(2);
		if (!b.length || b[0] & 0x80 || b.length > 1 && b[0] === 0 && !(b[1] & 0x80))
			throw baddata();
		return toint(b);
	}
	bits() {
		const b = this.next(3);
		if (!b.length || b[0] !== 0)
			throw baddata();
		return b.slice(1);
	}
	end() { if (this.more) throw baddata(); }
}
const OID = {
	rsa: [42, 134, 72, 134, 247, 13, 1, 1, 1], ec: [42, 134, 72, 206, 61, 2, 1], Ed25519: [43, 101, 112], X25519: [43, 101, 110],
	'P-256': [42, 134, 72, 206, 61, 3, 1, 7], 'P-384': [43, 129, 4, 0, 34], 'P-521': [43, 129, 4, 0, 35],
};
for (const k in KEMS)
	if (KEMS[k].id)
		OID[k] = [96, 134, 72, 1, 101, 3, 4, 4, KEMS[k].id];
for (const k in DSAS)
	OID[k] = [96, 134, 72, 1, 101, 3, 4, 3, DSAS[k].id];
const oid = (k) => der(6, OID[k]);
const isoid = (b, k) => eqbytes(b, OID[k]);
const spki = (ids, bits) => der(0x30, der(0x30, ...ids), der(3, [0], bits));
const pkcs8 = (ids, key) => der(0x30, [2, 1, 0], der(0x30, ...ids), der(4, key));
function unspki(b) {	// the algorithm's fields, the key's bits
	const t = new DER(b), s = t.in(0x30);
	t.end();
	const ids = s.in(0x30), bits = s.bits();
	s.end();
	return [ids, bits];
}
function unpkcs8(b) {
	const t = new DER(b), s = t.in(0x30);
	t.end();
	const v = s.int();
	if (v !== 0n && v !== 1n)
		throw baddata();
	const ids = s.in(0x30), key = s.next(4);
	if (s.more && s.peek() === 0xa0)
		s.next(0xa0);
	if (s.more && s.peek() === 0x81)
		s.next(0x81);
	s.end();
	return [ids, key.slice()];
}

// ---- JSON Web Keys ----

const JWKSTR = ['alg', 'crv', 'd', 'dp', 'dq', 'e', 'k', 'kty', 'n', 'p', 'priv', 'pub', 'q', 'qi', 'use', 'x', 'y'];
function jwkof(o) {	// (Web IDL's dictionary)
	const r = {};
	for (const k of [...JWKSTR, 'ext', 'key_ops', 'oth'].sort()) {
		const v = o[k];
		if (v === undefined)
			continue;
		if (k === 'ext')
			r.ext = !!v;
		else if (k === 'key_ops' || k === 'oth') {
			if (!isobj(v) || typeof v[Symbol.iterator] !== 'function')
				throw new TypeError(`JsonWebKey: ${k}: Not a sequence`);
			r[k] = k === 'oth' ? [...v] : [...v].map(str);
		} else
			r[k] = str(v);
	}
	return r;
}
function checkjwk(j, kty, use, ext, usages) {
	if (j.kty !== kty)
		throw baddata('The JWK "kty" member was not "' + kty + '"');
	if (usages.length && j.use !== undefined && j.use !== use)
		throw baddata('The JWK "use" member was inconsistent with that specified by the Web Crypto call. The JWK usage must be a superset of those requested');
	if (j.key_ops !== undefined) {
		if (new Set(j.key_ops).size !== j.key_ops.length)
			throw baddata('The "key_ops" member of the JWK dictionary contains duplicate usages.');
		if (usages.some((u) => !j.key_ops.includes(u)))
			throw baddata('The JWK "key_ops" member was inconsistent with that specified by the Web Crypto call. The JWK usage must be a superset of those requested');
		if (j.use !== undefined && j.key_ops.some((u) => USAGES.includes(u) && (j.use === 'sig') !== (u === 'sign' || u === 'verify')))
			throw baddata();
	}
	if (j.ext === false && ext)
		throw baddata('The JWK "ext" member was inconsistent with that specified by the Web Crypto call');
}
const must = (j, k) => { if (j[k] === undefined) throw baddata(`The required JWK member "${k}" was missing`); return unb64(j[k], k); };

// ---- RSA ----

const expmod = (b, e, m) => toint(crypt('expmod', frint(b), frint(e), frint(m)));
const gcd = (a, b) => { while (b) [a, b] = [b, a % b]; return a; };
function inverse(a, m) {
	let [r, s, x, y] = [m, (a % m + m) % m, 0n, 1n];
	while (s) {
		const q = r / s;
		[r, s] = [s, r - q * s];
		[x, y] = [y, x - q * y];
	}
	return r === 1n ? (x % m + m) % m : 0n;
}
const bitlen = (v) => { const s = v.toString(16); return (s.length - 1) * 4 + parseInt(s[0], 16).toString(2).length; };
function rsaalg(a, d) {
	return {name: a.name, modulusLength: bitlen(d.n), publicExponent: frint(d.e), hash: a.hash};
}
function goodrsa(d) {
	if (d.n < 1n || !(d.n & 1n) || !(d.e & 1n) || d.e < 3n || d.e >= d.n || bitlen(d.n) > 16384)
		throw baddata();
	if (d.d !== undefined) {
		const {n, e, p, q, dp, dq, qi} = d;
		if (p * q !== n || dp !== undefined && (d.d % (p - 1n) !== dp || d.d % (q - 1n) !== dq || q * qi % p !== 1n) || (e * d.d - 1n) % (p - 1n) || (e * d.d - 1n) % (q - 1n))
			throw baddata();
		d.dp = d.d % (p - 1n);
		d.dq = d.d % (q - 1n);
		d.qi = inverse(q, p);
	}
	return d;
}
function rsaprivate(d, c) {
	if (c >= d.n)
		throw opfailed();
	const r = crypt('rsa', frint(d.n), frint(d.e), frint(d.d), frint(d.p), frint(d.q), frint(c));
	if (!r)
		throw opfailed();
	return toint(r);
}
const digest = (h, ...b) => crypt('hash', h, cat(...b));
function mgf1(h, seed, n) {
	const l = [];
	for (let k = 0, got = 0; got < n; k++) {
		l.push(digest(h, seed, u32(k)));
		got += HASHES[h][0];
	}
	return cat(...l).subarray(0, n);
}
const xor = (a, b) => a.map((x, k) => x ^ b[k]);
const HASHOID = {'SHA-1': [43, 14, 3, 2, 26], 'SHA-256': [96, 134, 72, 1, 101, 3, 4, 2, 1], 'SHA-384': [96, 134, 72, 1, 101, 3, 4, 2, 2], 'SHA-512': [96, 134, 72, 1, 101, 3, 4, 2, 3]};
function pkcs1(h, data, n) {	// EMSA-PKCS1-v1_5
	const t = der(0x30, der(0x30, der(6, HASHOID[h]), [5, 0]), der(4, digest(h, data)));
	if (n < t.length + 11)
		throw opfailed();
	return cat([0, 1], new Uint8Array(n - t.length - 3).fill(255), [0], t);
}
function pssencode(h, data, bits, slen) {
	const hl = HASHES[h][0], n = Math.ceil(bits / 8);
	if (n < hl + slen + 2)
		throw opfailed();
	const salt = Uint8Array.from(N.random(slen)), H = digest(h, new Uint8Array(8), digest(h, data), salt);
	const db = cat(new Uint8Array(n - slen - hl - 2), [1], salt), m = xor(db, mgf1(h, H, db.length));
	m[0] &= 255 >> 8 * n - bits;
	return cat(m, H, [0xbc]);
}
function pssverify(h, data, em, bits, slen) {
	const hl = HASHES[h][0], n = Math.ceil(bits / 8);
	if (n < hl + slen + 2 || em[n - 1] !== 0xbc)
		return false;
	const m = em.subarray(0, n - hl - 1), H = em.subarray(n - hl - 1, n - 1), top = 255 >> 8 * n - bits;
	if (m[0] & ~top)
		return false;
	const db = xor(m, mgf1(h, H, m.length)), at = n - hl - slen - 2;
	db[0] &= top;
	for (let k = 0; k < at; k++)
		if (db[k])
			return false;
	return db[at] === 1 && eqbytes(H, digest(h, new Uint8Array(8), digest(h, data), db.subarray(at + 1)));
}
function oaep(h, d, data, label) {
	const n = frint(d.n).length, hl = HASHES[h][0];
	if (data.length > n - 2 * hl - 2)
		throw opfailed();
	const db = cat(digest(h, label), new Uint8Array(n - data.length - 2 * hl - 2), [1], data), seed = Uint8Array.from(N.random(hl));
	const mdb = xor(db, mgf1(h, seed, db.length)), ms = xor(seed, mgf1(h, mdb, hl));
	return frint(expmod(toint(cat([0], ms, mdb)), d.e, d.n), n);
}
function unoaep(h, d, data, label) {
	const n = frint(d.n).length, hl = HASHES[h][0];
	if (data.length !== n || n < 2 * hl + 2)
		throw opfailed();
	const em = frint(rsaprivate(d, toint(data)), n), mdb = em.subarray(hl + 1), seed = xor(em.subarray(1, hl + 1), mgf1(h, mdb, hl));
	const db = xor(mdb, mgf1(h, seed, mdb.length)), lh = digest(h, label);
	let bad = em[0], at = 0, found = 0;
	for (let k = 0; k < hl; k++)
		bad |= db[k] ^ lh[k];
	for (let k = hl; k < db.length; k++) {	// (as long, wherever it is bad)
		const one = db[k] === 1 ? 1 : 0, zero = db[k] === 0 ? 1 : 0;
		at = found ? at : k;
		bad |= found | one | zero ? 0 : 1;
		found |= one;
	}
	if (bad || !found)
		throw opfailed();
	return db.slice(at + 1);
}

// ---- curves ----

const CURVES = {
	'P-256': {n: 32, p: 0xffffffff00000001000000000000000000000000ffffffffffffffffffffffffn, b: 0x5ac635d8aa3a93e7b3ebbd55769886bc651d06b0cc53b0f63bce3c3e27d2604bn, q: 0xffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551n,
		g: [0x6b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296n, 0x4fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5n]},
	'P-384': {n: 48, p: 0xfffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffeffffffff0000000000000000ffffffffn, b: 0xb3312fa7e23ee7e4988e056be3f82d19181d9c6efe8141120314088f5013875ac656398d8a2ed19d2a85c8edd3ec2aefn, q: 0xffffffffffffffffffffffffffffffffffffffffffffffffc7634d81f4372ddf581a0db248b0a77aecec196accc52973n,
		g: [0xaa87ca22be8b05378eb1c71ef320ad746e1d3b628ba79b9859f741e082542a385502f25dbf55296c3a545e3872760ab7n, 0x3617de4a96262c6f5d9e98bf9292dc29f8f41dbd289a147ce9da3113b5f0b8c00a60b1ce1d7e819d7a431d7c90ea0e5fn]},
	'P-521': {n: 66, p: (1n << 521n) - 1n, b: 0x0051953eb9618e1c9a1f929a21a0b68540eea2da725b99b315f3b8b489918ef109e156193951ec7e937b1652c0bd3bb1bf073573df883d2c34f1ef451fd46b503f00n, q: 0x01fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffa51868783bf2f966b7fcc0148f709a5d03bb5c9b8899c47aebb6fb71e91386409n,
		g: [0x00c6858e06b70404e9cd9e3ecb662395b4429c648139053fb521f828af606b4d3dbaa14b5e77efe75928fe1dc127a2ffa8de3348b3c1856a429bf97e7e31c2e5bd66n, 0x011839296a789a3bc0045c8a5fb42c7d1bd998f54449579b446817afbd17273e662c97ee72995ef42640c550b9013fad0761353c7086a272c24088be94769fd16650n]},
};
const mod = (a, p) => { a %= p; return a < 0n ? a + p : a; };
const curveof = (k) => { if (!Object.hasOwn(CURVES, k)) throw nosuch('Unrecognized namedCurve'); return CURVES[k]; };
const point = (c, x, y) => cat([4], frint(x, c.n), frint(y, c.n));
const coords = (c, b) => [toint(b.subarray(1, 1 + c.n)), toint(b.subarray(1 + c.n))];
const ysquared = (c, x) => mod(x * x * x - 3n * x + c.b, c.p);
function goodpoint(c, b) {	// uncompressed, of the curve, from either form
	if ((b[0] === 2 || b[0] === 3) && b.length === 1 + c.n) {
		const x = toint(b.subarray(1));
		if (x >= c.p)
			throw baddata();
		const v = ysquared(c, x);
		let y = expmod(v, (c.p + 1n) / 4n, c.p);
		if (y * y % c.p !== v)
			throw baddata();
		if (Number(y & 1n) !== (b[0] & 1))
			y = c.p - y;
		return point(c, x, y);
	}
	if (b[0] !== 4 || b.length !== 1 + 2 * c.n)
		throw baddata();
	const [x, y] = coords(c, b);
	if (x >= c.p || y >= c.p || y * y % c.p !== ysquared(c, x))
		throw baddata();
	return b.slice();
}
// k times a point, for P-521: Jacobian coordinates, an addition for each bit
function dbl(p, [x, y, z]) {
	if (!z)
		return [x, y, z];
	const d = z * z % p, g = y * y % p, b = x * g % p, a = 3n * (x - d) * (x + d) % p, x3 = mod(a * a - 8n * b, p);
	return [x3, mod(a * (4n * b - x3) - 8n * g * g, p), mod(2n * y * z, p)];
}
function addp(p, a, b) {
	if (!a[2])
		return b;
	if (!b[2])
		return a;
	const za = a[2] * a[2] % p, zb = b[2] * b[2] % p, u = a[0] * zb % p, v = b[0] * za % p, s = a[1] * b[2] % p * zb % p, t = b[1] * a[2] % p * za % p, h = mod(v - u, p), r = mod(t - s, p);
	if (!h)
		return r ? [1n, 1n, 0n] : dbl(p, a);
	const hh = h * h % p, hhh = h * hh % p, w = u * hh % p, x = mod(r * r - hhh - 2n * w, p);
	return [x, mod(r * (w - x) - s * hhh, p), a[2] * b[2] % p * h % p];
}
function times(c, k, [x, y]) {	// null: the point at infinity
	const p = c.p;
	let r = [[1n, 1n, 0n], [x, y, 1n]];
	for (let b = BigInt(8 * c.n) - 1n; b >= 0n; b--) {
		const s = addp(p, r[0], r[1]), bit = Number(k >> b & 1n);
		r = bit ? [s, dbl(p, r[1])] : [dbl(p, r[0]), s];
	}
	return affine(p, r[0]);
}
function affine(p, [x, y, z]) {
	if (!z)
		return null;
	const i = inverse(z, p), j = i * i % p;
	return [x * j % p, y * j % p * i % p];
}
function publicof(k, priv) {	// the point of a private number
	const c = CURVES[k], v = toint(priv);
	if (v < 1n || v >= c.q)
		throw baddata();
	if (k === 'P-521')
		return point(c, ...times(c, v, c.g));
	const x = toint(crypt('ecdh', k, priv, point(c, ...c.g))), y = expmod(ysquared(c, x), (c.p + 1n) / 4n, c.p), h = new Uint8Array(c.n).fill(7);
	const s = crypt('ecsign', k, priv, h);	// (which of the two it is, a signature tells)
	for (const w of [y, c.p - y])
		if (crypt('ecverify', k, point(c, x, w), h, s))
			return point(c, x, w);
	throw baddata();
}
function hashed(c, h, data) {	// the hash's leftmost bits, as long as the order
	let d = digest(h, data);
	if (d.length > c.n)
		d = d.subarray(0, c.n);
	return cat(new Uint8Array(c.n - d.length), d);
}
function ecsign(k, priv, h) {
	const c = CURVES[k];
	if (k !== 'P-521')
		return crypt('ecsign', k, priv, h);
	for (;;) {
		const n = below(c.q), r = times(c, n, c.g)[0] % c.q, s = mod(inverse(n, c.q) * (toint(h) + r * toint(priv)), c.q);
		if (r && s)
			return cat(frint(r, c.n), frint(s, c.n));
	}
}
function ecverify(k, pub, h, sig) {
	const c = CURVES[k];
	if (sig.length !== 2 * c.n)
		return false;
	const r = toint(sig.subarray(0, c.n)), s = toint(sig.subarray(c.n));
	if (r < 1n || r >= c.q || s < 1n || s >= c.q)
		return false;
	if (k !== 'P-521')
		return !!crypt('ecverify', k, pub, h, sig);
	const w = inverse(s, c.q), a = times(c, toint(h) * w % c.q, c.g), b = times(c, r * w % c.q, coords(c, pub));
	const p = !a ? b : !b ? a : affine(c.p, addp(c.p, [...a, 1n], [...b, 1n]));
	return !!p && p[0] % c.q === r;
}
function below(q) {	// a number from 1 to q-1
	for (;;) {
		const b = Uint8Array.from(N.random(frint(q).length));
		b[0] &= (1 << (bitlen(q) - 1) % 8 + 1) - 1;
		const v = toint(b);
		if (v && v < q)
			return v;
	}
}
// Ed25519's points of small order, by their y, whichever sign and way they are written
const LOWPOINTS = ['0'.repeat(64), '01' + '0'.repeat(62), 'ec' + 'f'.repeat(60) + '7f', 'ed' + 'f'.repeat(60) + '7f', 'ee' + 'f'.repeat(60) + '7f',
	'c7176a703d4dd84fba3c0b760d10670f2a2053fa2c39ccc64ec7fd7792ac037a', '26e8958fc2b227b045c3f489f2ef98f0d5dfac05d3c63339b13802886d53fc05'];
function lowpoint(b) {
	const c = b.slice();
	c[31] &= 0x7f;
	return LOWPOINTS.includes(hexof(c));
}
const NINE = new Uint8Array(32);
NINE[0] = 9;
function okpublic(name, seed) {
	if (name === 'X25519')
		return crypt('x25519', seed, NINE);
	// Ed25519's by way of Montgomery's u; the sign of x, a signature tells
	const p = (1n << 255n) - 19n, u = toint(crypt('x25519', crypt('hash', 'SHA-512', seed).subarray(0, 32), NINE).reverse()), y = mod((u - 1n) * inverse(u + 1n, p), p), r = frint(y, 32).reverse(), s = crypt('edsign', seed, r);
	if (!crypt('edverify', r, r.slice(), s)) {
		const m = r.slice();
		r[31] |= 0x80;
		if (!crypt('edverify', r, m, s))
			throw baddata();
	}
	return r;
}

// ---- ML-KEM, alone or beside a curve, and ML-DSA: a private key is its seed ----

const kempub = (k) => 384 * k + 32, kemct = (k) => k === 2 ? 768 : k === 3 ? 1088 : 1568;
const seedlength = (name) => iskem(name) && !KEMS[name].curve ? 64 : 32;
// what a seed is of: {pub, priv: the seed, and what the arithmetic takes}
function ofseed(name, seed) {
	if (isdsa(name)) {
		const a = DSAS[name], b = crypt('dsakey', String(a.set), seed);
		return {pub: b.slice(0, a.pub), priv: seed, sk: b.slice(a.pub)};
	}
	const a = KEMS[name], s = a.curve ? crypt('shake256', seed, u32(64 + a.seed)) : seed;
	const b = crypt('kemkey', String(a.k), s.slice(0, 64)), pub = b.slice(0, kempub(a.k)), sk = b.slice(pub.length);
	if (!a.curve)
		return {pub, priv: seed, sk};
	if (a.curve === 'X25519') {
		const t = s.slice(64);
		return {pub: cat(pub, crypt('x25519', t, NINE)), priv: seed, sk, t};
	}
	const c = CURVES[a.curve];
	for (let at = 64; at < s.length; at += c.n) {	// (the first that is a private number)
		const t = s.slice(at, at + c.n), v = toint(t);
		if (v && v < c.q)
			return {pub: cat(pub, publicof(a.curve, t)), priv: seed, sk, t};
	}
	throw opfailed();
}
// a public key's bytes, if they are one
function pqpublic(name, b) {
	if (isdsa(name)) {
		if (b.length !== DSAS[name].pub)
			throw baddata();
		return b;
	}
	const a = KEMS[name], n = kempub(a.k);
	if (b.length !== n + (a.n || 0) || !crypt('kemok', String(a.k), b.slice(0, n)))
		throw baddata();
	if (a.curve && a.curve !== 'X25519' && !(b[n] === 4 && goodpoint(CURVES[a.curve], b.slice(n))))
		throw baddata();
	return b;
}
const exchanged = (a, priv, pub) => {
	const s = a.curve === 'X25519' ? crypt('x25519', priv, pub) : crypt('ecdh', a.curve, priv, pub);
	if (!s || a.curve === 'X25519' && s.every((x) => x === 0))
		throw opfailed();
	return s;
};
const combined = (a, ss, t, ct, pub) => crypt('sha3-256', cat(ss, t, ct, pub, new TextEncoder().encode(a.label)));
function encapsulated(k) {	// what is sent, and the secret
	if (k.type !== 'public')
		throw noaccess('The requested operation is not valid for the provided key');
	const a = KEMS[k.algorithm.name], pub = k.data.pub, n = kempub(a.k), m = kemct(a.k), r = crypt('kem+', String(a.k), pub.slice(0, n), Uint8Array.from(N.random(32)));
	const ct = r.slice(0, m), ss = r.slice(m);
	if (!a.curve)
		return [ct, ss];
	const their = pub.slice(n);
	let t, mine;
	if (a.curve === 'X25519') {
		t = Uint8Array.from(N.random(32));
		mine = crypt('x25519', t, NINE);
	} else {
		const b = crypt('ecgen', a.curve), c = CURVES[a.curve];
		t = b.slice(0, c.n);
		mine = b.slice(c.n);
	}
	return [cat(ct, mine), combined(a, ss, exchanged(a, t, their), mine, their)];
}
function decapsulated(k, c) {
	if (k.type !== 'private')
		throw noaccess('The requested operation is not valid for the provided key');
	const a = KEMS[k.algorithm.name], d = k.data, m = kemct(a.k);
	if (c.length !== m + (a.n || 0))
		throw opfailed('The ciphertext is not as long as this algorithm\'s');
	const ss = crypt('kem-', String(a.k), d.sk, c.slice(0, m));
	if (!a.curve)
		return ss;
	const their = c.slice(m);
	if (a.curve !== 'X25519')
		try {
			goodpoint(CURVES[a.curve], their[0] === 4 ? their : []);
		} catch (x) {
			throw opfailed();
		}
	return combined(a, ss, exchanged(a, d.t, their), their, d.pub.slice(kempub(a.k)));
}
function pqimported(f, data, name, ext, us) {
	const [pubmay, may] = MAY[name], priv = f === 'pkcs8' || f === 'raw-seed' || f === 'jwk' && data.priv !== undefined;
	if (!['raw-public', 'raw-seed', 'jwk'].includes(f) && !(OID[name] && (f === 'spki' || f === 'pkcs8')))
		throw nosuch('Unsupported import key format for algorithm');
	within2(us, priv ? may : pubmay);
	let b = data, pub;
	if (f === 'jwk') {
		checkjwk(data, 'AKP', isdsa(name) ? 'sig' : 'enc', ext, us);
		if (data.alg !== name)
			throw baddata('The JWK "alg" member was inconsistent with that specified by the Web Crypto call');
		pub = must(data, 'pub');
		b = priv ? must(data, 'priv') : pub;
	} else if (f === 'spki' || f === 'pkcs8') {
		const [ids, k] = (priv ? unpkcs8 : unspki)(data);
		if (!isoid(ids.next(6), name))
			throw baddata();
		ids.end();
		b = k;
		if (priv) {	// (its seed; or its seed and what that makes; or only the last, which has no seed to give back)
			const t = new DER(k);
			if (t.peek() === 4)
				throw nosuch('A private key without its seed is not supported');
			const s = t.peek() === 0x30 ? t.in(0x30) : t;
			b = s.next(s === t ? 0x80 : 4).slice();
			const whole = s === t ? null : s.next(4);
			s.end();
			t.end();
			if (whole && (b.length !== seedlength(name) || !eqbytes(whole, ofseed(name, b).sk)))
				throw baddata();
		}
	}
	if (!priv)
		return new CryptoKey(KEY, 'public', ext, {name}, us, {pub: pqpublic(name, b.slice())});
	if (b.length !== seedlength(name))
		throw baddata();
	const d = ofseed(name, b.slice());
	if (pub && !eqbytes(pub, d.pub))
		throw baddata();
	return new CryptoKey(KEY, 'private', ext, {name}, us, d);
}
function pqexported(f, k) {
	const name = k.algorithm.name, d = k.data, ispub = k.type === 'public';
	if (f === 'jwk')
		return {key_ops: k.usages.slice(), ext: k.extractable, kty: 'AKP', alg: name, pub: tob64(d.pub), ...ispub ? {} : {priv: tob64(d.priv)}};
	if (!['raw-public', 'raw-seed'].includes(f) && !(OID[name] && (f === 'spki' || f === 'pkcs8')))
		throw nosuch('Unsupported export key format for algorithm');
	if (ispub !== (f === 'raw-public' || f === 'spki'))
		throw noaccess('The key is not of the expected type');
	if (f === 'spki')
		return spki([oid(name)], d.pub);
	if (f === 'pkcs8')
		return pkcs8([oid(name)], der(0x80, d.priv));
	return (ispub ? d.pub : d.priv).slice();
}

// ---- making keys (each algorithm's "generate key", "import key", "export key") ----

const CHACHA = 'ChaCha20-Poly1305', isaes = (n) => n.startsWith('AES-'), isrsa = (n) => n.startsWith('RSA'), isec = (n) => n === 'ECDSA' || n === 'ECDH', isokp = (n) => n.endsWith('25519');
const aeslength = (n) => n === 128 || n === 192 || n === 256;
const pairof = (ext, alg, us, pub, priv) => {
	const [a, b] = MAY[alg.name];
	return {publicKey: new CryptoKey(KEY, 'public', true, alg, us.filter((u) => a.includes(u)), pub), privateKey: new CryptoKey(KEY, 'private', ext, alg, us.filter((u) => b.includes(u)), priv)};
};
function generated(a, ext, us) {
	const name = a.name, may = MAY[name].flat();
	within2(us, may);
	if (isaes(name)) {
		if (!aeslength(a.length))
			throw opfailed('AES key length must be 128, 192 or 256 bits');
		return new CryptoKey(KEY, 'secret', ext, {name, length: a.length}, us, Uint8Array.from(N.random(a.length / 8)));
	}
	if (name === CHACHA)
		return new CryptoKey(KEY, 'secret', ext, {name}, us, Uint8Array.from(N.random(32)));
	if (name === 'HMAC') {
		const n = a.length === undefined ? HASHES[a.hash.name][1] * 8 : a.length;
		if (n === 0)
			throw opfailed('HMAC key length must not be zero');
		const k = Uint8Array.from(N.random(Math.ceil(n / 8)));
		if (n % 8)
			k[k.length - 1] &= 0xff00 >> n % 8;
		return new CryptoKey(KEY, 'secret', ext, {name, hash: a.hash, length: n}, us, k);
	}
	if (isrsa(name)) {
		const e = toint(a.publicExponent), bits = a.modulusLength;
		if (bits < 512 || bits > 16384 || bits % 8 || !(e & 1n) || e < 3n || bitlen(e) > 32)
			throw opfailed();
		for (;;) {
			const b = crypt('primes', u32(bits)), h = b.length / 2;
			let p = toint(b.subarray(0, h)), q = toint(b.subarray(h));
			if (p === q || gcd(e, p - 1n) !== 1n || gcd(e, q - 1n) !== 1n)
				continue;
			if (p < q)
				[p, q] = [q, p];
			const n = p * q, l = (p - 1n) * (q - 1n) / gcd(p - 1n, q - 1n), d = inverse(e, l);
			return pairof(ext, rsaalg(a, {n, e}), us, {n, e}, {n, e, d, p, q, dp: d % (p - 1n), dq: d % (q - 1n), qi: inverse(q, p)});
		}
	}
	if (isec(name)) {
		const c = curveof(a.namedCurve), alg = {name, namedCurve: a.namedCurve};
		let priv, pub;
		if (a.namedCurve === 'P-521') {
			priv = frint(below(c.q), c.n);
			pub = publicof(a.namedCurve, priv);
		} else {
			const b = crypt('ecgen', a.namedCurve);
			priv = b.slice(0, c.n);
			pub = b.slice(c.n);
		}
		return pairof(ext, alg, us, {pub}, {pub, priv});
	}
	if (iskem(name) || isdsa(name)) {
		const d = ofseed(name, Uint8Array.from(N.random(seedlength(name))));
		return pairof(ext, {name}, us, {pub: d.pub}, d);
	}
	const priv = Uint8Array.from(N.random(32)), pub = okpublic(name, priv);
	return pairof(ext, {name}, us, {pub}, {pub, priv});
}
const hashno = (h) => h === 'SHA-1' ? '1' : h.slice(4);
const jwkalg = (name, h) => name === 'HMAC' ? 'HS' + hashno(h) : name === 'RSA-OAEP' ? h === 'SHA-1' ? 'RSA-OAEP' : 'RSA-OAEP-' + hashno(h) : (name === 'RSA-PSS' ? 'PS' : 'RS') + hashno(h);
const sameformat = (f, secret) => f === 'raw-secret' && secret || f === 'raw-public' && !secret ? 'raw' : f;
function imported(f, data, a, ext, us) {
	if (iskem(a.name) || isdsa(a.name))
		return pqimported(f, data, a.name, ext, us);
	const name = a.name, [pubmay, may] = MAY[name], nofmt = () => nosuch('Unsupported import key format for algorithm');
	const secret = isaes(name) || name === 'HMAC' || name === 'HKDF' || name === 'PBKDF2' || name === CHACHA;
	if (name === CHACHA && f === 'raw')	// (the later algorithms have the longer name alone)
		throw nofmt();
	const fmt = sameformat(f, secret);
	if (secret) {
		if (name === 'HKDF' || name === 'PBKDF2') {
			if (fmt !== 'raw')
				throw nofmt();
			within2(us, may);
			if (ext)
				throw badusage(`${name} keys must set extractable to false`);
			return new CryptoKey(KEY, 'secret', false, {name}, us, data);
		}
		if (fmt !== 'raw' && fmt !== 'jwk')
			throw nofmt();
		within2(us, may);
		let k = data;
		if (fmt === 'jwk') {
			if (data.kty !== 'oct')
				throw baddata('The JWK "kty" member was not "oct"');
			k = must(data, 'k');
			if (isaes(name)) {
				if (!aeslength(k.length * 8))
					throw baddata();
				if (data.alg !== undefined && data.alg !== `A${k.length * 8}${name.slice(4)}`)
					throw baddata('The JWK "alg" member was inconsistent with that specified by the Web Crypto call');
			} else if (data.alg !== undefined && data.alg !== (name === CHACHA ? 'C20P' : jwkalg(name, a.hash.name)))
				throw baddata('The JWK "alg" member was inconsistent with that specified by the Web Crypto call');
			checkjwk(data, 'oct', isaes(name) || name === CHACHA ? 'enc' : 'sig', ext, us);
		}
		if (isaes(name)) {
			if (!aeslength(k.length * 8))
				throw baddata('AES key data must be 128, 192 or 256 bits');
			return new CryptoKey(KEY, 'secret', ext, {name, length: k.length * 8}, us, k);
		}
		if (name === CHACHA) {
			if (k.length !== 32)
				throw baddata('ChaCha20-Poly1305 key data must be 256 bits');
			return new CryptoKey(KEY, 'secret', ext, {name}, us, k);
		}
		let n = k.length * 8;
		if (n === 0)
			throw baddata('HMAC key data must not be empty');
		if (a.length !== undefined) {
			if (a.length > n || a.length <= n - 8)
				throw baddata('The optional HMAC key length must be shorter than the key data, and by no more than 7 bits.');
			n = a.length;
			if (n % 8)
				k[k.length - 1] &= 0xff00 >> n % 8;
		}
		return new CryptoKey(KEY, 'secret', ext, {name, hash: a.hash, length: n}, us, k);
	}
	let priv = fmt === 'pkcs8' || fmt === 'jwk' && data.d !== undefined;
	if (fmt !== 'jwk' && fmt !== 'pkcs8' && fmt !== 'spki' && (fmt !== 'raw' || isrsa(name)))
		throw nofmt();
	within2(us, priv ? may : pubmay);
	const make = (alg, d) => new CryptoKey(KEY, priv ? 'private' : 'public', ext, alg, us, d);
	if (isrsa(name)) {
		const d = {};
		if (fmt === 'jwk') {
			checkjwk(data, 'RSA', name === 'RSA-OAEP' ? 'enc' : 'sig', ext, us);
			if (data.alg !== undefined && data.alg !== jwkalg(name, a.hash.name))
				throw baddata('The JWK "alg" member was inconsistent with that specified by the Web Crypto call');
			d.n = toint(must(data, 'n'));
			d.e = toint(must(data, 'e'));
			if (priv) {
				if (data.oth !== undefined)
					throw baddata();
				for (const k of ['d', 'p', 'q', 'dp', 'dq', 'qi'])
					d[k] = toint(must(data, k));
			}
		} else {
			const [ids, b] = priv ? unpkcs8(data) : unspki(data);
			if (!isoid(ids.next(6), 'rsa'))
				throw baddata();
			ids.next(5);
			ids.end();
			const t = new DER(b), s = t.in(0x30);
			t.end();
			if (priv && s.int() !== 0n)
				throw baddata();
			for (const k of priv ? ['n', 'e', 'd', 'p', 'q', 'dp', 'dq', 'qi'] : ['n', 'e'])
				d[k] = s.int();
			s.end();
		}
		goodrsa(d);
		return make(rsaalg(a, d), d);
	}
	if (isec(name)) {
		const k = a.namedCurve;
		if (fmt === 'jwk') {
			checkjwk(data, 'EC', name === 'ECDH' ? 'enc' : 'sig', ext, us);
			if (data.crv !== k)
				throw baddata('The JWK "crv" member was inconsistent with that specified by the Web Crypto call');
			const c = curveof(k), x = must(data, 'x'), y = must(data, 'y');
			if (x.length !== c.n || y.length !== c.n)
				throw baddata('The JWK\'s "x" or "y" member defines an octet string of a length other than the curve\'s');
			if (name === 'ECDSA' && data.alg !== undefined && data.alg !== {'P-256': 'ES256', 'P-384': 'ES384', 'P-521': 'ES512'}[k])
				throw baddata();
			const pub = goodpoint(c, cat([4], x, y));
			if (!priv)
				return make({name, namedCurve: k}, {pub});
			const d = must(data, 'd');
			if (d.length !== c.n || !eqbytes(publicof(k, d), pub))
				throw baddata();
			return make({name, namedCurve: k}, {pub, priv: d});
		}
		const c = curveof(k), alg = {name, namedCurve: k};
		if (fmt === 'raw')
			return make(alg, {pub: goodpoint(c, data)});
		const [ids, b] = priv ? unpkcs8(data) : unspki(data);
		if (!isoid(ids.next(6), 'ec') || !isoid(ids.next(6), k))
			throw baddata();
		ids.end();
		if (!priv)
			return make(alg, {pub: goodpoint(c, b)});
		const t = new DER(b), s = t.in(0x30);
		t.end();
		if (s.int() !== 1n)
			throw baddata();
		const d = s.next(4);
		if (d.length !== c.n)
			throw baddata();
		if (s.more && s.peek() === 0xa0 && !isoid(s.in(0xa0).next(6), k))
			throw baddata();
		const pub = publicof(k, d);
		if (s.more && !eqbytes(goodpoint(c, s.in(0xa1).bits()), pub))
			throw baddata();
		s.end();
		return make(alg, {pub, priv: d.slice()});
	}
	let pub, seed;
	if (fmt === 'jwk') {
		checkjwk(data, 'OKP', name === 'X25519' ? 'enc' : 'sig', ext, us);
		if (data.crv !== name)
			throw baddata('The JWK "crv" member was inconsistent with that specified by the Web Crypto call');
		if (name === 'Ed25519' && data.alg !== undefined && data.alg !== 'Ed25519' && data.alg !== 'EdDSA')
			throw baddata();
		pub = must(data, 'x');
		if (priv)
			seed = must(data, 'd');
	} else if (fmt === 'raw')
		pub = data;
	else {
		const [ids, b] = priv ? unpkcs8(data) : unspki(data);
		if (!isoid(ids.next(6), name))
			throw baddata();
		ids.end();
		if (priv) {
			const t = new DER(b);
			seed = t.next(4).slice();
			t.end();
		} else
			pub = b;
	}
	if (seed && seed.length !== 32 || pub && pub.length !== 32)
		throw baddata();
	if (seed) {
		const p = okpublic(name, seed);
		if (pub && !eqbytes(p, pub))
			throw baddata();
		pub = p;
	}
	return make({name}, {pub, priv: seed});
}
function exported(f, key) {	// bytes, or a JsonWebKey
	if (iskem(slots(key).algorithm.name) || isdsa(slots(key).algorithm.name))
		return pqexported(f, slots(key));
	const k = slots(key), name = k.algorithm.name, d = k.data, nofmt = () => nosuch('Unsupported export key format for algorithm');
	const secret = k.type === 'secret', fmt = name === CHACHA && f === 'raw' ? null : sameformat(f, secret);
	const ispub = k.type === 'public', needs = (t) => { if (k.type !== t) throw noaccess('The key is not of the expected type'); };
	const jwk = (o) => ({key_ops: k.usages.slice(), ext: k.extractable, ...o});
	if (secret) {
		if (fmt === 'raw')
			return d.slice();
		if (fmt !== 'jwk')
			throw nofmt();
		return jwk({kty: 'oct', k: tob64(d), alg: isaes(name) ? `A${d.length * 8}${name.slice(4)}` : name === CHACHA ? 'C20P' : jwkalg(name, k.algorithm.hash.name)});
	}
	if (fmt === 'raw' && !isrsa(name)) {
		needs('public');
		return d.pub.slice();
	}
	if (fmt !== 'jwk' && fmt !== 'spki' && fmt !== 'pkcs8')
		throw nofmt();
	if (fmt !== 'jwk')
		needs(fmt === 'spki' ? 'public' : 'private');
	if (isrsa(name)) {
		if (fmt === 'jwk') {
			const o = jwk({kty: 'RSA', alg: jwkalg(name, k.algorithm.hash.name)});
			for (const m of ispub ? ['n', 'e'] : ['n', 'e', 'd', 'p', 'q', 'dp', 'dq', 'qi'])
				o[m] = tob64(frint(d[m]));
			return o;
		}
		const ids = [oid('rsa'), [5, 0]];
		return ispub ? spki(ids, der(0x30, derint(d.n), derint(d.e))) : pkcs8(ids, der(0x30, [2, 1, 0], ...['n', 'e', 'd', 'p', 'q', 'dp', 'dq', 'qi'].map((m) => derint(d[m]))));
	}
	if (isec(name)) {
		const cv = k.algorithm.namedCurve, n = CURVES[cv].n;
		if (fmt === 'jwk') {
			const o = jwk({kty: 'EC', crv: cv, x: tob64(d.pub.subarray(1, 1 + n)), y: tob64(d.pub.subarray(1 + n))});
			if (!ispub)
				o.d = tob64(d.priv);
			return o;
		}
		const ids = [oid('ec'), oid(cv)];
		return ispub ? spki(ids, d.pub) : pkcs8(ids, der(0x30, [2, 1, 1], der(4, d.priv), der(0xa1, der(3, [0], d.pub))));
	}
	if (fmt === 'jwk') {
		const o = jwk({kty: 'OKP', crv: name, x: tob64(d.pub)});
		if (name === 'Ed25519')
			o.alg = name;
		if (!ispub)
			o.d = tob64(d.priv);
		return o;
	}
	return ispub ? spki([oid(name)], d.pub) : pkcs8([oid(name)], der(4, d.priv));
}

// ---- using them ----

const GCMTAGS = [32, 64, 96, 104, 112, 120, 128];
function cipher(a, k, data, enc) {
	const d = k.data;
	switch (a.name) {
	case 'RSA-OAEP':
		if (k.type !== (enc ? 'public' : 'private'))
			throw noaccess('The requested operation is not valid for the provided key');
		return (enc ? oaep : unoaep)(k.algorithm.hash.name, d, data, a.label || new Uint8Array(0));
	case 'AES-CBC': {
		if (a.iv.length !== 16)
			throw opfailed('The "iv" has an unexpected length -- must be 16 bytes');
		if (enc) {
			const n = 16 - data.length % 16;
			return crypt('cbc+', d, a.iv, cat(data, new Uint8Array(n).fill(n)));
		}
		if (!data.length || data.length % 16)
			throw opfailed();
		const r = crypt('cbc-', d, a.iv, data), n = r[r.length - 1];
		if (n < 1 || n > 16 || r.subarray(r.length - n).some((x) => x !== n))
			throw opfailed();
		return r.slice(0, r.length - n);
	}
	case 'AES-CTR': {
		if (a.counter.length !== 16)
			throw opfailed('The "counter" has an unexpected length -- must be 16 bytes');
		if (a.length < 1 || a.length > 128 || a.length < 53 && Math.ceil(data.length / 16) > 2 ** a.length)
			throw opfailed('The "length" has an unexpected value');
		return crypt('ctr', d, a.counter, new Uint8Array([a.length]), data);
	}
	case 'AES-GCM': {
		const t = a.tagLength === undefined ? 128 : a.tagLength, n = t / 8, aad = a.additionalData || new Uint8Array(0);
		if (!GCMTAGS.includes(t))
			throw opfailed('The tag length is invalid: Must be 32, 64, 96, 104, 112, 120, or 128 bits');
		if (!a.iv.length)
			throw opfailed();
		if (enc) {
			const r = crypt('gcm+', d, a.iv, aad, data);
			return r.slice(0, r.length - 16 + n);
		}
		if (data.length < n)
			throw opfailed('The provided data is too small');
		if (n === 16) {
			const r = crypt('gcm-', d, a.iv, aad, data);
			if (!r)
				throw opfailed();
			return r;
		}
		// a tag cut short: the text by the key's stream, and its tag made again
		const ct = data.subarray(0, data.length - n), pt = xor(ct, crypt('gcm+', d, a.iv, aad, new Uint8Array(ct.length))), again = crypt('gcm+', d, a.iv, aad, pt);
		if (!eqbytes(again.subarray(ct.length, ct.length + n), data.subarray(ct.length)))
			throw opfailed();
		return pt;
	}
	case CHACHA: {
		const aad = a.additionalData || new Uint8Array(0);
		if (a.iv.length !== 12)
			throw opfailed('The "iv" has an unexpected length -- must be 12 bytes');
		if (a.tagLength !== undefined && a.tagLength !== 128)
			throw opfailed('The tag length is invalid: Must be 128 bits');
		if (!enc && data.length < 16)
			throw opfailed('The provided data is too small');
		const r = crypt(enc ? 'ccp+' : 'ccp-', d, a.iv, aad, data);
		if (!r)
			throw opfailed();
		return r;
	}
	case 'AES-KW': {
		if (data.length % 8 || data.length < (enc ? 16 : 24))
			throw opfailed('The AES-KW input data length is invalid: not a multiple of 8 bytes');
		const r = crypt(enc ? 'kw+' : 'kw-', d, data);
		if (!r)
			throw opfailed();
		return r;
	}
	}
	throw nosuch('Unsupported');
}
function signed(a, k, data) {
	const d = k.data, name = a.name;
	if (name === 'HMAC')
		return crypt('hmac', k.algorithm.hash.name, d, data);
	if (k.type !== 'private')
		throw noaccess('The requested operation is not valid for the provided key');
	if (name === 'Ed25519')
		return crypt('edsign', d.priv, data);
	if (isdsa(name)) {
		if (a.context && a.context.length > 255)
			throw opfailed('The "context" is longer than 255 bytes');
		return crypt('dsasign', String(DSAS[name].set), d.sk, data, a.context || new Uint8Array(0), Uint8Array.from(N.random(32)));
	}
	if (name === 'ECDSA')
		return ecsign(k.algorithm.namedCurve, d.priv, hashed(CURVES[k.algorithm.namedCurve], a.hash.name, data));
	const h = k.algorithm.hash.name, bits = bitlen(d.n), n = Math.ceil(bits / 8);
	return frint(rsaprivate(d, toint(name === 'RSA-PSS' ? pssencode(h, data, bits - 1, a.saltLength) : pkcs1(h, data, n))), n);
}
function verified(a, k, sig, data) {
	const d = k.data, name = a.name;
	if (name === 'HMAC')
		return eqbytes(crypt('hmac', k.algorithm.hash.name, d, data), sig);
	if (k.type !== 'public')
		throw noaccess('The requested operation is not valid for the provided key');
	if (name === 'Ed25519')
		return sig.length === 64 && !lowpoint(d.pub) && !lowpoint(sig.subarray(0, 32)) && !!crypt('edverify', d.pub, data, sig);
	if (isdsa(name)) {
		if (a.context && a.context.length > 255)
			throw opfailed('The "context" is longer than 255 bytes');
		return !!crypt('dsaverify', String(DSAS[name].set), d.pub, data, a.context || new Uint8Array(0), sig);
	}
	if (name === 'ECDSA')
		return ecverify(k.algorithm.namedCurve, d.pub, hashed(CURVES[k.algorithm.namedCurve], a.hash.name, data), sig);
	const h = k.algorithm.hash.name, bits = bitlen(d.n), n = Math.ceil(bits / 8), s = toint(sig);
	if (sig.length !== n || s >= d.n)
		return false;
	const em = expmod(s, d.e, d.n);
	if (name === 'RSA-PSS') {
		const l = Math.ceil((bits - 1) / 8);
		return em < 1n << BigInt(8 * l) && pssverify(h, data, frint(em, l), bits - 1, a.saltLength);
	}
	try {
		return eqbytes(frint(em, n), pkcs1(h, data, n));
	} catch (x) {
		return false;
	}
}
function derived(a, k, n) {	// n bits, or null for all there are
	const name = a.name, d = k.data;
	if (name === 'ECDH' || name === 'X25519') {
		if (k.type !== 'private')
			throw noaccess('The requested operation is not valid for the provided key');
		const o = slots(a.public);
		if (o.type !== 'public')
			throw noaccess('The "public" key must be a public key');
		if (o.algorithm.name !== name)
			throw noaccess('The public key is for a different algorithm');
		if (o.algorithm.namedCurve !== k.algorithm.namedCurve)
			throw noaccess('The public parameter\'s curve does not match');
		let s;
		if (name === 'X25519') {
			s = crypt('x25519', d.priv, o.data.pub);
			if (!s || s.every((x) => x === 0))
				throw opfailed();
		} else if (k.algorithm.namedCurve === 'P-521') {
			const c = CURVES['P-521'];
			s = frint(times(c, toint(d.priv), coords(c, o.data.pub))[0], c.n);
		} else
			s = crypt('ecdh', k.algorithm.namedCurve, d.priv, o.data.pub);
		if (n === null)
			return s;
		if (n > s.length * 8)
			throw opfailed('Length specified for ' + name + ' key derivation is too large');
		const r = s.slice(0, Math.ceil(n / 8));
		if (n % 8)
			r[r.length - 1] &= 0xff00 >> n % 8;
		return r;
	}
	if (n === null || n % 8)
		throw opfailed('Length must be a multiple of 8 and not null');
	const h = a.hash.name, hl = HASHES[h][0], len = n / 8;
	if (name === 'PBKDF2') {
		if (a.iterations === 0)
			throw opfailed('PBKDF2 requires iterations > 0');
		return len ? crypt('pbkdf2', h, d, a.salt, u32(a.iterations), u32(len)) : new Uint8Array(0);
	}
	if (len > 255 * hl)
		throw opfailed('The length provided for HKDF is too large.');
	const prk = crypt('hmac', h, a.salt.length ? a.salt : new Uint8Array(hl), d), l = [];
	for (let t = new Uint8Array(0), k = 1; (k - 1) * hl < len; k++)
		l.push(t = crypt('hmac', h, prk, cat(t, a.info, [k])));
	return cat(...l).slice(0, len);
}
function keylength(a) {
	if (isaes(a.name)) {
		if (!aeslength(a.length))
			throw opfailed('AES key length must be 128, 192 or 256 bits');
		return a.length;
	}
	if (a.name === CHACHA)
		return 256;
	if (a.name === 'HMAC') {
		if (a.length === 0)
			throw new TypeError('HMAC key length must not be zero');
		return a.length === undefined ? HASHES[a.hash.name][1] * 8 : a.length;
	}
	return null;
}

// ---- the interface ----

const FORMATS = ['raw', 'spki', 'pkcs8', 'jwk', 'raw-public', 'raw-private', 'raw-seed', 'raw-secret'];
const enumof = (l, E) => (v) => { v = str(v); if (!l.includes(v)) throw new TypeError(`The provided value '${v}' is not a valid enum value of type ${E}.`); return v; };
const format = enumof(FORMATS, 'KeyFormat'), usage = enumof(USAGES, 'KeyUsage');
const usagesof = (v) => {
	if (!isobj(v) || typeof v[Symbol.iterator] !== 'function')
		throw new TypeError('The provided value cannot be converted to a sequence.');
	return [...new Set([...v].map(usage))];
};
const algof = (v) => isobj(v) ? v : str(v);
const buf = (b) => b.byteLength === b.buffer.byteLength ? b.buffer : b.slice().buffer;
const usable = (a, key, u) => {
	const k = slots(key);
	if (k.algorithm.name !== a.name)
		throw noaccess('key.algorithm does not match that of operation');
	if (!k.usages.includes(u))
		throw noaccess('key.usages does not permit this operation');
	return k;
};
const nonempty = (key, us) => {
	if (key.type !== 'public' && !us.length)
		throw badusage('Usages cannot be empty when creating a key.');
	return key;
};
const keydata = (f, v) => {
	const b = v instanceof ArrayBuffer || ArrayBuffer.isView(v);
	if (!b && !isobj(v))
		throw new TypeError('The provided value is not of type \'(ArrayBuffer or ArrayBufferView or JsonWebKey)\'.');
	return b ? v : jwkof(v);
};
const fits = (f, d) => { if (f === 'jwk' === (d instanceof ArrayBuffer || ArrayBuffer.isView(d))) throw new TypeError(f === 'jwk' ? 'Key data must be an object for JWK import' : 'Key data must be a BufferSource for non-JWK formats'); };
// each: how many arguments it must have, what reads them (at once, as Web
// IDL has it), then what is done with them, in a task of its own
const SUBTLE = {
	encrypt: [3, (a, k, d) => [algof(a), iskey(k, 'key'), isbs(d, 'data')], (a, k, d) => { a = normalized(a, 'encrypt'); d = bs(d); return () => buf(cipher(a, usable(a, k, 'encrypt'), d, true)); }],
	decrypt: [3, (a, k, d) => [algof(a), iskey(k, 'key'), isbs(d, 'data')], (a, k, d) => { a = normalized(a, 'decrypt'); d = bs(d); return () => buf(cipher(a, usable(a, k, 'decrypt'), d, false)); }],
	sign: [3, (a, k, d) => [algof(a), iskey(k, 'key'), isbs(d, 'data')], (a, k, d) => { a = normalized(a, 'sign'); d = bs(d); return () => buf(signed(a, usable(a, k, 'sign'), d)); }],
	verify: [4, (a, k, s, d) => [algof(a), iskey(k, 'key'), isbs(s, 'signature'), isbs(d, 'data')], (a, k, s, d) => { a = normalized(a, 'verify'); d = bs(d); s = bs(s); return () => verified(a, usable(a, k, 'verify'), s, d); }],
	digest: [2, (a, d) => [algof(a), isbs(d, 'data')], (a, d) => { a = normalized(a, 'digest'); d = bs(d); return () => buf(digest(a.name, d)); }],
	generateKey: [3, (a, e, u) => [algof(a), !!e, usagesof(u)], (a, e, u) => {
		a = normalized(a, 'generateKey');
		return () => {
			const r = generated(a, e, u), k = r instanceof CryptoKey ? r : r.privateKey;
			if (!slots(k).usages.length)
				throw badusage('Usages cannot be empty when creating a key.');
			return r;
		};
	}],
	deriveKey: [5, (a, k, t, e, u) => [algof(a), iskey(k, 'baseKey'), algof(t), !!e, usagesof(u)], (a, k, t, e, u) => {
		a = normalized(a, 'deriveBits');
		const i = normalized(t, 'importKey'), l = normalized(t, 'get key length');
		return () => {
			const b = usable(a, k, 'deriveKey'), n = keylength(l);
			return nonempty(imported('raw-secret', derived(a, b, n), i, e, u), u);
		};
	}],
	deriveBits: [2, (a, k, n) => [algof(a), iskey(k, 'baseKey'), n === undefined || n === null ? null : ulong(n, 'length')], (a, k, n) => { a = normalized(a, 'deriveBits'); return () => buf(derived(a, usable(a, k, 'deriveBits'), n)); }],
	importKey: [5, (f, d, a, e, u) => [format(f), keydata(f, d), algof(a), !!e, usagesof(u)], (f, d, a, e, u) => { fits(f, d); a = normalized(a, 'importKey'); if (f !== 'jwk') d = bs(d); return () => nonempty(imported(f, d, a, e, u), u); }],
	exportKey: [2, (f, k) => [format(f), iskey(k, 'key')], (f, k) => () => { const r = mayexport(f, k); return r instanceof Uint8Array ? buf(r) : r; }],
	wrapKey: [4, (f, k, w, a) => [format(f), iskey(k, 'key'), iskey(w, 'wrappingKey'), algof(a)], (f, k, w, a) => {
		a = wrapping(a, 'wrapKey', 'encrypt');
		return () => {
			const ws = usable(a, w, 'wrapKey'), r = mayexport(f, k);
			return buf(cipher(a, ws, r instanceof Uint8Array ? r : new TextEncoder().encode(JSON.stringify(r)), true));
		};
	}],
	unwrapKey: [7, (f, d, k, a, t, e, u) => [format(f), isbs(d, 'wrappedKey'), iskey(k, 'unwrappingKey'), algof(a), algof(t), !!e, usagesof(u)], (f, d, k, a, t, e, u) => {
		a = wrapping(a, 'unwrapKey', 'decrypt');
		t = normalized(t, 'importKey');
		d = bs(d);
		return () => {
			let r = cipher(a, usable(a, k, 'unwrapKey'), d, false);
			if (f === 'jwk') {
				try {
					r = JSON.parse(new TextDecoder('utf-8', {fatal: true}).decode(r));
				} catch (x) {
					throw baddata();
				}
				if (!isobj(r))
					throw baddata();
				r = jwkof(r);
			}
			return nonempty(imported(f, r, t, e, u), u);
		};
	}],
	encapsulateKey: [5, (a, k, t, e, u) => [algof(a), iskey(k, 'encapsulationKey'), algof(t), !!e, usagesof(u)], (a, k, t, e, u) => {
		a = normalized(a, 'encapsulateBits');
		t = normalized(t, 'importKey');
		return () => {
			const [ct, s] = encapsulated(usable(a, k, 'encapsulateKey'));
			return {sharedKey: nonempty(imported('raw-secret', s, t, e, u), u), ciphertext: buf(ct)};
		};
	}],
	encapsulateBits: [2, (a, k) => [algof(a), iskey(k, 'encapsulationKey')], (a, k) => {
		a = normalized(a, 'encapsulateBits');
		return () => { const [ct, s] = encapsulated(usable(a, k, 'encapsulateBits')); return {sharedKey: buf(s), ciphertext: buf(ct)}; };
	}],
	decapsulateKey: [6, (a, k, c, t, e, u) => [algof(a), iskey(k, 'decapsulationKey'), isbs(c, 'ciphertext'), algof(t), !!e, usagesof(u)], (a, k, c, t, e, u) => {
		a = normalized(a, 'decapsulateBits');
		t = normalized(t, 'importKey');
		c = bs(c);
		return () => nonempty(imported('raw-secret', decapsulated(usable(a, k, 'decapsulateKey'), c), t, e, u), u);
	}],
	decapsulateBits: [3, (a, k, c) => [algof(a), iskey(k, 'decapsulationKey'), isbs(c, 'ciphertext')], (a, k, c) => {
		a = normalized(a, 'decapsulateBits');
		c = bs(c);
		return () => buf(decapsulated(usable(a, k, 'decapsulateBits'), c));
	}],
	getPublicKey: [2, (k, u) => [iskey(k, 'key'), usagesof(u)], (k, u) => () => {
		const s = slots(k), name = s.algorithm.name;
		if (s.type === 'secret')
			throw nosuch('The key has no public key');
		if (s.type !== 'private')
			throw noaccess('The key must be a private key');
		within2(u, MAY[name][0]);
		return new CryptoKey(KEY, 'public', true, s.algorithm, u, isrsa(name) ? {n: s.data.n, e: s.data.e} : {pub: s.data.pub});
	}],
};
const wrapping = (a, op, or) => { try { return normalized(a, op); } catch (x) { return normalized(a, or); } };
function mayexport(f, key) {
	const k = slots(key);
	if (!ALGS[k.algorithm.name].exportKey)
		throw nosuch('The key\'s algorithm does not support the exportKey operation');
	if (!k.extractable)
		throw noaccess('key is not extractable');
	return exported(f, key);
}
class SubtleCrypto {
	constructor(k) { if (k !== KEY) throw new TypeError('Illegal constructor'); }
	static supports(op, alg, more = null) {
		opneeds('supports', 'SubtleCrypto', 2, arguments.length);
		op = str(op);
		alg = algof(alg);
		const n = more === null || more === undefined ? null : isobj(more) || typeof more === 'string' && !/^\s*[-+.\d]/.test(more) ? algof(more) : ulong(more, 'length');
		try {
			return supported(op, alg, n);
		} catch (x) {
			return false;
		}
	}
}
function supported(op, alg, more) {
	if (!Object.hasOwn(SUBTLE, op))
		return false;
	if (op === 'encapsulateKey' || op === 'decapsulateKey') {	// (the secret is 32 bytes, as a key of the other algorithm)
		normalized(alg, op.slice(0, -3) + 'Bits');
		if (more === null || typeof more === 'number')
			return false;
		const t = normalized(more, 'importKey');
		imported('raw-secret', new Uint8Array(32), t, t.name !== 'HKDF' && t.name !== 'PBKDF2', []);
		return true;
	}
	if (op === 'deriveKey' || op === 'unwrapKey' || op === 'wrapKey') {
		if (more === null || typeof more === 'number')
			return false;
		if (op === 'deriveKey') {
			normalized(more, 'importKey');
			return supported('deriveBits', alg, keylength(normalized(more, 'get key length')));
		}
		const a = wrapping(alg, op, op === 'wrapKey' ? 'encrypt' : 'decrypt');
		if (!wellput(a, op))
			return false;
		normalized(more, op === 'wrapKey' ? 'exportKey' : 'importKey');
		return true;
	}
	if (op === 'getPublicKey') {
		const name = normalized(alg, 'exportKey').name;
		return MAY[name] !== undefined && (isrsa(name) || isec(name) || isokp(name) || iskem(name) || isdsa(name));
	}
	const a = normalized(alg, op);
	if (op === 'deriveBits') {
		if (a.name === 'HKDF' || a.name === 'PBKDF2')
			return more !== null && typeof more === 'number' && more % 8 === 0 && a.iterations !== 0 && (a.name !== 'HKDF' || more <= 255 * 8 * HASHES[a.hash.name][0]);
		const p = slots(a.public);
		return p.type === 'public' && p.algorithm.name === a.name && (more === null || typeof more === 'number' && more <= (a.name === 'X25519' ? 256 : CURVES[p.algorithm.namedCurve].n * 8));
	}
	return wellput(a, op);
}
function wellput(a, op) {	// whether its parameters would do
	if (op === 'generateKey' && isaes(a.name))
		return aeslength(a.length);
	if (op === 'generateKey' && isrsa(a.name))
		return a.modulusLength >= 512 && a.modulusLength <= 16384 && a.modulusLength % 8 === 0 && ['3', '65537'].includes(String(toint(a.publicExponent)));
	if (a.name === 'HMAC' && op !== 'sign' && op !== 'verify')
		return a.length !== 0;
	if (a.context)
		return a.context.length <= 255;
	if (a.namedCurve !== undefined)
		return Object.hasOwn(CURVES, a.namedCurve);
	if (a.iv && a.name === 'AES-CBC')
		return a.iv.length === 16;
	if (a.counter)
		return a.counter.length === 16 && a.length >= 1 && a.length <= 128;
	if (a.name === CHACHA && a.iv)
		return a.iv.length === 12 && (a.tagLength === undefined || a.tagLength === 128);
	if (a.name === 'AES-GCM' && a.tagLength !== undefined)
		return GCMTAGS.includes(a.tagLength);
	return true;
}
for (const op of Object.keys(SUBTLE)) {
	const [n, read, act] = SUBTLE[op];
	const f = {[op](...a) {
		let go;
		try {
			if (!(this instanceof SubtleCrypto))
				throw new TypeError(`Failed to execute '${op}' on 'SubtleCrypto': Illegal invocation`);
			if (a.length < n)
				throw new TypeError(`Failed to execute '${op}' on 'SubtleCrypto': ${n} arguments required, but only ${a.length} present.`);
			go = act(...read(...a));
		} catch (x) {
			return Promise.reject(x);
		}
		return new Promise((ok, no) => queuetask(() => {
			try {
				ok(go());
			} catch (x) {
				no(x instanceof DOMException || x instanceof TypeError ? x : opfailed());
			}
		}));
	}}[op];
	defineProperty(f, 'length', {value: n, configurable: true});
	defineProperty(SubtleCrypto.prototype, op, {value: f, writable: true, enumerable: true, configurable: true});
}
const SUBTLECRYPTO = new SubtleCrypto(KEY);
return {CryptoKey, SubtleCrypto, SUBTLECRYPTO, keyagain};
})();
globals({CryptoKey, SubtleCrypto});
