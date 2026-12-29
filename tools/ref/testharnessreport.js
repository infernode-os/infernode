// testharnessreport.js: WPT's hook for whoever runs testharness.js
// ("intended for vendors"), for tools/ref/wptjs.py.  The server sends
// this in place of the file of that name in the checkout.  The results
// are posted to it, and charonbatch, which reads the page's console, is
// told that they have been.
(() => {
	if (window !== window.top)
		return;	// (a frame's go to the test that made it: fetch_tests_from_window)
	const post = XMLHttpRequest, say = console.log.bind(console), at = location.pathname + location.search;
	setup({output: false});
	add_completion_callback((tests, status) => {
		const x = new post();
		x.onloadend = () => say('WPTDONE');
		x.open('POST', '/_harness/result');
		x.send(JSON.stringify({test: at, status: status.status, message: status.message,
			tests: tests.map((t) => [t.name, t.status, t.message])}));
	});
})();
