# Glenda against Plan 9, and the roles every theme needed

Glenda was meant to be Plan 9's colours and was not: its colours were
mostly right, but the theme had no role for several jobs, so programs
borrowed `menuhilit` and `accent` for them, and Plan 9's dark menu
green ended up behind black text all over the toolkit. This is what
Plan 9 does, what was wrong (in glenda and, by the same cause, in the
other themes), and what was changed. `tests/theme_roles_test.b` keeps
it true.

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

## What glenda got wrong

| # | Where | Was | Plan 9 | Cause |
|---|---|---|---|---|
| 1 | Every Tk widget's hover and active state: buttons, Tk menus, menubuttons, scroll bars (Lucifer, Settings, ftree, everything under wm/wm) | black on 448844 | no hover; a menu item is 448844 with EAFFEA text | `libtk/colrs.c` maps `activebackground` to `menuhilit` and `activeforeground` to `text`. With glenda's `menuhilit`, that is black on dark green |
| 2 | wm/shell's text selection | black on 448844 | rio CCCCCC (or acme EEEE9E) with black | `appl/wm/shell.b:624` uses `menuhilit` as the selection colour |
| 3 | Matrix's process list selection | black on 448844 | as #2 | `appl/matrix/proc-list.b:95`, the same |
| 4 | Context menus drawn by `appl/lib/menu.b` | black on 448844 | EAFFEA on 448844 | menu.b draws `menutext` on the highlight. `appl/lib/menuhit.b` gets this right already: it swaps to white when text and highlight are both dark |
| 5 | Tk text selection (entries, text widgets) | FFFFEA on 005DBB | black on EEEE9E | colrs.c: `selectbackground` is `accent`, `selectforeground` is `bg` |
| 6 | wm/sam's main-file selection | black on 005DBB (3.3:1) | black on EEEE9E | `appl/lib/sam/samtk.b:108` uses `accent` as sam's HIGH |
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

## The model

Plan 9's rules hold for any theme, in its own colours, once each job has
a role and each ground has the text that goes on it:

| Job | Plan 9 | Role (text on it) |
|---|---|---|
| Selected text | a quiet tint, the text unchanged | `selbg` (`seltext`) |
| The menu item a held button would choose | inverted | `menuhilit` (`menuhilittext`) |
| A control under the pointer, no button | nothing | `hover` (`hovertext`); `hover` = `bg` for none |
| A control a button is held on | as a menu's choice | `press` (`presstext`) |
| The window with the keyboard, and the rest | the border | `windowborder`, `windowborderdim` |
| The screen between windows | 777777 | `desktop` |
| The insertion tick | the text's colour | `cursor` (already a role) |
| Scroll bars | the body's border, a pale thumb | `editscroll`, `editthumb` (now read by Tk) |

The new roles are at the end of `Lucitheme->Theme`. A theme that does
not set one gets it from the role it used to borrow (`menuhilit`,
`accent`, `windowborder`), with its text made to read on it
(`Lucitheme->readable`): a theme written before them looks as it did.
`lucitheme.b`'s `derive` and `libtk/colrs.c`'s make the same colours,
and `theme_roles_test`'s TkAgrees holds them together.

Is Plan 9's way sane? Yes. Every piece of feedback answers a commitment
the user is making: what they have selected, what releasing the button
will choose, which window their typing goes to. Nothing flickers under
a pointer that is only passing. The one place it is thin is a press:
Plan 9 has almost no buttons, and Tk does, so glenda shows a held button
as Plan 9 shows a menu's choice, which is the nearest thing Plan 9 has.

## What was changed

**The toolkit** (`libtk`). Hover, press, selection, check mark, caret,
scroll bar and frame each take their own role; a toggle that is on is
a selection; a button held down is a press; Tk menus take the theme's
menu colours (a menu's environment, `TkEnv.menu`), so a Tk menu looks
as a libdraw one does; a window's frame is `windowborderdim` until the
window manager says it has the keyboard, as rio's.

**Programs.** Each that drew one role's text on another role's ground:
the two menu libraries (`menu.b` drew every item but the highlighted
one in `menudim`; `menuhit.b`'s highlighted text is now the theme's);
wm/shell, wm/sh (the two shells were coloured differently; both are
the editor's colours now), wm/sam, wm/editor, wm/ftree, wm/settings,
wm/logon and Matrix's process list (their own `-selectbackground`
accent); Lucifer's tabs on red, yellow and accent, the progress bar's
figure where it is over the fill, Send and the microphone; the
dialpad's call key; Xenith's colours for a theme with no `xenith-*`
keys; Mermaid's labels on its fills; Matrix's line plot (fixed cyan,
green and amber, 1.6:1 on a light theme: now the theme's chart
colours); wm/memory, wm/tetris and wm/bounce (white or black whatever
the theme); wm/wm's desktop; wmclient's frame.

**Theme files.** Both readers read the whole file (they read 4K, and
glenda and xenith were within 40 and 250 bytes of losing their last
keys). Every theme was held to WCAG 2: text on each ground it is drawn
on at 4.5:1, marks at 3:1.

| Theme | Was under | Changed |
|---|---|---|
| glenda | label, yellow, line numbers as text; the menu's inverted text 4.1:1; a chart colour 2.7:1; and all of the above | rewritten from Plan 9's practice (header of the file); `menuhilit` 448844 a step darker (427F42) so its pale text reads, the scroll trough a shade darker for its thumb |
| brimstone | dim, label, red, line numbers, a diagram's secondary text, the scroll thumb | lighter greys and red; the built-in fallbacks now agree with the file |
| halo | dim, label, yellow, green on the tab bar, line numbers, a chart colour, the scroll thumb | darker |
| xenith | label (a line colour used for headings), the scroll thumb | its own selection everywhere: Tk had selected in the lavender accent, Xenith in L* 37 with bright text |

Left as they were, deliberately: wm/clock (Plan 9's clock, in Plan 9's
colours, whatever the theme); `scene.b`'s affiliation colours (the
convention friend, hostile and neutral are known by); the subtle lines
between zones in Brimstone and Halo (decoration, not controls); and
`menudim`, which now marks only what cannot be chosen (WCAG exempts it).

## Tests

`tests/theme_roles_test.b`: every shipped theme's pairs (ShippedContrast),
glenda's Plan 9 behaviour (GlendaPlan9), derivation for an old theme
(Derived), a theme past 4K (LongTheme), Tk against lucitheme for every
theme (TkAgrees). `tests/lucitheme_test.b` pins the rest; the
`wm_theme_test.sh` and `osk_theme_test.sh` host tests switch through
every theme by pixel.
