# Charon's new engine — design sketch

Status: **accepted** (decisions at the end); milestones 1–9 built: the new engine is Charon (`wm/charon`, source `appl/charon/charon.b`) and what Xenith's `Render` shows an HTML file with (`appl/xenith/render/htmldoc.b`); the old engine has been removed, and with it JavaScript, until the seam below has a host.
Owner of the question: what web browser would Bell Labs build?

## Why a new engine

Charon's renderer is the 1990s "item list" design: the HTML lexer feeds a
builder that emits a flat stream of text, image, rule and table items, and
the layout breaks that stream into lines. There is no document tree and no
box tree. CSS was later bolted onto the stream (`Item.Ibox`, ~150
`ComputedStyle` fields), but the model cannot express what CSS means:

- An element with no text has no items, so an empty `<div>` with a width,
  height and background does not exist.
- Block boxes shrink to their content instead of filling the containing
  block; flex items stack instead of forming a row; grid tracks collapse.
- There is no tree to match `:has()`, `:is()` or sibling selectors
  against, no place for margin collapsing, and no formatting contexts.

`tests/charon/wpt/` measures this: **6 of 32** fixtures pass. The fixtures
are small, so the gap is not polish. The old engine is ~16,000 lines
(`build.b`, `layout.b`, `lex.b`) and cannot be patched into a CSS engine.

## What Bell Labs would build

Not a smaller Chrome. The Plan 9 answer to any large program is the same:
find the data structures, make each stage a small piece with a plain
interface, and let the namespace do the integration. Concretely:

1. **Data dominates.** The engine is four data structures and the
   functions between them: a document tree, a style sheet, a box tree and
   a display list. Get those right and the code is obvious (Pike, rule 5).
2. **Arrays and integers, not object graphs.** A document is an array of
   nodes linked by integer indices. No cycles for the collector to chase,
   cheap to walk, and the JIT compiles index arithmetic well. Element and
   attribute names are interned to small integers (atoms) once, at parse
   time; everything after compares integers.
3. **One pass per stage, no caches until measured.** Parse, cascade, lay
   out, paint, each a function from one structure to the next. Incremental
   relayout comes later and only where a profile says so.
4. **Implement the spec's algorithms, not a superset.** Where a standard
   defines an algorithm (HTML tree construction, the CSS cascade, flex
   and grid sizing), follow its steps and cite the section. Where it
   defines a long tail (quirks mode, legacy presentational attributes),
   implement what real pages use and say what is left out.
5. **The browser is a file server.** What it shows can be read, and what
   it does can be driven, through `/mnt/charon`. An agent browses with
   `cat` and `echo`; a test asserts layout with `grep`. The network is a
   grant: the browser can reach what its namespace lets it reach.
6. **Widgets are Tk, drawing is draw(3).** Chrome and form controls are Tk
   widgets, themed with everything else. Page content is painted through
   the draw device's anti-aliased paths, so rounded borders, SVG and
   outline text come from one rasteriser, not a private one.
7. **JavaScript is a later client of the tree, not a part of it.** The
   document has a small mutation interface; a script engine, when there is
   one, is just another caller of it.

## The pipeline

```
bytes ─ html ─▶ Doc ─┐
                     ├─ style ─▶ styled Doc ─ layout ─▶ Box tree ─ paint ─▶ display list ─▶ draw(3)
css text ─ css ─▶ Sheet ┘                                   │
                                                  hit testing, /mnt/charon
```

Each arrow is one module with one entry point. Nothing reaches backwards.

| Module | In | Out | Spec |
|---|---|---|---|
| `html` | bytes, charset | `Doc` | WHATWG HTML §13.2 tokenizer and tree construction |
| `css` | text | `Sheet` | CSS Syntax 3, Selectors 4, Nesting, Cascade 5 (`@layer`), MQ 4, `@supports` |
| `style` | `Doc`, `Sheet`s, viewport | computed `Style` per element | CSS Cascade 5, Values 4 (`calc`, `var`, units) |
| `layout` | styled `Doc`, viewport | `Box` tree with geometry | CSS 2.2 visual formatting, Flexbox 1, Grid 1, Tables 3, Position 3 |
| `paint` | `Box` tree | display list | CSS 2.2 Appendix E stacking order, Backgrounds 3 |
| `font` | family, size, weight, style | metrics, glyph runs | CSS Fonts 4 matching (subset) |

### The document (`module/web/dom.m`)

```limbo
Node: adt {
	kind:	int;		# Element, Text, Comment, Doctype
	tag:	int;		# atom: Adiv, Aspan, ...; 0 for non-elements
	parent, first, last, next, prev:	int;	# indices into Doc.nodes; 0 = none
	attrs:	list of (int, string);	# (atom, value)
	text:	string;		# Text and Comment
	style:	ref Style;	# set by style; nil until then
};
Doc: adt {
	nodes:	array of ref Node;	# node 0 is the document
	n:	int;
	free:	int;		# freed slots, chained through next
	atoms:	ref Atoms;	# name <-> atom
	# the mutation interface, also the JS seam
	create:	fn(d: self ref Doc, kind, tag: int, text: string): int;
	append:	fn(d: self ref Doc, parent, child: int);
	insert:	fn(d: self ref Doc, parent, child, before: int);
	remove:	fn(d: self ref Doc, child: int);
	setattr:	fn(d: self ref Doc, n, attr: int, val: string);
	settext:	fn(d: self ref Doc, n: int, s: string);
	dirty:	int;		# generation; bumped by every mutation
};
```

The parser uses only the mutation interface, so whatever builds the tree
at load time is exactly what a script would call later.

### Styles

A `Style` is a flat adt of computed values (lengths in device pixels as
`int` or as a percentage tagged in the high bits, colours as RGBA `int`,
enumerations as `byte`). Elements with the same parent style and the same
matched rules share one `Style`. Selectors are compiled once into arrays
of simple-selector tests and matched right to left; rules are bucketed by
their rightmost id, class and tag so most elements test a handful of
rules, not all of them.

Animations are sampled, not run: a page is drawn at one moment, and an
element's animations (CSS Animations, and a script's `Element.animate`,
which `dom.js` hands to style as CSS in two of the browser's own
attributes) give their values there, as declarations above every
normal one and below the important ones. The moment is long after the
document began unless `/env/animtime` names another, in seconds: the
page settled, every finite animation over. WPT's batch (`charonbatch`)
writes `0.1`, the few frames after load at which a reftest's screenshot
is taken. A paused animation is held at its start.

A canvas's 2D context records what it fills (rectangles and paths, in
colours and gradients, under a transform) as an SVG document, which
layout draws as the canvas's image.

A box may be placed by another: `anchor()`, `anchor-size()`,
`position-area` and `anchor-center` (Anchor Positioning 1). `findanchors`
lists the anchors before a layout; an anchored box's style is resolved
into a copy (`Box.ast` keeps its own) when the box is about to be laid
out, from its anchor's rectangle in its containing block
(`anchorrect`, through the scrollers, columns, transforms and turned
flows between them), its `position-try` options tried in order. When
what is between them is scrolled, `reanchor` lays the page out again
before it is painted. A box written across its parent is a shell with
the flow in it (`Box.orth`), and a scroll offset is kept in the shell's
frame: `toframe` turns one into the page's and back.
`getBoundingClientRect` gives a box as its transforms show it
(`seenrect`), `offsetWidth` and the like as it was laid out.

Some styles depend on a layout. A container query asks a container's
size, `:target-current` asks which scroll target is current in its
scroller, and a `::scroll-button()`'s `:enabled` or `:disabled` asks
whether its scroller can be scrolled that way. The page is styled with
what the last layout gave (container sizes in `Style->setcontainers`,
the scroll states in `Style->setstate`, from `Layout->scrollstate`),
and styled and laid out again when one of these was asked and it
changed. A script's `scrollTop` checks the scroll states again
(`Pg.scrolled`). Pseudo-classes written after a scroll button or
marker (`::scroll-button(up):enabled`) are kept with the pseudo-element,
in its name after a bar, not given to its element.

### Boxes

```limbo
Box: adt {
	node:	int;		# generating node (0 for anonymous)
	kind:	byte;		# Block, Inline, InlineBlock, Replaced, Flex, Grid, Table, ...
	st:	ref Style;
	x, y, w, h:	int;	# border box, relative to the containing block
	kids:	cyclic array of ref Box;
	lines:	array of ref Line;	# for a block that holds inline content
};
```

Layout is a recursive function from (box, available width) to (height,
baselines), with one routine per formatting context: block (margin
collapsing, floats as an exclusion list), inline (line boxes, white-space,
breaking), flex, grid, grid lanes (Grid 3: tracks in one axis, items
stacked into the shortest lane in the other), table. Positioned boxes are
laid out after their containing block is sized.

#### Columns, and breaking between them

A multicol container's content is laid out once, as one column of a
column's width, and then cut: a walk of the laid-out boxes (`fgwalk` in
`layout.b`) goes down the flow and moves each box, line or row that may
not be cut to the start of the next column, following css-break: breaks
forced and avoided, `orphans` and `widows`, margins dropped at a break,
floats and absolutely positioned boxes as flows of their own, flex lines
and grid and table rows each as a band whose items are broken side by
side. The flow stays one tall strip; a list of where each column starts
in it (`Mc`) is all that painting, hit-testing and `getClientRects` need
to put a piece in its column. Balancing runs the walk again at a taller
height until the content fits the columns asked for.

A box with `column-span: all` ends the columns there: it is laid out at
the container's width, takes a row to itself, and columns begin again
below it. `column-height` and `column-wrap` give rows of columns the same
way. Columns within columns are cut to what the outer column has left,
row by row; what is too tall for such a row, but not for one in the next
outer column, leaves the rest of the row empty.

The rules in the gaps (`Gdec`) are made by the container's layout, those
between columns included. A flex container or grid that is broken leaves a
list of where its rows were and where they are now (`Fgknot`), and its
rules are moved and cut by it (`fggaps`): a gap at a column's end is
dropped. A grid is broken row by row (`fgtracks`), a flex container line by
line (`fgrows`, `fgstacks`).

What is shown again in each column (`Fgrep`): a table's header and footer
groups, and the border and padding of a `box-decoration-break: clone` box.
A column holds that much less of the flow (`fgless`), and painting puts it
at the column's ends (`mchead`, `mcreps`, `paintreps`). The same list has a
column hold more, for a box too tall for it that may not be broken: what it
is in goes on beside it, and what follows is in the next column.

A stacking context broken between columns is painted once for each piece,
cut where the piece is in the flow (`paintcut`), and only then moved by its
transform or relative position. A transform's origin and percentages are of
the piece (`cutpiece`). In a vertical writing mode, laid out across, the
transform is turned with the box (`xposetfs`).

Not done: a box of a set height shown the right length beside each of
several spanners in it, a fieldset's border held with its legend, content
that goes on under a float in the next column.

#### Pages

A document set for paper is cut the same way, where pages end
(`layout->paged` gives their heights), with what only paper has. `@page`
rules (`Pagerule` in `style.b`) give each page's size, margins and margin
boxes, by its name, its side and whether it is the first; `print.b` works
them out and lays out each page's margin boxes, small documents of their
own, with the page counters. Nothing scrolls on paper, so a scroller is
cut as any box is, and a fixed box is on every page. Only
`tests/charonbatch.b` asks for it yet (`-p`, for WPT's `-print` reftests):
Charon's window has no Print.

Not done: a table's header repeated over a row too tall for a page, pages
of different widths by name, page contexts in vertical writing.

### What is positioned out of a vertical box

A box whose lines cross its container's is laid out in a frame of its own,
turned (`orthlay`). An absolutely positioned box in it whose containing
block is outside it is laid out against that block's rectangle as the
turned frame sees it (`outframe`), once the sizes outside are known
(`orthfinal`).

### Calculations

`calc()` and the functions of Values 4 §10 (`sin` to `atan2`, `pow`,
`sqrt`, `hypot`, `log`, `exp`) are one expression type (`Expr`), with an
angle in radians and a time in seconds beside a length. Every number,
angle or time in a value is worked out before its property reads it
(`worked`), so no property has to know of them; a length that depends on
the layout is kept and worked out there.

### The display list

An array of drawing operations in paint order: fill rect, fill/stroke
path (rounded borders, SVG), text run, image, push/pop clip, push/pop
layer (opacity). Painting the viewport is a walk over the list, clipped to
the dirty rectangle; scrolling repaints from the list without relayout.
The same list serves hit testing in reverse.

Scrollbars are drawn over the content and take no room. One is drawn only
where a page's author gives it a style (`scrollbar-color`, or
`scrollbar-width: thin`): the scroller's own (`paintscrollbars`), kept until
its stacking context has been painted so that the positioned boxes in it are
under it (`barq`), and the window's (`viewbars`).

When something in the root's stacking context blends (`mix-blend-mode`) the
context is painted apart and then put on the canvas (`rootblends`). A frame's
page is painted on nothing (`onnothing`), so that the page around it shows
where it has no background, unless their colour schemes differ.

### Fonts

Text is drawn from TrueType outlines through `outlinefont`, which fills
glyphs with the draw device's anti-aliased paths, so any size, weight or
slant a style asks for is available. The tree ships DejaVu (Sans, Serif,
Mono; regular, bold, oblique; ~6 MB, free licence) as the default faces,
with the existing pre-rendered DejaVu subfonts as the fallback when a face
is missing. Glyphs are cached per (face, size) as masks, so a page draws
each distinct glyph once. Web fonts (`@font-face`) come after.

Pages are written for Arial, Helvetica and Times, which are also the
browsers' defaults for `sans-serif`, `serif` and a page that names no
family. Those, and the system-interface stacks (Segoe UI, Roboto, San
Francisco, all within a few per cent of Arial), are drawn in TeX Gyre
Heros and Termes (`fonts/texgyre`, which the PDF engine ships), whose
advances are exactly Arial's and Times New Roman's; their line-height
`normal` is Arial's and Times's ascent, descent and line gap, each
rounded, as Chromium has it. DejaVu Sans is 14% wider than Arial and
DejaVu Serif 25% wider than Times, so lines broke where no browser
breaks them. Verdana, Tahoma and DejaVu itself keep DejaVu Sans; other
serif families DejaVu Serif; what TeX Gyre lacks (it has Latin and
Greek) is DejaVu's.

## Widgets: Tk

Chrome (location bar, back/forward/reload, status, find) is a Tk window,
themed by lucitheme like every migrated app. The page is a Tk canvas: one
image item holding the painted viewport and one window item per form
control. Form controls are real Tk widgets (`entry`, `button`,
`checkbutton`, `radiobutton`, `text` for `textarea`, a menubutton or
listbox for `select`). Layout asks a control for its natural size, CSS
`width`/`height`/`font`/`color`/`background` map to Tk options, and an
element with `appearance: none` is painted by the engine instead. Keyboard
focus, text editing, selection and IME behaviour come from Tk rather than
being re-implemented, as the old engine did (~1,800 lines of `Control`).

## The file interface

Placement: `/mnt/charon`, a tree Charon synthesizes (NAMESPACE-LAYOUT).
It replaces the polled plain files under `/tmp/veltro/browser/`.

```
/mnt/charon/
	ctl		write: open <url> | back | forward | reload | stop | width <px>
	url		read: current URL
	title		read: document title
	status		read: loading | done | error <msg>
	text		read: rendered text, in reading order, one block per line
	links		read: one per line: <n> <url> <text>
	forms		read: one field per line: <form> <name> <type> <value>
			(a password field's value is ******** when filled)
	find		write: <text>; read: matching lines
	image		read: the rendered viewport, in image(6) format
	event		read: one line per navigation or load event, blocking
	dom/		the document, one directory per element:
		<n>/	tag  attrs  text  style  box  children
```

```
; echo open file:///tests/charon/wpt/flex-row.html > /mnt/charon/ctl
; cat /mnt/charon/status
done
; cat /mnt/charon/dom/5/box
block 0 0 100 100
; cat /mnt/charon/dom/5/style | grep display
display flex
```

Posting: `/mnt/charon` is a mount in the browser's own name space, so
it alone would not reach an agent whose name space was built before the
browser started. The browser therefore also posts the session as
`#scharon/fs`: `#s` with a spec is one directory per spec and user across
every name space, Inferno's `/srv`, and each open of the posted file is
its own 9P connection (`mount -A '#scharon/fs' /mnt/charon`). Agents run
with `NODEVS`, which refuses `#s` with a spec, so they cannot attach it
themselves: tools9p mounts it at `/mnt/charon` for the charon tool only,
before `NODEVS`, and nsconstruct grants that path to that tool only.
`event` also carries `update` when a form control changes, so the window
repaints when an agent fills in a field.

`dom/<n>/box` and `style` make layout assertable from the shell, which is
how most engine tests are written: no pixels, no images. The `dom/` tree
is read-only; driving a page is done through `ctl` and `forms`.

**Agents.** `text`, `links`, `forms`, `status`, `title`, `url` and `dom/`
are safe to grant: they are reads of what was already fetched. `ctl` is an
egress capability (it makes the browser fetch), so granting it is granting
network reach, bounded by whatever the browser's own namespace can dial.
The two are not paired by default.

**Network.** The new engine fetches through `webfs` (`/mnt/web`), so a
browser's reach is literally a mount: bind a different `webfs` (or none)
and the same browser sees a different (or no) network. `webfs` gains what
a browser needs first: a cookie jar, an HTTP cache, `data:` and `file:`
URLs, and content decoding. Charon's private HTTP/TLS transport went with
the old engine.

Done (7a): `webfs` fetches concurrently (one slow resource stalls only its
own readers); keeps one RFC 6265 cookie jar per instance, readable and
writable as `/mnt/web/cookies`, so a browsing session is a mount;
decodes gzip and deflate; and reports the URL that answered (`N/url`,
which the engine uses as the document's base) and the response header
(`N/header`). The engine fetches a page's sheets and images six at a time.
`data:` and `file:` stay in the engine, which reads them without
`webfs`: neither touches the network. Still to come: the HTTP cache. See
webfs(4).

## Conformance, measured

Charon is judged by how pages look against references, with the tools
in `tools/ref` (see its README):

- **web-platform-tests reftests**, test and reference both rendered by
  Charon and compared pixel for pixel, over the CSS directories (CSS2,
  flexbox, grid, selectors, cascade, values, color, backgrounds, text,
  display, position, sizing, box, tables, lists, variables, nesting,
  fonts): 37.8% at the first run, **81.0%** of 12,642 now.  The count is
  strict: the 1,267 tests with any script are left out even when their
  pixels match, since a pass without the script would be luck, and a
  pass where nothing renders is flagged as proving little.
  `tools/ref/wptcmp.py` compares two runs; every regression is looked at
  before a change goes in, and most so far turned out to be such false
  passes coming to light once a fix made the page draw.
- **Acid2** renders correctly: `tools/ref/acid2.py` finds only
  anti-aliasing differences from Chromium.  (Its wptserve wrapper,
  `reftest.html`, needs `<iframe>` and script.)
- **Live sites against Chromium** (scripts off), through a caching
  mirror so both render the same bytes: pypi.org's home page went from
  47.8% of pixels differing to about 7%, the rest mostly antialiasing.
  `tools/ref/boxdiff.py` lists the elements whose boxes differ from
  Chromium's, in document order, which is how most of these were found:
  the first wrong height explains the rest.

**Shapes, transforms and what is drawn through them.** `shape.b`
(`module/web/shape.m`) has the geometry with no
drawing in it: basic shapes as outlines (`clip-path`, `shape-outside`,
`border-shape`, `offset-path`'s kind), path data, and transforms as 4 by
4 matrices, parsed, composed and interpolated. `layout.b` paints what
they apply to: a transformed box is painted flat and mapped through its
matrix with its edges antialiased; `transform-style: preserve-3d` makes a
scene of planes, cut where they cross and drawn back to front; a clip or
a mask is a coverage image the box's layer is drawn through. A box's
corners are a rounded rectangle's curves, or `corner-shape`'s
superellipses, whose inner and outer contours are offset along the
curve's normals (Borders 4 section 3.3). Shadows are a Gaussian, blurred
once at the size that has every corner and stretched along the sides, and
kept. Counter styles (`@counter-style`, `symbols()` and the predefined
ones) are `counter.b`.

**SVG's animation elements** (`set`, `animate`, `animateTransform`,
`animateMotion`) are `smil.b`: each one's value at a moment, worked out
from its own attributes and put on the element's before it is styled and
drawn. A page with no script running is drawn as it is once they are over.

**What a page's scripts can read.** A script that asks for a width has the
layout made in its own name space, so that holds, read-only, what a layout
reads: `/fonts` and `/lib/web`, beside `/lib/js` (`grants` in `browser.b`).

**Rules in gaps** (CSS Gaps 1). A grid, a flex container or grid lanes
whose style draws a rule has, once laid out, a `Gdec` (`layout.m`): the
gaps of each axis, each cut into segments where other gaps meet it, with
what lies across and beside each. `paintrules` decides from the style
which segments are painted and joined, and where each run ends; lists of
values (`repeat()` too) are assigned by the gap's number.

What Charon does not do yet is listed, test by test with its cause, in
[CHARON-WPT-GAPS.md](CHARON-WPT-GAPS.md).

The live sites reachable from the development sandbox are few (its
egress policy); the mirror replays whatever has been fetched.

## The JavaScript seam

There is no JS engine in this plan. The design leaves exactly one place
for one:

- The `Doc` mutation interface above is the DOM's write side; reads are
  the node fields. A script host binds these to its object model.
- Every mutation bumps `Doc.dirty`; the browser restyles and relays out
  from the root when it changes (incremental later, if measured).
- Events (click, input, submit, load) are delivered by the browser to a
  channel the script host reads, and default actions run only if the host
  replies "not cancelled". Without a host, the reply is implicit.
- `<script>` elements are kept in the tree (not executed) and their text
  is available, so a host can run them in document order.

The tree's single owner is the browser's main process; a script host runs
in its own process and calls in over a channel, so a script that loops
forever stalls only itself.

## Size and speed budget

Targets, to be held to: the engine (html, css, style, layout, paint, font)
in under 12,000 lines of Limbo (it is 24,800 now: tables, grid, grid lanes, web
fonts and the long tail of CSS cost more than the sketch allowed, and
the figure is a reminder to cut, not a licence); a 100 KB article page parsed, styled and
laid out in under 200 ms under the JIT on a 2020 laptop. The old engine
and its builder are deleted when the new one passes everything they did.

## Plan

Each milestone ends with the fixture score, and fixtures are added as
features land. The new engine sits behind `-engine new` until it passes
every fixture the old one does, then becomes the default; the old engine
is then removed.

| # | Milestone | Fixtures expected |
|---|---|---|
| 1 | `dom`, `html` tokenizer + tree builder, unit tests | parser tests |
| 2 | `css` parser (Syntax 3, Selectors 4, nesting), `style` cascade | selector, cascade, var/calc |
| 3 | block + inline layout, paint, fonts (nearest size); render mode | block, margins, text |
| 4 | floats, positioning, overflow, stacking | float, position |
| 5 | flex, grid | flex, grid |
| 6 | tables, lists, generated content | table, list |
| 7 | images (PNG, JPEG, GIF, SVG via readsvg, WebP), `data:` URLs | img |
| 7a | `webfs`: cookie jar, cache, `data:`/`file:`, content decoding; engine fetches only through `/mnt/web` | network |
| 8 | Tk chrome + canvas viewport + form controls; `/mnt/charon` | interactive |
| 9 | default switch; old engine removed (done) | everything |

## Roadmap: more than one Dis VM

The native kernel's experimental multi-VM work (#944, `feat/dis-multivm`;
not yet stable) runs a Dis VM a core, each with its own heap, collector and
modules. VMs share no Dis objects; programs in different VMs talk through
files, and in testing pipes are the fastest way between them. `$Draw` and
`$Tk` load only in VM 0. Charon is built the other way today: the engine,
the page's scripts and painting share one heap, and `layout`, `page`,
`fonts` and the script engine all call `draw(2)`.

Splitting the script engine from layout is the wrong cut. A page's
scripts read geometry synchronously and often (on JSTOR's search page box
lookups, most of them relayout, were 2.9 s of 23), and each read would
become a round trip between VMs. Script, style and layout of one document
are a serial path in every browser; more cores do not shorten it.

The cuts that fit, in order:

| # | Step | Gain |
|---|---|---|
| V1 | Image decoding in a worker VM: bytes in, pixels out over a pipe; VM 0 makes the image | a decode no longer holds up the page; no Draw needed in the worker |
| V2 | TLS and content decoding in a worker VM, behind the fetch files `webfs` already serves | network CPU off the page's core |
| V3 | Paint to a display list, as this sketch always meant (`paint` draws straight into an `Image` now); text measured from font metrics without `draw(2)` | the engine no longer needs VM 0 |
| V4 | One VM a page: fetch, parse, style, layout and scripts in the page's VM; VM 0 keeps the window, chrome and drawing, fed the display list over a pipe | the window answers while a page works; pages run on separate cores; sites kept apart |
| V5 | Scripts parsed and compiled in worker VMs, if the compiled form can cross as bytes cheaper than parsing again (JSTOR: 3.3 s parse, 2 s lazy compile) | measure first |

Prerequisites: the multi-VM kernel stable; a faster pipe between VMs,
since V1, V2 and V4 all move bulk data that way; and the hosted emu able to
run more than one VM, without which none of this reaches Charon on a
desktop. Estimate for one load: perhaps a fifth to a third off from V1,
V2 and V5; V4's gain is in responsiveness and in many pages at once.

## Decisions (2026-10-01)

1. **The rewrite**: yes. New modules under `appl/lib/web/`
   (`/dis/lib/web/*.dis`, interfaces in `module/web/`), usable by Xenith
   and Veltro as well as Charon.
2. **TrueType fonts ship** (~6 MB) for arbitrary sizes, weights and
   slants; the bitmap subfonts are the fallback.
3. **`/mnt/charon`** is the browser's interface, replacing
   `/tmp/veltro/browser/`; the Veltro `charon` tool moves with it.
4. **Network via `webfs` now**: the new engine never dials; `webfs`
   grows cookies, caching and the URL schemes it needs.
