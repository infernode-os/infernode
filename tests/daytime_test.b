implement DaytimeTest;

#
# daytime(2): the conversions against an arithmetic of the test's own, and
# dates as strangers write them (an HTTP cookie's, a mail's).
#
# daytime_test [-v] [-s seed]
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "daytime.m";
	daytime: Daytime;
	Tm: import daytime;

include "rand.m";
	rand: Rand;

include "testing.m";
	testing: Testing;
	T: import testing;

DaytimeTest: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/daytime_test.b";
MAXINT: con 16r7fffffff;
MININT: con int 16r80000000;

passed := 0;
failed := 0;
skipped := 0;

run(name: string, testfn: ref fn(t: ref T))
{
	t := testing->newTsrc(name, SRCFILE);
	{
		testfn(t);
	} exception {
	"fail:fatal" =>
		;
	"fail:skip" =>
		;
	* =>
		t.failed = 1;
	}
	if(testing->done(t))
		passed++;
	else if(t.skipped)
		skipped++;
	else
		failed++;
}

mon := array[] of {"Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"};
day := array[] of {"Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"};
fullday := array[] of {"Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"};

# days from 1970 to a date, counted in years that begin in March
days(y, m, d: int): big
{
	if(m < 2)
		y--;
	era := y / 400;
	if(y < 0 && y % 400 != 0)
		era--;
	yoe := y - era * 400;
	doy := (153 * ((m + 10) % 12) + 2) / 5 + d - 1;
	return big era * big 146097 + big (yoe * 365 + yoe / 4 - yoe / 100 + doy) - big 719468;
}

secs(y, m, d, h, mi, s: int): big
{
	return days(y, m, d) * big 86400 + big (h * 3600 + mi * 60 + s);
}

clamp(b: big): int
{
	if(b > big MAXINT)
		return MAXINT;
	if(b < big MININT)
		return MININT;
	return int b;
}

mk(y, m, d, h, mi, s: int): ref Tm
{
	tm := ref Tm;
	(tm.year, tm.mon, tm.mday, tm.hour, tm.min, tm.sec) = (y - 1900, m, d, h, mi, s);
	return tm;
}

testGmt(t: ref T)
{
	edge := array[] of {0, 1, -1, 86399, 86400, -86400, -86401, MAXINT, MININT, MININT + 1, 951782400, 951868800, 68169600};
	for(i := 0; i < 20000; i++) {
		v := rand->rand(MAXINT) - rand->rand(MAXINT);
		if(i < len edge)
			v = edge[i];
		tm := daytime->gmt(v);
		if(tm.mon < 0 || tm.mon > 11 || tm.mday < 1 || tm.mday > 31 || tm.hour < 0 || tm.hour > 23 ||
		    tm.min < 0 || tm.min > 59 || tm.sec < 0 || tm.sec > 59 || tm.wday < 0 || tm.wday > 6)
			t.fatal(sys->sprint("gmt(%d): a field out of range", v));
		if(secs(tm.year + 1900, tm.mon, tm.mday, tm.hour, tm.min, tm.sec) != big v)
			t.fatal(sys->sprint("gmt(%d) is %s", v, daytime->text(tm)));
		wd := int ((days(tm.year + 1900, tm.mon, tm.mday) + big 4) % big 7);
		if(wd < 0)
			wd += 7;
		if(tm.wday != wd || big tm.yday != days(tm.year + 1900, tm.mon, tm.mday) - days(tm.year + 1900, 0, 1))
			t.fatal(sys->sprint("gmt(%d): the day of its week or year", v));
		if(daytime->tm2epoch(tm) != v)
			t.fatal(sys->sprint("tm2epoch(gmt(%d)) = %d", v, daytime->tm2epoch(tm)));
	}
}

testEpoch(t: ref T)
{
	for(i := 0; i < 5000; i++) {
		y := 1 + rand->rand(4000);
		(m, d, h, mi, s) := (rand->rand(12), 1 + rand->rand(28), rand->rand(24), rand->rand(60), rand->rand(60));
		tm := mk(y, m, d, h, mi, s);
		tm.tzoff = (rand->rand(49) - 24) * 1800;
		want := clamp(secs(y, m, d, h, mi, s) - big tm.tzoff);
		if((got := daytime->tm2epoch(tm)) != want)
			t.fatal(sys->sprint("%d-%d-%d %d:%d:%d: %d, not %d", y, m + 1, d, h, mi, s, got, want));
		# a month of another year
		tm.mon += 12 * 7;
		tm.year -= 7;
		t.asserteq(daytime->tm2epoch(tm), want, "a month seven years on");
		tm.mon -= 12 * 9;
		tm.year += 9;
		t.asserteq(daytime->tm2epoch(tm), want, "a month before its year");
	}
	t.asserteq(daytime->tm2epoch(mk(2000, 1, 30, 0, 0, 0)), clamp(secs(2000, 2, 1, 0, 0, 0)), "30 February 2000");
	t0 := sys->millisec();
	t.asserteq(daytime->tm2epoch(ref Tm(MAXINT, MAXINT, MAXINT, MAXINT, MAXINT, MAXINT, 0, 0, "GMT", 0)), MAXINT, "all as large as can be");
	t.asserteq(daytime->tm2epoch(ref Tm(MININT, MININT, MININT, MININT, MININT, MININT, 0, 0, "GMT", 0)), MININT, "all as small as can be");
	t.assert(sys->millisec() - t0 < 1000, "at once");
}

parse(t: ref T, s: string, want: big)
{
	tm := daytime->string2tm(s);
	if(tm == nil)
		t.error(sys->sprint("%q: not taken", s));
	else if((got := daytime->tm2epoch(tm)) != clamp(want))
		t.error(sys->sprint("%q: %d, not %bd", s, got, want));
}

testParse(t: ref T)
{
	for(i := 0; i < 3000; i++) {
		y := 1902 + rand->rand(136);
		(m, d, h, mi, s) := (rand->rand(12), 1 + rand->rand(28), rand->rand(24), rand->rand(60), rand->rand(60));
		want := secs(y, m, d, h, mi, s);
		wd := int ((days(y, m, d) + big 74004) % big 7);
		hms := sys->sprint("%.2d:%.2d:%.2d", h, mi, s);
		z := rand->rand(24);
		parse(t, sys->sprint("%s, %.2d %s %d %s GMT", day[wd], d, mon[m], y, hms), want);
		parse(t, sys->sprint("%s, %d %s %d %s +%.2d30", day[wd], d, mon[m], y, hms, z), want - big (z * 3600 + 1800));
		parse(t, sys->sprint("%s, %d %s %d %s -%.2d00", day[wd], d, mon[m], y, hms, z), want + big (z * 3600));
		parse(t, sys->sprint("%s %s %2d %s %d", day[wd], mon[m], d, hms, y), want);
		if(y >= 1970)
			parse(t, sys->sprint("%s, %.2d-%s-%.2d %s GMT", fullday[wd], d, mon[m], y % 100, hms), want);
		if(t.failed)
			return;
	}
	parse(t, "Sun, 06 Nov 1994 08:49 +0100", secs(1994, 10, 6, 7, 49, 0));
	parse(t, "Fri, 31 Dec 9999 23:59:59 GMT", big MAXINT);
	parse(t, "Mon, 01 Jan 1900 00:00:00 GMT", big MININT);
}

testRefuse(t: ref T)
{
	bad := array[] of {
		"", " ", "Sun", "Sun, ", "Sun, 06", "Sun, 06 Nov", "Sun, 06 Nov 1994", "Sun, 06 Nov 1994 08", "Sun Nov 6 08:49:37",
		"Xyz, 06 Nov 1994 08:49:37 GMT", "Sun, 06 Xyz 1994 08:49:37 GMT", "Sun, 32 Nov 1994 08:49:37 GMT", "Sun, 00 Nov 1994 08:49:37 GMT",
		"Sun, 06 Nov 1994 24:49:37 GMT", "Sun, 06 Nov 1994 08:60:37 GMT", "Sun, 06 Nov 1994 08:49:99 GMT",
		"Sun, 06 Nov 1994 08:49:37 +ab1c", "Sun, 06 Nov 1994 08:49:37 +-1-1", "Sun, 06 Nov 1994 08:49:37 +2500", "Sun, 06 Nov 1994 08:49:37 XYZ",
	};
	for(i := 0; i < len bad; i++)
		if((tm := daytime->string2tm(bad[i])) != nil)
			t.error(sys->sprint("%q: taken as %s", bad[i], daytime->text(tm)));
}

# dates changed at random: an answer, at once
testMangled(t: ref T)
{
	t0 := sys->millisec();
	piece := array[] of {"99999999999", "2147483647", "4294967296", "-1", "+", ":", " ", ",", "é", "Nov", "\0", "0000", "GMT", "/", "EST"};
	for(i := 0; i < 5000; i++) {
		s := "Sun, 06 Nov 1994 08:49:37 GMT";
		if(rand->rand(2))
			s = "Sun Nov  6 08:49:37 EST 1994";
		for(n := 1 + rand->rand(4); n > 0; n--) {
			a := rand->rand(len s + 1);
			b := a + rand->rand(len s - a + 1);
			if(b > a + 6)
				b = a + 6;
			s = s[0:a] + piece[rand->rand(len piece)] + s[b:];
		}
		{
			tm := daytime->string2tm(s);
			if(tm != nil) {
				daytime->tm2epoch(tm);
				daytime->text(tm);
			}
		} exception e {
		"*" =>
			t.fatal(sys->sprint("%q: %s", s, e));
		}
	}
	t.assert(sys->millisec() - t0 < 30000, "5000 in 30 seconds");
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	if(testing == nil) {
		sys->fprint(sys->fildes(2), "cannot load testing module: %r\n");
		raise "fail:cannot load testing";
	}
	testing->init();
	daytime = load Daytime Daytime->PATH;
	rand = load Rand Rand->PATH;
	if(daytime == nil || rand == nil) {
		sys->fprint(sys->fildes(2), "cannot load daytime or rand: %r\n");
		raise "fail:load";
	}
	sys->pctl(Sys->FORKNS, nil);
	seed := sys->millisec();
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);
		else if(hd a == "-s" && tl a != nil) {
			a = tl a;
			seed = int hd a;
		}
	sys->print("seed %d\n", seed);
	rand->init(seed);

	run("Gmt", testGmt);
	run("Epoch", testEpoch);
	run("Parse", testParse);
	run("Refuse", testRefuse);
	run("Mangled", testMangled);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
