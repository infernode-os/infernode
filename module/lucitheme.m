#
# lucitheme.m — Lucifer theme module interface
#
# Reads a colour palette from Plan 9–style flat files in
# /lib/lucifer/theme/.  Each key is a lowercase name, each
# value a 6-digit hex RGB string (alpha is always FF).
#
# Active theme is selected by /lib/lucifer/theme/current
# which contains a single theme name (e.g. "brimstone").
# Writing a name there switches every running program that
# watches it (watch, below), Lucifer or not.
#
# Users can create custom themes by adding files to this
# directory.  Missing keys fall back to Brimstone defaults.
#

Lucitheme: module
{
	PATH: con "/dis/lib/lucitheme.dis";

	Theme: adt {
		# --- Core UI ---
		bg:           int;
		border:       int;
		header:       int;
		accent:       int;
		text:         int;
		text2:        int;
		dim:          int;
		label:        int;

		# --- Conversation zone ---
		human:        int;
		veltro:       int;
		input:        int;
		cursor:       int;

		# --- Status / semantic ---
		red:          int;
		green:        int;
		yellow:       int;
		progbg:       int;
		progfg:       int;

		# --- Code blocks ---
		codebg:       int;

		# --- Context menu ---
		menubg:       int;
		menuborder:   int;
		menuhilit:    int;
		menutext:     int;
		menudim:      int;

		# --- Editor ---
		editbg:       int;
		edittext:     int;
		editcursor:   int;
		editlineno:   int;
		editstatus:   int;
		editstattext: int;
		editscroll:   int;
		editthumb:    int;

		# --- Mermaid diagrams ---
		diagbg:       int;
		diagnode:     int;
		diagborder:   int;
		diagtext:     int;
		diagtext2:    int;
		diagacc:      int;
		diaggreen:    int;
		diagred:      int;
		diagyellow:   int;
		diaggrid:     int;
		pie0:         int;
		pie1:         int;
		pie2:         int;
		pie3:         int;
		pie4:         int;
		pie5:         int;
		pie6:         int;
		pie7:         int;

		# --- Window chrome (added at the end to preserve adt layout
		# compatibility with .dis files compiled before this field
		# existed; positional initialisers in lucitheme.b construct it
		# in the same trailing slot.) ---
		windowborder: int;

		# --- A shell window's text, after windowborder for the
		# same reason: while it holds what is typed (wm/shell,
		# wm/sh), and when the window has not the keyboard (wm/sh,
		# as rio dims it; wm/shell does not, as Xenith does not):
		# rio's dark blue and grey.  A theme that does not set them
		# has its own accent and text2. ---
		editunfocused: int;
		edithold:     int;

		# --- Interaction, after edithold for the same reason.  Each
		# ground has the text that goes on it, so no program puts one
		# role's text on another role's ground and hopes it reads.
		# Plan 9's model, which every theme can follow in its own
		# colours: a selection of text keeps the text on a quiet
		# ground (acme, rio); the item a held button would choose is
		# shown inverted (menuhit.c); a window shows by its frame
		# whether it has the keyboard (rio).
		#
		# menuhilittext	the text of the menu item under the pointer,
		#		on menuhilit (menuhit.c's htext)
		# hover, hovertext	a control under the pointer, button up
		#		(a Tk button's active state); a theme that wants
		#		none, as Plan 9 has none, sets hover to bg
		# press, presstext	a control while a button is held on it
		# selbg, seltext	selected text: Tk entries, text and
		#		lists, a shell's selection, a toggle that is on
		# windowborderdim	the frame of a window without the
		#		keyboard (rio's lighttitlecol); windowborder is
		#		the one with it
		# desktop	wm/wm's screen between windows (rio's 777777,
		#		which it is when a theme does not set it)
		#
		# A theme that sets none of them looks as it did: each comes
		# from the role it used to borrow (menuhilit, accent,
		# windowborder), with its text made to read on it. ---
		menuhilittext:	int;
		hover:		int;
		hovertext:	int;
		press:		int;
		presstext:	int;
		selbg:		int;
		seltext:	int;
		windowborderdim:	int;
		desktop:	int;
	};

	# fg if it reads on bg (4.5:1, WCAG 2), else black or white,
	# whichever reads better: how a role's text is made when a theme
	# does not set it.
	readable: fn(fg, bg: int): int;

	# WCAG 2 contrast of two RRGGBBAA colours, times 100 (450 is 4.5:1).
	contrast: fn(a, b: int): int;

	# Load the currently active theme.
	# Reads /lib/lucifer/theme/current for the theme name,
	# then reads /lib/lucifer/theme/<name>.
	# Falls back to Brimstone defaults for missing keys or on error.
	gettheme: fn(): ref Theme;

	# Return built-in Brimstone (dark) defaults.
	brimstone: fn(): ref Theme;

	# The named theme, keys it lacks taken from Brimstone;
	# nil if there is no such theme.
	loadtheme: fn(name: string): ref Theme;

	# The active theme's name ("brimstone" when none is set).
	current: fn(): string;

	# Make name the active theme, for every program watching:
	# nil, or the reason it was refused.
	settheme: fn(name: string): string;

	# A channel on which the active theme's name arrives each time
	# it changes, from whatever wrote it: a read of the served
	# event file (see serve), so nothing polls. Where the theme is
	# not served, nothing ever arrives.
	watch: fn(): chan of string;

	# Serve the theme directory's current and event, before it, in
	# this name space (and those made from it), so a write of
	# current reaches every watcher; nil, or why not. Done once by
	# a session's root (the profile, wm/wm, Lucifer); a second call
	# finds it served and does nothing.
	serve: fn(): string;

	# The installed themes' names, sorted.
	themes: fn(): list of string;

	# Every key and colour (RRGGBBAA) the named theme's file sets, in
	# file order: keys a program defines for itself (Xenith's
	# xenith-*) as well as the Theme roles above.
	entries: fn(name: string): list of (string, int);
};
