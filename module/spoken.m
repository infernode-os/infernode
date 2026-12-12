#
# spoken.m — text as it is to be said
#
# What an agent writes is written to be read: "**Mail:** see `inbox`",
# "2026-12-11", "£5.50", "21°C", "https://example.com/a/b?c".  A voice
# given that says the marks or the digits.  spoken() gives the same
# text as a person would say it: the marks of Markdown gone, a line of
# a list a sentence, a date as "the 11th of December 2026", money as
# "5 pounds 50", degrees and a web address by name.  It changes nothing
# else, and what it does not know it leaves for the voice.
# speech(4) passes everything it says through it, for every engine.
#
Spoken: module
{
	PATH:	con "/dis/lib/spoken.dis";

	spoken:	fn(text: string): string;
};
