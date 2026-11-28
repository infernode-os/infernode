# Upstream fixes lost in the 2026 migration: emu, libraries, apps, data

Commit `e3914b1c7` ("feat: Complete Infernode migration", 2026-01-21) copied
an older Inferno tree over the MIT inferno-os fork. This report covers
what it reverted outside `appl/cmd`, `appl/lib`, `module/` and `man/`
(those are on branch `claude/youthful-gauss-awd23h`).

## Method

- The 378 files the migration modified, less the four directories above and
  `dis/`, `fonts/`: 197 files. Plus 199 files the migration deleted and
  InferNode later re-added (`os/port`, `os/ip`, `libtk`, `libkern`,
  `appl/wm`, ...).
- For each file, every upstream commit before the migration that changed it
  was taken as a patch and tried, with no fuzz, forward and in reverse
  against the migrated file and against HEAD. If it applies only forward,
  the change is missing. Where neither applies, the lines it added and
  removed were counted in the file. Each change that was missing was then
  read by hand.
- Of the 199 re-added files, 127 were imported byte for byte from
  upstream's last version (`e3914b1c7^`), so they lost nothing. The other
  72 were changed on import. Every upstream change to them is present at
  HEAD, or InferNode made it another way (`os/port/exportfs.c`'s stat size,
  `devmnt.c`'s freetag order, `ethermii.c`'s messages, `wm/memory.b`'s
  sizes).
- The migration did not modify `libinterp`, `limbo`, `utils/mk`, `emu/port`
  or `libkeyring`'s sources. `libsec` and `libmp` were flattened from
  `port/` by renames with identical contents. Nothing was lost there.

## Restored (small, clearly right, file unedited since the migration)

Restored in order of consequence. Built with `./build-linux-amd64.sh
headless`, and the tests below pass under `-c0` and `-c1`.

| File | Upstream | What was lost | Check |
|---|---|---|---|
| `locale/CET`, `EET`, `NZ`, `Australia_West` | `60151cc54` 2008-10-04, `5f8bbe5ba` 2008-10-23 | Daylight-saving tables as they were in 2006. CET ended summer time in late September (the EU has ended it in late October since 1996), so for one month a year every CET machine showed the wrong hour. NZ used the pre-2007 rules. | `date 1791633600` (10 Oct 2026, 12:00 UTC) under CET: 13:00 before, 14:00 after. Under NZ, 25 Mar 2026: NZST before, NZDT after. Note: upstream's EET table itself ends in 2025. |
| `lib9/cleanname.c` | `7ded4a527` 2013-06-06 (sync with Plan 9) | When cleaning erases a leading `./` or `..` and leaves a name beginning `#`, Plan 9 puts `./` back so that the name does not become a device name: `a/../#e/x` must not turn into `#e/x`. The emulator's `cleanname` (it makes chan names, `emu/port/chan.c`) had lost this. The native kernel's `libkern/cleanname.c` has it. | Host check: `a/../#e/x` → `./#e/x`, `#U/x` unchanged. Namespace tests pass. |
| `libmath/blas.c` | `2fd8fca57` 2017-02-13 | `Math->norm2` returned the sum of squares. math-linalg(2) says it is `sqrt(dot(x,x))`. Written as `__ieee754_sqrt`, as `Math_sqrt` calls it: no `lib9.h` here declares `sqrt`, and the build makes an implicit declaration an error. | New `Norm2Asin` in `tests/math_edge_test.b`: `norm2(3,4)` is 5. |
| `libmath/fdlibm/e_asin.c` | `11c0927f1` 2015-10-07 | A stray `else` left `t` unset on one path of `asin` for \|x\| < 2^-27. The path returns first in practice, but the code reads an uninitialised variable. | `sin(asin(x))` for -0.45 to 0.45, and `asin(1e-10)`. |
| `emu/mkfile` | `6e425a9de` 2006-12-23 | `(cd $SYSTARG; mk ...) \|\| exit 1`: without it, a failed platform build in the sh rule does not fail the top-level mk. | Builds. |
| `libmp/NOTICE`, `libsec/NOTICE` | `48f275535` 2021-03-23 | These still said "Lucent Public License, Version 1.02". Upstream changed them to "© 2021 Plan 9 Foundation" with no separate licence, because Plan 9 was relicensed under MIT. The tree's own `NOTICE` says InferNode is all MIT. (Upstream's "Copyight" typo is corrected.) | — |
| `appl/acme/ecmd.b` | `1fd509ec7` 2023-10-24 | A leftover debug line made `Edit u` print `seq N` for each undo. | Builds. |
| `doc/dis.ms` | `b1f3c80ad` 2016-03-16 | `ind*` stores the element's address, not its value. Runes are 21 bits, not 16. | — |
| `doc/limbo/mkfile` | `efbaac87e` 2011-12-30 | `dpost` in place of `lp -d stdout`. | — |
| `lib/units` | `aae3b284b` 2023-11-02 | `romanmile`. | — |

## Restored after review (files edited since the migration)

| File | Upstream | What | Check |
|---|---|---|---|
| `libdraw/font.c` | `318abb09c` 2023-11-02 | `fontresize` with `wid == 0` made an empty cache image, and the next draw crashed. The fix sets `wid = 1`, as Plan 9 has it. | `draw_edge_test`, `subfont_free_test.sh` |
| `appl/svc/auth.sh` (and its installed copy `dis/svc/auth`) | `463f3a975` 2007-02-13 | With no signer key or no keys file it used `exit`, which in sh takes no status, so `svc/auth` succeeded. Now it uses `raise`. | Run with an empty `/keydb`, its status was `[]` before and is `[nosignerkey]` now. `auth_services_test.sh` passes. |
| `doc/limbo/limbo.ms` | `e45fa0eb0` 2015-10-31, `efbaac87e` 2011-12-30, `457abe954` 2008-06-23 | `cyclic` documented as obsolete, and the restriction on self-referential adts dropped. Raw backquoted strings documented. The typo "much match" fixed (and upstream's own "indireclty"). | — |
| `appl/wm/wm.b` | `a6011949b` 2007-07-14 | A window dragged by its frame, or by Move, stays where it can be taken again: its top is on the screen and no lower than 10 pixels above the bottom, and at least 10 pixels of it are on the screen across. Written again for HEAD's `dragwin` as `onscreen()`, and applied to the final position as well as the one drawn during the drag, so the reshape lands where the window was shown. | New steps in `tests/host/wm_test.sh` drag past each edge. Against the old wm.b the first drag left the title bar at y = -199, out of reach. `wm_cursor`, `wm_ghost`, `wm_shell`, `wm_theme`, `wm_size` and `lucifer_cursor` tests pass. |

## Superseded: HEAD has the fix another way

- `libdraw/buildfont.c` `ddf161d27` (subfont ranges up to 21 bits): HEAD checks `> Runemax`.
- `libmath/dtoa.c` `68c71d4ca`, `a4b7039a5`: InferNode rewrote the word access for LP64 (`5d7fa63e9`, `37876db9d`, `f29b3a2e9`).
- `emu/Linux/os.c`, `emu/Linux/mkfile`, `emu/Linux/emu` (clone, then semaphores, then kproc-pthreads, `-lrt`): HEAD uses `kproc-pthreads.c`, as upstream ended up. `devds` (`5be4ead0a`) names a file that upstream never had.
- `emu/Nt/*` (Rune16 conversions `3df564da9`, `d6154a09c`, `88a2ef21a`, `89dfe4bea`; the snarf, bufsize and wheel fixes in `win.c`; `nofence`): InferNode's Windows port has its own `widen`/`narrowen` and 21-bit runes. It builds `no_win.c` (SDL3), not `win.c`.
- `appl/acme/*` (Home/End, PgUp/PgDn, ^A/^E, Kscrollup/down): HEAD handles these keys through `Keyboard->` (`e4a0499e7`, `38a48b674`).
- `appl/svc/httpd/httpd.b` (`269c16047` directory-listing links, `35f503c64`): httpd has been rewritten. Listings use escaped relative links (`httpd_test.sh`).
- `appl/wm/view.b` `1a230c490` (RGB24 for true-colour images): imageremap keeps an image's colours on deep displays (`fee90358b`, `41a4b2ee3`).
- `appl/charon/mkfile` `48c0156fb` (don't force the JIT on `img.dis`): the special rule is gone.
- `appl/svc/webget/http.b` (noproxy): present.
- `lib/proto/inferno`, `lib/emptydirs`: InferNode maintains these itself (`5bcb4df5e`).
- `os/port/*`, `os/ip/*`, `libtk/*`, `libinterp/tk.c`, `include/tk.h`, `appl/wm/man.b`, `appl/wm/memory.b` (re-added): every upstream change is present.

## Deliberately different (no action)

- `appl/grid/*`, `appl/svc/webget/*` conversions to the Dial module (`170ff9d45`, `fbc1184c0`): the same decision as for `appl/cmd`.
- `appl/math/parts.b`, `mersenne.b` "use IPints not Keyring" (`3b2b7dcde`): InferNode's Keyring still exports `IPint`, and they build against it.
- `README.md`, `NOTICE`, `.gitignore`, `include/version.h`: InferNode's own.

## Not worth restoring

- 386, SPARC, MIPS, PowerPC and the BSD/Solaris/Irix/Unixware/Plan 9 hosted ports (`emu/{FreeBSD,NetBSD,OpenBSD,DragonFly,Solaris,Irix,Unixware,Plan9}`, `*/386/include`, `lib9/getcallerpc-*-386`, `libmath/FPcontrol-*`, `makemk.sh -m32`, fpuctl moving to lib9): platforms InferNode does not build.
- `lib9` "not reached" `return 0` removals (`4336bb141`, `ab545a4ce`): cosmetic.
- The rest of the Plan 9 sync `7ded4a527`: `charstod` via `strtod`, a longer `pow10` table, and `tokenize`'s `gettokens`. Nothing in the emulator calls `charstod` or `gettokens`. `runestrchr.c` and `runetype.c` were deleted by the migration, and nothing hosted uses them (the native kernel has its own in libkern).
- `libmath/mkfile` `cd03a2dc3` (drop `s_isnan`, which duplicates `lib9/isnan-posix.c`) and `lib9/mkfile` `5fa9f9468` (`strtoull`): build-list changes with no failure behind them today.
