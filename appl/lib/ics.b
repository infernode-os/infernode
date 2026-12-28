implement Ics;

#
# ics - iCalendar (RFC 5545) parsing and recurrence expansion.
# See module/ics.m for the contract and the supported RRULE subset.
#
# Time model: "naive" seconds are tm2epoch with tzoff=0 — pure
# wall-clock arithmetic with no zone. Recurrence steps happen in
# naive space (a 09:00 meeting stays 09:00 across a DST change),
# then each occurrence is resolved to a real epoch through the
# local zone. Events whose DTSTART carried Z recur in UTC instead.
#

include "sys.m";
	sys: Sys;

include "daytime.m";
	daytime: Daytime;
	Tm: import daytime;

include "ics.m";

DAY: con 86400;
MAXITER: con 50000;	# runaway-RRULE bound
MAXINTERVAL: con 1000;	# an RRULE's INTERVAL; a larger one is not expanded
MAXYEAR: con 2037;	# the last whole year a 32-bit int of seconds holds
MAXTIME: con 2145916799;	# 2037-12-31T23:59:59

dmsize := array[] of {31,28,31,30,31,30,31,31,30,31,30,31};

init(): string
{
	sys = load Sys Sys->PATH;
	daytime = load Daytime Daytime->PATH;
	if(daytime == nil)
		return "cannot load " + Daytime->PATH;
	return nil;
}

leapyear(y: int): int
{
	return (y % 4 == 0 && y % 100 != 0) || y % 400 == 0;
}

daysin(mon, year: int): int
{
	if(mon == 1 && leapyear(year))
		return 29;
	return dmsize[mon];
}

#
# Naive <-> real conversion through the local zone. tm2epoch
# subtracts tm.tzoff, so a Tm with tzoff=0 yields naive seconds.
#

mktm(year, mon, mday, hour, min, sec: int): ref Tm
{
	t := ref Tm(sec, min, hour, mday, mon, year - 1900, 0, 0, "", 0);
	return t;
}

naive2real(naive: int): int
{
	off := daytime->local(naive).tzoff;
	rt := naive - off;
	off2 := daytime->local(rt).tzoff;
	if(off2 != off)
		rt = naive - off2;
	return rt;
}

real2naive(rt: int): int
{
	return rt + daytime->local(rt).tzoff;
}

#
# Line unfolding: a line beginning with SP or HT continues the
# previous line (RFC 5545 §3.1). Tolerates LF-only input.
#

unfold(data: string): list of string
{
	lines: list of string;
	cur := "";
	line := "";
	for(i := 0; i < len data; i++) {
		c := data[i];
		if(c == '\r')
			continue;
		if(c == '\n') {
			if(i + 1 < len data && (data[i+1] == ' ' || data[i+1] == '\t')) {
				cur += line;
				line = "";
				i++;	# swallow the fold marker
				continue;
			}
			if(cur + line != "")
				lines = (cur + line) :: lines;
			cur = "";
			line = "";
			continue;
		}
		line[len line] = c;
	}
	if(cur + line != "")
		lines = (cur + line) :: lines;
	# reverse into original order
	rev: list of string;
	for(; lines != nil; lines = tl lines)
		rev = hd lines :: rev;
	return rev;
}

#
# Split a content line into (NAME, params, value). The ':' separator
# is the first colon outside a double-quoted param value.
#

splitline(line: string): (string, string, string)
{
	inq := 0;
	for(i := 0; i < len line; i++) {
		c := line[i];
		if(c == '"')
			inq = !inq;
		else if(c == ':' && !inq) {
			namepart := line[0:i];
			value := line[i+1:];
			name := namepart;
			params := "";
			for(j := 0; j < len namepart; j++)
				if(namepart[j] == ';') {
					name = namepart[0:j];
					params = namepart[j+1:];
					break;
				}
			return (toupper(name), toupper(params), value);
		}
	}
	return ("", "", "");
}

toupper(s: string): string
{
	r := "";
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c >= 'a' && c <= 'z')
			c += 'A' - 'a';
		r[len r] = c;
	}
	return r;
}

# Unescape TEXT values (RFC 5545 §3.3.11).
unescape(s: string): string
{
	r := "";
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c == '\\' && i + 1 < len s) {
			i++;
			case s[i] {
			'n' or 'N' =>	r[len r] = '\n';
			* =>		r[len r] = s[i];
			}
		} else
			r[len r] = c;
	}
	return r;
}

hasparam(params, want: string): int
{
	# params is ;-joined KEY=VAL[,VAL...] — substring match on a
	# full KEY=VAL token.
	for(l := splitsep(params, ';'); l != nil; l = tl l)
		if(hd l == want)
			return 1;
	return 0;
}

splitsep(s: string, sep: int): list of string
{
	parts: list of string;
	cur := "";
	for(i := 0; i < len s; i++) {
		if(s[i] == sep) {
			parts = cur :: parts;
			cur = "";
		} else
			cur[len cur] = s[i];
	}
	parts = cur :: parts;
	rev: list of string;
	for(; parts != nil; parts = tl parts)
		rev = hd parts :: rev;
	return rev;
}

digits(s: string, i, n: int): int
{
	if(i + n > len s)
		return -1;
	v := 0;
	for(j := i; j < i + n; j++) {
		if(s[j] < '0' || s[j] > '9')
			return -1;
		v = v * 10 + (s[j] - '0');
	}
	return v;
}

#
# Date / date-time values. Returns (epoch, allday, isutc, err).
#

parsedt(v: string): (int, int, int, string)
{
	y := digits(v, 0, 4);
	mo := digits(v, 4, 2);
	d := digits(v, 6, 2);
	if(y < 0 || mo < 1 || mo > 12 || d < 1 || d > 31)
		return (0, 0, 0, "bad date: " + v);
	if(len v == 8) {
		naive := daytime->tm2epoch(mktm(y, mo - 1, d, 0, 0, 0));
		return (naive2real(naive), 1, 0, nil);
	}
	if(len v < 15 || v[8] != 'T')
		return (0, 0, 0, "bad date-time: " + v);
	h := digits(v, 9, 2);
	mi := digits(v, 11, 2);
	s := digits(v, 13, 2);
	if(h < 0 || h > 23 || mi < 0 || mi > 59 || s < 0 || s > 60)
		return (0, 0, 0, "bad time: " + v);
	naive := daytime->tm2epoch(mktm(y, mo - 1, d, h, mi, s));
	if(len v > 15 && v[15] == 'Z')
		return (naive, 0, 1, nil);	# naive with tzoff=0 IS the UTC epoch
	return (naive2real(naive), 0, 0, nil);
}

parsedatetime(v: string): (int, int, string)
{
	(t, allday, nil, err) := parsedt(v);
	return (t, allday, err);
}

# ISO 8601 duration: [+-]P[nW][nD][T[nH][nM][nS]]. Returns seconds.
parsedur(v: string): int
{
	sign := 1;
	i := 0;
	if(i < len v && (v[i] == '+' || v[i] == '-')) {
		if(v[i] == '-')
			sign = -1;
		i++;
	}
	if(i >= len v || v[i] != 'P')
		return 0;
	i++;
	secs := 0;
	intime := 0;
	num := 0;
	for(; i < len v; i++) {
		c := v[i];
		if(c == 'T') {
			intime = 1;
			num = 0;
		} else if(c >= '0' && c <= '9')
			num = num * 10 + (c - '0');
		else {
			case c {
			'W' =>	secs += num * 7 * DAY;
			'D' =>	secs += num * DAY;
			'H' =>	secs += num * 3600;
			'M' =>	if(intime) secs += num * 60;
			'S' =>	secs += num;
			}
			num = 0;
		}
	}
	return sign * secs;
}

#
# parse — walk unfolded lines, collect VEVENTs.
#

parse(data: string): (list of ref Event, string)
{
	events: list of ref Event;
	inevent := 0;
	depth := 0;	# non-VEVENT component nesting (VALARM inside VEVENT, ...)

	uid, summary, location, description, rrule, status: string;
	dtstart := 0;
	dtend := 0;
	dur := 0;
	allday := 0;
	isutc := 0;
	havestart := 0;
	haveend := 0;
	havedur := 0;

	for(lines := unfold(data); lines != nil; lines = tl lines) {
		(name, params, value) := splitline(hd lines);
		if(name == "")
			continue;
		if(name == "BEGIN") {
			if(toupper(value) == "VEVENT" && !inevent) {
				inevent = 1;
				uid = nil;
				summary = nil;
				location = nil;
				description = nil;
				rrule = nil;
				status = nil;
				dtstart = 0;
				dtend = 0;
				dur = 0;
				allday = 0;
				isutc = 0;
				havestart = 0;
				haveend = 0;
				havedur = 0;
			} else if(inevent)
				depth++;
			continue;
		}
		if(name == "END") {
			if(inevent && depth > 0) {
				depth--;
				continue;
			}
			if(toupper(value) == "VEVENT" && inevent) {
				inevent = 0;
				if(!havestart)
					continue;	# an event without DTSTART is unusable
				if(!haveend) {
					if(havedur)
						dtend = dtstart + dur;
					else if(allday)
						dtend = dtstart + DAY;
					else
						dtend = dtstart;
				}
				e := ref Event(uid, summary, location, description,
					dtstart, dtend, allday, rrule, status, isutc);
				events = e :: events;
			}
			continue;
		}
		if(!inevent || depth > 0)
			continue;

		case name {
		"UID" =>
			uid = value;
		"SUMMARY" =>
			summary = unescape(value);
		"LOCATION" =>
			location = unescape(value);
		"DESCRIPTION" =>
			description = unescape(value);
		"STATUS" =>
			status = toupper(value);
		"RRULE" =>
			rrule = toupper(value);
		"DTSTART" =>
			(t, ad, utc, err) := parsedt(value);
			if(err != nil)
				return (nil, err);
			if(hasparam(params, "VALUE=DATE"))
				ad = 1;
			dtstart = t;
			allday = ad;
			isutc = utc;
			havestart = 1;
		"DTEND" or "DUE" =>
			(t, nil, nil, err) := parsedt(value);
			if(err != nil)
				return (nil, err);
			dtend = t;
			haveend = 1;
		"DURATION" =>
			dur = parsedur(value);
			havedur = 1;
		}
	}

	rev: list of ref Event;
	for(; events != nil; events = tl events)
		rev = hd events :: rev;
	return (rev, nil);
}

#
# RRULE expansion.
#

Rule: adt {
	freq:       string;	# DAILY WEEKLY MONTHLY YEARLY
	interval:   int;
	count:      int;	# 0 = unset
	until:      int;	# real epoch, 0 = unset
	byday:      int;	# bitmask, bit 0 = SU .. bit 6 = SA; 0 = unset
	bymonthday: int;	# 0 = unset
	bymonth:    int;	# 1..12, 0 = unset
	wkst:       int;	# the day a week begins, 0 = Sunday
};

daynames := array[] of {"SU", "MO", "TU", "WE", "TH", "FR", "SA"};

# A number of an RRULE: digits only, an optional sign, at most nine
# digits (so it cannot wrap an int). Returns (value, ok).
rnum(s: string): (int, int)
{
	neg := 0;
	i := 0;
	if(len s > 0 && (s[0] == '-' || s[0] == '+')) {
		neg = s[0] == '-';
		i = 1;
	}
	if(i >= len s || len s - i > 9)
		return (0, 0);
	v := 0;
	for(; i < len s; i++) {
		if(s[i] < '0' || s[i] > '9')
			return (0, 0);
		v = v * 10 + (s[i] - '0');
	}
	if(neg)
		v = -v;
	return (v, 1);
}

# Returns nil for a rule whose numbers are not ones this module
# expands: an INTERVAL that is no number, under 1 or over MAXINTERVAL,
# a COUNT that is no number or negative, a BYMONTHDAY outside 1..31;
# and for one that chooses its days in a way it does not follow (it was
# expanded without that part, on days that are not the event's).
# The event then has its DTSTART alone (see occurrences).
parserrule(s: string): ref Rule
{
	r := ref Rule("", 1, 0, 0, 0, 0, 0, 1);
	ok: int;
	for(parts := splitsep(s, ';'); parts != nil; parts = tl parts) {
		p := hd parts;
		eq := -1;
		for(i := 0; i < len p; i++)
			if(p[i] == '=') {
				eq = i;
				break;
			}
		if(eq < 0)
			continue;
		key := p[0:eq];
		val := p[eq+1:];
		case key {
		"FREQ" =>
			r.freq = val;
		"INTERVAL" =>
			(r.interval, ok) = rnum(val);
			if(!ok || r.interval < 1 || r.interval > MAXINTERVAL)
				return nil;
		"COUNT" =>
			(r.count, ok) = rnum(val);
			if(!ok || r.count < 0)
				return nil;
			if(r.count > MAXITER)
				r.count = MAXITER;	# never reached: the loops stop first
		"UNTIL" =>
			(t, nil, nil, err) := parsedt(val);
			if(err == nil)
				r.until = t;
		"BYDAY" =>
			for(dl := splitsep(val, ','); dl != nil; dl = tl dl) {
				d := hd dl;
				# strip a leading ordinal (e.g. 2MO, -1FR);
				# the ordinal itself is not honoured.
				for(k := 0; k < len d; k++)
					if(!(d[k] == '-' || d[k] == '+' || (d[k] >= '0' && d[k] <= '9'))) {
						d = d[k:];
						break;
					}
				for(w := 0; w < 7; w++)
					if(d == daynames[w])
						r.byday |= 1 << w;
			}
		"BYMONTHDAY" =>
			# one day of the month, counted from its start; a
			# list, or a day counted from the end, is not expanded
			(r.bymonthday, ok) = rnum(val);
			if(!ok || r.bymonthday < 1 || r.bymonthday > 31)
				return nil;
		"BYMONTH" =>
			(r.bymonth, ok) = rnum(val);
			if(!ok || r.bymonth < 1 || r.bymonth > 12)
				return nil;
		"WKST" =>
			for(w := 0; w < 7; w++)
				if(val == daynames[w])
					r.wkst = w;
		"BYSETPOS" or "BYWEEKNO" or "BYYEARDAY" =>
			return nil;
		}
	}
	if(r.byday != 0 && r.freq != "WEEKLY")
		return nil;
	if(r.bymonth != 0 && r.freq != "YEARLY")
		return nil;
	return r;
}

# Weekday of a naive time, 0 = Sunday. Epoch day 0 was a Thursday.
naivewday(naive: int): int
{
	return ((naive / DAY) + 4) % 7;
}

occurrences(e: ref Event, t0, t1: int): list of int
{
	out: list of int;
	r: ref Rule;
	if(e.rrule != nil)
		r = parserrule(e.rrule);
	# No rule, a rule with numbers this module does not expand, or a
	# start outside the times an int holds: the start alone.
	if(r == nil || e.dtstart < 0 || e.dtstart > MAXTIME) {
		if(e.dtstart >= t0 && e.dtstart < t1)
			out = e.dtstart :: nil;
		return out;
	}
	if(r.freq == "")
		return nil;

	# Convert to the recurrence arithmetic space: naive local
	# wall-clock, or UTC for Z events (identity mapping).
	naive0: int;
	if(e.isutc)
		naive0 = e.dtstart;
	else
		naive0 = real2naive(e.dtstart);
	if(naive0 < 0 || naive0 > MAXTIME)
		return nil;
	tm0 := daytime->gmt(naive0);	# gmt() = split naive fields without zone shift
	if(r.bymonth != 0 && r.bymonth != tm0.mon + 1) {
		# yearly, in another month than the start's: as a nil rule
		if(e.dtstart >= t0 && e.dtstart < t1)
			out = e.dtstart :: nil;
		return out;
	}

	n := 0;		# occurrences emitted so far (for COUNT)
	iter := 0;

	# Every candidate is computed in a big and the expansion stops at
	# the first one past MAXTIME (the end of 2037): seconds are a
	# 32-bit int, and a sum that wrapped would be a date in the past.
	case r.freq {
	"DAILY" =>
		# Begin a few days before the window: the occurrences
		# before it are counted, not visited.  (If UNTIL or COUNT
		# ends the rule among them, the first one visited is past
		# the end, and says so.)
		j0 := (big t0 - big (3 * DAY) - big naive0) / (big r.interval * big DAY);
		if(j0 < big 0)
			j0 = big 0;
		if(j0 > big MAXITER)
			j0 = big MAXITER;	# past MAXTIME whatever the interval
		n = int j0;
		for(j := int j0; ; j++) {
			if(iter++ > MAXITER)
				break;
			bn := big naive0 + big j * big r.interval * big DAY;
			if(bn > big MAXTIME)
				break;
			done: int;
			(done, n, out) = emit(e, r, int bn, t0, t1, n, out);
			if(done)
				break;
		}

	"WEEKLY" =>
		step := r.interval;
		byday := r.byday;
		if(byday == 0)
			byday = 1 << naivewday(naive0);
		# Start of the week containing naive0 (on WKST, Monday if
		# not given), for WEEKLY interval alignment.
		wd0 := naivewday(naive0);
		weekstart0 := (naive0 / DAY) * DAY - ((wd0 + 7 - r.wkst) % 7) * DAY;
		# by weeks that recur, a day at a time within each;
		# with no COUNT to keep, from just before the window
		w0 := big 0;
		if(r.count == 0)
			w0 = (big t0 - big (10 * DAY) - big weekstart0) / (big step * big (7 * DAY));
		if(w0 < big 0)
			w0 = big 0;
		if(w0 > big MAXITER)
			w0 = big MAXITER;
		for(w := int w0; ; w++) {
			bw := big weekstart0 + big w * big step * big (7 * DAY);
			if(bw > big MAXTIME)
				break;
			stop := 0;
			for(d := 0; d < 7 && !stop; d++) {
				if(iter++ > MAXITER) {
					stop = 1;
					break;
				}
				bn := bw + big d * big DAY + big (naive0 % DAY);
				if(bn > big MAXTIME) {
					stop = 1;
					break;
				}
				naive := int bn;
				if(naive < naive0)
					continue;	# the first week's days before the start
				if(!(byday & (1 << naivewday(naive))))
					continue;
				(stop, n, out) = emit(e, r, naive, t0, t1, n, out);
			}
			if(stop)
				break;
		}

	"MONTHLY" or "YEARLY" =>
		mday := r.bymonthday;
		if(mday == 0)
			mday = tm0.mday;
		for(j := 0; ; j++) {
			if(iter++ > MAXITER)
				break;
			y := tm0.year + 1900;
			mo := tm0.mon;
			# j <= MAXITER and interval <= MAXINTERVAL: no wrap
			if(r.freq == "MONTHLY") {
				mo += j * r.interval;
				y += mo / 12;
				mo %= 12;
			} else
				y += j * r.interval;
			# tm2epoch counts a year at a time from 1970, and
			# past 2037 the seconds do not fit
			if(y > MAXYEAR)
				break;
			if(mo < 0 || mo > 11 || mday > daysin(mo, y))
				continue;	# no such day this month
			naive := daytime->tm2epoch(mktm(y, mo, mday, tm0.hour, tm0.min, tm0.sec));
			if(naive < naive0)
				continue;	# the first month's day before the start
			done: int;
			(done, n, out) = emit(e, r, naive, t0, t1, n, out);
			if(done)
				break;
		}

	* =>
		return nil;
	}

	rev: list of int;
	for(; out != nil; out = tl out)
		rev = hd out :: rev;
	return rev;
}

# Emit one candidate occurrence; returns (done, n, out) where done=1
# means stop iterating (window exhausted, COUNT reached, or past UNTIL).
emit(e: ref Event, r: ref Rule, naive, t0, t1, n: int, out: list of int): (int, int, list of int)
{
	# Days before the window (a zone moves a time by hours, never by
	# a day) and before UNTIL: counted, with no zone looked up.
	if(big naive < big t0 - big (2 * DAY) && (r.until == 0 || big naive < big r.until - big (2 * DAY))) {
		n++;
		if(r.count > 0 && n > r.count)
			return (1, n, out);
		return (0, n, out);
	}
	rt: int;
	if(e.isutc)
		rt = naive;
	else
		rt = naive2real(naive);
	if(r.until > 0 && rt > r.until)
		return (1, n, out);
	n++;
	if(r.count > 0 && n > r.count)
		return (1, n, out);
	if(rt >= t1)
		return (1, n, out);
	if(rt >= t0)
		out = rt :: out;
	return (0, n, out);
}

#
# Serialization.
#

escape(s: string): string
{
	r := "";
	for(i := 0; i < len s; i++) {
		case s[i] {
		'\\' =>	r += "\\\\";
		';' =>	r += "\\;";
		',' =>	r += "\\,";
		'\n' =>	r += "\\n";
		* =>	r[len r] = s[i];
		}
	}
	return r;
}

fmtdt(t, allday: int): string
{
	tm := daytime->local(t);
	if(allday)
		return sys->sprint("%04d%02d%02d", tm.year + 1900, tm.mon + 1, tm.mday);
	return sys->sprint("%04d%02d%02dT%02d%02d%02d",
		tm.year + 1900, tm.mon + 1, tm.mday, tm.hour, tm.min, tm.sec);
}

mkvevent(uid, summary, location, description: string, start, end, allday: int): string
{
	s := "BEGIN:VEVENT\r\n";
	s += "UID:" + uid + "\r\n";
	if(allday) {
		s += "DTSTART;VALUE=DATE:" + fmtdt(start, 1) + "\r\n";
		s += "DTEND;VALUE=DATE:" + fmtdt(end, 1) + "\r\n";
	} else {
		s += "DTSTART:" + fmtdt(start, 0) + "\r\n";
		s += "DTEND:" + fmtdt(end, 0) + "\r\n";
	}
	s += "SUMMARY:" + escape(summary) + "\r\n";
	if(location != nil)
		s += "LOCATION:" + escape(location) + "\r\n";
	if(description != nil)
		s += "DESCRIPTION:" + escape(description) + "\r\n";
	s += "END:VEVENT\r\n";
	return s;
}

mkvcalendar(body: string): string
{
	return "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//InferNode//calendar9p//EN\r\n"
		+ body + "END:VCALENDAR\r\n";
}
