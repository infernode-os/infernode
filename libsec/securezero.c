/*
 * Secure memory clearing — guaranteed not to be optimized away.
 *
 * Uses platform-specific primitives where available,
 * falls back to a volatile function pointer trick.
 */
#include "os.h"
#include <libsec.h>

#if defined(__linux__) && !defined(__BIONIC__)
/* Linux glibc/musl provide explicit_bzero */
extern void explicit_bzero(void *, size_t);
void
secureZero(void *p, ulong n)
{
	explicit_bzero(p, n);
}
#else
/* Volatile function pointer prevents dead-store elimination.
 * Used on macOS, Bionic (explicit_bzero only landed at Android
 * API 27 and Termux's clang targets a lower minSdk), and other
 * platforms without a reliable explicit_bzero. */
static void
securezero_fallback(void *p, ulong n)
{
	volatile uchar *vp = (volatile uchar *)p;
	while(n--)
		*vp++ = 0;
}

static void (*volatile securezero_fn)(void *, ulong) = securezero_fallback;

void
secureZero(void *p, ulong n)
{
	securezero_fn(p, n);
}
#endif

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
 * The clearing function has one frame, of the most that is ever asked
 * for, and clears the n bytes of it nearest its caller: stacks grow down
 * on every machine this runs on.  (A frame for each 512 bytes left the
 * few bytes of padding between the frames as they were.)  It is called
 * through a volatile pointer so that it is not inlined, when its array
 * would be in the caller's frame, beside what is to be cleared and not
 * over it.  The stores are volatile words, which a compiler keeps, and
 * not secureZero's, which where there is no explicit_bzero is a byte at
 * a time.  What a processor's registers hold is beyond this, as it is
 * beyond C.
 */
enum { Maxclear = 6144 };

static void
stackclear(ulong n)
{
	volatile u64int buf[Maxclear/8];
	ulong i, w;

	w = (n + 7)/8;
	if(w > nelem(buf))
		w = nelem(buf);
	for(i = nelem(buf) - w; i < nelem(buf); i++)
		buf[i] = 0;
}

static void (*volatile stackclear_fn)(ulong) = stackclear;

void
secureStackClear(ulong n)
{
	stackclear_fn(n);
}
