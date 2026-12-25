implement Gitfs;

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "draw.m";
include "arg.m";
	arg: Arg;
include "styx.m";
	styx: Styx;
	Tmsg, Rmsg: import styx;
include "styxservers.m";
	styxservers: Styxservers;
	Styxserver, Fid, Navigator, Navop, Enotfound: import styxservers;
include "git.m";
	git: Git;
	Hash, Repo, Pack, Commit, TreeEntry, Tag, Ref: import git;

Gitfs: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

# A qid's path is the node's type above QSHIFT and its place in nodes below.
QSHIFT: con 28;
QMASK:  con 16r0FFFFFFF;

# Node types
Qt_ROOT:      con 0;
Qt_CTL:       con 1;
Qt_COMMITDIR: con 2;
Qt_CHASH:     con 3;
Qt_CAUTHOR:   con 4;
Qt_CCOMMIT:   con 5;
Qt_CMSG:      con 6;
Qt_CPARENT:   con 7;
Qt_TREEDIR:   con 8;
Qt_BLOB:      con 9;
Qt_BRANCHDIR: con 10;
Qt_REFDIR:    con 11;	# refs/heads, refs/tags, refs/remotes, or a directory of one
Qt_OBJECTDIR: con 12;
Qt_LINK:      con 13;	# another repository's commit, in a tree: an empty directory

repo: ref Repo;
gitdir: string;
dflag := 0;
nflag := 0;	# serve with no device attach and no host symlinks
ss: ref Styxserver;

# Objects read, by hash.  All are let go when they pass MAXCACHE, so the
# one being read is always here: a file is read in pieces.
Obj: adt {
	hash:  Hash;
	otype: int;
	data:  array of byte;
};
NHASH:    con 1021;
MAXCACHE: con 16*1024*1024;
cache:    array of list of ref Obj;
cached := 0;
packvers: Sys->Qid;	# objects/pack as it was when repo was opened

# The repository, the cache and the nodes are used by the navigator and
# the server at once.
lk: chan of int;

Qnode: adt {
	qpath:  big;
	name:   string;
	parent: big;
	hash:   Hash;
	otype:  int;	# Qt_ type
	isdir:  int;
	refn:   string;	# the ref it was made from, or a REFDIR's, ending in /
};

nodes: array of ref Qnode;
nnodes := 0;
children: array of list of ref Qnode;	# by parent and name

stderr: ref Sys->FD;

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);

	arg = load Arg Arg->PATH;
	styx = load Styx Styx->PATH;
	styxservers = load Styxservers Styxservers->PATH;
	git = load Git Git->PATH;
	if(git == nil)
		fail(sprint("load Git: %r"));

	err := git->init();
	if(err != nil)
		fail("git init: " + err);

	styx->init();
	styxservers->init(styx);

	sys->pctl(sys->NEWPGRP, nil);

	arg->init(args);
	arg->setusage(arg->progname() + " [-Dn] [-m mtpt] gitdir");

	mtpt: string;
	while((ch := arg->opt()) != 0)
		case ch {
		'D' =>
			styxservers->traceset(1);
			dflag = 1;
		'm' =>
			mtpt = arg->earg();
		'n' =>
			nflag = 1;
		* =>
			arg->usage();
		}

	argv := arg->argv();
	if(len argv != 1)
		arg->usage();

	gitdir = hd argv;

	# Open repository
	(r, oerr) := git->openrepo(gitdir);
	if(oerr != nil)
		fail("openrepo " + gitdir + ": " + oerr);
	repo = r;

	packvers = packqid();
	lk = chan [1] of int;
	cache = array [NHASH] of list of ref Obj;
	nodes = array [256] of ref Qnode;
	children = array [NHASH] of list of ref Qnode;
	root := newnode(big 0, "", git->nullhash(), Qt_ROOT, 1, nil);

	# Set up mount point
	if(mtpt == nil)
		mtpt = gitdir + "/fs";

	# Create mount point directory
	sys->create(mtpt, Sys->OREAD, Sys->DMDIR | 8r755);

	# Create pipe for styx
	fds := array [2] of ref Sys->FD;
	if(sys->pipe(fds) < 0)
		fail(sprint("pipe: %r"));

	navchan := chan of ref Navop;
	nav := Navigator.new(navchan);
	navready := chan of int;
	spawn navigator(navchan, navready);
	<-navready;

	msgc: chan of ref Tmsg;
	(msgc, ss) = Styxserver.new(fds[0], nav, root.qpath);
	fds[0] = nil;

	# Spawn serve loop BEFORE mount — mount sends Tversion which the
	# serve loop must process (via ss.default) before mount can return.
	pidc := chan of int;
	spawn serveloop(msgc, navchan, pidc);
	<-pidc;

	if(sys->mount(fds[1], nil, mtpt, Sys->MREPL, nil) < 0)
		fail(sprint("mount %s: %r", mtpt));

	sys->print("git/fs mounted on %s\n", mtpt);
}

# With -n the processes that read the repository give up device attach
# and host symbolic links (NODEVS), each in a copy of the name space taken
# before the mount is made, so that the caller's name space, where the
# mount goes, keeps its own.  (The agent's git tool forked its name space
# for this before calling here, and so mounted where nothing looked.)
confine()
{
	if(nflag) {
		sys->pctl(Sys->FORKNS, nil);
		sys->pctl(Sys->NODEVS, nil);
	}
}

# The servers go on after init returns: they keep none of its descriptors,
# or a pipeline that runs git/fs in a stage never sees that stage end.
nofds(keep: list of int)
{
	if(dflag)
		keep = 2 :: keep;
	sys->pctl(Sys->NEWFD, keep);
	fd := sys->open("/dev/null", Sys->ORDWR);
	if(fd == nil)
		return;
	for(i := 0; i < 3; i++)
		if(i != 2 || !dflag)
			sys->dup(fd.fd, i);
	stderr = sys->fildes(2);
}

serveloop(msgc: chan of ref Tmsg, navc: chan of ref Navop, pidc: chan of int)
{
	nofds(ss.fd.fd :: nil);
	confine();
	pidc <-= sys->pctl(0, nil);

Serve:
	for(;;) {
		mm := <-msgc;
		if(mm == nil) {
			say("eof");
			break Serve;
		}

		pick m := mm {
		Readerror =>
			say("read error: " + m.error);
			break Serve;

		Read =>
			(c, rerr) := ss.canread(m);
			if(c == nil) {
				ss.reply(ref Rmsg.Error(m.tag, rerr));
				continue;
			}
			if(c.qtype & Sys->QTDIR) {
				ss.default(m);
				continue;
			}

			# Read file content
			(data, err) := readfile(getnode(c.path));
			if(err != nil)
				ss.reply(ref Rmsg.Error(m.tag, err));
			else
				ss.reply(styxservers->readbytes(m, data));

		* =>
			ss.default(m);
		}
	}
	navc <-= nil;
}

#
# nodes
#

nodehash(parent: big, name: string): int
{
	h := int (parent ^ (parent >> QSHIFT)) & 16r7FFFFFFF;
	for(i := 0; i < len name; i++)
		h = (h * 31 + name[i]) & 16r7FFFFFFF;
	return h % NHASH;
}

newnode(parent: big, name: string, hash: Hash, otype, isdir: int, refn: string): ref Qnode
{
	if(nnodes >= len nodes) {
		if(nnodes >= QMASK / 2)
			return nil;
		a := array [2 * len nodes] of ref Qnode;
		a[0:] = nodes;
		nodes = a;
	}
	# In big: as an int, a type of 8 or more made the path negative,
	# which a walk took for "not found".
	n := ref Qnode((big otype << QSHIFT) | big nnodes, name, parent, hash, otype, isdir, refn);
	nodes[nnodes++] = n;
	if(otype != Qt_ROOT) {
		h := nodehash(parent, name);
		children[h] = n :: children[h];
	}
	return n;
}

getnode(qpath: big): ref Qnode
{
	i := int (qpath & big QMASK);
	if(i >= nnodes)
		return nil;
	return nodes[i];
}

#
# the child of that name, made at its first walk; nil and why if there is none
#
child(parent: ref Qnode, name: string): (ref Qnode, string)
{
	h := nodehash(parent.qpath, name);
	for(l := children[h]; l != nil; l = tl l) {
		n := hd l;
		if(n.parent != parent.qpath || n.name != name)
			continue;
		if(!moved(n))
			return (n, nil);
		# taken off: what has it open keeps it, the next walk finds what is there now
		nl: list of ref Qnode;
		for(l = children[h]; l != nil; l = tl l)
			if(hd l != n)
				nl = hd l :: nl;
		children[h] = nl;
		break;
	}

	none := git->nullhash();
	case parent.otype {
	Qt_ROOT =>
		case name {
		"ctl" =>
			return made(newnode(parent.qpath, name, none, Qt_CTL, 0, nil));
		"HEAD" =>
			(hash, nil, err) := repo.headtree();
			if(hash.isnil()) {
				if(err == nil)
					err = "no commit yet";
				return (nil, err);
			}
			return made(newnode(parent.qpath, name, hash, Qt_COMMITDIR, 1, "HEAD"));
		"branch" =>
			return made(newnode(parent.qpath, name, none, Qt_BRANCHDIR, 1, nil));
		"tag" =>
			return made(newnode(parent.qpath, name, none, Qt_REFDIR, 1, "refs/tags/"));
		"object" =>
			return made(newnode(parent.qpath, name, none, Qt_OBJECTDIR, 1, nil));
		}
	Qt_COMMITDIR =>
		case name {
		"hash" =>
			return made(newnode(parent.qpath, name, parent.hash, Qt_CHASH, 0, nil));
		"author" =>
			return made(newnode(parent.qpath, name, parent.hash, Qt_CAUTHOR, 0, nil));
		"committer" =>
			return made(newnode(parent.qpath, name, parent.hash, Qt_CCOMMIT, 0, nil));
		"msg" =>
			return made(newnode(parent.qpath, name, parent.hash, Qt_CMSG, 0, nil));
		"parent" =>
			return made(newnode(parent.qpath, name, parent.hash, Qt_CPARENT, 0, nil));
		"tree" =>
			(c, err) := commit(parent.hash);
			if(err != nil)
				return (nil, err);
			return made(newnode(parent.qpath, name, c.tree, Qt_TREEDIR, 1, nil));
		}
	Qt_TREEDIR =>
		(ents, err) := tree(parent.hash);
		if(err != nil)
			return (nil, err);
		for(i := 0; i < len ents; i++)
			if(ents[i].name == name)
				return made(treenode(parent, ents[i]));
	Qt_BRANCHDIR =>
		case name {
		"heads" or "remotes" =>
			return made(newnode(parent.qpath, name, none, Qt_REFDIR, 1, "refs/" + name + "/"));
		}
	Qt_REFDIR =>
		refn := parent.refn + name;
		(hash, err) := repo.readref(refn);
		if(err == nil)
			return object(parent, name, hash, refn);
		for(rl := repo.listrefs(); rl != nil; rl = tl rl)
			if(prefix(refn + "/", (hd rl).t0))
				return made(newnode(parent.qpath, name, none, Qt_REFDIR, 1, refn + "/"));
	Qt_OBJECTDIR =>
		if(len name == git->HEXSIZE) {
			(hash, err) := git->parsehash(name);
			if(err == nil)
				return object(parent, name, hash, nil);
		}
	}
	return (nil, Enotfound);
}

made(n: ref Qnode): (ref Qnode, string)
{
	if(n == nil)
		return (nil, "too many files");
	return (n, nil);
}

# A tree's entry is what its mode says, whether or not the object can be
# read: opening it gives the reason.
treenode(parent: ref Qnode, e: TreeEntry): ref Qnode
{
	case e.mode & 8r170000 {
	8r040000 =>
		return newnode(parent.qpath, e.name, e.hash, Qt_TREEDIR, 1, nil);
	8r160000 =>
		return newnode(parent.qpath, e.name, e.hash, Qt_LINK, 1, nil);
	}
	return newnode(parent.qpath, e.name, e.hash, Qt_BLOB, 0, nil);
}

# an object under a name of its own: a tag's is what it names
object(parent: ref Qnode, name: string, hash: Hash, refn: string): (ref Qnode, string)
{
	for(i := 0; i < 16; i++) {
		(o, err) := getobj(hash);
		if(err != nil)
			return (nil, err);
		case o.otype {
		git->OBJ_COMMIT =>
			return made(newnode(parent.qpath, name, hash, Qt_COMMITDIR, 1, refn));
		git->OBJ_TREE =>
			return made(newnode(parent.qpath, name, hash, Qt_TREEDIR, 1, refn));
		git->OBJ_BLOB =>
			return made(newnode(parent.qpath, name, hash, Qt_BLOB, 0, refn));
		git->OBJ_TAG =>
			(tag, terr) := git->parsetag(o.data);
			if(terr != nil)
				return (nil, terr);
			hash = tag.obj;
		* =>
			return (nil, "unknown type of object");
		}
	}
	return (nil, "tag of too many tags");
}

# Has the ref it was made from another commit since?  A commit made after
# the mount (an agent's git commit, then git log) is to be seen.
moved(n: ref Qnode): int
{
	if(n.refn == nil)
		return 0;
	if(n.otype == Qt_REFDIR) {
		if(n.name == "tag" || n.refn == "refs/heads/" || n.refn == "refs/remotes/")
			return 0;
		(nil, err) := repo.readref(n.refn[:len n.refn - 1]);
		return err == nil;
	}
	hash: Hash;
	err: string;
	if(n.refn == "HEAD")
		(hash, nil, err) = repo.headtree();
	else
		(hash, err) = repo.readref(n.refn);
	if(err != nil || hash.isnil())
		return 1;
	if(hash.eq(n.hash))
		return 0;
	(o, oerr) := getobj(hash);	# an annotated tag's own hash is never its commit's
	return oerr != nil || o.otype != git->OBJ_TAG;
}

#
# objects
#

packqid(): Sys->Qid
{
	(ok, d) := sys->stat(gitdir + "/objects/pack");
	if(ok < 0)
		return Sys->Qid(big 0, 0, 0);
	return d.qid;
}

getobj(h: Hash): (ref Obj, string)
{
	b := ((int h.a[0] << 8) | int h.a[1]) % NHASH;
	for(l := cache[b]; l != nil; l = tl l)
		if((hd l).hash.eq(h))
			return (hd l, nil);

	(otype, data, err) := repo.readobj(h);
	if(err != nil) {
		# a pack fetched since the repository was opened
		q := packqid();
		if(q.path != packvers.path || q.vers != packvers.vers) {
			(r, rerr) := git->openrepo(gitdir);
			if(rerr == nil) {
				repo = r;
				packvers = q;
				(otype, data, err) = repo.readobj(h);
			}
		}
	}
	if(err != nil)
		return (nil, err);

	if(cached + len data > MAXCACHE) {
		for(i := 0; i < NHASH; i++)
			cache[i] = nil;
		cached = 0;
	}
	o := ref Obj(h, otype, data);
	cache[b] = o :: cache[b];
	cached += len data;
	return (o, nil);
}

commit(h: Hash): (ref Commit, string)
{
	(o, err) := getobj(h);
	if(err != nil)
		return (nil, err);
	if(o.otype != git->OBJ_COMMIT)
		return (nil, h.hex() + " is not a commit");
	return git->parsecommit(o.data);
}

tree(h: Hash): (array of TreeEntry, string)
{
	(o, err) := getobj(h);
	if(err != nil)
		return (nil, err);
	if(o.otype != git->OBJ_TREE)
		return (nil, h.hex() + " is not a tree");
	return git->parsetree(o.data);
}

#
# the navigator
#

navigator(c: chan of ref Navop, ready: chan of int)
{
	nofds(nil);
	confine();
	ready <-= 1;
	while((navop := <-c) != nil) {
		if(dflag)
			say(sprint("navop path=%bd", navop.path));
		pick n := navop {
		Stat =>
			n.reply <-= nav(n.path, nil);
		Walk =>
			n.reply <-= nav(n.path, n.name);
		Readdir =>
			(dirs, err) := readdir(n.path, n.offset, n.count);
			if(err != nil)
				n.reply <-= (nil, err);
			else {
				for(; dirs != nil; dirs = tl dirs)
					n.reply <-= (hd dirs, nil);
				n.reply <-= (nil, nil);
			}
		}
	}
}

nav(path: big, name: string): (ref Sys->Dir, string)
{
	d: ref Sys->Dir;
	err: string;
	lk <-= 1;
	{
		n := getnode(path);
		if(n == nil)
			err = Enotfound;
		else if(name == "..")
			n = getnode(n.parent);
		else if(name != nil)
			(n, err) = child(n, name);
		if(err == nil)
			d = stat(n);
	} exception e {
	"*" =>
		err = e;
	}
	<-lk;
	return (d, err);
}

readdir(path: big, off, count: int): (list of ref Sys->Dir, string)
{
	l: list of ref Sys->Dir;
	err: string;
	lk <-= 1;
	{
		n := getnode(path);
		names: array of string;
		if(n == nil)
			err = Enotfound;
		else
			(names, err) = list1(n);
		i := 0;
		for(j := 0; j < len names && count > 0; j++) {
			(c, nil) := child(n, names[j]);
			if(c == nil || i++ < off)
				continue;	# HEAD of no commits, a ref to nothing
			l = stat(c) :: l;
			count--;
		}
	} exception e {
	"*" =>
		err = e;
	}
	<-lk;
	r: list of ref Sys->Dir;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return (r, err);
}

stat(n: ref Qnode): ref Sys->Dir
{
	d := ref sys->zerodir;
	d.name = n.name;
	if(d.name == nil)
		d.name = "/";
	d.uid = d.gid = d.muid = "git";
	d.qid.path = n.qpath;
	if(n.isdir) {
		d.qid.qtype = Sys->QTDIR;
		d.mode = Sys->DMDIR | 8r555;
	} else {
		d.mode = 8r444;
		(data, nil) := contents(n);
		d.length = big len data;
	}
	return d;
}

list1(n: ref Qnode): (array of string, string)
{
	case n.otype {
	Qt_ROOT =>
		return (array [] of {"ctl", "HEAD", "branch", "tag", "object"}, nil);
	Qt_COMMITDIR =>
		return (array [] of {"hash", "author", "committer", "msg", "parent", "tree"}, nil);
	Qt_BRANCHDIR =>
		return (array [] of {"heads", "remotes"}, nil);
	Qt_TREEDIR =>
		(ents, err) := tree(n.hash);
		if(err != nil)
			return (nil, err);
		a := array [len ents] of string;
		for(i := 0; i < len a; i++)
			a[i] = ents[i].name;
		return (a, nil);
	Qt_REFDIR =>
		# listrefs is sorted: a directory's refs are together
		l: list of string;
		k := 0;
		for(rl := repo.listrefs(); rl != nil; rl = tl rl) {
			(name, nil) := hd rl;
			if(!prefix(n.refn, name))
				continue;
			(name, nil) = git->splitfirst(name[len n.refn:], '/');
			if(l != nil && hd l == name || name == nil)
				continue;
			l = name :: l;
			k++;
		}
		a := array [k] of string;
		for(; l != nil; l = tl l)
			a[--k] = hd l;
		return (a, nil);
	}
	return (nil, nil);	# an object's name is to be known
}

prefix(p, s: string): int
{
	return len s >= len p && s[:len p] == p;
}

#
# files
#

readfile(n: ref Qnode): (array of byte, string)
{
	data: array of byte;
	err: string;
	lk <-= 1;
	{
		(data, err) = contents(n);
	} exception e {
	"*" =>
		err = e;
	}
	<-lk;
	return (data, err);
}

contents(n: ref Qnode): (array of byte, string)
{
	if(n == nil)
		return (nil, Enotfound);
	case n.otype {
	Qt_CTL =>
		(name, err) := repo.head();
		if(err != nil)
			return (nil, err);
		if(prefix("refs/heads/", name))
			name = name[11:];
		return (array of byte (name + "\n"), nil);
	Qt_CHASH =>
		return (array of byte (n.hash.hex() + "\n"), nil);
	Qt_BLOB =>
		(o, err) := getobj(n.hash);
		if(err != nil)
			return (nil, err);
		return (o.data, nil);
	}

	(c, err) := commit(n.hash);
	if(err != nil)
		return (nil, err);
	s := "";
	case n.otype {
	Qt_CAUTHOR =>
		s = c.author + "\n";
	Qt_CCOMMIT =>
		s = c.committer + "\n";
	Qt_CMSG =>
		s = c.msg;
	Qt_CPARENT =>
		for(l := c.parents; l != nil; l = tl l)
			s += (hd l).hex() + "\n";
	}
	return (array of byte s, nil);
}

say(s: string)
{
	if(dflag)
		sys->fprint(stderr, "git/fs: %s\n", s);
}

fail(s: string)
{
	sys->fprint(stderr, "git/fs: %s\n", s);
	raise "fail:" + s;
}
