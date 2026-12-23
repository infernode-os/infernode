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
	T.click = (elem, at) => hand('click', Math.round(at.x), Math.round(at.y));
	T.action_sequence = async (sources) => {
		const ticks = Math.max(0, ...sources.map((s) => s.actions.length));
		let x = 0, y = 0, down = false;
		const where = (a) => {	// from the viewport, the pointer or an element's middle
			if (a.origin && a.origin.getBoundingClientRect) {
				const r = a.origin.getBoundingClientRect();
				return [r.left + r.width / 2 + a.x, r.top + r.height / 2 + a.y];
			}
			return a.origin === 'pointer' ? [x + a.x, y + a.y] : [a.x, a.y];
		};
		for (let t = 0; t < ticks; t++)
			for (const s of sources) {
				const a = s.actions[t];
				switch (a && a.type) {
				case 'pointerMove':
					[x, y] = where(a).map(Math.round);
					if (!down)
						await hand('hover', x, y);
					break;
				case 'pointerDown':
					down = true;
					if (!a.button)
						await hand('press', x, y);
					break;
				case 'pointerUp':
					if (down && !a.button)
						await hand('click', x, y);
					await hand('release', 0, 0);
					down = false;
					break;
				case 'scroll':
					await hand('wheel', ...where(a).map(Math.round), a.deltaX || 0, a.deltaY || 0);
					break;
				case 'keyDown': case 'keyUp':
					throw new Error('testdriver: keys are not typed here');
				}
			}
	};
})();
