/*
 * Imported from upstream Inferno os/port/inferno.c.
 *
 * DIVERGENCE FROM UPSTREAM: Chan, Pgrp, Fgrp, Egrp and friends embed
 * named Lock/Ref members rather than anonymous ones. Which member each
 * call site wants was taken from the TARGET parameter type reported by
 * the compiler, since several of these structs embed both.
 * See os/bcm2837/README.md.
 */

#include "u.h"
#include "../port/lib.h"
#include "mem.h"
#include "dat.h"
#include "fns.h"
#include "../port/error.h"
#include "isa.h"
#include "interp.h"
#include "runt.h"
#include "kernel.h"

/*
 * here because Sys_FileIO is not public
 */
extern	int	srvf2c(char*, char*, Sys_FileIO*);

/*
 * System types connected to gc
 */
uchar	FDmap[] = Sys_FD_map;
uchar	FileIOmap[] = Sys_FileIO_map;
void	freeFD(Heap*, int);
void	freeFileIO(Heap*, int);
Type*	TFD;
Type*	TFileIO;

static	uchar	rmap[] = Sys_FileIO_read_map;
static	uchar	wmap[] = Sys_FileIO_write_map;
static	Type*	FioTread;
static	Type*	FioTwrite;
static	uchar	dmap[] = Sys_Dir_map;
static	Type*	Tdir;

typedef struct FD FD;
struct FD
{
	Sys_FD	fd;
	Fgrp*	grp;
};

/*
 * A file is closed when its FD is freed, and a close can wait: a 9P
 * clunk waits for its server's answer, and the server may be gone with
 * the far end of its pipe still held by something.
 *
 * The collector's sweep closed each file as it freed its FD, holding
 * the collector's lock.  Two programs that serve each other files and
 * are dropped together (a web page's script engine and the file
 * servers it started, killed with it) leave an FD on a server whose
 * own end of the pipe is garbage not yet swept: the sweep waited for a
 * clunk that only the sweep could have let be answered, and no
 * collection ran in that emulator again.  Every cycle made after it
 * stayed (Charon given random use for a minute and a half filled a
 * 1 GB heap so, most runs, in the hosted emulator, which has the
 * same code).  So the sweep's closes are queued, and made
 * when its round is done (interp.h, gcidle), as a dying Prog's are: an
 * FD the collector frees was garbage, nobody waits for its close, and
 * its clunk is sent and waited for a second at most (devmnt).
 *
 * A file a program drops is closed there and then, before the program
 * goes on, the collector kept out meanwhile as it must be (the
 * program is part way through an instruction, and what it is freeing
 * is still in its frame).  That close could stop collection too, and
 * for good on a server that never answered, so its clunk is waited for
 * as an exiting Prog's is, five seconds at most, and then given up:
 * the fid is gone whatever the server says.
 */
typedef struct Pclose Pclose;
struct Pclose
{
	Fgrp*	grp;
	int	fd;
	Pclose*	next;
};

static struct
{
	Lock	l;
	Pclose*	head;
	Pclose*	tail;
} fdq;

static void
fdlastclose(Fgrp *grp, int fd)
{
	if(fd >= 0)
		kfgrpclose(grp, fd);
	closefgrp(grp);
}

/* the VM held, nothing of the sweep in hand: rungc, by gcidle */
static void
fdclosepending(void)
{
	Pclose *p;
	int okilling;

	for(;;){
		lock(&fdq.l);
		p = fdq.head;
		if(p != nil){
			fdq.head = p->next;
			if(fdq.head == nil)
				fdq.tail = nil;
		}
		if(fdq.head == nil)
			gcpending = 0;
		unlock(&fdq.l);
		if(p == nil)
			return;
		okilling = up->killing;
		if(up->killing == 0)
			up->killing = 1;
		release();
		fdlastclose(p->grp, p->fd);
		free(p);
		acquire();
		up->killing = okilling;
	}
}

void
sysinit(void)
{
	gcafter = fdclosepending;
	TFD = dtype(freeFD, sizeof(FD), FDmap, sizeof(FDmap));
	TFileIO = dtype(freeFileIO, Sys_FileIO_size, FileIOmap, sizeof(FileIOmap));

	/* Support for devsrv.c */
	FioTread = dtype(freeheap, Sys_FileIO_read_size, rmap, sizeof(rmap));
	FioTwrite = dtype(freeheap, Sys_FileIO_write_size, wmap, sizeof(wmap));

	/* Support for dirread */
	Tdir = dtype(freeheap, Sys_Dir_size, dmap, sizeof(dmap));
}

/*
 * A builtin's result goes where the program's variable is ("g =
 * sys->open(...)" stores straight into g; sys->pipe fills the caller's
 * own array).  The old value is taken out before it is destroyed:
 * dropping the last reference to an FD closes the file with the VM let
 * go (freeFD), and another Prog reading g then took a reference to a
 * cell about to be freed: its copy named whatever the cell was given
 * out as next, and dropping the copy freed it again (alloc:D2B).
 * As setret in libinterp/draw.c.
 */
static void
setret(void **ret, void *v)
{
	void *old;

	old = *ret;
	*ret = v;
	destroy(old);
}

void
freeFD(Heap *h, int swept)
{
	FD *handle;
	Dsave ds;
	Pclose *p;
	int okilling;

	handle = H2D(FD*, h);

	if(swept && (p = malloc(sizeof(Pclose))) != nil){
		p->grp = handle->grp;
		p->fd = handle->fd.fd;
		p->next = nil;
		lock(&fdq.l);
		if(fdq.tail != nil)
			fdq.tail->next = p;
		else
			fdq.head = p;
		fdq.tail = p;
		gcpending = 1;
		unlock(&fdq.l);
		return;
	}

	okilling = up->killing;
	if(up->killing == 0)
		up->killing = 2;
	destroysave(&ds);	/* release() inside a destroy: heap.c */
	release();
	fdlastclose(handle->grp, handle->fd.fd);
	acquire();
	destroyrestore(&ds);
	up->killing = okilling;
}

void
freeFileIO(Heap *h, int swept)
{
	Sys_FileIO *fio;

	if(swept)
		return;

	fio = H2D(Sys_FileIO*, h);
	destroy(fio->read);
	destroy(fio->write);
}

Sys_FD*
mkfd(int fd)
{
	Heap *h;
	Fgrp *fg;
	FD *handle;

	h = heap(TFD);
	handle = H2D(FD*, h);
	handle->fd.fd = fd;
	fg = up->env->fgrp;
	handle->grp = fg;
	incref(&fg->r);
	return (Sys_FD*)handle;
}
#define fdchk(x)	((x) == (Sys_FD*)H ? -1 : (x)->fd)

void
seterror(char *err, ...)
{
	char *estr;
	va_list arg;

	estr = up->env->errstr;
	va_start(arg, err);
	vseprint(estr, estr+ERRMAX, err, arg);
	va_end(arg);
}

char*
syserr(char *s, char *es, Prog *p)
{
	Osenv *o;

	o = p->osenv;
	kstrcpy(s, o->errstr, es - s);
	return s + strlen(s);
}

void
Sys_millisec(void *fp)
{
	F_Sys_millisec *f;

	f = fp;
	*f->ret = TK2MS(MACHP(0)->ticks);
}

void
Sys_open(void *fp)
{
	int fd;
	F_Sys_open *f;

	f = fp;
	setret((void**)f->ret, H);
	release();
	fd = kopen(string2c(f->s), f->mode);
	acquire();
	if(fd == -1)
		return;

	*f->ret = mkfd(fd);
}

void
Sys_pipe(void *fp)
{
	Array *a;
	int fd[2], r;
	Sys_FD **sfd;
	F_Sys_pipe *f;

	f = fp;
	*f->ret = -1;

	a = f->fds;
	/* (a nil array was read: a fault, in the native kernel's own code) */
	if(a == (Array*)H || a->len < 2)
		return;
	/*
	 * With the VM let go, as every other call into the kernel here:
	 * kpipe waits in smalloc when memory is short, for memory that
	 * only the Progs it held up could give back (emu/port/inferno.c,
	 * found by tools/sysfuzz -P on Windows).
	 */
	release();
	r = kpipe(fd);
	acquire();
	if(r < 0)
		return;

	sfd = (Sys_FD**)a->data;
	setret((void**)&sfd[0], H);
	setret((void**)&sfd[1], H);
	sfd[0] = mkfd(fd[0]);
	sfd[1] = mkfd(fd[1]);
	*f->ret = 0;
}

void
Sys_fildes(void *fp)
{
	F_Sys_fildes *f;
	int fd;

	f = fp;
	setret((void**)f->ret, H);
	release();
	fd = kdup(f->fd, -1);
	acquire();
	if(fd == -1)
		return;
	*f->ret = mkfd(fd);
}

void
Sys_dup(void *fp)
{
	F_Sys_dup *f;
	int r;

	f = fp;
	release();
	r = kdup(f->old, f->new);	
	acquire();
	*f->ret = r;
}

void
Sys_create(void *fp)
{
	int fd;
	F_Sys_create *f;

	f = fp;
	setret((void**)f->ret, H);
	release();
	fd = kcreate(string2c(f->s), f->mode, f->perm);
	acquire();
	if(fd == -1)
		return;

	*f->ret = mkfd(fd);
}

void
Sys_remove(void *fp)
{
	F_Sys_remove *f;
	int r;

	f = fp;
	release();
	r = kremove(string2c(f->s));
	acquire();
	*f->ret = r;
}

void
Sys_seek(void *fp)
{
	F_Sys_seek *f;
	vlong r;

	f = fp;
	release();
	r = kseek(fdchk(f->fd), f->off, f->start);
	acquire();
	*f->ret = r;
}

void
Sys_unmount(void *fp)
{
	F_Sys_unmount *f;
	int r;

	f = fp;
	release();
	r = kunmount(string2c(f->s1), string2c(f->s2));
	acquire();
	*f->ret = r;
}

void
Sys_read(void *fp)
{
	int n;
	F_Sys_read *f;
	int r;

	f = fp;
	n = f->n;
	if(f->buf == (Array*)H || n < 0) {
		*f->ret = 0;
		return;		
	}
	if(n > f->buf->len)
		n = f->buf->len;

	release();
	r = kread(fdchk(f->fd), f->buf->data, n);
	acquire();
	*f->ret = r;
}

void
Sys_readn(void *fp)
{
	int fd, m, n, t;
	F_Sys_readn *f;
	int r;

	f = fp;
	n = f->n;
	if(f->buf == (Array*)H || n < 0) {
		*f->ret = 0;
		return;		
	}
	if(n > f->buf->len)
		n = f->buf->len;
	fd = fdchk(f->fd);

	release();
	for(t = 0; t < n; t += m){
		m = kread(fd, (char*)f->buf->data+t, n-t);
		if(m <= 0){
			if(t == 0)
				t = m;
			break;
		}
	}
	r = t;
	acquire();
	*f->ret = r;
}

void
Sys_pread(void *fp)
{
	int n;
	F_Sys_pread *f;
	int r;

	f = fp;
	n = f->n;
	if(f->buf == (Array*)H || n < 0) {
		*f->ret = 0;
		return;		
	}
	if(n > f->buf->len)
		n = f->buf->len;

	release();
	r = kpread(fdchk(f->fd), f->buf->data, n, f->off);
	acquire();
	*f->ret = r;
}

void
Sys_chdir(void *fp)
{
	F_Sys_chdir *f;
	int r;

	f = fp;
	release();
	r = kchdir(string2c(f->path));
	acquire();
	*f->ret = r;
}

/*
 * This was timed end to end for a while, along with kwrite inside it,
 * to find where a USB bulk write's 22.5ms went when the driver
 * accounted for only 2.7ms of it. The answer was that it does not go
 * anywhere here: Sys_write measured 5.6ms of which kwrite was 5.5ms,
 * so release and acquire together cost 64us, and the difference the
 * Limbo caller sees is that caller being descheduled BETWEEN its own
 * two clock reads while other Dis processes run.
 *
 * The measurement is gone rather than left switchable because this is
 * the hottest path in the system -- two fastticks reads on every write
 * any Limbo program makes -- and a question that has been answered is
 * not worth paying for on every call.
 */
void
Sys_write(void *fp)
{
	int n;
	F_Sys_write *f;
	int r;

	f = fp;
	n = f->n;
	if(f->buf == (Array*)H || n < 0) {
		*f->ret = 0;
		return;		
	}
	if(n > f->buf->len)
		n = f->buf->len;

	release();
	r = kwrite(fdchk(f->fd), f->buf->data, n);
	acquire();
	*f->ret = r;
}

void
Sys_pwrite(void *fp)
{
	int n;
	F_Sys_pwrite *f;
	int r;

	f = fp;
	n = f->n;
	if(f->buf == (Array*)H || n < 0) {
		*f->ret = 0;
		return;		
	}
	if(n > f->buf->len)
		n = f->buf->len;

	release();
	r = kpwrite(fdchk(f->fd), f->buf->data, n, f->off);
	acquire();
	*f->ret = r;
}

static void
unpackdir(Dir *d, Sys_Dir *sd)
{
	retstr(d->name, &sd->name);
	retstr(d->uid, &sd->uid);
	retstr(d->gid, &sd->gid);
	retstr(d->muid, &sd->muid);
	sd->qid.path = d->qid.path;
	/*
	 * An int is kept sign-extended in its word, which is 64 bits here:
	 * a directory's mode, whose top bit is set, was a number no int is,
	 * printed as the same int and equal to none.
	 */
	sd->qid.vers = (int)d->qid.vers;
	sd->qid.qtype = d->qid.type;
	sd->mode = (int)d->mode;
	sd->atime = (int)d->atime;
	sd->mtime = (int)d->mtime;
	sd->length = d->length;
	sd->dtype = d->type;
	sd->dev = (int)d->dev;
}

static Dir*
packdir(Sys_Dir *sd)
{
	char *nm[4], *p;
	int i, n;
	Dir *d;

	nm[0] = string2c(sd->name);
	nm[1] = string2c(sd->uid);
	nm[2] = string2c(sd->gid);
	nm[3] = string2c(sd->muid);
	n = 0;
	for(i=0; i<4; i++)
		n += strlen(nm[i])+1;
	/*
	 * malloc, not smalloc: the caller holds the VM, and smalloc's wait
	 * for memory, which only the Progs it holds up could give back,
	 * had no end (emu/port/inferno.c, tools/sysfuzz -P).  The call fails.
	 */
	d = malloc(sizeof(*d)+n);
	if(d == nil)
		return nil;
	p = (char*)d+sizeof(*d);
	for(i=0; i<4; i++){
		n = strlen(nm[i])+1;
		memmove(p, nm[i], n);
		nm[i] = p;
		p += n;
	}
	d->name = nm[0];
	d->uid = nm[1];
	d->gid = nm[2];
	d->muid = nm[3];
	d->qid.path = sd->qid.path;
	d->qid.vers = sd->qid.vers;
	d->qid.type = sd->qid.qtype;
	d->mode = sd->mode;
	d->atime = sd->atime;
	d->mtime = sd->mtime;
	d->length = sd->length;
	d->type = sd->dtype;
	d->dev = sd->dev;
	return d;
}

void
Sys_fstat(void *fp)
{
	Dir *d;
	F_Sys_fstat *f;

	f = fp;
	f->ret->t0 = -1;
	release();
	d = kdirfstat(fdchk(f->fd));
	acquire();
	if(d == nil)
		return;
	if(waserror() == 0){
		unpackdir(d, &f->ret->t1);
		f->ret->t0 = 0;
		poperror();
	}
	free(d);
}

void
Sys_stat(void *fp)
{
	Dir *d;
	F_Sys_stat *f;

	f = fp;
	f->ret->t0 = -1;
	release();
	d = kdirstat(string2c(f->s));
	acquire();
	if(d == nil)
		return;
	if(waserror() == 0){
		unpackdir(d, &f->ret->t1);
		f->ret->t0 = 0;
		poperror();
	}
	free(d);
}

void
Sys_fd2path(void *fp)
{
	F_Sys_fd2path *f;
	char *s;
	void *r;

	f = fp;
	r = *f->ret;
	*f->ret = H;
	destroy(r);
	release();
	s = kfd2path(fdchk(f->fd));
	acquire();
	if(waserror() == 0){
		retstr(s, f->ret);
		poperror();
	}
	free(s);
}

void
Sys_mount(void *fp)
{
	F_Sys_mount *f;
	int r;

	f = fp;
	release();
	r = kmount(fdchk(f->fd), fdchk(f->afd), string2c(f->on), f->flags, string2c(f->spec));
	acquire();
	*f->ret = r;
}

void
Sys_bind(void *fp)
{
	F_Sys_bind *f;
	int r;

	f = fp;
	release();
	r = kbind(string2c(f->s), string2c(f->on), f->flags);
	acquire();
	*f->ret = r;
}

void
Sys_wstat(void *fp)
{
	Dir *d;
	F_Sys_wstat *f;
	int r;

	f = fp;
	d = packdir(&f->d);
	if(d == nil){
		kwerrstr(Enomem);
		*f->ret = -1;
		return;
	}
	release();
	r = kdirwstat(string2c(f->s), d);
	acquire();
	*f->ret = r;
	free(d);
}

void
Sys_fwstat(void *fp)
{
	Dir *d;
	F_Sys_fwstat *f;
	int r;

	f = fp;
	d = packdir(&f->d);
	if(d == nil){
		kwerrstr(Enomem);
		*f->ret = -1;
		return;
	}
	release();
	r = kdirfwstat(fdchk(f->fd), d);
	acquire();
	*f->ret = r;
	free(d);
}

void
Sys_print(void *fp)
{
	int n;
	Prog *p;
	Chan *c;
	char buf[1024], *b = buf;
	F_Sys_print *f;
	int r;
	f = fp;
	/* under the group's lock: the table is replaced, and the old freed, when it grows */
	lock(&up->env->fgrp->l);
	c = up->env->fgrp->fd[1];
	unlock(&up->env->fgrp->l);
	if(c == nil)
		return;
	p = currun();

	release();
	n = xprint(p, f, &f->vargs, f->s, buf, sizeof(buf));
	if (n >= sizeof(buf)-UTFmax-2)
		n = bigxprint(p, f, &f->vargs, f->s, &b, sizeof(buf));
	r = kwrite(1, b, n);
	if (b != buf)
		free(b);
	acquire();
	*f->ret = r;
}

void
Sys_fprint(void *fp)
{
	int n;
	Prog *p;
	char buf[1024], *b = buf;
	F_Sys_fprint *f;
	int r;

	f = fp;
	p = currun();
	release();
	n = xprint(p, f, &f->vargs, f->s, buf, sizeof(buf));
	if (n >= sizeof(buf)-UTFmax-2)
		n = bigxprint(p, f, &f->vargs, f->s, &b, sizeof(buf));
	r = kwrite(fdchk(f->fd), b, n);
	if (b != buf)
		free(b);
	acquire();
	*f->ret = r;
}

void
Sys_werrstr(void *fp)
{
	F_Sys_werrstr *f;

	f = fp;
	*f->ret = 0;
	kstrcpy(up->env->errstr, string2c(f->s), ERRMAX);
}

void
Sys_dial(void *fp)
{
	int cfd;
	char dir[NETPATHLEN], *a, *l;
	F_Sys_dial *f;
	int r;

	f = fp;
	a = string2c(f->addr);
	l = string2c(f->local);
	release();
	r = kdial(a, l, dir, &cfd);
	acquire();
	f->ret->t0 = r;
	setret((void**)&f->ret->t1.dfd, H);
	setret((void**)&f->ret->t1.cfd, H);
	if(f->ret->t0 == -1)
		return;

	f->ret->t1.dfd = mkfd(f->ret->t0);
	f->ret->t0 = 0;
	f->ret->t1.cfd = mkfd(cfd);
	retstr(dir, &f->ret->t1.dir);
}

void
Sys_announce(void *fp)
{
	char dir[NETPATHLEN], *a;
	F_Sys_announce *f;
	int r;

	f = fp;
	a = string2c(f->addr);
	release();
	r = kannounce(a, dir);
	acquire();
	f->ret->t0 = r;
	setret((void**)&f->ret->t1.dfd, H);
	setret((void**)&f->ret->t1.cfd, H);
	if(f->ret->t0 == -1)
		return;

	f->ret->t1.cfd = mkfd(f->ret->t0);
	f->ret->t0 = 0;
	retstr(dir, &f->ret->t1.dir);
}

void
Sys_listen(void *fp)
{
	F_Sys_listen *f;
	int r;
	char dir[NETPATHLEN], *d;

	f = fp;
	d = string2c(f->c.dir);
	release();
	r = klisten(d, dir);
	acquire();
	f->ret->t0 = r;

	setret((void**)&f->ret->t1.dfd, H);
	setret((void**)&f->ret->t1.cfd, H);
	if(f->ret->t0 == -1)
		return;

	f->ret->t1.cfd = mkfd(f->ret->t0);
	f->ret->t0 = 0;
	retstr(dir, &f->ret->t1.dir);
}

void
Sys_sleep(void *fp)
{
	F_Sys_sleep *f;

	f = fp;
	release();
	if(f->period > 0){
		if(waserror()){
			acquire();
			/*
			 * Interrupted for an exception this Prog is to have
			 * (exprog: a group's exceptions propagate) or a kill:
			 * it is raised after the call, as for any call that
			 * returns with one pending (OP(mcall), rmcall), with
			 * its own string. error("") here lost an exception,
			 * and the Prog went as though killed, its handler
			 * never seeing it.
			 */
			if(currun()->kill != nil){
				*f->ret = -1;
				return;
			}
			error("");
		}
		tsleep(&up->sleep, return0, 0, f->period);
		poperror();
	}
	acquire();
	*f->ret = 0;
}

void
Sys_stream(void *fp)
{
	Prog *p;
	uchar *buf;
	int src, dst;
	F_Sys_stream *f;
	int nbytes, t, n;

	f = fp;
	/*
	 * The size is the program's: negative, it was a size no allocator
	 * should be asked for and a count no read should be given.
	 */
	if(f->bufsiz <= 0) {
		kwerrstr(Ebadarg);
		*f->ret = -1;
		return;
	}
	buf = malloc(f->bufsiz);
	if(buf == nil) {
		kwerrstr(Enomem);
		*f->ret = -1;
		return;
	}

	src = fdchk(f->src);
	dst = fdchk(f->dst);

	p = currun();

	release();
	t = 0;
	nbytes = 0;
	while(p->kill == nil) {
		n = kread(src, buf+t, f->bufsiz-t);
		if(n <= 0)
			break;
		t += n;
		if(t >= f->bufsiz) {
			if(kwrite(dst, buf, t) != t) {
				t = 0;
				break;
			}

			nbytes += t;
			t = 0;
		}
	}
	if(t != 0) {
		kwrite(dst, buf, t);
		nbytes += t;
	}
	acquire();
	free(buf);
	*f->ret = nbytes;
}

void
Sys_export(void *fp)
{
	F_Sys_export *f;
	int r;
	int flag;

	f = fp;
	flag = f->flag;
	release();
	if(flag & ~(Sys_EXPASYNC|Sys_EXPREADONLY)){
		/* a flag that is none was taken for EXPWAIT or EXPASYNC by its low bit */
		kwerrstr("%s", Ebadarg);
		r = -1;
	}else
		r = export(fdchk(f->c), string2c(f->dir), flag&Sys_EXPASYNC, flag&Sys_EXPREADONLY);
	acquire();
	*f->ret = r;
}

void
Sys_file2chan(void *fp)
{
	int r;
	Heap *h;
	Channel *c;
	Sys_FileIO *fio;
	F_Sys_file2chan *f;
	void *sv;

	h = heap(TFileIO);

	fio = H2D(Sys_FileIO*, h);

	c = cnewc(FioTread, movtmp, 16);
	fio->read = c;

	c = cnewc(FioTwrite, movtmp, 16);
	fio->write = c;

	f = fp;
	sv = *f->ret;
	*f->ret = fio;
	destroy(sv);

	release();
	r = srvf2c(string2c(f->dir), string2c(f->file), fio);
	acquire();
	if(r == -1) {
		*f->ret = H;
		destroy(fio);
	}
}

enum
{
	/* the following pctl calls can block and must release the virtual machine */
	BlockingPctl=	Sys_NEWFD|Sys_FORKFD|Sys_NEWNS|Sys_FORKNS|Sys_NEWENV|Sys_FORKENV
};

void
Sys_pctl(void *fp)
{
	int fd;
	Prog *p;
	List *l;
	Chan *c;
	volatile struct {Pgrp *np;} np;
	Pgrp *opg;
	Chan *dot;
	Cname *cn;
	Osenv *o;
	F_Sys_pctl *f;
	Fgrp *fg, *ofg, *nfg;
	volatile struct {Egrp *ne;} ne;
	Egrp *oe;

	f = fp;

	p = currun();
	if(f->flags & BlockingPctl)
		release();

	np.np = nil;
	ne.ne = nil;
	if(waserror()) {
		closepgrp(np.np);
		closeegrp(ne.ne);
		if(f->flags & BlockingPctl)
			acquire();
		*f->ret = -1;
		return;
	}

	o = p->osenv;
	if(f->flags & Sys_NEWFD) {
		ofg = o->fgrp;
		nfg = newfgrp(ofg);
		lock(&ofg->l);
		/* file descriptors to preserve */
		for(l = f->movefd; l != H; l = l->tail) {
			fd = *(int*)l->data;
			if(fd >= 0 && fd <= ofg->maxfd) {
				c = ofg->fd[fd];
				if(c != nil && fd < nfg->nfd && nfg->fd[fd] == nil) {
					incref(&c->r);
					nfg->fd[fd] = c;
					if(nfg->maxfd < fd)
						nfg->maxfd = fd;
				}
			}
		}
		unlock(&ofg->l);
		o->fgrp = nfg;
		closefgrp(ofg);
	}
	else
	if(f->flags & Sys_FORKFD) {
		ofg = o->fgrp;
		fg = dupfgrp(ofg);
		/* file descriptors to close */
		for(l = f->movefd; l != H; l = l->tail)
			kclose(*(int*)l->data);
		o->fgrp = fg;
		closefgrp(ofg);
	}

	if(f->flags & Sys_NEWNS) {
		Pgrp *pg;

		np.np = newpgrp();
		/*
		 * dot and nodevs are read under the ns lock and dot is held
		 * by a reference of its own, so a chdir in another process
		 * sharing this pgrp cannot free it under cclone (89db5178,
		 * emu/port's copy of this; #640).
		 */
		pg = o->pgrp;
		rlock(&pg->ns);
		dot = pg->dot;
		incref(&dot->r);
		np.np->nodevs = pg->nodevs;
		runlock(&pg->ns);
		np.np->dot = cclone(dot);
		np.np->slash = cclone(dot);
		cclose(dot);
		/*
		 * the new name first: made after the old was let go, a
		 * failure to make it left the name space closing a name
		 * it no longer had a reference to
		 */
		cn = newcname("/");
		cnameclose(np.np->slash->name);
		np.np->slash->name = cn;
		/*
		 * dot is the new root too, and gets a name of its own: the
		 * clone kept the name dot had, with the mount points crossed
		 * on the way to it, so a relative ".." after NEWNS popped to
		 * the old parent, outside the new root (/.. was held; ../x and
		 * chdir("..") were not). A fresh name has no stack: a walk
		 * from it pins it as its origin, as a walk from slash does.
		 */
		cn = newcname("/");
		cnameclose(np.np->dot->name);
		np.np->dot->name = cn;
		opg = pg;
		o->pgrp = np.np;
		np.np = nil;
		closepgrp(opg);
	}
	else
	if(f->flags & Sys_FORKNS) {
		np.np = newpgrp();
		pgrpcpy(np.np, o->pgrp);
		opg = o->pgrp;
		o->pgrp = np.np;
		np.np = nil;
		closepgrp(opg);
	}

	if(f->flags & Sys_NEWENV) {
		oe = o->egrp;
		o->egrp = newegrp();
		closeegrp(oe);
	}
	else
	if(f->flags & Sys_FORKENV) {
		ne.ne = newegrp();
		egrpcpy(ne.ne, o->egrp);
		oe = o->egrp;
		o->egrp = ne.ne;
		ne.ne = nil;
		closeegrp(oe);
	}

	if(f->flags & Sys_NODEVS)
		o->pgrp->nodevs = 1;

	poperror();

	if(f->flags & BlockingPctl)
		acquire();

	/*
	 * With the VM, as the hosted kernel has it: the groups' lists are
	 * the VM's, changed by spawn, exit and kill on other processors.
	 * newgrp ran above with the VM let go when the same call also
	 * forked the name space (a common pairing), and a list could keep
	 * a Prog that had exited and been freed.
	 */
	if(f->flags & Sys_NEWPGRP){
		if(waserror()){
			*f->ret = -1;
			return;
		}
		newgrp(p);
		poperror();
	}

	*f->ret = p->pid;
}

void
Sys_dirread(void *fp)
{

	Dir *b;
	int i, n;
	Heap *h;
	uchar *d;
	void *r;
	F_Sys_dirread *f;

	f = fp;
	f->ret->t0 = -1;
	r = f->ret->t1;
	f->ret->t1 = H;
	destroy(r);
	release();
	n = kdirread(fdchk(f->fd), &b);
	acquire();
	if(n <= 0) {
		f->ret->t0 = n;
		free(b);
		return;
	}
	if(waserror()){
		free(b);
		return;
	}
	h = heaparray(Tdir, n);
	poperror();
	d = H2D(Array*, h)->data;
	for(i = 0; i < n; i++) {
		unpackdir(b+i, (Sys_Dir*)d);
		d += Sys_Dir_size;
	}
	f->ret->t0 = n;
	f->ret->t1 = H2D(Array*, h);
	free(b);
}

void
Sys_fauth(void *fp)
{

	int fd;
	F_Sys_fauth *f;
	void *r;

	f = fp;
	r = *f->ret;
	*f->ret = H;
	destroy(r);
	release();
	fd = kfauth(fdchk(f->fd), string2c(f->aname));
	acquire();
	if(fd >= 0)
		*f->ret = mkfd(fd);
}

void
Sys_fversion(void *fp)
{
	void *r;
	F_Sys_fversion *f;
	int n;
	uint got;
	char buf[20], *s;

	f = fp;
	f->ret->t0 = -1;
	r = f->ret->t1;
	f->ret->t1 = H;
	destroy(r);
	s = string2c(f->version);
	n = strlen(s);
	if(n >= sizeof(buf)-1)
		n = sizeof(buf)-1;
	memmove(buf, s, n);
	buf[n] = 0;
	release();
	n = kfversion(fdchk(f->fd), f->msize, buf, sizeof(buf), &got);
	acquire();
	if(n >= 0){
		/* the size agreed, not the size asked (it gave the second) */
		f->ret->t0 = got;
		retnstr(buf, n, &f->ret->t1);
	}
}

void
Sys_iounit(void *fp)
{
	F_Sys_iounit *f;
	int r;

	f = fp;
	release();
	r = kiounit(fdchk(f->fd));
	acquire();
	*f->ret = r;
}

void
ccom(Progq **cl, Prog *p)
{
	volatile struct {Progq **cl;} vcl;

	cqadd(cl, p);
	vcl.cl = cl;
	if(waserror()) {
		if(p->ptr != nil) {	/* no killcomm */
			cqdelp(vcl.cl, p);
			p->ptr = nil;
		}
		nexterror();
	}
	cblock(p);
	poperror();
}

void
crecv(Channel *c, void *ip)
{
	Prog *p;
	REG rsav;

	if(c->send->prog == nil && c->size == 0) {
		p = currun();
		p->ptr = ip;
		ccom(&c->recv, p);
		return;
	}

	rsav = R;
	R.s = &c;
	R.d = ip;
	irecv(OPCALLR);
	R = rsav;
}

void
csend(Channel *c, void *ip)
{
 	Prog *p;
	REG rsav;

	if(c->recv->prog == nil && (c->buf == H || c->size == c->buf->len)) {
		p = currun();
		p->ptr = ip;
		ccom(&c->send, p);
		return;
	}

	rsav = R;
	R.s = ip;
	R.d = &c;
	isend(OPCALLR);
	R = rsav;
}
