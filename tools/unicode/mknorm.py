#!/usr/bin/env python3
# mknorm.py - lib/js/normalize, the data String.prototype.normalize
# reads (appl/lib/js/jsstring.b), from the Unicode Character Database.
#
#	mknorm.py UCDDIR > lib/js/normalize
#
# UCDDIR holds UnicodeData.txt and DerivedNormalizationProps.txt of the
# version below (https://www.unicode.org/Public/17.0.0/ucd/), checked by
# their SHA-256: lib/js/unicode is Unicode 17.0 too.
#
# The lines, code points in hex:
#	c CP CCC	a canonical combining class that is not 0
#	d CP CP...	the full canonical decomposition (NFD of the character)
#	k CP CP...	the full compatibility decomposition, where it is not d's
#	m A B C		A followed by B composes to C (a primary composite)
# Hangul syllables are not listed: they are decomposed and composed by
# arithmetic (Unicode §3.12).

import hashlib, os, sys

SHA = {
	'UnicodeData.txt': '2e1efc1dcb59c575eedf5ccae60f95229f706ee6d031835247d843c11d96470c',
	'DerivedNormalizationProps.txt': '71fd6a206a2c0cdd41feb6b7f656aa31091db45e9cedc926985d718397f9e488',
}

def read(d, name):
	b = open(os.path.join(d, name), 'rb').read()
	h = hashlib.sha256(b).hexdigest()
	if h != SHA[name]:
		sys.exit('mknorm: %s: sha256 %s, not %s' % (name, h, SHA[name]))
	return b.decode('utf-8')

def main():
	d = sys.argv[1]
	ccc = {}
	raw = {}	# cp -> (compat, [cps])
	for ln in read(d, 'UnicodeData.txt').splitlines():
		f = ln.split(';')
		cp = int(f[0], 16)
		if 0xAC00 <= cp <= 0xD7A3:
			continue
		if int(f[3]):
			ccc[cp] = int(f[3])
		if f[5]:
			p = f[5].split()
			compat = p[0].startswith('<')
			if compat:
				p = p[1:]
			raw[cp] = (compat, [int(x, 16) for x in p])
	excl = set()
	for ln in read(d, 'DerivedNormalizationProps.txt').splitlines():
		ln = ln.split('#')[0].strip()
		if not ln:
			continue
		f = [x.strip() for x in ln.split(';')]
		if f[1] != 'Full_Composition_Exclusion':
			continue
		if '..' in f[0]:
			a, b = f[0].split('..')
			excl.update(range(int(a, 16), int(b, 16) + 1))
		else:
			excl.add(int(f[0], 16))

	def full(cp, compat):
		r = raw.get(cp)
		if r is None or (r[0] and not compat):
			return [cp]
		out = []
		for x in r[1]:
			out += full(x, compat)
		return out

	w = sys.stdout.write
	w('# Unicode 17.0 normalization data for String.prototype.normalize, made by\n')
	w('# tools/unicode/mknorm.py from UnicodeData and DerivedNormalizationProps.\n')
	w('# c cp ccc; d cp canonical...; k cp compatibility...; m a b composite\n')
	for cp in sorted(ccc):
		w('c %x %d\n' % (cp, ccc[cp]))
	for cp in sorted(raw):
		dc = full(cp, False)
		if dc != [cp]:
			w('d %x %s\n' % (cp, ' '.join('%x' % x for x in dc)))
		kc = full(cp, True)
		if kc != dc:
			w('k %x %s\n' % (cp, ' '.join('%x' % x for x in kc)))
	for cp in sorted(raw):
		compat, p = raw[cp]
		if not compat and len(p) == 2 and cp not in excl:
			w('m %x %x %x\n' % (p[0], p[1], cp))

main()
