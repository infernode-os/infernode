#include	"u.h"
#include	"../port/lib.h"
#include	"mem.h"
#include	"dat.h"
#include	"fns.h"
#include	"../port/error.h"

/*
 * Rather than strncpy, which zeros the rest of the buffer, kstrcpy
 * truncates if necessary, always zero terminates, does not zero fill,
 * and puts ... at the end of the string if it's too long.  Usually used to
 * save a string in up->genbuf;
 */
void
kstrcpy(char *s, char *t, int ns)
{
	int nt;

	if(s == nil || t == nil || ns <= 0)
		return;
	nt = strlen(t);
	if(nt < ns){
		memmove(s, t, nt);
		s[nt] = 0;
		return;
	}
	/* too long: truncate, always leaving a terminator */
	nt = ns-1;
	memmove(s, t, nt);
	s[nt] = 0;
	if(ns < 4)
		return;
	/* truncate with ... at character boundary (very rare case) */
	ns -= 4;
	/* look for first byte of UTF-8 sequence by skipping continuation bytes */
	while(ns>0 && (s[--ns]&0xC0)==0x80)
		;
	strcpy(s+ns, "...");
}

int
emptystr(char *s)
{
	if(s == nil)
		return 1;
	if(s[0] == '\0')
		return 1;
	return 0;
}

/*
 * Atomically replace *p with copy of s
 */
void
kstrdup(char **p, char *s)
{
	int n;
	char *t, *prev;

	n = strlen(s)+1;
	/* if it's a user, we can wait for memory; if not, something's very wrong */
	if(up){
		t = smalloc(n);
		setmalloctag(t, getcallerpc(&p));
	}else{
		t = malloc(n);
		if(t == nil)
			panic("kstrdup: no memory");
	}
	memmove(t, s, n);
	prev = *p;
	*p = t;
	free(prev);
}

/*
 * A process's user name (its Osenv's) is replaced by the process
 * itself (a write to /dev/user, Keyring's auth, an export's slave) and
 * read by others: devprog gives it as the owner of the process's files
 * and in its status, and compares it to decide who opens or kills what.
 * Those hold the VM and the writer does not: the old name was freed
 * while it was being read (a use after free in a permission check).
 * userlk is held to replace a name and to read another process's; a
 * process reads its own without it, being the only one to replace it.
 * Nothing sleeps under it.
 */
static Lock	userlk;

void
setuser(Osenv *o, char *name)
{
	char *t, *prev;

	t = nil;
	kstrdup(&t, name);	/* may wait for memory: before the lock */
	lock(&userlk);
	prev = o->user;
	o->user = t;
	unlock(&userlk);
	free(prev);
}

/* o's user's name, as much as fits, in buf */
void
userstr(Osenv *o, char *buf, int n)
{
	int l;
	char *u;

	if(n <= 0)
		return;
	lock(&userlk);
	u = o->user;
	if(u == nil)
		u = "";
	l = strlen(u);
	if(l >= n)
		l = n-1;
	memmove(buf, u, l);
	buf[l] = 0;
	unlock(&userlk);
}

/* are a's and b's users the same? */
int
sameuser(Osenv *a, Osenv *b)
{
	int r;

	lock(&userlk);
	r = a->user != nil && b->user != nil && strcmp(a->user, b->user) == 0;
	unlock(&userlk);
	return r;
}
