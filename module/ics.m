#
# ics.m - iCalendar (RFC 5545) parsing and recurrence expansion
#
# Parses VCALENDAR/VEVENT data into Event records and expands
# recurrence rules into concrete occurrence times. The supported
# RRULE subset covers what real personal calendars emit:
# FREQ=DAILY|WEEKLY|MONTHLY|YEARLY with INTERVAL, COUNT, UNTIL,
# BYDAY (weekly) and BYMONTHDAY (monthly). Positional BYDAY
# ordinals (e.g. 2MO "second Monday") are not expanded.
#
# Times are epoch seconds. TZID-qualified and floating times are
# interpreted in the host's local zone (/locale/timezone); a
# trailing Z is UTC. Consumer: calendar9p (/mnt/cal).
#

Ics: module
{
	PATH: con "/dis/lib/ics.dis";

	Event: adt {
		uid:         string;
		summary:     string;
		location:    string;
		description: string;
		dtstart:     int;	# epoch seconds
		dtend:       int;	# epoch seconds (start + duration if DURATION given)
		allday:      int;	# 1 if DTSTART was VALUE=DATE
		rrule:       string;	# raw RRULE value, nil if none
		status:      string;	# CONFIRMED | TENTATIVE | CANCELLED | nil
		isutc:       int;	# 1 if DTSTART carried a trailing Z (recurs in UTC)
	};

	init: fn(): string;

	# Parse a full iCalendar stream; returns the VEVENTs found.
	# Non-VEVENT components (VTODO, VTIMEZONE, ...) are skipped.
	parse: fn(data: string): (list of ref Event, string);

	# Expand e (honouring its RRULE if any) into occurrence start
	# times within the half-open window [t0, t1). Results ascend.
	occurrences: fn(e: ref Event, t0, t1: int): list of int;

	# Serialize a minimal VEVENT (for event creation). start/end are
	# epoch seconds; allday=1 emits VALUE=DATE forms.
	mkvevent: fn(uid, summary, location, description: string, start, end, allday: int): string;

	# Wrap VEVENT blocks in a VCALENDAR envelope.
	mkvcalendar: fn(body: string): string;

	# Parse a single iCalendar date or date-time value ("20260719",
	# "20260719T090000", "20260719T090000Z") to (epoch, allday, err).
	# Exported for testing and for query-file date arguments.
	parsedatetime: fn(v: string): (int, int, string);
};
