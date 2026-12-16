#include	"dat.h"
#include	"fns.h"
#include	"error.h"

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
	strcpy(s+ns, "...");	/* Flawfinder: ignore — a constant of four bytes; ns was at least 4 */
}

int
emptystr(char *s)
{
	return s == nil || s[0] == '\0';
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
	/* a proc can wait for memory (smalloc), as the native kernel's does */
	if(up != nil)
		t = smalloc(n);
	else{
		t = kmalloc(n);
		if(t == nil)
			panic("kstrdup: no memory");
	}
	memmove(t, s, n);
	prev = *p;
	*p = t;
	free(prev);
}
