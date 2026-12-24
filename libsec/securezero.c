/*
 * Secure memory clearing: stores a compiler may not leave out, though
 * nothing reads the memory again.
 *
 * It is a loop of volatile stores here, on every platform, and calls
 * nothing.  On Linux it was the C library's explicit_bzero: a function
 * of the library's, which saves the registers it uses in a frame of
 * its own, below its caller, and a register it saved could be the
 * caller's with a value made from a key in it (clang's AES-CBC had the
 * last block there: tests/host/ct_leak_test.sh).  The clearing function
 * then left eight bytes of what it was called to clear.  A leaf with
 * no frame leaves nothing.
 */
#include "os.h"
#include <libsec.h>

void
secureZero(void *p, ulong n)
{
	volatile uchar *v;
	volatile u64int *w;

	/* bytes to a word's boundary, words, and the bytes after */
	for(v = p; n > 0 && ((uintptr)v & 7) != 0; n--)
		*v++ = 0;
	for(w = (volatile u64int*)v; n >= 8; n -= 8)
		*w++ = 0;
	for(v = (volatile uchar*)w; n > 0; n--)
		*v++ = 0;
}

/*
 * secureStackClear(n): clears n bytes of dead stack below the caller.
 *
 * A function that works on a secret clears the buffers it names, but not
 * what the functions it called left in theirs: a multiplication's
 * partial products, a hash's message schedule, Keccak's round
 * temporaries, registers a compiler saved.  Those are values made from
 * the secret (after an ECDH, the last window's table entry and the sums
 * of the last addition), in stack that whatever runs next on it may read
 * and that no later code is obliged to overwrite.  The outermost function
 * calls its worker through a volatile pointer, so that the worker keeps a
 * frame of its own, and then this, with a little more than the depth the
 * worker reaches (tests/host/ct_leak_test.sh measures both).
 *
 * The clearing function's frame is all it clears: stacks grow down on
 * every machine this runs on, so its frame lies where the worker's did.
 * There is one for each of a few sizes, and the smallest that holds n
 * is used, so that clearing goes no deeper than the worker went by more
 * than the next size up (a kernel process has 16K of stack, and a hash
 * may be called from far down it).  (A frame for each 512 bytes left
 * the few bytes of padding between the frames as they were.)  Each is
 * called through a volatile pointer so that it is not inlined, when its
 * array would be in the caller's frame, beside what is to be cleared
 * and not over it.  The stores are volatile words, which a compiler
 * keeps, and not secureZero's, which where there is no explicit_bzero
 * is a byte at a time.  What a processor's registers hold is beyond
 * this, as it is beyond C.
 */
enum { Maxclear = 6144 };

/*
 * Under the return address a compiler leaves a word of padding where
 * the worker pushed a register (x86-64: the array is aligned to 16, the
 * return address is not).  A function that asks for its frame address
 * saves the frame pointer there (gcc; clang keeps the array to the
 * word below the return address without it).
 *
 * That first word is the limit of this: it is where the worker saved
 * one of its caller's registers, and what the clearing function puts
 * there is again a register of its caller's.  So the function that
 * calls a worker and then this must hold nothing made from a secret in
 * a register across the call: it passes pointers to a worker that does
 * all the work, and does none itself (aes.c's encrypt1 did, and under
 * clang the block it was encrypting stayed in that word).
 */
#if defined(__GNUC__) || defined(__clang__)
#define FRAMETOP()	do{ volatile void *top; top = __builtin_frame_address(0); USED(top); }while(0)
#else
#define FRAMETOP()
#endif

#define CLEARFN(name, size) \
static void \
name(void) \
{ \
	volatile u64int buf[(size)/8]; \
	ulong i; \
 \
	FRAMETOP(); \
	for(i = 0; i < nelem(buf); i++) \
		buf[i] = 0; \
}

CLEARFN(clear512, 512)
CLEARFN(clear1024, 1024)
CLEARFN(clear2048, 2048)
CLEARFN(clear4096, 4096)
CLEARFN(clearmax, Maxclear)

static struct {
	ulong	size;
	void	(*volatile fn)(void);
} clearfns[] = {
	{512, clear512},
	{1024, clear1024},
	{2048, clear2048},
	{4096, clear4096},
	{Maxclear, clearmax},
};

void
secureStackClear(ulong n)
{
	int i;

	FRAMETOP();	/* this function's own word of padding */
	for(i = 0; i < nelem(clearfns)-1; i++)
		if(n <= clearfns[i].size)
			break;
	clearfns[i].fn();
}
