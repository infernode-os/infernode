#
# animimage - an animated picture's frames, and when each is shown:
# animated PNG (PNG 3rd edition, 11.3.2 and 11.3.6), GIF89a and WebP
# (RFC 9649), and the first frame of a video in WebM with VP8 (RFC
# 6386), which is a WebP picture's data.  Each frame of the file is made a still picture's file of
# its own, and decoded by whatever decodes those; what is here takes the
# file apart and puts the pictures one over another.
#
# Include draw.m first.
#
Animimage: module
{
	PATH:	con "/dis/lib/animimage.dis";

	init:	fn(d: ref Draw->Display);

	Frame: adt {
		file:	array of byte;	# as a still picture's file
		r:	Draw->Rect;	# where it goes on the canvas
		ms:	int;	# how long it is shown
		dispose:	int;	# what becomes of its place after
		over:	int;	# drawn over what is there; else in place of it
	};
	Keep, Clear, Restore: con iota;

	Anim: adt {
		w, h:	int;	# the canvas
		plays:	int;	# how many times it runs; 0 for ever
		frames:	array of ref Frame;

		# the frame shown ms after the first was, and how long until
		# the next; -1: it rests there
		at:	fn(a: self ref Anim, ms: int): (int, int);
		# frame i, the whole canvas; nil if it cannot be decoded.
		# Those asked for in order cost one frame each.
		image:	fn(a: self ref Anim, i: int): ref Draw->Image;

		ms:	int;	# a video's length: its first frame is its one frame here; 0, no video
		apart:	int;	# its still picture is none of its frames: one frame will do
		decode:	ref fn(file: array of byte): ref Draw->Image;
		canvas:	ref Draw->Image;
		done:	int;	# frames drawn on the canvas so far
		prev:	ref Draw->Image;	# what the last frame's place held (Restore)
		kept:	array of ref Draw->Image;	# frames made, where they are small enough to keep
	};

	# file taken apart; nil if it is no animation of those kinds, or has
	# one frame which is the picture still ones show.  decode makes a still picture's file an image.
	open:	fn(file: array of byte, decode: ref fn(file: array of byte): ref Draw->Image): ref Anim;
};
