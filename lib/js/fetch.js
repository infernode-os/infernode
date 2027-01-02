// Fetching (the WHATWG Fetch, XMLHttpRequest, Encoding and File API
// standards): text and bytes, blobs and files, forms' data, headers,
// requests and responses, fetch() and XMLHttpRequest.  Put into dom.js
// after streams.js, whose streams bodies are.
//
// What goes to the network goes by N.fetch, and comes back whole, or, for
// one asked for live (fetch(), an asynchronous XMLHttpRequest and an
// EventSource), its header first and its body as it comes (Coming).

const notof = (what, k, T) => new TypeError(`Failed to ${what}: parameter ${k} is not of type '${T}'.`);
const ctorneeds = (what, n, has) => {
	if (has < n)
		throw new TypeError(`Failed to construct '${what}': ${n} argument${n > 1 ? 's' : ''} required, but only ${has} present.`);
};
const opneeds = (op, what, n, has) => {
	if (has < n)
		throw new TypeError(`Failed to execute '${op}' on '${what}': ${n} argument${n > 1 ? 's' : ''} required, but only ${has} present.`);
};
function bytestring(v) {	// a ByteString
	const s = str(v);
	if (/[^\0-\xff]/.test(s))
		throw new TypeError('Cannot convert argument to a ByteString: a character is more than 255.');
	return s;
}
const stwellformed = (v) => str(v).toWellFormed();	// a USVString

// entries(), keys(), values(), forEach() and the iterator of what is a
// list of pairs, each step asked of the list as it is then (Web IDL 3.7.9)
const ITERPROTO = Object.getPrototypeOf(Object.getPrototypeOf([][Symbol.iterator]()));
function pairs(C, listof) {
	const at = new WeakMap(), name = C.name;
	const proto = Object.create(ITERPROTO, {
		next: {value: function next() {
			const t = at.get(this);
			if (!t)
				throw new TypeError(`Failed to execute 'next' on '${name} Iterator': Illegal invocation`);
			const l = listof(t.of);
			if (t.k >= l.length)
				return {value: undefined, done: true};
			const [k, v] = l[t.k++];
			return {value: t.what === 0 ? [k, v] : t.what === 1 ? k : v, done: false};
		}, writable: true, enumerable: true, configurable: true},
		[Symbol.toStringTag]: {value: name + ' Iterator', configurable: true},
	});
	const make = (o, what) => {
		listof(o);
		const it = Object.create(proto);
		at.set(it, {of: o, what, k: 0});
		return it;
	};
	const m = {
		entries() { return make(this, 0); },
		keys() { return make(this, 1); },
		values() { return make(this, 2); },
		forEach(f, self = undefined) {
			listof(this);
			if (typeof f !== 'function')
				throw notof(`execute 'forEach' on '${name}'`, 1, 'Function');
			for (let k = 0, l; k < (l = listof(this)).length; k++)
				Reflect.apply(f, self, [l[k][1], l[k][0], this]);
		},
	};
	for (const k in m)
		defineProperty(C.prototype, k, {value: m[k], writable: true, enumerable: true, configurable: true});
	defineProperty(C.prototype, Symbol.iterator, {value: m.entries, writable: true, configurable: true});
}

// ---- MIME types (the MIME Sniffing Standard, 4) ----

const HTTPTOKEN = /^[!#$%&'*+\-.^_`|~0-9A-Za-z]+$/, QUOTEDS = /^[\t\x20-\x7e\x80-\xff]*$/;
function mimeparse(s) {	// {type, params}, or null
	s = s.replace(/^[\t\n\r ]+|[\t\n\r ]+$/g, '');
	const slash = s.indexOf('/');
	if (slash < 0 || !HTTPTOKEN.test(s.slice(0, slash)))
		return null;
	let p = s.indexOf(';', slash);
	if (p < 0)
		p = s.length;
	const sub = s.slice(slash + 1, p).replace(/[\t\n\r ]+$/, '');
	if (!HTTPTOKEN.test(sub))
		return null;
	const params = new Map();
	while (p < s.length) {
		p++;
		while (p < s.length && '\t\n\r '.includes(s[p]))
			p++;
		let q = p;
		while (q < s.length && s[q] !== ';' && s[q] !== '=')
			q++;
		const name = lowascii(s.slice(p, q));
		p = q;
		if (p >= s.length)
			break;
		if (s[p] === ';')
			continue;
		p++;
		let v = '';
		if (s[p] === '"') {
			for (p++; p < s.length && s[p] !== '"'; p++) {
				if (s[p] === '\\' && p + 1 < s.length)
					p++;
				v += s[p];
			}
			while (p < s.length && s[p] !== ';')
				p++;
		} else {
			for (q = p; q < s.length && s[q] !== ';'; q++)
				;
			v = s.slice(p, q).replace(/[\t\n\r ]+$/, '');
			p = q;
			if (v === '')
				continue;
		}
		if (HTTPTOKEN.test(name) && QUOTEDS.test(v) && !params.has(name))
			params.set(name, v);
	}
	return {type: lowascii(s.slice(0, slash) + '/' + sub), params};
}
function mimetext(m) {
	let s = m.type;
	for (const [k, v] of m.params)
		s += ';' + k + '=' + (HTTPTOKEN.test(v) ? v : '"' + v.replace(/["\\]/g, '\\$&') + '"');
	return s;
}
function headersplit(s) {	// a header's value at its commas, those in quotes not
	const l = [];
	let v = '';
	for (let p = 0; p <= s.length; p++) {
		if (p === s.length || s[p] === ',') {
			l.push(v.replace(/^[\t ]+|[\t ]+$/g, ''));
			v = '';
			continue;
		}
		v += s[p];
		if (s[p] === '"')
			for (p++; p < s.length; p++) {
				v += s[p];
				if (s[p] === '\\' && p + 1 < s.length)
					v += s[++p];
				else if (s[p] === '"')
					break;
			}
	}
	return l;
}
function mimeofheader(s) {	// extract a MIME type (Fetch 2.2.2)
	if (s === null)
		return null;
	let m = null, essence = null, charset = null;
	for (const v of headersplit(s)) {
		const t = mimeparse(v);
		if (!t || t.type === '*/*')
			continue;
		m = t;
		if (m.type !== essence) {
			charset = m.params.get('charset') ?? null;
			essence = m.type;
		} else if (!m.params.has('charset') && charset !== null)
			m.params.set('charset', charset);
	}
	return m;
}
const isxmltype = (t) => t === 'text/xml' || t === 'application/xml' || t.endsWith('+xml');

// ---- text and bytes ----

class TextEncoder {
	get encoding() { strictly(this, TextEncoder); return 'utf-8'; }
	encode(s = '') { strictly(this, TextEncoder); return new Uint8Array(utf8(str(s))); }
	encodeInto(s, dst) {
		strictly(this, TextEncoder);
		opneeds('encodeInto', 'TextEncoder', 2, arguments.length);
		if (!(dst instanceof Uint8Array))
			throw notof("execute 'encodeInto' on 'TextEncoder'", 2, 'Uint8Array');
		s = str(s);
		const b = utf8(s), room = dst.length;
		if (b.length <= room) {
			dst.set(b);
			return {read: s.length, written: b.length};
		}
		let n = room, read = 0;
		while (n > 0 && (b[n] & 0xc0) === 0x80)
			n--;
		dst.set(b.subarray(0, n));
		for (let k = 0; k < n; k++)
			if ((b[k] & 0xc0) !== 0x80)
				read += b[k] >= 0xf0 ? 2 : 1;
		return {read, written: n};
	}
}
function strictly(o, C) { if (!isobj(o) || o === C.prototype || !(o instanceof C)) throw nobrand(); }

// how many bytes at b's end begin a character of UTF-8 that is not whole
function utf8tail(b) {
	for (let k = 1; k <= 3 && k <= b.length; k++) {
		const c = b[b.length - k];
		if ((c & 0xc0) === 0x80)
			continue;
		const need = c >= 0xf0 && c <= 0xf4 ? 4 : c >= 0xe0 && c < 0xf0 ? 3 : c >= 0xc2 && c < 0xe0 ? 2 : 0;
		if (k >= need)
			return 0;
		if (k > 1) {
			const d = b[b.length - k + 1];
			if (c === 0xe0 && d < 0xa0 || c === 0xed && d > 0x9f || c === 0xf0 && d < 0x90 || c === 0xf4 && d > 0x8f)
				return 0;
		}
		return k;
	}
	return 0;
}
const viewbytes = (x) => (ArrayBuffer.isView(x) ? x.buffer : x).detached ? new Uint8Array(0) : ArrayBuffer.isView(x) ? new Uint8Array(x.buffer, x.byteOffset, x.byteLength) : new Uint8Array(x);
class TextDecoder {
	constructor(label = 'utf-8', opts = undefined) {
		label = str(label).replace(/^[ \t\n\f\r]+|[ \t\n\f\r]+$/g, '').toLowerCase();
		const enc = ENCODINGS.get(label);
		opts = dictof(opts, 'The options');
		if (!enc || enc === 'replacement')
			throw new RangeError("Failed to construct 'TextDecoder': The encoding label provided ('" + label + "') is invalid.");
		hidden(this, {_enc: enc, _fatal: !!opts.fatal, _bom: !opts.ignoreBOM, _left: null, _begun: false, _said: 0, _going: false});
	}
	get encoding() { strictly(this, TextDecoder); return this._enc; }
	get fatal() { strictly(this, TextDecoder); return this._fatal; }
	get ignoreBOM() { strictly(this, TextDecoder); return !this._bom; }
	decode(input = undefined, opts = undefined) {
		strictly(this, TextDecoder);
		if (input !== undefined && !(input instanceof ArrayBuffer) && !ArrayBuffer.isView(input) && !(typeof SharedArrayBuffer === 'function' && input instanceof SharedArrayBuffer))
			throw new TypeError("Failed to execute 'decode' on 'TextDecoder': The provided value is not of type '(ArrayBuffer or ArrayBufferView)'");
		const more = !!dictof(opts, 'The options').stream;
		if (!this._going) {
			this._left = null;
			this._begun = false;
			this._said = 0;
		}
		this._going = more;
		let b = input === undefined ? new Uint8Array(0) : viewbytes(input), s;
		if (this._left) {
			const t = new Uint8Array(this._left.length + b.length);
			t.set(this._left);
			t.set(b, this._left.length);
			b = t;
			this._left = null;
		}
		const keep = (n) => {
			if (n > 0) {
				this._left = b.slice(b.length - n);
				b = b.subarray(0, b.length - n);
			}
		};
		const bad = () => {
			this._going = false;
			throw new TypeError("Failed to execute 'decode' on 'TextDecoder': The encoded data was not valid.");
		};
		if (this._enc === 'utf-8') {
			if (more)
				keep(utf8tail(b));
			s = unutf8(b);
			if (this._fatal && s.includes('\ufffd')) {	// (one that is itself in the bytes is no fault)
				let n = 0;
				for (let k = 0; k + 2 < b.length; k++)
					if (b[k] === 0xef && b[k + 1] === 0xbf && b[k + 2] === 0xbd)
						n++;
				for (let k = -1; (k = s.indexOf('\ufffd', k + 1)) >= 0; )
					n--;
				if (n !== 0)
					bad();
			}
		} else if (this._enc === 'utf-16le' || this._enc === 'utf-16be') {
			const hi = this._enc === 'utf-16le' ? 1 : 0;
			let odd = b.length & 1;
			if (more) {
				const k = b.length - odd - 2;
				if (k >= 0 && (b[k + hi] & 0xfc) === 0xd8)
					odd += 2;
				keep(odd);
				odd = 0;
			}
			const l = [], n = b.length >> 1;
			for (let k = 0; k < n; k += 4096) {
				const u = [];
				for (let j = k; j < n && j < k + 4096; j++)
					u.push(b[2 * j + hi] << 8 | b[2 * j + 1 - hi]);
				l.push(String.fromCharCode(...u));
			}
			s = l.join('');
			const w = s.toWellFormed();
			if (this._fatal && (w !== s || odd))
				bad();
			s = odd ? w + '\ufffd' : w;
		} else {
			// (a character may be begun: what there is since the last byte
			// that cannot be of one is decoded again with the next)
			s = b.length ? bytesin(bytestr(b), this._enc)[0] : '';
			if (more) {
				let e = b.length;
				const own = SINGLEBYTE.has(this._enc);
				while (!own && e > 0 && b[e - 1] >= 0x30)
					e--;
				let whole = s.length;
				if (!own && e < b.length) {
					this._left = b.slice(e);
					while (whole > 0 && s[whole - 1] === '\ufffd')
						whole--;
					const upto = whole, said = this._said;
					this._said = upto - (e > 0 ? bytesin(bytestr(b.subarray(0, e)), this._enc)[0].length : 0);
					s = s.slice(said, upto);
				} else {
					s = s.slice(this._said);
					this._said = 0;
				}
			} else
				s = s.slice(this._said);
			if (this._fatal && s.includes('\ufffd'))
				bad();
		}
		if (!this._begun && s !== '') {
			this._begun = true;
			if (this._bom && /^utf/.test(this._enc) && s.charCodeAt(0) === 0xfeff)
				s = s.slice(1);
		}
		return s;
	}
}
const SINGLEBYTE = new Set([...ENCODINGS.values()].filter((e) => /^(ibm|iso|koi|windows)/.test(e)));

function btoa(s) {
	opneeds('btoa', 'Window', 1, arguments.length);
	const r = N.bytes('btoa', str(s));
	if (r === undefined)
		throw domerr('InvalidCharacterError', "Failed to execute 'btoa' on 'Window': The string to be encoded contains characters outside of the Latin1 range.");
	return r;
}
function atob(s) {
	opneeds('atob', 'Window', 1, arguments.length);
	s = str(s).replace(/[\t\n\f\r ]/g, '');
	if (s.length % 4 === 0)
		s = s.replace(/==?$/, '');
	if (s.length % 4 === 1 || /[^A-Za-z0-9+/]/.test(s))
		throw domerr('InvalidCharacterError', "Failed to execute 'atob' on 'Window': The string to be decoded is not correctly encoded.");
	return N.bytes('atob', s);
}

// a body that is bytes, not text: s holds them a character each
class Bin {
	constructor(s) { this.s = s; }
	bytes() { return N.bytes('bin', this.s); }
	text() { return unutf8(this.bytes()); }
}
function bytestr(b) { return N.bytes('str', b); }
// a body's text, and its bytes
function bodytext(b) { return b instanceof Bin ? b.text() : typeof b === 'string' ? b : unutf8(b); }
function bodybytes(b) { return b instanceof Bin ? b.bytes() : typeof b === 'string' ? utf8(b) : b; }
const bodysize = (b) => b instanceof Bin ? b.s.length : typeof b === 'string' ? utf8(b).length : b.length;
const nobom = (s) => s.charCodeAt(0) === 0xfeff ? s.slice(1) : s;

function joinbytes(l) {
	if (l.length === 1)
		return l[0];
	const b = new Uint8Array(l.reduce((t, x) => t + x.length, 0));
	let n = 0;
	for (const x of l)
		(b.set(x, n), n += x.length);
	return b;
}
function bytesof(x) {	// a copy of its own
	if (typeof x === 'string')
		return utf8(x);
	if (x instanceof ArrayBuffer)
		return x.detached ? new Uint8Array(0) : new Uint8Array(x.slice(0));
	if (ArrayBuffer.isView(x))
		return x.buffer.detached ? new Uint8Array(0) : viewbytes(x).slice();
	if (x instanceof Blob)
		return x._b.slice();
	return utf8(str(x));
}

// ---- blobs and files (File API) ----

const blobtype = (t) => { t = str(t); return /[^\x20-\x7e]/.test(t) ? '' : lowascii(t); };
function partsof(what, v) {	// a sequence of what a blob is made of, each converted
	if (!isobj(v) || typeof v[Symbol.iterator] !== 'function')
		throw new TypeError(`Failed to construct '${what}': The provided value cannot be converted to a sequence.`);
	return Array.from({[Symbol.iterator]: () => Reflect.apply(v[Symbol.iterator], v, [])}, (p) =>
		p instanceof ArrayBuffer || ArrayBuffer.isView(p) || p instanceof Blob ? p : stwellformed(p));
}
const longlong = (v) => { v = Math.trunc(+v); return Number.isFinite(v) ? Number(BigInt.asIntN(64, BigInt(v))) : 0; };
function clamped(v) {	// a [Clamp] long long: the nearest whole number, the even of two
	v = +v;
	if (Number.isNaN(v))
		return 0;
	const f = Math.floor(v);
	return v - f < 0.5 || v - f === 0.5 && f % 2 === 0 ? f : f + 1;
}
class Blob {
	constructor(parts = undefined, opts = undefined, key = undefined) {
		if (key === KEY) {	// (bytes that are to be its own)
			hidden(this, {_b: parts, _type: opts});
			return;
		}
		const what = new.target === File ? 'File' : 'Blob';
		const l = parts === undefined ? [] : partsof(what, parts);
		opts = dictof(opts, 'The options');
		const end = opts.endings === undefined ? 'transparent' : str(opts.endings);
		if (end !== 'transparent' && end !== 'native')
			throw new TypeError(`Failed to construct '${what}': The provided value '${end}' is not a valid enum value of type EndingType.`);
		const type = opts.type === undefined ? '' : blobtype(opts.type);
		hidden(this, {_b: l.length ? joinbytes(l.map((p) => bytesof(end === 'native' && typeof p === 'string' ? p.replace(/\r\n?/g, '\n') : p))) : new Uint8Array(0), _type: type});
	}
	get size() { return blobof(this)._b.length; }
	get type() { return blobof(this)._type; }
	text() { return isblob(this) ? pval(nobom(unutf8(this._b))) : pbad(nobrand()); }
	arrayBuffer() { return isblob(this) ? pval(this._b.slice().buffer) : pbad(nobrand()); }
	bytes() { return isblob(this) ? pval(this._b.slice()) : pbad(nobrand()); }
	slice(start = 0, end = this._b.length, type = '') {
		const n = blobof(this)._b.length, at = (v) => { v = clamped(v); return v < 0 ? Math.max(0, n + v) : Math.min(n, v); };
		const s = at(start), e = at(end);
		return new Blob(this._b.slice(s, Math.max(s, e)), blobtype(type), KEY);
	}
	stream() { return bytestream(blobof(this)._b); }
	textStream() { return bytestream(blobof(this)._b).pipeThrough(new TextDecoderStream()); }
}
const isblob = (x) => isobj(x) && x instanceof Blob && Object.hasOwn(x, '_b');
const blobof = (x) => { if (!isblob(x)) throw nobrand(); return x; };

class File extends Blob {
	constructor(parts, name, opts = undefined) {
		ctorneeds('File', 2, arguments.length);
		partsof('File', parts);
		name = stwellformed(name);
		super(parts, opts);
		const m = dictof(opts, 'The options').lastModified;
		hidden(this, {_name: name, _mod: m === undefined ? Date.now() : longlong(m)});
	}
	get name() { return blobof(this)._name; }
	get lastModified() { return blobof(this)._mod; }
	get webkitRelativePath() { blobof(this); return ''; }
}

class FileReader extends EventTarget {
	constructor() {
		super();
		hidden(this, {_state: 0, _result: null, _error: null, _run: 0});
	}
	get readyState() { strictly(this, FileReader); return this._state; }
	get result() { strictly(this, FileReader); return this._result; }
	get error() { strictly(this, FileReader); return this._error; }
	readAsArrayBuffer(b) { this._read('readAsArrayBuffer', arguments, (x) => x._b.slice().buffer); }
	readAsBinaryString(b) { this._read('readAsBinaryString', arguments, (x) => bytestr(x._b)); }
	readAsText(b, label = undefined) {
		if (label !== undefined)
			label = str(label);
		this._read('readAsText', arguments, (x) => {
			const cs = (l) => l && ENCODINGS.get(lowascii(l.trim()));
			return bomdecode(x._b, cs(label) || cs(mimeparse(x._type)?.params.get('charset')) || 'utf-8');
		});
	}
	readAsDataURL(b) { this._read('readAsDataURL', arguments, (x) => 'data:' + (x._type || 'application/octet-stream') + ';base64,' + btoa(bytestr(x._b))); }
	_read(op, args, as) {
		strictly(this, FileReader);
		opneeds(op, 'FileReader', 1, args.length);
		const b = args[0];
		if (!isblob(b))
			throw notof(`execute '${op}' on 'FileReader'`, 1, 'Blob');
		if (this._state === 1)
			throw domerr('InvalidStateError', `Failed to execute '${op}' on 'FileReader': The object is already busy reading Blobs.`);
		this._state = 1;
		this._result = this._error = null;
		const run = ++this._run, n = b._b.length;
		const say = (type, loaded = n) => fire(this, type, {lengthComputable: true, loaded, total: n}, ProgressEvent);
		queuetask(() => {
			if (run !== this._run)
				return;
			say('loadstart', 0);
			queuetask(() => {
				if (run !== this._run)
					return;
				if (n > 0)
					say('progress');
				if (run !== this._run)
					return;
				this._state = 2;
				this._result = as(b);
				say('load');
				if (this._state !== 1)
					say('loadend');
			});
		});
	}
	abort() {
		strictly(this, FileReader);
		if (this._state !== 1) {
			this._result = null;
			return;
		}
		this._state = 2;
		this._result = null;
		this._run++;
		this._error = domerr('AbortError', 'The user aborted a request.');
		fire(this, 'abort', {}, ProgressEvent);
		if (this._state !== 1)
			fire(this, 'loadend', {}, ProgressEvent);
	}
}
handlerprops(FileReader.prototype, ['loadstart', 'progress', 'load', 'abort', 'error', 'loadend']);
for (const [k, v] of [['EMPTY', 0], ['LOADING', 1], ['DONE', 2]])
	for (const o of [FileReader, FileReader.prototype])
		defineProperty(o, k, {value: v, enumerable: true});

// bytes as text in an encoding, or the one a mark at their start names
function bomdecode(b, enc) {
	if (b[0] === 0xef && b[1] === 0xbb && b[2] === 0xbf)
		enc = 'utf-8';
	else if (b[0] === 0xfe && b[1] === 0xff)
		enc = 'utf-16be';
	else if (b[0] === 0xff && b[1] === 0xfe)
		enc = 'utf-16le';
	if (enc === 'replacement')
		return b.length ? '\ufffd' : '';
	return enc === 'utf-8' ? nobom(unutf8(b)) : new TextDecoder(enc).decode(b);
}

const BLOBURLS = new Map();
const blobat = (u) => { const k = u.indexOf('#'); return BLOBURLS.get(k < 0 ? u : u.slice(0, k)); };	// what a blob: URL is of
for (const [k, f] of Object.entries({
	createObjectURL(b) {
		opneeds('createObjectURL', 'URL', 1, arguments.length);
		if (!isblob(b) && !(typeof MediaSource === 'function' && b instanceof MediaSource))
			throw new TypeError("Failed to execute 'createObjectURL' on 'URL': Overload resolution failed.");
		const u = 'blob:' + origin(parseurl(pageurl)) + '/' + crypto.randomUUID();
		BLOBURLS.set(u, b);
		return u;
	},
	revokeObjectURL(u) {
		opneeds('revokeObjectURL', 'URL', 1, arguments.length);
		BLOBURLS.delete(str(u));
	},
}))
	defineProperty(URL, k, {value: f, writable: true, enumerable: true, configurable: true});

// ---- a form's data ----

const fileentry = (b, name) => {	// a File of blob b
	if (b instanceof File && name === undefined)
		return b;
	const f = new File([], name === undefined ? 'blob' : name, {type: b._type, lastModified: b instanceof File ? b._mod : undefined});
	f._b = b._b;
	return f;
};
class FormData {
	constructor(form = undefined, submitter = null) {
		hidden(this, {_l: []});
		if (form === undefined)
			return;
		if (!(form instanceof HTMLFormElement))
			throw notof("construct 'FormData'", 1, 'HTMLFormElement');
		if (submitter !== null && submitter !== undefined) {
			const b = submitter;
			if (!(b instanceof HTMLElement))
				throw notof("construct 'FormData'", 2, 'HTMLElement');
			if (!(b instanceof HTMLButtonElement && b.type === 'submit' || b instanceof HTMLInputElement && (b.type === 'submit' || b.type === 'image')))
				throw new TypeError("Failed to construct 'FormData': The specified element is not a submit button.");
			if (b.form !== form)
				throw new DOMException("Failed to construct 'FormData': The specified element is not owned by this form element.", 'NotFoundError');
		}
		this._l = formdatalist(idof(form), submitter ? idof(submitter) : 0);
	}
	_entry(op, args) {
		opneeds(op, 'FormData', 2, args.length);
		const k = stwellformed(args[0]), v = args[1];
		if (isblob(v))
			return [k, fileentry(v, args[2] === undefined ? undefined : stwellformed(args[2]))];
		if (args.length > 2)
			throw notof(`execute '${op}' on 'FormData'`, 2, 'Blob');
		return [k, stwellformed(v)];
	}
	append(name, value, filename = undefined) { fdof(this).push(this._entry('append', arguments)); }
	delete(name) { const l = fdof(this); opneeds('delete', 'FormData', 1, arguments.length); name = stwellformed(name); this._l = l.filter(([k]) => k !== name); }
	get(name) { const l = fdof(this); opneeds('get', 'FormData', 1, arguments.length); name = stwellformed(name); const e = l.find(([k]) => k === name); return e ? e[1] : null; }
	getAll(name) { const l = fdof(this); opneeds('getAll', 'FormData', 1, arguments.length); name = stwellformed(name); return l.filter(([k]) => k === name).map(([, v]) => v); }
	has(name) { const l = fdof(this); opneeds('has', 'FormData', 1, arguments.length); name = stwellformed(name); return l.some(([k]) => k === name); }
	set(name, value, filename = undefined) {
		const l = fdof(this), e = this._entry('set', arguments), at = l.findIndex(([k]) => k === e[0]);
		if (at < 0)
			l.push(e);
		else {
			l[at] = e;
			this._l = l.filter(([k], j) => j <= at || k !== e[0]);
		}
	}
}
const fdof = (o) => { strictly(o, FormData); return o._l; };
pairs(FormData, fdof);
for (const [k, n] of [['append', 2], ['set', 2], ['delete', 1], ['get', 1], ['getAll', 1], ['has', 1]])
	defineProperty(FormData.prototype[k], 'length', {value: n, configurable: true});
pairs(URLSearchParams, (o) => { strictly(o, URLSearchParams); return o._l; });

// a form's entries, with its formdata event
let FORMING = new Set();
function formdatalist(form, submitter, at = null, cs = 'UTF-8') {
	if (FORMING.has(form))
		throw domerr('InvalidStateError', "Failed to construct 'FormData': The form is constructing entry list.");
	FORMING.add(form);
	try {
		const d = new FormData();
		d._l = formentries(form, submitter, at, cs).map(([k, v]) => [stwellformed(k), typeof v === 'string' ? stwellformed(v) : v]);
		if (typeof FormDataEvent === 'function')
			fire(wrap(form), 'formdata', {bubbles: true, formData: d}, FormDataEvent);
		return d._l.slice();
	} finally {
		FORMING.delete(form);
	}
}

const crlf = (s) => s.replace(/\r\n?|\n/g, '\r\n');
const quoted = (s) => s.replace(/\n/g, '%0A').replace(/\r/g, '%0D').replace(/"/g, '%22');
function multipart(l, cs = 'utf-8') {	// [its bytes a character each, its boundary]
	const at = '----InferNodeFormBoundary' + Array.from(crypto.getRandomValues(new Uint8Array(12)), (n) => 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789ab'[n & 63]).join('');
	const out = [], text = (s) => out.push(bytesout(s, cs));
	for (const [k, v] of l) {
		text('--' + at + '\r\nContent-Disposition: form-data; name="' + quoted(crlf(k)) + '"');
		if (typeof v === 'string')
			text('\r\n\r\n' + crlf(v) + '\r\n');
		else {
			text('; filename="' + quoted(v._name) + '"\r\nContent-Type: ' + (v._type || 'application/octet-stream') + '\r\n\r\n');
			out.push(bytestr(v._b), '\r\n');
		}
	}
	text('--' + at + '--\r\n');
	return [out.join(''), at];
}
// a multipart/form-data body (bytes, a character each) as a list; null if it is none
function unmultipart(s, boundary) {
	const l = [], mark = '--' + boundary, u8 = (t) => unutf8(N.bytes('bin', t));
	let p = 0;
	if (!s.startsWith(mark)) {	// (what is before the first part is nothing's)
		p = s.indexOf('\r\n' + mark);
		if (p < 0)
			return null;
		p += 2;
	}
	for (;;) {
		p += mark.length;
		if (s.startsWith('--', p))
			return l;
		while (s[p] === ' ' || s[p] === '\t')
			p++;
		if (!s.startsWith('\r\n', p))
			return null;
		p += 2;
		let name = null, file = null, type = null;
		for (;;) {
			const e = s.indexOf('\r\n', p);
			if (e < 0)
				return null;
			if (e === p) {
				p += 2;
				break;
			}
			const line = s.slice(p, e), c = line.indexOf(':');
			p = e + 2;
			if (c <= 0)
				return null;
			const h = lowascii(line.slice(0, c)).trim(), v = line.slice(c + 1).trim();
			if (h === 'content-type')
				type = v;
			else if (h === 'content-disposition') {
				if (!/^form-data\s*(;|$)/i.test(v))
					return null;
				const get = (k) => {
					const m = new RegExp('[;\\s]' + k + '=(?:"((?:[^"])*)"|([^;\\s]*))', 'i').exec(v);
					return m ? u8((m[1] ?? m[2]).replace(/%0A/gi, '\n').replace(/%0D/gi, '\r').replace(/%22/g, '"')) : null;
				};
				name = get('name');
				file = get('filename');
			}
		}
		if (name === null)
			return null;
		let e = s.indexOf('\r\n' + mark, p);
		if (s.startsWith(mark, p))	// (one of nothing)
			e = p - 2;
		if (e < 0)
			return null;
		const body = s.slice(p, Math.max(p, e));
		l.push([name, file === null ? u8(body) : fileentry(new Blob(N.bytes('bin', body), type === null ? 'text/plain' : blobtype(type), KEY), file)]);
		p = e + 2;
	}
}

// ---- headers ----

const FORBIDDENHEADERS = new Set(('accept-charset accept-encoding access-control-request-headers access-control-request-method connection content-length cookie cookie2 date dnt ' +
	'expect host keep-alive origin referer set-cookie te trailer transfer-encoding upgrade via').split(' '));
const badmethod = (m) => /^(connect|trace|track)$/i.test(m);
const forbiddenheader = (k, v) => FORBIDDENHEADERS.has(k) || k.startsWith('proxy-') || k.startsWith('sec-') ||
	(k === 'x-http-method' || k === 'x-http-method-override' || k === 'x-method-override') && headersplit(v).some(badmethod);
const headervalue = (v) => v.replace(/^[\t\n\r ]+|[\t\n\r ]+$/g, '');
const unsafebyte = /[\0-\x08\x0a-\x1f"():<>?@[\\\]{}\x7f]/;
function safelisted(k, v) {	// CORS-safelisted (Fetch 2.2.2)
	if (v.length > 128)
		return false;
	switch (k) {
	case 'accept': return !unsafebyte.test(v);
	case 'accept-language': case 'content-language': return !/[^0-9A-Za-z *,\-.;=]/.test(v);
	case 'content-type': {
		if (unsafebyte.test(v))
			return false;
		const m = mimeparse(v);
		return !!m && ['application/x-www-form-urlencoded', 'multipart/form-data', 'text/plain'].includes(m.type);
	}
	case 'range': return /^bytes=\d+-\d*$/.test(v);
	}
	return false;
}
const NOCORSNAMES = ['accept', 'accept-language', 'content-language', 'content-type'];
class Headers {
	constructor(init = undefined, guard = undefined, key = undefined) {
		hidden(this, {_l: [], _guard: key === KEY ? guard : 'none', _shown: null});
		if (init !== undefined)
			this._fill(init);
	}
	_fill(init) {
		if (!isobj(init))
			throw new TypeError("Failed to construct 'Headers': The provided value is not of type '(record<ByteString, ByteString> or sequence<sequence<ByteString>>)'.");
		const it = init[Symbol.iterator], l = [];
		if (it !== undefined && it !== null) {
			if (typeof it !== 'function')
				throw new TypeError("Failed to construct 'Headers': The object must have a callable @@iterator property.");
			for (const p of {[Symbol.iterator]: () => Reflect.apply(it, init, [])}) {
				if (!isobj(p) || typeof p[Symbol.iterator] !== 'function')
					throw new TypeError("Failed to construct 'Headers': The provided value cannot be converted to a sequence.");
				l.push(Array.from(p, bytestring));
			}
			if (l.some((p) => p.length !== 2))
				throw new TypeError("Failed to construct 'Headers': Invalid value");
		} else
			for (const k of Reflect.ownKeys(init)) {
				const d = Reflect.getOwnPropertyDescriptor(init, k);
				if (d !== undefined && d.enumerable) {
					const name = bytestring(k);
					l.push([name, bytestring(init[k])]);
				}
			}
		for (const [k, v] of l)
			this._add(k, v);
	}
	// whether a change of (k, v) is one to be made
	_may(op, k, v) {
		if (!HTTPTOKEN.test(k))
			throw new TypeError(`Failed to execute '${op}' on 'Headers': Invalid name`);
		if (v !== undefined && /[\0\r\n]/.test(v))
			throw new TypeError(`Failed to execute '${op}' on 'Headers': Invalid value`);
		if (this._guard === 'immutable')
			throw new TypeError(`Failed to execute '${op}' on 'Headers': Headers are immutable`);
		return !(this._guard.startsWith('request') && forbiddenheader(k, v ?? '')) && !(this._guard === 'response' && (k === 'set-cookie' || k === 'set-cookie2'));
	}
	_add(k, v) {
		v = headervalue(v);
		const lk = lowascii(k);
		if (!this._may('append', lk, v))
			return;
		if (this._guard === 'request-no-cors') {
			const was = this._get(lk);
			if (!safelisted(lk, was === null ? v : was + ', ' + v) || lk === 'range')
				return;
		}
		this._shown = null;
		this._l.push([lk, v]);
		if (this._guard === 'request-no-cors')
			this._noprivileged();
	}
	_noprivileged() { this._l = this._l.filter(([k]) => k !== 'range'); }
	_get(k) {
		const l = this._l.filter(([a]) => a === k);
		return l.length ? l.map(([, v]) => v).join(', ') : null;
	}
	append(name, value) {
		strictly(this, Headers);
		opneeds('append', 'Headers', 2, arguments.length);
		this._add(bytestring(name), bytestring(value));
	}
	delete(name) {
		strictly(this, Headers);
		opneeds('delete', 'Headers', 1, arguments.length);
		const k = lowascii(bytestring(name));
		if (!this._may('delete', k))
			return;
		if (this._guard === 'request-no-cors' && !NOCORSNAMES.includes(k) && k !== 'range')
			return;
		this._shown = null;
		this._l = this._l.filter(([a]) => a !== k);
		if (this._guard === 'request-no-cors')
			this._noprivileged();
	}
	get(name) {
		strictly(this, Headers);
		opneeds('get', 'Headers', 1, arguments.length);
		const k = lowascii(bytestring(name));
		if (!HTTPTOKEN.test(k))
			throw new TypeError("Failed to execute 'get' on 'Headers': Invalid name");
		return this._get(k);
	}
	getSetCookie() { strictly(this, Headers); return this._l.filter(([k]) => k === 'set-cookie').map(([, v]) => v); }
	has(name) {
		strictly(this, Headers);
		opneeds('has', 'Headers', 1, arguments.length);
		const k = lowascii(bytestring(name));
		if (!HTTPTOKEN.test(k))
			throw new TypeError("Failed to execute 'has' on 'Headers': Invalid name");
		return this._l.some(([a]) => a === k);
	}
	set(name, value) {
		strictly(this, Headers);
		opneeds('set', 'Headers', 2, arguments.length);
		const k = lowascii(bytestring(name)), v = headervalue(bytestring(value));
		if (!this._may('set', k, v))
			return;
		if (this._guard === 'request-no-cors' && (!safelisted(k, v) || k === 'range'))
			return;
		this._put(k, v);
		if (this._guard === 'request-no-cors')
			this._noprivileged();
	}
	_put(k, v) {
		this._shown = null;
		const at = this._l.findIndex(([a]) => a === k);
		if (at < 0)
			this._l.push([k, v]);
		else {
			this._l[at] = [k, v];
			this._l = this._l.filter(([a], j) => j <= at || a !== k);
		}
	}
	_sorted() {
		if (this._shown)
			return this._shown;
		const r = [];
		for (const k of [...new Set(this._l.map(([a]) => a))].sort())
			if (k === 'set-cookie')
				for (const [a, v] of this._l)
					a === k && r.push([k, v]);
			else
				r.push([k, this._get(k)]);
		return this._shown = r;
	}
}
pairs(Headers, (o) => { strictly(o, Headers); return o._sorted(); });
const headersof = (l, guard) => { const h = new Headers(undefined, guard, KEY); h._l = l; return h; };

function parseheaders(s) {	// a response's, a line each
	const l = [];
	for (const line of str(s).split(/\r?\n/)) {
		const k = line.indexOf(':');
		if (k > 0)
			l.push([lowascii(line.slice(0, k)).trim(), headervalue(line.slice(k + 1))]);
	}
	return headersof(l, 'none');
}
function headerlines(h) {	// _as: names as they were first written, by their lower case
	let s = '';
	for (const [k, v] of h._l)
		s += (h._as && h._as[k] || k) + ': ' + v + '\n';
	return s;
}

// ---- requests to the host ----

const NULHEADER = 'a NUL in the header of what came';
const FETCHES = new Map();
let fetchid = 0;

const CONNECTING = new Set(['fetch', 'xmlhttprequest', 'beacon']);	// (what connect-src is asked about)
// live: done may be given a Coming for the body
function startfetch(method, url, headers, body, done, kind, live = false) {
	const id = ++fetchid, t0 = N.now();
	if (CONNECTING.has(kind) && cspblocks(CONNECTSRC, url)) {
		FETCHES.set(id, done);
		queuetask(() => fetched(id, 0, '', url, '', '', 'refused by the page\'s Content Security Policy'));
		return id;
	}
	FETCHES.set(id, !/^https?:/.test(url) ? done : (status, st, u, header, ...rest) => {
		if (String(header).includes('\0'))	// (no header has one: RFC 9110 5.5)
			return done(0, '', u, '', '', NULHEADER);
		if (rest[0] instanceof Coming)
			rest[0].timed = (n) => fetchtimed(url, kind || 'fetch', t0, status, u, header, n);
		else
			fetchtimed(url, kind || 'fetch', t0, status, u, header, rest[0]);
		done(status, st, u, header, ...rest);
	});
	if (url.startsWith('blob:')) {
		const b = blobat(url);
		queuetask(() => fetched(id, ...blobfetch(method, url, b)));
		return id;
	}
	live &&= /^https?:/.test(url);
	if (body instanceof Bin)
		N.fetch(id, method, url, headers, body.s, true, live);
	else
		N.fetch(id, method, url, headers, body, false, live);
	return id;
}
function stopfetch(id) {	// nobody wants it, or the rest of it
	if (FETCHES.delete(id))
		N.fetchstop(id);
}

// a body that is coming: its bytes so far not taken, a character each, and
// who is told (wake) of more, and (over) of its end, with why if it was cut
class Coming {	// (its own whatever a page has given Object.prototype)
	l = [];
	size = 0;
	ended = false;
	err = undefined;
	wake = null;
	over = null;
	timed = null;
	constructor(id) { defineProperty(this, 'id', {value: id}); }
	take() {
		const s = this.l.length === 1 ? this.l[0] : this.l.join('');
		this.l = [];
		return s;
	}
}
function fetchhead(id, status, statustext, url, header) {
	const done = FETCHES.get(id);
	if (!done)
		return;
	const v = new Coming(id);
	FETCHES.set(id, v);
	done(status, statustext, url, header, v, undefined);
}
function fetchpart(id, s) {
	const v = FETCHES.get(id);
	if (!v)
		return;
	v.l.push(s);
	v.size += s.length;
	if (v.wake)
		v.wake();
}
function fetchend(id, err) {
	const v = FETCHES.get(id);
	if (!v)
		return;
	FETCHES.delete(id);
	v.ended = true;
	v.err = err;
	if (v.timed)
		v.timed(v.size);
	if (v.over)
		v.over(err);
}
// a blob: URL's answer (Fetch 4.3): as fetched has it, but its id
function blobfetch(method, url, b, range = null) {
	if (method !== 'GET' || !b || !isblob(b))
		return [0, '', url, '', '', 'no such blob'];
	const n = b._b.length;
	let d = b._b, status = 200, st = 'OK', h = '';
	if (range !== null) {
		const m = /^bytes[\t ]*=[\t ]*(\d*)[\t ]*-[\t ]*(\d*)$/.exec(range);
		if (!m || m[1] === '' && m[2] === '')
			return [0, '', url, '', '', 'a range that is none'];
		let s = m[1] === '' ? Math.max(0, n - +m[2]) : +m[1], e = m[1] === '' || m[2] === '' ? n - 1 : Math.min(+m[2], n - 1);
		if (s >= n || m[1] !== '' && m[2] !== '' && +m[2] < +m[1])
			return [0, '', url, '', '', 'a range the blob does not have'];
		d = d.slice(s, e + 1);
		status = 206;
		st = 'Partial Content';
		h = 'Content-Range: bytes ' + s + '-' + e + '/' + n + '\n';
	}
	h = 'Content-Length: ' + d.length + '\nContent-Type: ' + b._type + '\n' + h;
	return [status, st, url, h, '', undefined, bytestr(d)];
}

// CORS: the page's /mnt/web is an origin filter (appl/lib/web/originfs.b),
// not webfs: it sends the Origin, makes the preflight, decides the
// cookies, judges each redirection, and gives a cross-origin response back
// only if CORS lets this origin read it.  A request says only its mode,
// credentials and what to do with a redirection.
function pageorigin() {
	const u = parseurl(pageurl);
	return u ? origin(u) : 'null';
}
function crossorigin(url) {
	if (/^(data|blob|about):/i.test(url))
		return false;
	const u = parseurl(url);
	return !u || origin(u) !== pageorigin() || origin(u) === 'null';
}

// a response's body comes as text, and as bytes (raw, a character
// each) when they are not UTF-8
function fetched(id, status, statustext, url, header, body, err, raw) {
	const done = FETCHES.get(id);
	if (!done)
		return;
	FETCHES.delete(id);
	done(status, statustext, url, header, raw !== undefined ? new Bin(raw) : body, err);
}

// ---- bodies ----
//
// One is {src, stream, used, gone}: src its bytes, or text, where they
// are known, stream its ReadableStream once there is one, used whether it
// has been read with none made, gone [why] if it was given up.

const bodymake = (src, stream = null) => ({src, stream, used: false, gone: null, live: null, want: null});
// one that is coming (live, a Coming, until it is all there or cut);
// want [ok, bad] whoever is to have it whole
function bodylive(v) {
	const b = bodymake('');
	b.live = v;
	v.over = (err) => {
		b.live = null;
		const w = b.want;
		b.want = null;
		if (err !== undefined) {
			b.gone = [new TypeError('network error')];
			if (w)
				w[1](b.gone[0]);
		} else {
			b.src = new Bin(v.take());
			if (w)
				w[0](b.src);
		}
	};
	return b;
}
function livestream(b) {	// and as a stream of them
	const v = b.live;
	let d = null, c;
	const give = () => {
		const some = v.l.length > 0;
		if (some)
			byenqueue(c, N.bytes('bin', v.take()));
		if (v.ended && c.s.state === 'readable') {	// (its own: b's may be one of two made of it)
			byclose(c);
			if (!some && c.into.length)
				byrespond(c, 0);
		}
		return some || v.ended;
	}, wake = () => {
		if (d === null) {
			if (v.ended && v.l.length === 0)
				give();
			return;
		}
		const p = d;
		d = null;
		if (give())
			p.keep();
		else
			d = p;
	};
	v.wake = wake;
	v.over = (err) => {
		b.live = null;
		if (err !== undefined) {
			if (c.s.state === 'readable')
				byerror(c, new TypeError('network error'));
		} else
			wake();
	};
	return rsmakebytes((o) => { c = byof(o); }, () => {
		if (give())
			return pval();
		d = pledge();
		return d.p;
	}, () => { stopfetch(v.id); return pval(); });
}
function bytestream(b) {	// a stream of bytes (or of what they are made from)
	return rsmakebytes((c) => { if (bodysize(b) === 0) byclose(byof(c)); }, (o) => {
		const c = byof(o);
		byenqueue(c, new Uint8Array(bodybytes(b)));
		byclose(c);
		if (c.into.length)
			byrespond(c, 0);
		return pval();
	}, () => pval());
}
function bodystream(b) {
	if (b.stream === null) {
		b.stream = b.live && !b.used && !b.gone ? livestream(b) : bytestream(b.used ? '' : b.src);
		if (b.used) {	// (read with no stream made: as the reading would have left it)
			const s = rsof(b.stream);
			s.disturbed = true;
			rgtake(rgmake(false), s);
		} else if (b.gone)
			byerror(byof(rsof(b.stream).c), b.gone[0]);
	}
	return b.stream;
}
const bodyused = (b) => b !== null && (b.used || b.stream !== null && rsof(b.stream).disturbed);
const bodylocked = (b) => b !== null && b.stream !== null && rsof(b.stream).reader !== undefined;
function bodyall(b, ok, bad) {	// what it holds is ok's (no promise is kept with it: the page may have given objects a then)
	if (b === null)
		return ok('');
	if (b.gone)
		return bad(b.gone[0]);
	if (b.stream === null) {
		b.used = true;
		if (b.live) {
			b.want = [ok, bad];
			return undefined;
		}
		return ok(b.src);
	}
	const r = rgmake(false), l = [];
	rgtake(r, rsof(b.stream));
	const step = () => drread(r, {
		chunk(v) {
			if (!(v instanceof Uint8Array)) {
				const e = new TypeError('Received a chunk that is not a Uint8Array');
				pquiet(rgcancel(r, e));
				bad(e);
				return;
			}
			l.push(v);
			queueMicrotask(step);
		},
		close: () => ok(l.length ? joinbytes(l) : ''),
		error: bad,
	});
	step();
}
// what a body is made of (Fetch 2.2.5, extract): [body, its type or null]
function bodyof(v, keepalive = false) {
	if (typeof v === 'string' || v instanceof Bin)
		return [bodymake(v), typeof v === 'string' ? 'text/plain;charset=UTF-8' : null];
	if (isrs(v)) {
		if (keepalive)
			throw new TypeError('A stream cannot be the body of a request that is kept alive.');
		const s = rsof(v);
		if (s.disturbed || s.reader)
			throw new TypeError('Body stream is locked or disturbed');
		return [bodymake(null, v), null];
	}
	if (isblob(v))
		return [bodymake(v._b), v._type || null];
	if (v instanceof ArrayBuffer || ArrayBuffer.isView(v))
		return [bodymake(bytesof(v)), null];
	if (v instanceof FormData) {
		const [s, at] = multipart(v._l);
		return [bodymake(new Bin(s)), 'multipart/form-data; boundary=' + at];
	}
	if (v instanceof URLSearchParams)
		return [bodymake(v.toString()), 'application/x-www-form-urlencoded;charset=UTF-8'];
	return [bodymake(stwellformed(v)), 'text/plain;charset=UTF-8'];
}
function bodyclone(b) {
	if (b === null)
		return null;
	if (b.live && !b.gone)
		bodystream(b);
	if (b.stream === null) {
		const c = bodymake(b.src);
		c.gone = b.gone;
		return c;
	}
	const s = rsof(b.stream), [one, two] = isby(s.c) ? bytee(s) : rstee(s, true);
	b.stream = one;
	return bodymake(null, two);
}
function bodyread(o, as) {
	const b = o._b;
	if (bodyused(b))
		return pbad(new TypeError('body stream already read'));
	if (bodylocked(b))
		return pbad(new TypeError('body stream is locked'));
	const d = pledge();
	bodyall(b, (s) => { try { d.keep(as(s)); } catch (e) { d.fail(e); } }, d.fail);
	return d.p;
}
const bodytype = (o) => { const m = mimeofheader(o._headers._get('content-type')); return m ? mimetext(m) : ''; };
const BODY = {	// (what a Request and a Response both have)
	get body() { const b = bodied(this)._b; return b === null ? null : bodystream(b); },
	get bodyUsed() { return bodyused(bodied(this)._b); },
	arrayBuffer() { return isbodied(this) ? bodyread(this, (s) => new Uint8Array(bodybytes(s)).buffer) : pbad(nobrand()); },
	blob() { return isbodied(this) ? bodyread(this, (s) => new Blob(new Uint8Array(bodybytes(s)), blobtype(bodytype(this)), KEY)) : pbad(nobrand()); },
	bytes() { return isbodied(this) ? bodyread(this, (s) => new Uint8Array(bodybytes(s))) : pbad(nobrand()); },
	formData() {
		if (!isbodied(this))
			return pbad(nobrand());
		return bodyread(this, (s) => {
			const m = mimeofheader(this._headers._get('content-type')), d = new FormData();
			let l = null;
			if (m && m.type === 'multipart/form-data' && m.params.has('boundary'))
				l = unmultipart(s instanceof Bin ? s.s : bytestr(bodybytes(s)), m.params.get('boundary'));
			else if (m && m.type === 'application/x-www-form-urlencoded') {
				const p = new URLSearchParams();
				p._load(bodytext(s));
				l = p._l;
			}
			if (l === null)
				throw new TypeError("Failed to fetch: the body is no form's data");
			d._l = l;
			return d;
		});
	},
	json() { return isbodied(this) ? bodyread(this, (s) => JSON.parse(nobom(bodytext(s)))) : pbad(nobrand()); },
	text() { return isbodied(this) ? bodyread(this, (s) => nobom(bodytext(s))) : pbad(nobrand()); },
	textStream() {
		const b = bodied(this)._b;
		if (bodyused(b) || bodylocked(b))
			throw new TypeError('body stream already read');
		return (b === null ? bytestream('') : bodystream(b)).pipeThrough(new TextDecoderStream());
	},
};
const isbodied = (o) => isobj(o) && (o instanceof Request || o instanceof Response) && Object.hasOwn(o, '_b');
const bodied = (o) => { if (!isbodied(o)) throw nobrand(); return o; };
const withbody = (C) => Object.defineProperties(C.prototype, Object.getOwnPropertyDescriptors(BODY));

// ---- requests ----

const stoneof = (o, k, l) => {	// an enumerated member
	const v = o[k];
	if (v === undefined)
		return undefined;
	const s = str(v);
	if (!l.includes(s))
		throw new TypeError(`Failed to read the '${k}' property from 'RequestInit': The provided value '${s}' is not a valid enum value.`);
	return s;
};
function methodof(m) {
	m = bytestring(m);
	if (!HTTPTOKEN.test(m))
		throw new TypeError(`'${m}' is not a valid HTTP method.`);
	if (badmethod(m))
		throw new TypeError(`'${m}' HTTP method is unsupported.`);
	const u = m.toUpperCase();
	return ['DELETE', 'GET', 'HEAD', 'OPTIONS', 'POST', 'PUT'].includes(u) ? u : m;
}
const POLICIES = ['', 'no-referrer', 'no-referrer-when-downgrade', 'same-origin', 'origin', 'strict-origin', 'origin-when-cross-origin', 'strict-origin-when-cross-origin', 'unsafe-url'];
class Request {
	constructor(input, init = undefined) {
		ctorneeds('Request', 1, arguments.length);
		const was = isbodied(input) && input instanceof Request ? input : null;
		const url0 = was ? '' : stwellformed(input);
		const o = dictof(init, 'The RequestInit');
		// (the members in the order a dictionary's are read)
		const body = o.body, cache = stoneof(o, 'cache', ['default', 'no-store', 'reload', 'no-cache', 'force-cache', 'only-if-cached']),
			creds = stoneof(o, 'credentials', ['omit', 'same-origin', 'include']), duplex = stoneof(o, 'duplex', ['half']), hdrs = o.headers,
			integrity = o.integrity === undefined ? undefined : str(o.integrity), keepalive = o.keepalive, method = o.method === undefined ? undefined : bytestring(o.method),
			mode = stoneof(o, 'mode', ['navigate', 'same-origin', 'no-cors', 'cors']);
		stoneof(o, 'priority', ['high', 'low', 'auto']);
		const redirect = stoneof(o, 'redirect', ['follow', 'error', 'manual']), referrer = o.referrer === undefined ? undefined : stwellformed(o.referrer),
			policy = stoneof(o, 'referrerPolicy', POLICIES), signal = o.signal;
		if (signal !== undefined && signal !== null && !(signal instanceof AbortSignal))
			throw new TypeError("Failed to construct 'Request': member signal is not of type AbortSignal.");
		if (o.window !== undefined && o.window !== null)
			throw new TypeError("Failed to construct 'Request': member window can only be null.");
		const r = was ? {...was._r} : {url: null, method: 'GET', mode: 'cors', credentials: 'same-origin', cache: 'default', redirect: 'follow', referrer: 'about:client',
			policy: '', integrity: '', keepalive: false, blob: undefined};
		if (!was) {
			const u = parseurl(url0, baseurl());
			if (!u)
				throw new TypeError("Failed to construct 'Request': Failed to parse URL from " + url0);
			if (u.username || u.password)
				throw new TypeError("Failed to construct 'Request': Request cannot be constructed from a URL that includes credentials: " + url0);
			r.url = serialize(u);
			if (r.url.startsWith('blob:'))
				r.blob = blobat(r.url);
		}
		if (mode === 'navigate')
			throw new TypeError("Failed to construct 'Request': Cannot construct a Request with a RequestInit whose mode member is set as 'navigate'.");
		const any = init !== undefined && init !== null && Object.keys(Object(init)).length > 0;
		if (any && was) {
			r.referrer = 'about:client';
			r.policy = '';
		}
		if (referrer !== undefined) {
			if (referrer === '')
				r.referrer = '';
			else {
				const u = parseurl(referrer, baseurl());
				if (!u)
					throw new TypeError("Failed to construct 'Request': Referrer '" + referrer + "' is not a valid URL.");
				const s = serialize(u);
				r.referrer = s === 'about:client' || origin(u) !== pageorigin() ? 'about:client' : s;
			}
		}
		if (policy !== undefined)
			r.policy = policy;
		if (mode !== undefined)
			r.mode = mode;
		if (creds !== undefined)
			r.credentials = creds;
		if (cache !== undefined)
			r.cache = cache;
		if (r.cache === 'only-if-cached' && r.mode !== 'same-origin')
			throw new TypeError("Failed to construct 'Request': 'only-if-cached' can be set only with 'same-origin' mode");
		if (redirect !== undefined)
			r.redirect = redirect;
		if (integrity !== undefined)
			r.integrity = integrity;
		if (keepalive !== undefined)
			r.keepalive = !!keepalive;
		if (method !== undefined)
			r.method = methodof(method);
		const guard = r.mode === 'no-cors' ? 'request-no-cors' : 'request';
		if (r.mode === 'no-cors' && !['GET', 'HEAD', 'POST'].includes(r.method))
			throw new TypeError(`Failed to construct 'Request': '${r.method}' is unsupported in no-cors mode.`);
		const h = new Headers(undefined, guard, KEY);
		if (hdrs !== undefined)
			h._fill(hdrs);
		else if (was)
			if (guard === was._headers._guard || guard === 'request')
				h._l = was._headers._l.slice();
			else
				for (const [k, v] of was._headers._l)
					h._add(k, v);
		const old = was ? was._b : null;
		if ((body !== undefined && body !== null || old) && (r.method === 'GET' || r.method === 'HEAD'))
			throw new TypeError("Failed to construct 'Request': Request with GET/HEAD method cannot have body.");
		let b = null;
		if (body !== undefined && body !== null) {
			let type;
			[b, type] = bodyof(body, r.keepalive);
			if (type !== null && !h._l.some(([k]) => k === 'content-type'))
				h._add('Content-Type', type);
			if (b.src === null) {
				if (duplex === undefined)
					throw new TypeError("Failed to construct 'Request': The `duplex` member must be specified for a request with a streaming body");
				if (r.mode !== 'same-origin' && r.mode !== 'cors')
					throw new TypeError("Failed to construct 'Request': If request is made from ReadableStream, mode should be \"same-origin\" or \"cors\"");
			}
		} else if (old) {
			if (bodyused(old) || bodylocked(old))
				throw new TypeError("Failed to construct 'Request': Cannot construct a Request with a Request object that has already been used.");
			if (old.stream === null)
				b = bodymake(old.src);
			else {
				const t = tsmake(undefined);
				pquiet(rspipe(rsof(old.stream), wsof(t.writable), {}));
				b = bodymake(null, t.readable);
			}
			old.used = true;
		}
		const from = signal !== undefined ? signal : was ? was : null;
		hidden(this, {_r: r, _headers: h, _b: b, _from: from, _signal: null});
	}
	get method() { return reqst(this).method; }
	get url() { return reqst(this).url; }
	get headers() { reqst(this); return this._headers; }
	get destination() { reqst(this); return ''; }
	get referrer() { return reqst(this).referrer; }
	get referrerPolicy() { return reqst(this).policy; }
	get mode() { return reqst(this).mode; }
	get credentials() { return reqst(this).credentials; }
	get cache() { return reqst(this).cache; }
	get redirect() { return reqst(this).redirect; }
	get integrity() { return reqst(this).integrity; }
	get keepalive() { return reqst(this).keepalive; }
	get isReloadNavigation() { reqst(this); return false; }
	get isHistoryNavigation() { reqst(this); return false; }
	get signal() {	// (made when it is asked for: one of its own, that follows what it was given)
		reqst(this);
		if (this._signal === null) {
			const f = this._from;
			this._signal = signalof(f === null ? [] : [f instanceof AbortSignal ? f : f.signal]);
		}
		return this._signal;
	}
	get duplex() { reqst(this); return 'half'; }
	clone() {
		reqst(this);
		if (bodyused(this._b) || bodylocked(this._b))
			throw new TypeError("Failed to execute 'clone' on 'Request': Request body is already used");
		const r = new Request(this._r.url.startsWith('blob:') || /^[a-z][-+.a-z0-9]*:/i.test(this._r.url) ? this._r.url : '');
		r._r = {...this._r};
		r._headers = headersof(this._headers._l.slice(), this._headers._guard);
		r._b = bodyclone(this._b);
		r._from = this;
		return r;
	}
}
const reqst = (o) => { if (!isbodied(o) || !(o instanceof Request)) throw nobrand(); return o._r; };
withbody(Request);

// ---- responses ----

const NULLSTATUS = [101, 103, 204, 205, 304];
class Response {
	constructor(body = null, init = undefined) {
		const o = dictof(init, 'The ResponseInit');
		const hdrs = o.headers, status = o.status === undefined ? 200 : o.status & 0xffff, st = o.statusText === undefined ? '' : bytestring(o.statusText);
		if (body !== null && body !== undefined && !isobj(body))
			body = stwellformed(body);
		if (status < 200 || status > 599)
			throw new RangeError(`Failed to construct 'Response': The status provided (${status}) is outside the range [200, 599].`);
		if (!QUOTEDS.test(st))
			throw new TypeError("Failed to construct 'Response': Invalid statusText");
		const h = new Headers(undefined, 'response', KEY);
		if (hdrs !== undefined)
			h._fill(hdrs);
		let b = null;
		if (body !== null && body !== undefined) {
			let type;
			[b, type] = bodyof(body);
			if (NULLSTATUS.includes(status))
				throw new TypeError("Failed to construct 'Response': Response with null body status cannot have body");
			if (type !== null && !h._l.some(([k]) => k === 'content-type'))
				h._add('Content-Type', type);
		}
		hidden(this, {_r: {type: 'default', url: '', redirected: false, status, st}, _headers: h, _b: b});
	}
	static error() { return response({type: 'error', url: '', redirected: false, status: 0, st: ''}, headersof([], 'immutable'), null); }
	static redirect(url, status = 302) {
		opneeds('redirect', 'Response', 1, arguments.length);
		url = stwellformed(url);
		status = status & 0xffff;
		const u = parseurl(url, baseurl());
		if (!u)
			throw new TypeError("Failed to execute 'redirect' on 'Response': Invalid URL");
		if (![301, 302, 303, 307, 308].includes(status))
			throw new RangeError("Failed to execute 'redirect' on 'Response': Invalid status code");
		return response({type: 'default', url: '', redirected: false, status, st: ''}, headersof([['location', serialize(u)]], 'immutable'), null);
	}
	static json(data, init = undefined) {
		opneeds('json', 'Response', 1, arguments.length);
		const s = JSON.stringify(data);
		if (s === undefined)
			throw new TypeError("Failed to execute 'json' on 'Response': The data is not JSON serializable");
		const r = new Response(null, init);
		if (NULLSTATUS.includes(r._r.status))
			throw new TypeError("Failed to execute 'json' on 'Response': Response with null body status cannot have body");
		r._b = bodymake(s);
		if (!r._headers._l.some(([k]) => k === 'content-type'))
			r._headers._l.push(['content-type', 'application/json']);
		return r;
	}
	get type() { return respo(this).type; }
	get url() { return respo(this).url; }
	get redirected() { return respo(this).redirected; }
	get status() { return respo(this).status; }
	get ok() { const n = respo(this).status; return n >= 200 && n <= 299; }
	get statusText() { return respo(this).st; }
	get headers() { respo(this); return this._headers; }
	clone() {
		respo(this);
		if (bodyused(this._b) || bodylocked(this._b))
			throw new TypeError("Failed to execute 'clone' on 'Response': Response body is already used");
		return response({...this._r}, headersof(this._headers._l.slice(), this._headers._guard), bodyclone(this._b));
	}
}
const respo = (o) => { if (!isbodied(o) || !(o instanceof Response)) throw nobrand(); return o._r; };
function response(r, headers, body) {
	const o = Object.create(Response.prototype);
	hidden(o, {_r: r, _headers: headers, _b: body});
	return o;
}
withbody(Response);

// ---- fetch ----

function abortreason(signal) {
	return signal.reason !== undefined ? signal.reason : domerr('AbortError', 'The user aborted a request.');
}
const isnocookie = ([k]) => k !== 'set-cookie' && k !== 'set-cookie2';

function fetch(input, init = undefined) {
	const out = pledge();
	let q;
	try {
		if (!arguments.length)
			opneeds('fetch', 'Window', 1, 0);
		q = new Request(input, init);
	} catch (x) {
		out.fail(x);
		return out.p;
	}
	const r = q._r, signal = q._from === null ? null : q._from instanceof AbortSignal ? q._from : q._from._signal || q._from._from && q._from.signal;
	let id = 0, given = null, off = () => {};
	const giveup = () => {
		const e = abortreason(signal), b = q._b;
		if (id)
			stopfetch(id);
		if (given && given._b && given._b.live)
			stopfetch(given._b.live.id);
		out.fail(e);
		for (const x of [b, given && given._b])
			if (x && x.want) {	// (it was being read)
				x.gone = [e];
				x.want[1](e);
				x.want = null;
			} else if (x && !(x.used && x.stream === null)) {
				x.gone = [e];
				const s = x.stream && rsof(x.stream);
				if (s && s.state === 'readable')
					if (x === b)
						pquiet(rscancel(s, e));
					else if (isby(s.c))
						byerror(byof(s.c), e);
					else
						rderror(rdof(s.c), e);
			}
	};
	if (signal) {
		if (signal.aborted) {
			if (q._b && q._b.stream)
				pquiet(rscancel(rsof(q._b.stream), abortreason(signal)));
			out.fail(abortreason(signal));
			return out.p;
		}
		onabort(signal, giveup);
	}
	const bad = (why) => out.fail(new TypeError('Failed to fetch' + (why ? ': ' + why : '')));
	const done = (status, st, url, header, body, err) => {
		id = 0;
		if (err === 'opaqueredirect') {
			given = response({type: 'opaqueredirect', url: r.url.replace(/#.*/, ''), redirected: false, status: 0, st: ''}, headersof([], 'immutable'), null);
			out.keep(given);
			return;
		}
		if (err !== undefined || status === 0) {
			if (err !== undefined && /^blocked by CORS/.test(err))
				console.error(err);
			bad();
			return;
		}
		if (status === -1) {
			out.keep(response({type: 'opaque', url: '', redirected: false, status: 0, st: ''}, headersof([], 'immutable'), null));
			return;
		}
		const whole = body === undefined || body === null ? '' : body;
		if (r.integrity !== '' && !(whole instanceof Coming) && !integral(r.integrity, whole)) {
			bad('its integrity is not what was asked for');
			return;
		}
		url = url.replace(/#.*/, '');
		const asked = r.url.replace(/#.*/, '');
		given = response({type: r.mode !== 'same-origin' && (crossorigin(asked) || crossorigin(url)) ? 'cors' : 'basic', url, redirected: url !== asked, status, st},
			headersof(parseheaders(header)._l.filter(isnocookie), 'immutable'), NULLSTATUS.includes(status) || r.method === 'HEAD' ? null : whole instanceof Coming ? bodylive(whole) : bodymake(whole));
		out.keep(given);
	};
	const send = (body) => {
		if (signal && signal.aborted)
			return;
		const h = headersof(q._headers._l.slice(), 'none');
		if (!h._l.some(([k]) => k === 'accept'))
			h._l.push(['accept', '*/*']);
		if (r.url.startsWith('blob:')) {
			const range = h._get('range');
			id = ++fetchid;
			FETCHES.set(id, done);
			queuetask(() => { id && fetched(id, ...blobfetch(r.method, r.url, r.blob, range)); });
			return;
		}
		if (/^about:/.test(r.url)) {
			bad();
			return;
		}
		if (r.mode === 'same-origin' && crossorigin(r.url) || r.mode === 'no-cors' && r.redirect !== 'follow' && crossorigin(r.url)) {
			bad();
			return;
		}
		if (['no-store', 'reload'].includes(r.cache) && !h._l.some(([k]) => k === 'pragma' || k === 'cache-control'))
			h._l.push(['own pragma', 'no-cache'], ['own cache-control', 'no-cache']);	// (its own, not the page's: no preflight asks of them)
		else if (r.cache === 'no-cache' && !h._l.some(([k]) => k === 'cache-control'))
			h._l.push(['own cache-control', 'max-age=0']);
		id = corsfetch(r.method, r.url, h, body, r.credentials, r.mode, done, r.redirect, r.integrity === '', r.cache);
	};
	if (q._b === null)
		send(null);
	else if (q._b.stream === null) {
		const src = q._b.src;
		q._b.used = true;
		send(typeof src === 'string' || src instanceof Bin ? src : new Bin(bytestr(src)));
	} else
		bodyall(q._b, (s) => send(typeof s === 'string' ? s : new Bin(bytestr(s))), out.fail);
	return out.p;
}

// a script's request: (method, url, headers, body, credentials, mode, done)
function corsfetch(method, url, headers, body, creds, mode, done, redirect = 'follow', live = true, cache = 'default') {
	const lines = (cache !== 'default' ? 'cache ' + cache + '\n' : '') + 'mode ' + mode + '\ncredentials ' + creds + '\nredirect ' + redirect + '\n' + headerlines(headers);
	if (mode === 'no-cors')	// sent, but nothing of another origin's is given back: an opaque response
		return startfetch(method, url, lines, body, (status, st, u, header, b, err0) => {
			const err = /^blocked: /.test(err0) ? undefined : err0;	// (by its type, by originfs, which gives none of it: as empty as any)
			crossorigin(url) || err0 !== err || err === undefined && crossorigin(u) ? done(err !== undefined ? 0 : -1, '', '', '', '', err) : done(status, st, u, header, b, err);
		}, 'fetch', live);
	return startfetch(method, url, lines, body, done, 'fetch', live);
}

// ---- giving up (DOM 3) ----

class AbortSignal extends EventTarget {
	constructor(key) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		super();
		hidden(this, {_aborted: false, _reason: undefined, _acts: [], _of: null, _deps: null});
	}
	get aborted() { strictly(this, AbortSignal); return this._aborted; }
	get reason() { strictly(this, AbortSignal); return this._reason; }
	throwIfAborted() { strictly(this, AbortSignal); if (this._aborted) throw this._reason; }
	_abort(reason) {
		if (this._aborted)
			return;
		const l = [this];
		this._aborted = true;
		this._reason = reason === undefined ? domerr('AbortError', 'signal is aborted without reason') : reason;
		for (const d of this._deps || [])
			if (!d._aborted) {
				d._aborted = true;
				d._reason = this._reason;
				l.push(d);
			}
		for (const s of l) {
			const acts = s._acts;
			s._acts = [];
			for (const f of acts)
				f();
			fire(s, 'abort', {});
		}
	}
	static abort(reason = undefined) {
		const s = new AbortSignal(KEY);
		s._aborted = true;
		s._reason = reason === undefined ? domerr('AbortError', 'signal is aborted without reason') : reason;
		return s;
	}
	static timeout(ms) {
		opneeds('timeout', 'AbortSignal', 1, arguments.length);
		ms = +ms;
		if (!(ms > -1 && ms <= Number.MAX_SAFE_INTEGER))
			throw new TypeError("Failed to execute 'timeout' on 'AbortSignal': Value is outside the 'unsigned long long' value range.");
		const s = new AbortSignal(KEY);
		if (ms < 0x7fffffff)
			setTimeout(() => s._abort(domerr('TimeoutError', 'signal timed out')), ms);
		return s;
	}
	static any(signals) {
		opneeds('any', 'AbortSignal', 1, arguments.length);
		if (!isobj(signals) || typeof signals[Symbol.iterator] !== 'function')
			throw new TypeError("Failed to execute 'any' on 'AbortSignal': The provided value cannot be converted to a sequence.");
		return signalof(Array.from(signals, (x) => {
			if (!(x instanceof AbortSignal))
				throw new TypeError("Failed to execute 'any' on 'AbortSignal': Failed to convert value to 'AbortSignal'.");
			return x;
		}));
	}
}
handlerprops(AbortSignal.prototype, ['abort']);
const onabort = (s, f) => s._acts.push(f);	// (told before its listeners)
function signalof(l, s = new AbortSignal(KEY)) {	// one that follows those of l (create a dependent abort signal)
	const a = l.find((x) => x._aborted);
	if (a) {
		s._aborted = true;
		s._reason = a._reason;
		return s;
	}
	s._of = new Set();
	for (const x of l)
		for (const y of x._of || [x]) {
			s._of.add(y);
			(y._deps ||= new Set()).add(s);
		}
	return s;
}

class AbortController {
	constructor() { hidden(this, {_signal: new AbortSignal(KEY)}); }
	get signal() { strictly(this, AbortController); return this._signal; }
	abort(reason = undefined) { strictly(this, AbortController); this._signal._abort(reason); }
}

// ---- XMLHttpRequest ----

class XMLHttpRequestEventTarget extends EventTarget {
	constructor(...key) {
		if (key[0] !== KEY)
			throw new TypeError('Illegal constructor');
		super();
	}
}
handlerprops(XMLHttpRequestEventTarget.prototype, ['loadstart', 'progress', 'abort', 'error', 'load', 'timeout', 'loadend']);
class XMLHttpRequestUpload extends XMLHttpRequestEventTarget {}

const RESPONSETYPES = ['', 'arraybuffer', 'blob', 'document', 'json', 'text'];
const xhrerr = (name, op, why) => domerr(name, `Failed to execute '${op}' on 'XMLHttpRequest': ${why}`);
class XMLHttpRequest extends XMLHttpRequestEventTarget {
	constructor() {
		super(KEY);
		hidden(this, {_x: {state: 0, sent: false, method: 'GET', url: '', async: true, headers: headersof([], 'none'), user: null, password: null,
			timeout: 0, credentials: false, rtype: '', mime: null, id: 0, timer: 0, began: 0, uploaded: true, upload: new XMLHttpRequestUpload(KEY),
			status: 0, st: '', header: headersof([], 'none'), url2: '', body: null, given: undefined, failed: false}});
	}
	get readyState() { return xhrof(this).state; }
	get status() { return xhrof(this).status; }
	get statusText() { return xhrof(this).st; }
	get responseURL() { return xhrof(this).url2; }
	get upload() { return xhrof(this).upload; }
	get timeout() { return xhrof(this).timeout; }
	set timeout(v) {
		const x = xhrof(this);
		if (!INWORKER && !x.async && x.state !== 0)
			throw domerr('InvalidAccessError', "Failed to set the 'timeout' property on 'XMLHttpRequest': Timeouts cannot be set for synchronous requests made from a document.");
		x.timeout = v >>> 0;
		if (x.sent && x.id)
			xhrtimer(this, x);
	}
	get withCredentials() { return xhrof(this).credentials; }
	set withCredentials(v) {
		const x = xhrof(this);
		if (x.state > 1 || x.sent)
			throw domerr('InvalidStateError', "Failed to set the 'withCredentials' property on 'XMLHttpRequest': The value may only be set if the object's state is UNSENT or OPENED.");
		x.credentials = !!v;
	}
	get responseType() { return xhrof(this).rtype; }
	set responseType(v) {
		const x = xhrof(this);
		v = str(v);
		if (!RESPONSETYPES.includes(v) || INWORKER && v === 'document')
			return;
		if (x.state === 3 || x.state === 4)
			throw domerr('InvalidStateError', "Failed to set the 'responseType' property on 'XMLHttpRequest': The response type cannot be set if the object's state is LOADING or DONE.");
		if (!INWORKER && x.state !== 0 && !x.async)
			throw domerr('InvalidAccessError', "Failed to set the 'responseType' property on 'XMLHttpRequest': The response type cannot be changed for synchronous requests made from a document.");
		x.rtype = v;
	}
	get response() {
		const x = xhrof(this);
		if (x.rtype === '' || x.rtype === 'text')
			return x.state === 3 || x.state === 4 ? xhrtext(x) : '';
		if (x.state !== 4 || x.failed || x.body === null)
			return null;
		if (x.given === undefined) {
			const b = x.body;
			switch (x.rtype) {
			case 'arraybuffer': x.given = new Uint8Array(bodybytes(b)).buffer; break;
			case 'blob': x.given = new Blob(new Uint8Array(bodybytes(b)), mimetext(xhrmime(x)), KEY); break;
			case 'document': x.given = xhrdoc(x); break;
			case 'json': try { x.given = JSON.parse(nobom(bodytext(b))); } catch (e) { x.given = null; }
			}
		}
		return x.given;
	}
	get responseText() {
		const x = xhrof(this);
		if (x.rtype !== '' && x.rtype !== 'text')
			throw domerr('InvalidStateError', "Failed to read the 'responseText' property from 'XMLHttpRequest': The value is only accessible if the object's 'responseType' is '' or 'text' (was '" + x.rtype + "').");
		return x.state === 3 || x.state === 4 ? xhrtext(x) : '';
	}
	get responseXML() {
		const x = xhrof(this);
		if (x.rtype !== '' && x.rtype !== 'document')
			throw domerr('InvalidStateError', "Failed to read the 'responseXML' property from 'XMLHttpRequest': The value is only accessible if the object's 'responseType' is '' or 'document' (was '" + x.rtype + "').");
		if (x.state !== 4 || x.failed)
			return null;
		return x.given === undefined ? x.given = xhrdoc(x) : x.given;
	}
	open(method, url, async = true, user = null, password = null) {
		const x = xhrof(this);
		opneeds('open', 'XMLHttpRequest', 2, arguments.length);
		method = bytestring(method);
		url = stwellformed(url);
		if (arguments.length < 3)
			async = true;
		if (!HTTPTOKEN.test(method))
			throw xhrerr('SyntaxError', 'open', `'${method}' is not a valid HTTP method.`);
		if (badmethod(method))
			throw xhrerr('SecurityError', 'open', `'${method}' HTTP method is unsupported.`);
		const u = docparse(url);
		if (!u)
			throw xhrerr('SyntaxError', 'open', 'Invalid URL');
		const auth = [user, password].map((v) => v === null || v === undefined ? null : stwellformed(v));
		if (!async && !INWORKER && (x.timeout !== 0 || x.rtype !== ''))
			throw xhrerr('InvalidAccessError', 'open', 'Synchronous requests from a document must not set a ' + (x.timeout ? 'timeout' : 'response type') + '.');
		xhrstop(x);
		const pass = (s) => s ? unpct(s) : null;
		x.user = auth[0] ?? pass(u.username);
		x.password = auth[1] ?? pass(u.password);
		if (u.username || u.password)
			u.username = u.password = '';
		x.method = methodof(method);
		x.url = serialize(u);
		x.blob = x.url.startsWith('blob:') ? blobat(x.url) : undefined;
		x.async = !!async;
		x.headers = headersof([], 'none');
		x.names = {__proto__: null, accept: 'Accept', 'content-type': 'Content-Type', authorization: 'Authorization'};
		x.sent = false;
		x.uploaded = true;
		xhrreset(x);
		if (x.state !== 1) {
			x.state = 1;
			fire(this, 'readystatechange', {});
		}
	}
	setRequestHeader(name, value) {
		const x = xhrof(this);
		opneeds('setRequestHeader', 'XMLHttpRequest', 2, arguments.length);
		name = bytestring(name);
		value = headervalue(bytestring(value));
		if (x.state !== 1 || x.sent)
			throw xhrerr('InvalidStateError', 'setRequestHeader', "The object's state must be OPENED.");
		if (!HTTPTOKEN.test(name))
			throw xhrerr('SyntaxError', 'setRequestHeader', `'${name}' is not a valid HTTP header field name.`);
		if (/[\0\r\n]/.test(value))
			throw xhrerr('SyntaxError', 'setRequestHeader', `'${value}' is not a valid HTTP header field value.`);
		const k = lowascii(name);
		if (forbiddenheader(k, value))
			return;
		const was = x.headers._get(k);
		if (was === null)
			x.names[k] = name;
		x.headers._put(k, was === null ? value : was + ', ' + value);
	}
	getResponseHeader(name) {
		const x = xhrof(this);
		opneeds('getResponseHeader', 'XMLHttpRequest', 1, arguments.length);
		return x.header._get(lowascii(bytestring(name)));
	}
	getAllResponseHeaders() {
		const up = (s) => s.toUpperCase();
		return xhrof(this).header._sorted().slice().sort(([a], [b]) => up(a) < up(b) ? -1 : up(a) > up(b) ? 1 : 0).map(([k, v]) => k + ': ' + v + '\r\n').join('');
	}
	overrideMimeType(t) {
		const x = xhrof(this);
		opneeds('overrideMimeType', 'XMLHttpRequest', 1, arguments.length);
		t = str(t);
		if (x.state >= 3)
			throw xhrerr('InvalidStateError', 'overrideMimeType', 'MimeType cannot be overridden when the state is LOADING or DONE.');
		x.mime = mimeparse(t) || {type: 'application/octet-stream', params: new Map()};
	}
	send(body = null) {
		const x = xhrof(this);
		if (x.state !== 1 || x.sent)
			throw xhrerr('InvalidStateError', 'send', "The object's state must be OPENED.");
		let b = null;
		if (x.method !== 'GET' && x.method !== 'HEAD' && body !== null && body !== undefined) {
			let type;
			if (body instanceof Document) {
				b = new XMLSerializer().serializeToString(body);
				if (body.contentType === HTMLTYPE)
					b = N.markup(idof(body), false, false);
				type = (body instanceof HTMLDocument && !body._xml ? 'text/html' : 'application/xml') + ';charset=UTF-8';
			} else {
				let e;
				[e, type] = bodyof(isobj(body) ? body : stwellformed(body));
				b = e.src === null ? '[object ReadableStream]' : typeof e.src === 'string' || e.src instanceof Bin ? e.src : new Bin(bytestr(e.src));
			}
			const own = x.headers._get('content-type');
			if (own !== null) {
				if (body instanceof Document || !isobj(body) || body instanceof URLSearchParams || type === 'text/plain;charset=UTF-8') {
					const m = mimeparse(own), cs = m && m.params.get('charset');
					if (cs !== undefined && cs !== null && lowascii(cs) !== 'utf-8') {
						m.params.set('charset', 'UTF-8');
						x.headers._put('content-type', mimetext(m));
					}
				}
			} else if (type)
				x.headers._put('content-type', type);
		}
		const size = b === null ? 0 : bodysize(b);
		x.uploaded = b === null || size === 0 || !(LISTENERS.has(x.upload) && [...LISTENERS.get(x.upload).values()].some((l) => l.length) || HANDLERS.has(x.upload) && [...HANDLERS.get(x.upload).values()].some((f) => f !== null));	// (those listening now are told)
		x.sent = true;
		x.failed = false;
		const h = headersof(x.headers._l.slice(), 'none');
		h._as = x.names;
		if (h._get('accept') === null)
			h._l.unshift(['accept', '*/*']);
		if ((x.user !== null || x.password !== null) && h._get('authorization') === null && !crossorigin(x.url))
			h._l.push(['authorization', 'Basic ' + btoa(bytestr(utf8((x.user || '') + ':' + (x.password || ''))))]);
		const creds = x.credentials ? 'include' : 'same-origin';
		if (!x.async) {
			let r;
			if (x.url.startsWith('blob:')) {
				const [status, st, u, header, , err, raw] = blobfetch(x.method, x.url, x.blob, h._get('range'));
				r = [status, st, u, header, '', err, raw];
			} else if (cspblocks(CONNECTSRC, x.url))
				r = [0, '', x.url, '', '', 'refused by the page\'s Content Security Policy'];
			else
				r = N.fetchwait(x.method, x.url, 'mode cors\ncredentials ' + creds + '\n' + headerlines(h), b instanceof Bin ? b.s : b, b instanceof Bin);
			const [status, st, u, header, text, err = String(header).includes('\0') ? NULHEADER : undefined, raw] = r;
			x.sent = false;
			x.uploaded = true;
			if (err !== undefined || status === 0) {
				xhrreset(x);
				x.failed = true;
				x.state = 4;
				throw xhrerr('NetworkError', 'send', "Failed to load '" + x.url + "'.");
			}
			xhranswer(x, status, st, u, header, raw !== undefined ? new Bin(raw) : text || '');
			x.state = 4;
			fire(this, 'readystatechange', {});
			const n = bodysize(x.body), p = {lengthComputable: xhrlength(x) !== 0, loaded: n, total: xhrlength(x)};
			fire(this, 'load', p, ProgressEvent);
			fire(this, 'loadend', p, ProgressEvent);
			return;
		}
		fire(this, 'loadstart', {}, ProgressEvent);
		if (!x.uploaded)
			fire(x.upload, 'loadstart', {lengthComputable: true, loaded: 0, total: size}, ProgressEvent);
		if (x.state !== 1 || !x.sent)
			return;
		x.began = N.now();
		const done = (status, st, u, header, got, err) => {
			x.id = 0;
			clearTimeout(x.timer);
			if (err !== undefined || status === 0) {
				if (err !== undefined && /^blocked by CORS/.test(err))
					console.error(err);
				xhrfail(this, x, 'error');
				return;
			}
			const id = x.run = {}, on = () => x.run === id;	// (a listener may have opened it again)
			if (!x.uploaded) {
				x.uploaded = true;
				for (const t of ['progress', 'load', 'loadend']) {
					fire(x.upload, t, {lengthComputable: true, loaded: size, total: size}, ProgressEvent);
					if (!on())
						return;
				}
			}
			if (got instanceof Coming) {
				xhrcoming(this, x, got, status, st, u, header);
				return;
			}
			xhranswer(x, status, st, u, header, x.method === 'HEAD' || NULLSTATUS.includes(status) ? '' : got === undefined || got === null ? '' : got);
			const whole = x.body, n = bodysize(whole), len = xhrlength(x), p = {lengthComputable: len !== 0, loaded: n, total: len};
			x.body = '';
			x.state = 2;
			fire(this, 'readystatechange', {});
			if (!on())
				return;
			x.body = whole;
			x.text = undefined;
			if (n > 0) {
				x.state = 3;
				fire(this, 'readystatechange', {});
				if (!on())
					return;
			}
			fire(this, 'progress', p, ProgressEvent);
			if (!on())
				return;
			x.state = 4;
			x.sent = false;
			fire(this, 'readystatechange', {});
			if (!on())
				return;
			fire(this, 'load', p, ProgressEvent);
			if (!on())
				return;
			fire(this, 'loadend', p, ProgressEvent);
		};
		x.id = corsfetch(x.method, x.url, h, b, creds, 'cors', done);
		if (x.url.startsWith('blob:')) {	// (and its range)
			const id = x.id, of = x.blob, range = h._get('range');
			FETCHES.delete(id);
			queuetask(() => { if (x.id === id) done(...((a) => [a[0], a[1], a[2], a[3], a[6] === undefined ? '' : new Bin(a[6]), a[5]])(blobfetch(x.method, x.url, of, range))); });
		}
		xhrtimer(this, x);
	}
	abort() {
		const x = xhrof(this), going = x.state === 1 && x.sent || x.state === 2 || x.state === 3;
		xhrstop(x);
		if (going)
			xhrfail(this, x, 'abort');
		if (x.state === 4) {
			x.state = 0;
			xhrreset(x);
		}
	}
}
const xhrof = (o) => { if (!isobj(o) || !(o instanceof XMLHttpRequest) || !Object.hasOwn(o, '_x')) throw nobrand(); return o._x; };
function xhrstop(x) {
	x.run = null;
	if (x.id)
		stopfetch(x.id);
	x.id = 0;
	clearTimeout(x.timer);
}
// the answer to x (o's), whose body is coming: told of as it does, no more than every 50 ms
function xhrcoming(o, x, v, status, st, u, header) {
	const id = x.run, on = () => x.run === id;
	x.id = v.id;
	xhrtimer(o, x);
	xhranswer(x, status, st, u, header, '');
	x.state = 2;
	fire(o, 'readystatechange', {});
	if (!on())
		return;
	const len = xhrlength(x), p = () => ({lengthComputable: len !== 0, loaded: v.size, total: len}), none = x.method === 'HEAD' || NULLSTATUS.includes(status);
	let s = '', at = -Infinity, told = -1;
	const more = () => {	// false: a listener has given it up
		s += v.take();
		x.body = none ? '' : new Bin(s);
		x.text = undefined;
		x.state = 3;
		at = N.now();
		told = v.size;
		fire(o, 'readystatechange', {});
		if (!on())
			return false;
		fire(o, 'progress', p(), ProgressEvent);
		return on();
	};
	v.wake = () => {
		if (on() && N.now() - at >= 50)
			more();
	};
	v.over = (err) => {
		if (!on())
			return;
		x.id = 0;
		clearTimeout(x.timer);
		if (err !== undefined) {
			xhrfail(o, x, 'error');
			return;
		}
		if (told !== v.size)
			if (v.size > 0) {
				if (!more())
					return;
			} else {
				fire(o, 'progress', p(), ProgressEvent);
				if (!on())
					return;
			}
		x.state = 4;
		x.sent = false;
		fire(o, 'readystatechange', {});
		if (!on())
			return;
		fire(o, 'load', p(), ProgressEvent);
		if (on())
			fire(o, 'loadend', p(), ProgressEvent);
	};
}
function xhrreset(x) {
	x.status = 0;
	x.st = '';
	x.header = headersof([], 'none');
	x.url2 = '';
	x.body = null;
	x.text = x.given = undefined;
	x.failed = false;
}
function xhranswer(x, status, st, u, header, body) {
	xhrreset(x);
	x.status = status;
	x.st = st;
	x.header = headersof(parseheaders(header)._l.filter(isnocookie), 'none');
	x.url2 = u.replace(/#.*/, '');
	x.body = body;
}
const xhrlength = (x) => { const l = x.header._get('content-length'); return l !== null && /^\d+$/.test(l) && x.header._get('content-encoding') === null ? +l : 0; };
function xhrfail(o, x, type) {	// the request error steps
	x.state = 4;
	x.sent = false;
	xhrreset(x);
	x.failed = true;
	const run = x.run = {};
	fire(o, 'readystatechange', {});
	if (!x.uploaded) {
		x.uploaded = true;
		fire(x.upload, type, {}, ProgressEvent);
		fire(x.upload, 'loadend', {}, ProgressEvent);
	}
	fire(o, type, {}, ProgressEvent);
	if (x.run === run)
		fire(o, 'loadend', {}, ProgressEvent);
}
function xhrtimer(o, x) {
	clearTimeout(x.timer);
	if (x.timeout > 0)
		x.timer = setTimeout(() => {
			if (!x.id)
				return;
			xhrstop(x);
			xhrfail(o, x, 'timeout');
		}, Math.max(0, x.began + x.timeout - N.now()));
}
const xhrmime = (x) => x.mime || mimeofheader(x.header._get('content-type')) || {type: 'text/xml', params: new Map()};
function xhrcharset(x) {	// the encoding said with it
	const own = x.mime && x.mime.params.get('charset'), m = mimeofheader(x.header._get('content-type'));
	return ENCODINGS.get(lowascii((own ?? (m && m.params.get('charset')) ?? '').trim())) || '';
}
// without the start of a character whose end has not come
function wholerunes(b) {
	const m = /[\xc2-\xf4][\x80-\xbf]{0,2}$/.exec(b.s.slice(-3)), c = m ? m[0].charCodeAt(0) : 0;
	return m && m[0].length < (c < 0xe0 ? 2 : c < 0xf0 ? 3 : 4) ? new Bin(b.s.slice(0, -m[0].length)) : b;
}
function xhrtext(x) {
	if (x.body === null)
		return '';
	if (x.text === undefined) {
		let cs = xhrcharset(x);
		const b = x.body;
		if (cs === '' && x.rtype === '' && isxmltype(xhrmime(x).type)) {
			const s = b instanceof Bin ? b.s : b.slice(0, 200);
			const m = /^<\?xml\s[^>]*?encoding\s*=\s*(?:"([^"]*)"|'([^']*)')/.exec(s);
			if (m)
				cs = ENCODINGS.get(lowascii((m[1] ?? m[2]).trim())) || '';
		}
		x.text = (cs === '' || cs === 'utf-8') && !(b instanceof Bin) ? nobom(b) : bomdecode(bodybytes(x.state === 3 && b instanceof Bin && (cs === '' || cs === 'utf-8') ? wholerunes(b) : b), cs || 'utf-8');
	}
	return x.text;
}
// the response as a document (XMLHttpRequest 3.6.6: a document response)
function xhrdoc(x) {
	const m = xhrmime(x), type = m.type, ishtml = type === HTMLTYPE;
	if (x.body === null || INWORKER || ishtml && x.rtype === '' || !ishtml && !isxmltype(type))
		return null;
	const cs = xhrcharset(x), r = bytesin(x.body instanceof Bin ? x.body.s : bytestr(utf8(x.body)), cs, ishtml ? 1 : 2);
	const text = r && r.length > 1 ? r[0] : bodytext(x.body), name = r && r.length > 1 ? r[1] : 'utf-8';
	if (!ishtml && xmlfault(text.replace(/\r\n?/g, '\n')))
		return null;
	const [i, quirks] = ishtml ? N.parsedoc(text, false) : parsexmldoc(text);
	started(N.children(i, true));
	const d = newdoc(ishtml ? HTMLDocument : XMLDocument, ishtml ? HTMLTYPE : type, i);
	hidden(d, {_url: x.url2, _quirks: quirks, _charset: name});
	return d;
}
handlerprops(XMLHttpRequest.prototype, ['readystatechange']);
for (const [k, v] of [['UNSENT', 0], ['OPENED', 1], ['HEADERS_RECEIVED', 2], ['LOADING', 3], ['DONE', 4]])
	for (const o of [XMLHttpRequest, XMLHttpRequest.prototype])
		defineProperty(o, k, {value: v, enumerable: true});

function sendBeacon(url, data = null) {
	opneeds('sendBeacon', 'Navigator', 1, arguments.length);
	const u = parseurl(stwellformed(url), baseurl());
	if (!u || !/^https?:$/.test(u.protocol))
		throw new TypeError("Failed to execute 'sendBeacon' on 'Navigator': Beacons are only supported over HTTP(S).");
	let lines = 'mode no-cors\ncredentials include\n', b = null;
	if (data !== null && data !== undefined) {
		const [e, type] = bodyof(data);
		if (e.src === null)
			throw new TypeError("Failed to execute 'sendBeacon' on 'Navigator': a stream cannot be sent.");
		b = typeof e.src === 'string' || e.src instanceof Bin ? e.src : new Bin(bytestr(e.src));
		if (bodysize(b) > 65536)
			return false;
		if (type) {
			lines += 'content-type: ' + type + '\n';
			if (!safelisted('content-type', type))
				lines = lines.replace('no-cors', 'cors');
		}
	}
	startfetch('POST', serialize(u), lines, b, () => {}, 'beacon');
	return true;
}
