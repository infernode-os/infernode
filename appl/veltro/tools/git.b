implement ToolGit;

#
# git - Git repository access for Veltro agents
#
# Read operations go through git/fs mounted at /mnt/git.
# Write operations go through a worker thread that retains
# the unrestricted namespace (spawned before restriction).
#

include "sys.m";
	sys: Sys;
	sprint: import sys;

include "draw.m";

include "string.m";
	str: String;

include "daytime.m";
	daytime: Daytime;

include "git.m";
	git: Git;
	Hash, Repo, Commit, TreeEntry, IndexEntry, Ref, RefUpdate: import git;

include "url.m";
	url: Url;

include "factotum.m";
	factotum: Factotum;

include "../tool.m";

ToolGit: module {
	init: fn(): string;
	name: fn(): string;
	doc:  fn(): string;
	exec: fn(args: string): string;
	schema: fn(): string;
};

Gitfs: module {
	init: fn(nil: ref Draw->Context, args: list of string);
};

gitavail := 0;
workeravail := 0;
gitdir: string;		# the repository's .git, an absolute path
startdir: string;	# directory the tool was started in, absolute
workcmd: chan of (string, chan of string);

init(): string
{
	sys = load Sys Sys->PATH;
	if(sys == nil)
		return "cannot load Sys";
	str = load String String->PATH;
	if(str == nil)
		return "cannot load String";
	url = load Url Url->PATH;
	if(url == nil)
		return "cannot load Url";
	factotum = load Factotum Factotum->PATH;
	if(factotum == nil)
		return "cannot load Factotum";
	factotum->init();

	# The repository is the one the tool server was started in, found
	# as git finds it: the directory's .git, or its parent's, up to the
	# root.  It was /.git, the root of the name space (a development
	# tree's own repository, or none), whatever the agent was working
	# in, while writes went to the one found from here: in Xenith's
	# Agent window git status described another repository than the
	# one git add changed.
	fd := sys->open(".", Sys->OREAD);
	if(fd != nil)
		startdir = sys->fd2path(fd);
	fd = nil;
	if(startdir == nil || startdir == "")
		return "cannot determine git working directory";
	gitdir = findrepo();
	if(gitdir == nil)
		return nil;  # No repo; exec() will return errors

	# Mount git/fs at /mnt/git before namespace restriction
	ready := chan of int;
	spawn mountgitfs(ready);
	result := <-ready;
	if(result > 0)
		gitavail = 1;

	# Start worker thread for write operations (before restriction)
	workcmd = chan of (string, chan of string);
	wready := chan of int;
	spawn gitworker(wready);
	wresult := <-wready;
	if(wresult > 0)
		workeravail = 1;

	return nil;
}

# The .git of the repository the current directory is in, absolute.
findrepo(): string
{
	fd := sys->open(".", Sys->OREAD);
	if(fd == nil)
		return nil;
	dir := sys->fd2path(fd);
	fd = nil;
	while(dir != nil && dir != "") {
		(ok, d) := sys->stat(dir + "/.git");
		if(ok >= 0 && (d.mode & Sys->DMDIR))
			return dir + "/.git";
		if(dir == "/")
			break;
		i := len dir - 1;
		while(i > 0 && dir[i] != '/')
			i--;
		dir = dir[0:i];
		if(dir == "")
			dir = "/";
	}
	return nil;
}

mountgitfs(ready: chan of int)
{
	# The mount is made here, in the tool server's name space, where each
	# call's restriction finds /mnt/git and keeps it for this tool.  It
	# was made after a FORKNS (taken so that NODEVS would not reach the
	# dispatcher), so no call ever saw it: status, log, branch and cat
	# described an empty repository whatever was in it.  git/fs now gives
	# up device attach and host symlinks itself (-n), in its own
	# processes' name spaces.
	gitfs := load Gitfs "/dis/cmd/git/fs.dis";
	if(gitfs == nil) {
		ready <-= 0;
		return;
	}

	# git/fs says where it mounted on standard output, which in Xenith
	# is the +Errors window: an Agent window opened one, saying it.
	# (A file descriptor group of its own, holding nothing else of the
	# tool server's.)
	sys->pctl(Sys->NEWFD, 0 :: 1 :: 2 :: nil);
	null := sys->open("/dev/null", Sys->OWRITE);
	if(null != nil)
		sys->dup(null.fd, 1);
	null = nil;
	{
		gitfs->init(nil, "git/fs" :: "-n" :: "-m" :: "/mnt/git" :: gitdir :: nil);
		ready <-= 1;
	} exception {
	"*" =>
		ready <-= 0;
	}
}

# Worker thread runs before namespace restriction.
# It retains access to /.git and can perform write operations.
gitworker(ready: chan of int)
{
	# The worker needs the repository view from before Veltro narrows the
	# namespace, not the right to attach devices or follow a host symlink out
	# of that tree.  Give NODEVS a private namespace group so this does not
	# affect the dispatcher or another worker.
	sys->pctl(Sys->FORKNS, nil);
	sys->pctl(Sys->NODEVS, nil);

	# No descriptor of the tool server's, and nothing on its console: a
	# remote's progress text (side band 2) is printed by the library on
	# standard error, which was the operator's terminal.
	# (0, 1 and 2 are held open on /dev/null for as long as the worker
	# lives, so that no file it opens later is taken for one of them.)
	sys->pctl(Sys->NEWFD, nil);
	stdfds := array[3] of ref Sys->FD;
	for(nfd := 0; nfd < len stdfds; nfd++)
		stdfds[nfd] = sys->open("/dev/null", Sys->ORDWR);

	wgit := load Git Git->PATH;
	if(wgit == nil) {
		ready <-= 0;
		return;
	}
	werr := wgit->init();
	if(werr != nil) {
		ready <-= 0;
		return;
	}
	# Repo's and Hash's methods are called through git, the module they
	# are imported from: nil until now, so every commit failed with
	# "module not loaded" (repo.head()).
	git = wgit;

	wdaytime := load Daytime Daytime->PATH;
	if(wdaytime == nil) {
		ready <-= 0;
		return;
	}

	(repo, oerr) := wgit->openrepo(gitdir);
	if(oerr != nil) {
		ready <-= 0;
		return;
	}

	reporoot := ".";
	if(len gitdir > 5 && gitdir[len gitdir - 5:] == "/.git")
		reporoot = gitdir[:len gitdir - 5];

	ready <-= 1;

	# Dispatch loop
	for(;;) {
		(cmdline, reply) := <-workcmd;
		(cmd, rest) := splitword(cmdline);
		rest = strip(rest);

		r := "";
		{
			case cmd {
			"add" =>
				r = workadd(wgit, gitdir, reporoot, rest);
			"commit" =>
				r = workcommit(wgit, wdaytime, repo, gitdir, rest);
			"push" =>
				r = workpush(wgit, repo, gitdir, rest);
			"fetch" =>
				r = workfetch(wgit, repo, gitdir, rest);
				# the fetched pack is found when the repository is
				# opened: until then a merge could not read it
				(nrepo, nerr) := wgit->openrepo(gitdir);
				if(nerr == nil)
					repo = nrepo;
			"branch-create" =>
				r = workbranchcreate(wgit, repo, gitdir, rest);
			"branch-delete" =>
				r = workbranchdelete(wgit, gitdir, rest);
			"checkout" =>
				r = workcheckout(wgit, repo, gitdir, reporoot, rest);
			"merge" =>
				r = workmerge(wgit, repo, gitdir, reporoot, rest);
			"rm" =>
				r = workrm(wgit, gitdir, reporoot, rest);
			"status" =>
				r = workstatus(wgit, repo, gitdir, reporoot);
			* =>
				r = "error: unknown worker command: " + cmd;
			}
		} exception e {
		"fail:*" =>
			r = "error: " + e[5:];
		"*" =>
			r = "error: " + e;
		}

		reply <-= r;
	}
}

# --- status: what is staged, changed and untracked ---

MAXSTATUS: con 200;	# lines of each kind shown
MAXHASH: con 64*1024*1024;	# larger files are not read to compare

workstatus(wgit: Git, repo: ref Repo, gitdir, reporoot: string): string
{
	head := headentries(wgit, repo);
	staged := 0;
	(ok, nil) := sys->stat(gitdir + "/inferno-index");
	if(ok >= 0)
		staged = 1;
	(index, lerr) := wgit->loadindex(gitdir);
	if(lerr != nil)
		return "error: loadindex: " + lerr;
	if((ierr := validateindex(index)) != nil)
		return ierr;

	out := "";
	if(staged) {
		s := "";
		for(il := index; il != nil; il = tl il) {
			e := hd il;
			h := findentry(head, e.path);
			if(h == nil)
				s += "\tnew file:   " + e.path + "\n";
			else if(!h.hash.eq(e.hash))
				s += "\tmodified:   " + e.path + "\n";
		}
		for(hl := head; hl != nil; hl = tl hl)
			if(findentry(index, (hd hl).path) == nil)
				s += "\tdeleted:    " + (hd hl).path + "\n";
		if(s != "")
			out += "Changes to be committed:\n" + s;
	}

	s := "";
	n := 0;
	for(il := index; il != nil && n < MAXSTATUS; il = tl il) {
		e := hd il;
		(fok, d) := sys->stat(reporoot + "/" + e.path);
		if(fok < 0) {
			s += "\tdeleted:    " + e.path + "\n";
			n++;
		} else if(d.length > big MAXHASH)
			continue;
		else if(!filehash(wgit, reporoot + "/" + e.path).eq(e.hash)) {
			s += "\tmodified:   " + e.path + "\n";
			n++;
		}
	}
	if(s != "")
		out += "Changes not staged for commit:\n" + s;

	tracked: list of string;
	for(il = index; il != nil; il = tl il)
		tracked = (hd il).path :: tracked;
	untracked := walkuntracked(reporoot, "", tracked, nil);
	s = "";
	n = 0;
	for(; untracked != nil && n < MAXSTATUS; untracked = tl untracked) {
		s += "\t" + hd untracked + "\n";
		n++;
	}
	if(s != "")
		out += "Untracked files:\n" + s;
	if(out == "")
		out = "nothing to commit, working tree clean\n";
	return out;
}

findentry(l: list of IndexEntry, path: string): ref IndexEntry
{
	for(; l != nil; l = tl l)
		if((hd l).path == path)
			return ref hd l;
	return nil;
}

filehash(wgit: Git, path: string): Hash
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return wgit->nullhash();
	data := array[0] of byte;
	buf := array[65536] of byte;
	while((n := sys->read(fd, buf, len buf)) > 0) {
		nd := array[len data + n] of byte;
		nd[0:] = data;
		nd[len data:] = buf[0:n];
		data = nd;
	}
	return wgit->hashobj(wgit->OBJ_BLOB, data);
}

# HEAD's files, as index entries
headentries(wgit: Git, repo: ref Repo): list of IndexEntry
{
	(headref, herr) := repo.head();
	if(herr != nil)
		return nil;
	(h, rerr) := repo.readref(headref);
	if(rerr != nil || h.isnil())
		return nil;
	(otype, data, oerr) := repo.readobj(h);
	if(oerr != nil || otype != wgit->OBJ_COMMIT)
		return nil;
	(c, cerr) := wgit->parsecommit(data);
	if(cerr != nil)
		return nil;
	return treeentries(wgit, repo, c.tree, "", nil);
}

treeentries(wgit: Git, repo: ref Repo, h: Hash, prefix: string, acc: list of IndexEntry): list of IndexEntry
{
	(otype, data, err) := repo.readobj(h);
	if(err != nil || otype != wgit->OBJ_TREE)
		return acc;
	(ents, perr) := wgit->parsetree(data);
	if(perr != nil)
		return acc;
	for(i := 0; i < len ents; i++) {
		te := ents[i];
		if(te.mode == 8r40000) {
			acc = treeentries(wgit, repo, te.hash, prefix + te.name + "/", acc);
			continue;
		}
		e: IndexEntry;
		e.mode = te.mode;
		e.hash = te.hash;
		e.path = prefix + te.name;
		acc = e :: acc;
	}
	return acc;
}

# Untracked files under dir, a directory with nothing tracked in it
# given as itself (dir/), as git gives it
walkuntracked(root, dir: string, tracked: list of string, acc: list of string): list of string
{
	path := root;
	if(dir != "")
		path = root + "/" + dir;
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return acc;
	for(;;) {
		(n, ents) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++) {
			name := ents[i].name;
			if(dir == "" && name == ".git")
				continue;
			rel := name;
			if(dir != "")
				rel = dir + "/" + name;
			if(ents[i].mode & Sys->DMDIR) {
				if(hastracked(tracked, rel + "/"))
					acc = walkuntracked(root, rel, tracked, acc);
				else
					acc = rel + "/" :: acc;
			} else if(!inlist(tracked, rel))
				acc = rel :: acc;
		}
	}
	return acc;
}

hastracked(tracked: list of string, prefix: string): int
{
	for(; tracked != nil; tracked = tl tracked)
		if(len hd tracked > len prefix && (hd tracked)[0:len prefix] == prefix)
			return 1;
	return 0;
}

inlist(l: list of string, s: string): int
{
	for(; l != nil; l = tl l)
		if(hd l == s)
			return 1;
	return 0;
}

name(): string
{
	return "git";
}

doc(): string
{
	return "Git - Repository access and management\n\n" +
		"Read commands:\n" +
		"  git status              Current branch and HEAD commit\n" +
		"  git log [n]             Last n commits (default 10, max 50)\n" +
		"  git show <hash>         Show commit details by hash or branch\n" +
		"  git branch              List branches (with a name: branch-create)\n" +
		"  git tag                 List tags\n" +
		"  git cat <path> [ref]    Show file content at HEAD or ref\n\n" +
		"Write commands:\n" +
		"  git add <path> [path..] Stage files for commit\n" +
		"  git commit <message>    Commit staged changes\n" +
		"  git push [remote]       Push current branch to remote\n" +
		"  git fetch [remote]      Fetch from remote\n" +
		"  git branch-create <n>   Create new branch at HEAD\n" +
		"  git branch-delete <n>   Delete a branch\n" +
		"  git checkout <branch>   Switch to branch\n" +
		"  git merge <branch>      Fast-forward merge branch into current\n" +
		"  git rm <path> [path..]  Remove files from index and working tree\n";
}

schema(): string
{
	return "{" +
		"\"name\":\"git\"," +
		"\"description\":\"Git repository access and management. Read operations go through git/fs; write operations call git via the host.\"," +
		"\"parameters\":{" +
			"\"type\":\"object\"," +
			"\"properties\":{" +
				"\"subcommand\":{\"type\":\"string\",\"description\":\"One of: status, log, show, branch, tag, cat, add, commit, push, fetch, branch-create, branch-delete, checkout, merge, rm.\"}," +
				"\"args\":{\"type\":\"string\",\"description\":\"Subcommand arguments: count for log; hash for show; path [ref] for cat; paths for add/rm; message for commit; remote for push/fetch; branch name for branch-create/branch-delete/checkout/merge. Omit for status/tag, and for branch to list them (branch with a name creates it).\"}" +
			"}," +
			"\"required\":[\"subcommand\"]" +
		"}" +
	"}";
}

exec(args: string): string
{
	if(sys == nil)
		init();
	if(!gitavail)
		return "error: no git repository available";

	args = strip(args);
	if(args == "")
		return "error: usage: git <subcommand> [args]";

	(cmd, rest) := splitword(args);
	rest = strip(rest);

	# Read operations — go through git/fs.  A file that cannot be opened
	# reads as nothing, which is also what an empty repository reads as:
	# say so when it is the file system that is missing.
	case cmd {
	"status" or "log" or "show" or "branch" or "branches" or
	"tag" or "tags" or "cat" =>
		(fsok, nil) := sys->stat("/mnt/git/ctl");
		if(fsok < 0)
			return "error: the repository's file system is not mounted at /mnt/git";
	}
	case cmd {
	"status" =>
		return gitstatus();
	"log" =>
		n := 10;
		if(rest != "")
			n = int rest;
		if(n < 1)
			n = 1;
		if(n > 50)
			n = 50;
		return gitlog(n);
	"show" =>
		if(rest == "")
			return "error: usage: git show <hash|branch>";
		return gitshow(rest);
	"branch" or "branches" =>
		if(rest == "")
			return gitbranch();
		# branch with args is a write op
		return workercall("branch-create " + rest);
	"branch-create" =>
		return workercall("branch-create " + rest);
	"branch-delete" =>
		return workercall("branch-delete " + rest);
	"tag" or "tags" =>
		return gittag();
	"cat" =>
		return gitcat(rest);
	}

	# Write operations — go through worker thread
	case cmd {
	"add" or "commit" or "push" or "fetch" or
	"checkout" or "merge" or "rm" =>
		return workercall(cmd + " " + rest);
	}

	return "error: unknown subcommand: " + cmd +
		"\nAvailable: status, log, show, branch, tag, cat, " +
		"add, commit, push, fetch, checkout, merge, rm";
}

workercall(cmdline: string): string
{
	if(!workeravail)
		return "error: git write operations not available";

	reply := chan of string;
	workcmd <-= (cmdline, reply);
	return <-reply;
}

# --- Read operations (git/fs) ---

gitstatus(): string
{
	branch := strip(readfile("/mnt/git/ctl"));
	if(branch == "")
		branch = "(unknown)";

	headhash := strip(readfile("/mnt/git/HEAD/hash"));
	if(headhash == "")
		return "On branch " + branch + "\n(no commits)";

	headmsg := strip(readfile("/mnt/git/HEAD/msg"));
	(firstline, nil) := splitline(headmsg);

	st := "On branch " + branch + "\n" +
		"HEAD " + shorthash(headhash) + " " + firstline;
	# What has changed, from the worker, which can see the work tree
	# (status described HEAD alone: a tree with changes was said clean)
	if(workeravail)
		st += "\n" + workercall("status");
	return st;
}

gitlog(n: int): string
{
	result := "";

	hash := strip(readfile("/mnt/git/HEAD/hash"));
	if(hash == "")
		return "(no commits)";

	author := strip(readfile("/mnt/git/HEAD/author"));
	msg := strip(readfile("/mnt/git/HEAD/msg"));
	(firstline, nil) := splitline(msg);
	result = shorthash(hash) + " " + firstline + "\n";
	result += "  Author: " + author + "\n";

	parent := strip(readfile("/mnt/git/HEAD/parent"));

	for(i := 1; i < n && parent != "" && parent != "nil"; i++) {
		objdir := "/mnt/git/object/" + parent;

		author = strip(readfile(objdir + "/author"));
		msg = strip(readfile(objdir + "/msg"));
		(firstline, nil) = splitline(msg);

		result += "\n" + shorthash(parent) + " " + firstline + "\n";
		result += "  Author: " + author + "\n";

		parent = strip(readfile(objdir + "/parent"));
	}

	return result;
}

gitshow(gitref: string): string
{
	objdir: string;

	if(len gitref == 40) {
		if(!ishexhash(gitref))
			return "error: invalid object hash";
		objdir = "/mnt/git/object/" + gitref;
	} else {
		if((verr := validatebranchname(gitref)) != nil)
			return verr;
		hash := strip(readfile("/mnt/git/branch/heads/" + gitref + "/hash"));
		if(hash != "") {
			objdir = "/mnt/git/object/" + hash;
			gitref = hash;
		} else {
			hash = strip(readfile("/mnt/git/tag/" + gitref + "/hash"));
			if(hash != "") {
				objdir = "/mnt/git/object/" + hash;
				gitref = hash;
			} else
				return "error: cannot find ref: " + gitref;
		}
	}

	otype := strip(readfile(objdir + "/type"));
	if(otype == "")
		return "error: object not found: " + gitref;

	case otype {
	"commit" =>
		chash := strip(readfile(objdir + "/hash"));
		cauthor := strip(readfile(objdir + "/author"));
		ccommitter := strip(readfile(objdir + "/committer"));
		cmsg := strip(readfile(objdir + "/msg"));
		cparent := strip(readfile(objdir + "/parent"));

		cresult := "commit " + chash + "\n";
		cresult += "Author: " + cauthor + "\n";
		cresult += "Committer: " + ccommitter + "\n";
		if(cparent != "" && cparent != "nil")
			cresult += "Parent: " + cparent + "\n";
		cresult += "\n" + cmsg;
		return cresult;

	"blob" =>
		bdata := readfile(objdir + "/data");
		if(bdata == "")
			return "(empty blob)";
		return bdata;

	"tree" =>
		return "tree " + gitref + "\n(use 'git cat <path>' to view files)";

	"tag" =>
		ttagger := strip(readfile(objdir + "/tagger"));
		tmsg := strip(readfile(objdir + "/msg"));
		tresult := "tag " + gitref + "\n";
		if(ttagger != "")
			tresult += "Tagger: " + ttagger + "\n";
		if(tmsg != "")
			tresult += "\n" + tmsg;
		return tresult;

	* =>
		return "object " + gitref + " type=" + otype;
	}
}

gitbranch(): string
{
	current := strip(readfile("/mnt/git/ctl"));

	entries := listdir("/mnt/git/branch/heads");
	if(entries == nil)
		return "(no branches)";

	result := "";
	for(; entries != nil; entries = tl entries) {
		bname := hd entries;
		if(bname == current)
			result += "* " + bname + "\n";
		else
			result += "  " + bname + "\n";
	}

	remotes := listdir("/mnt/git/branch/remotes");
	for(; remotes != nil; remotes = tl remotes) {
		remote := hd remotes;
		rbranches := listdir("/mnt/git/branch/remotes/" + remote);
		for(; rbranches != nil; rbranches = tl rbranches)
			result += "  remotes/" + remote + "/" + hd rbranches + "\n";
	}

	return result;
}

gittag(): string
{
	entries := listdir("/mnt/git/tag");
	if(entries == nil)
		return "(no tags)";

	result := "";
	for(; entries != nil; entries = tl entries)
		result += hd entries + "\n";

	return result;
}

gitcat(args: string): string
{
	if(args == "")
		return "error: usage: git cat <path> [ref]";

	(fpath, gitref) := splitword(args);
	gitref = strip(gitref);
	perr: string;
	(fpath, perr) = cleanrelpath(fpath);
	if(perr != nil)
		return perr;

	treepath: string;
	if(gitref == "") {
		treepath = "/mnt/git/HEAD/tree/" + fpath;
	} else {
		# (a ref of 40 characters was taken for a hash unlooked at, and
		# walked as a branch's name first)
		if(!ishexhash(gitref) && (verr := validatebranchname(gitref)) != nil)
			return verr;
		hash := strip(readfile("/mnt/git/branch/heads/" + gitref + "/hash"));
		if(hash == "") {
			if(ishexhash(gitref))
				hash = gitref;
			else
				return "error: cannot find ref: " + gitref;
		}
		treepath = "/mnt/git/object/" + hash + "/tree/" + fpath;
	}

	fd := sys->open(treepath, Sys->OREAD);
	if(fd == nil)
		return "error: file not found: " + fpath;
	fd = nil;
	content := readfile(treepath);
	if(content == "")
		return "(empty file)";

	return content;
}

# --- Write operations (worker thread) ---

workadd(wgit: Git, gitdir, reporoot, args: string): string
{
	if(args == "")
		return "error: usage: git add <path> [path ...]";

	paths := splitargs(args);

	# Load existing index
	(entries, lerr) := wgit->loadindex(gitdir);
	if(lerr != nil)
		return "error: loadindex: " + lerr;
	if((ierr := validateindex(entries)) != nil)
		return ierr;

	added := 0;
	for(; paths != nil; paths = tl paths) {
		(relpath, perr) := cleanrelpath(hd paths);
		if(perr != nil)
			return perr;
		# "." is the directory itself: as startdir/. its files were
		# recorded as ./name, which the index is then refused for, at
		# every add, commit and rm until it was removed by hand
		path := startdir;
		if(relpath != ".")
			path += "/" + relpath;
		(rc, dir) := sys->stat(path);
		if(rc < 0)
			return "error: cannot add " + relpath + ": no such file in the work tree";

		if(dir.qid.qtype & Sys->QTDIR)
			(entries, added) = adddir(wgit, gitdir, reporoot, path, entries, added);
		else
			(entries, added) = addfile(wgit, gitdir, reporoot, path, entries, added);
	}

	# never keep an index that would be refused when it is read
	if((ierr = validateindex(entries)) != nil)
		return ierr + "; nothing added";
	serr := wgit->saveindex(gitdir, entries);
	if(serr != nil)
		return "error: saveindex: " + serr;

	return sprint("added %d file(s)", added);
}

adddir(wgit: Git, gitdir, reporoot, dirpath: string, entries: list of IndexEntry, added: int): (list of IndexEntry, int)
{
	fd := sys->open(dirpath, Sys->OREAD);
	if(fd == nil)
		return (entries, added);

	for(;;) {
		(n, dirs) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++) {
			dname := dirs[i].name;
			if(dname == ".git")
				continue;
			fullpath := dirpath + "/" + dname;
			if(dirs[i].qid.qtype & Sys->QTDIR)
				(entries, added) = adddir(wgit, gitdir, reporoot, fullpath, entries, added);
			else
				(entries, added) = addfile(wgit, gitdir, reporoot, fullpath, entries, added);
		}
	}
	return (entries, added);
}

addfile(wgit: Git, gitdir, reporoot, filepath: string, entries: list of IndexEntry, added: int): (list of IndexEntry, int)
{
	fd := sys->open(filepath, Sys->OREAD);
	if(fd == nil)
		return (entries, added);  # skip unreadable
	(rc, dir) := sys->fstat(fd);
	if(rc < 0)
		return (entries, added);

	size := int dir.length;
	data := array[size] of byte;
	total := 0;
	while(total < size) {
		n := sys->read(fd, data[total:], size - total);
		if(n <= 0)
			break;
		total += n;
	}
	data = data[:total];

	(h, werr) := wgit->writelooseobj(gitdir, wgit->OBJ_BLOB, data);
	if(werr != nil)
		return (entries, added);  # skip on error

	mode := 8r100644;
	if(dir.mode & 8r111)
		mode = 8r100755;

	relpath := relativepath(reporoot, filepath);

	e: IndexEntry;
	e.mode = mode;
	e.hash = h;
	e.path = relpath;

	# Replace existing or append
	result: list of IndexEntry;
	replaced := 0;
	for(el := entries; el != nil; el = tl el) {
		existing := hd el;
		if(existing.path == relpath) {
			result = e :: result;
			replaced = 1;
		} else
			result = existing :: result;
	}
	if(!replaced)
		result = e :: result;

	entries = revlist(result);
	return (entries, added + 1);
}

workcommit(wgit: Git, wdaytime: Daytime, repo: ref Repo, gitdir, msg: string): string
{
	if(msg == "")
		return "error: usage: git commit <message>";

	(entries, lerr) := wgit->loadindex(gitdir);
	if(lerr != nil)
		return "error: loadindex: " + lerr;
	if((ierr := validateindex(entries)) != nil)
		return ierr;
	if(entries == nil)
		return "error: nothing to commit (use git add first)";

	roothash := buildtree(wgit, gitdir, entries);

	(headref, herr) := repo.head();
	if(herr != nil)
		return "error: HEAD: " + herr;

	parenthash := wgit->nullhash();
	(ph, prerr) := repo.readref(headref);
	if(prerr == nil)
		parenthash = ph;

	identity := getidentity(wgit, gitdir);
	now := wdaytime->now();
	timestamp := sprint("%s %d +0000", identity, now);

	committext := "tree " + roothash.hex() + "\n";
	if(!parenthash.isnil())
		committext += "parent " + parenthash.hex() + "\n";
	committext += "author " + timestamp + "\n";
	committext += "committer " + timestamp + "\n";
	committext += "\n";
	committext += msg + "\n";

	(commithash, werr) := wgit->writelooseobj(gitdir, wgit->OBJ_COMMIT, array of byte committext);
	if(werr != nil)
		return "error: write commit: " + werr;

	# (the ref's write went unlooked at, and the index was cleared and
	# the commit reported whether or not the branch had moved)
	if((rferr := wgit->writeref(gitdir, headref, commithash)) != nil)
		return "error: commit " + commithash.hex()[:7] + " was written but the branch was not moved: " + rferr;
	clrerr := wgit->clearindex(gitdir);

	nfiles := 0;
	for(el := entries; el != nil; el = tl el)
		nfiles++;

	branch := headref;
	if(len headref > 11 && headref[:11] == "refs/heads/")
		branch = headref[11:];

	# (nfiles is the whole index, every file of the tree, not what
	# changed: it was given as "files changed".)
	r := sprint("[%s %s] %s\n %d file(s) in the tree",
		branch, commithash.hex()[:7], msg, nfiles);
	if(clrerr != nil)
		r += "\nwarning: the index was not cleared: " + clrerr;
	return r;
}

workpush(wgit: Git, repo: ref Repo, gitdir, args: string): string
{
	remote := "origin";
	if(args != "")
		remote = args;
	if((verr := validateremotename(remote)) != nil)
		return verr;

	remoteurl := wgit->getremoteurl(gitdir, remote);
	if(remoteurl == nil)
		return "error: no url for remote: " + remote;

	(headref, herr) := repo.head();
	if(herr != nil)
		return "error: HEAD: " + herr;

	branch := "";
	if(len headref > 11 && headref[:11] == "refs/heads/")
		branch = headref[11:];
	else
		return "error: HEAD is not on a branch";

	(localhash, lrerr) := repo.readref(headref);
	if(lrerr != nil)
		return "error: resolve HEAD: " + lrerr;

	dstrefname := "refs/heads/" + branch;

	(refs, nil, derr) := wgit->discover_receive(remoteurl);
	if(derr != nil)
		return "error: discover: " + scrub(derr, remoteurl);

	oldhash := wgit->nullhash();
	for(rl := refs; rl != nil; rl = tl rl) {
		r := hd rl;
		if(r.name == dstrefname) {
			oldhash = r.hash;
			break;
		}
	}

	if(localhash.eq(oldhash))
		return "Everything up-to-date";

	# Collect remote hashes as have set
	have: list of Hash;
	for(rl = refs; rl != nil; rl = tl rl)
		have = (hd rl).hash :: have;

	want := localhash :: nil;
	(objects, eerr) := wgit->enumobjects(repo, want, have);
	if(eerr != nil)
		return "error: enumobjects: " + eerr;

	nobj := 0;
	for(ol := objects; ol != nil; ol = tl ol)
		nobj++;

	(packdata, perr) := wgit->writepack(objects);
	if(perr != nil)
		return "error: writepack: " + perr;

	creds := gitcredentials(remoteurl);
	if(creds == nil)
		return "error: no factotum credentials for git remote";

	upd := ref RefUpdate(oldhash, localhash, dstrefname);
	updates := upd :: nil;

	serr := wgit->sendpack(remoteurl, updates, packdata, creds);
	if(serr != nil)
		return "error: push: " + scrub(serr, remoteurl);

	return sprint("To %s\n   %s..%s  %s -> %s",
		safeurl(remoteurl), oldhash.hex()[:7], localhash.hex()[:7], branch, branch);
}

# A remote's URL as it may be shown: without the user and password some
# configurations keep in it.  The URL was given back whole in push's and
# fetch's answers, so a token in .git/config reached the model.
safeurl(u: string): string
{
	return cut(u, userinfo(u));
}

# an error's text, which may quote the URL, likewise
scrub(s, u: string): string
{
	return cut(s, userinfo(u));
}

# u's "user:password@", or nil
userinfo(u: string): string
{
	for(i := 0; i + 2 < len u; i++)
		if(u[i:i+3] == "://") {
			at := -1;
			for(k := i + 3; k < len u && u[k] != '/' && u[k] != '?' && u[k] != '#'; k++)
				if(u[k] == '@')
					at = k;
			if(at >= 0)
				return u[i+3:at+1];
			break;
		}
	return nil;
}

# s without any occurrence of sub
cut(s, sub: string): string
{
	if(sub == nil || sub == "")
		return s;
	out := "";
	for(i := 0; i < len s; ) {
		if(i + len sub <= len s && s[i:i+len sub] == sub)
			i += len sub;
		else
			out[len out] = s[i++];
	}
	return out;
}

gitcredentials(remoteurl: string): string
{
	if(factotum == nil || url == nil)
		return nil;
	u := url->makeurl(remoteurl);
	# A key is asked for by the host it is for.  With no host in the URL
	# the question was for any service=git key, whoever it was for.
	if(u == nil || u.host == nil || u.host == "")
		return nil;
	keyspec := "proto=pass service=git dom=" + u.host;
	(user, password) := factotum->getuserpasswd(keyspec);
	if(password == nil || password == "")
		return nil;
	if(user == nil || user == "")
		user = "git";
	return user + ":" + password;
}

workfetch(wgit: Git, repo: ref Repo, gitdir, args: string): string
{
	remote := "origin";
	if(args != "")
		remote = args;
	if((verr := validateremotename(remote)) != nil)
		return verr;

	remoteurl := wgit->getremoteurl(gitdir, remote);
	if(remoteurl == nil)
		return "error: no url for remote: " + remote;

	# Discover remote refs
	(refs, nil, derr) := wgit->discover(remoteurl);
	if(derr != nil)
		return "error: discover: " + scrub(derr, remoteurl);

	# The names are the remote's, and each becomes a file's under .git.
	# One that is no ref's name ("refs/heads/../../x") is a remote not to
	# take anything from: the name was joined to .git and written.
	for(cl := refs; cl != nil; cl = tl cl) {
		rn := (hd cl).name;
		if(rn == "HEAD")
			continue;
		if(len rn > 3 && rn[len rn - 3:] == "^{}")
			rn = rn[0:len rn - 3];
		if(!wgit->validrefname(rn))
			return "error: the remote advertises a ref whose name is not a ref's; nothing fetched";
	}

	# Build want/have lists
	want: list of Hash;
	for(rl := refs; rl != nil; rl = tl rl) {
		r := hd rl;
		if(!repo.hasobj(r.hash))
			want = r.hash :: want;
	}

	if(want == nil)
		return "Already up to date.";

	# Count wants
	nwant := 0;
	for(wl := want; wl != nil; wl = tl wl)
		nwant++;

	# Get local objects as have
	have: list of Hash;
	localrefs := repo.listrefs();
	for(lr := localrefs; lr != nil; lr = tl lr) {
		(nil, lh) := hd lr;
		have = lh :: have;
	}

	# Fetch the pack to where its index is made and both are installed
	# from.  (It was fetched to .git itself and its index looked for in
	# objects/pack: the pack was installed without one, so nothing fetched
	# could be read, and "fetched" was said all the same.)
	tmppack := gitdir + "/objects/pack/tmp-fetch.pack";
	ferr := wgit->fetchpack(remoteurl, want, have, tmppack);
	if(ferr == nil) {
		ferr = wgit->indexpack(tmppack);
		if(ferr != nil)
			ferr = "indexpack: " + ferr;
	} else
		ferr = "fetchpack: " + scrub(ferr, remoteurl);
	if(ferr == nil)
		ferr = wgit->renamepak(gitdir, tmppack, nil);
	if(ferr != nil) {
		sys->remove(tmppack);
		sys->remove(gitdir + "/objects/pack/tmp-fetch.idx");
		return "error: " + ferr;
	}

	# Update remote tracking refs
	uerr := wgit->updaterefs(gitdir, remote, refs, 0);
	if(uerr != nil)
		return "error: objects were fetched but refs were not all updated: " + uerr;

	return sprint("From %s\n %d new object(s) fetched", safeurl(remoteurl), nwant);
}

workbranchcreate(wgit: Git, repo: ref Repo, gitdir, bname: string): string
{
	if(bname == "")
		return "error: usage: git branch-create <name>";

	verr := validatebranchname(bname);
	if(verr != nil)
		return verr;

	# Check if already exists
	(nil, terr) := repo.readref("refs/heads/" + bname);
	if(terr == nil)
		return "error: branch '" + bname + "' already exists";

	# Get current HEAD hash
	(headref, herr) := repo.head();
	if(herr != nil)
		return "error: HEAD: " + herr;
	(h, rerr) := repo.readref(headref);
	if(rerr != nil)
		return "error: resolve HEAD: " + rerr;

	if((werr := wgit->writeref(gitdir, "refs/heads/" + bname, h)) != nil)
		return "error: branch '" + bname + "' not created: " + werr;
	return "Created branch '" + bname + "' at " + h.hex()[:7];
}

workbranchdelete(nil: Git, gitdir, bname: string): string
{
	if(bname == "")
		return "error: usage: git branch-delete <name>";

	verr := validatebranchname(bname);
	if(verr != nil)
		return verr;
	head := strip(readfile(gitdir + "/HEAD"));
	if(head == "ref: refs/heads/" + bname)
		return "error: cannot delete the current branch";

	refpath := gitdir + "/refs/heads/" + bname;
	(ok, nil) := sys->stat(refpath);
	if(ok < 0)
		return "error: branch '" + bname + "' not found";

	rc := sys->remove(refpath);
	if(rc < 0)
		return "error: branch '" + bname + "' could not be deleted";

	return "Deleted branch '" + bname + "'";
}

workcheckout(wgit: Git, repo: ref Repo, gitdir, reporoot, bname: string): string
{
	if(bname == "")
		return "error: usage: git checkout <branch>";

	verr := validatebranchname(bname);
	if(verr != nil)
		return verr;

	(targethash, terr) := repo.readref("refs/heads/" + bname);
	if(terr != nil)
		return "error: branch '" + bname + "' not found";

	# Read target commit to get tree
	(nil, tdata, trerr) := repo.readobj(targethash);
	if(trerr != nil)
		return "error: read commit: " + trerr;
	(tcommit, tcperr) := wgit->parsecommit(tdata);
	if(tcperr != nil)
		return "error: parse commit: " + tcperr;

	# Check for dirty working tree.  When HEAD's commit could not be
	# resolved or read the check was passed over and the files written:
	# now a commit that cannot be read is an error, and with no commit
	# yet nothing in the work tree that differs is written over.
	(headref, herr) := repo.head();
	if(herr != nil)
		return "error: HEAD: " + herr;
	(currenthash, rerr) := repo.readref(headref);
	if(rerr == nil) {
		(nil, cdata, cerr) := repo.readobj(currenthash);
		if(cerr != nil)
			return "error: read current commit: " + cerr;
		(commit, cperr) := wgit->parsecommit(cdata);
		if(cperr != nil)
			return "error: parse current commit: " + cperr;
		(clean, cmsg) := wgit->isclean(repo, commit.tree, reporoot);
		if(!clean)
			return "error: working tree has uncommitted changes: " + cmsg;
	} else {
		for(tl0 := treeentries(wgit, repo, tcommit.tree, "", nil); tl0 != nil; tl0 = tl tl0) {
			te := hd tl0;
			(fok, fd) := sys->stat(reporoot + "/" + te.path);
			if(fok >= 0 && (fd.length > big MAXHASH ||
			   !filehash(wgit, reporoot + "/" + te.path).eq(te.hash)))
				return "error: checkout would write over " + te.path + ", which is not committed";
		}
	}

	# Populate the work tree before changing HEAD.  A malformed object or an
	# I/O failure must not leave HEAD naming a branch whose tree was not
	# installed.
	coerr := repo.checkout(tcommit.tree, reporoot);
	if(coerr != nil)
		return "error: checkout: " + coerr;
	if((serr := wgit->writesymref(gitdir, "HEAD", "refs/heads/" + bname)) != nil)
		return "error: the files of '" + bname + "' were checked out but HEAD was not moved: " + serr;

	return "Switched to branch '" + bname + "'";
}

workmerge(wgit: Git, repo: ref Repo, gitdir, reporoot, target: string): string
{
	if(target == "")
		return "error: usage: git merge <branch>";
	if((verr := validatebranchname(target)) != nil)
		return verr;

	(headref, herr) := repo.head();
	if(herr != nil)
		return "error: HEAD: " + herr;

	branch := "";
	if(len headref > 11 && headref[:11] == "refs/heads/")
		branch = headref[11:];
	else
		return "error: HEAD is not on a branch";

	(localhash, lrerr) := repo.readref(headref);
	if(lrerr != nil)
		return "error: resolve HEAD: " + lrerr;

	# Resolve target
	targethash := wgit->nullhash();
	(th, terr) := repo.readref("refs/heads/" + target);
	if(terr == nil) {
		targethash = th;
	} else {
		(th2, terr2) := repo.readref("refs/remotes/origin/" + target);
		if(terr2 == nil)
			targethash = th2;
		else
			return "error: branch '" + target + "' not found";
	}

	if(localhash.eq(targethash))
		return "Already up to date.";

	if(!wgit->isancestor(repo, localhash, targethash))
		return "error: cannot fast-forward (three-way merge not supported)";

	# A fast-forward is still a checkout: do not silently overwrite local
	# edits merely because no three-way merge is needed.
	(nil, ldata, lerr) := repo.readobj(localhash);
	if(lerr != nil)
		return "error: read current commit: " + lerr;
	(lcommit, lperr) := wgit->parsecommit(ldata);
	if(lperr != nil)
		return "error: parse current commit: " + lperr;
	(clean, cmsg) := wgit->isclean(repo, lcommit.tree, reporoot);
	if(!clean)
		return "error: working tree has uncommitted changes: " + cmsg;

	(nil, cdata, cerr) := repo.readobj(targethash);
	if(cerr != nil)
		return "error: read commit: " + cerr;
	(commit, cperr) := wgit->parsecommit(cdata);
	if(cperr != nil)
		return "error: parse commit: " + cperr;

	coerr := repo.checkout(commit.tree, reporoot);
	if(coerr != nil)
		return "error: checkout: " + coerr;

	# Publish the new ref only after its tree has been installed.
	if((werr := wgit->writeref(gitdir, headref, targethash)) != nil)
		return "error: the files were updated but " + branch + " was not moved: " + werr;

	return sprint("Updated %s: %s..%s (fast-forward)",
		branch, localhash.hex()[:7], targethash.hex()[:7]);
}

workrm(wgit: Git, gitdir, reporoot, args: string): string
{
	if(args == "")
		return "error: usage: git rm <path> [path ...]";

	paths := splitargs(args);

	(entries, lerr) := wgit->loadindex(gitdir);
	if(lerr != nil)
		return "error: loadindex: " + lerr;
	if((ierr := validateindex(entries)) != nil)
		return ierr;

	removed := 0;
	kept := 0;
	for(; paths != nil; paths = tl paths) {
		(userpath, perr) := cleanrelpath(hd paths);
		if(perr != nil)
			return perr;
		path := startdir + "/" + userpath;
		relpath := relativepath(reporoot, path);

		# Each file the index has under the name is removed by its own
		# path.  For a directory it was the directory that was removed,
		# once for each file in it: that failed, the files stayed, and
		# they were counted as removed.
		newentries: list of IndexEntry;
		for(el := entries; el != nil; el = tl el) {
			e := hd el;
			if(e.path == relpath || hasprefix(e.path, relpath + "/")) {
				fpath := reporoot + "/" + e.path;
				(fok, nil) := sys->stat(fpath);
				if(fok >= 0 && sys->remove(fpath) < 0) {
					kept++;
					newentries = e :: newentries;
				} else
					removed++;
			} else
				newentries = e :: newentries;
		}
		entries = revlist(newentries);
	}

	if(removed == 0 && kept == 0)
		return "error: no files matched";

	serr := wgit->saveindex(gitdir, entries);
	if(serr != nil)
		return "error: saveindex: " + serr;

	if(kept > 0)
		return sprint("error: removed %d file(s); %d could not be removed and are still tracked", removed, kept);
	return sprint("removed %d file(s)", removed);
}

# --- Tree building (for commit) ---

buildtree(wgit: Git, gitdir: string, entries: list of IndexEntry): Hash
{
	files: list of TreeEntry;
	subdirs: list of (string, list of IndexEntry);

	for(el := entries; el != nil; el = tl el) {
		e := hd el;
		(first, rest) := splitpath(e.path);
		if(rest == nil) {
			te: TreeEntry;
			te.mode = e.mode;
			te.name = first;
			te.hash = e.hash;
			files = te :: files;
		} else {
			sube: IndexEntry;
			sube.mode = e.mode;
			sube.hash = e.hash;
			sube.path = rest;
			subdirs = addtogroup(first, sube, subdirs);
		}
	}

	dirents: list of TreeEntry;
	for(sl := subdirs; sl != nil; sl = tl sl) {
		(dirname, subentries) := hd sl;
		subhash := buildtree(wgit, gitdir, subentries);
		te: TreeEntry;
		te.mode = 8r40000;
		te.name = dirname;
		te.hash = subhash;
		dirents = te :: dirents;
	}

	nfiles := 0;
	ndirs := 0;
	for(fl := files; fl != nil; fl = tl fl) nfiles++;
	for(dl := dirents; dl != nil; dl = tl dl) ndirs++;

	all := array[nfiles + ndirs] of TreeEntry;
	i := 0;
	for(fl = files; fl != nil; fl = tl fl)
		all[i++] = hd fl;
	for(dl = dirents; dl != nil; dl = tl dl)
		all[i++] = hd dl;

	wgit->sorttreeentries(all);

	treedata := wgit->encodetree(all);
	(h, werr) := wgit->writelooseobj(gitdir, wgit->OBJ_TREE, treedata);
	if(werr != nil)
		raise "fail:write tree: " + werr;

	return h;
}

splitpath(path: string): (string, string)
{
	for(i := 0; i < len path; i++)
		if(path[i] == '/')
			return (path[:i], path[i+1:]);
	return (path, nil);
}

addtogroup(gname: string, e: IndexEntry, groups: list of (string, list of IndexEntry)): list of (string, list of IndexEntry)
{
	result: list of (string, list of IndexEntry);
	found := 0;
	for(gl := groups; gl != nil; gl = tl gl) {
		(n, ents) := hd gl;
		if(n == gname) {
			result = (n, e :: ents) :: result;
			found = 1;
		} else
			result = (n, ents) :: result;
	}
	if(!found)
		result = (gname, e :: nil) :: result;

	# Reverse
	groups = nil;
	for(; result != nil; result = tl result)
		groups = (hd result) :: groups;
	return groups;
}

getidentity(wgit: Git, gitdir: string): string
{
	uname := readcfg(wgit, gitdir, "user", "name");
	email := readcfg(wgit, gitdir, "user", "email");

	if(uname == nil) {
		fd := sys->open("/dev/user", Sys->OREAD);
		if(fd != nil) {
			buf := array[256] of byte;
			n := sys->read(fd, buf, len buf);
			if(n > 0)
				uname = string buf[:n];
		}
		if(uname == nil)
			uname = "unknown";
	}
	if(email == nil)
		email = uname + "@infernode";

	return uname + " <" + email + ">";
}

readcfg(wgit: Git, gitdir, section, key: string): string
{
	fd := sys->open(gitdir + "/config", Sys->OREAD);
	if(fd == nil)
		return nil;
	buf := array[8192] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return nil;

	config := string buf[:n];
	target := "[" + section + "]";
	insection := 0;

	s := config;
	for(;;) {
		(line, rest) := wgit->splitline(s);
		if(line == nil && rest == "")
			break;
		s = rest;

		line = wgit->strtrim(line);

		if(len line > 0 && line[0] == '[') {
			insection = (line == target);
			continue;
		}

		if(insection) {
			(k, val) := wgit->splitfirst(line, '=');
			k = wgit->strtrim(k);
			val = wgit->strtrim(val);
			if(k == key)
				return val;
		}
	}
	return nil;
}

# --- Helpers ---

readfile(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return "";
	result := "";
	buf := array[8192] of byte;
	part := 0;	# bytes of a character that a read's end cut
	for(;;) {
		n := sys->read(fd, buf[part:], len buf - part);
		if(n <= 0)
			break;
		whole := sys->utfbytes(buf, part + n);
		result += string buf[0:whole];
		buf[0:] = buf[whole:part + n];
		part += n - whole;
	}
	return result;
}

listdir(path: string): list of string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return nil;

	result: list of string;
	for(;;) {
		(n, dirs) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++)
			result = dirs[i].name :: result;
	}

	return revstrlist(result);
}

relativepath(reporoot, filepath: string): string
{
	prefix := reporoot + "/";
	if(len filepath > len prefix && filepath[:len prefix] == prefix)
		return filepath[len prefix:];
	if(len filepath >= 2 && filepath[:2] == "./")
		return filepath[2:];
	return filepath;
}

# A git worker deliberately keeps the namespace from before agent
# restriction so that it can update the repository.  Every model-supplied
# work-tree name therefore has to be relative to the directory the tool was
# started in.  In particular, never let an absolute name or .. turn git add
# into a read-and-push channel for an ungranted host file, or git rm into an
# ambient delete capability.  Git metadata is not work-tree content either.
cleanrelpath(path: string): (string, string)
{
	if(path == nil || path == "")
		return (nil, "error: empty repository path");
	if(path[0] == '/')
		return (nil, "error: repository path must be relative");

	out := "";
	for(;;) {
		seg := path;
		rest := "";
		for(i := 0; i < len path; i++)
			if(path[i] == '/') {
				seg = path[:i];
				rest = path[i+1:];
				break;
			}
		if(seg == "" || seg == "..")
			return (nil, "error: repository path traversal is not allowed");
		if(seg != ".") {
			for(j := 0; j < len seg; j++)
				if(seg[j] <= ' ')
					return (nil, "error: invalid repository path");
			if(seg == ".git")
				return (nil, "error: .git is repository metadata, not work-tree content");
			if(out != "")
				out += "/";
			out += seg;
		}
		if(rest == "")
			break;
		path = rest;
	}
	if(out == "")
		out = ".";
	return (out, nil);
}

validateindex(entries: list of IndexEntry): string
{
	for(; entries != nil; entries = tl entries) {
		path := (hd entries).path;
		(clean, err) := cleanrelpath(path);
		if(err != nil || clean == "." || clean != path)
			return "error: unsafe path in git index";
	}
	return nil;
}

splitargs(s: string): list of string
{
	result: list of string;
	for(;;) {
		s = strip(s);
		if(len s == 0)
			break;
		(word, rest) := splitword(s);
		result = word :: result;
		s = rest;
	}
	return revstrlist(result);
}

hasprefix(s, prefix: string): int
{
	return len s >= len prefix && s[:len prefix] == prefix;
}

revlist(l: list of IndexEntry): list of IndexEntry
{
	r: list of IndexEntry;
	for(; l != nil; l = tl l)
		r = (hd l) :: r;
	return r;
}

revstrlist(l: list of string): list of string
{
	r: list of string;
	for(; l != nil; l = tl l)
		r = (hd l) :: r;
	return r;
}

strip(s: string): string
{
	if(len s == 0)
		return "";
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r'))
		i++;
	j := len s;
	while(j > i && (s[j-1] == ' ' || s[j-1] == '\t' || s[j-1] == '\n' || s[j-1] == '\r'))
		j--;
	if(i >= j)
		return "";
	return s[i:j];
}

splitword(s: string): (string, string)
{
	for(i := 0; i < len s; i++) {
		if(s[i] == ' ' || s[i] == '\t')
			return (s[0:i], s[i+1:]);
	}
	return (s, "");
}

splitline(s: string): (string, string)
{
	for(i := 0; i < len s; i++) {
		if(s[i] == '\n')
			return (s[0:i], s[i+1:]);
	}
	return (s, "");
}

shorthash(h: string): string
{
	if(len h >= 8)
		return h[0:8];
	return h;
}

# Validate a ref component before concatenating it beneath .git/refs or the
# git/fs hierarchy.  This is intentionally smaller than Git's full ref-name
# grammar: the agent interface needs ordinary branch names, not every odd
# spelling Git has ever accepted.
validatebranchname(bname: string): string
{
	if(bname == nil || bname == "" || bname[0] == '/' ||
	   bname[len bname-1] == '/')
		return "error: invalid branch name";
	segstart := 0;
	for(vi := 0; vi < len bname; vi++) {
		c := bname[vi];
		if(!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
		     (c >= '0' && c <= '9') || c == '_' || c == '-' ||
		     c == '.' || c == '/'))
			return "error: invalid branch name";
		if(c == '/') {
			if(vi == segstart)
				return "error: invalid branch name";
			segstart = vi + 1;
		}
	}
	(nil, segs) := sys->tokenize(bname, "/");
	for(; segs != nil; segs = tl segs) {
		s := hd segs;
		if(s == "." || s == ".." ||
		   (len s >= 5 && s[len s-5:] == ".lock"))
			return "error: invalid branch name";
	}
	return nil;
}

validateremotename(name: string): string
{
	if(name == nil || name == "")
		return "error: invalid remote name";
	for(i := 0; i < len name; i++) {
		c := name[i];
		if(!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
		     (c >= '0' && c <= '9') || c == '_' || c == '-' || c == '.'))
			return "error: invalid remote name";
	}
	if(name == "." || name == "..")
		return "error: invalid remote name";
	return nil;
}

ishexhash(s: string): int
{
	if(len s != 40)
		return 0;
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') ||
		     (c >= 'A' && c <= 'F')))
			return 0;
	}
	return 1;
}
