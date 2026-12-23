implement Gitclone;

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "draw.m";
include "arg.m";
	arg: Arg;

include "git.m";
	git: Git;
	Hash, Ref, Repo, Commit: import git;

Gitclone: module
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
	arg->setusage(arg->progname() + " [-v] url [dir]");

	verbose := 0;
	while((ch := arg->opt()) != 0)
		case ch {
		'v' =>
			verbose = 1;
		* =>
			arg->usage();
		}

	argv := arg->argv();
	if(len argv < 1 || len argv > 2)
		arg->usage();

	remoteurl := hd argv;

	# Determine target directory
	dir: string;
	if(len argv == 2) {
		dir = hd tl argv;
	} else {
		# Extract repo name from URL
		dir = reponame(remoteurl);
	}

	if(verbose)
		sys->fprint(stderr, "cloning %s into %s\n", remoteurl, dir);

	# Into a directory that is not there, or has nothing in it: HEAD and
	# config of a repository already there were written over
	fd := sys->open(dir, Sys->OREAD);
	if(fd != nil) {
		(n, nil) := sys->dirread(fd);
		if(n != 0)
			fail(dir + " already exists and is not an empty directory");
	} else if(sys->create(dir, Sys->OREAD, Sys->DMDIR | 8r755) == nil)
		fail(sprint("mkdir %s: %r", dir));
	fd = nil;

	gitdir := dir + "/.git";
	(newrepo, ierr) := git->initrepo(gitdir, 0);
	if(ierr != nil)
		fail("initrepo: " + ierr);

	if(verbose)
		sys->fprint(stderr, "discovering refs...\n");

	# Discover remote refs
	(refs, caps, derr) := git->discover(remoteurl);
	if(derr != nil)
		fail("discover: " + derr);

	if(verbose) {
		skipped := 0;
		for(rl := refs; rl != nil; rl = tl rl) {
			r := hd rl;
			if(r.name == "HEAD"
			   || (len r.name > 11 && r.name[:11] == "refs/heads/")
			   || (len r.name > 10 && r.name[:10] == "refs/tags/"))
				sys->fprint(stderr, "  %s %s\n", r.hash.hex(), r.name);
			else
				skipped++;
		}
		if(skipped > 0)
			sys->fprint(stderr, "  (%d additional refs not shown)\n", skipped);
	}

	want := git->missing(newrepo, refs);
	if(want == nil) {
		writeconfig(gitdir, remoteurl);
		sys->fprint(stderr, "git/clone: warning: %s has no branches\n", remoteurl);
		return;
	}

	if(verbose)
		sys->fprint(stderr, "fetching %d objects...\n", listlen(want));

	# Fetch pack
	packname := "pack-fetch";
	packpath := gitdir + "/objects/pack/" + packname + ".pack";
	ferr := git->fetchpack(remoteurl, want, nil, packpath);
	if(ferr != nil)
		fail("fetchpack: " + ferr);

	if(verbose)
		sys->fprint(stderr, "indexing pack...\n");

	# Index the pack
	xerr := git->indexpack(packpath);
	if(xerr != nil)
		fail("indexpack: " + xerr);

	# Rename pack using its SHA-1 checksum
	check(git->renamepak(gitdir, packpath, packname));

	if(verbose)
		sys->fprint(stderr, "writing refs...\n");

	# Write refs: the remote's branches as origin's, its tags as tags.
	# (A loop here wrote each under the name the remote gave it.)
	uerr := git->updaterefs(gitdir, "origin", refs, 0);
	if(uerr != nil)
		sys->fprint(stderr, "git/clone: warning: %s\n", uerr);

	# Determine default branch and write local HEAD + branch ref
	defaultbranch := "main";
	headhash := git->nullhash();
	for(rl := refs; rl != nil; rl = tl rl) {
		r := hd rl;
		if(r.name == "HEAD") {
			headhash = r.hash;
			break;
		}
	}

	# Which branch HEAD is: as the server says, or one at its commit
	symref := "symref=HEAD:refs/heads/";
	for(; caps != nil; caps = tl caps)
		if(len hd caps > len symref && (hd caps)[:len symref] == symref)
			break;
	if(caps != nil)
		defaultbranch = (hd caps)[len symref:];
	else if(!headhash.isnil()) {
		for(rl = refs; rl != nil; rl = tl rl) {
			r := hd rl;
			if(r.hash.eq(headhash) && len r.name > 11 && r.name[:11] == "refs/heads/") {
				defaultbranch = r.name[11:];
				break;
			}
		}
	}

	# Write local branch ref
	if(!headhash.isnil())
		check(git->writeref(gitdir, "refs/heads/" + defaultbranch, headhash));

	check(git->writesymref(gitdir, "HEAD", "refs/heads/" + defaultbranch));
	writeconfig(gitdir, remoteurl);

	# Checkout working tree
	if(!headhash.isnil()) {
		if(verbose)
			sys->fprint(stderr, "checking out working tree...\n");

		(repo, oerr) := git->openrepo(gitdir);
		if(oerr != nil)
			fail("openrepo for checkout: " + oerr);

		(nil, cdata, cerr) := repo.readobj(headhash);
		if(cerr != nil)
			fail("read HEAD commit: " + cerr);

		(commit, cperr) := git->parsecommit(cdata);
		if(cperr != nil)
			fail("parse HEAD commit: " + cperr);

		coerr := repo.checkout(commit.tree, dir);
		if(coerr != nil)
			fail("checkout: " + coerr);
	}

	sys->print("cloned %s into %s\n", remoteurl, dir);
}

writeconfig(gitdir, remoteurl: string)
{
	fd := sys->open(gitdir + "/config", Sys->OWRITE);
	if(fd == nil)
		fail(sprint("config: %r"));
	sys->seek(fd, big 0, Sys->SEEKEND);
	if(sys->fprint(fd, "[remote \"origin\"]\n\turl = %s\n\tfetch = +refs/heads/*:refs/remotes/origin/*\n", remoteurl) < 0)
		fail(sprint("config: %r"));
}

reponame(urlstr: string): string
{
	# Extract repository name from URL
	s := urlstr;

	# Strip trailing /
	while(len s > 0 && s[len s - 1] == '/')
		s = s[:len s - 1];

	# Strip .git suffix
	if(len s > 4 && s[len s - 4:] == ".git")
		s = s[:len s - 4];

	# Get last path component
	for(i := len s - 1; i >= 0; i--)
		if(s[i] == '/')
			return s[i+1:];

	return s;
}

listlen(l: list of Hash): int
{
	n := 0;
	for(; l != nil; l = tl l)
		n++;
	return n;
}

fail(msg: string)
{
	sys->fprint(stderr, "git/clone: %s\n", msg);
	raise "fail:" + msg;
}

# a ref or pack that was not written is not passed over
check(err: string)
{
	if(err != nil)
		fail(err);
}
