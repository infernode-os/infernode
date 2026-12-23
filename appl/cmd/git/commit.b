implement Gitcommit;

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "draw.m";
include "arg.m";
	arg: Arg;
include "daytime.m";
	daytime: Daytime;

include "git.m";
	git: Git;
	Hash, Repo: import git;

Gitcommit: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

stderr: ref Sys->FD;

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);

	arg = load Arg Arg->PATH;
	daytime = load Daytime Daytime->PATH;
	if(daytime == nil)
		fail(sprint("load Daytime: %r"));

	git = load Git Git->PATH;
	if(git == nil)
		fail(sprint("load Git: %r"));

	err := git->init();
	if(err != nil)
		fail("git init: " + err);

	arg->init(args);
	arg->setusage(arg->progname() + " -m 'message' [dir]");

	msg: string;
	verbose := 0;
	while((ch := arg->opt()) != 0)
		case ch {
		'm' =>
			msg = arg->earg();
		'v' =>
			verbose = 1;
		* =>
			arg->usage();
		}

	if(msg == nil)
		fail("commit message required (-m)");

	argv := arg->argv();
	dir := ".";
	if(len argv >= 1)
		dir = hd argv;

	(gitdir, nil, nil, derr) := git->repopath(dir);
	if(derr != nil)
		fail(derr);

	(repo, oerr) := git->openrepo(gitdir);
	if(oerr != nil)
		fail("openrepo: " + oerr);

	# Load index
	(entries, lerr) := git->loadindex(gitdir);
	if(lerr != nil)
		fail("loadindex: " + lerr);

	(headref, herr) := repo.head();
	if(herr != nil)
		fail("HEAD: " + herr);
	if(!git->validrefname(headref))
		fail("HEAD is not on a branch");
	(parenthash, tree, terr) := repo.headtree();
	if(terr != nil)
		fail("HEAD: " + terr);
	nfiles: int;
	(nfiles, derr) = git->indexdiff(repo, entries, tree);
	if(derr != nil)
		fail("HEAD: " + derr);
	if(nfiles == 0)
		fail("nothing to commit (nothing is staged; use git/add first)");

	(roothash, wterr) := git->writetree(gitdir, entries);
	if(wterr != nil)
		fail("write tree: " + wterr);
	if(verbose)
		sys->fprint(stderr, "tree %s\n", roothash.hex());

	# Build author/committer identity
	identity := getidentity(gitdir);
	now := daytime->now();
	timestamp := sprint("%s %d +0000", identity, now);

	# Build commit object data
	committext := "tree " + roothash.hex() + "\n";
	if(!parenthash.isnil())
		committext += "parent " + parenthash.hex() + "\n";
	committext += "author " + timestamp + "\n";
	committext += "committer " + timestamp + "\n";
	committext += "\n";
	committext += msg + "\n";

	(commithash, werr) := git->writelooseobj(gitdir, git->OBJ_COMMIT, array of byte committext);
	if(werr != nil)
		fail("write commit: " + werr);

	# Update branch ref
	check(git->writeref(gitdir, headref, commithash));

	# Clear index
	check(git->clearindex(gitdir));

	if(verbose)
		sys->fprint(stderr, "commit %s\n", commithash.hex());

	short := commithash.hex()[:7];
	sys->print("[%s %s] %s\n", branchname(headref), short, msg);
	sys->print(" %d file(s) changed\n", nfiles);
}

# Read author identity from .git/config [user] section, or fall back to /dev/user.
getidentity(gitdir: string): string
{
	name := git->config(gitdir, "user", "name");
	email := git->config(gitdir, "user", "email");

	if(name == nil) {
		fd := sys->open("/dev/user", Sys->OREAD);
		if(fd != nil) {
			buf := array [256] of byte;
			n := sys->read(fd, buf, len buf);
			if(n > 0)
				name = string buf[:n];
		}
		if(name == nil)
			name = "unknown";
	}
	if(email == nil)
		email = name + "@infernode";

	return plain(name) + " <" + plain(email) + ">";
}

# what a commit's author line may have in a name: one with a newline in it
# was a header of its own
plain(s: string): string
{
	t := "";
	for(i := 0; i < len s; i++)
		if(s[i] >= ' ' && s[i] != 16r7f && s[i] != '<' && s[i] != '>')
			t[len t] = s[i];
	return t;
}

branchname(headref: string): string
{
	if(len headref > 11 && headref[:11] == "refs/heads/")
		return headref[11:];
	return headref;
}

fail(msg: string)
{
	sys->fprint(stderr, "git/commit: %s\n", msg);
	raise "fail:" + msg;
}

# a ref or pack that was not written is not passed over
check(err: string)
{
	if(err != nil)
		fail(err);
}
