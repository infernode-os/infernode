implement Gitadd;

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "draw.m";
include "arg.m";
	arg: Arg;

include "git.m";
	git: Git;
	Hash, IndexEntry: import git;

Gitadd: module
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
	arg->setusage(arg->progname() + " [-v] path [path ...]");

	verbose := 0;
	while((ch := arg->opt()) != 0)
		case ch {
		'v' =>
			verbose = 1;
		* =>
			arg->usage();
		}

	argv := arg->argv();
	if(argv == nil)
		arg->usage();

	entries: list of IndexEntry;
	gitdir: string;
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
		(entries, nil, err) = git->stage(gitdir, root, rel, entries, verbose);
		if(err != nil)
			fail(err);
	}

	serr := git->saveindex(gitdir, entries);
	if(serr != nil)
		fail("saveindex: " + serr);
}

fail(msg: string)
{
	sys->fprint(stderr, "git/add: %s\n", msg);
	raise "fail:" + msg;
}
