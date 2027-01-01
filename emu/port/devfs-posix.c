/*
 * Unix file system interface
 */
#define _LARGEFILE64_SOURCE	1
#define _FILE_OFFSET_BITS 64
#include	"dat.h"
#include	"fns.h"
#include	"error.h"

#include	<sys/types.h>
#include	<sys/stat.h>
#include	<sys/fcntl.h>
#include	<sys/socket.h>
#include	<sys/un.h>
#include	<utime.h>
#include	<dirent.h>
#include	<unistd.h>	/* getuid/getgid — INFR-174 iOS hostowner pin */
#include	<stdio.h>
#define	__EXTENSIONS__
#undef	getwd
#include	<unistd.h>
#include	<pwd.h>
#include	<grp.h>
#include	<errno.h>

typedef struct Fsinfo Fsinfo;
struct Fsinfo
{
	int	uid;
	int	gid;
	int	mode;	/* Unix mode */
	DIR*	dir;		/* open directory */
	struct dirent*	de;	/* directory reading */
	int	fd;		/* open files */
	ulong	offset;	/* offset when reading directory */
	int	eod;	/* end of directory */
	int	issocket;
	QLock	oq;	/* mutex for offset */
	char*	spec;
	Lock	namel;	/* name is replaced by a rename; see fsname */
	Cname*	name;	/* Unix's name for file */
	Qid	rootqid;		/* Plan 9's qid for Inferno's root */
};

#define	FS(c)	((Fsinfo*)(c)->aux)

enum
{
	IDSHIFT	= 8,
	NID	= 1 << IDSHIFT,
	IDMASK	= NID - 1,
	MAXELEM	= 1024	/* the longest name a directory entry is taken to have */
};

typedef struct User User;
struct User
{
	int	id;		/* might be user or group ID */
	int	gid;		/* if it's a user not a group, the group ID (only for setid) */
	char*	name;
	int	nmem;
	int*	mem;	/* member array, if nmem != 0 */
	User*	next;
};

char	rootdir[MAXROOT] = ROOT;

static	User*	uidmap[NID];
static	User*	gidmap[NID];
static	QLock	idl;
static	User*	name2user(User**, char*, User* (*get)(char*));
static	User*	id2user(User**, int, User* (*get)(int));
static	User*	newuid(int);
static	User*	newgid(int);
static	User*	newuname(char*);
static	User*	newgname(char*);

static	Qid	fsqid(struct stat *);
static	char*	fsdirpath(Cname*, char**, char**);
static	int	fsdirconv(Chan*, char*, char*, struct stat*, uchar*, int, int);
static	Cname*	fswalkpath(Cname*, char*, int);
static	char*	fslastelem(Cname*);
static	int ingroup(int id, int gid);
static	void	fsperm(Chan*, int);
static	long	fsdirread(Chan*, uchar*, int, vlong);
static	int	fsomode(int);
static	void	fsremove(Chan*);
static	vlong osdisksize(int);	/* defined by including file */

/*
 * A channel's host name is replaced when the file is renamed through
 * it (fswstat), and a channel open in several processes is read and
 * stat'ed by the others meanwhile.  They used the name with no
 * reference of their own: the rename freed it under them, and a
 * directory read then built its path from freed memory.  Each use takes
 * a reference here and gives it back with cnameclose.
 */
static Cname*
fsname(Chan *c)
{
	Cname *n;

	lock(&FS(c)->namel);
	n = FS(c)->name;
	if(n != nil)
		incref(&n->r);
	unlock(&FS(c)->namel);
	return n;
}

/* n's reference becomes the channel's */
static void
fssetname(Chan *c, Cname *n)
{
	Cname *o;

	lock(&FS(c)->namel);
	o = FS(c)->name;
	FS(c)->name = n;
	unlock(&FS(c)->namel);
	cnameclose(o);
}

/*
 * An owner with no read permission may still change a file's mode and
 * group.  Linux opens such a file for its name alone (O_PATH); fchmod and
 * fchown refuse that descriptor, but it is a file in /proc.
 */
#if defined(__linux__) && !defined(O_PATH)
#define	O_PATH	010000000
#endif

static int
fsattrfd(Chan *c, struct stat *expected)
{
	struct stat actual;
	int fd, oerrno;
	Cname *nm;

#ifndef O_NOFOLLOW
	errno = ENOTSUP;
	return -1;
#else
	nm = fsname(c);
	fd = open(nm->s, O_RDONLY|O_NONBLOCK|O_NOFOLLOW);	/* Flawfinder: ignore — O_NOFOLLOW, and the device and inode are checked against the walk's stat below */
#ifdef O_PATH
	if(fd < 0 && errno == EACCES)
		fd = open(nm->s, O_PATH|O_NOFOLLOW);	/* Flawfinder: ignore — as above */
#endif
	oerrno = errno;
	cnameclose(nm);
	errno = oerrno;
	if(fd < 0)
		return -1;
	if(fstat(fd, &actual) < 0){
		oerrno = errno;
		close(fd);
		errno = oerrno;
		return -1;
	}
	if(actual.st_dev != expected->st_dev || actual.st_ino != expected->st_ino){
		close(fd);
		errno = ESTALE;
		return -1;
	}
	return fd;
#endif
}

static int
fsfchmod(int fd, int mode)
{
	int rv;

	rv = fchmod(fd, mode);
#ifdef O_PATH
	if(rv < 0 && errno == EBADF){
		char buf[40];

		snprint(buf, sizeof buf, "/proc/self/fd/%d", fd);
		rv = chmod(buf, mode);	/* Flawfinder: ignore — the file fd is open on, whatever its name is now */
	}
#endif
	return rv;
}

static int
fsfchown(int fd, int uid, int gid)
{
	int rv;

	rv = fchown(fd, uid, gid);
#ifdef O_PATH
	if(rv < 0 && errno == EBADF){
		char buf[40];

		snprint(buf, sizeof buf, "/proc/self/fd/%d", fd);
		rv = chown(buf, uid, gid);	/* Flawfinder: ignore — the file fd is open on, whatever its name is now */
	}
#endif
	return rv;
}

/*
 * make invalid symbolic links visible; less confusing, and at least you can then delete them.
 */
static int
xstat(char *f, struct stat *sb)
{
	struct stat lst;

	/*
	 * A restricted Veltro namespace may contain host-backed trees.  Following
	 * a host symlink there lets a lexical grant escape its root before cowfs
	 * can apply its overlay policy.  NODEVS is the confinement transition, so
	 * refuse symlink traversal after it while retaining normal host semantics
	 * for the desktop and other unrestricted namespaces.
	 */
	if(up->env->pgrp->nodevs && lstat(f, &lst) >= 0 && S_ISLNK(lst.st_mode)){
		errno = EACCES;
		return -1;
	}
	if(stat(f, sb) >= 0)
		return 0;
	/* could possibly generate ->name as rob once suggested */
	return lstat(f, sb);
}

static void
fsfree(Chan *c)
{
	cnameclose(FS(c)->name);
	free(FS(c));
}

/*
 * Allocate a Chan's Fsinfo.
 *
 * smalloc() is emu's pool allocator (alloc.c); it does not zero, so a
 * recycled block arrives holding whatever the previous occupant left.
 * Fsinfo embeds a QLock (oq), which fsread() takes on every directory
 * read.  qlock() on a QLock built from stale bytes either spins for ever
 * on a non-zero use.val, or - when use.val happens to be zero and
 * locked/tail do not - writes through the stale tail pointer:
 *
 *	SEGV: addr=aaaaaaaaaaaaaaca  PC in qlock+0x34
 *
 * A fresh arena is zero-filled by the host, so this stayed latent until a
 * long-running process recycled enough memory: an agent campaign churning
 * thousands of namespace shadow directories, every walk allocating and
 * freeing an Fsinfo.  Zero the whole struct so each field, present and
 * future, starts defined; then set the non-zero defaults.  (INFR-421)
 *
 * Every Fsinfo must come from here.  Allocating one directly at a call
 * site reintroduces the fault; tests/host/devfs_fsinfo_init_test.sh pins
 * that.
 */
static Fsinfo*
fsinfoalloc(void)
{
	Fsinfo *f;

	f = smalloc(sizeof(Fsinfo));
	memset(f, 0, sizeof(Fsinfo));
	f->fd = -1;
	return f;
}

Chan*
fsattach(char *spec)
{
	Chan *c;
	struct stat st;
	static int devno;
	static Lock l;
	char *root;

	if(!emptystr(spec) && strcmp(spec, "*") != 0)
		error(Ebadspec);
	/*
	 * #U* is the host's whole tree, and its root is the host's /.  It
	 * was given the qid, owner and mode of the emulator's root
	 * directory: ".." from that directory inside #U* stayed there (fswalk
	 * stops at the root's qid), and / was opened by another directory's
	 * permissions.
	 */
	root = emptystr(spec)? rootdir: "/";
	if(stat(root, &st) < 0)
		oserror();
	if(!S_ISDIR(st.st_mode))
		error(Enotdir);

	c = devattach('U', spec);
	c->qid = fsqid(&st);
	c->aux = fsinfoalloc();
	FS(c)->gid = st.st_gid;
	FS(c)->uid = st.st_uid;
	FS(c)->mode = st.st_mode;
	lock(&l);
	c->dev = devno++;
	unlock(&l);
	if(!emptystr(spec))
		FS(c)->spec = "/";
	FS(c)->name = newcname(root);
	FS(c)->rootqid = c->qid;

	return c;
}

Walkqid*
fswalk(Chan *c, Chan *nc, char **name, int nname)
{
	int j;
	volatile int alloc;
	Walkqid *wq;
	struct stat st;
	int gotstat;
	char *n;
	Cname *next;
	Cname *volatile current;
	Qid rootqid;

	if(nname > 0)
		isdir(c);

	alloc = 0;
	gotstat = 0;
	current = nil;
	wq = smalloc(sizeof(Walkqid)+(nname > 0 ? nname-1 : 0)*sizeof(Qid));
	if(waserror()){
		if(alloc && wq->clone != nil)
			cclose(wq->clone);
		cnameclose(current);
		free(wq);
		return nil;
	}
	if(nc == nil){
		nc = devclone(c);
		nc->type = 0;
		alloc = 1;
	}
	wq->clone = nc;
	rootqid = FS(c)->rootqid;
	current = fsname(c);
	for(j = 0; j < nname; j++){
		if(!(nc->qid.type&QTDIR)){
			if(j==0)
				error(Enotdir);
			break;
		}
		n = name[j];
		if(strcmp(n, ".") != 0 && !(isdotdot(n) && nc->qid.path == rootqid.path)){
			next = current;
			incref(&next->r);
			next = addelem(current, n);
			//print("** ufs walk '%s' -> %s [%s]\n", current->s, n, next->s);
			gotstat = 1;
			if(xstat(next->s, &st) < 0){
				cnameclose(next);
				if(j == 0)
					error(Enonexist);
				kstrcpy(up->env->errstr, Enonexist, ERRMAX);
				break;
			}
			nc->qid = fsqid(&st);
			cnameclose(current);
			current = next;
		}
		wq->qid[wq->nqid++] = nc->qid;
	}
	poperror();
	if(wq->nqid < nname){
		cnameclose(current);
		if(alloc)
			cclose(wq->clone);
		wq->clone = nil;
	}else if(wq->clone){
		nc->aux = fsinfoalloc();
		nc->type = c->type;
		if(nname > 0 && gotstat) {
			FS(nc)->gid = st.st_gid;
			FS(nc)->uid = st.st_uid;
			FS(nc)->mode = st.st_mode;
			FS(nc)->issocket = S_ISSOCK(st.st_mode);
		} else {
			FS(nc)->gid = FS(c)->gid;
			FS(nc)->uid = FS(c)->uid;
			FS(nc)->mode = FS(c)->mode;
			FS(nc)->issocket = FS(c)->issocket;
		}
		FS(nc)->name = current;
		FS(nc)->spec = FS(c)->spec;
		FS(nc)->rootqid = rootqid;
	}
	return wq;
}

static int
fsstat(Chan *c, uchar *dp, int n)
{
	struct stat st;
	char *p;
	Cname *volatile nm;
	volatile int locked;

	locked = 0;
	nm = fsname(c);
	if(waserror()){
		if(locked)
			qunlock(&idl);
		cnameclose(nm);
		nexterror();
	}
	if(FS(c)->fd >= 0){
		if(fstat(FS(c)->fd, &st) < 0)
			oserror();
	}else{
		if(xstat(nm->s, &st) < 0)
			oserror();
	}
	p = fslastelem(nm);
	if(*p == 0)
		p = "/";
	qlock(&idl);
	locked = 1;
	n = fsdirconv(c, nm->s, p, &st, dp, n, 0);
	locked = 0;
	qunlock(&idl);
	poperror();
	cnameclose(nm);
	return n;
}

static int
opensocket(char *path)
{
	int fd;
	struct sockaddr_un su;
	
	memset(&su, 0, sizeof su);
	su.sun_family = AF_UNIX;
	if(strlen(path)+1 > sizeof su.sun_path)
		error("unix socket name too long");
	snprintf(su.sun_path, sizeof su.sun_path, "%s", path);
	if((fd = socket(AF_UNIX, SOCK_STREAM, 0)) < 0)
		return -1;
	if(connect(fd, (struct sockaddr*)&su, sizeof su) >= 0)
		return fd;
	close(fd);
	if((fd = socket(AF_UNIX, SOCK_DGRAM, 0)) < 0)
		return -1;
	if(connect(fd, (struct sockaddr*)&su, sizeof su) >= 0)
		return fd;
	close(fd);
	return -1;
}		

static Chan*
fsopen(Chan *c, int mode)
{
	int m, isdir;

	m = mode & (OTRUNC|3);
	switch(m) {
	case 0:
		fsperm(c, 4);
		break;
	case 1:
	case 1|16:
		fsperm(c, 2);
		break;
	case 2:
	case 0|16:
	case 2|16:
		fsperm(c, 4);
		fsperm(c, 2);
		break;
	case 3:
		fsperm(c, 1);
		break;
	default:
		error(Ebadarg);
	}

	isdir = c->qid.type & QTDIR;

	if(isdir && mode != OREAD)
		error(Eperm);

	m = fsomode(m & 3);
	c->mode = openmode(mode);

	if(isdir) {
		FS(c)->dir = opendir(FS(c)->name->s);
		if(FS(c)->dir == nil)
			oserror();
		FS(c)->eod = 0;
	}
	else {
		if(!FS(c)->issocket){
			if(mode & OTRUNC)
				m |= O_TRUNC;
			FS(c)->fd = open(FS(c)->name->s, m, 0666);
		}else
			FS(c)->fd = opensocket(FS(c)->name->s);
		if(FS(c)->fd < 0)
			oserror();
	}

	c->offset = 0;
	FS(c)->offset = 0;
	c->flag |= COPEN;
	return c;
}

static void
fscreate(Chan *c, char *name, int mode, ulong perm)
{
	int fd, m, o;
	struct stat st;
	Cname *n;

	fsperm(c, 2);

	m = fsomode(mode&3);
	openmode(mode);	/* get the errors out of the way */

	if(strcmp(name, ".") == 0 || strcmp(name, "..") == 0)
		error(Efilename);
	n = fswalkpath(FS(c)->name, name, 1);
	if(waserror()){
		cnameclose(n);
		nexterror();
	}
	if(perm & DMDIR) {
		if(m)
			error(Eperm);

		perm &= ~0777 | (FS(c)->mode & 0777);
		if(mkdir(n->s, perm) < 0)
			oserror();

		fd = open(n->s, 0);
		if(fd < 0)
			oserror();
		fchmod(fd, perm);
		if(fchown(fd, up->env->uid, FS(c)->gid)){/*nothing*/}
		if(fstat(fd, &st) <0){
			close(fd);
			oserror();
		}
		close(fd);
		FS(c)->dir = opendir(n->s);
		if(FS(c)->dir == nil)
			oserror();
		FS(c)->eod = 0;
	} else {
		o = (O_CREAT | O_EXCL) | (mode&3);
		if(mode & OTRUNC)
			o |= O_TRUNC;
		perm &= ~0666 | (FS(c)->mode & 0666);
		fd = open(n->s, o, perm);
		if(fd < 0)
			oserror();
		fchmod(fd, perm);
		if(fchown(fd, up->env->uid, FS(c)->gid)){/*nothing*/}
		if(fstat(fd, &st) < 0){
			close(fd);
			oserror();
		}
		FS(c)->fd = fd;
	}
	fssetname(c, n);
	poperror();

	c->qid = fsqid(&st);
	FS(c)->gid = st.st_gid;
	FS(c)->uid = st.st_uid;
	FS(c)->mode = st.st_mode;
	c->mode = openmode(mode);
	c->offset = 0;
	FS(c)->offset = 0;
	FS(c)->issocket = 0;
	c->flag |= COPEN;
}

static void
fsclose(Chan *c)
{
	if((c->flag & COPEN) != 0){
		if(c->qid.type & QTDIR)
			closedir(FS(c)->dir);
		else
			close(FS(c)->fd);
	}
	if(c->flag & CRCLOSE) {
		if(!waserror()) {
			fsremove(c);
			poperror();
		}
		return;
	}
	fsfree(c);
}

static long
fsread(Chan *c, void *va, long n, vlong offset)
{
	long r;

	if(c->qid.type & QTDIR){
		qlock(&FS(c)->oq);
		if(waserror()) {
			qunlock(&FS(c)->oq);
			nexterror();
		}
		r = fsdirread(c, va, n, offset);
		poperror();
		qunlock(&FS(c)->oq);
	}else{
		if(!FS(c)->issocket){
			r = pread(FS(c)->fd, va, n, offset);
			if(r >= 0)
				return r;
			if(errno != ESPIPE && errno != EPIPE)
				oserror();
		}
		r = read(FS(c)->fd, va, n);
		if(r < 0){
			if(errno == EINTR)
				r = read(FS(c)->fd, va, n);
			if(r < 0)
				oserror();
		}
	}
	return r;
}

static long
fswrite(Chan *c, void *va, long n, vlong offset)
{
	long r, nw;

	if(!FS(c)->issocket){
		r = pwrite(FS(c)->fd, va, n, offset);
		if(r >= 0)
			return r;
		if(errno != ESPIPE && errno != EPIPE)
			oserror();
	}
	/* a pipe: all of it, though a signal end a write short (ipif6-posix.c:/^sendall) */
	nw = 0;
	do{
		r = write(FS(c)->fd, (char*)va+nw, n-nw);
		if(r > 0)
			nw += r;
	}while(nw < n && (r > 0 || (r < 0 && errno == EINTR)));
	if(nw == 0 && r < 0)
		oserror();
	return nw;
}

static void
fswchk(Cname *c)
{
	struct stat st;

	if(stat(c->s, &st) < 0)
		oserror();

	if(st.st_uid == up->env->uid)
		st.st_mode >>= 6;
	else if(st.st_gid == up->env->gid || ingroup(up->env->uid, st.st_gid))
		st.st_mode >>= 3;

	if(st.st_mode & S_IWOTH)
		return;

	error(Eperm);
}

static void
fsremove(Chan *c)
{
	int n;
	Cname *volatile dir;

	if(waserror()){
		fsfree(c);
		nexterror();
	}
	dir = fswalkpath(FS(c)->name, "..", 1);
	if(waserror()){
		cnameclose(dir);
		nexterror();
	}
	fswchk(dir);
	cnameclose(dir);
	poperror();
	if(c->qid.type & QTDIR){
		n = rmdir(FS(c)->name->s);
		/*
		 * a symbolic link to a directory is a directory here, but not
		 * to rmdir: the link is what is removed, not what it leads to
		 */
		if(n < 0 && errno == ENOTDIR)
			n = unlink(FS(c)->name->s);
	}else
		n = remove(FS(c)->name->s);
	if(n < 0)
		oserror();
	poperror();
	fsfree(c);
}

/*
 * What was written to fd is on the medium when this returns.  On macOS
 * and iOS fsync leaves it in the drive's own cache, which the drive may
 * write in any order; F_FULLFSYNC empties that too.  A file system that
 * has no F_FULLFSYNC (a network's) has fsync.  On Linux fdatasync does
 * the same for the contents and the length, without a commit of the host
 * file system's journal for the mtime each time, which is a flush and a
 * seek more on a disk that turns.
 */
#ifdef __APPLE__
#ifndef F_FULLFSYNC
#define F_FULLFSYNC	51	/* sys/fcntl.h hides it under _POSIX_C_SOURCE */
#endif
#endif
static int
fssync(int fd)
{
#ifdef F_FULLFSYNC
	if(fcntl(fd, F_FULLFSYNC) >= 0)
		return 0;
	if(errno == EIO)
		return -1;
#endif
#ifdef __linux__
	return fdatasync(fd);
#else
	return fsync(fd);
#endif
}

static int
fswstat(Chan *c, uchar *buf, int nb)
{
	Dir *volatile d;
	User *p;
	Cname *volatile ph;
	Cname *volatile nm;
	struct stat st;
	struct utimbuf utbuf;
	int tsync, fd, rv, oerrno, same;
	char uidbuf[NUMSIZE];

	/* the name as it is now; a rename below replaces it (see fsname) */
	nm = fsname(c);
	d = nil;
	if(waserror()){
		free(d);
		cnameclose(nm);
		nexterror();
	}
	if(FS(c)->fd >= 0){
		if(fstat(FS(c)->fd, &st) < 0)
			oserror();
	}else{
		if(stat(nm->s, &st) < 0)
			oserror();
	}
	d = malloc(sizeof(*d)+nb);
	if(d == nil)
		error(Enomem);
	tsync = 1;
	nb = convM2D(buf, nb, d, (char*)&d[1]);
	if(nb == 0)
		error(Eshortstat);
	/*
	 * Only the owner changes the mode or the times, and is refused here,
	 * before anything is changed: the rename was made first, so a request
	 * for both from another user moved the file and then failed.
	 */
	if((d->mode != ~0 && (d->mode&0777) != (st.st_mode&0777) ||
	    d->atime != ~0 && d->atime != st.st_atime ||
	    d->mtime != ~0 && d->mtime != st.st_mtime) && up->env->uid != st.st_uid)
		error(Eowner);
	/*
	 * The owner is not changed by a wstat (stat(5): only where the
	 * server allows it, and a host's files are the host's to give
	 * away).  A new owner was not looked at at all: the wstat did the
	 * rest and said it had succeeded, so chgrp -o and cp -u reported
	 * an owner changed that was not.  Naming the owner it has is no
	 * change.  Refused before anything else is done.
	 */
	if(!emptystr(d->uid)){
		qlock(&idl);
		if(waserror()){
			qunlock(&idl);
			nexterror();
		}
		p = id2user(uidmap, st.st_uid, newuid);
		if(p != nil)
			same = strcmp(p->name, d->uid) == 0;
		else{
			/* an owner with no name is "#n" (fsdirconv) */
			snprint(uidbuf, sizeof(uidbuf), "#%lud", (long)st.st_uid);
			same = strcmp(uidbuf, d->uid) == 0;
		}
		if(!same)
			error(Eperm);
		poperror();
		qunlock(&idl);
	}
	if(!emptystr(d->name) && strcmp(d->name, fslastelem(nm)) != 0) {
		tsync = 0;
		validname(d->name, 0);
		ph = fswalkpath(nm, "..", 1);
		if(waserror()){
			cnameclose(ph);
			nexterror();
		}
		fswchk(ph);
		ph = fswalkpath(ph, d->name, 0);
		if(rename(nm->s, ph->s) < 0)
			oserror();
		poperror();
		/* one reference for the channel, one for the rest of this call */
		incref(&ph->r);
		fssetname(c, ph);
		cnameclose(nm);
		nm = ph;
	}

	if(d->mode != ~0 && (d->mode&0777) != (st.st_mode&0777)) {
		tsync = 0;
		if(up->env->uid != st.st_uid)
			error(Eowner);
		if(FS(c)->fd >= 0){
			if(fchmod(FS(c)->fd, d->mode&0777) < 0)
				oserror();
		}else{
			fd = fsattrfd(c, &st);
			if(fd < 0)
				oserror();
			rv = fsfchmod(fd, d->mode&0777);
			oerrno = errno;
			close(fd);
			errno = oerrno;
			if(rv < 0)
				oserror();
		}
		FS(c)->mode &= ~0777;
		FS(c)->mode |= d->mode&0777;
	}

	if(d->atime != ~0 && d->atime != st.st_atime ||
	   d->mtime != ~0 && d->mtime != st.st_mtime) {
		tsync = 0;
		if(up->env->uid != st.st_uid)
			error(Eowner);
		if(d->mtime != ~0)
			utbuf.modtime = d->mtime;
		else
			utbuf.modtime = st.st_mtime;
		if(d->atime != ~0)
			utbuf.actime  = d->atime;
		else
			utbuf.actime = st.st_atime;
		if(utime(nm->s, &utbuf) < 0)	/* TO DO: futimes isn't portable */
			oserror();
	}

	if(*d->gid){
		tsync = 0;
		qlock(&idl);
		if(waserror()){
			qunlock(&idl);
			nexterror();
		}
		p = name2user(gidmap, d->gid, newgname);
		if(p == 0)
			error(Eunknown);
		if(p->id != st.st_gid) {
			if(up->env->uid != st.st_uid)
				error(Eowner);
			if(FS(c)->fd >= 0){
				if(fchown(FS(c)->fd, st.st_uid, p->id) < 0)
					oserror();
			}else{
				fd = fsattrfd(c, &st);
				if(fd < 0)
					oserror();
				rv = fsfchown(fd, st.st_uid, p->id);
				oerrno = errno;
				close(fd);
				errno = oerrno;
				if(rv < 0)
					oserror();
			}
			FS(c)->gid = p->id;
		}
		poperror();
		qunlock(&idl);
	}

	if(d->length != ~(uvlong)0){
		tsync = 0;
		if(FS(c)->fd >= 0){
			fsperm(c, 2);
			if(ftruncate(FS(c)->fd, d->length) < 0)
				oserror();
		}else{
			fswchk(nm);
			if(truncate(nm->s, d->length) < 0)
				oserror();
		}
	}

	poperror();
	free(d);
	cnameclose(nm);
	if(tsync && FS(c)->fd >= 0 && fssync(FS(c)->fd) < 0)
		oserror();
	return nb;
}

static Qid
fsqid(struct stat *st)
{
	Qid q;
	u16int dev;

	q.type = QTFILE;
	if(S_ISDIR(st->st_mode))
		q.type = QTDIR;

	dev = (u16int)st->st_dev;
	if(dev & 0x8000){
		static int aware;
		if(aware==0){
			aware = 1;
			fprint(2, "fs: fsqid: top-bit dev: %#4.4ux\n", dev);
		}
		dev ^= 0x8080;
	}

	q.path = (uvlong)dev<<48;
	q.path ^= st->st_ino;
	q.vers = st->st_mtime;

	return q;
}

/*
 * A directory's host name with a slash after it and room for an entry's
 * name: *ep is where the entry's name goes and *end the end of the room.
 * The caller frees it.
 *
 * It was built in a buffer of 1024 bytes on the stack, and a directory
 * with a longer name panicked the emulator when it was read ("fspath:
 * name too long"): any program that can make directories can make one,
 * nested deep enough. A name of exactly 1023 bytes passed the test and
 * put the terminator one byte past the buffer.
 */
static char*
fsdirpath(Cname *c, char **ep, char **end)
{
	int n;
	char *path;

	path = malloc(c->len + 1 + MAXELEM + 1);
	if(path == nil)
		error(Enomem);
	memmove(path, c->s, c->len);
	n = c->len;
	if(n == 0 || path[n-1] != '/')
		path[n++] = '/';
	path[n] = '\0';
	*ep = path+n;
	*end = path + c->len + 1 + MAXELEM + 1;
	return path;
}

static Cname *
fswalkpath(Cname *c, char *name, int dup)
{
	if(dup)
		c = newcname(c->s);
	c = addelem(c, name);
	if(isdotdot(name))
		cleancname(c);
	return c;
}

static char *
fslastelem(Cname *c)
{
	char *p;

	p = c->s + c->len;
	while(p > c->s && p[-1] != '/')
		p--;
	return p;
}

static void
fsperm(Chan *c, int mask)
{
	int m;

	m = FS(c)->mode;
/*
	print("fsperm: %o %o uuid %d ugid %d cuid %d cgid %d\n",
		m, mask, up->env->uid, up->env->gid, FS(c)->uid, FS(c)->gid);
*/
	if(FS(c)->uid == up->env->uid)
		m >>= 6;
	else if(FS(c)->gid == up->env->gid || ingroup(up->env->uid, FS(c)->gid))
		m >>= 3;

	m &= mask;
	if(m == 0)
		error(Eperm);
}

static int
isdots(char *name)
{
	return name[0] == '.' && (name[1] == '\0' || name[1] == '.' && name[2] == '\0');
}

static int
fsdirconv(Chan *c, char *path, char *name, struct stat *s, uchar *va, int nb, int indir)
{
	Dir d;
	char uidbuf[NUMSIZE], gidbuf[NUMSIZE];
	User *u;
	int fd;

	memset(&d, 0, sizeof(d));
	d.name = name;
	u = id2user(uidmap, s->st_uid, newuid);
	if(u == nil){
		snprint(uidbuf, sizeof(uidbuf), "#%lud", (long)s->st_uid);
		d.uid = uidbuf;
	}else
		d.uid = u->name;
	u = id2user(gidmap, s->st_gid, newgid);
	if(u == nil){
		snprint(gidbuf, sizeof(gidbuf), "#%lud", (long)s->st_gid);
		d.gid = gidbuf;
	}else
		d.gid = u->name;
	d.muid = "";
	d.qid = fsqid(s);
	d.mode = ((ulong)d.qid.type<<24)|(s->st_mode&0777);
	d.atime = s->st_atime;
	d.mtime = s->st_mtime;
	d.length = s->st_size;
	if(d.mode&DMDIR)
		d.length = 0;
	else if(S_ISBLK(s->st_mode) && s->st_size == 0){
		fd = open(path, O_RDONLY);
		if(fd >= 0){
			d.length = osdisksize(fd);
			close(fd);
		}
	}
	d.type = 'U';
	d.dev = c->dev;
	if(indir && sizeD2M(&d) > nb)
		return -1;	/* directory reader needs to know it didn't fit */
	return convD2M(&d, va, nb);
}

static long
fsdirread(Chan *c, uchar *va, int count, vlong offset)
{
	int i;
	long n, r;
	struct stat st;
	char *volatile path, *ep, *end;
	volatile int locked;
	struct dirent *de;
	Cname *nm;
	static uchar slop[8192];

	i = 0;
	locked = 0;
	nm = fsname(c);
	if(waserror()){
		cnameclose(nm);
		nexterror();
	}
	path = fsdirpath(nm, &ep, &end);
	poperror();
	cnameclose(nm);
	if(waserror()){
		/* (an error from fsdirconv below left idl held, for good) */
		if(locked)
			qunlock(&idl);
		free(path);
		nexterror();
	}
	/*
	 * A read at the start starts again, whatever was read before: with
	 * entries left out (their stat failed, as during a rename of the
	 * directory) the stream reached its end with the offset still 0, and
	 * every later read from 0 was then an empty directory.
	 */
	if(FS(c)->offset != offset || offset == 0 && (FS(c)->eod || FS(c)->de == nil)) {
		/*
		 * rewinddir, not seekdir(dir, 0): a seekdir takes what
		 * telldir gave, and 0 is that only by accident.  glibc
		 * rewinds for it; macOS's does nothing, so a directory read
		 * to its end read as empty from then on, however the reader
		 * sought back to its start.
		 */
		rewinddir(FS(c)->dir);
		FS(c)->de = nil;
		FS(c)->eod = 0;
		for(n=0; n<offset; ) {
			de = readdir(FS(c)->dir);
			if(de == 0) {
				/* EOF, so stash offset and return 0 */
				FS(c)->offset = n;
				FS(c)->eod = 1;
				poperror();
				free(path);
				return 0;
			}
			if(de->d_ino==0 || de->d_name[0]==0 || isdots(de->d_name))
				continue;
			strecpy(ep, end, de->d_name);	/* Flawfinder: ignore — strecpy stops at end, the end of path's allocation (fsdirpath) */
			if(xstat(path, &st) < 0) {
				if(errno != ENOENT)
					fprint(2, "dir: bad path %s\n", path);
				continue;
			}
			qlock(&idl);
			if(waserror()){
				qunlock(&idl);
				nexterror();
			}
			r = fsdirconv(c, path, de->d_name, &st, slop, sizeof(slop), 1);
			poperror();
			qunlock(&idl);
			if(r <= 0) {
				FS(c)->offset = n;
				poperror();
				free(path);
				return 0;
			}
			n += r;
		}
		FS(c)->offset = offset;
	}

	if(FS(c)->eod){
		poperror();
		free(path);
		return 0;
	}

	/*
	 * Take idl on behalf of id2name.  Stalling attach, which is a
	 * rare operation, until the readdir completes is probably
	 * preferable to adding lock round-trips.
	 */
	qlock(&idl);
	locked = 1;
	while(i < count){
		de = FS(c)->de;
		FS(c)->de = nil;
		if(de == nil)
			de = readdir(FS(c)->dir);
		if(de == nil){
			FS(c)->eod = 1;
			break;
		}

		if(de->d_ino==0 || de->d_name[0]==0 || isdots(de->d_name))
			continue;

		strecpy(ep, end, de->d_name);	/* Flawfinder: ignore — as above: bounded by end */
		/*
		 * An entry gone between readdir and here (removed, or its
		 * directory renamed) is no fault: nothing is said of it.
		 */
		if(xstat(path, &st) < 0) {
			if(errno != ENOENT)
				fprint(2, "dir: bad path %s\n", path);
			continue;
		}
		r = fsdirconv(c, path, de->d_name, &st, va+i, count-i, 1);
		if(r <= 0){
			FS(c)->de = de;
			break;
		}
		i += r;
		FS(c)->offset += r;
	}
	locked = 0;
	qunlock(&idl);
	poperror();
	free(path);
	return i;
}

static int
fsomode(int m)
{
	if(m < 0 || m > 3)
		error(Ebadarg);
	return m == 3? 0: m;
}

void
setid(char *name, int owner)
{
	User *u;

	if(owner && !iseve())
		return;
	setuser(up->env, name);

	qlock(&idl);
	u = name2user(uidmap, name, newuname);
	if(u == nil){
		up->env->uid = -1;
		up->env->gid = -1;
	} else {
		up->env->uid = u->id;
		up->env->gid = u->gid;
	}
	qunlock(&idl);

#ifdef IOS_ARM64
	/*
	 * INFR-174: getpwuid/getpwnam fail in the iOS sandbox, so eve="inferno"
	 * never resolves and the hostowner uid lands as -1 (or a synthetic id) —
	 * never the real process uid that owns the files devfs-posix creates.
	 * The Inferno permission check (FS(c)->uid == up->env->uid) then treats
	 * every app-created file as "other", so 0700/0755 runtime dirs become
	 * unwritable (e.g. Veltro's /usr/inferno/veltro/sessions → chat-history
	 * save fails; the bundle-copied tree only works because it's chmod'd
	 * 0777). iOS is single-user; pin the hostowner to the process uid that
	 * actually owns everything we create so the owner bits apply.
	 */
	up->env->uid = getuid();
	up->env->gid = getgid();
#endif
}

static User**
hashuser(User** tab, int id)
{
	int i;

	i = (id>>IDSHIFT) ^ id;
	return &tab[i & IDMASK];
}

/*
 * the caller of the following functions must hold QLock idl.
 */

/*
 * we could keep separate maps of user and group names to Users to
 * speed this up, but the reverse lookup currently isn't common (ie, change group by wstat and setid)
 */
static User*
name2user(User **tab, char *name, User* (*get)(char*))
{
	int i;
	User *u, **h;
	static User *prevu;
	static User **prevtab;

	if(prevu != nil && prevtab == tab && strcmp(name, prevu->name) == 0)
		return prevu;	/* it's often the one we've just seen */

	for(i=0; i<NID; i++)
		for(u = tab[i]; u != nil; u = u->next)
			if(strcmp(name, u->name) == 0) {
				prevtab = tab;
				prevu = u;
				return u;
			}

	u = get(name);
	if(u == nil)
		return nil;
	h = hashuser(tab, u->id);
	u->next = *h;
	*h = u;
	prevtab = tab;
	prevu = u;
	return u;
}

static void
freeuser(User *u)
{
	if(u != nil){
		free(u->name);
		free(u->mem);
		free(u);
	}
}

static User*
newuser(int id, int gid, char *name, int nmem)
{
	User *u;

	u = malloc(sizeof(*u));
	if(u == nil)
		return nil;
	u->name = strdup(name);
	if(u->name == nil){
		free(u);
		return nil;
	}
	u->nmem = nmem;
	if(nmem){
		u->mem = malloc(nmem*sizeof(*u->mem));
		if(u->mem == nil){
			free(u->name);
			free(u);
			return nil;
		}
	}else
		u->mem = nil;
	u->id = id;
	u->gid = gid;
	u->next = nil;
	return u;
}

static User*
newuname(char *name)
{
	struct passwd *p;

	p = getpwnam(name);
	if(p == nil)
		return nil;
	return newuser(p->pw_uid, p->pw_gid, name, 0);
}

static User*
newuid(int id)
{
	struct passwd *p;

	p = getpwuid(id);
	if(p == nil)
		return nil;
	return newuser(p->pw_uid, p->pw_gid, p->pw_name, 0);
}

static User*
newgroup(struct group *g)
{
	User *u, *gm;
	int n, o;

	if(g == nil)
		return nil;
	for(n=0; g->gr_mem[n] != nil; n++)
		;
	u = newuser(g->gr_gid, g->gr_gid, g->gr_name, n);
	if(u == nil)
		return nil;
	o = 0;
	for(n=0; g->gr_mem[n] != nil; n++){
		gm = name2user(uidmap, g->gr_mem[n], newuname);
		if(gm != nil)
			u->mem[o++] = gm->id;
		/* ignore names that don't map to IDs */
	}
	u->nmem = o;
	return u;
}

static User*
newgid(int id)
{
	return newgroup(getgrgid(id));
}

static User*
newgname(char *name)
{
	return newgroup(getgrnam(name));
}

static User*
id2user(User **tab, int id, User* (*get)(int))
{
	User *u, **h;

	h = hashuser(tab, id);
	for(u = *h; u != nil; u = u->next)
		if(u->id == id)
			return u;
	u = get(id);
	if(u == nil)
		return nil;
	u->next = *h;
	*h = u;
	return u;
}

static int
ingroup(int id, int gid)
{
	int i, r;
	User *g;

	/*
	 * The tables are changed by a lookup (a group first seen is added,
	 * through getgrgid's one buffer), and their callers hold idl.  This
	 * one, reached from every open's permission check, did not: two
	 * opens, or an open beside a directory read, changed a chain
	 * together.  Nothing that holds idl calls here.
	 */
	r = 0;
	qlock(&idl);
	g = id2user(gidmap, gid, newgid);
	if(g != nil && g->mem != nil)
		for(i = 0; i < g->nmem; i++)
			if(g->mem[i] == id){
				r = 1;
				break;
			}
	qunlock(&idl);
	return r;
}

Dev fsdevtab = {
	'U',
	"fs",

	devinit,
	fsattach,
	fswalk,
	fsstat,
	fsopen,
	fscreate,
	fsclose,
	fsread,
	devbread,
	fswrite,
	devbwrite,
	fsremove,
	fswstat
};
