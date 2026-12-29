# Frames in Charon: a proposal

**Status: approved on 29 December 2026, stages 1 and 2 first and stage 3
behind a setting that is off. Not built yet.** It changes
what a page's scripts can reach, which is a security boundary, so the
design comes before the code. The engine's own security design is
[JS-ENGINE.md](JS-ENGINE.md) §6; Charon's process is confined as
[CHARON-CONFINEMENT.md](CHARON-CONFINEMENT.md) says.

## What there is now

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
frame's box goes to the frame. A frame far out of view is dropped and
loaded again when it comes near, and a page holds at most a set number
of live frames (16, say); past that a frame is a picture as today. That
bounds the memory that made frames pictures in the first place.

### Stage 2: a frame's document, for its own origin

The page's realm is given access to a second document, in the same
realm. The frame's own scripts still do not run.

- **The host decides, not the page's JavaScript.** `dom.js` asks the
  host for element n's document. The host compares origins and answers
  with a handle, or nothing. Every native that takes a node takes the
  handle too, and looks it up in a table of the documents *this realm*
  was given. A handle that is not in the table is refused, so a mistake
  in `dom.js` cannot name a document it was not given.
- **Origins are compared exactly**: scheme, host and port of the URL
  the document finally came from, after redirects. There is no
  `document.domain`.
- **Opaque origins match nothing**, themselves included: `data:` URLs,
  `file:` URLs, and a frame with `sandbox` but not `allow-same-origin`.
- `srcdoc` and `about:blank` have the origin of the page that holds
  them, unless sandboxed.
- **It is asked at each access.** A frame that has gone to another site
  since loses its handle: the entry leaves the table when the frame
  navigates, before the new document is parsed.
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
| A page reads a frame of another site | the realm holds no handle to it | in the host: a wrong origin comparison would break it |
| A frame reads the page that holds it | another realm, process group and name space | structural |
| A frame navigates to another site after its document was handed out | the handle is withdrawn before the new document is parsed | in the host; needs a test for the order |
| A page tricks a person into clicking a framed site | `X-Frame-Options`, `frame-ancestors` | only for sites that send them, as in every browser |
| A forged message origin | the host writes it | in the host |
| A frame's scripts exhaust memory | shared limits and a cap on realms | partial: the heap is shared, as it is for a page |
| Following a person between sites | no cookies in another site's frame | the filter's |
| A fault in emu's C reached by a frame | none here: more hostile input reaches the same C | unchanged; CHARON-CONFINEMENT.md, item 3 |

## How it would be tested

A host test with two origins on the loopback (two ports): each row above
tried from a page's script and refused. A frame that redirects to the
other origin. A frame that navigates while the page holds its document,
the old handle then refused in every native. Sandboxed, `data:` and
`srcdoc` frames. Messages with a wrong target origin. The natives
called with handles made up by the test. Then WPT's `x-frame-options`
and the origin parts of `html/browsers`.

## Recommendation

Build stages 1 and 2: they add nothing to what a page can reach, and
they cover the six reftests and every same-site frame without scripts.
Build stage 3 behind a setting, off at first, and turn it on once its
tests have been through a review of their own. It is the stage that
makes players and payment forms work, and the only one that adds risk.
