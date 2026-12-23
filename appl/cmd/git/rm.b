implement Gitrm;

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "draw.m";
include "arg.m";
	arg: Arg;

include "git.m";
	git: Git;
	IndexEntry: import git;

Gitrm: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

stderr: ref Sys->FD;

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);

	arg = load Arg Arg->PATH;
	git = load Git Git->PATH;
	if(git == nil)
		fail(sprint("load Git: %r"));

	err := git->init();
	if(err != nil)
		fail("git init: " + err);

	arg->init(args);
	arg->setusage(arg->progname() + " [-c] path [path ...]");

	cached := 0;
	while((ch := arg->opt()) != 0)
		case ch {
		'c' =>
			cached = 1;
		* =>
			arg->usage();
		}

	argv := arg->argv();
	if(argv == nil)
		arg->usage();

	entries: list of IndexEntry;
	gitdir: string;
	removed := 0;
	for(; argv != nil; argv = tl argv) {
		(gdir, root, rel, rerr) := git->repopath(hd argv);
		if(rerr != nil)
			fail(hd argv + ": " + rerr);
		if(gitdir == nil) {
			gitdir = gdir;
			(entries, err) = git->loadindex(gitdir);
			if(err != nil)
				fail("loadindex: " + err);
		} else if(gdir != gitdir)
			fail(hd argv + ": is in another repository, " + root);

		# each file by its own path: for a directory, it was the
		# directory that was removed, once for each file in it, which
		# failed, and the files were said to be removed
		kept: list of IndexEntry;
		found := 0;
		for(; entries != nil; entries = tl entries) {
			e := hd entries;
			if(rel != "" && e.path != rel && !hasprefix(e.path, rel + "/")) {
				kept = e :: kept;
				continue;
			}
			found = 1;
			if(!cached && e.mode != 8r160000 && (err = git->rmfile(root, e.path)) != nil) {
				sys->fprint(stderr, "git/rm: %s\n", err);
				kept = e :: kept;
				continue;
			}
			removed++;
		}
		if(!found)
			sys->fprint(stderr, "git/rm: not in index: %s\n", hd argv);
		for(; kept != nil; kept = tl kept)
			entries = hd kept :: entries;
	}
	if(removed == 0)
		fail("no files removed");

	serr := git->saveindex(gitdir, entries);
	if(serr != nil)
		fail("saveindex: " + serr);
	sys->print("rm %d file(s)\n", removed);
}

hasprefix(s, prefix: string): int
{
	return len s >= len prefix && s[:len prefix] == prefix;
}

fail(msg: string)
{
	sys->fprint(stderr, "git/rm: %s\n", msg);
	raise "fail:" + msg;
}
