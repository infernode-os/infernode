# Glenda against Plan 9: a review of every colour

Status: proposal, for discussion. Nothing here has been changed yet.

## Where Plan 9's colours come from

All values below are read from the Plan 9 Foundation's tree
(`github.com/plan9foundation/plan9`), not from memory. Plan 9 has very
few colours, and every graphical program takes them from `draw.h`'s `D*`
constants, a grey that is a multiple of 0x111111, or `allocimagemix(c,
DWhite)`, which is a quarter of `c` over white (so `DPaleyellow`
FFFFAA becomes FFFFEA).

| Program | Source | Ground | Text | Selection (HIGH / HTEXT) | Border | Other |
|---|---|---|---|---|---|---|
| rio, desktop | `rio/data.c:178` | 777777 | | | | sweep outline DD0000 |
| rio, a window | `rio/wind.c:44-56` | FFFFFF | 000000; 666666 without the keyboard | CCCCCC / 000000 | 55AAAA (DGreygreen) with the keyboard, 9EEEEE (DPalegreygreen) without | scroll bar 999999, thumb FFFFFF; hold mode: text 000099 / 005DBB, border 000099 / 4993DD |
| menus (rio's, every libdraw program's) | `libdraw/menuhit.c:31-37` | EAFFEA | 000000 | 448844 / **EAFFEA** ("negative selection") | 88CC88 | |
| acme, tag | `acme/acme.c:861-865` | EAFFFF | 000000 | 9EEEEE / 000000 | 8888CC | |
| acme, body | `acme/acme.c:868-872` | FFFFEA | 000000 | EEEE9E / 000000 | 99994C | button 2 AA0000, button 3 006600 (white text), modified 000099, column 8888CC |
| sam | `samterm/flayer.c:32-41` | FFFFEA, command window EAFFFF | 000000 | EEEE9E, cmd 9EEEEE | 99994C, cmd 8888CC | darkgrey 444444 |
| stats | `stats.c:274-286` | six families, each (mix, mid, dark): peach FFAAAA/BB5D5D, aqua AAFFFF/9EEEEE/8888CC, yellow FFFFAA/EEEE9E/99994C, green AAFFAA/88CC88/448844, blue 00AAFF/0088CC, grey EEEEEE/CCCCCC/888888 | | | | |
| clock, winwatch, faces, memo | `clock.c:77`, `winwatch.c:268`, `faces/main.c:100` | EAFFFF | 000000 | | faces 008888 | clock hands 000055, 0000BB, dots 0000FF |
| page | `page/view.c:843` | 888888 around the page | | | | |
| abaco | `abaco/main.c:341-366` | tag EAFFEA, body FFFFFF | 000000 | tag 448844 / 000000, body CCCCCC / 000000 | 88CC88, 000000 | |

Three rules hold across the whole system:

1. **Text is black, and a selection keeps it black on a pale colour.**
   rio CCCCCC, acme's body EEEE9E, acme's tag and sam's command window
   9EEEEE. Nowhere does Plan 9 select text in blue.
2. **The one dark highlight is the menu's, and it inverts the text.**
   menuhit.c draws the chosen item's text in the menu's own pale green
   (`htext = back`). The only program that puts black on 448844 is
   abaco, in its tag, and abaco was never more than a curiosity.
3. **Window borders are teal, not purple.** rio's border is DGreygreen
   55AAAA on the window that has the keyboard and DPalegreygreen 9EEEEE
   on the rest. DPurpleblue 8888CC is acme's *tag* border, inside a
   window, never around one.

## What glenda gets wrong

| # | Where | Now | Plan 9 | Cause |
|---|---|---|---|---|
| 1 | Every Tk widget's hover and active state: buttons, Tk menus, menubuttons, scroll bars (Lucifer, Settings, ftree, everything under wm/wm) | black on 448844 | no hover; a menu item is 448844 with EAFFEA text | `libtk/colrs.c` maps `activebackground` to `menuhilit` and `activeforeground` to `text`. With glenda's `menuhilit`, that is black on dark green |
| 2 | wm/shell's text selection | black on 448844 | rio CCCCCC (or acme EEEE9E) with black | `appl/wm/shell.b:624` uses `menuhilit` as the selection colour |
| 3 | Matrix's process list selection | black on 448844 | as #2 | `appl/matrix/proc-list.b:95`, the same |
| 4 | Context menus drawn by `appl/lib/menu.b` | black on 448844 | EAFFEA on 448844 | menu.b draws `menutext` on the highlight. `appl/lib/menuhit.b` gets this right already: it swaps to white when text and highlight are both dark |
| 5 | Tk text selection (entries, text widgets) | FFFFEA on 005DBB | black on EEEE9E | colrs.c: `selectbackground` is `accent`, `selectforeground` is `bg` |
| 6 | wm/sam's main-file selection | black on 005DBB (3.3:1) | black on EEEE9E | `appl/wm/samtk.b:108` uses `accent` as sam's HIGH |
| 7 | Window frames (wm/wm, Tk `relief solid`) | 8888CC | 55AAAA / 9EEEEE | the theme file: `windowborder 8888CC`. On wm/wm's 777777 desktop, 8888CC is 1.4:1: the frames all but vanish |
| 8 | Lucifer's "Activity" header, presentation `[type]` labels | 99994C on FFFFEA (3.0:1) | Plan 9 never sets text in 99994C: it is acme's body *border* | the theme file: `label 99994C` |

What is right and should stay: acme's tag and body for Xenith (the
`xenith-*` keys are acme to the pixel), menuhit.b's menus, wm/wm's 777777
desktop (`appl/wm/wm.b:36`), wm/sh's hold and unfocused text (rio's
000099 and 666666), the button 2/3 reds and greens.

WCAG puts black on 448844 at 4.9:1, which sounds acceptable. It does not
read that way: both are dark, the difference is all in hue, and the
glyphs' antialiased edges fall into the ground. APCA, which weighs
polarity, rates it Lc 34, unfit for body text. Plan 9's own inversion,
EAFFEA on 448844, is only 4.1:1 by WCAG but Lc 72 by APCA, twice as
legible, which is the point of inverting it. (Black on 005DBB, wm/sam's
selection, is Lc 23.)

## Proposed revisions

### A. Theme file only (no code)

These can go in at once and fix #7 and #8:

```
windowborder 55AAAA	# rio's titlecol: DGreygreen
label 666666		# rio's darkgrey (99994C is acme's body border, not a text colour)
```

and, optionally, the diagram and gauge colours from stats.c's six
families (pie0-pie7 as stats' dark row: BB5D5D 8888CC 99994C 448844
0088CC 888888 ...), which is the nearest Plan 9 has to a chart palette.

Fixing #1-#6 from the theme file alone would mean setting `menuhilit` to
something light (say DMedgreen 88CC88, black on it 11:1) and `accent` to
EEEE9E. That makes every highlight readable, but loses Plan 9's menu, and
an `accent` of EEEE9E fails wherever `accent` is used as a foreground (48
places, Lucifer's headers among them). Not recommended.

### B. Two roles the theme lacks (small code change, recommended)

The real fault is that glenda's colours are right but two roles are
missing, so programs borrow `menuhilit` and `accent` for jobs those
colours were never chosen for. Add, at the end of `Lucitheme->Theme` (as
`windowborder` and `edithold` were added):

| Key | Plan 9 | Default when a theme does not set it (so brimstone, halo and xenith look as they do now) |
|---|---|---|
| `menuhilittext` | menuhit.c's `htext`: EAFFEA | `menutext`, or black/white by menuhit.b's existing `dark()` rule when it would not read |
| `selbg` | text selection: EEEE9E (acme body) | `accent` |
| `seltext` | text on a selection: 000000 | `bg` (colrs.c's present rule) |

and use them:

- `libtk/colrs.c`: `activeforeground` from `menuhilittext`;
  `selectbackground`/`selectforeground` from `selbg`/`seltext` (#1, #5).
- `appl/lib/menu.b` and `appl/lib/menuhit.b`: the highlighted item's
  text in `menuhilittext` (#4; menuhit.b's rule moves into lucitheme's
  default).
- `appl/wm/shell.b`, `appl/matrix/proc-list.b`, `appl/wm/samtk.b`:
  `selbg` with the text colour, not `menuhilit` or `accent` (#2, #3,
  #6).

glenda then sets:

```
menuhilittext EAFFEA	# menuhit.c: htext = back
selbg EEEE9E		# acme's body selection: DDarkyellow
seltext 000000
```

Result: menus everywhere (libdraw-style and Tk) are Plan 9's exactly,
dark green with pale text; every text selection is black on DDarkyellow
as in acme and sam; Tk buttons' hover becomes the same negative green.

One question this leaves: Plan 9 has no hover on buttons at all. With B,
a Tk button under the pointer turns dark green with pale text, which is
faithful to the menu but loud on a button. If that is too much, a third
key (`hover`, default `menuhilit`) lets glenda give buttons a quiet hover
(9EEEEE, acme's tag selection) while menus keep 448844.

### C. Focus in the frame (optional, larger)

rio tells you which window has the keyboard by its border: 55AAAA on it,
9EEEEE on the rest. wm/wm draws one colour on every frame
(`appl/lib/wmclient.b:14`, deliberately). A `windowborderdim` key, drawn
on frames without the keyboard (wmclient already knows: `w.focused`),
would bring rio's cue back; brimstone and halo would set it equal to
`windowborder` and look the same.

### D. A choice, not a fault

wm/shell and wm/sh take the editor's colours, so in glenda they are
acme's body (FFFFEA). A rio window is white. Either is Plan 9; keeping
acme's yellow keeps shell and editor alike. Mentioned only so the choice
is deliberate.

## Tests that would change

`tests/lucitheme_test.b` (`testGlendaShipped`) pins `menuhilit` and
`border`; both stay. It would gain the new keys, and a check, for every
shipped theme, that `menuhilittext` on `menuhilit` and `seltext` on
`selbg` read (4.5:1, and of opposite lightness where the ground is
dark). `tests/host/osk_theme_test.sh` and `tests/host/wm_theme_test.sh`
switch through every theme by pixel and should catch a frame or key
drawn in the wrong colour.
