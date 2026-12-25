implement Gitbranch;

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "draw.m";
include "arg.m";
	arg: Arg;

include "git.m";
	git: Git;
	Hash, Repo: import git;

Gitbranch: module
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
	arg->setusage(arg->progname() + " [-d] [dir] [name]");

	delflag := 0;
	while((ch := arg->opt()) != 0)
		case ch {
		'd' =>
			delflag = 1;
		* =>
			arg->usage();
		}

	argv := arg->argv();

	# [dir] [name]: a name by itself is a directory's only if that is a
	# repository's root.  Any directory of the work tree was taken for
	# one, so a branch with a directory's name could not be made
	dir := ".";
	name := "";
	if(argv != nil) {
		(ok, nil) := sys->stat(hd argv + "/.git");
		if(tl argv != nil || ok >= 0) {
			dir = hd argv;
			argv = tl argv;
		}
		if(argv != nil) {
			name = hd argv;
			argv = tl argv;
		}
	}
	if(argv != nil || (delflag && name == ""))
		arg->usage();

	(gitdir, nil, nil, derr) := git->repopath(dir);
	if(derr != nil)
		fail(derr);

	(repo, oerr) := git->openrepo(gitdir);
	if(oerr != nil)
		fail("openrepo: " + oerr);

	if(name == "") {
		# List branches
		listbranches(repo);
		return;
	}

	if(delflag) {
		# Delete branch
		deletebranch(repo, gitdir, name);
	} else {
		# Create branch
		createbranch(repo, name);
	}
}

listbranches(repo: ref Repo)
{
	(headref, nil) := repo.head();

	refs := repo.listrefs();
	for(rl := refs; rl != nil; rl = tl rl) {
		(name, nil) := hd rl;
		if(len name > 11 && name[:11] == "refs/heads/") {
			brname := name[11:];
			if(name == headref)
				sys->print("* %s\n", brname);
			else
				sys->print("  %s\n", brname);
		}
	}
}

createbranch(repo: ref Repo, name: string)
{
	refname := "refs/heads/" + name;
	# Resolve HEAD to get commit hash
	(headref, herr) := repo.head();
	if(herr != nil)
		fail("HEAD: " + herr);

	(hash, rrerr) := repo.readref(headref);
	if(rrerr != nil)
		fail("resolve HEAD: " + rrerr);

	check(git->newref(repo, refname, hash));
	sys->print("Created branch '%s' at %s\n", name, hash.hex()[:7]);
}

deletebranch(repo: ref Repo, gitdir, name: string)
{
	refname := "refs/heads/" + name;

	# Refuse to delete current branch
	(headref, nil) := repo.head();
	if(headref == refname)
		fail("cannot delete current branch '" + name + "'");

	# Check branch exists
	(nil, rerr) := repo.readref(refname);
	if(rerr != nil)
		fail("branch '" + name + "' not found");

	check(git->removeref(gitdir, refname));

	sys->print("Deleted branch '%s'\n", name);
}

fail(msg: string)
{
	sys->fprint(stderr, "git/branch: %s\n", msg);
	raise "fail:" + msg;
}

# a ref or pack that was not written is not passed over
check(err: string)
{
	if(err != nil)
		fail(err);
}
