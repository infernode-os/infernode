implement Recall;

#
# recall - the lab's vector search, as a Veltro tool (agentlab.py's
# experiment longmem; not shipped, compiled into the lab's machines).
#
# The vectors are the host's: longmem.py's pieces, embedded by a model
# that runs there.  A question goes to the lab, and the nearest pieces
# come back, as two files of the activity's scratch, which both see; the
# agent's machine needs no way out for it.
#

include "sys.m";
	sys: Sys;

Recall: module {
	init:	fn(): string;
	name:	fn(): string;
	doc:	fn(): string;
	exec:	fn(args: string): string;
	schema:	fn(): string;
};

DIR: con "/tmp/veltro/scratch/";

init(): string
{
	sys = load Sys Sys->PATH;
	return nil;
}

name(): string
{
	return "recall";
}

doc(): string
{
	return "recall - search your memory of earlier conversations by meaning\n\n" +
		"  recall <question or phrase>\n\n" +
		"Gives the ten passages nearest in meaning, each with its conversation's date.\n" +
		"recall page 2 <the same words> gives the next ten, and so on.";
}

schema(): string
{
	return "{\"name\":\"recall\",\"description\":\"Search your memory of earlier conversations by meaning: gives the ten passages " +
		"nearest to the query, each with its conversation's date. Begin the query with 'page 2 ' for the next ten, and so on.\"," +
		"\"parameters\":{\"type\":\"object\",\"properties\":{\"query\":{\"type\":\"string\",\"description\":\"A question or phrase.\"}}," +
		"\"required\":[\"query\"]}}";
}

exec(args: string): string
{
	if(args == nil)
		return "error: usage: recall <question or phrase>";
	n := sys->sprint("%d.%d", sys->pctl(0, nil), sys->millisec());
	fd := sys->create(DIR + "ask." + n, Sys->OWRITE, 8r666);
	if(fd == nil)
		return sys->sprint("error: %r");
	b := array of byte (args + "\0");
	sys->write(fd, b, len b);
	fd = nil;
	for(t := 0; t < 600; t++) {
		fd = sys->open(DIR + "got." + n, Sys->OREAD);
		if(fd != nil)
			break;
		sys->sleep(50);
	}
	if(fd == nil)
		return "error: no answer";
	s := array[256*1024] of byte;
	k := 0;
	while((r := sys->read(fd, s[k:], len s - k)) > 0)
		k += r;
	return string s[0:k];
}
