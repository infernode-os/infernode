# Charon's editing commands, run in Chromium

`lib/js/edit.js` is `document.execCommand`, written over a page's DOM
through a dozen natives.  `shim.js` gives it those natives from a
browser's own DOM, so the same file runs in Chromium: a thousand of
web-platform-tests' editing pages take five minutes, with no emulator,
and beside a build or a gate.

```sh
(python3 -I -m http.server 8231 --bind 127.0.0.1 --directory tmp/wptsrc &)
node tests/charon/editing/run.js lib/js/edit.js tmp/edit.out \
	http://127.0.0.1:8231 '/editing/run/delete.html?1-1000' ...
```

`tmp/edit.out` has a line a check, `PASS` or `FAIL`, the page, the
check and the message, as a run of `tools/ref/wptjs.py` has; `/dev/null`
in place of `edit.js` runs Chromium's own editing, which says what it
passes itself.  `T` is the most a page may take, in milliseconds.

`tail.js` puts the commands in Chromium's place and `vendor.js` answers
testdriver's keys and clicks with them.  What needs Charon's own caret,
layout or undo of typing is not the same here: a page is not mended until
Charon passes it.

`pages.sh lib/js/edit.js tmp/ed.new PAGES` runs a list of pages in three
browsers at once, and `cmp.py WAS IS [TEXT]` says what passed in one
output and fails in another: a change's losses, or, against Chromium's own
(`/dev/null`; its keys and clipboard are real there, `keys.js`), what is
left to do.  `try.js` asks both about one case:

```sh
node tests/charon/editing/try.js lib/js/edit.js '<p>a<b>[b]</b></p>' insertparagraph '?bold'
```

prints what Chromium leaves and what `edit.js` leaves, with the caret and
each command's answer; `?bold` is `queryCommandValue('bold')`.
