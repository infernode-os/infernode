#
# icc - the colours of an image that carries an ICC profile, as sRGB's
#
# A camera's or a phone's photograph is often in a wider space than sRGB
# (Display P3, Adobe RGB), and says so in a profile inside the file.
# Its numbers shown as sRGB's are dull, or wrong.  Profiles of the kind
# such files carry are read: RGB, by three curves and a matrix (ICC.1
# §8.3.3).  Any other is left alone: the image is shown as it was.
#
# Include imagefile.m first.
#
Icc: module
{
	PATH:	con "/dis/lib/icc.dis";

	Xform: adt {
		lin:	array of array of int;	# each channel's value to linear light, 0 to Icc->One
		m:	array of int;	# by rows, to linear sRGB, One is 1
	};
	One:	con 1 << 14;

	# the way from an image file's colours to sRGB's: a PNG's cICP chunk
	# (PNG 3rd edition, 11.3.2.6), or its ICC profile; nil if there is
	# nothing to do
	ofimage:	fn(file: array of byte): ref Xform;

	# the profile in a PNG, JPEG or WebP file; nil if it has none
	profile:	fn(file: array of byte): array of byte;

	# the way from a profile's colours to sRGB's; nil if there is nothing
	# to do (it is sRGB, near enough) or it is of another kind
	tosrgb:	fn(profile: array of byte): ref Xform;

	# the same way, on to Display P3's in place of sRGB's
	top3:	fn(x: ref Xform): ref Xform;

	# the way from a printer's four inks to sRGB's, by its profile's
	# table (ICC.1 10.10, 10.11: lut16Type, lut8Type); nil if it is of
	# another kind
	Ink: adt {
		at, frac:	array of array of int;	# an ink's amount: its step in the table, and how far to the next, 0 to 256
		step:	array of int;	# from a step to the next, by ink; 0 for one that has no next
		lut:	array of array of int;	# red, green and blue at each, 4 bits of fraction, unclamped
		n:	int;	# steps an ink has
	};
	inks:	fn(profile: array of byte): ref Ink;

	# c, m and y made r, g and b in place; each as a JPEG has it, 255 no ink
	inkrgb:	fn(x: ref Ink, c, m, y, k: array of byte);

	# an image's samples converted in place, or its colour map's
	apply:	fn(x: ref Xform, raw: ref RImagefile->Rawimage);
};
