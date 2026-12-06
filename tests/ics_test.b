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
	run("Roundtrip", testRoundtrip);
	run("ParseDatetime", testParseDatetime);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
