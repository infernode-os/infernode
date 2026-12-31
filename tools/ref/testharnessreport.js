// testharnessreport.js: WPT's hook for whoever runs testharness.js
// ("intended for vendors"), for tools/ref/wptjs.py.  The server sends
// this in place of the file of that name in the checkout.  The results
// are posted to it (or, where the page's own policy lets it post nowhere,
// said on the console), and charonbatch, which reads the page's console, is
// told that they have been.
(() => {
	if (window !== window.top)
		return;	// (a frame's go to the test that made it: fetch_tests_from_window)
	const post = XMLHttpRequest, say = console.log.bind(console), at = location.pathname + location.search;
	setup({output: false});
	add_completion_callback((tests, status) => {
		const x = new post(), r = JSON.stringify({test: at, status: status.status, message: status.message,
			tests: tests.map((t) => [t.name, t.status, t.message])});
		x.onloadend = () => {
			if (x.status !== 200) {	// (its Content Security Policy allows no request: by the console)
				say('WPTRESULT');
				for (let k = 0; k < r.length; k += 6000)
					say('WPTPART ' + r.slice(k, k + 6000));
				say('WPTEND');
			}
			say('WPTDONE');
		};
		x.open('POST', location.origin + '/_harness/result');	// (the page may have a <base>)
		x.send(r);
	});
})();
