implement Gitcheckout;

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "draw.m";
include "arg.m";
	arg: Arg;

include "git.m";
	git: Git;
	Hash, Repo, Commit: import git;

Gitcheckout: module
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
	arg->setusage(arg->progname() + " [-f] [dir] branch | -b name [dir]");

	force := 0;
	newbranch := "";
	while((ch := arg->opt()) != 0)
		case ch {
		'f' =>
			force = 1;
		'b' =>
			newbranch = arg->earg();
		* =>
			arg->usage();
		}

	argv := arg->argv();

	# [dir] branch; with -b, [dir] alone.  (A branch with the name of a
	# directory in the work tree was taken for the directory.)
	dir := ".";
	branch := "";
	if(newbranch == "") {
		if(argv == nil)
			arg->usage();
		if(tl argv != nil) {
			dir = hd argv;
			argv = tl argv;
		}
		branch = hd argv;
		argv = tl argv;
	} else if(argv != nil) {
		dir = hd argv;
		argv = tl argv;
	}
	if(argv != nil)
		arg->usage();

	(gitdir, reporoot, nil, derr) := git->repopath(dir);
	if(derr != nil)
		fail(derr);

	(repo, oerr) := git->openrepo(gitdir);
	if(oerr != nil)
		fail("openrepo: " + oerr);

	if(newbranch != "") {
		# Create and switch: git/checkout -b name [startpoint]
		createandswitch(repo, gitdir, newbranch);
		return;
	}

	switchbranch(repo, gitdir, reporoot, branch, force);
}

switchbranch(repo: ref Repo, gitdir, reporoot, branch: string, force: int)
{
	# Resolve refs/heads/<branch> to commit hash
	refname := "refs/heads/" + branch;
	(hash, rerr) := repo.readref(refname);
	if(rerr != nil)
		fail("branch '" + branch + "' not found");

	# Check if already on this branch
	(headref, nil) := repo.head();
	if(headref == refname) {
		sys->print("Already on '%s'\n", branch);
		return;
	}

	# HEAD is moved, and what was staged let go, once the files are the
	# branch's.  The index is the whole tree: kept, the next commit made
	# the new branch the old one again.
	check(git->switchtree(repo, hash, reporoot, force));
	check(git->clearindex(gitdir));
	check(git->writesymref(gitdir, "HEAD", refname));

	sys->print("Switched to branch '%s'\n", branch);
}

createandswitch(repo: ref Repo, gitdir, name: string)
{
	# Get current HEAD commit hash
	(headref, herr) := repo.head();
	if(herr != nil)
		fail("HEAD: " + herr);

	(hash, rrerr) := repo.readref(headref);
	if(rrerr != nil)
		fail("resolve HEAD: " + rrerr);

	newref := "refs/heads/" + name;
	check(git->newref(repo, newref, hash));

	# Switch HEAD
	check(git->writesymref(gitdir, "HEAD", newref));

	sys->print("Switched to a new branch '%s'\n", name);
}

fail(msg: string)
{
	sys->fprint(stderr, "git/checkout: %s\n", msg);
	raise "fail:" + msg;
}

# a ref or pack that was not written is not passed over
check(err: string)
{
	if(err != nil)
		fail(err);
}
