// EventSource (HTML 9.2): events a server sends down one response, read as
// they come.  Put into dom.js after fetch.js, whose live requests it is made of.

class EventSource extends EventTarget {
	constructor(url, init = undefined) {
		ctorneeds('EventSource', 1, arguments.length);
		url = stwellformed(url);
		const creds = !!dictof(init, 'The EventSourceInit').withCredentials, u = docparse(url);
		if (!u)
			throw domerr('SyntaxError', `Failed to construct 'EventSource': Cannot open an EventSource to '${url}'. The URL is invalid.`);
		super();
		hidden(this, {_s: {url: serialize(u), creds, state: 0, id: 0, timer: 0, wait: 3000, last: ''}});
		evsconnect(this, this._s);
	}
	get url() { return evsof(this).url; }
	get withCredentials() { return evsof(this).creds; }
	get readyState() { return evsof(this).state; }
	close() {
		const s = evsof(this);
		s.state = 2;
		clearTimeout(s.timer);
		if (s.id)
			stopfetch(s.id);
		s.id = 0;
	}
}
const evsof = (o) => { if (!isobj(o) || !(o instanceof EventSource) || !Object.hasOwn(o, '_s')) throw nobrand(); return o._s; };

function evsconnect(o, s) {
	let lines = 'mode cors\ncredentials ' + (s.creds ? 'include' : 'same-origin') + '\naccept: text/event-stream\nown cache-control: no-store\n';
	if (s.last !== '')
		lines += 'own last-event-id: ' + bytestr(utf8(s.last)) + '\n';
	const id = s.id = startfetch('GET', s.url, lines, null, (status, st, u, header, body, err) => {
		if (s.id !== id)
			return;
		const m = status === 200 ? mimeofheader(headersof(parseheaders(header)._l, 'none')._get('content-type')) : null;
		if (err !== undefined || status === 0) {
			// (one refused is not asked for again; one that could not be made may yet be)
			if (/^blocked by CORS/.test(err))
				console.error(err);
			if (/^(blocked|refused|redirected|not an? )/.test(err) || !/^(https?|data|blob):/.test(s.url))
				evsfail(o, s);
			else
				evsagain(o, s);
			return;
		}
		if (!m || m.type !== 'text/event-stream') {
			if (body instanceof Coming)
				stopfetch(id);
			console.error(`EventSource's response has ${status === 200 ? 'a type that is not "text/event-stream"' : 'the status ' + status}. Aborting the connection.`);
			evsfail(o, s);
			return;
		}
		const at = parseurl(u), read = evsreader(o, s, id, at ? origin(at) : 'null');
		s.state = 1;
		fire(o, 'open');
		if (s.id !== id)
			return;
		if (!(body instanceof Coming)) {	// (a data: or blob: URL's is all there)
			read(typeof body === 'string' ? bytestr(utf8(body)) : body.s);
			if (s.id === id)
				evsagain(o, s);
			return;
		}
		body.wake = () => { read(body.take()); };
		body.over = () => {
			if (s.id !== id)
				return;
			if (body.l.length)
				read(body.take());
			if (s.id === id)
				evsagain(o, s);
		};
	}, 'other', true);
}
function evsfail(o, s) {
	s.id = 0;
	s.state = 2;
	fire(o, 'error');
}
function evsagain(o, s) {	// the connection has gone: made again after a while
	s.id = 0;
	s.state = 0;
	fire(o, 'error');
	if (s.state === 0)
		s.timer = setTimeout(() => {
			if (s.state === 0)
				evsconnect(o, s);
		}, s.wait);
}
// what is given its bytes, a character each, in pieces, and fires what they say (HTML 9.2.6)
function evsreader(o, s, id, origin) {
	let left = '', begun = false, cr = false, data = null, type = '', last = s.last;
	const line = (b) => {
		if (b === '') {
			s.last = last;
			const d = data, t = type;
			data = null;
			type = '';
			if (d !== null)
				fire(o, t || 'message', {data: d.join('\n'), origin, lastEventId: s.last}, MessageEvent);
			return;
		}
		const l = unutf8(N.bytes('bin', b)), i = l.indexOf(':');
		if (i === 0)
			return;
		const name = i < 0 ? l : l.slice(0, i), v = i < 0 ? '' : l.slice(l[i + 1] === ' ' ? i + 2 : i + 1);
		if (name === 'event')
			type = v;
		else if (name === 'data')
			(data ??= []).push(v);
		else if (name === 'id' && !v.includes('\0'))
			last = v;
		else if (name === 'retry' && /^[0-9]+$/.test(v))
			s.wait = Math.min(+v, 0x7fffffff);
	};
	return (b) => {
		left += b;
		if (!begun) {
			if (left.length < 3 && '\xef\xbb\xbf'.startsWith(left))
				return;
			begun = true;
			if (left.startsWith('\xef\xbb\xbf'))
				left = left.slice(3);
		}
		let at = 0;
		if (cr && left !== '') {	// (the newline of a CR LF cut in two)
			cr = false;
			if (left[0] === '\n')
				at = 1;
		}
		const end = /[\r\n]/g;
		for (;;) {
			end.lastIndex = at;
			const m = end.exec(left);
			if (!m)
				break;
			const l = left.slice(at, m.index);
			at = m.index + 1;
			if (m[0] === '\r')
				if (at === left.length)
					cr = true;
				else if (left[at] === '\n')
					at++;
			line(l);
			if (s.id !== id)	// closed
				return;
		}
		left = left.slice(at);
	};
}
constants({CONNECTING: 0, OPEN: 1, CLOSED: 2}, EventSource, EventSource.prototype);
handlerprops(EventSource.prototype, ['open', 'message', 'error']);
strict(EventSource, 1);
strictops(EventSource, {close: 0});
globals({EventSource});
