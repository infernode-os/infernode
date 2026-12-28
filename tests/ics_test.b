implement IcsTest;

include "sys.m";
	sys: Sys;

include "draw.m";

include "daytime.m";
	daytime: Daytime;

include "ics.m";
	ics: Ics;
	Event: import Ics;

include "testing.m";
	testing: Testing;
	T: import testing;

IcsTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/ics_test.b";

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

SAMPLE: con
	"BEGIN:VCALENDAR\r\n" +
	"VERSION:2.0\r\n" +
	"PRODID:-//Test//Test//EN\r\n" +
	"BEGIN:VEVENT\r\n" +
	"UID:one@test\r\n" +
	"DTSTART:20260720T090000Z\r\n" +
	"DTEND:20260720T093000Z\r\n" +
	"SUMMARY:Morning standup\\, team A\r\n" +
	"LOCATION:Room 1\r\n" +
	"BEGIN:VALARM\r\n" +
	"TRIGGER:-PT15M\r\n" +
	"ACTION:DISPLAY\r\n" +
	"END:VALARM\r\n" +
	"END:VEVENT\r\n" +
	"BEGIN:VEVENT\r\n" +
	"UID:two@test\r\n" +
	"DTSTART;VALUE=DATE:20260721\r\n" +
	"SUMMARY:Conference day with a very long summary line that fol\r\n" +
	" ds across two physical lines\r\n" +
	"END:VEVENT\r\n" +
	"END:VCALENDAR\r\n";

# 2026-07-20T09:00:00Z as epoch seconds (a Monday).
T0: con 1784538000;

testParse(t: ref T)
{
	(evs, err) := ics->parse(SAMPLE);
	t.assertnil(err, "parse error");
	n := 0;
	for(l := evs; l != nil; l = tl l)
		n++;
	t.asserteq(n, 2, "event count");

	e1 := hd evs;
	t.assertseq(e1.uid, "one@test", "uid");
	t.assertseq(e1.summary, "Morning standup, team A", "summary unescaped");
	t.assertseq(e1.location, "Room 1", "location");
	t.asserteq(e1.dtstart, T0, "dtstart epoch (Z)");
	t.asserteq(e1.dtend - e1.dtstart, 1800, "duration 30min");
	t.asserteq(e1.allday, 0, "not all-day");
	t.asserteq(e1.isutc, 1, "utc flagged");

	e2 := hd tl evs;
	t.assertseq(e2.uid, "two@test", "uid 2");
	t.assertseq(e2.summary,
		"Conference day with a very long summary line that folds across two physical lines",
		"folded summary");
	t.asserteq(e2.allday, 1, "all-day");
	t.asserteq(e2.dtend - e2.dtstart, 86400, "all-day spans one day");
}

testDuration(t: ref T)
{
	data :=
		"BEGIN:VEVENT\r\n" +
		"UID:dur@test\r\n" +
		"DTSTART:20260720T100000Z\r\n" +
		"DURATION:PT1H30M\r\n" +
		"SUMMARY:With duration\r\n" +
		"END:VEVENT\r\n";
	(evs, err) := ics->parse(data);
	t.assertnil(err, "parse error");
	t.assert(evs != nil, "one event");
	e := hd evs;
	t.asserteq(e.dtend - e.dtstart, 5400, "duration 90min");
}

testSingleOccurrence(t: ref T)
{
	(evs, nil) := ics->parse(SAMPLE);
	e := hd evs;

	# window containing the event
	occ := ics->occurrences(e, T0 - 3600, T0 + 3600);
	t.assert(occ != nil, "occurrence found in window");
	if(occ != nil)
		t.asserteq(hd occ, T0, "occurrence time");

	# window before the event
	occ = ics->occurrences(e, T0 - 7200, T0 - 3600);
	t.assert(occ == nil, "no occurrence before window");
}

testDailyCount(t: ref T)
{
	data :=
		"BEGIN:VEVENT\r\n" +
		"UID:daily@test\r\n" +
		"DTSTART:20260720T090000Z\r\n" +
		"DTEND:20260720T091500Z\r\n" +
		"RRULE:FREQ=DAILY;COUNT=3\r\n" +
		"SUMMARY:Daily x3\r\n" +
		"END:VEVENT\r\n";
	(evs, err) := ics->parse(data);
	t.assertnil(err, "parse error");
	e := hd evs;

	occ := ics->occurrences(e, T0 - 86400, T0 + 86400 * 30);
	n := 0;
	last := 0;
	for(l := occ; l != nil; l = tl l) {
		last = hd l;
		n++;
	}
	t.asserteq(n, 3, "COUNT=3 yields 3");
	t.asserteq(last, T0 + 2 * 86400, "last occurrence 2 days on");
}

testDailyInterval(t: ref T)
{
	data :=
		"BEGIN:VEVENT\r\n" +
		"UID:e2d@test\r\n" +
		"DTSTART:20260720T090000Z\r\n" +
		"RRULE:FREQ=DAILY;INTERVAL=2;UNTIL=20260726T090000Z\r\n" +
		"SUMMARY:Every 2nd day\r\n" +
		"END:VEVENT\r\n";
	(evs, nil) := ics->parse(data);
	e := hd evs;

	# 20,22,24,26 July = 4 occurrences (UNTIL inclusive)
	occ := ics->occurrences(e, T0 - 1, T0 + 86400 * 10);
	n := 0;
	for(l := occ; l != nil; l = tl l)
		n++;
	t.asserteq(n, 4, "every-2-days until 26th = 4");
}

testWeeklyByday(t: ref T)
{
	# 2026-07-20 is a Monday.
	data :=
		"BEGIN:VEVENT\r\n" +
		"UID:wk@test\r\n" +
		"DTSTART:20260720T090000Z\r\n" +
		"RRULE:FREQ=WEEKLY;BYDAY=MO,WE,FR;COUNT=5\r\n" +
		"SUMMARY:MWF\r\n" +
		"END:VEVENT\r\n";
	(evs, nil) := ics->parse(data);
	e := hd evs;

	occ := ics->occurrences(e, T0 - 1, T0 + 86400 * 30);
	# expect Mon 20, Wed 22, Fri 24, Mon 27, Wed 29
	want := array[] of {T0, T0 + 2*86400, T0 + 4*86400, T0 + 7*86400, T0 + 9*86400};
	i := 0;
	for(l := occ; l != nil; l = tl l) {
		if(i < len want)
			t.asserteq(hd l, want[i], sys->sprint("weekly occurrence %d", i));
		i++;
	}
	t.asserteq(i, 5, "COUNT=5 yields 5");
}

testMonthly(t: ref T)
{
	data :=
		"BEGIN:VEVENT\r\n" +
		"UID:mo@test\r\n" +
		"DTSTART:20260131T120000Z\r\n" +
		"RRULE:FREQ=MONTHLY;COUNT=4\r\n" +
		"SUMMARY:31st of the month\r\n" +
		"END:VEVENT\r\n";
	(evs, nil) := ics->parse(data);
	e := hd evs;

	# 31 Jan, 31 Mar, 31 May, 31 Jul (Feb/Apr/Jun skipped: no 31st)
	t0 := e.dtstart - 1;
	occ := ics->occurrences(e, t0, t0 + 86400 * 400);
	n := 0;
	for(l := occ; l != nil; l = tl l)
		n++;
	t.asserteq(n, 4, "monthly on 31st skips short months");
}

# DTSTART, RRULE and the occurrences of the first 100 days.  A rule
# that chooses its days in a way this module does not follow has its
# start alone: it was expanded without that part, so a second Monday
# came on the 13th of every month.
Rcase: adt {
	start, rule, want: string;
};

rulecases := array[] of {
	# not before the start
	Rcase("20260720T090000Z", "FREQ=MONTHLY;BYMONTHDAY=5;COUNT=2", "20260805 20260905"),
	Rcase("20260720T090000Z", "FREQ=MONTHLY;BYMONTHDAY=25;COUNT=2", "20260725 20260825"),
	# the week begins on WKST (RFC 5545 3.8.5.3's own example)
	Rcase("19970805T090000Z", "FREQ=WEEKLY;INTERVAL=2;COUNT=4;BYDAY=TU,SU;WKST=MO", "19970805 19970810 19970819 19970824"),
	Rcase("19970805T090000Z", "FREQ=WEEKLY;INTERVAL=2;COUNT=4;BYDAY=TU,SU;WKST=SU", "19970805 19970817 19970819 19970831"),
	# not followed
	Rcase("20260713T090000Z", "FREQ=MONTHLY;BYDAY=2MO", "20260713"),
	Rcase("20260713T090000Z", "FREQ=MONTHLY;BYDAY=MO;BYSETPOS=2", "20260713"),
	Rcase("20260710T090000Z", "FREQ=DAILY;BYDAY=MO,TU,WE,TH,FR", "20260710"),
	Rcase("20260710T090000Z", "FREQ=DAILY;BYMONTH=7", "20260710"),
	Rcase("20260710T090000Z", "FREQ=YEARLY;BYMONTH=8", "20260710"),
};

testRules(t: ref T)
{
	for(i := 0; i < len rulecases; i++) {
		c := rulecases[i];
		(evs, err) := ics->parse("BEGIN:VEVENT\nUID:r\nDTSTART:" + c.start + "\nRRULE:" + c.rule + "\nEND:VEVENT\n");
		if(evs == nil) {
			t.error(c.rule + ": " + err);
			continue;
		}
		e := hd evs;
		got := "";
		for(l := ics->occurrences(e, e.dtstart - 40*86400, e.dtstart + 100*86400); l != nil; l = tl l) {
			tm := daytime->gmt(hd l);
			if(got != "")
				got += " ";
			got += sys->sprint("%04d%02d%02d", tm.year+1900, tm.mon+1, tm.mday);
		}
		t.assertseq(got, c.want, c.start + " " + c.rule);
	}
	(evs, nil) := ics->parse("BEGIN:VEVENT\nUID:r\nDTSTART:20200713T090000Z\nRRULE:FREQ=YEARLY;BYMONTH=7;BYMONTHDAY=13\nEND:VEVENT\n");
	e := hd evs;
	t.asserteq(len ics->occurrences(e, e.dtstart, e.dtstart + 1000*86400), 3, "yearly in the start's own month");
}

# Rules written to break the expansion. Each is expanded in a proc of
# its own with a deadline: an exception there, or no answer, is the
# failure. What comes back is either the start alone (a rule whose
# numbers are not expanded) or occurrences in order inside the window.
hostilerules := array[] of {
	"FREQ=MONTHLY;INTERVAL=2147483647",	# mo wrapped negative: dmsize[-8]
	"FREQ=MONTHLY;INTERVAL=178956971",	# j*interval wraps at j=12
	"FREQ=YEARLY;INTERVAL=1500000000",	# tm2epoch counting 1.5e9 years
	"FREQ=YEARLY;INTERVAL=2147483647",
	"FREQ=MONTHLY;INTERVAL=1000",
	"FREQ=YEARLY;INTERVAL=1000",
	"FREQ=DAILY;INTERVAL=2147483647",
	"FREQ=DAILY;INTERVAL=1000",
	"FREQ=WEEKLY;INTERVAL=2147483647;BYDAY=MO",
	"FREQ=WEEKLY;INTERVAL=1000;BYDAY=MO,SU",
	"FREQ=DAILY;INTERVAL=99999999999999999999",
	"FREQ=DAILY;INTERVAL=-5",
	"FREQ=DAILY;INTERVAL=0",
	"FREQ=DAILY;INTERVAL=",
	"FREQ=DAILY;COUNT=99999999999999999999",
	"FREQ=DAILY;COUNT=-1",
	"FREQ=DAILY;COUNT=2147483647",
	"FREQ=MONTHLY;BYMONTHDAY=2147483647",
	"FREQ=MONTHLY;BYMONTHDAY=-2147483648",
	"FREQ=MONTHLY;BYMONTHDAY=-1",
	"FREQ=MONTHLY;BYMONTHDAY=0",
	"FREQ=MONTHLY;BYMONTHDAY=32",
	"FREQ=MONTHLY;BYMONTHDAY=31",
	"FREQ=YEARLY;BYMONTHDAY=99999999999",
	"FREQ=YEARLY",
	"FREQ=MONTHLY",
	"FREQ=WEEKLY",
	"FREQ=DAILY",
	"FREQ=SECONDLY;INTERVAL=1",
	"INTERVAL=7",
	"FREQ=;;;==;INTERVAL",
};

NOANSWER: con "no answer in 10 s";

expand(e: ref Event, t0, t1: int, c: chan of (list of int, string))
{
	{
		c <-= (ics->occurrences(e, t0, t1), nil);
	} exception x {
	"*" =>
		c <-= (nil, x);
	}
}

timer(c: chan of int, ms: int)
{
	sys->sleep(ms);
	c <-= 1;
}

# (occurrences, what went wrong)
bounded(e: ref Event, t0, t1: int): (list of int, string)
{
	c := chan[1] of (list of int, string);
	tc := chan[1] of int;
	spawn expand(e, t0, t1, c);
	spawn timer(tc, 10000);
	alt {
	(l, err) := <-c =>
		if(err != nil)
			return (nil, "exception: " + err);
		return (l, nil);
	<-tc =>
		return (nil, NOANSWER);
	}
}

testHostileRules(t: ref T)
{
	starts := array[] of {
		"20200215T090000",	# local
		"20200215T090000Z",
		"19700101T000000Z",
		"20371231T235959Z",
		"20200131",		# all day, a day most months lack
	};
	wide0 := 0;
	wide1 := 16r7fffffff;
	for(si := 0; si < len starts; si++)
	for(i := 0; i < len hostilerules; i++) {
		what := starts[si] + " " + hostilerules[i];
		dt := "DTSTART:";
		if(len starts[si] == 8)
			dt = "DTSTART;VALUE=DATE:";
		data := "BEGIN:VEVENT\r\nUID:h@test\r\n" + dt + starts[si] + "\r\n" +
			"RRULE:" + hostilerules[i] + "\r\nSUMMARY:hostile\r\nEND:VEVENT\r\n";
		(evs, perr) := ics->parse(data);
		if(perr != nil || evs == nil) {
			t.error(what + ": did not parse: " + perr);
			continue;
		}
		e := hd evs;
		# the whole of time, then a day's window as calendar9p asks
		(l, err) := bounded(e, wide0, wide1);
		if(err == NOANSWER)
			t.fatal(what + ": " + err);	# its proc is still running: stop here
		if(err != nil) {
			t.error(what + ": " + err);
			continue;
		}
		n := 0;
		prev := -1;
		for(; l != nil; l = tl l) {
			if(hd l < e.dtstart || hd l <= prev)
				t.error(sys->sprint("%s: occurrence %d out of order or before the start (%d)",
					what, hd l, e.dtstart));
			prev = hd l;
			n++;
		}
		t.assert(n <= 50001, sys->sprint("%s: %d occurrences", what, n));
		(nil, err) = bounded(e, T0, T0 + 86400);
		if(err != nil)
			t.error(what + " (a day): " + err);
	}

	# What the bounded rules mean is unchanged: a rule of interval
	# 1000 days has its second occurrence 1000 days on, and a rule
	# whose numbers are refused has the start alone.
	(evs, nil) := ics->parse("BEGIN:VEVENT\r\nUID:k@test\r\nDTSTART:20200215T090000Z\r\n" +
		"RRULE:FREQ=DAILY;INTERVAL=1000\r\nSUMMARY:k\r\nEND:VEVENT\r\n");
	e := hd evs;
	(l, nil) := bounded(e, 0, 16r7fffffff);
	t.assert(l != nil && tl l != nil, "interval 1000: at least two occurrences");
	if(l != nil && tl l != nil)
		t.asserteq(hd tl l - hd l, 1000 * 86400, "interval 1000: 1000 days apart");

	(evs, nil) = ics->parse("BEGIN:VEVENT\r\nUID:r@test\r\nDTSTART:20200215T090000Z\r\n" +
		"RRULE:FREQ=MONTHLY;INTERVAL=2147483647\r\nSUMMARY:r\r\nEND:VEVENT\r\n");
	e = hd evs;
	(l, nil) = bounded(e, 0, 16r7fffffff);
	t.assert(l != nil && tl l == nil, "refused interval: one occurrence");
	if(l != nil)
		t.asserteq(hd l, e.dtstart, "refused interval: the start");

	# a yearly rule ends with 2037, the last year an int of seconds holds
	(evs, nil) = ics->parse("BEGIN:VEVENT\r\nUID:y@test\r\nDTSTART:20200215T090000Z\r\n" +
		"RRULE:FREQ=YEARLY\r\nSUMMARY:y\r\nEND:VEVENT\r\n");
	(l, nil) = bounded(hd evs, 0, 16r7fffffff);
	n := 0;
	for(; l != nil; l = tl l)
		n++;
	t.asserteq(n, 18, "yearly 2020..2037");
}

# A window's occurrences are those of the whole of time that fall in
# it: the expansion begins near the window, not at the start, and
# must count what it passes over (COUNT) and stop where the rule
# does (UNTIL).
testWindows(t: ref T)
{
	rules := array[] of {
		"FREQ=DAILY",
		"FREQ=DAILY;INTERVAL=3",
		"FREQ=DAILY;COUNT=500",
		"FREQ=DAILY;INTERVAL=7;COUNT=90",
		"FREQ=DAILY;UNTIL=20220301T000000Z",
		"FREQ=WEEKLY",
		"FREQ=WEEKLY;BYDAY=MO,WE,FR",
		"FREQ=WEEKLY;INTERVAL=2;BYDAY=TU,SU",
		"FREQ=WEEKLY;COUNT=300;BYDAY=MO,FR",
		"FREQ=WEEKLY;INTERVAL=3;UNTIL=20220301T000000Z;BYDAY=SA",
		"FREQ=MONTHLY",
		"FREQ=MONTHLY;BYMONTHDAY=31",
		"FREQ=MONTHLY;INTERVAL=5;COUNT=20",
		"FREQ=YEARLY",
		"FREQ=YEARLY;INTERVAL=4",
	};
	starts := array[] of {"20200215T090000", "20200229T233000Z", "19991231T000500", "20200131"};
	# windows of a day, a week and a month, before, at and long after
	wins := array[] of {
		(1500000000, 86400),
		(1581700000, 86400),
		(1581757200, 7*86400),
		(1583020800, 7*86400),
		(1645000000, 31*86400),
		(1646092800, 7*86400),
		(1700000000, 7*86400),
		(1784538000, 86400),
		(2100000000, 31*86400),
		(2145900000, 86400),
	};
	for(si := 0; si < len starts; si++)
	for(i := 0; i < len rules; i++) {
		what := starts[si] + " " + rules[i];
		dt := "DTSTART:";
		if(len starts[si] == 8)
			dt = "DTSTART;VALUE=DATE:";
		(evs, nil) := ics->parse("BEGIN:VEVENT\r\nUID:w@test\r\n" + dt + starts[si] + "\r\n" +
			"RRULE:" + rules[i] + "\r\nSUMMARY:w\r\nEND:VEVENT\r\n");
		if(evs == nil) {
			t.error(what + ": did not parse");
			continue;
		}
		e := hd evs;
		(all, err) := bounded(e, 0, 16r7fffffff);
		if(err != nil)
			t.fatal(what + ": " + err);
		t.assert(all != nil, what + ": some occurrence");
		for(w := 0; w < len wins; w++) {
			(w0, wlen) := wins[w];
			want: list of int;
			for(l := all; l != nil; l = tl l)
				if(hd l >= w0 && hd l < w0 + wlen)
					want = hd l :: want;
			got: list of int;
			(got, err) = bounded(e, w0, w0 + wlen);
			if(err != nil)
				t.fatal(what + ": " + err);
			rgot: list of int;
			for(; got != nil; got = tl got)
				rgot = hd got :: rgot;
			same := 1;
			for(; want != nil && rgot != nil; (want, rgot) = (tl want, tl rgot))
				if(hd want != hd rgot)
					same = 0;
			if(!same || want != nil || rgot != nil)
				t.error(sys->sprint("%s: window %d+%d differs from the whole", what, w0, wlen));
		}
	}
}

testRoundtrip(t: ref T)
{
	ve := ics->mkvevent("rt@test", "Round; trip, test", "Desk", nil,
		T0, T0 + 3600, 0);
	cal := ics->mkvcalendar(ve);
	(evs, err) := ics->parse(cal);
	t.assertnil(err, "reparse error");
	t.assert(evs != nil, "reparsed event");
	e := hd evs;
	t.assertseq(e.uid, "rt@test", "uid roundtrip");
	t.assertseq(e.summary, "Round; trip, test", "summary escape roundtrip");
	t.asserteq(e.dtend - e.dtstart, 3600, "times roundtrip");
}

testParseDatetime(t: ref T)
{
	(v, allday, err) := ics->parsedatetime("20260720T090000Z");
	t.assertnil(err, "parse Z");
	t.asserteq(v, T0, "Z epoch");
	t.asserteq(allday, 0, "not allday");

	(nil, allday2, err2) := ics->parsedatetime("20260720");
	t.assertnil(err2, "parse date");
	t.asserteq(allday2, 1, "allday");

	(nil, nil, err3) := ics->parsedatetime("garbage");
	t.assertnotnil(err3, "garbage rejected");
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	daytime = load Daytime Daytime->PATH;
	ics = load Ics Ics->PATH;

	if(testing == nil) {
		sys->fprint(sys->fildes(2), "cannot load testing module: %r\n");
		raise "fail:cannot load testing";
	}
	if(ics == nil) {
		sys->fprint(sys->fildes(2), "cannot load ics module: %r\n");
		raise "fail:cannot load ics";
	}

	testing->init();
	if((e := ics->init()) != nil) {
		sys->fprint(sys->fildes(2), "ics init: %s\n", e);
		raise "fail:ics init";
	}

	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);

	run("Parse", testParse);
	run("Duration", testDuration);
	run("SingleOccurrence", testSingleOccurrence);
	run("DailyCount", testDailyCount);
	run("DailyInterval", testDailyInterval);
	run("WeeklyByday", testWeeklyByday);
	run("Monthly", testMonthly);
	run("Rules", testRules);
	run("HostileRules", testHostileRules);
	run("Windows", testWindows);
	run("Roundtrip", testRoundtrip);
	run("ParseDatetime", testParseDatetime);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
