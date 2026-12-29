implement Wikidiskerror;

#
# The Limbo half of tests/host/wiki_diskerror_test.sh: a store in dir (the
# first argument), and the file fail in it, which names what the shim
# preloaded into emu refuses to read or open while it is there.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "../appl/cmd/wikifs/wiki.m";
	wiki: Wiki;

Wikidiskerror: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	wiki = load Wiki Wiki->PATH;
	dir := hd tl args;
	fail := dir + "/fail";
	wiki->init(bufio);
	wiki->setwikidir(dir);

	n := wiki->allocnum("one", 1);
	say("one", n >= 0 && wiki->writepage(n, 0, "D1000\nAme\n#text of one", "one") >= 0);

	put(fail, "/d/map");
	m := wiki->allocnum("two", 1);
	sys->remove(fail);
	say("two", m >= 0);
	m = wiki->allocnum("two", 1);
	say("two again", m >= 0 && m != n);

	put(fail, "/d/0.hist");
	r := wiki->writepage(n, 1000, "D2000\nAme\n#one edited", "one");
	sys->remove(fail);
	say("edit", r >= 0);
	say("edit again", wiki->writepage(n, 1000, "D2000\nAme\n#one edited", "one") >= 0);
}

say(what: string, ok: int)
{
	s := "refused";
	if(ok)
		s = "taken";
	sys->print("%s: %s\n", what, s);
}

put(f, s: string)
{
	fd := sys->create(f, Sys->OWRITE, 8r666);
	b := array of byte s;
	sys->write(fd, b, len b);
}
