# Frames in Charon

**Status: approved on 29 December 2026. Stages 1 and 2 are built
(`appl/lib/web/frames.b`, `lib/js/frames.js`, jsdom.b's *frames*);
stage 3 is not. The scripts of a frame of the page's own origin run in
the page's engine, by default since 30 December 2026 (the setting
`framescripts`, whose value is `same`; below); another site's do not
run.** Stage 2 is built more strictly than was proposed: a page's
scripts hold a copy of a frame's document, not a handle to it. It changes
what a page's scripts can reach, which is a security boundary, so the
design comes before the code. The engine's own security design is
[JS-ENGINE.md](JS-ENGINE.md) §6; Charon's process is confined as
[CHARON-CONFINEMENT.md](CHARON-CONFINEMENT.md) says.

## What there was before

A frame (`<iframe>`, `<frame>`, `<object>` with a document) is loaded,
laid out and painted once into an image, and its page is closed
(`page.b`, `loadframes1`, `closeframe`). So:

- its scripts do not run;
- the page's scripts cannot reach it: `contentWindow` and
  `contentDocument` are null;
- it does not scroll, and a link in it cannot be clicked;
- it costs no memory once painted (pages of advertising frames filled a
  1 GB heap before that).

Every one of these is safe. What it costs is six reftests that read a
frame's document, five more whose frame runs a script, and on the real
web: embedded video players, comment boxes, payment forms, CAPTCHAs and
sign-in frames, none of which work.

## Three stages, each of use without the next

| Stage | What works | New authority for a page |
|---|---|---|
| 1. Live frames | a frame scrolls, its links and forms work, it is laid out again when resized | none: no script is involved |
| 2. Same-origin documents | `contentDocument`, and a small `contentWindow`, for a frame of the page's own origin | none it lacks: it can already fetch and parse that document |
| 3. Scripts in frames | a frame's scripts run; `postMessage` between frames | **yes: code from a second site runs while the first is open** |

### Stage 1: live frames

The frame's `Pg` is kept, not closed, and painted into the parent's
image as the parent is painted, at its own scroll position. Input in the
frame's box goes to the frame. A window holds at most 16
frames that are drawn, however nested (three deep); past that a frame is
a picture as before, which bounds the memory that made frames pictures
in the first place. (The proposal also dropped a frame far out of view
and loaded it again; the count was bound enough, and a frame's state is
kept.) A page with scripts may have as many again with no box, up to 64
in all, for `contentDocument`.

### Stage 2: a frame's document, for its own origin

The page's realm is given the document of such a frame. The frame's own
scripts still do not run.

- **It is a copy, not a handle.** The proposal was a table of handles to
  other documents, looked up by every native that takes a node. What is
  built holds none: the frame's document is copied, as nodes of the
  page's own `Doc` under a Document of their own, the way a document
  that `DOMParser` read is. No native reaches a frame's page, so a
  mistake in `dom.js`, or a node number made up by a script, cannot name
  one. A script that keeps a document after its frame has gone elsewhere
  has what it had already read.
- **The copy and the frame are kept in step by the host** (jsdom.b's
  `Mirror`): what scripts change in the copy is done to the frame's page
  before anything is asked of it (a size, a style) and as each task
  ends; what the user typed in the frame comes back the same way.
- **The host decides, not the page's JavaScript.** `dom.js` asks for
  element n's document (`Host.frame`); browser.b's `mayreach` compares
  origins and answers with it or with nothing, at every use and not once.
- **Origins are compared exactly**: scheme, host and port of the URL
  the document finally came from, after redirects. There is no
  `document.domain`.
- **Opaque origins match nothing**, themselves included: `data:` URLs,
  `file:` URLs, and a frame with `sandbox` but not `allow-same-origin`.
- `srcdoc` and `about:blank` have the origin of the page that holds
  them, unless sandboxed.
- **A frame that has gone to another site** is another page to the host:
  the copy of the old one no longer goes with it, and is laid out and
  drawn nowhere.
- **A frame in a frame** has its document given too, where the host finds
  every page from the one whose scripts ask down to it of the page's
  origin, by the same comparison at each step (`hframe`, frames.b):
  another site's between them, a redirect or a sandbox at any step ends
  it. That is all it has: its scripts do not run, and the page's cannot
  send it anywhere but by what its element says.
- For any other frame `contentDocument` is null, and `contentWindow` has
  `postMessage`, `closed`, `length` and nothing else.

### Stage 3: scripts in frames

Each frame with scripts gets a realm of its own, as a page does today: a
process group, a name space with only `/mnt/web` in it, `NODEVS`, and an
origin filter (originfs(4)) for **the frame's** origin. This is what
JS-ENGINE.md §6.3 already promises for cross-origin frames.

- **Messages.** `postMessage` goes through the host. The host writes
  the sender's origin on it (never the sender) and drops it unless the
  receiver's origin *now* is the one named. Messages are copied; no
  object crosses.
- **Same-origin frames with scripts** also get a realm of their own.
  The parent has their document (stage 2) and `postMessage`, not their
  global variables. Browsers do give those. Doing so means several
  global objects in one engine, which is a large change for old
  framesets, mostly. It is left out until a site that matters needs it.
- **Cookies.** A frame of another site sends and sees none: that is
  today's rule, and it is what stops a frame being used to follow a
  person between sites. Embedded sign-in then needs a page of its own.
- **What a frame may not do**: move the page that holds it, except on a
  person's click in it; open windows; read the page's address (the
  referrer is the origin alone).
- **Limits.** Realms are counted per page (8, say), and share the
  page's limits on memory and on time without an answer. Past the count
  a frame loads without scripts.

### Scripts of the page's own origin

**Built after the approval and approved after it; on by default** (the
setting `framescripts`: `same`, or `off` for none; `lib/js/framerun.js`,
`appl/lib/js/jsglobal.b`). With the page's own scripts off
(`scripts`), as Charon is shipped, a frame's are too. A frame of the page's own origin has its
scripts run in the page's engine, under a global of their own: their
names, their `window`, `document`, `parent` and events are the frame's,
and the page and the frame may use each other's functions and variables,
as browsers let them. Stage 3's own realm for each frame cannot give
that, and it is what old framesets and most same-origin frames expect.

- **It gives nobody new authority.** Only a frame whose document the
  page's scripts already have (stage 2, `mayreach`, asked of the host at
  each use) is run so. The page could fetch and run those scripts
  itself; the frame's scripts are of the origin whose page this is, and
  in a browser reach the page through `parent`. Another site's frame is
  as it was: its scripts do not run.
- **A sandbox** without `allow-scripts` and `allow-same-origin` runs none.
- **A policy.** A frame's page that has a Content-Security-Policy of its
  own, in its header (an error page's too) or a `<meta>`, runs none, since
  each script would have to be held to that policy and not the page's.
  What is made of the page's own words (`srcdoc`, `about:blank`, a `blob:`,
  a written page) is held to the page's policy, its scripts as ones the
  parser put in: `'strict-dynamic'` does not let them through.
- **Whether a frame is in a sandbox** is what its element said as it was
  sent to what it shows; taking the attribute off changes the next page,
  not this one.
- **Only markup**: a frame whose type is JSON, a style sheet or a script is
  shown as before and runs nothing.
- **What differs from a browser**: the frame's `Array`, `Object` and
  interfaces are the page's own; its scripts begin once its document is
  all there; a script of its that does not end is stopped as the page's
  is, with the page's.
- **Its modules** run too, by the same leave: compiled under its global
  (jsmod.b's `Mod.top`), each file once for each window, fetched as the
  page's are and, for a page of the frame's own from a server, held to no
  policy of the page's, as its other scripts are. One that has come to
  have a policy of its own runs no more of them, nor an `import()`.

## What the loader must check, from stage 1

These protect the framed site from the page that frames it. They matter
once a frame can be clicked, so they belong to stage 1:

- `X-Frame-Options: DENY` and `SAMEORIGIN`, and Content-Security-Policy
  `frame-ancestors`: the frame is not loaded, and its box says why;
- an `https:` page loads no `http:` frame;
- a page from the network loads no `file:` frame (true today).

## Threats

| Threat | Answer | Strength |
|---|---|---|
| A page reads a frame of another site | the realm is given no copy of it | in the host: a wrong origin comparison would break it |
| A frame reads the page that holds it | another realm, process group and name space | structural |
| A frame navigates to another site after its document was handed out | what was handed out is a copy, tied to that page alone | structural |
| A page tricks a person into clicking a framed site | `X-Frame-Options`, `frame-ancestors` | only for sites that send them, as in every browser |
| A forged message origin | the host writes it | in the host |
| A frame's scripts exhaust memory | shared limits and a cap on realms | partial: the heap is shared, as it is for a page |
| A frame's script taken for the page's origin when it is not | run only if `mayreach` says the document is the page's | in the host |
| Following a person between sites | no cookies in another site's frame | the filter's |
| A fault in emu's C reached by a frame | none here: more hostile input reaches the same C | unchanged; CHARON-CONFINEMENT.md, item 3 |

## How it is tested

`tests/host/charon_frames_test.sh`: a browser session driven as Charon's
window drives one, against two sites on the loopback. Each row above
that stages 1 and 2 have is tried: `X-Frame-Options` and
`frame-ancestors` from the page's own site and another's; another site's
frame given no cookies, by a redirection either; a form in a frame under
the approval gate; sandboxes, `data:` and `srcdoc` frames; and from a
page's scripts (`charon_frames/reach.html`) a frame of another origin,
one redirected there, one that goes there while the page holds its
document. Then web-platform-tests' iframe tests, held by
`tools/ref/wptjsgate.py`.

The scripts of the page's own origin have tests of their own there
(`run.html`: they work; `guard.html`, `gated.html`: whose may not, and
what they are held to), and had a review that read the code and not its
author's account of it (30 December 2026). It found no way for another
site's, a sandboxed or a `data:` page's scripts to run. It did find four
ways past a policy or an `integrity` (`'strict-dynamic'` and a `srcdoc`; a
`srcdoc`'s own `<meta>`; the header of an error page, which was not read;
`integrity`, which was not looked at), and smaller ones: a redirected
script not asked about again, a `blob:` frame, scripts that `innerHTML`
made, written ones run twice, JSON run as markup, a string timer. Each is
mended and has its test. Two were there whatever the setting is: a
`javascript:` address in a frame was not held to the page's policy, and a
policy that is a sandbox was not read. A page with such a policy, unless
it allows both scripts and the page's origin, runs no scripts at all here:
a browser would run them with an origin of nobody's.

A second review, before the setting was turned on, found two more ways:
a policy that a frame's own script puts into its document, which was read
only as the frame began, and a file sent to be saved
(`Content-Disposition: attachment`), whose scripts ran as a page's. It
also found a sandbox set while a frame was starting, `noscript` in a
frame with scripts, a sandbox's words for forms and the top page, and an
`<iframe>`'s own `csp`. Each is mended and has its test. A frame with a
policy of its own (a header's, a `<meta>`'s or `csp`'s) runs no scripts:
two policies in one realm are not told apart here.

Stage 3 will need messages with a wrong target origin, and a review of
its own.

## What is left

Stage 3, behind a setting that is off, turned on once its tests have
been through a review of their own. It is the stage that makes players
and payment forms work, and the only one that adds risk.
