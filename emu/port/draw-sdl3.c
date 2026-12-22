/*
 * SDL3 GUI Backend for InferNode
 *
 * This module provides cross-platform GUI via SDL3.
 * It is completely self-contained and can be removed
 * without impacting InferNode core.
 *
 * Platforms: macOS (Metal), Linux (Vulkan/OpenGL), Windows (D3D12)
 *
 * Function signatures match stubs-headless.c for drop-in replacement.
 *
 * RENDERING ARCHITECTURE (Performance Critical)
 * =============================================
 *
 * InferNode's draw system calls flushmemscreen() frequently during rendering
 * (100-1000+ times per frame for text-heavy operations like directory
 * listings or text selection). The naive implementation would call
 * SDL_UpdateTexture() and SDL_RenderPresent() on each flush, but on macOS
 * this requires dispatch_sync() to the main thread for each call, creating
 * massive synchronization overhead (multi-second delays for simple operations).
 *
 * Solution: Batched Dirty Rectangle Accumulation
 *
 *   1. flushmemscreen() does NO synchronization - it only accumulates
 *      dirty rectangles into a bounding box (O(1), ~10 nanoseconds)
 *
 *   2. sdl3_mainloop() runs on the main thread at ~60Hz and performs:
 *      - Single SDL_UpdateTexture() with the accumulated dirty region
 *      - Single SDL_RenderPresent() per frame
 *
 * This reduces cross-thread synchronization from 1000s of dispatch_sync()
 * calls per frame to zero, while maintaining correct rendering.
 *
 * The tradeoff is ~16ms maximum latency from draw to display, which is
 * imperceptible and far better than the previous multi-second delays.
 */

#include "dat.h"
#include "fns.h"
#include "error.h"
#include "keyboard.h"
#include <draw.h>
#include <memdraw.h>
#include <cursor.h>

#include <SDL3/SDL.h>

#ifdef __APPLE__
#include <dispatch/dispatch.h>
#include <pthread.h>
#include <TargetConditionals.h>
/*
 * CFRunLoopRunInMode, declared by hand: every CoreFoundation header
 * path (CFRunLoop.h → CFBase.h) drags in MacTypes.h, whose Point and
 * Rect definitions collide with Inferno's draw.h types included above.
 * The CFRunLoop ABI has been stable since 10.0; declare exactly what
 * the mainloop drain needs.  (deveia.c can use real CF headers only
 * because it never includes draw.h.)
 */
typedef const struct __CFString *CFStringRef;
extern CFStringRef kCFRunLoopDefaultMode;
extern int CFRunLoopRunInMode(CFStringRef mode, double seconds, unsigned char returnAfterSourceHandled);
#endif

/*
 * Touch platforms with an on-screen keyboard (iOS, Android). On these the
 * keyboard must be requested explicitly (setsoftkbd) so it appears only on
 * text-field focus. On desktop there is no soft keyboard and text input is
 * simply left enabled, so typing (SDL_EVENT_TEXT_INPUT) always works.
 */
#ifndef MOBILE_TOUCH	/* -DMOBILE_TOUCH=1 tries the touch path on a desktop */
#if (defined(__APPLE__) && TARGET_OS_IOS) || defined(__ANDROID__)
#define MOBILE_TOUCH 1
#else
#define MOBILE_TOUCH 0
#endif
#endif

/* External keyboard queue (from devcons.c) */
extern Queue *gkbdq;

/* SDL3 state - private to this module */
static SDL_Window *sdl_window = NULL;
static SDL_Renderer *sdl_renderer = NULL;
static SDL_Texture *sdl_texture = NULL;
static int sdl_width = 0;
static int sdl_height = 0;
/* Byte stride of a screen_data row. NOT sdl_width*4: Inferno's memimage
 * pads each scan line up to a whole number of ulong words (wordsperline),
 * so for an odd pixel width (e.g. iPhone 15 at 3x = 1179px) the real
 * stride is sdl_width*4 + 4. Using sdl_width*4 as the texture-upload pitch
 * then drifts every row by a pixel — the diagonal shear seen on iOS. On
 * even widths (macOS/Linux Retina 2x) this equals sdl_width*4, so it's a
 * no-op there. */
static int sdl_stride = 0;
static int sdl_running = 0;
static int sdl_initialized = 0;  /* Flag: SDL already initialized on main thread */

/* Mouse state */
static void clip_init(void);	/* the clipboard, on the main thread: see apply_clip */
static int mouse_x = 0;
static int mouse_y = 0;
static int mouse_buttons = 0;

/*
 * Event-based button state tracking.
 *
 * SDL_GetMouseState() returns the instantaneous button state at the time
 * of the call, NOT the state at the time a queued event was generated.
 * When a fast click produces both BUTTON_DOWN and BUTTON_UP events before
 * the event loop runs, SDL_GetMouseState() during BUTTON_DOWN processing
 * already shows the button released — the click is silently lost.
 *
 * This variable tracks button state from events: BUTTON_DOWN sets bits,
 * BUTTON_UP clears them, mirroring how the X11 backend (win-x11a.c)
 * derives state from the event structure.
 */
static Uint32 sdl_button_state = 0;

/* HiDPI state — pixel-per-logical-point ratio used to map SDL event
 * coordinates (logical) to pixel-space coordinates the renderer/
 * window_to_texture_coords logic operates in.
 *
 * Earlier this was SDL_GetWindowDisplayScale (the *display density*
 * factor, e.g. 2.8125 on a 388 dpi Android phone). On platforms where
 * SDL3 reports event coordinates already in pixels (Android in
 * particular), using density-as-multiplier produced nonsense: a tap
 * at 540×711 logical was converted to 1520×2000 pixels, far outside
 * the 1080×2116 canvas, and every touch landed in or past the right/
 * bottom edge.
 *
 * Compute it as the actual GetWindowSizeInPixels / GetWindowSize
 * ratio in init_hidpi and on every WINDOW_PIXEL_SIZE_CHANGED:
 *   - Android logical == pixels → 1.0 (no multiplier needed)
 *   - Linux 150% HiDPI: 1.5
 *   - macOS Retina: 2.0
 * Universal correctness, no platform branches.
 */
static float display_scale = 1.0f;

/*
 * How much larger than at 1x a program that sizes itself (Xenith)
 * should draw: published as $displayscale under INFERNODE_HIDPI. Not
 * display_scale: on X11 (and Windows) the window is in pixels already,
 * so display_scale is 1 however dense the display, and the desktop's
 * scale (Xft.dpi, GDK_SCALE, the Windows scale setting) is SDL's
 * content scale. SDL_GetWindowDisplayScale is the two multiplied, so
 * 2 on a Retina Mac, on Wayland at 200% and on X11 at 192 dpi alike.
 */
static float ui_scale = 1.0f;

/* Shutdown request flag - can be set from any thread */
static volatile int sdl_quit_requested = 0;

/*
 * Touch / multi-finger gesture state.  INFR-121.
 *
 * Touchscreen SDL_VIDEO platforms (Android, iOS) send SDL_EVENT_FINGER_*
 * for every touch and ALSO synthesise SDL_EVENT_MOUSE_* for the first
 * finger by default — single-finger touches keep working as clicks/drags
 * through the existing mouse path unchanged.  Here we track the active
 * finger set and turn TWO-FINGER drags into scroll-wheel events, the
 * conventional mobile gesture for "scroll content".  Lands once in
 * shared code, benefits iOS + Android + (any touch-capable) desktop.
 *
 *   one finger:   existing mouse semantics (select, drag)
 *   two fingers:  swipe → wheel ticks (buttons 8/16/32/64)
 *
 * Multi-finger gesture starts when finger #2 lands; ends when finger
 * count drops below 2.  While in gesture, mouse motion is suppressed
 * (SDL keeps synthesising mouse motion from the first finger even
 * while the second is down, which would otherwise fight the scroll).
 */
#define TOUCH_MAX_FINGERS	10
/* 50 physical pixels ≈ a finger's width swipe per wheel tick.  On a 450dpi
 * screen that's ~3mm — flick-sensitive without being twitchy.  Each
 * mousetrack(8/16) call is one wheel tick (3-5 lines in most wm apps),
 * so a 500px swipe ≈ 10 ticks ≈ half a screen.  Tune if needed. */
#define TOUCH_SCROLL_TICK_PX	50.0f
struct touch_finger {
	SDL_FingerID	id;
	float		last_x;	/* physical pixels (matches mouse path's space) */
	float		last_y;
};
static struct touch_finger touch_fingers[TOUCH_MAX_FINGERS];

/*
 * The gestures are for a touchscreen, whose fingers are on the screen.
 * A Mac trackpad also reports its fingers (an indirect device): taken
 * as gestures, a two-finger scroll arrived twice, as the trackpad's own
 * wheel events and as ticks made from its fingers, and a finger resting
 * on the pad pressed button 3 as a long-press. Its wheel events and
 * clicks already say what it means; its fingers are left alone.
 */
static int
touchscreen(SDL_TouchID id)
{
	return SDL_GetTouchDeviceType(id) == SDL_TOUCH_DEVICE_DIRECT;
}
static int touch_finger_count = 0;
static float touch_scroll_accum_x = 0.0f;
static float touch_scroll_accum_y = 0.0f;
static int touch_in_multi_gesture = 0;

/*
 * A two-finger tap is button 2 (a click), which a touch screen had no
 * way to give: both fingers down and up within Tap2ms, moving no more
 * than a long press's slop, no third finger.  Tap2ms is generous: a
 * gesture AssistiveTouch replays for a mouse's button is held as it was
 * recorded (three quarters of a second, measured on an iPhone).  The first finger's touch
 * has already gone out as a button-1 click by then (SDL's mouse events
 * come from it); button 2 is clicked between the two fingers, where a
 * replayed gesture is centred on AssistiveTouch's pointer (at the first
 * finger it missed what the pointer was on).  AssistiveTouch can map
 * a mouse's middle button to this gesture on an iPhone, which gives an
 * app no mouse of its own.
 */
enum { Tap2ms = 1500 };
static int tap2_armed;
static Uint64 tap2_t0;
static float tap2_travel;
static float tap2_x, tap2_y;	/* between the two fingers, window pixels */
/*
 * Two fingers held still past LONGPRESS_MS press button 2 and hold it
 * while they stay, as one finger's long press holds button 3: a menu on
 * button 2 stays up, the fingers slide the pointer through it (between
 * them), and lifting them chooses.  Quicker, they are the click above.
 */
static int tap2_held;

/*
 * Alt (Option on macOS) tapped alone is the compose key: its release sends
 * Latin, and devcons composes the next keys (latin1.h).  Only alone: on
 * macOS Option is how Option-Shift-hyphen types an em dash, and Option-click
 * is button 2, and a release after those used to leave compose armed, so the
 * next keys were taken for a sequence (a space then a space became U+2423).
 * Set when Alt goes down; cleared by any other key, text or button meanwhile.
 */
static int alt_alone = 0;

/*
 * Long-press → context-menu (button-3) synthesis. INFR-163/160/162.
 *
 * A touchscreen produces no button-2/3, so the Plan 9 context menus across
 * the wm apps (and lucipres) are otherwise unreachable. A single finger held
 * roughly still past LONGPRESS_MS is promoted to a button-3 press at the
 * touch point: we drop the synthesised left button (so it isn't read as a
 * click/drag) and raise the right button, held until the finger lifts —
 * exactly the Plan 9 hold-to-show / release-to-select menu interaction.
 * Moving past the slop (a drag), a second finger (scroll), or an early lift
 * (a tap) all cancel it, leaving normal single-finger mouse semantics.
 * Shared path → fixes iOS and Android at once; button-3 is the standard
 * context-menu button, so wm.b's old button-2 menu is migrated to match.
 */
#define LONGPRESS_MS		500
#define LONGPRESS_SLOP_PX	16.0f
static int touch_lp_armed = 0;		/* a single-finger press may become a long-press */
static int touch_lp_fired = 0;		/* button-3 has been synthesised, awaiting lift */
static Uint64 touch_lp_down_ms = 0;	/* when the finger landed */
static float touch_lp_x0 = 0.0f;	/* landing point (physical px) for slop test */
static float touch_lp_y0 = 0.0f;

/*
 * Dirty rectangle accumulator for batched updates.
 *
 * CRITICAL PERFORMANCE FIX:
 * Previously, flushmemscreen() called dispatch_sync() for every tiny
 * texture update (100s of times per frame for text rendering), causing
 * massive synchronization overhead. Now flushmemscreen() just accumulates
 * dirty rectangles, and the main loop does a single upload per frame.
 *
 * The box is shared by two threads, InferNode's writer and the main
 * loop's reader, so it is held under dirty_lock (a spinlock: a few
 * instructions either side). Without it a rectangle added while the
 * main loop read and cleared the box was lost, and that part of the
 * screen never reached the window: text half drawn after a Font switch,
 * far likelier at 2x, where each upload is four times the size.
 */
static SDL_SpinLock dirty_lock = 0;
static volatile int dirty_pending = 0;
static int dirty_min_x = 0, dirty_min_y = 0;
static int dirty_max_x = 0, dirty_max_y = 0;

/* Screen data pointer (set by attachscreen) */
static uchar *screen_data = NULL;

/*
 * Cross-thread window creation dispatch (non-Apple platforms).
 *
 * On Windows (and potentially Linux), SDL3 window/renderer creation
 * must happen on the main thread (the one that called SDL_Init).
 * The worker thread (running emuinit/wm) signals the main thread
 * to create the window, then waits for completion.
 */
#ifndef __APPLE__
static volatile int create_window_requested = 0;
static volatile int create_window_done = 0;
static volatile int create_window_result = 0;
#endif

/*
 * Destination rectangle for rendering texture to window.
 * Used to maintain aspect ratio and center content when
 * window size differs from texture size (e.g., full-screen).
 */
static SDL_FRect dest_rect = {0, 0, 0, 0};
/*
 * The part of the screen texture shown, and so the size of the screen
 * programs see (/dev/wmsize). On desktop the Inferno screen is as large
 * as the largest display, and the window shows its own size of it, top
 * left, one to one: a resize changes what is shown and is posted to
 * /dev/wmsize, and programs lay themselves out to it (Acme-SAC's design;
 * Xenith and Lucifer read it). Nothing is scaled, and there are no
 * margins. The touch platforms do the same with the safe area: the
 * buffer is square, as long as the display's longer side, so the screen
 * fits it upright or on its side, and the part shown is the safe area.
 * A rotation, or an iPad's Split View or Slide Over, changes the safe
 * area: the new one is shown and posted to /dev/wmsize, as a desktop
 * window's resize is.
 */
static SDL_FRect src_rect = {0, 0, 0, 0};
static int window_width = 0;
static int window_height = 0;
/* Safe-area rect in physical pixels: the part of the window not covered by
 * the iOS status bar / Dynamic Island / home indicator. The Inferno screen
 * is sized to this and presented here, so the UI isn't occluded. On desktop
 * SDL_GetWindowSafeArea returns the whole window, so this equals the full
 * window and the behaviour is unchanged. */
static int safe_x = 0, safe_y = 0, safe_w = 0, safe_h = 0;

/*
 * Calculate destination rectangle for centered, aspect-ratio-preserving render.
 * This prevents stretching/distortion when window and texture sizes differ.
 */
static void
calc_dest_rect(void)
{
	int aw = safe_w, ah = safe_h, ax = safe_x, ay = safe_y;

#if !MOBILE_TOUCH
	{
		int vw = window_width < sdl_width ? window_width : sdl_width;
		int vh = window_height < sdl_height ? window_height : sdl_height;
		src_rect.x = 0;
		src_rect.y = 0;
		src_rect.w = (float)(vw > 0 ? vw : sdl_width);
		src_rect.h = (float)(vh > 0 ? vh : sdl_height);
		dest_rect = src_rect;
		return;
	}
#endif
	/* The safe area (the whole window if it is not known yet), shown
	 * one to one from the screen's top left, in the safe area's place. */
	if (aw <= 0 || ah <= 0) {
		aw = window_width; ah = window_height; ax = 0; ay = 0;
	}
	if (aw <= 0 || aw > sdl_width)
		aw = sdl_width;
	if (ah <= 0 || ah > sdl_height)
		ah = sdl_height;
	src_rect.x = 0;
	src_rect.y = 0;
	src_rect.w = (float)aw;
	src_rect.h = (float)ah;
	dest_rect.x = (float)ax;
	dest_rect.y = (float)ay;
	dest_rect.w = (float)aw;
	dest_rect.h = (float)ah;
}

/*
 * Transform window mouse coordinates to texture coordinates.
 * Accounts for letterboxing offset and scaling.
 */
static void
window_to_texture_coords(float win_x, float win_y, int *tex_x, int *tex_y)
{
	float rel_x, rel_y;
	int x, y;

	if (dest_rect.w <= 0 || dest_rect.h <= 0) {
		/* Fallback - direct mapping */
		*tex_x = (int)win_x;
		*tex_y = (int)win_y;
		return;
	}

	/* Subtract letterbox offset to get position relative to rendered texture */
	rel_x = win_x - dest_rect.x;
	rel_y = win_y - dest_rect.y;

	/* Scale from rendered size to the shown part of the texture */
	x = (int)(src_rect.x + rel_x * src_rect.w / dest_rect.w);
	y = (int)(src_rect.y + rel_y * src_rect.h / dest_rect.h);

	/* Clamp to the part shown (a touch in the iOS status bar lands on
	 * the screen's edge, not in the part of the buffer not shown) */
	if (x < 0) x = 0;
	if (y < 0) y = 0;
	if (x >= (int)src_rect.w) x = (int)src_rect.w - 1;
	if (y >= (int)src_rect.h) y = (int)src_rect.h - 1;

	*tex_x = x;
	*tex_y = y;
}

/*
 * Read physical pixel dimensions and display scale after window creation.
 * Updates sdl_width/sdl_height to physical pixels for crisp HiDPI rendering.
 * Must be called after sdl_window is created and before texture creation.
 */

/*
 * Desktop: the Inferno screen's size, in the window's pixels: the
 * largest display's, so the window can grow to any display without
 * margins, and at least the window's own.
 */
static void
screenmax(int *w, int *h)
{
	SDL_DisplayID *ids;
	SDL_Rect b;
	int i, n, mw, mh;

	mw = window_width;
	mh = window_height;
	ids = SDL_GetDisplays(&n);
	if (ids != NULL) {
		for (i = 0; i < n; i++)
			if (SDL_GetDisplayBounds(ids[i], &b)) {
				if ((int)(b.w * display_scale) > mw)
					mw = (int)(b.w * display_scale);
				if ((int)(b.h * display_scale) > mh)
					mh = (int)(b.h * display_scale);
			}
		SDL_free(ids);
	}
	*w = mw;
	*h = mh;
}

/*
 * Desktop: the screen programs see is the part the window shows. The
 * buffer behind it is as large as the largest display, so the screen
 * image only changes its rectangle: wmszproc, a kernel process (it
 * takes the draw lock, which the SDL thread cannot), sets it, then tells
 * programs through /dev/wmsize (devwmsz.c) so those that read it (Xenith,
 * Lucifer) lay themselves out to it. Programs that do not read it keep
 * the layout they made for the window they started in.
 */
extern void wmtrack(int, int, int, int);
extern Memimage *screenimage;	/* devdraw.c */
extern void drawqlock(void);
extern void drawqunlock(void);

static Rendez wmszr;
static volatile int wmsz_w, wmsz_h, wmsz_pending;

static int
wmszready(void *a)
{
	USED(a);
	return wmsz_pending;
}

static void
wmszproc(void *a)
{
	int w, h;

	USED(a);
	for (;;) {
		Sleep(&wmszr, wmszready, nil);
		w = wmsz_w;
		h = wmsz_h;
		wmsz_pending = 0;
		drawqlock();
		if (screenimage != nil) {
			screenimage->r = Rect(0, 0, w, h);
			screenimage->clipr = screenimage->r;
		}
		drawqunlock();
		wmtrack(0, w, h, 0);
	}
}

/* called from the SDL thread: record the size and wake wmszproc */
static void
postwmsize(void)
{
	if (src_rect.w > 0 && src_rect.h > 0) {
		wmsz_w = (int)src_rect.w;
		wmsz_h = (int)src_rect.h;
		wmsz_pending = 1;
		Wakeup(&wmszr);
	}
}

/*
 * Whether the screen has the display's own pixels. iOS always does:
 * without it the screen is ~393px, not ~1179px, and the mobile boot
 * binds fonts large to suit. On the desktop it is asked for, by
 * INFERNODE_HIDPI in the host environment, by programs that size
 * their own chrome from $displayscale (Xenith, started by tools/xen);
 * the rest of the desktop still draws at 1x, and with the display's
 * pixels would come out half size on a Retina screen, so it is not
 * the default there.
 */
/*
 * The window's title is the app's name: InferNode, or what the
 * launcher gave as SDL_APP_NAME, which overrides the name set in
 * sdl3_preinit (Xenith's launchers set it to Xenith).
 */
static const char*
wintitle(void)
{
	const char *t;

	t = SDL_GetAppMetadataProperty(SDL_PROP_APP_METADATA_NAME_STRING);
	return t != nil && *t != 0 ? t : "InferNode";
}

static int
hidpiwanted(void)
{
#if defined(__APPLE__) && TARGET_OS_IOS
	return 1;
#else
	char *e;

	e = getenv("INFERNODE_HIDPI");
	return e != nil && *e != 0 && strcmp(e, "0") != 0;
#endif
}

static SDL_WindowFlags
hidpiflag(void)
{
	return hidpiwanted() ? SDL_WINDOW_HIGH_PIXEL_DENSITY : 0;
}

/*
 * Safe area (logical points) -> physical pixels. On iOS this excludes
 * the status bar / Dynamic Island / home indicator, and changes when the
 * device is turned or an iPad's window is resized; on desktop it is the
 * whole window. The screen programs see is the safe area, so the UI is
 * not drawn under those system regions.
 */
static void
read_safe_area(void)
{
	SDL_Rect safe;

	if (SDL_GetWindowSafeArea(sdl_window, &safe) && safe.w > 0 && safe.h > 0) {
		safe_x = (int)(safe.x * display_scale);
		safe_y = (int)(safe.y * display_scale);
		safe_w = (int)(safe.w * display_scale);
		safe_h = (int)(safe.h * display_scale);
	} else {
		safe_x = 0; safe_y = 0; safe_w = window_width; safe_h = window_height;
	}
}

static void
init_hidpi(void)
{
	int win_w, win_h, pix_w, pix_h;

	SDL_GetWindowSize(sdl_window, &win_w, &win_h);
	SDL_GetWindowSizeInPixels(sdl_window, &pix_w, &pix_h);

	/* See the display_scale comment for why this is the right
	 * definition (it's the pixels-per-logical-point ratio, not the
	 * display density). */
	if (win_w > 0)
		display_scale = (float)pix_w / (float)win_w;
	else
		display_scale = 1.0f;
	ui_scale = SDL_GetWindowDisplayScale(sdl_window);
	if (ui_scale < display_scale)
		ui_scale = display_scale;

	window_width = pix_w;
	window_height = pix_h;
	read_safe_area();

#if MOBILE_TOUCH
	/* Square, as long as the longest side of the display or the window:
	 * the screen fits it however the device is turned (see src_rect). */
	{
		int mw, mh, m;

		screenmax(&mw, &mh);
		m = mw > mh ? mw : mh;
		sdl_width = m;
		sdl_height = m;
	}
#else
	screenmax(&sdl_width, &sdl_height);
#endif
	calc_dest_rect();
	postwmsize();
}

/*
 * The system's keyboard (iOS's, Android's) is never shown: InferNode
 * types with a keyboard of its own (wm/osk), and the system's covered the
 * screen, slid the view and fought the GUI for focus.  Three locks:
 *
 *  - SDL_HINT_ENABLE_SCREEN_KEYBOARD "0", before SDL_Init (sdl3_preinit):
 *    SDL never asks for it, whoever starts text input (on Android that
 *    is the whole of it: its keyboard is shown only when asked for).
 *  - Text input is started only while SDL knows of a hardware keyboard,
 *    whose keys it turns into text (apply_softkbd); stopped the moment
 *    the last one goes (SDL_EVENT_KEYBOARD_REMOVED).  On iOS starting it
 *    makes SDL's text field the first responder, and UIKit shows its
 *    keyboard for a first responder with no hardware keyboard attached.
 *  - On iOS that field's input view is an empty one
 *    (emu/iOS/nokeyboard.m, ios_nosystemkeyboard), so UIKit has no
 *    keyboard to show even then, and the hardware keyboard still types.
 *
 * Without text input, a hardware keyboard SDL does not know of (Android
 * reports none) still types: handle_key_down takes its printable keys.
 * The GUI's requests for the system's keyboard ("kbd on", "kbd rect" on
 * /dev/consctl: setsoftkbd, setsoftkbd_rect) are accepted and do
 * nothing; softkbd(2) asks wm/osk instead.
 */
#if defined(__APPLE__) && TARGET_OS_IOS
extern void	ios_nosystemkeyboard(SDL_Window*);
#define nosystemkeyboard()	ios_nosystemkeyboard(sdl_window)
#else
#define nosystemkeyboard()
#endif

#if MOBILE_TOUCH
static int softkbd_applied = 0;		/* text input started (main thread) */
#endif

void
setsoftkbd(int on)
{
	USED(on);
}

void
setsoftkbd_rect(int x, int y, int w, int h)
{
	USED(x); USED(y); USED(w); USED(h);
}

/*
 * Text input on while a hardware keyboard is attached, off while none
 * is.  MUST be called on the main (SDL/UIKit) thread -- sdl3_mainloop
 * calls it each iteration, and as a keyboard comes or goes.
 */
static void
apply_softkbd(void)
{
#if MOBILE_TOUCH
	int want;

	if (!sdl_window)
		return;
	want = SDL_HasKeyboard();
	if (want == softkbd_applied)
		return;
	softkbd_applied = want;
	if (want) {
		nosystemkeyboard();
		SDL_StartTextInput(sdl_window);
		nosystemkeyboard();
	} else
		SDL_StopTextInput(sdl_window);
#endif
}

/*
 * Create SDL renderer and streaming texture for the window.
 * Must be called on the main thread (Cocoa/Windows requirement)
 * and after init_hidpi() so sdl_width/sdl_height are physical pixels.
 * Returns 1 on success, 0 on failure.  Sets sdl_renderer and sdl_texture.
 */
static int
create_renderer_and_texture(void)
{
	sdl_renderer = SDL_CreateRenderer(sdl_window, NULL);
	if (!sdl_renderer) {
		/*
		 * Default renderer selection can fail where no GPU surface is
		 * available — notably under the offscreen/dummy video drivers
		 * (headless GUI testing, CI) and on GPU-less systems.  The
		 * software renderer works over any window; fall back to it
		 * rather than reporting "no frame buffer" for the whole GUI.
		 */
		fprint(2, "draw-sdl3: SDL_CreateRenderer(default) failed: %s; trying software\n", SDL_GetError());
		sdl_renderer = SDL_CreateRenderer(sdl_window, SDL_SOFTWARE_RENDERER);
	}
	if (!sdl_renderer) {
		fprint(2, "draw-sdl3: SDL_CreateRenderer(software) failed: %s\n", SDL_GetError());
		return 0;
	}

	SDL_SetRenderVSync(sdl_renderer, 0);
	SDL_SetRenderLogicalPresentation(sdl_renderer, sdl_width, sdl_height,
		SDL_LOGICAL_PRESENTATION_DISABLED);

	sdl_texture = SDL_CreateTexture(
		sdl_renderer,
		SDL_PIXELFORMAT_XRGB8888,
		SDL_TEXTUREACCESS_STREAMING,
		sdl_width, sdl_height
	);
	if (!sdl_texture) {
		SDL_DestroyRenderer(sdl_renderer);
		sdl_renderer = NULL;
		return 0;
	}

	SDL_SetTextureScaleMode(sdl_texture, SDL_SCALEMODE_NEAREST);
	SDL_ShowWindow(sdl_window);
#if MOBILE_TOUCH
	/* the system's keyboard never shown, from the first: see apply_softkbd */
	nosystemkeyboard();
#else
	/* Desktop: no keyboard on the screen, so text input stays on:
	 * typing (SDL_EVENT_TEXT_INPUT) needs it. */
	SDL_StartTextInput(sdl_window);
#endif
	return 1;
}

/*
 * Map raw SDL button state to Inferno button mask with modifier key emulation.
 * On macOS laptops without a three-button mouse:
 *   - Option + Left Click  = Button 2 (middle click)
 *   - Command + Left Click = Button 3 (right click)
 * This follows Plan 9 / Acme conventions.
 *
 * Takes the raw SDL button bitmask (from event-based tracking) rather than
 * polling SDL_GetMouseState(), which can miss fast clicks due to a race
 * between event queuing and state polling.
 */
static int
map_buttons(Uint32 state)
{
	int buttons = 0;
	SDL_Keymod mods = SDL_GetModState();

	/* Check for physical buttons */
	int left = (state & SDL_BUTTON_LMASK) ? 1 : 0;
	int middle = (state & SDL_BUTTON_MMASK) ? 1 : 0;
	int right = (state & SDL_BUTTON_RMASK) ? 1 : 0;

	/* Emulate button 2 (middle) with Option/Alt + Left Click */
	if (left && (mods & SDL_KMOD_ALT)) {
		buttons |= 2;  /* Button 2 */
	}
	/* Emulate button 3 (right) with Command/GUI + Left Click */
	else if (left && (mods & SDL_KMOD_GUI)) {
		buttons |= 4;  /* Button 3 */
	}
	/* Normal left click (no emulation) */
	else if (left) {
		buttons |= 1;  /* Button 1 */
	}

	/* Physical middle and right buttons always work */
	if (middle)
		buttons |= 2;
	if (right)
		buttons |= 4;

	return buttons;
}

/*
 * Update tracked button state from an SDL mouse button event.
 * Returns the SDL button mask bit for the event's button.
 */
static Uint32
button_event_mask(Uint8 button)
{
	switch (button) {
	case SDL_BUTTON_LEFT:   return SDL_BUTTON_LMASK;
	case SDL_BUTTON_MIDDLE: return SDL_BUTTON_MMASK;
	case SDL_BUTTON_RIGHT:  return SDL_BUTTON_RMASK;
	default:                return 0;
	}
}

/* Forward declarations */
static void sdl_atexit_handler(void);
void sdl_shutdown(void);

/*
 * Find an active finger by SDL_FingerID. Returns -1 if not tracked.
 * INFR-121.
 */
static int
touch_finger_index(SDL_FingerID id)
{
	int i;
	for (i = 0; i < touch_finger_count; i++)
		if (touch_fingers[i].id == id)
			return i;
	return -1;
}

/*
 * Remove an active finger from the tracked set, compacting the array.
 * INFR-121.
 */
static void
touch_finger_remove_at(int idx)
{
	int j;
	if (idx < 0 || idx >= touch_finger_count)
		return;
	for (j = idx; j < touch_finger_count - 1; j++)
		touch_fingers[j] = touch_fingers[j + 1];
	touch_finger_count--;
}

/*
 * Convert SDL_TouchFingerEvent normalised coords (0..1 relative to the
 * window's logical size) to physical-pixel coords matching the rest of
 * the mouse path. On Android logical == pixels so display_scale is 1.0
 * and the multiplication is a no-op. INFR-121.
 */
static void
touch_finger_to_pixels(const SDL_TouchFingerEvent *ev, float *px, float *py)
{
	int lw = 0, lh = 0;
	SDL_GetWindowSize(sdl_window, &lw, &lh);
	if (lw <= 0 && display_scale > 0.0f) lw = (int)(window_width / display_scale);
	if (lh <= 0 && display_scale > 0.0f) lh = (int)(window_height / display_scale);
	*px = ev->x * (float)lw * display_scale;
	*py = ev->y * (float)lh * display_scale;
}

/*
 * Every finger, for /dev/fingers (devpointer's fingertrack): SDL's
 * finger ids are opaque (pointers on iOS), so each finger on the
 * screen gets the lowest free small id for as long as it is there.
 * Coordinates go to the screen's pixels as the mouse path's do.  This
 * is all a backend does with fingers: what they mean is for the
 * reader.
 */
/*
 * A touch is as old as its own time says (SDL's is the system's for the
 * touch, UIKit's and Android's), not as old as its arrival here:
 * mousetrack stamps with that (devpointer.c's mouselate) until the
 * event has been dealt with.
 */
extern ulong mouselate;

static void
touch_late(Uint64 when)
{
	Uint64 now = SDL_GetTicksNS();

	mouselate = 0;
	if(when != 0 && now > when && now - when < 10000000000ULL)
		mouselate = (ulong)((now - when) / 1000000);
}

static SDL_FingerID finger_sdlid[TOUCH_MAX_FINGERS];
static int finger_used[TOUCH_MAX_FINGERS];

static int
finger_slot(SDL_FingerID id, int alloc)
{
	int i;

	for(i = 0; i < TOUCH_MAX_FINGERS; i++)
		if(finger_used[i] && finger_sdlid[i] == id)
			return i;
	if(!alloc)
		return -1;
	for(i = 0; i < TOUCH_MAX_FINGERS; i++)
		if(!finger_used[i]){
			finger_used[i] = 1;
			finger_sdlid[i] = id;
			return i;
		}
	return -1;
}

static void
finger_event(const SDL_TouchFingerEvent *ev, int on)
{
	float px, py;
	int slot, x, y;

	slot = finger_slot(ev->fingerID, on);
	if(slot < 0)
		return;
	touch_finger_to_pixels(ev, &px, &py);
	window_to_texture_coords(px, py, &x, &y);
	fingertrack(slot, x, y, on);
	if(!on)
		finger_used[slot] = 0;
}

/*
 * The keyboards SDL knows of, for /dev/keyboards (devcons's
 * kbdattach): at start and as they come and go.  SDL is one source of
 * them; the native kernel's drivers say the same through
 * /dev/consctl.
 */
static void
keyboard_attach(SDL_KeyboardID kid)
{
	char id[32];
	const char *name;

	snprint(id, sizeof id, "sdl%ud", (unsigned)kid);
	name = SDL_GetKeyboardNameForID(kid);
	kbdattach(id, (char*)(name != NULL ? name : ""));
}

static void
keyboard_detach(SDL_KeyboardID kid)
{
	char id[32];

	snprint(id, sizeof id, "sdl%ud", (unsigned)kid);
	kbddetach(id);
}

static void
keyboards_init(void)
{
	SDL_KeyboardID *ids;
	int i, n;

	ids = SDL_GetKeyboards(&n);
	if(ids == NULL)
		return;
	for(i = 0; i < n; i++)
		keyboard_attach(ids[i]);
	SDL_free(ids);
}

/*
 * Pre-initialize SDL3 on main thread
 * Called from main() before threading starts
 */
int
sdl3_preinit(void)
{
	const char *driver;

	/*
	 * On Android, single-finger touches do not generate SDL_MOUSE_*
	 * events by default — they only fire SDL_FINGER_* events. emu's
	 * event pump (sdl3_mainloop) handles SDL_MOUSE_*, so without this
	 * hint a tap on the phone produces FINGER events that go nowhere
	 * and the user sees their tap ignored. Setting this hint before
	 * SDL_Init tells SDL3 to also synthesise mouse events from
	 * touches — left-click on tap, drag-as-motion — which is exactly
	 * the Plan 9-style mouse semantics emu expects.
	 *
	 * Set on all platforms (no-op where touches aren't a thing) so
	 * touchscreen laptops behave the same way.
	 */
	SDL_SetHint(SDL_HINT_TOUCH_MOUSE_EVENTS, "1");
#if MOBILE_TOUCH
	/* The system's keyboard is never shown: see apply_softkbd. */
	SDL_SetHint(SDL_HINT_ENABLE_SCREEN_KEYBOARD, "0");
#endif

	/*
	 * Initialize SDL3 on the main thread.
	 * On macOS, this must happen before any Cocoa window operations.
	 * We use the native driver (Cocoa on macOS) for real GUI.
	 */
	if (!SDL_Init(SDL_INIT_VIDEO)) {
		fprint(2, "sdl3_preinit: SDL_Init failed: %s\n", SDL_GetError());
		return 0;
	}

	/* Set app metadata for macOS menu bar and About dialog */
	SDL_SetAppMetadata("InferNode", "1.0", "io.infernode");
	SDL_SetAppMetadataProperty(SDL_PROP_APP_METADATA_CREATOR_STRING, "The InferNode Authors");
	SDL_SetAppMetadataProperty(SDL_PROP_APP_METADATA_COPYRIGHT_STRING, "Copyright 2026 The InferNode Authors. MIT License.");
	SDL_SetAppMetadataProperty(SDL_PROP_APP_METADATA_URL_STRING, "https://github.com/infernode-os/infernode");
	SDL_SetAppMetadataProperty(SDL_PROP_APP_METADATA_TYPE_STRING, "Operating System");

	driver = SDL_GetCurrentVideoDriver();
	/* SDL init succeeded */

	/* Register cleanup handler to ensure window closes on exit */
	atexit(sdl_atexit_handler);

	keyboards_init();
	sdl_initialized = 1;
	return 1;
}

/*
 * atexit handler - ensures SDL cleanup happens on program exit
 */
static void
sdl_atexit_handler(void)
{
	sdl_shutdown();
}

/*
 * Initialize SDL3 and create window
 * Returns pointer to screen buffer
 */
uchar*
attachscreen(Rectangle *r, ulong *chan, int *d, int *width, int *softscreen)
{
	/* SDL3 should already be initialized from main thread */
	/* attachscreen called from worker thread */
	if (!sdl_initialized)
		return nil;

	/* Get screen dimensions from globals */
	sdl_width = Xsize;
	sdl_height = Ysize;

	/*
	 * Create window, read HiDPI info, then create renderer + texture.
	 * On macOS, window/renderer ops must happen on the main thread (Cocoa).
	 * On Linux/Windows, we signal the main thread which does it all.
	 */
#ifdef __APPLE__
	{
	/* SDL_GetError is per-thread: the create runs on the main thread via
	 * dispatch_sync, so its error text must be captured inside the block
	 * or the worker thread reads an empty string. */
	static char attacherr[256];
	attacherr[0] = 0;
	dispatch_sync(dispatch_get_main_queue(), ^{
		sdl_window = SDL_CreateWindow(
			wintitle(),
			sdl_width, sdl_height,
			SDL_WINDOW_RESIZABLE | hidpiflag());
		if (!sdl_window)
			snprint(attacherr, sizeof attacherr, "%s", SDL_GetError());
		else
			SDL_RaiseWindow(sdl_window);	/* in front of the terminal that started emu */
	});
	if (!sdl_window) {
		fprint(2, "draw-sdl3: attachscreen: SDL_CreateWindow failed (driver=%s): %s\n",
			SDL_GetCurrentVideoDriver(), attacherr);
		return nil;
	}
	}

	init_hidpi();

	dispatch_sync(dispatch_get_main_queue(), ^{
		create_renderer_and_texture();
	});
	if (!sdl_renderer || !sdl_texture) {
		fprint(2, "draw-sdl3: attachscreen: renderer/texture creation failed: %s\n", SDL_GetError());
		dispatch_sync(dispatch_get_main_queue(), ^{
			if (sdl_renderer) SDL_DestroyRenderer(sdl_renderer);
			SDL_DestroyWindow(sdl_window);
		});
		sdl_renderer = NULL;
		sdl_window = NULL;
		return nil;
	}
#else
	/*
	 * Signal main thread to create window + renderer + texture.
	 * The main loop calls init_hidpi() between window and renderer
	 * creation so the texture gets the correct physical pixel size.
	 */
	create_window_requested = 1;
	create_window_done = 0;
	create_window_result = 0;

	while (!create_window_done)
		SDL_Delay(1);

	if (!create_window_result) {
		fprint(2, "draw-sdl3: main thread window creation failed\n");
		return nil;
	}
#endif

	clip_init();
	sdl_running = 1;

#if !MOBILE_TOUCH
	/* Pixels per point, for programs that draw at the display's own
	 * density (see hidpiwanted); set in the opener's environment. */
	if (hidpiwanted()) {
		/* In quarters: Wayland's 125% and 150% are 1.25 and 1.5,
		 * for which Xenith has fonts of their own; whole scales
		 * are written as before ("2"), and a reader taking the
		 * value as an integer gets its whole part. */
		static char *quarter[] = { "", ".25", ".5", ".75" };
		char buf[16];
		int q = (int)(ui_scale * 4.0f + 0.5f);
		if (q < 4)
			q = 4;
		snprint(buf, sizeof buf, "%d%s", q / 4, quarter[q % 4]);
		ksetenv("displayscale", buf, 0);
	}
#endif

	/* Row stride must match Inferno's memimage layout (wordsperline),
	 * not sdl_width*4 — see the sdl_stride comment. */
	sdl_stride = wordsperline(Rect(0, 0, sdl_width, sdl_height), 32) * sizeof(ulong);

	/* Allocate screen buffer at the padded stride. */
	screen_data = malloc(sdl_stride * sdl_height);
	if (!screen_data) {
		SDL_DestroyTexture(sdl_texture);
		SDL_DestroyRenderer(sdl_renderer);
		SDL_DestroyWindow(sdl_window);
		return nil;
	}

	/* Initialize buffer to white (InferNode default) */
	memset(screen_data, 0xFF, sdl_stride * sdl_height);

	/* Return screen parameters to InferNode. The screen is the part the
	 * window shows (the buffer, and the stride, are the largest display's,
	 * square on the touch platforms: wmszproc changes the rectangle in
	 * place). */
	*r = Rect(0, 0, sdl_width, sdl_height);
	if (src_rect.w > 0 && src_rect.h > 0)
		*r = Rect(0, 0, (int)src_rect.w, (int)src_rect.h);
	kproc("wmsz", wmszproc, nil, 0);
	*chan = XRGB32;
	*d = 32;
	/*
	 * width is in 'ulong' words per row, not bytes.
	 * On 64-bit systems sizeof(ulong)=8, so we use wordsperline()
	 * which correctly calculates based on word size.
	 */
	*width = wordsperline(Rect(0, 0, sdl_width, sdl_height), *d);
	*softscreen = 1;

	return screen_data;
}

/*
 * Flush dirty rectangle to screen
 *
 * CRITICAL PERFORMANCE FIX:
 * This function NO LONGER calls dispatch_sync or SDL_UpdateTexture.
 * It only accumulates dirty rectangles into a bounding box.
 * The actual texture upload happens in sdl3_mainloop() once per frame.
 *
 * Previously, this function was called 100s of times per frame during
 * text rendering, each call doing a blocking dispatch_sync to the main
 * thread. This caused massive latency (seconds for directory listings).
 *
 * Now: flushmemscreen() is O(1) with no synchronization.
 * The main loop batches all updates into a single GPU upload per frame.
 */
void
flushmemscreen(Rectangle r)
{
	if (!sdl_running || !screen_data)
		return;

	/*
	 * Clamp dirty rectangle to screen bounds.
	 */
	if (r.min.x < 0) r.min.x = 0;
	if (r.min.y < 0) r.min.y = 0;
	if (r.max.x > sdl_width) r.max.x = sdl_width;
	if (r.max.y > sdl_height) r.max.y = sdl_height;

	/* Skip if rectangle is empty or invalid */
	if (r.min.x >= r.max.x || r.min.y >= r.max.y)
		return;

	/* Accumulate into bounding box of all dirty regions. */
	SDL_LockSpinlock(&dirty_lock);
	if (!dirty_pending) {
		dirty_min_x = r.min.x;
		dirty_min_y = r.min.y;
		dirty_max_x = r.max.x;
		dirty_max_y = r.max.y;
		dirty_pending = 1;
	} else {
		/* Expand bounding box */
		if (r.min.x < dirty_min_x) dirty_min_x = r.min.x;
		if (r.min.y < dirty_min_y) dirty_min_y = r.min.y;
		if (r.max.x > dirty_max_x) dirty_max_x = r.max.x;
		if (r.max.y > dirty_max_y) dirty_max_y = r.max.y;
	}
	SDL_UnlockSpinlock(&dirty_lock);
}

/* sdl_pollevents() removed — all event handling is in sdl3_mainloop() */

/*
 * Set mouse pointer position
 * Coordinates from InferNode are in texture space; we convert to window space.
 *
 * setpointer runs on the thread that wrote /dev/pointer (wmlib's "ptr"
 * request), but SDL allows a warp only on its main thread, and the
 * conversion reads the window's geometry, which the main thread changes
 * on a resize.  So setpointer records where the pointer is to go and
 * sdl3_mainloop moves it (apply_warp), as for the cursor.
 */
static SDL_SpinLock warp_lock = 0;
static int warp_pending;	/* a warp is waiting for the main thread */
static int warp_x, warp_y;	/* where to, in texture coordinates */

void
setpointer(int x, int y)
{
	if (!sdl_running)
		return;

	SDL_LockSpinlock(&warp_lock);
	warp_x = x;
	warp_y = y;
	warp_pending = 1;
	SDL_UnlockSpinlock(&warp_lock);
	mouse_x = x;
	mouse_y = y;
}

/*
 * Move the host's pointer where setpointer last asked.  MUST be called
 * on the main thread; sdl3_mainloop calls it each iteration.
 */
static void
apply_warp(void)
{
	float win_x, win_y;
	int x, y;

	SDL_LockSpinlock(&warp_lock);
	if (!warp_pending) {
		SDL_UnlockSpinlock(&warp_lock);
		return;
	}
	warp_pending = 0;
	x = warp_x;
	y = warp_y;
	SDL_UnlockSpinlock(&warp_lock);

	/*
	 * Convert from texture coordinates to window coordinates.
	 * This is the inverse of window_to_texture_coords.
	 */
	if (dest_rect.w > 0 && dest_rect.h > 0 && src_rect.w > 0 && src_rect.h > 0) {
		/* Scale from the shown part of the texture to rendered size, then add offset */
		win_x = ((float)x - src_rect.x) * dest_rect.w / src_rect.w + dest_rect.x;
		win_y = ((float)y - src_rect.y) * dest_rect.h / src_rect.h + dest_rect.y;
		/* dest_rect is in the window's pixels, the warp in its points:
		 * the inverse of the mouse path's multiply by display_scale.
		 * Without it a 2x display sent the pointer to twice the place,
		 * off to the lower right. */
		if (display_scale > 0.0f) {
			win_x /= display_scale;
			win_y /= display_scale;
		}
	} else {
		/* Fallback - use display_scale */
		win_x = (float)x / display_scale;
		win_y = (float)y / display_scale;
	}

	SDL_WarpMouseInWindow(sdl_window, win_x, win_y);
}

/*
 * Draw cursor (InferNode's software cursor).
 * Convert Inferno cursor bitmap to SDL3 cursor.
 *
 * Inferno cursor data layout (1-bpp, MSB-first):
 *   First h*bpl bytes: "clr" bits (white pixels)
 *   Next  h*bpl bytes: "set" bits (black pixels)
 *
 * SDL3 cursor semantics (data, mask):
 *   (1,1)=black  (0,1)=white  (0,0)=transparent  (1,0)=inverted
 *
 * Mapping: data = set bits, mask = set | clr bits.
 *
 * drawcursor runs on the thread that wrote /dev/cursor, but SDL's
 * cursor calls must be made on the main thread: on macOS the window's
 * cursor rectangles are rebuilt there from SDL's current cursor, and a
 * cursor changed under them from another thread could be lost (wm/wm's
 * cross after New, its gunsight, its box).  So drawcursor only records
 * the cursor wanted, copied (the bits are the writer's buffer), and
 * sdl3_mainloop makes it current, as for the soft keyboard.
 */
enum { MaxCursorSize = 32 };

static SDL_SpinLock cursor_lock = 0;
static int cursor_pending;	/* a cursor is waiting for the main thread */
static int cursor_none;		/* it is the default cursor */
static int cursor_hotx, cursor_hoty;
static uchar cursor_data[MaxCursorSize * MaxCursorSize / 8];
static uchar cursor_mask[MaxCursorSize * MaxCursorSize / 8];

void
drawcursor(Drawcursor *c)
{
	uchar data[MaxCursorSize * MaxCursorSize / 8];
	uchar mask[MaxCursorSize * MaxCursorSize / 8];
	uchar *bc, *bs;
	int i, j, h, w, bpl, stride;

	memset(data, 0, sizeof(data));
	memset(mask, 0, sizeof(mask));
	if (c->data != nil) {
		h = (c->maxy - c->miny) / 2;	/* bounds include image + mask */
		bpl = bytesperline(Rect(c->minx, c->miny, c->maxx, c->maxy), 1);
		w = bpl;
		if (w > MaxCursorSize / 8)
			w = MaxCursorSize / 8;

		stride = MaxCursorSize / 8;
		bc = c->data;
		/* the set bits follow all h rows of clr, however many are shown */
		bs = c->data + h * bpl;
		if (h > MaxCursorSize)
			h = MaxCursorSize;
		for (i = 0; i < h; i++) {
			for (j = 0; j < w; j++) {
				data[i * stride + j] = bs[j];
				mask[i * stride + j] = bs[j] | bc[j];
			}
			bs += bpl;
			bc += bpl;
		}
	}

	SDL_LockSpinlock(&cursor_lock);
	cursor_none = c->data == nil;
	cursor_hotx = c->hotx;
	cursor_hoty = c->hoty;
	memmove(cursor_data, data, sizeof(data));
	memmove(cursor_mask, mask, sizeof(mask));
	cursor_pending = 1;
	SDL_UnlockSpinlock(&cursor_lock);
}

/*
 * Make the cursor drawcursor last recorded SDL's current cursor.
 * MUST be called on the main thread; sdl3_mainloop calls it each
 * iteration.
 */
static void
apply_cursor(void)
{
	static SDL_Cursor *sdl_cursor = NULL;
	uchar data[MaxCursorSize * MaxCursorSize / 8];
	uchar mask[MaxCursorSize * MaxCursorSize / 8];
	int none, hotx, hoty;

	SDL_LockSpinlock(&cursor_lock);
	if (!cursor_pending) {
		SDL_UnlockSpinlock(&cursor_lock);
		return;
	}
	cursor_pending = 0;
	none = cursor_none;
	hotx = cursor_hotx;
	hoty = cursor_hoty;
	memmove(data, cursor_data, sizeof(data));
	memmove(mask, cursor_mask, sizeof(mask));
	SDL_UnlockSpinlock(&cursor_lock);

	if (sdl_cursor) {
		/* the default cursor comes back as this one goes */
		SDL_DestroyCursor(sdl_cursor);
		sdl_cursor = NULL;
	}
	if (none)
		return;
	sdl_cursor = SDL_CreateCursor(data, mask,
		MaxCursorSize, MaxCursorSize, -hotx, -hoty);
	if (sdl_cursor)
		SDL_SetCursor(sdl_cursor);
}

/*
 * The clipboard, on the main thread.  SDL's clipboard calls reach the
 * host's (Java and binder on Android, Cocoa on macOS); /dev/snarf calls
 * clipread and clipwrite from a kproc, whose stack is small: on a
 * Galaxy, Java's stack overflowed reading the clipboard's text and
 * again writing it (StackOverflowError, stack size 31KB), and the next
 * JNI call aborted the app.  The kproc posts the request; sdl3_mainloop
 * does it (apply_clip) on its next pass and signals; the kproc waits a
 * bounded while, out of the Dis VM (osenter), and gives up saying so.
 */
enum { ClipNone, ClipRead, ClipWrite, Clipwaitms = 3000 };
static SDL_Mutex *clip_mu;		/* one request at a time */
static SDL_Semaphore *clip_sem;		/* the main thread's answer */
static SDL_SpinLock clip_lock;
static int clip_req;			/* the request posted */
static char *clip_text;			/* a write's text; a read's answer */
static int clip_ok;

static void
clip_init(void)
{
	clip_mu = SDL_CreateMutex();
	clip_sem = SDL_CreateSemaphore(0);
}

/* MUST be called on the main thread; sdl3_mainloop calls it each pass */
static void
apply_clip(void)
{
	int r;
	char *t;

	SDL_LockSpinlock(&clip_lock);
	r = clip_req;
	SDL_UnlockSpinlock(&clip_lock);
	if (r == ClipNone)
		return;
	if (r == ClipRead) {
		clip_text = nil;
		if (SDL_HasClipboardText() && (t = SDL_GetClipboardText()) != NULL) {
			clip_text = strdup(t);
			SDL_free(t);
		}
		clip_ok = clip_text != nil;
	} else
		clip_ok = SDL_SetClipboardText(clip_text);
	SDL_LockSpinlock(&clip_lock);
	clip_req = ClipNone;
	SDL_UnlockSpinlock(&clip_lock);
	SDL_SignalSemaphore(clip_sem);
}

/* a request to the main thread, from a kproc; 1 if it was done */
static int
cliprequest(int r, char *in, char **out)
{
	int done, ok;

	if (!sdl_running || clip_mu == NULL)
		return 0;
	osenter();
	SDL_LockMutex(clip_mu);
	clip_text = in;
	clip_ok = 0;
	SDL_LockSpinlock(&clip_lock);
	clip_req = r;
	SDL_UnlockSpinlock(&clip_lock);
	done = SDL_WaitSemaphoreTimeout(clip_sem, Clipwaitms);
	if (!done) {
		/* not taken in time: withdrawn, or, if the main thread took it
		 * meanwhile, its answer taken so the next request waits for its own */
		int taken;

		SDL_LockSpinlock(&clip_lock);
		taken = clip_req != r;
		if (!taken)
			clip_req = ClipNone;
		SDL_UnlockSpinlock(&clip_lock);
		if (taken)
			done = SDL_WaitSemaphoreTimeout(clip_sem, Clipwaitms);
	}
	ok = done && clip_ok;
	if (out != nil)
		*out = ok ? clip_text : nil;
	else if (done == 0)
		ok = 0;
	clip_text = nil;
	SDL_UnlockMutex(clip_mu);
	osleave();
	return ok;
}

/*
 * Read clipboard/snarf buffer
 */
char*
clipread(void)
{
	char *text;

	if (!cliprequest(ClipRead, nil, &text))
		return nil;
	return text;
}

/*
 * Write to clipboard/snarf buffer
 */
int
clipwrite(char *buf)
{
	if (!cliprequest(ClipWrite, buf, nil))
		return 0;
	return strlen(buf);
}

/*
 * Shutdown SDL3
 * On macOS, window operations must happen on the main thread.
 */
void
sdl_shutdown(void)
{
	sdl_running = 0;

	if (screen_data) {
		free(screen_data);
		screen_data = NULL;
	}

#ifdef __APPLE__
	/*
	 * SDL/Cocoa cleanup must happen on the main thread.
	 *
	 * If we're already on the main thread (e.g., called from sdl3_mainloop
	 * via cleanexit), execute cleanup directly. Otherwise use dispatch_sync.
	 * Using dispatch_sync when already on the main queue causes a deadlock.
	 */
	if (sdl_window) {
		if (pthread_main_np()) {
			/* Already on main thread - cleanup directly */
			SDL_HideWindow(sdl_window);

			if (sdl_texture) {
				SDL_DestroyTexture(sdl_texture);
				sdl_texture = NULL;
			}

			if (sdl_renderer) {
				SDL_DestroyRenderer(sdl_renderer);
				sdl_renderer = NULL;
			}

			SDL_DestroyWindow(sdl_window);
			sdl_window = NULL;

			SDL_Quit();
		} else {
			/* Not on main thread - dispatch to it */
			dispatch_sync(dispatch_get_main_queue(), ^{
				if (sdl_window)
					SDL_HideWindow(sdl_window);

				if (sdl_texture) {
					SDL_DestroyTexture(sdl_texture);
					sdl_texture = NULL;
				}

				if (sdl_renderer) {
					SDL_DestroyRenderer(sdl_renderer);
					sdl_renderer = NULL;
				}

				if (sdl_window) {
					SDL_DestroyWindow(sdl_window);
					sdl_window = NULL;
				}

				SDL_Quit();
			});
		}
	}
#else
	if (sdl_texture) {
		SDL_DestroyTexture(sdl_texture);
		sdl_texture = NULL;
	}

	if (sdl_renderer) {
		SDL_DestroyRenderer(sdl_renderer);
		sdl_renderer = NULL;
	}

	if (sdl_window) {
		SDL_DestroyWindow(sdl_window);
		sdl_window = NULL;
	}

	SDL_Quit();
#endif
}

/*
 * Handle cross-thread window creation request.
 * The worker thread sets create_window_requested when it needs
 * a window (via attachscreen). We create it here on the main thread.
 */
#ifndef __APPLE__
static void
handle_window_creation(void)
{
	if (!create_window_requested || create_window_done)
		return;

	sdl_window = SDL_CreateWindow(
		wintitle(),
		sdl_width, sdl_height,
		SDL_WINDOW_RESIZABLE | hidpiflag());
	if (!sdl_window) {
		fprint(2, "draw-sdl3: SDL_CreateWindow failed: %s\n", SDL_GetError());
		create_window_result = 0;
	} else {
		/*
		 * With the display's own pixels asked for, the size asked for
		 * is in points, as on a Mac. Where the window is in pixels
		 * whatever the display's scale (X11, Windows), grow it by
		 * that scale: on X11 at 192 dpi, 1400x900 points is 2800x1800
		 * pixels, the same size on the glass as on a Retina Mac.
		 * Wayland and macOS do this themselves (pixel density > 1).
		 */
		if (hidpiwanted()) {
			float d = SDL_GetWindowPixelDensity(sdl_window);
			float f = d > 0.0f ? SDL_GetWindowDisplayScale(sdl_window) / d : 1.0f;
			if (f > 1.01f && f <= 4.0f) {
				SDL_SetWindowSize(sdl_window, (int)(sdl_width * f + 0.5f),
					(int)(sdl_height * f + 0.5f));
				/* centred again: it was placed at its first size */
				SDL_SetWindowPosition(sdl_window, SDL_WINDOWPOS_CENTERED,
					SDL_WINDOWPOS_CENTERED);
				SDL_SyncWindow(sdl_window);
			}
		}
		init_hidpi();
		if (!create_renderer_and_texture()) {
			fprint(2, "draw-sdl3: renderer/texture creation failed: %s\n",
				SDL_GetError());
			SDL_DestroyWindow(sdl_window);
			sdl_window = NULL;
			create_window_result = 0;
		} else {
			SDL_RaiseWindow(sdl_window);	/* in front of the terminal that started emu */
			create_window_result = 1;
		}
	}
	create_window_done = 1;
	create_window_requested = 0;
}
#endif

/*
 * Upload accumulated dirty region to GPU and present.
 * Called at ~60Hz from the main loop.  Returns the new last_refresh time,
 * or the old value if no present was needed.
 */
static Uint64
update_and_present(Uint64 now, Uint64 last_refresh)
{
	if (!sdl_running || !sdl_renderer || !sdl_texture || !screen_data)
		return last_refresh;

	if (!dirty_pending && (now - last_refresh <= 250))
		return last_refresh;

	if (dirty_pending) {
		SDL_Rect dirty;
		uchar *src;
		int pitch;

		/* Take the box and clear it in one step (see dirty_lock):
		 * anything drawn after this lands in a fresh box, uploaded
		 * next frame. */
		SDL_LockSpinlock(&dirty_lock);
		dirty.x = dirty_min_x;
		dirty.y = dirty_min_y;
		dirty.w = dirty_max_x - dirty_min_x;
		dirty.h = dirty_max_y - dirty_min_y;
		dirty_pending = 0;
		SDL_UnlockSpinlock(&dirty_lock);

		pitch = sdl_stride;
		src = screen_data + (dirty.y * pitch) + (dirty.x * 4);

		SDL_UpdateTexture(sdl_texture, &dirty, src, pitch);
	}

	SDL_SetRenderDrawColor(sdl_renderer, 0, 0, 0, 255);
	SDL_RenderClear(sdl_renderer);
	SDL_RenderTexture(sdl_renderer, sdl_texture, &src_rect, &dest_rect);
	SDL_RenderPresent(sdl_renderer);
	return now;
}

/*
 * iOS smart-punctuation map (INFR-211). The iOS soft keyboard runs
 * `UITextInputTraits.smartQuotesType` / `smartDashesType` enabled by
 * default; SDL3 doesn't expose those traits, so the bytes we receive
 * via SDL_EVENT_TEXT_INPUT for a single quote are U+2019, not U+0027.
 * Inferno sh's tokeniser treats only ASCII `'` as the literal-string
 * delimiter, so a typed `'foo bar'` never delimits and parses wrong.
 *
 * We translate at our own boundary: just before the rune lands in
 * gkbdq, swap the typographic punctuation iOS gives us back to the
 * ASCII the user is trying to type. iOS-only — on desktop the user
 * actually wanted U+2019 if they pressed Option-Shift-`]`.
 *
 * Returns the (possibly-substituted) primary rune. If the substitution
 * expands to multiple ASCII bytes (only U+2026 → "..."), `extra` and
 * `*extralen` carry the trailing bytes; otherwise *extralen is 0.
 *
 * Kept tiny on purpose — Inferno sh-relevant punctuation only. Other
 * curly characters pass through untouched.
 */
#if defined(__APPLE__) && TARGET_OS_IOS
static Rune
ios_normalize_rune(Rune r, char *extra, int *extralen)
{
	*extralen = 0;
	switch (r) {
	case 0x2018:	/* LEFT SINGLE QUOTATION MARK */
	case 0x2019:	/* RIGHT SINGLE QUOTATION MARK / APOSTROPHE */
		return '\'';
	case 0x201C:	/* LEFT DOUBLE QUOTATION MARK */
	case 0x201D:	/* RIGHT DOUBLE QUOTATION MARK */
		return '"';
	case 0x2013:	/* EN DASH */
	case 0x2014:	/* EM DASH */
		return '-';
	case 0x2026:	/* HORIZONTAL ELLIPSIS */
		extra[0] = '.';
		extra[1] = '.';
		*extralen = 2;
		return '.';
	default:
		return r;
	}
}
#endif

/*
 * Handle SDL_EVENT_TEXT_INPUT.
 * Decodes UTF-8 text to Unicode codepoints and sends to keyboard queue.
 * Skips control characters (handled by Ctrl+letter in KEY_DOWN).
 * On iOS, also flattens smart-punctuation back to ASCII (INFR-211).
 */
static void
handle_text_input(const char *text)
{
	Rune r;
	int n;

	if ((uchar)text[0] < 0x20 && text[0] != '\t')
		return;

	while (*text) {
		n = chartorune(&r, (char*)text);	/* chartorune doesn't modify text; Plan 9 API lacks const */
		if (r == Runeerror) {
			text++;
			continue;
		}
#if defined(__APPLE__) && TARGET_OS_IOS
		{
			char extra[4];
			int extralen = 0;
			int i;
			r = ios_normalize_rune(r, extra, &extralen);
			gkbdputc(gkbdq, r);
			for (i = 0; i < extralen; i++)
				gkbdputc(gkbdq, (Rune)(uchar)extra[i]);
		}
#else
		gkbdputc(gkbdq, r);
#endif
		text += n;
	}
}

/*
 * Handle SDL_EVENT_KEY_DOWN.
 * Maps special keys and Ctrl+letter to Plan 9 key codes.
 * Printable characters are handled by TEXT_INPUT, not here.
 */
static void
handle_key_down(SDL_Event *event)
{
	int key = 0;
	SDL_Keymod mods = event->key.mod;
	SDL_Keycode kc = event->key.key;

	/* Ctrl+letter or Cmd+letter -> control character (^A=1, ^H=8, etc.)
	 * Cmd (GUI mod) is mapped so macOS Cmd+C/X/V work as copy/cut/paste */
	if ((mods & (SDL_KMOD_CTRL | SDL_KMOD_GUI)) && kc >= 'a' && kc <= 'z')
		key = kc - 'a' + 1;

	/* Ctrl+Space -> NUL, as a terminal sends it: Lucifer's microphone
	 * (speech(4)'s talk).  0 is "no key" below, so it is sent here. */
	if ((mods & SDL_KMOD_CTRL) && kc == SDLK_SPACE) {
		gkbdputc(gkbdq, 0);
		return;
	}

	/* Special/non-printable keys only */
	if (key == 0)
	switch (event->key.scancode) {
	case SDL_SCANCODE_ESCAPE:   key = 27; break;
	case SDL_SCANCODE_RETURN:   key = '\n'; break;
	case SDL_SCANCODE_KP_ENTER: key = '\n'; break;
	case SDL_SCANCODE_TAB:      key = '\t'; break;
	case SDL_SCANCODE_BACKSPACE: key = '\b'; break;
	case SDL_SCANCODE_DELETE:   key = 0x7F; break;
	case SDL_SCANCODE_UP:       key = Up; break;
	case SDL_SCANCODE_DOWN:     key = Down; break;
	case SDL_SCANCODE_LEFT:     key = Left; break;
	case SDL_SCANCODE_RIGHT:    key = Right; break;
	case SDL_SCANCODE_HOME:     key = Home; break;
	case SDL_SCANCODE_END:      key = End; break;
	case SDL_SCANCODE_PAGEUP:   key = Pgup; break;
	case SDL_SCANCODE_PAGEDOWN: key = Pgdown; break;
	case SDL_SCANCODE_INSERT:   key = Ins; break;
	case SDL_SCANCODE_F1:       key = KF|1; break;
	case SDL_SCANCODE_F2:       key = KF|2; break;
	case SDL_SCANCODE_F3:       key = KF|3; break;
	case SDL_SCANCODE_F4:       key = KF|4; break;
	case SDL_SCANCODE_F5:       key = KF|5; break;
	case SDL_SCANCODE_F6:       key = KF|6; break;
	case SDL_SCANCODE_F7:       key = KF|7; break;
	case SDL_SCANCODE_F8:       key = KF|8; break;
	case SDL_SCANCODE_F9:       key = KF|9; break;
	case SDL_SCANCODE_F10:      key = KF|10; break;
	case SDL_SCANCODE_F11:      key = KF|11; break;
	case SDL_SCANCODE_F12:      key = KF|12; break;
	default:
		break;
	}

#if MOBILE_TOUCH
	/*
	 * A hardware keyboard's printable keys, while text input is off (no
	 * keyboard SDL knows of: Android reports none): what the key types
	 * with its modifiers, from SDL's keymap.  With text input on they
	 * come as SDL_EVENT_TEXT_INPUT, and are not taken here as well.
	 * key_event false: a key event's keycode is the key's unmodified
	 * one, so asked for as one (true) Shift was dropped -- a Galaxy's
	 * keyboard typed "Gx4" as "gx4", and a password with a capital in
	 * it could not be typed.
	 */
	if (key == 0 && sdl_window != NULL && !SDL_TextInputActive(sdl_window) &&
	    (mods & (SDL_KMOD_CTRL | SDL_KMOD_GUI | SDL_KMOD_ALT)) == 0) {
		SDL_Keycode k = SDL_GetKeyFromScancode(event->key.scancode, mods, false);
		if ((k & SDLK_SCANCODE_MASK) == 0 && k >= ' ' && k != 0x7F && k < 0x110000)
			key = (int)k;
	}
#endif
	if (key != 0)
		gkbdputc(gkbdq, key);
}

/*
 * Main thread event loop for SDL3/Cocoa
 * This function runs on the TRUE main thread and never returns
 * Worker threads communicate via dispatch_sync()
 */
void
sdl3_mainloop(void)
{
	SDL_Event event;
	static Uint64 last_refresh = 0;
	Uint64 now;

	/* mainloop running on main thread */

	/* Event loop - processes SDL events and sends to InferNode */
	for(;;) {
#ifndef __APPLE__
		handle_window_creation();
#endif
#ifdef __APPLE__
		/*
		 * Drain the main GCD queue.  Under the cocoa video driver SDL's
		 * event pump runs the NSRunLoop, which services main-queue
		 * dispatch blocks as a side effect, so this is a no-op there.
		 * Under a windowless driver (SDL_VIDEO_DRIVER=offscreen/dummy —
		 * headless GUI testing) nothing pumps the runloop, and worker
		 * threads deadlock in dispatch_sync(main queue) — attachscreen's
		 * window creation being the first casualty: the whole GUI boot
		 * wedges on the first window attach.  Running the runloop for
		 * one non-blocking beat guarantees queued blocks execute no
		 * matter which video driver is active.
		 */
		CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0, true);
#endif

		now = SDL_GetTicks();
		last_refresh = update_and_present(now, last_refresh);

		/* Apply any pending soft-keyboard request on the main thread
		 * (setsoftkbd, called from a worker thread, only set a flag). */
		apply_softkbd();

		/* and any cursor change (drawcursor only recorded it) */
		apply_cursor();
		/* and any clipboard request (a kproc's /dev/snarf waits for it) */
		apply_clip();
		/* and any warp of the pointer (setpointer only recorded it) */
		apply_warp();

		/*
		 * Long-press fire: a single finger held still past the threshold
		 * becomes a button-3 (context-menu) press. Checked here each loop
		 * because a stationary finger emits no further SDL events.
		 */
		if (touch_lp_armed && !touch_lp_fired && touch_finger_count == 1 &&
		    !touch_in_multi_gesture &&
		    now - touch_lp_down_ms >= LONGPRESS_MS) {
			sdl_button_state = SDL_BUTTON_RMASK;	/* drop synth left, raise right */
			mousetrack(map_buttons(sdl_button_state), mouse_x, mouse_y, 0);
			touch_lp_fired = 1;
			touch_lp_armed = 0;
		}

		/* two fingers held still: button 2 down while they stay */
		if (tap2_armed && !tap2_held && touch_finger_count == 2 &&
		    now - tap2_t0 >= LONGPRESS_MS) {
			tap2_held = 1;
			window_to_texture_coords(tap2_x, tap2_y, &mouse_x, &mouse_y);
			mousetrack(0, mouse_x, mouse_y, 0);
			sdl_button_state = SDL_BUTTON_MMASK;
			mousetrack(map_buttons(sdl_button_state), mouse_x, mouse_y, 0);
		}

		/* Poll for events (non-blocking) */
		while (SDL_PollEvent(&event)) {
			touch_late(event.common.timestamp);
			switch (event.type) {
			case SDL_EVENT_QUIT:
				cleanexit(0);
				break;

			/*
			 * A file dropped on the window, or, on macOS, opened
			 * with the app (Finder's Open With, the Dock icon):
			 * SDL's app delegate turns the open-document event
			 * into this. The path goes to /dev/hostopen; what to
			 * open it in is for the reader there.
			 */
			case SDL_EVENT_DROP_FILE:
				if (event.drop.data != NULL)
					hostopen((char*)event.drop.data);
				break;

			case SDL_EVENT_MOUSE_MOTION:
				/* SDL event coords are in window logical points;
				 * display_scale converts to pixels (1.0 on Android,
				 * where logical == pixels). */
				window_to_texture_coords(event.motion.x * display_scale, event.motion.y * display_scale, &mouse_x, &mouse_y);
				mousetrack(map_buttons(sdl_button_state), mouse_x, mouse_y, 0);
				break;

			case SDL_EVENT_MOUSE_BUTTON_DOWN:
			case SDL_EVENT_MOUSE_BUTTON_UP:
				alt_alone = 0;
				{
					Uint32 mask = button_event_mask(event.button.button);
					if (event.type == SDL_EVENT_MOUSE_BUTTON_DOWN) {
						sdl_button_state |= mask;
					} else
						sdl_button_state &= ~mask;

					window_to_texture_coords(event.button.x * display_scale, event.button.y * display_scale, &mouse_x, &mouse_y);
					mousetrack(map_buttons(sdl_button_state), mouse_x, mouse_y, 0);
				}
				break;

			case SDL_EVENT_MOUSE_WHEEL: {
				/* Shift+scroll converts vertical to horizontal */
				float wx2 = event.wheel.x;
				float wy2 = event.wheel.y;
				if ((SDL_GetModState() & SDL_KMOD_SHIFT) && wy2 != 0 && wx2 == 0) {
					wx2 = wy2;
					wy2 = 0;
				}
				if (wy2 > 0)
					mousetrack(8, mouse_x, mouse_y, 0);   /* scroll up */
				else if (wy2 < 0)
					mousetrack(16, mouse_x, mouse_y, 0);  /* scroll down */
				if (wx2 > 0)
					mousetrack(64, mouse_x, mouse_y, 0);  /* scroll right */
				else if (wx2 < 0)
					mousetrack(32, mouse_x, mouse_y, 0);  /* scroll left */
				break;
			}

			/*
			 * INFR-121: two-finger swipe → scroll-wheel synthesis.
			 * Track active fingers; when two or more are down, route
			 * finger motion into wheel-tick events so every wm app
			 * scrolls without per-app changes.  Single-finger touches
			 * continue to flow through SDL's synthesised mouse events
			 * (SDL_HINT_TOUCH_MOUSE_EVENTS=1, set in sdl3_preinit).
			 */
			case SDL_EVENT_FINGER_DOWN: {
				float px, py;
				if (!touchscreen(event.tfinger.touchID))
					break;
				finger_event(&event.tfinger, 1);
				touch_finger_to_pixels(&event.tfinger, &px, &py);
				if (touch_finger_count < TOUCH_MAX_FINGERS) {
					touch_fingers[touch_finger_count].id = event.tfinger.fingerID;
					touch_fingers[touch_finger_count].last_x = px;
					touch_fingers[touch_finger_count].last_y = py;
					touch_finger_count++;
				}
				if (touch_finger_count == 1) {
					/* Arm a possible long-press for this single finger. */
					touch_lp_armed = 1;
					touch_lp_fired = 0;
					touch_lp_down_ms = now;
					touch_lp_x0 = px;
					touch_lp_y0 = py;
				} else {
					/* >1 finger: not a context-menu long-press. */
					touch_lp_armed = 0;
				}
				if (touch_finger_count == 2) {
					/*
					 * Entering two-finger gesture.  Release any
					 * synthesised mouse button so we don't leave a
					 * click-drag in flight under the scroll; reset
					 * the scroll accumulators so a slow-drag-then-
					 * second-finger doesn't immediately flush a tick.
					 */
					if (sdl_button_state) {
						sdl_button_state = 0;
						mousetrack(0, mouse_x, mouse_y, 0);
					}
					touch_scroll_accum_x = 0.0f;
					touch_scroll_accum_y = 0.0f;
					touch_in_multi_gesture = 1;
					tap2_armed = 1;
					tap2_t0 = now;
					tap2_travel = 0.0f;
					tap2_x = (touch_fingers[0].last_x + touch_fingers[1].last_x) / 2;
					tap2_y = (touch_fingers[0].last_y + touch_fingers[1].last_y) / 2;
				} else if (touch_finger_count > 2)
					tap2_armed = 0;
				break;
			}

			case SDL_EVENT_FINGER_CANCELED:
			case SDL_EVENT_FINGER_UP: {
				int idx;
				if (!touchscreen(event.tfinger.touchID))
					break;
				finger_event(&event.tfinger, 0);
				idx = touch_finger_index(event.tfinger.fingerID);
				touch_finger_remove_at(idx);
				if (touch_finger_count < 2)
					touch_in_multi_gesture = 0;
				/*
				 * Finger lifted. If a long-press had promoted to
				 * button-3, release it now (→ menu select/dismiss).
				 * SDL's own MOUSE_BUTTON_UP only clears the left mask,
				 * so the right button must be cleared here.
				 */
				if (touch_lp_fired) {
					sdl_button_state &= ~SDL_BUTTON_RMASK;
					mousetrack(map_buttons(sdl_button_state), mouse_x, mouse_y, 0);
					touch_lp_fired = 0;
				}
				touch_lp_armed = 0;
				if (tap2_held && touch_finger_count < 2) {
					/* a finger lifted: button 2 up where the pointer is */
					sdl_button_state &= ~SDL_BUTTON_MMASK;
					mousetrack(map_buttons(sdl_button_state), mouse_x, mouse_y, 0);
					tap2_held = 0;
					tap2_armed = 0;
				}
				if (touch_finger_count == 0 && tap2_armed) {
					tap2_armed = 0;
					if (now - tap2_t0 <= Tap2ms) {
						window_to_texture_coords(tap2_x, tap2_y, &mouse_x, &mouse_y);
						mousetrack(0, mouse_x, mouse_y, 0);
						mousetrack(2, mouse_x, mouse_y, 0);
						mousetrack(0, mouse_x, mouse_y, 0);
					}
				}
				break;
			}

			case SDL_EVENT_FINGER_MOTION: {
				int idx;
				float px, py, dx, dy;
				if (!touchscreen(event.tfinger.touchID))
					break;
				finger_event(&event.tfinger, 1);
				idx = touch_finger_index(event.tfinger.fingerID);
				if (idx < 0)
					break;
				touch_finger_to_pixels(&event.tfinger, &px, &py);
				dx = px - touch_fingers[idx].last_x;
				dy = py - touch_fingers[idx].last_y;
				touch_fingers[idx].last_x = px;
				touch_fingers[idx].last_y = py;
				/*
				 * Moved past the slop from the landing point → this is a
				 * drag, not a long-press: cancel the armed context menu
				 * (but only before it fires; once button-3 is down the
				 * finger may move to highlight menu items).
				 */
				if (touch_lp_armed && !touch_lp_fired) {
					float mdx = px - touch_lp_x0;
					float mdy = py - touch_lp_y0;
					if (mdx * mdx + mdy * mdy > LONGPRESS_SLOP_PX * LONGPRESS_SLOP_PX)
						touch_lp_armed = 0;
				}
				if (!touch_in_multi_gesture)
					break;
				if (tap2_held) {
					/* the pointer between the fingers, button 2 held */
					if (touch_finger_count >= 2) {
						tap2_x = (touch_fingers[0].last_x + touch_fingers[1].last_x) / 2;
						tap2_y = (touch_fingers[0].last_y + touch_fingers[1].last_y) / 2;
						window_to_texture_coords(tap2_x, tap2_y, &mouse_x, &mouse_y);
					}
					mousetrack(map_buttons(sdl_button_state), mouse_x, mouse_y, 0);
					break;
				}
				if (tap2_armed) {
					tap2_travel += (dx < 0 ? -dx : dx) + (dy < 0 ? -dy : dy);
					if (tap2_travel > LONGPRESS_SLOP_PX)
						tap2_armed = 0;
				}
				touch_scroll_accum_x += dx;
				touch_scroll_accum_y += dy;
				/*
				 * Natural scroll direction: drag finger UP (dy < 0)
				 * means user wants to see content BELOW (viewport
				 * moves down) → wheel "scroll down" = button 16.
				 * Drag finger DOWN (dy > 0) → "scroll up" = button 8.
				 * Same for horizontal.
				 */
				while (touch_scroll_accum_y <= -TOUCH_SCROLL_TICK_PX) {
					mousetrack(16, mouse_x, mouse_y, 0);
					touch_scroll_accum_y += TOUCH_SCROLL_TICK_PX;
				}
				while (touch_scroll_accum_y >= TOUCH_SCROLL_TICK_PX) {
					mousetrack(8, mouse_x, mouse_y, 0);
					touch_scroll_accum_y -= TOUCH_SCROLL_TICK_PX;
				}
				while (touch_scroll_accum_x <= -TOUCH_SCROLL_TICK_PX) {
					mousetrack(32, mouse_x, mouse_y, 0);
					touch_scroll_accum_x += TOUCH_SCROLL_TICK_PX;
				}
				while (touch_scroll_accum_x >= TOUCH_SCROLL_TICK_PX) {
					mousetrack(64, mouse_x, mouse_y, 0);
					touch_scroll_accum_x -= TOUCH_SCROLL_TICK_PX;
				}
				break;
			}

			case SDL_EVENT_TEXT_INPUT:
				alt_alone = 0;
				handle_text_input(event.text.text);
				break;

			case SDL_EVENT_KEYBOARD_ADDED:
				keyboard_attach(event.kdevice.which);
				apply_softkbd();
				break;

			case SDL_EVENT_KEYBOARD_REMOVED:
				keyboard_detach(event.kdevice.which);
				apply_softkbd();	/* now, not on the next iteration */
				break;

			case SDL_EVENT_KEY_DOWN:
				if (event.key.scancode == SDL_SCANCODE_LALT ||
				    event.key.scancode == SDL_SCANCODE_RALT) {
					if (!event.key.repeat)
						alt_alone = 1;
				} else
					alt_alone = 0;
				handle_key_down(&event);
				break;

			case SDL_EVENT_KEY_UP:
				if (event.key.scancode == SDL_SCANCODE_LALT ||
				    event.key.scancode == SDL_SCANCODE_RALT) {
					if (alt_alone)
						gkbdputc(gkbdq, Latin);
					alt_alone = 0;
				}
				break;

			case SDL_EVENT_WINDOW_RESIZED:
			case SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED:
			case SDL_EVENT_WINDOW_SAFE_AREA_CHANGED:
				{
					int pix_w;
					int pix_h;

					/*
					 * Window size changed (a full-screen toggle; on
					 * iOS and Android the device turned, or an iPad's
					 * Split View). Show that much of the screen, one
					 * to one (the safe area on the touch platforms),
					 * and post the size to /dev/wmsize. Use physical
					 * pixel dimensions to match renderer coordinate
					 * space. The texture keeps its size.
					 */
					SDL_GetWindowSizeInPixels(sdl_window, &pix_w, &pix_h);
					window_width = pix_w;
					window_height = pix_h;
					/* See display_scale comment: pixel/logical
					 * ratio, not density. */
					{
						int log_w = 0, log_h = 0;
						SDL_GetWindowSize(sdl_window, &log_w, &log_h);
						if (log_w > 0)
							display_scale = (float)pix_w / (float)log_w;
						else
							display_scale = 1.0f;
					}
					read_safe_area();
					calc_dest_rect();
					postwmsize();
				}
				break;
			}
		}
		mouselate = 0;

		/* Brief sleep to avoid busy-wait */
		SDL_Delay(16);  /* ~60Hz */
	}

	/* Never reached */
}
