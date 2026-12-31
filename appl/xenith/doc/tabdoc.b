implement Docengine;

#
# tabdoc - tables of text (CSV, TSV) for Xenith's document view
# (docengine(2)).
#
# One sheet: the rows under a header that stays at the top of the view
# as it scrolls, beside a first column that stays at its left as it is
# panned (unless it is wider than a third of it), each column as wide as what is in it, numbers to the
# right, a long cell broken into lines in its column.  A table wider
# than the window is panned, never folded.  A row that has not the
# number of fields the rest have is marked at its left edge.
#
# The text is never changed.  Where each cell is in it is kept, so
# that a cell clicked on is a place in the text (source).  csv(2) reads
# a file's fields and says neither where they were nor what was odd
# about them, so the text is read here:
#
#	what separates the fields is what divides the first lines most
#	evenly (a tab, a comma or a semicolon), whatever the file's name,
#	but a tab in a .tsv or .tab that has any;
#	a field that begins with a quote and is closed by one just before
#	a separator or the line's end is quoted, and may hold separators,
#	lines and "" for a quote; any other quote is itself;
#	in a tab-separated file a quoted field with both a tab and a
#	newline in it is not one: it is a field that begins with a quote,
#	with the rows after it up to another that ends with one.
#

include "sys.m";
	sys: Sys;

include "draw.m";
	draw: Draw;
	Display, Font, Image, Point, Rect: import draw;

include "docengine.m";

PROPFONT: con "/fonts/combined/go.14.font";

PADX: con 8;		# either side of what is in a cell
PADY: con 2;		# above and below
MARKW: con 3;		# the mark of an odd row
MAXCH: con 40;		# a column's width in digits, when there is not room for all
MAXLINES: con 20;	# of one cell; the last ends in ...
SNIFF: con 20;		# rows looked at for the separator,
SNIFFCH: con 65536;	# in so much of the text
# A sheet's height is an int, and the view's scale up to 800 percent:
# some ten million rows
MAXY: con 250000000;

Quoted, Doubled, Multi: con byte (1<<iota);	# how a cell is written

State: adt {
	src:	string;
	name:	string;
	style:	ref Style;
	font:	ref Font;	# what cw was measured in
	adv:	array of int;	# its ASCII widths
	sep:	int;

	nrow:	int;
	ncol:	int;		# the most fields in a row
	want:	int;		# the number most rows have
	hdr:	int;		# the header's row, or -1
	row:	array of int;	# each row's first cell; and one past the last's
	line:	array of int;	# the line of the text each row begins on
	c0, c1:	array of int;	# each cell in src, less its quotes
	how:	array of byte;
	cw:	array of int;	# its width on one line (its longest)

	num:	array of int;	# the columns that are all numbers
	nat:	array of int;	# the widths they would have
	x:	array of int;	# their left edges, as laid out; and the right one
	ys:	array of int;	# the rows' tops, those shown; and the end
	shown:	int;		# rows laid out
	width:	int;		# the window's
	size:	Point;
	top:	int;		# the top left of the view, as last painted
	left:	int;
	text:	string;
};

display: ref Display;
docs: array of ref State;
# an opener runs on a proc of its own, beside others and the closes
docslock: chan of int;
propfont: ref Font;

init(d: ref Display): string
{
	if(docslock == nil)
		docslock = chan[1] of int;
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	display = d;
	return nil;
}

open(data: array of byte, name: string, st: ref Style): (int, string)
{
	if(data == nil){
		err: string;
		(data, err) = readfile(name);
		if(err != nil)
			return (-1, err);
	}
	s := ref State;
	s.src = string data;
	s.name = name;
	s.style = st;
	data = nil;
	s.sep = separator(s.src, name);
	parse(s);
	shape(s);
	if((err := set(s)) != nil)
		return (-1, err);
	return (add(s), nil);
}

# ---- reading the text ----

# What separates the fields: of tab, comma and semicolon, the one that
# gives the largest part of the first rows the same number of fields.
# (A part, not a number: the wrong one finds rows inside quotes.)
separator(s, name: string): int
{
	if(len s > SNIFFCH)
		s = s[0:SNIFFCH];
	cands := array[] of {'\t', ',', ';'};
	best := -1;
	most := 0;
	for(k := 0; k < len cands; k++){
		n := array[SNIFF] of int;
		r := p := rows := 0;
		while(p < len s && r < SNIFF && rows < 4*SNIFF){
			i := 0;
			q := p;
			do{
				i++;
				(nil, nil, nil, p) = field(s, p, cands[k]);
			}while(p < len s && s[p] == cands[k] && ++p);
			if(p > q)
				rows++;
			p = endrow(s, p);
			if(i > 1)
				n[r++] = i;
		}
		score := 0;
		for(i := 0; i < r; i++){
			same := 0;
			for(j := 0; j < r; j++)
				if(n[j] == n[i])
					same++;
			if(same > score)
				score = same;
		}
		if(k == 0 && score > 0 && (suffix(name, ".tsv") || suffix(name, ".tab")))
			return '\t';
		if(rows > 0 && score * 1000 / rows > most){
			most = score * 1000 / rows;
			best = k;
		}
	}
	if(best >= 0)
		return cands[best];
	if(suffix(name, ".csv"))
		return ',';
	return '\t';
}

suffix(s, t: string): int
{
	if(len s < len t)
		return 0;
	s = s[len s - len t:];
	for(i := 0; i < len s; i++)
		if(s[i] >= 'A' && s[i] <= 'Z')
			s[i] += 'a' - 'A';
	return s == t;
}

parse(st: ref State)
{
	s := st.src;
	sep := st.sep;
	n := len s;
	ncell := nrow := 1;
	for(i := 0; i < n; i++)
		case s[i] {
		'\n' or '\r' =>
			ncell++;
			nrow++;
		* =>
			if(s[i] == sep)
				ncell++;
		}
	row := array[nrow + 1] of int;
	line := array[nrow] of int;
	c0 := array[ncell] of int;
	c1 := array[ncell] of int;
	how := array[ncell] of byte;
	r := c := ln := p := 0;
	if(n > 0 && s[0] == 16rFEFF)
		p = 1;		# a byte order mark
	while(p < n){
		row[r] = c;
		line[r++] = ln;
		for(;;){
			q := p;
			(c0[c], c1[c], how[c], p) = field(s, p, sep);
			if(int (how[c] & Multi))
				for(; q < p; q++)
					if(s[q] == '\n')
						ln++;
			c++;
			if(p >= n || s[p] != sep)
				break;
			p++;
		}
		p = endrow(s, p);
		if(p > 0 && s[p-1] == '\n')
			ln++;
	}
	row[r] = c;
	st.nrow = r;
	st.row = row;
	st.line = line;
	st.c0 = c0;
	st.c1 = c1;
	st.how = how;
}

# The field at p: where what is in it begins and ends, how it is
# written, and where it ends
field(s: string, p, sep: int): (int, int, byte, int)
{
	n := len s;
	if(p < n && s[p] == '"'){
		(e, h) := closing(s, p, sep);
		if(e >= 0)
			return (p + 1, e, h, e + 1);
	}
	q := p;
	while(p < n && s[p] != sep && s[p] != '\n' && s[p] != '\r')
		p++;
	return (q, p, byte 0, p);
}

# past the end of the row whose last field ends at p
endrow(s: string, p: int): int
{
	if(p < len s && s[p] == '\r')
		p++;
	if(p < len s && s[p] == '\n')
		p++;
	return p;
}

# The quote that closes the field whose first is at p, and how it is
# written; -1 if the field is not a quoted one
closing(s: string, p, sep: int): (int, byte)
{
	h := Quoted;
	tab := 0;
	n := len s;
	for(i := p + 1; i < n; i++)
		case s[i] {
		'"' =>
			if(i + 1 < n && s[i+1] == '"'){
				h |= Doubled;
				i++;
				continue;
			}
			if(i + 1 < n && s[i+1] != sep && s[i+1] != '\n' && s[i+1] != '\r')
				return (-1, byte 0);
			if(sep == '\t' && tab && int (h & Multi))
				return (-1, byte 0);
			return (i, h);
		'\n' or '\r' =>
			h |= Multi;
		'\t' =>
			tab = 1;
		}
	return (-1, byte 0);
}

# What is in cell c
cell(st: ref State, c: int): string
{
	t := st.src[st.c0[c]:st.c1[c]];
	if(int (st.how[c] & Doubled)){
		j := 0;
		for(i := 0; i < len t; i++){
			if(t[i] == '"')
				i++;	# the first of two
			t[j++] = t[i];
		}
		t = t[0:j];
	}
	return t;
}

fields(st: ref State, r: int): int
{
	return st.row[r+1] - st.row[r];
}

isblank(st: ref State, r: int): int
{
	c := st.row[r];
	return st.row[r+1] - c == 1 && st.c0[c] == st.c1[c];
}

# a line above or among the rows that is no row of theirs: a title, a
# note.  It is set across the columns
isnote(st: ref State, r: int): int
{
	return st.want > 1 && st.row[r+1] - st.row[r] == 1;
}

# The rows' and columns' shape: how many fields a row has, which is
# the header, which columns are numbers
shape(st: ref State)
{
	st.ncol = 0;
	for(r := 0; r < st.nrow; r++)
		if(fields(st, r) > st.ncol)
			st.ncol = fields(st, r);
	count := array[st.ncol + 1] of {* => 0};
	for(r = 0; r < st.nrow; r++)
		if(!isblank(st, r))
			count[fields(st, r)]++;
	st.want = 1;
	most := 0;
	for(n := 2; n <= st.ncol; n++)
		if(count[n] >= most && count[n] > 0){
			most = count[n];
			st.want = n;
		}
	st.hdr = -1;
	for(r = 0; r < st.nrow; r++)
		if(fields(st, r) == st.want && !isblank(st, r)){
			st.hdr = r;
			break;
		}
	# a first row of nothing but numbers is not a header
	if(st.hdr >= 0){
		words := 0;
		for(c := st.row[st.hdr]; c < st.row[st.hdr+1]; c++)
			if(st.c1[c] > st.c0[c] && !isnum(cell(st, c)))
				words++;
		if(words == 0)
			st.hdr = -1;
	}
	st.num = array[st.ncol] of {* => 0};
	for(r = 0; r < st.nrow; r++){
		if(r == st.hdr || fields(st, r) != st.want)
			continue;
		b := st.row[r];
		for(i := 0; i < st.want; i++)
			if(st.num[i] >= 0 && st.c1[b+i] > st.c0[b+i])
				if(isnum(cell(st, b+i)))
					st.num[i] = 1;
				else
					st.num[i] = -1;
	}
}

# A number as people write them: 12, -3.5, 1,234.00, $5, 12%, (40), 6e-7
isnum(s: string): int
{
	digits := 0;
	n := len s;
	if(n > 40)
		return 0;
	for(i := 0; i < n; i++)
		case s[i] {
		'0' to '9' =>
			digits++;
		'.' or ',' or ' ' or '%' or '(' or ')' or '$' or '€' or '£' or '¥' =>
			;
		'-' or '+' or '−' =>
			if(digits && s[i-1] != 'e' && s[i-1] != 'E')
				return 0;
		'e' or 'E' =>
			if(!digits || i + 1 >= n)
				return 0;
		* =>
			return 0;
		}
	return digits > 0;
}

# ---- laying out ----

set(st: ref State): string
{
	sty := st.style;
	if(sty == nil)
		sty = ref Style(800, nil, nil, nil, nil, nil, nil, 0);
	if(sty.font == nil){
		if(propfont == nil && (propfont = Font.open(display, PROPFONT)) == nil)
			propfont = Font.open(display, "*default*");
		sty.font = propfont;
	}
	if(sty.font == nil)
		return "no font";
	if(sty.fg == nil)
		sty.fg = display.black;
	if(sty.bg == nil)
		sty.bg = display.white;
	if(sty.accent == nil)
		sty.accent = sty.fg;
	if(sty.codebg == nil)
		sty.codebg = display.newimage(Rect((0, 0), (1, 1)), Draw->RGB24, 1, int 16rDDDDDDFF);
	if(sty.codebg == nil)
		sty.codebg = sty.bg;
	st.style = sty;
	if(st.font != sty.font)
		measure(st, sty.font);
	width := sty.width;
	if(width <= 0)
		width = 800;
	columns(st, width);
	rows(st);
	return nil;
}

# Each cell's width, and each column's
measure(st: ref State, f: ref Font)
{
	st.font = f;
	st.adv = array[128] of int;
	for(i := 0; i < 128; i++)
		st.adv[i] = f.width(sys->sprint("%c", shownas(i)));
	cw := array[len st.c0] of int;
	nat := array[st.ncol] of {* => 0};
	for(r := 0; r < st.nrow; r++){
		b := st.row[r];
		n := st.row[r+1] - b;
		for(i = 0; i < n; i++){
			w := 0;
			if(st.c1[b+i] > st.c0[b+i])
				w = textwidth(st, cell(st, b+i));
			cw[b+i] = w;
			if(w > nat[i] && !(n == 1 && st.want > 1))
				nat[i] = w;
		}
	}
	for(i = 0; i < st.ncol; i++)
		if(nat[i] < st.adv['0'])
			nat[i] = st.adv['0'];
	st.cw = cw;
	st.nat = nat;
}

# A control character in a cell shows as a blank
shownas(c: int): int
{
	if(c < ' ' || c == 16r7F)
		return ' ';
	return c;
}

runewidth(st: ref State, c: int): int
{
	if(c < 128)
		return st.adv[c];
	return st.font.width(sys->sprint("%c", c));
}

# the width of the longest line of t
textwidth(st: ref State, t: string): int
{
	adv := st.adv;
	w := most := 0;
	for(i := 0; i < len t; i++){
		c := t[i];
		if(c == '\n'){
			if(w > most)
				most = w;
			w = 0;
		}else if(c < 128)
			w += adv[c];
		else{
			# the rest of the line's characters past ASCII at once
			for(j := i + 1; j < len t && t[j] >= 128; j++)
				;
			w += st.font.width(t[i:j]);
			i = j - 1;
		}
	}
	if(w > most)
		most = w;
	return most;
}

# The columns' places: as wide as they would be if there is room; if
# not, none wider than MAXCH digits, and what room that leaves shared
# among those that want it
columns(st: ref State, width: int)
{
	n := st.ncol;
	w := array[n] of int;
	total := MARKW;
	for(i := 0; i < n; i++){
		w[i] = st.nat[i];
		total += w[i] + 2*PADX;
		if(total > MAXY)
			total = MAXY;
	}
	if(total > width){
		cap := MAXCH * st.adv['0'];
		total = MARKW;
		for(i = 0; i < n; i++){
			if(w[i] > cap)
				w[i] = cap;
			total += w[i] + 2*PADX;
			if(total > MAXY)
				total = MAXY;
		}
		while(total < width){
			k := 0;
			for(i = 0; i < n; i++)
				if(w[i] < st.nat[i])
					k++;
			if(k == 0)
				break;
			each := (width - total) / k;
			if(each == 0)
				break;
			for(i = 0; i < n; i++)
				if(w[i] < st.nat[i]){
					d := st.nat[i] - w[i];
					if(d > each)
						d = each;
					w[i] += d;
					total += d;
				}
		}
	}
	x := array[n + 1] of int;
	x[0] = MARKW;
	for(i = 0; i < n; i++)
		if((x[i+1] = x[i] + w[i] + 2*PADX) > MAXY)
			x[i+1] = x[i];		# past what a sheet can be
	st.x = x;
	st.width = width;
	st.size.x = width;
	if(x[n] > width)
		st.size.x = x[n];
}

# where a note ends: the window's edge, and never short of the first
# column's
noteright(st: ref State): int
{
	if(st.width > st.x[1])
		return st.width;
	return st.x[1];
}

# the room for what is in the i'th cell of row r
room(st: ref State, r, i: int): int
{
	if(isnote(st, r))
		return noteright(st) - st.x[0] - 2*PADX;
	return st.x[i+1] - st.x[i] - 2*PADX;
}

rows(st: ref State)
{
	fh := st.font.height;
	ys := array[st.nrow + 1] of int;
	y := 0;
	for(r := 0; r < st.nrow && y < MAXY; r++){
		ys[r] = y;
		most := 1;
		b := st.row[r];
		n := st.row[r+1] - b;
		for(i := 0; i < n; i++)
			if(int (st.how[b+i] & Multi) || st.cw[b+i] > room(st, r, i)){
				k := len lines(st, cell(st, b+i), room(st, r, i));
				if(k > most)
					most = k;
			}
		y += most * fh + 2*PADY + 1;
	}
	ys[r] = y;
	st.ys = ys;
	st.shown = r;
	if(r < st.nrow)
		y += fh + 2*PADY;	# for what is said of the rest
	if(y == 0)
		y = fh + 2*PADY;
	st.size.y = y;
}

# t broken into lines no wider than w: at its newlines, between words,
# and inside a word only if it is wider than that alone
lines(st: ref State, t: string, w: int): array of string
{
	l: list of string;
	n := 0;
	start := x := 0;
	space := -1;
	for(i := 0; i <= len t && n < MAXLINES; ){
		if(i == len t || t[i] == '\n'){
			l = t[start:i] :: l;
			n++;
			start = ++i;
			x = 0;
			space = -1;
			continue;
		}
		d := runewidth(st, t[i]);
		if(x + d > w && i > start){
			end := i;
			next := i;
			if(t[i] == ' ')
				next = i + 1;
			else if(space > start){
				end = space;
				next = space + 1;
			}
			l = t[start:end] :: l;
			n++;
			start = i = next;
			x = 0;
			space = -1;
			continue;
		}
		if(t[i] == ' ')
			space = i;
		x += d;
		i++;
	}
	if(start < len t && l != nil)
		l = cut(st, hd l, w) :: tl l;
	a := array[n] of string;
	for(; l != nil; l = tl l)
		a[--n] = hd l;
	return a;
}

# s ending in ..., within w
cut(st: ref State, s: string, w: int): string
{
	w -= runewidth(st, '…');
	x := 0;
	for(i := 0; i < len s; i++)
		if((x += runewidth(st, s[i])) > w)
			break;
	return s[0:i] + "…";
}

# The last row whose top is at or above y
rowat(st: ref State, y: int): int
{
	lo := 0;
	hi := st.shown - 1;
	while(lo < hi){
		m := (lo + hi + 1) / 2;
		if(st.ys[m] <= y)
			lo = m;
		else
			hi = m - 1;
	}
	return lo;
}

rowheight(st: ref State, r: int): int
{
	return st.ys[r+1] - st.ys[r];
}

# whether the first column is held at the left of the view, its own
# place being past it
held(st: ref State): int
{
	return st.left > 0 && st.want > 1 && st.x[1] <= st.width / 3;
}

# ---- drawing ----

paint(h: int, n: int, nil: int, dst: ref Image, r: Rect, org: Point): string
{
	st := get(h);
	if(st == nil || n != 0)
		return "no such sheet";
	if(r.dx() <= 0 || r.dy() <= 0)
		return nil;
	sty := st.style;
	# painted at (0,0), not where it is on the sheet: the draw device
	# takes no image whose top times its width is past 32 bits
	strip := Rect((0, 0), r.size());
	bottom := org.y + strip.max.y;
	im := display.newimage(strip, Draw->RGB24, 0, Draw->Nofill);
	if(im == nil)
		return sys->sprint("no image memory for a strip %d by %d", strip.dx(), strip.dy());
	st.top = org.y;
	st.left = org.x;
	im.draw(strip, sty.bg, nil, Point(0, 0));
	if(st.shown > 0){
		for(i := rowat(st, org.y); i < st.shown && st.ys[i] < bottom; i++)
			drawrow(st, im, i, st.ys[i] - org.y, strip);
		if(st.shown < st.nrow && st.ys[st.shown] < bottom)
			im.text(Point(PADX, st.ys[st.shown] - org.y + PADY), sty.accent, Point(0, 0), st.font,
				sys->sprint("%d more rows are in the text", st.nrow - st.shown));
		# the header, where it is or at the top of the view
		if(st.hdr >= 0 && st.hdr < st.shown){
			y := st.ys[st.hdr] - org.y;
			if(y < 0)
				y = 0;
			if(y < strip.max.y){
				hh := rowheight(st, st.hdr);
				im.draw(Rect((strip.min.x, y), (strip.max.x, y + hh)), sty.codebg, nil, Point(0, 0));
				drawrow(st, im, st.hdr, y, strip);
				im.draw(Rect((strip.min.x, y + hh - 1), (strip.max.x, y + hh)), sty.accent, nil, Point(0, 0));
			}
		}
	}
	dst.draw(r, im, nil, Point(0, 0));
	return nil;
}

# Row r with its top at y of the strip, which is what is right of st.left
drawrow(st: ref State, im: ref Image, r, y: int, strip: Rect)
{
	sty := st.style;
	hh := rowheight(st, r);
	im.draw(Rect((strip.min.x, y + hh - 1), (strip.max.x, y + hh)), sty.codebg, nil, Point(0, 0));
	n := fields(st, r);
	note := isnote(st, r);
	# a title above the header is not an odd row
	if(n != st.want && !isblank(st, r) && !(note && r < st.hdr))
		im.draw(Rect((-st.left, y), (MARKW - st.left, y + hh - 1)), sty.accent, nil, Point(0, 0));
	if(note || !held(st)){
		drawcells(st, im, r, 0, n, y, -st.left, strip);
		return;
	}
	drawcells(st, im, r, 1, n, y, -st.left, strip);
	hr := Rect((0, y), (st.x[1], y + hh - 1));
	bg := sty.bg;
	if(r == st.hdr)
		bg = sty.codebg;
	im.draw(hr, bg, nil, Point(0, 0));
	if(n != st.want && !isblank(st, r))
		im.draw(Rect(hr.min, (hr.min.x + MARKW, hr.max.y)), sty.accent, nil, Point(0, 0));
	drawcells(st, im, r, 0, 1, y, 0, strip);
	im.draw(Rect((hr.max.x - 1, y), (hr.max.x, y + hh)), sty.accent, nil, Point(0, 0));
}

# Cells i to n of row r, whose top is at y, dx to the right of their
# place on the sheet
drawcells(st: ref State, im: ref Image, r, i, n, y, dx: int, strip: Rect)
{
	sty := st.style;
	hh := rowheight(st, r);
	b := st.row[r];
	note := isnote(st, r);
	for(; i < n; i++){
		if(!note){
			if(st.x[i+1] + dx <= strip.min.x)
				continue;
			if(st.x[i] + dx >= strip.max.x)
				break;
			im.draw(Rect((st.x[i+1] + dx - 1, y), (st.x[i+1] + dx, y + hh)), sty.codebg, nil, Point(0, 0));
		}
		if(st.c1[b+i] == st.c0[b+i])
			continue;
		w := room(st, r, i);
		l := lines(st, cell(st, b+i), w);
		ty := y + PADY;
		for(k := 0; k < len l; k++){
			s := l[k];
			for(j := 0; j < len s; j++)
				if(s[j] < ' ' || s[j] == 16r7F)
					s[j] = ' ';
			tx := st.x[i] + dx + PADX;
			if(!note && st.num[i] > 0)
				tx += w - st.font.width(s);
			im.text(Point(tx, ty), sty.fg, Point(0, 0), st.font, s);
			ty += st.font.height;
		}
	}
}

# ---- what is where ----

cellrect(st: ref State, r, i: int): Rect
{
	x1 := st.x[i+1];
	if(isnote(st, r))
		x1 = noteright(st);
	return Rect((st.x[i], st.ys[r]), (x1, st.ys[r+1] - 1));
}

# The row and field at p, the header being at the top of the view once
# its own place is above it; -1 for none
cellat(st: ref State, p: Point): (int, int)
{
	if(st.shown == 0 || p.y < 0 || p.y >= st.ys[st.shown])
		return (-1, -1);
	r := rowat(st, p.y);
	if(st.hdr >= 0 && st.hdr < st.shown && st.ys[st.hdr] < st.top &&
	   p.y >= st.top && p.y < st.top + rowheight(st, st.hdr))
		r = st.hdr;
	if(isnote(st, r))
		return (r, 0);
	if(held(st) && p.x >= st.left && p.x < st.left + st.x[1])
		return (r, 0);
	n := fields(st, r);
	for(i := 0; i < n; i++)
		if(p.x >= st.x[i] && p.x < st.x[i+1])
			return (r, i);
	return (-1, -1);
}

source(h: int, n: int, p: Point): (ref Run, int, int)
{
	st := get(h);
	if(st == nil || n != 0)
		return (nil, -1, -1);
	(r, i) := cellat(st, p);
	if(r < 0)
		return (nil, -1, -1);
	c := st.row[r] + i;
	return (ref Run(cell(st, c), cellrect(st, r, i)), st.c0[c], st.c1[c]);
}

placed(h: int, q: int): (int, ref Run, int, int)
{
	st := get(h);
	if(st == nil || st.shown == 0 || q < 0)
		return (-1, nil, -1, -1);
	# the last row, and in it the last cell, to begin at or before q
	lo := 0;
	hi := st.shown - 1;
	while(lo < hi){
		m := (lo + hi + 1) / 2;
		if(st.c0[st.row[m]] <= q)
			lo = m;
		else
			hi = m - 1;
	}
	for(i := fields(st, lo) - 1; i > 0; i--)
		if(st.c0[st.row[lo] + i] <= q)
			break;
	c := st.row[lo] + i;
	if(q < st.c0[c] || q > st.c1[c])
		return (-1, nil, -1, -1);
	return (0, ref Run(cell(st, c), cellrect(st, lo, i)), st.c0[c], st.c1[c]);
}

# The cells, as the words of the table
runs(h: int, n: int): array of Run
{
	st := get(h);
	if(st == nil || n != 0)
		return nil;
	k := 0;
	last := st.row[st.shown];
	for(c := 0; c < last; c++)
		if(st.c1[c] > st.c0[c])
			k++;
	a := array[k] of Run;
	k = 0;
	for(r := 0; r < st.shown; r++)
		for(i := 0; i < fields(st, r); i++){
			c = st.row[r] + i;
			if(st.c1[c] > st.c0[c])
				a[k++] = Run(cell(st, c), cellrect(st, r, i));
		}
	return a;
}

# A line of the text and the row it is in.  The top of the view is
# under the header, once that is past
lineto(h: int, l: int): (int, int)
{
	st := get(h);
	if(st == nil || st.shown == 0)
		return (0, 0);
	lo := 0;
	hi := st.shown - 1;
	while(lo < hi){
		m := (lo + hi + 1) / 2;
		if(st.line[m] <= l)
			lo = m;
		else
			hi = m - 1;
	}
	y := st.ys[lo];
	if(st.hdr >= 0 && lo > st.hdr)
		y -= rowheight(st, st.hdr);
	return (0, y);
}

lineat(h: int, nil: int, y: int): int
{
	st := get(h);
	if(st == nil || st.shown == 0)
		return 0;
	if(st.hdr >= 0 && st.hdr < st.shown && y > st.ys[st.hdr])
		y += rowheight(st, st.hdr);
	return st.line[rowat(st, y)];
}

# The table with one row a line and a tab between fields, whatever the
# file has: a tab or a newline inside a field is a blank
text(h: int): string
{
	st := get(h);
	if(st == nil)
		return nil;
	if(st.text != nil || st.nrow == 0)
		return st.text;
	b := array[len st.src + 1024] of byte;
	k := 0;
	for(r := 0; r < st.nrow; r++){
		s := "";
		for(c := st.row[r]; c < st.row[r+1]; c++){
			if(c > st.row[r])
				s[len s] = '\t';
			t := cell(st, c);
			for(i := 0; i < len t; i++)
				if(t[i] == '\t' || t[i] == '\n' || t[i] == '\r')
					t[i] = ' ';
			s += t;
		}
		s[len s] = '\n';
		a := array of byte s;
		if(k + len a > len b){
			nb := array[2 * len b + len a] of byte;
			nb[0:] = b[0:k];
			b = nb;
		}
		b[k:] = a;
		k += len a;
	}
	st.text = string b[0:k];
	return st.text;
}

sheettext(h: int, n: int): string
{
	if(n != 0)
		return nil;
	return text(h);
}

# A cell that is a web address is a link to it
isurl(s: string): int
{
	return (len s > 7 && s[0:7] == "http://" || len s > 8 && s[0:8] == "https://") && !blankin(s);
}

blankin(s: string): int
{
	for(i := 0; i < len s; i++)
		if(s[i] <= ' ')
			return 1;
	return 0;
}

links(h: int): array of Link
{
	st := get(h);
	if(st == nil)
		return nil;
	l: list of Link;
	n := 0;
	for(r := 0; r < st.shown; r++)
		for(i := 0; i < fields(st, r); i++){
			c := st.row[r] + i;
			if(st.c1[c] - st.c0[c] > 7 && st.src[st.c0[c]] == 'h' && isurl(t := cell(st, c))){
				l = Link(0, cellrect(st, r, i), t) :: l;
				n++;
			}
		}
	a := array[n] of Link;
	for(; l != nil; l = tl l)
		a[--n] = hd l;
	return a;
}

# The cells that have s in them
find(h, n: int, s: string): (int, array of Rect)
{
	st := get(h);
	if(st == nil || n != 0 || s == nil)
		return (1, nil);
	a := array[64] of Rect;
	k := 0;
	for(r := 0; r < st.shown; r++)
		for(i := 0; i < fields(st, r); i++){
			c := st.row[r] + i;
			if(st.c1[c] - st.c0[c] < len s)
				continue;
			if(int (st.how[c] & Doubled)){
				t := cell(st, c);
				if(!within(t, 0, len t, s))
					continue;
			}else if(!within(st.src, st.c0[c], st.c1[c], s))
				continue;
			if(k == len a){
				b := array[2*k] of Rect;
				b[0:] = a;
				a = b;
			}
			a[k++] = cellrect(st, r, i);
		}
	return (1, a[0:k]);
}

# whether s, in lower case, is in t[p:q]
within(t: string, p, q: int, s: string): int
{
	n := len s;
	f := s[0];
	for(q -= n; p <= q; p++){
		c := t[p];
		if(c >= 'A' && c <= 'Z')
			c += 'a' - 'A';
		if(c != f)
			continue;
		for(i := 1; i < n; i++){
			c = t[p+i];
			if(c >= 'A' && c <= 'Z')
				c += 'a' - 'A';
			if(c != s[i])
				break;
		}
		if(i >= n)
			return 1;
	}
	return 0;
}

linkat(h: int, n: int, p: Point): string
{
	(w, nil, nil) := source(h, n, p);
	if(w != nil && isurl(w.text))
		return w.text;
	return nil;
}

# ---- the rest of an engine ----

nsheets(h: int): int
{
	return get(h) != nil;
}

sheetsize(h: int, n: int): Point
{
	st := get(h);
	if(st == nil || n != 0)
		return Point(0, 0);
	return st.size;
}

restyle(h: int, sty: ref Style): string
{
	st := get(h);
	if(st == nil)
		return "no document";
	st.style = sty;
	return set(st);
}

scalable(nil: int): int
{
	return 0;
}

# the header
pinned(nil: int): int
{
	return 1;
}

viewing(nil: int, nil: int, nil: int)
{
}

commands(nil: int): list of string
{
	return nil;
}

command(nil: int, cmd, nil: string): string
{
	return "unknown command " + cmd;
}

events(nil: int): chan of string
{
	return nil;
}

name(nil: int): string
{
	return nil;
}

click(nil: int, nil: int, nil: Point): string
{
	return nil;
}

key(nil: int, nil: int): string
{
	return nil;
}

files(nil: int): string
{
	return nil;
}

add(s: ref State): int
{
	docslock <-= 1;
	for(h := 0; h < len docs; h++)
		if(docs[h] == nil)
			break;
	if(h == len docs){
		n := array[len docs + 4] of ref State;
		n[0:] = docs;
		docs = n;
	}
	docs[h] = s;
	<-docslock;
	return h;
}

close(h: int)
{
	docslock <-= 1;
	if(h >= 0 && h < len docs)
		docs[h] = nil;
	<-docslock;
}

get(h: int): ref State
{
	d := docs;
	if(h < 0 || h >= len d)
		return nil;
	return d[h];
}

readfile(path: string): (array of byte, string)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return (nil, sys->sprint("cannot read %s: %r", path));
	b := array[65536] of byte;
	n := 0;
	while((m := sys->read(fd, b[n:], len b - n)) > 0){
		n += m;
		if(n == len b){
			nb := array[2 * len b] of byte;
			nb[0:] = b;
			b = nb;
		}
	}
	if(m < 0)
		return (nil, sys->sprint("cannot read %s: %r", path));
	return (b[0:n], nil);
}
