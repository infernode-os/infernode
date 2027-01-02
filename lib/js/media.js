// media.js - a video's clock, its text tracks and its captions, a part
// of dom.js (which has a line where it goes).
//
// A video in WebM whose picture is VP8 shows its first frame: the
// browser has it as it has any picture (layout's videourl, animimage).
// Nothing decodes the frames after it, or sound; its time runs as if
// they were shown, for what a page and its captions do by it, and
// canPlayType goes on answering no.  Any other media is not supported,
// and its page is told so (Media.none), as a browser without the codec does.
//
// Captions (WebVTT 1) are drawn as ordinary boxes: the video becomes the
// host of a shadow tree of the browser's own, its picture an <img> with
// a box for each cue over it.  The page's ::cue rules reach those as
// ::part() rules do, by part names no page can write (css.b).

const MEDIA = new WeakMap();	// element -> Media
const TRACKS = new WeakMap();	// <track> -> TextTrack

// the address of the video that will be shown, as layout's videourl
// chooses it; null if it is none that can be
function videosource(el) {
	const i = idof(el);
	if (N.name(i) !== 'video' || N.ns(i) !== 0)
		return null;
	const ok = (url, type) => {
		type = type === null ? '' : lower(type).trim();
		if (!url.trim() || type && !/^video\/webm(?:\s*;\s*codecs\s*=\s*"?\s*(?:vp8(?:\.0)?)(?:\s*,\s*(?:vorbis|opus))?\s*"?\s*)?$/.test(type))
			return false;
		return type !== '' || /\.webm(?:[?#].*)?$/i.test(url.trim());
	};
	let s = N.attr(i, 'src');
	if (s !== null)
		return ok(s, null) ? resolve(s.trim()) : null;
	for (let c = N.first(i); c; c = N.next(c))
		if (N.kind(c) === ELEMENT && N.name(c) === 'source' && (s = N.attr(c, 'src')) !== null && ok(s, N.attr(c, 'type')))
			return resolve(s.trim());
	return null;
}

class TimeRanges {
	constructor(l) {
		if (!l)
			throw illegal();
		hidden(this, {_l: l});
	}
	get length() { return this._l.length; }
	start(k) { return this._l[k][0]; }
	end(k) { return this._l[k][1]; }
}
class MediaError {
	#c; #m;
	constructor(code, message) {
		if (!code)
			throw illegal();
		this.#c = code;
		this.#m = message;
	}
	get code() { return this.#c; }
	get message() { return this.#m; }
}
constants({MEDIA_ERR_ABORTED: 1, MEDIA_ERR_NETWORK: 2, MEDIA_ERR_DECODE: 3, MEDIA_ERR_SRC_NOT_SUPPORTED: 4}, MediaError, MediaError.prototype);

class Media {
	#paused = true;
	#seeking = false;
	#quiet = null;	// what muted was set to; its attribute says until it is
	get paused() { return this.#paused; }
	set paused(v) { this.#paused = v; this.#note(); }
	get seeking() { return this.#seeking; }
	set seeking(v) { this.#seeking = v; this.#note(); }
	#note() {	// (what :playing, :seeking and :muted ask of it)
		const i = idof(this.el), s = (this.#paused ? '' : 'p') + (this.#seeking ? 's' : '') + (this.#quiet === null ? '' : this.#quiet ? 'm' : 'u');
		if ((N.attr(i, '\u0000media') || '') !== s)
			s ? N.setattr(i, '\u0000media', s) : N.delattr(i, '\u0000media');
	}
	constructor(el) {
		this.el = el;
		this.url = null;	// what is loaded, or being
		this.ready = 0;
		this.net = 0;
		this.ended = false;
		this.error = null;
		this.pos = 0;		// where it was at since
		this.since = 0;		// when it was last started, if it is running
		this.rate = 1;
		this.rate0 = 1;		// defaultPlaybackRate
		this.pitch = true;
		this.volume = 1;
		this.duration = NaN;
		this.size = [0, 0];
		this.tick = 0;
		this.plays = [];	// play()s waiting for it to begin
		this.made = null;	// textTracks
		this.active = new Set();
		this.shown = null;	// the captions' tree
		this.bad = null;	// what it named that cannot be shown, once the page has been told
		this.said = '';		// and its currentSrc
		this.bar = false;	// whether captions keep clear of the controls
	}
	get running() { return !this.paused && !this.ended && this.ready >= 3; }
	get time() {
		if (!this.running)
			return this.pos;
		return Math.min(this.pos + (performance.now() - this.since) / 1000 * this.rate, this.duration);
	}
	get muted() { return this.#quiet ?? N.attr(idof(this.el), 'muted') !== null; }
	set muted(v) { this.#quiet = v; this.#note(); }
	fire(type) { queuetask(() => fire(this.el, type, {})); }

	// it names nothing that can be shown: the page has the events the
	// resource selection algorithm ends in then (HTML 4.8.11.5)
	// (asked: by load() or play(), not by being put in a page)
	none(asked) {
		const i = idof(this.el), src = N.attr(i, 'src'), kids = [];
		if (src === null)
			for (let c = N.first(i); c; c = N.next(c))
				if (N.kind(c) === ELEMENT && N.name(c) === 'source' && N.ns(c) === 0)
					kids.push(c);
		const key = src !== null ? 'src ' + src : kids.map((c) => c + ' ' + N.attr(c, 'src') + ' ' + N.attr(c, 'type')).join('\n');
		if (key === this.bad || src === null && this.url !== null || key === '' && !asked && this.net === 0)
			return;
		if (lower(N.attr(i, 'loading') || '').trim() === 'lazy' && this.paused && !(connected(i) && N.computed(i, '\0shown') === '1')) {
			lazymedia.add(i);	// (not till it is to be seen)
			return;
		}
		lazymedia.delete(i);
		if (this.net !== 0) {
			if (this.net !== 3)
				this.fire('abort');
			this.fire('emptied');
		}
		this.bad = key;
		(this.url = null, this.ready = 0, this.pos = 0, this.error = null, this.said = '');
		this.net = 3;
		if (key === '') {
			queuetask(() => {
				if (this.bad === '')
					this.net = 0;
			});
			return;
		}
		const abs = (u) => u && u.trim() ? resolve(u.trim()) ?? '' : '';
		queuetask(() => {
			if (this.bad !== key)
				return;
			if (src === null && !kids.some((c) => N.parent(c) === i)) {
				(this.net = 0, this.bad = '');	// (there is none by now)
				return;
			}
			this.net = 2;
			this.said = abs(src);
			this.fire('loadstart');
			if (src && this.paused && lower(N.attr(i, 'preload') || '').trim() === 'none' && N.attr(i, 'autoplay') === null) {
				this.net = 1;
				this.fire('suspend');
				this.bad = null;	// (looked at again when it is to play)
				return;
			}
			queuetask(() => {
				if (this.bad !== key)
					return;
				this.net = 3;
				if (src !== null) {
					this.error = new MediaError(4, src.trim() ? 'the media is of a kind that is not supported' : 'the src attribute is empty');
					this.fire('error');
				} else
					for (const c of kids) {
						this.said = abs(N.attr(c, 'src'));
						const el = wrap(c);
						queuetask(() => fire(el, 'error', {}));
					}
				for (const [, no] of this.plays.splice(0))
					no(domerr('NotSupportedError', 'The element has no supported sources.'));
			});
		});
	}

	// its src is set: what it was to play it is not now
	reset() {
		if (this.net === 0)
			return;
		this.url = this.bad = null;
		if (!this.paused) {
			this.paused = true;
			for (const [, no] of this.plays.splice(0))
				no(domerr('AbortError', 'The play() request was interrupted by a new load request.'));
		}
	}

	load(now) {
		const url = videosource(this.el), i = idof(this.el);
		if (url === null)
			return this.none(now);
		if (url === this.url)
			return;
		this.bad = null;
		if (now)
			N.setattr(i, '\u0000play', '');
		else if (lower(N.attr(i, 'preload') || '').trim() === 'none' && N.attr(i, 'autoplay') === null)
			return;	// (as layout's videourl)
		this.url = url;
		this.ready = 0;
		this.net = 2;
		this.error = null;
		this.pos = 0;
		this.ended = false;
		this.fire('loadstart');
		let asked = 0;
		const ask = () => {
			if (this.url !== url)
				return;
			const [st, w, h] = N.image(idof(this.el));
			if (st === 0) {
				if (connected(idof(this.el)))
					settimer(ask, ++asked < 40 ? 50 : 1000, [], false);
				else
					this.url = null;
				return;
			}
			const ms = st === 1 ? +N.computed(idof(this.el), '\u0000videoms') : 0;
			if (!ms) {
				this.net = 3;
				this.error = new MediaError(4, 'the video cannot be decoded');
				for (const [, no] of this.plays.splice(0))
					no(domerr('NotSupportedError', 'the video cannot be decoded'));
				this.fire('error');
				return;
			}
			this.net = 1;
			this.ready = 2;
			this.size = [w, h];
			this.duration = ms / 1000;
			for (const e of ['durationchange', 'loadedmetadata', 'loadeddata'])
				this.fire(e);
			this.cues();
			this.go();
		};
		queuetask(ask);
	}
	// it can play, once the files of its tracks have come (HTML 4.8.11.11.3)
	go() {
		if (this.ready !== 2 || this.tracks().some((t) => t._ready === 1 || t._asked))
			return;
		this.ready = 4;
		this.fire('canplay');
		this.fire('canplaythrough');
		if (N.attr(idof(this.el), 'autoplay') !== null && this.paused) {
			this.paused = false;
			this.fire('play');
		}
		if (!this.paused)
			queuetask(() => this.begin());
		this.cues();
	}
	begin() {
		if (!this.running)
			return;
		this.since = performance.now();
		this.fire('playing');
		for (const [yes] of this.plays.splice(0))
			yes();
		this.next();
	}
	play() {
		const was = this.paused;
		this.paused = false;
		this.load(true);
		this.paused = was;
		if (this.error && this.error.code === 4)
			return Promise.reject(domerr('NotSupportedError', 'The element has no supported sources.'));
		if (this.ended || this.pos >= this.duration) {
			this.ended = false;
			this.pos = 0;
		}
		return new Promise((yes, no) => {
			this.plays.push([yes, no]);
			if (this.paused) {
				this.paused = false;
				this.since = performance.now();
				this.fire('play');
			}
			if (this.ready >= 3)
				queuetask(() => this.begin());
		});
	}
	pause() {
		if (this.paused)
			return;
		this.pos = this.time;
		this.paused = true;
		for (const [, no] of this.plays.splice(0))
			no(domerr('AbortError', 'The play() request was interrupted by a call to pause().'));
		this.fire('timeupdate');
		this.fire('pause');
		this.next();
	}
	seek(t) {
		if (!(t >= 0))
			t = 0;
		if (this.ready === 0) {
			this.pos = t;
			return;
		}
		this.pos = Math.min(t, this.duration);
		this.since = performance.now();
		this.ended = false;
		this.seeking = true;
		this.fire('seeking');
		queuetask(() => {
			this.seeking = false;
			this.cues();
			this.fire('timeupdate');
			this.fire('seeked');
			this.next();
		});
	}
	// the next thing its time brings: a cue's start or end, a timeupdate, its end
	next() {
		TIMERS.delete(this.tick);
		if (!this.running || this.rate === 0)
			return;
		const now = this.time;
		let t = Math.min(now + .25, this.duration);
		for (const tr of this.tracks())
			if (tr.mode !== 'disabled')
				for (const c of tr._cues)
					for (const e of [c.startTime, c.endTime, ...c._s && this.active.has(c) ? cuetimesin(c._s.text) : []])
						if (e > now && e < t)
							t = e;
		this.tick = settimer(() => {
			if (!this.running)
				return;
			const at = this.time;
			this.cues();
			fire(this.el, 'timeupdate', {});
			if (at >= this.duration) {
				if (N.attr(idof(this.el), 'loop') !== null) {
					this.pos = 0;
					this.since = performance.now();
				} else {
					this.pos = this.duration;
					this.ended = true;
					this.fire('ended');
				}
			}
			this.next();
		}, Math.max(4, (t - now) * 1000 / this.rate + 1), [], false);
	}

	trackevent(type, track) {
		queuetask(() => this.list && fire(this.list, type, {track}, TrackEvent));
	}
	tracks() {
		const l = [];
		for (let c = N.first(idof(this.el)); c; c = N.next(c))
			if (N.kind(c) === ELEMENT && N.name(c) === 'track' && N.ns(c) === 0)
				l.push(wrap(c).track);
		return this.made ? l.concat(this.made) : l;
	}
	// which cues are active now, the page told of any change (HTML
	// §4.8.11.8, "time marches on")
	cues() {
		const now = this.time, on = new Set(), changed = new Set();
		if (this.ready > 0)
			for (const tr of this.tracks())
				if (tr.mode !== 'disabled')
					for (const c of tr._cues)
						if (c.startTime <= now && c.endTime > now)
							on.add(c);
		const events = [];
		for (const c of this.active)
			if (!on.has(c)) {
				events.push([c, 'exit']);
				changed.add(c.track || c._was);
			}
		for (const c of on)
			if (!this.active.has(c)) {
				events.push([c, 'enter']);
				changed.add(c.track);
			}
		this.active = on;
		for (const tr of changed)
			tr && tr._actives && tr.activeCues;
		this.show();
		if (changed.size === 0)
			return;
		queuetask(() => {
			for (const [c, e] of events)
				fire(c, e, {});
			for (const tr of changed)
				if (tr) {
					fire(tr, 'cuechange', {});
					if (tr._el)
						fire(tr._el, 'cuechange', {});
				}
		});
		if (events.some(([c, e]) => e === 'exit' && c.pauseOnExit))
			this.pause();
	}
	show() {
		const l = [];
		let nth = 0;
		for (const tr of this.tracks())
			if (tr.mode === 'showing' && tr.kind !== 'chapters' && tr.kind !== 'metadata') {
				const cs = tr._cues.filter((c) => this.active.has(c));
				if (cs.length)
					l.push([tr, cs, nth]);
				nth++;
			}
		const bar = N.attr(idof(this.el), 'controls') !== null;
		if (this.shown && this.bar && !bar) {
			// (what they gave up is taken again a while after they go)
			settimer(() => { this.bar = false; this.show(); }, 200, [], false);
		} else
			this.bar = bar;
		if (l.length || this.shown)
			captions(this, l);
	}
}
const lazymedia = new Set();
function mediaof(el) {
	let m = MEDIA.get(el);
	if (!m)
		MEDIA.set(el, m = new Media(el));
	return m;
}
// a video, or what is in one, has come or changed
function mediachanged(i) {
	const media = (p) => p && (N.name(p) === 'video' || N.name(p) === 'audio') && N.ns(p) === 0;
	const p = media(i) ? i : N.parent(i);
	if (!media(p))
		return;
	if (N.name(i) === 'track')
		return trackin(i, mediaof(wrap(p)));
	if (connected(p) || videosource(wrap(p)) === null)
		mediaof(wrap(p)).load();
}
// a <track> is m's now: the page is told, and it is shown if the page
// would have it so (HTML 4.8.11.11.3)
function trackin(i, m) {
	const tr = wrap(i).track, parsed = loading;	// (as the page is parsed: its captions are waited for)
	if (tr._in === m)
		return;
	tr._in = m;
	m.trackevent('addtrack', tr);
	const choose = () => {
		if (tr._in !== m)
			return;
		if (tr._mode === 'disabled' && !tr._set && N.attr(i, 'default') !== null) {
			if (tr.kind === 'metadata')
				tr._mode = 'hidden';
			else if (!m.tracks().some((t) => t !== tr && t._mode === 'showing' && t.kind !== 'metadata'))
				tr._mode = 'showing';
		}
		trackmode(tr);
	};
	parsed ? choose() : queuetask(choose);
}
function trackout(i) {
	const tr = TRACKS.get(W[i]), m = tr && tr._in;
	if (!m)
		return;
	tr._in = null;
	m.trackevent('removetrack', tr);
	m.cues();
}

const HTMLMediaElement = htmlclass('HTMLMediaElement', [], [['src', 'src', 'u'], ['autoplay', 'autoplay', 'b'],
	['controls', 'controls', 'b'], ['loop', 'loop', 'b'], ['defaultMuted', 'muted', 'b'],
	['preload', 'preload', 'e', {k: ['none', 'metadata', 'auto'], c: {'': 'auto'}, m: 'metadata', i: 'metadata'}],
	CROSSORIGIN, LOADING, ['controlsList', 'controlslist', 't']]);
shownin(HTMLMediaElement.prototype, {
	play() { return isobj(this) && this instanceof HTMLMediaElement ? mediaof(this).play() : Promise.reject(typeerr('Illegal invocation')); },
	pause() { mediaof(this).pause(); },
	load() { const m = mediaof(this); m.reset(); m.url = m.bad = null; m.load(true); },
	canPlayType(t) { opneeds('canPlayType', 'HTMLMediaElement', 1, arguments.length); return ''; },
	fastSeek(time) { idof(this); opneeds('fastSeek', 'HTMLMediaElement', 1, arguments.length); this.currentTime = time; },
	addTextTrack(kind, label = '', language = '') {
		if (!TRACKKINDS.includes(str(kind)))
			throw new TypeError(`Failed to execute 'addTextTrack' on 'HTMLMediaElement': The provided value '${kind}' is not a valid enum value of type TextTrackKind.`);
		const m = mediaof(this), t = new TextTrack(TextTrack, str(kind), str(label), str(language), null);
		t._m = m;
		(m.made ||= []).push(t);
		t._mode = 'hidden';
		m.trackevent('addtrack', t);
		return t;
	},
	getStartDate() { return new Date(NaN); },
});
const NOSET = undefined;
const medianum = (v, p) => {
	v = +v;
	if (!Number.isFinite(v))
		throw new TypeError(`Failed to set the '${p}' property on 'HTMLMediaElement': The provided double value is non-finite.`);
	return v;
};
const speed = (v, p) => {
	v = medianum(v, p);
	if (v !== 0 && !(v >= .0625 && v <= 16))
		throw domerr('NotSupportedError', `Failed to set the '${p}' property on 'HTMLMediaElement': The provided playback rate (${v}) is not in the supported playback range.`);
	return v;
};
htmlclass('HTMLVideoElement', ['video'], [['width', 'width', 'U'], ['height', 'height', 'U'],
	['poster', 'poster', 'u'], ['playsInline', 'playsinline', 'b']], HTMLMediaElement);
for (const [p, get, set] of [
	['paused', (m) => m.paused], ['ended', (m) => m.ended], ['seeking', (m) => m.seeking], ['error', (m) => m.error],
	['currentTime', (m) => m.time, (m, v) => m.seek(medianum(v, 'currentTime'))], ['duration', (m) => m.duration],
	['volume', (m) => m.volume, (m, v) => {
		v = medianum(v, 'volume');
		if (v < 0 || v > 1)
			throw domerr('IndexSizeError', `Failed to set the 'volume' property on 'HTMLMediaElement': The volume provided (${v}) is outside the range [0, 1].`);
		if (v !== m.volume)
			(m.volume = v, m.fire('volumechange'));
	}],
	['srcObject', () => null, (m, v) => {	// (nothing here makes a MediaStream)
		if (v !== null && v !== undefined)
			throw new TypeError("Failed to set the 'srcObject' property on 'HTMLMediaElement': The provided value is not of type '(MediaSourceHandle or MediaStream)'.");
	}],
	['muted', (m) => m.muted, (m, v) => { const was = m.muted; m.muted = !!v; if (was !== !!v) m.fire('volumechange'); }],
	['preservesPitch', (m) => m.pitch, (m, v) => { m.pitch = !!v; }],
	['readyState', (m) => m.ready], ['networkState', (m) => m.net],
	['playbackRate', (m) => m.rate, (m, v) => { v = speed(v, 'playbackRate'); if (v === m.rate) return; m.pos = m.time; m.since = performance.now(); m.rate = v; m.fire('ratechange'); m.next(); }],
	['defaultPlaybackRate', (m) => m.rate0, (m, v) => { v = speed(v, 'defaultPlaybackRate'); if (v !== m.rate0) (m.rate0 = v, m.fire('ratechange')); }],
	['buffered', (m) => new TimeRanges(m.ready ? [[0, m.duration]] : [])], ['seekable', (m) => new TimeRanges(m.ready ? [[0, m.duration]] : [])],
	['played', (m) => new TimeRanges(m.ready && m.time > 0 ? [[0, m.time]] : [])],
	['currentSrc', (m) => m.url || m.said], ['videoWidth', (m) => m.size[0]], ['videoHeight', (m) => m.size[1]],
	['textTracks', (m) => m.list ||= new TextTrackList(m)]])
	defineProperty(p.startsWith('video') ? HTMLVideoElement.prototype : HTMLMediaElement.prototype, p, {get: getter(p, function () { return get(mediaof(this)); }).get,
		set: set && setter(p, function (v) { set(mediaof(this), v); }), enumerable: true, configurable: true});
constants({HAVE_NOTHING: 0, HAVE_METADATA: 1, HAVE_CURRENT_DATA: 2, HAVE_FUTURE_DATA: 3, HAVE_ENOUGH_DATA: 4,
	NETWORK_EMPTY: 0, NETWORK_IDLE: 1, NETWORK_LOADING: 2, NETWORK_NO_SOURCE: 3}, HTMLMediaElement, HTMLMediaElement.prototype);
htmlclass('HTMLAudioElement', ['audio'], null, HTMLMediaElement);

// ---- text tracks (HTML §4.8.11.11) ----

const TRACKKINDS = ['subtitles', 'captions', 'descriptions', 'chapters', 'metadata'];
const TrackEvent = evclass('TrackEvent', Event, {track: null});

class TextTrack extends EventTarget {
	constructor(key, kind, label, language, el) {
		if (key !== TextTrack)
			throw new TypeError('Illegal constructor');
		super();
		hidden(this, {_kind: kind, _label: label, _language: language, _el: el, _m: null, _mode: 'disabled', _cues: [], _styles: [], _url: null, _ready: 0, _in: null, _asked: false, _set: false, _all: null, _actives: null});
	}
	get _media() {
		if (this._m)
			return this._m;
		const p = N.parent(idof(this._el));
		return p && N.ns(p) === 0 && (N.name(p) === 'video' || N.name(p) === 'audio') ? mediaof(wrap(p)) : null;
	}
	get kind() {
		if (!this._el)
			return this._kind;
		const k = N.attr(idof(this._el), 'kind');
		return k === null ? 'subtitles' : TRACKKINDS.includes(lower(k)) ? lower(k) : 'metadata';
	}
	get label() { return this._el ? N.attr(idof(this._el), 'label') || '' : this._label; }
	get language() { return this._el ? N.attr(idof(this._el), 'srclang') || '' : this._language; }
	get id() { return this._el ? N.attr(idof(this._el), 'id') || '' : ''; }
	get mode() { return this._mode; }
	set mode(v) {
		if (!['disabled', 'hidden', 'showing'].includes(v))
			return;
		this._set = true;
		if (v === this._mode)
			return;
		this._mode = v;
		const m = this._media;
		if (m)
			queuetask(() => m.list && fire(m.list, 'change', {}));
		trackmode(this);
	}
	get cues() { return this._mode === 'disabled' ? null : this._all = cuelist(this._all, this._cues); }
	get activeCues() {
		const m = this._media;
		return this._mode === 'disabled' ? null : this._actives = cuelist(this._actives, m ? this._cues.filter((c) => m.active.has(c)) : []);
	}
	addCue(c) {
		if (c._track)
			c._track.removeCue(c);
		c._track = this;
		this._cues.push(c);
		cuesort(this);
		cueschanged(this);
	}
	removeCue(c) {
		if (!(c instanceof TextTrackCue))
			throw notof("execute 'removeCue' on 'TextTrack'", 1, 'TextTrackCue');
		const k = this._cues.indexOf(c);
		if (k < 0)
			throw domerr('NotFoundError', 'The specified cue is not listed in the TextTrack\'s list of cues.');
		this._cues.splice(k, 1);
		c._track = null;
		c._was = this;
		cueschanged(this);
	}
}
handlerprops(TextTrack.prototype, ['cuechange']);
// in the order they are drawn: by their start, the longer first
const cuesort = (tr) => tr._cues.sort((a, b) => a.startTime - b.startTime || b.endTime - a.endTime);
class TextTrackCueList {
	constructor(key) {
		if (key !== TextTrackCueList)
			throw new TypeError('Illegal constructor');
		hidden(this, {_n: 0});
		return new Proxy(this, {	// (its indices are not a script's to set)
			set(o, k, v, r) { return typeof k === 'string' && /^\d+$/.test(k) ? false : Reflect.set(o, k, v, r); },
		});
	}
	get length() { return this._n; }
	getCueById(id) { opneeds('getCueById', 'TextTrackCueList', 1, arguments.length); return (id = str(id)) === '' ? null : Array.prototype.find.call(this, (c) => c.id === id) || null; }
}
// r, a track's one list of them, made to have those of l
function cuelist(r, l) {
	r ||= new TextTrackCueList(TextTrackCueList);
	l.forEach((c, k) => { if (r[k] !== c) defineProperty(r, k, {value: c, configurable: true, enumerable: true, writable: false}); });
	for (let k = l.length; k < r._n; k++)
		delete r[k];
	r._n = l.length;
	return r;
}
class TextTrackList extends EventTarget {
	get length() { throw nobrand(); }	// (one's own is its proxy's to say)
	getTrackById(id) { throw nobrand(); }
	constructor(m) {
		if (!m)
			throw illegal();
		super();
		return new Proxy(this, {
			get(o, k) {
				if (k === 'length')
					return m.tracks().length;
				if (typeof k === 'string' && /^\d+$/.test(k))
					return m.tracks()[k];
				if (k === 'getTrackById')
					return (...a) => (opneeds('getTrackById', 'TextTrackList', 1, a.length), str(a[0])) && m.tracks().find((t) => t.id === str(a[0])) || null;
				if (k === Symbol.iterator)
					return () => m.tracks()[Symbol.iterator]();
				const v = Reflect.get(o, k, o);
				return k === 'addEventListener' || k === 'removeEventListener' || k === 'dispatchEvent' ? v.bind(o) : v;
			},
			set(o, k, v) { return Reflect.set(o, k, v, o); },
			has(o, k) { return k === 'length' || k === 'getTrackById' || (typeof k === 'string' && /^\d+$/.test(k) ? +k < m.tracks().length : Reflect.has(o, k)); },
		});
	}
}
handlerprops(TextTrackList.prototype, ['change', 'addtrack', 'removetrack']);
iterated(TextTrackList, TextTrackCueList);

// the cues of a track, or what one says, are not what they were
function cueschanged(tr) {
	if (tr && tr._all)
		cuelist(tr._all, tr._cues);
	const m = tr && tr._media;
	if (!m)
		return;
	m.cues();
	m.next();
}
// a track whose cues are wanted has its file fetched, once a task has
// passed (HTML 4.8.11.11.3, "start the track processing model")
function trackmode(tr) {
	const el = tr._el;
	if (el && tr._mode !== 'disabled' && tr._media && !tr._asked && tr._url === null) {
		tr._asked = true;
		queuetask(() => {
			tr._asked = false;
			if (tr._url === null && tr._mode !== 'disabled' && tr._media)
				trackfetch(tr);
		});
	}
	cueschanged(tr);
}
// its src has been set: what it had is gone
function tracksrc(tr) {
	tr._url = null;
	if (tr._cues.length) {
		for (const c of tr._cues)
			(c._track = null, c._was = tr);
		tr._cues = [];
	}
	tr._styles = [];
	trackmode(tr);
}
function trackfetch(tr) {
	const el = tr._el, m = tr._media, src = N.attr(idof(el), 'src'), url = src !== null && src.trim() !== '' ? resolve(src.trim()) : null;
	const key = tr._url = {url};
	tr._ready = 1;
	const done = (s) => {
		tr._cues = [];
		tr._styles = s ? s.styles : [];
		if (s)
			for (const c of s.cues) {
				c._track = tr;
				tr._cues.push(c);
			}
		cuesort(tr);
		tr._ready = s ? 2 : 3;
		cueschanged(tr);
		fire(el, s ? 'load' : 'error', {});
		m.go();
	};
	// (another origin's is not to be read unless it is asked for so and says so)
	const c = N.attr(idof(m.el), 'crossorigin');
	if (url === null || c === null && crossorigin(url))
		return queuetask(() => tr._url === key && done(null));
	startfetch('GET', url, 'mode cors\ncredentials ' + (c !== null && lower(c) === 'use-credentials' ? 'include' : 'same-origin') + '\n', null, (status, st, u, header, body, err) => {
		if (tr._url === key)
			done(err === undefined && status >= 200 && status < 300 && !(c === null && u && crossorigin(u)) ? vttparse(bodytext(body || '')) : null);
	});
}
const HTMLTrackElement = htmlclass('HTMLTrackElement', ['track'], [['src', 'src', 'u'], ['kind', 'kind', 'e', {k: ['subtitles', 'captions', 'descriptions', 'chapters', 'metadata'], m: 'subtitles', i: 'metadata'}], ['label'], ['srclang'], ['default', 'default', 'b']]);
defineProperty(HTMLTrackElement.prototype, 'track', {get() {
	let t = TRACKS.get(this);
	if (!t)
		TRACKS.set(this, t = new TextTrack(TextTrack, '', '', '', this));
	return t;
}, configurable: true});
for (const [k, v] of [['NONE', 0], ['LOADING', 1], ['LOADED', 2], ['ERROR', 3]]) {
	defineProperty(HTMLTrackElement, k, {value: v, enumerable: true});
	defineProperty(HTMLTrackElement.prototype, k, {value: v, enumerable: true});
}
defineProperty(HTMLTrackElement.prototype, 'readyState', {get() { return this.track._ready; }, configurable: true});

// ---- cues (WebVTT 1 §9) ----

const cuetime = (v, p) => {
	v = +v;
	if (v !== v || p === 'startTime' && !Number.isFinite(v))
		throw new TypeError(`Failed to set the '${p}' property on 'TextTrackCue': The provided double value is non-finite.`);
	return v;
};
class TextTrackCue extends EventTarget {
	constructor(a, b) {
		if (new.target === TextTrackCue)
			throw illegal();
		super();
		hidden(this, {_id: '', _start: a, _end: b, _track: null, _was: null, _pause: false});
	}
	get track() { return this._track; }
	get id() { return this._id; }
	set id(v) { this._id = str(v); cueschanged(this._track); }
	get startTime() { return this._start; }
	set startTime(v) { this._start = cuetime(v, 'startTime'); if (this._track) cuesort(this._track); cueschanged(this._track); }
	get endTime() { return this._end; }
	set endTime(v) { this._end = cuetime(v, 'endTime'); if (this._track) cuesort(this._track); cueschanged(this._track); }
	get pauseOnExit() { return this._pause; }
	set pauseOnExit(v) { this._pause = !!v; }
}
handlerprops(TextTrackCue.prototype, ['enter', 'exit']);
class VTTCue extends TextTrackCue {
	constructor(a, b, text) {
		if (arguments.length < 3)
			throw new TypeError("Failed to construct 'VTTCue': 3 arguments required, but only " + arguments.length + ' present.');
		super(cuetime(a, 'startTime'), cuetime(b, 'endTime'));
		hidden(this, {_s: {text: str(text), region: null, vertical: '', snapToLines: true, line: 'auto', lineAlign: 'start',
			position: 'auto', positionAlign: 'auto', size: 100, align: 'center'}});
	}
	getCueAsHTML() {
		const f = document.createDocumentFragment();
		if (this.text === '')
			f.append(document.createTextNode(''));
		cuenodes(this.text, f, true);
		return f;
	}
}
const cuetimesin = (t) => t.includes('<') ? Array.from(t.matchAll(/<(\d[\d:.]*)>/g), (m) => vtttime(m[1])).filter((v) => v === v) : [];
const percent = (v) => {
	v = +v;
	if (!(v >= 0 && v <= 100))
		throw domerr('IndexSizeError', 'The value provided (' + v + ') is outside the range [0, 100].');
	return v;
};
const oneof = (...l) => (v, old) => l.includes(str(v)) ? str(v) : old;
for (const [p, f] of Object.entries({text: str, region: (v) => v, vertical: oneof('', 'rl', 'lr'), snapToLines: (v) => !!v,
	line: (v) => v === 'auto' ? v : cuetime(v, 'startTime'), lineAlign: oneof('start', 'center', 'end'),
	position: (v) => v === 'auto' ? v : percent(v), positionAlign: oneof('line-left', 'center', 'line-right', 'auto'),
	size: percent, align: oneof('start', 'center', 'end', 'left', 'right')}))
	defineProperty(VTTCue.prototype, p, {get() { return this._s[p]; }, set(v) { this._s[p] = f(v, this._s[p]); cueschanged(this._track); }, enumerable: true, configurable: true});

// a WebVTT file: its cues and its STYLE blocks; null if it is none (§6.1)
function vttparse(s) {
	s = s.replace(/^\uFEFF/, '').replace(/\0/g, '\uFFFD').replace(/\r\n?/g, '\n');
	if (!/^WEBVTT(?:[ \t\n]|$)/.test(s))
		return null;
	const l = s.split('\n'), cues = [], styles = [], regions = [];
	let k = 1;
	if (l[k] !== undefined && l[k] !== '')	// (its header goes on to a blank line)
		// (or to a STYLE or REGION in it, as browsers take one)
		while (k < l.length && l[k] !== '' && !l[k].includes('-->') && !/^(?:STYLE|REGION)[ \t]*$/.test(l[k]))
			k++;
	while (k < l.length) {
		while (k < l.length && l[k] === '')
			k++;
		if (k >= l.length)
			break;
		let id = '', b = k;
		if (!l[k].includes('-->')) {
			if (k + 1 < l.length && l[k+1].includes('-->'))
				id = l[k++];
			else {
				while (k < l.length && l[k] !== '' && !l[k].includes('-->'))
					k++;
				if (cues.length === 0 && /^STYLE[ \t]*$/.test(l[b]))
					styles.push(l.slice(b + 1, k).join('\n'));
				if (cues.length === 0 && /^REGION[ \t]*$/.test(l[b]))
					regions.push(regionof(l.slice(b + 1, k)));
				if (k < l.length && l[k] !== '')
					id = l[k-1];
				else
					continue;
			}
		}
		const c = cuetimes(l[k++], regions);
		b = k;
		while (k < l.length && l[k] !== '' && !l[k].includes('-->'))
			k++;
		if (c) {
			c._id = id;
			c._s.text = l.slice(b, k).join('\n');
			cues.push(c);
		}
	}
	return {cues, styles};
}
function vtttime(s) {
	const m = /^(?:(\d{2,}):)?([0-5]\d):([0-5]\d)\.(\d{3})$/.exec(s);
	return m ? +(m[1] || 0) * 3600 + +m[2] * 60 + +m[3] + +m[4] / 1000 : NaN;
}
function cuetimes(s, regions) {
	const m = /^[ \t\f]*([\d:.]+)[ \t\f]*-->[ \t\f]*([\d:.]+)(.*)$/.exec(s);
	if (!m)
		return null;
	const a = vtttime(m[1]), b = vtttime(m[2]);
	if (a !== a || b !== b)
		return null;
	const c = new VTTCue(a, b, ''), o = c._s, pct = (v) => /^\d+(?:\.\d+)?%$/.test(v) && parseFloat(v) <= 100 ? parseFloat(v) : -1;
	for (const w of m[3].split(/[ \t\f]+/)) {
		const k = w.indexOf(':');
		if (k <= 0 || k === w.length - 1)
			continue;
		const [v, al] = w.slice(k + 1).split(',');
		switch (w.slice(0, k)) {
		case 'vertical':
			if (v === 'rl' || v === 'lr')
				o.vertical = v;
			break;
		case 'line':
			if (al !== undefined && !['start', 'center', 'end'].includes(al))
				break;
			if (/%$/.test(v)) {
				if (pct(v) < 0)
					break;
				o.line = pct(v);
				o.snapToLines = false;
			} else if (/^-?\d+(?:\.\d+)?$/.test(v)) {
				o.line = parseFloat(v);
				o.snapToLines = true;
			} else
				break;
			if (al)
				o.lineAlign = al;
			break;
		case 'position':
			if (pct(v) < 0 || al !== undefined && !['line-left', 'center', 'line-right'].includes(al))
				break;
			o.position = pct(v);
			if (al)
				o.positionAlign = al;
			break;
		case 'region':
			o.region = regions.findLast((g) => g.id === w.slice(k + 1)) || null;
			break;
		case 'size':
			if (pct(v) >= 0)
				o.size = pct(v);
			break;
		case 'align':
			o.align = oneof('start', 'center', 'end', 'left', 'right')(v, o.align);
			break;
		}
	}
	return c;
}
// a cue's text as nodes in to: HTML's own elements for a page
// (getCueAsHTML), else ones by the names ::cue() rules have (§6.4, §7.4)
function cuenodes(s, to, html, now) {
	let at = to, past = -Infinity;
	const stack = [], made = [];
	const text = (t) => { if (t) at.append(document.createTextNode(unescapevtt(t))); };
	for (const m of s.matchAll(/<([^>]*)(?:>|$)|[^<]+/g)) {
		if (m[1] === undefined) {
			text(m[0]);
			continue;
		}
		const t = m[1];
		if (t[0] === '/') {
			const nm = t.slice(1).trim();
			if (stack.length && (stack[stack.length-1][0] === nm || nm === 'ruby' && stack[stack.length-1][0] === 'rt')) {
				at = stack.pop()[1];
				if (nm === 'ruby' && stack.length && stack[stack.length-1][0] === 'ruby')
					at = stack.pop()[1];
			}
			continue;
		}
		if (/^\d/.test(t)) {	// a time within the cue
			const at = vtttime(t);
			if (at === at) {
				past = at;
				if (!html && at <= now)
					for (const e of made)
						N.setattr(idof(e), '\u0000past', '');
			}
			continue;
		}
		const w = /^([^ \t\n\f]*)([ \t\n\f][^]*)?$/.exec(t), [nm, ...cls] = w[1].split('.'), an = unescapevtt((w[2] || '').trim().replace(/[ \t\n\f]+/g, ' '));
		if (!['c', 'i', 'b', 'u', 'ruby', 'rt', 'v', 'lang'].includes(nm) || nm === 'rt' && (!stack.length || stack[stack.length-1][0] !== 'ruby'))
			continue;
		// (in the captions its elements are in no namespace: §8.2.1)
		const e = !html ? document.createElementNS(null, nm) : htmlel(nm === 'c' || nm === 'v' || nm === 'lang' ? 'span' : nm), i = idof(e);
		if (cls.some((c) => c))
			N.setattr(i, 'class', cls.filter((c) => c).join(' '));
		if (nm === 'v')
			N.setattr(i, html ? 'title' : 'voice', an);
		if (nm === 'lang')
			N.setattr(i, html ? 'lang' : 'xml:lang', an);
		if (!html)
			N.setattr(i, 'part', '\u0001cuenode');
		if (!html && past > now)
			N.setattr(i, '\u0000future', '');
		made.push(e);
		at.append(e);
		stack.push([nm, at]);
		at = e;
	}
}
function unescapevtt(s) {
	if (!s.includes('&'))
		return s;
	const d = htmlel('textarea');
	d.innerHTML = s.replace(/</g, '&lt;');
	return d.value === '' ? d.textContent : d.value;
}

// ---- captions (WebVTT 1 §7) ----

// m's video, with the cues l has over its picture: [track, cues, which
// of the tracks shown it is] in order
function captions(m, l) {
	const el = m.el, i = idof(el);
	let sh = m.shown;
	if (!sh) {
		sh = m.shown = {root: document.createDocumentFragment(), style: null, box: null};
		const f = N.create(DOCUMENT, '', 0), w = +N.attr(i, 'width'), h = +N.attr(i, 'height');
		const root = wrap(f);
		sh.style = htmlel('style');
		sh.box = htmlel('div');
		N.setattr(idof(sh.box), 'style', 'position:relative;width:100%;height:100%;overflow:hidden');
		const im = htmlel('img');
		N.setattr(idof(im), 'src', m.url);
		N.setattr(idof(im), 'style', 'position:absolute;left:0;top:0;width:100%;height:100%;object-fit:contain');
		sh.box.append(im);
		// (in a sheet, so that a STYLE block's rules win over it)
		sh.size = 'div > span { color: white; background: rgba(0, 0, 0, 0.8); white-space: pre-line; line-height: normal }\n' +
			'i { font-style: italic } b { font-weight: bold } u { text-decoration: underline } ruby { display: ruby } rt { display: ruby-text; font-size: 50% }\n:host { display: inline-block; ' + (w ? '' : 'width: ' + m.size[0] + 'px; ') +
			(h ? '' : 'aspect-ratio: ' + m.size.join(' / ') + ';') + ' }\n';
		root.append(sh.style, sh.box);
		N.attachshadow(i, f);
	}
	let css = sh.size;
	l.forEach(([tr], k) => { css += tr._styles.map((t) => filestyle(t, k)).join(''); });
	if (sh.css !== css)
		sh.style.textContent = sh.css = css;
	const W = sh.box.offsetWidth, H = sh.box.offsetHeight, now = m.time;
	const key = JSON.stringify([css, W, H, m.bar, l.map(([, cs, nth]) => [nth, cs.map((c) => [c._id, c._s, cuetimesin(c._s.text).filter((t) => t <= now).length])])]);
	if (sh.key === key)
		return;
	sh.key = key;
	while (sh.box.lastChild !== sh.box.firstChild)
		sh.box.lastChild.remove();
	if (W <= 0 || H <= 0)
		return;
	// (the room its controls have at the bottom, though none are drawn
	// yet: other browsers' captions stand above them)
	const put = m.bar ? [{x: 0, y: H - 40, w: W, h: 40}] : [], regions = new Map();
	// a cue already shown stays where it is, whichever of the others
	// comes or goes (§7.2: its display state is kept)
	const was = sh.placed, placed = sh.placed = new Map();
	const stays = (c, nth) => {
		const k = JSON.stringify([css, W, H, m.bar, nth, c._s]), p = was && was.get(c);
		return [k, p && p[0] === k ? p[1] : null];
	};
	for (const [, cues, nth] of l)
		for (const c of cues) {
			const r = stays(c, nth)[1];
			if (r)
				put.push(r);
		}
	let trs = -1;
	for (const [, cues, nth] of l) {
		trs++;
		for (const c of cues) {
			const e = cuebox(c, W, H, m.time);
			N.setattr(idof(e), 'track', trs + '');
			if (c._s.region) {
				inregion(c, e, sh.box, W, H, regions);
				continue;
			}
			sh.box.append(e);
			let [k, r] = stays(c, nth);
			if (r)
				e.style[c._s.vertical ? 'left' : 'top'] = (c._s.vertical ? r.x : r.y) + 'px';
			else if ((r = placecue(c._s, e, sh.box, W, H, nth, put)))
				put.push(r);
			if (r)
				placed.set(c, [k, r]);
			else
				e.remove();
		}
	}
}
// a STYLE block's rules as the captions' sheet has them, for the cues of
// the k'th track.  They see an element that is the video, with no name
// or attributes, and that alone, fetch nothing but data: URLs, and win
// over the page's (§8.2), as a shadow tree's important declarations do.
function filestyle(t, k) {
	const sheet = new CSSStyleSheet();
	let css = '';
	// (what the block's end cuts short ends there, as a file's end does)
	if (/url\([^)]*$/.test(t))
		t = t.trimEnd() + ')';
	sheet.replaceSync(t + '}'.repeat(Math.max(0, t.split('{').length - t.split('}').length)));
	for (const r of sheet.cssRules) {
		if (!(r instanceof CSSStyleRule))
			continue;
		const m = /^\s*((?:\*\|\*|\|\*|\*|:not\([\w-]+\))*)::cue(\([^]*\))?\s*$/.exec(r.selectorText);
		if (!m)
			continue;
		let d = '';
		for (const p of Array.from(r.style)) {
			const v = r.style.getPropertyValue(p);
			if (!/image-set\(|url\((?!\s*["']?\s*data:)/i.test(v))
				d += p + ':' + v + ' !important;';
		}
		css += 'div[track="' + k + '"] > span' + (m[2] ? ' :is' + m[2] : '') + ' {' + d + '}\n';
	}
	return css;
}
// a cue that is in a region of its file (§7.1): a box of so many lines
// that its cues fill from the bottom
function inregion(c, e, box, W, H, regions) {
	const g = c._s.region, line = H * .0533;
	let r = regions.get(g);
	if (!r) {
		r = htmlel('div');
		const w = g.width * W / 100, h = g.lines * line;
		N.setattr(idof(r), 'style', 'position:absolute;overflow:hidden;display:flex;flex-direction:column;justify-content:flex-end;width:' + w +
			'px;height:' + h + 'px;left:' + (g.viewportAnchorX * W / 100 - g.regionAnchorX * w / 100) + 'px;top:' + (g.viewportAnchorY * H / 100 - g.regionAnchorY * h / 100) + 'px');
		regions.set(g, r);
		box.append(r);
	}
	e.style.position = 'static';
	e.style.left = e.style.top = 'auto';
	e.style.width = '100%';
	e.style.flex = 'none';
	r.append(e);
}
class VTTRegion {
	constructor() { Object.assign(this, {id: '', width: 100, lines: 3, regionAnchorX: 0, regionAnchorY: 100, viewportAnchorX: 0, viewportAnchorY: 100, scroll: ''}); }
}
function regionof(l) {
	const g = new VTTRegion();
	for (const w of l.join(' ').split(/[ \t]+/)) {
		const k = w.indexOf(':'), v = w.slice(k + 1), p = /^(\d+(?:\.\d+)?)%,(\d+(?:\.\d+)?)%$/.exec(v);
		switch (k > 0 ? w.slice(0, k) : '') {
		case 'id': g.id = v; break;
		case 'width': if (/^\d+(\.\d+)?%$/.test(v) && parseFloat(v) <= 100) g.width = parseFloat(v); break;
		case 'lines': if (/^\d+$/.test(v)) g.lines = +v; break;
		case 'regionanchor': if (p && p[1] <= 100 && p[2] <= 100) [g.regionAnchorX, g.regionAnchorY] = [+p[1], +p[2]]; break;
		case 'viewportanchor': if (p && p[1] <= 100 && p[2] <= 100) [g.viewportAnchorX, g.viewportAnchorY] = [+p[1], +p[2]]; break;
		case 'scroll': if (v === 'up') g.scroll = v; break;
		}
	}
	return g;
}
function cuebox(c, W, H, now) {
	const o = c._s, e = htmlel('div'), b = htmlel('span'), i = idof(b);
	const font = 'font:' + H * .05 + 'px sans-serif;line-height:0;';	// (a line is as high as the text says, not this box)
	N.setattr(i, 'part', '\u0001cue \u0001cuenode');
	if (c._id)
		N.setattr(i, 'id', c._id);
	cuenodes(o.text, b, false, now);
	e.append(b);
	const pos = o.position !== 'auto' ? o.position : o.align === 'start' || o.align === 'left' ? 0 : o.align === 'end' || o.align === 'right' ? 100 : 50;
	const rtl = /^[^A-Za-z\u00C0-\u058F\u0900-\u1FFF\u3000-\uD7FF]*[\u0590-\u08FF\uFB1D-\uFDFF\uFE70-\uFEFC]/.test(b.textContent);
	const al = o.positionAlign !== 'auto' ? o.positionAlign : {left: 'line-left', right: 'line-right', center: 'center',
		start: rtl ? 'line-right' : 'line-left', end: rtl ? 'line-left' : 'line-right'}[o.align];
	const size = Math.min(o.size, al === 'line-left' ? 100 - pos : al === 'line-right' ? pos : pos <= 50 ? pos * 2 : (100 - pos) * 2);
	const left = al === 'line-left' ? pos : al === 'line-right' ? pos - size : pos - size / 2;
	const line = o.snapToLines || o.line === 'auto' ? o.snapToLines ? 0 : 100 : o.line < 0 || o.line > 100 ? 100 : o.line;
	N.setattr(idof(e), 'style', 'position:absolute;unicode-bidi:plaintext;overflow-wrap:break-word;text-wrap:balance;white-space:pre-line;' + font +
		'text-align:' + o.align + ';' + (o.vertical === '' ? 'width:' + size * W / 100 + 'px;left:' + left * W / 100 + 'px;top:' + line * H / 100 + 'px' :
		'writing-mode:vertical-' + o.vertical + ';height:' + size * H / 100 + 'px;top:' + left * H / 100 + 'px;left:' + line * W / 100 + 'px'));
	return e;
}
// moves the cue's box e to where it is to be drawn, clear of those
// already put: where it is then, null if there is no room for it (§7.2)
function placecue(o, e, box, W, H, nth, put) {
	const vert = o.vertical !== '', at = box.getBoundingClientRect(), b = e.getBoundingClientRect();
	const r = {x: b.left - at.left, y: b.top - at.top, w: b.width, h: b.height};
	const k = vert ? 'x' : 'y', n = vert ? r.w : r.h, max = vert ? W : H, eps = .01;
	const hits = () => put.some((p) => r.x < p.x + p.w - eps && p.x < r.x + r.w - eps && r.y < p.y + p.h - eps && p.y < r.y + r.h - eps);
	const within = () => r[k] >= -eps && r[k] + n <= max + eps;
	if (o.snapToLines) {
		const tops = new Set([...e.firstChild.getClientRects()].map((q) => Math.round(vert ? q.left : q.top)));
		let step = n / Math.max(1, tops.size);
		if (step <= 0)
			return null;
		let line = Math.round(o.line === 'auto' ? -(nth + 1) : o.line);
		if (o.vertical === 'rl')
			line = -(line + 1);
		let p = step * line;
		if (o.vertical === 'rl')
			p += step - n;
		if (line < 0) {
			p += max;
			step = -step;
		}
		const start = r[k] += p;
		for (let turned = false; hits() || !within();) {
			if (step < 0 ? r[k] < -eps : r[k] + n > max + eps) {
				if (turned)
					return null;
				turned = true;
				step = -step;
				r[k] = start;
			}
			r[k] += step;
			if (turned && (r[k] < -max || r[k] > 2 * max))
				return null;
		}
	} else {
		r[k] -= o.lineAlign === 'center' ? n / 2 : o.lineAlign === 'end' ? n : 0;
		if (hits() || !within()) {
			// the nearest place it has to itself, by the edges of the others
			const was = r[k], tries = [0, max - n];
			for (const p of put)
				tries.push(p[k] - n, p[k] + (vert ? p.w : p.h));
			tries.sort((x, y) => Math.abs(x - was) - Math.abs(y - was));
			r[k] = was;
			for (const t of tries) {
				r[k] = t;
				if (within() && !hits())
					break;
				r[k] = was;
			}
		}
	}
	e.style[vert ? 'left' : 'top'] = r[k] + 'px';
	return r;
}
globals({TimeRanges, MediaError, TrackEvent, TextTrack, TextTrackList, TextTrackCueList, TextTrackCue, VTTCue, VTTRegion});
