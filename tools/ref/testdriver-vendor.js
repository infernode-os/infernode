// testdriver-vendor.js: WPT's test_driver, for tools/ref/wptrun.py.  The
// server sends this in place of the file of that name in the checkout,
// which is empty for a browser to fill.  Each thing a test asks the
// user's hand to do is a line on the console, "TESTDRIVER key op x y ...";
// tests/charonbatch.b reads it there and does it to the session as its
// window would, then fetches /_testdriver/done/key, which answers the
// fetch of /_testdriver/wait/key made here.
(() => {
	const page = Math.random().toString(36).slice(2) + Date.now().toString(36);
	let n = 0;
	const hand = (...op) => {
		const key = page + '-' + ++n;
		console.log(['TESTDRIVER', key, ...op].join(' '));
		return fetch('/_testdriver/wait/' + key).then((r) => r.text());
	};
	const T = window.test_driver_internal;
	T.in_automation = true;
	T.click = async (elem, at) => {
		const x = Math.round(at.x), y = Math.round(at.y);
		await hand('hover', x, y);
		return hand('click', x, y);
	};
	const HELD = {0xe008: 1, 0xe009: 2, 0xe00a: 4, 0xe03d: 8, 0xe050: 1, 0xe051: 2, 0xe052: 4, 0xe053: 8};
	let held = 0;
	const key = (k, how) => {	// down (16), up (32) or both (0)
		const m = HELD[k];
		if (m && !(how & 32))
			held |= m;
		if (m && how & 32)
			held &= ~m;
		return hand('key', k, held | how);
	};
	// one sequence after another, as WebDriver performs them: a test that is
	// done at its drop has its last release still to come, which would end the
	// next test's drag, and one done at its key's going down has the key up
	let last = Promise.resolve();
	T.send_keys = (elem, keys) => last = last.catch(() => {}).then(() => typed(elem, keys));
	const typed = async (elem, keys) => {
		if (!elem.contains(document.activeElement) && !(elem.shadowRoot && elem.shadowRoot.activeElement))
			elem.focus();
		held = 0;
		const all = [...keys].map((c) => c.codePointAt(0));
		while (all.length) {
			if (HELD[all[0]]) {	// (held for the rest of them)
				await key(all.shift(), 16);
				continue;
			}
			const k = all.findIndex((c) => HELD[c]), run = all.splice(0, k < 0 ? all.length : k);
			await hand('key', run.join(','), held);	// (one after another, as WebDriver types them)
		}
		held = 0;
	};
	const ask = async (what, elem) => {	// of an element, found by a mark it has while it is asked about
		const mark = String(++n);
		elem.setAttribute('data-charon-asked', mark);
		const r = await hand(what, mark, 0);
		elem.removeAttribute('data-charon-asked');
		return r === 'ok\n' ? '' : r;
	};
	T.get_computed_role = (elem) => ask('role', elem);
	T.get_computed_label = (elem) => ask('label', elem);
	T.action_sequence = (sources) => last = last.catch(() => {}).then(() => performed(sources));
	const performed = async (sources) => {
		const ticks = Math.max(0, ...sources.map((s) => s.actions.length));
		const states = new Map(sources.map((s, k) => [s, {x: 0, y: 0, down: false, finger: k}]));	// (each pointer its own)
		const where = (a, p) => {	// from the viewport, the pointer or an element's middle
			if (a.origin && a.origin.getBoundingClientRect) {
				const r = a.origin.getBoundingClientRect();
				let [x, y] = [r.left + r.width / 2 + a.x, r.top + r.height / 2 + a.y];
				// (one in a frame, by where its frame shows it)
				for (let w = a.origin.ownerDocument.defaultView; w && w !== window && w.frameElement; w = w.parent) {
					const f = w.frameElement, b = f.getBoundingClientRect(), st = f.ownerDocument.defaultView.getComputedStyle(f);
					x += b.left + f.clientLeft + (parseFloat(st.paddingLeft) || 0);
					y += b.top + f.clientTop + (parseFloat(st.paddingTop) || 0);
				}
				return [x, y];
			}
			return a.origin === 'pointer' ? [p.x + a.x, p.y + a.y] : [a.x, a.y];
		};
		for (let t = 0; t < ticks; t++)
			for (const s of sources) {
				const a = s.actions[t], touch = s.type === 'pointer' && s.parameters && s.parameters.pointerType === 'touch', p = states.get(s);
				switch (a && a.type) {
				case 'pointerMove':
					[p.x, p.y] = where(a, p).map(Math.round);
					if (!touch)
						await hand('hover', p.x, p.y);
					else if (p.down)
						await hand('touch', p.x, p.y, 1, p.finger);
					break;
				case 'pointerDown':
					p.down = true;
					p.held = !a.button || p.held && !!a.button;	// (the first button is)
					if (touch)
						await hand('touch', p.x, p.y, 0, p.finger);
					else if (!a.button)
						await hand('press', p.x, p.y);
					else if (a.button < 3)
						await hand('button', p.x, p.y, 1, a.button);
					break;
				case 'pointerUp':
					if (touch) {
						if (p.down)
							await hand('touch', p.x, p.y, 2, p.finger);
					} else {
						if (a.button && a.button < 3)
							await hand('button', p.x, p.y, 0, a.button);
						else {
							if (p.down && !a.button)
								await hand('click', p.x, p.y);
							await hand('release', 0, 0);
						}
					}
					p.down = p.down && !touch && !!a.button && p.held;
					break;
				case 'scroll':
					await hand('wheel', ...where(a, p).map(Math.round), a.deltaX || 0, a.deltaY || 0);
					break;
				case 'keyDown':
					await key(a.value.codePointAt(0), 16);
					break;
				case 'keyUp':
					await key(a.value.codePointAt(0), 32);
					break;
				}
			}
	};
})();
