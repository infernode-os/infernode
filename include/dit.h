/*
 * Data-independent timing while secrets are worked on.
 *
 * libsec's and libmp's arithmetic on secrets has no branch and no address
 * that depends on them, which is as far as C can go.  An ARMv8.4 core may
 * still take longer over some operands than others, or act on what a load
 * brought, unless PSTATE.DIT is set (Arm ARM, FEAT_DIT): with it the time
 * of the instructions the architecture lists does not depend on their
 * data.  Apple's cores (M1, A14 and later) and Arm's newer ones have it;
 * the Raspberry Pis' and the Jetson Orin's have not, and there this does
 * nothing.
 *
 * It costs: compiled Limbo runs a third slower under it on an M4.  So it
 * is on only inside the functions that begin with
 *
 *	DITON;
 *
 * which sets it for the calling thread, if it is not set already, and
 * puts it back however the function returns.  20 ns; called with it set,
 * the reading of a register.  The bit is the thread's own, kept by the
 * host across system calls and signals.
 *
 * In a native kernel a process may go on on another core half way through,
 * so there each core sets it at start (ditcore) and it stays.
 *
 * x86-64 has the same thing, DOITM, in a register only the host's kernel
 * can write.
 */
#ifndef _DIT_H_
#define _DIT_H_

#if defined(__aarch64__) && (defined(__GNUC__) || defined(__clang__))

/* the register is DIT; by its number, so that no compiler flag is needed */
#define DITBIT		(1ULL<<24)
#define DITGET(v)	__asm__ volatile("mrs %0, s3_3_c4_c2_5" : "=r"(v))
#define DITSET(v)	__asm__ volatile("msr s3_3_c4_c2_5, %0" : : "r"((unsigned long long)(v)) : "memory")
#define DITSYNC()	__asm__ volatile("dsb nsh\n\tisb" : : : "memory")	/* what follows is after it */

#if defined(INFERNO_NATIVE)

static inline int
ditcore(void)
{
	unsigned long long pfr0;

	__asm__ volatile("mrs %0, id_aa64pfr0_el1" : "=r"(pfr0));
	if(((pfr0 >> 48) & 0xf) == 0)
		return 0;
	DITSET(DITBIT);
	DITSYNC();
	return 1;
}
#define DITON	((void)0)

#else

#if defined(__APPLE__)
extern int sysctlbyname(const char*, void*, unsigned long*, void*, unsigned long);
#elif defined(__linux__)
extern unsigned long getauxval(unsigned long);
#endif

static inline int
dithas(void)
{
	static int has = -1;	/* asked once a file; two threads asking at once get one answer */
	int h;

	h = has;
	if(h < 0){
		h = 0;
#if defined(__APPLE__)
		{
			int v = 0;
			unsigned long n = sizeof(v);

			if(sysctlbyname("hw.optional.arm.FEAT_DIT", &v, &n, 0, 0) == 0)
				h = v != 0;
		}
#elif defined(__linux__)
		h = (getauxval(16) >> 24) & 1;	/* AT_HWCAP, HWCAP_DIT */
#endif
		has = h;
	}
	return h;
}

/* 1 if it was set here, so is to be cleared here */
static inline int
ditenter(void)
{
	unsigned long long v;

	if(!dithas())
		return 0;
	DITGET(v);
	if(v & DITBIT)
		return 0;
	DITSET(DITBIT);
	DITSYNC();
	return 1;
}

static inline void
ditleave(int *set)
{
	if(*set)
		DITSET(0);
}
#define DITON	int _dit __attribute__((cleanup(ditleave), unused)) = ditenter()

#endif

#else
#define DITON	((void)0)
#endif

#endif
