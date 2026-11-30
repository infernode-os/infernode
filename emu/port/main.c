#include	"dat.h"
#include	"fns.h"
#include	"error.h"
#include	"interp.h"
#include	"kernel.h"
#include	"draw.h"
#include	"version.h"

int		rebootargc = 0;
char**		rebootargv;
static	char	*imod = "/dis/emuinit.dis";
extern	char*	hosttype;
char*	tkfont;	/* for libtk/utils.c */
int	tkstylus;	/* libinterp/tk.c */
extern	int	mflag;
extern	int	SECURE;		/* devprog.c: refuse dbgctl and heap */
	int	dflag = 0;
	int vflag;
	int	vflag;
	Procs	procs;
	char	*eve;
	int	Xsize	= 1600;
	int	Ysize	= 1024;
	int	sflag;
	int	qflag;
	int	xtblbit;
	ulong	displaychan;
char *cputype;

/*
 * The root, from -r, $INFERNO or $ROOT. Cut short to fit, it would
 * name some other directory, or none, and fail far from here.
 */
static void
setroot(char *p)
{
	int n;

	n = strlen(p);
	if(n >= sizeof(rootdir)){
		fprint(2, "emu: root path is %d bytes, more than %d: %s\n",
			n, (int)sizeof(rootdir)-1, p);
		exits("root");
	}
	strecpy(rootdir, rootdir+sizeof(rootdir), p);	/* bounded, though n fits */
}

static void
usage(void)
{
	fprint(2, "Usage: emu [options...] [file.dis [args...]]\n"
		"\t-gXxY\n"
		"\t-c[0-9]\n"
		"\t-d file.dis\n"
		"\t-s\n"
		"\t-v\n"
		"\t-p<poolname>=maxsize\n"
		"\t-f<fontpath>\n"
		"\t-r<rootpath>\n"
		"\t-7\n"
		"\t-B\n"
		"\t-L\n"
		"\t-D\n"
		"\t-C<channel string>\n"
		"\t-S\n");

	exits("usage");
}

static void
envusage(void)
{
	fprint(2, "emu: bad option in EMU environment variable (%s)\n", getenv("EMU"));
	usage();
}

static int
isnum(char *p)
{
	if (*p == 0) return 0;
	while (*p) {
		if (*p < '0' || *p > '9') return 0;
		p++;
	}
	return 1;
}

static int
geom(char *val)
{
	char *p;
	int x, y;
	if (val == nil || (*val < '0' || *val > '9'))
		return 0;
	x = strtoul(val, &p, 0);
	if(x >= 64) 
		Xsize = x;
	if (*p++ != 'x' || !isnum(p))
		return 0;
	y = strtoul(p, &p, 0);
	if(y >= 48)
		Ysize = y;
	if (*p != '\0') return 0;
	return 1;
}

static void
poolopt(char *str)
{
	char *var;
	int n;
	ulong x;

	var = str;
	while(*str && *str != '=')
		str++;
	if(*str != '=' || str[1] == '\0')
		usage();
	*str++ = '\0';
	n = strlen(str);
	x = strtoul(str, nil, 10);
	switch(str[n - 1]){
	case 'k':
	case 'K':
		x *= 1024;
		break;
	case 'm':
	case 'M':
		x *= 1024*1024;
		break;
	case 'g':
	case 'G':
		x *= 1024*1024*1024;
		break;
	}
	if(poolsetsize(var, x) == 0)
		usage();
}

static void
option(int argc, char *argv[], void (*badusage)(void))
{
	char *cp;

	ARGBEGIN {
	default:
		badusage();
	case 'g':		/* Window geometry */
		if (geom(EARGF(badusage())) == 0)
			badusage();
		break;
	case 'b':		/* jit array bounds checking (obsolete, now on by default) */
		break;
	case 'B':		/* suppress jit array bounds checks */
		bflag = 0;
		break;
	case 'c':		/* Compile on the fly */
		cp = EARGF(badusage());
		if (!isnum(cp))
			badusage();
		cflag = atoi(cp);
		if(cflag < 0|| cflag > 9)
			usage();
		break;
	case 'I':	/* run with cons */
		dflag = 1;
		break;
	case 'd':		/* run as a daemon */
		dflag++;
		imod = EARGF(badusage());
		break;
	case 's':		/* No trap handling */
		sflag++;
		break;
	case 'm':		/* gc mark and sweep */
		cp = EARGF(badusage());
		if (!isnum(cp))
			badusage();
		mflag = atoi(cp);
		if(mflag < 0|| mflag > 9)
			usage();
		break;
	case 'p':		/* pool option */
		poolopt(EARGF(badusage()));
		break;
	case 'f':		/* Set font path */
		tkfont = EARGF(badusage());
		break;
	case 'r':		/* Set inferno root */
		setroot(EARGF(badusage()));
		break;
	case '7':		/* use 7 bit colormap in X */
		xtblbit = 1;
		break;
	case 'G':		/* allow global access to file system (obsolete) */
		break;
	case	'C':		/* channel specification for display */
		cp = EARGF(badusage());
		displaychan = strtochan(cp);
		if(displaychan == 0){
			fprint(2, "emu: invalid channel specifier (-C): %q\n", cp);
			exits("usage");
		}
		break;
	case 'L':		/* link modules by their type digests only */
		strictlink = 1;
		break;
	case 'D':		/* allow debugging: prog(3)'s dbgctl and heap */
		SECURE = 0;
		break;
	case 'S':
		tkstylus = 1;
		break;
	case 'v':
		vflag = 1;	/* print startup messages */
		break;
	} ARGEND
}

static void
savestartup(int argc, char *argv[])
{
	int i;

	rebootargc = argc;
	rebootargv = malloc((argc+1)*sizeof(char*));
	if(rebootargv == nil)
		panic("can't save startup args");
	for(i = 0; i < argc; i++) {
		rebootargv[i] = strdup(argv[i]);
		if(rebootargv[i] == nil)
			panic("can't save startup args");
	}
	rebootargv[i] = nil;
}

void
putenvq(char *name, char *val, int conf)
{
	val = smprint("%q", val);
	ksetenv(name, val, conf);
	free(val);
}

void
putenvqv(char *name, char **v, int n, int conf)
{
	Fmt f;
	int i;
	char *val;

	fmtstrinit(&f);
	for(i=0; i<n; i++)
		fmtprint(&f, "%s%q", i?" ":"", v[i]);
	val = fmtstrflush(&f);
	ksetenv(name, val, conf);
	free(val);
}

/*
 * emu_run — the body of main(), extracted as a callable entry point.
 *
 * This is the function the JNI bridge in android-app/.../jni-emu.c
 * delegates to. The standalone `o.emu` executable (used via
 * `adb shell /data/local/tmp/o.emu` and on Linux/macOS) calls it
 * directly from main() below.
 *
 * Returns an int for JNI compatibility, but in practice never returns
 * in headless mode — libinit() does not return (worker threads take
 * over and the original thread sleeps). On the GUI_SDL3 path it can
 * unwind through sdl3_mainloop only on shutdown.
 *
 * Single-instance constraint: emu's globals (rootdir, eve, libinit
 * state, etc.) are process-scoped, so emu_run must not be called more
 * than once per process. The Android APK enforces this by holding the
 * lone io.infernode.Emu object — its run() native method is a class
 * member and naturally serialises caller threads.
 */
int
emu_run(int argc, char *argv[])
{
	char *opt, *p;
	char *enva[20];
	int envc;

	quotefmtinstall();
	savestartup(argc, argv);
	/* set default root now, so either $EMU or -r can override it later */
	if((p = getenv("INFERNO")) != nil || (p = getenv("ROOT")) != nil)
		setroot(p);
	opt = getenv("EMU");
	if(opt != nil && *opt != '\0') {
		enva[0] = "emu";
		/*
		 * as many as enva has room for after "emu" and before the
		 * nil: it was sizeof(enva), its bytes, so a nineteenth
		 * word put the nil past the array and a twentieth a pointer
		 */
		envc = tokenize(opt, &enva[1], nelem(enva)-2) + 1;
		enva[envc] = 0;
		option(envc, enva, envusage);
	}
	option(argc, argv, usage);
	eve = strdup("inferno");

	opt = "interp";
	if(cflag)
		opt = "compile";

	if(vflag)
		print("Inferno %s main (pid=%d) %s\n", VERSION, getpid(), opt);

#ifdef GUI_SDL3
	/* Pre-initialize SDL3 on main thread (macOS Cocoa requirement) */
	extern int sdl3_preinit(void);
	sdl3_preinit();
#endif

	libinit(imod);

#ifdef GUI_SDL3
	/* SDL3: Main thread must run event loop for Cocoa/NSWindow */
	/* libinit() returned (emuinit on worker thread), so we run SDL loop here */
	extern void sdl3_mainloop(void);
	sdl3_mainloop();  /* NEVER RETURNS */
#endif
	/* Headless: libinit never returns, so we never get here */
	return 0;
}

/*
 * EMU_NO_MAIN: a libemu build (the iOS app target) provides its own
 * entry point — UIApplicationMain on the main thread — and calls
 * emu_run() from a worker thread. Compile out emu's main() there so it
 * doesn't collide with the app's. Inert for every normal build.
 */
#ifndef EMU_NO_MAIN
void
main(int argc, char *argv[])
{
	emu_run(argc, argv);
}
#endif

void
emuinit(void *imod)
{
	Osenv *e;
	char *wdir;

	e = up->env;
	e->pgrp = newpgrp();
	e->fgrp = newfgrp(nil);
	e->egrp = newegrp();
	e->errstr = e->errbuf0;
	e->syserrstr = e->errbuf1;
	e->user = strdup("");

	links();
	chandevinit();

	if(waserror())
		panic("setting root and dot");

	e->pgrp->slash = namec("#/", Atodir, 0, 0);
	cnameclose(e->pgrp->slash->name);
	e->pgrp->slash->name = newcname("/");
	e->pgrp->dot = cclone(e->pgrp->slash);
	poperror();

	strcpy(up->text, "main");

	if(kopen("#c/cons", OREAD) != 0)
		fprint(2, "failed to make fd0 from #c/cons: %r\n");
	kopen("#c/cons", OWRITE);
	kopen("#c/cons", OWRITE);

	/*
	 * the setid cannot precede the bind of #U. Without the root,
	 * nothing after this can be loaded, and the failure would only
	 * show as /dis/emuinit.dis missing: say what is wrong with it.
	 */
	if(kbind("#U", "/", MAFTER|MCREATE) < 0)
		panic("cannot use root %s: %s", rootdir, up->env->errstr);
	setid(eve, 0);
	kbind("#^", "/dev", MBEFORE);	/* snarf */
	kbind("#^", "/chan", MBEFORE);
	kbind("#m", "/dev", MBEFORE);	/* pointer */
	kbind("#z", "/dev", MBEFORE);	/* host window size: /dev/wmsize; no-op without devwmsz */
	kbind("#c", "/dev", MBEFORE);
	kbind("#A", "/dev", MBEFORE);	/* audio; no-op on hosts without devaudio */
	kbind("#p", "/prog", MREPL);
	kbind("#d", "/fd", MREPL);
	kbind("#I", "/net", MAFTER);	/* will fail on Plan 9 */

	/* BUG: we actually only need to do these on Plan 9 */
	kbind("#U/dev", "/dev", MAFTER);
	kbind("#U/net", "/net", MAFTER);
	kbind("#U/net.alt", "/net.alt", MAFTER);

	if(cputype != nil)
		ksetenv("cputype", cputype, 1);
	{
		/* CNSA 2.0 policy: reflect the host CNSAMODE into Inferno
		 * /env/cnsamode for the Limbo programs that read it there.  It
		 * is one mode: the native handshake (keyring.c's getenv), the
		 * authentication programs and TLS (tls(2), which asks the
		 * machine's switch, Keyring->cnsamode, as well) all follow it.
		 * CNSATLS asks for TLS's part of the mode alone. */
		char *cnsa = getenv("CNSAMODE");
		if(cnsa != nil && cnsa[0] != 0)
			ksetenv("cnsamode", cnsa, 1);
		cnsa = getenv("CNSATLS");
		if(cnsa != nil && cnsa[0] != 0)
			ksetenv("cnsatls", cnsa, 1);
		/* The servers a CNSA node may reach with TLS that is not the
		 * mode's (public servers offer no SecP384r1MLKEM1024): names
		 * and *.domains, tls(2) */
		cnsa = getenv("CNSATLSEXEMPT");	/* Flawfinder: ignore — the host user's own setting, copied by length (ksetenv) */
		if(cnsa != nil && cnsa[0] != 0)
			ksetenv("cnsatlsexempt", cnsa, 1);
	}
	putenvqv("emuargs", rebootargv, rebootargc, 1);
	putenvq("emuroot", rootdir, 1);
	ksetenv("emuhost", hosttype, 1);
	wdir = malloc(1024);
	if(wdir != nil){
		if(getwd(wdir, 1024) != nil)
			putenvq("emuwdir", wdir, 1);
		free(wdir);
	}
#ifdef _WIN32
	{
		extern void oshomeenv(void);	/* emu/Nt/os.c: $emuhomedrive, $emuhomepath */
		oshomeenv();
	}
#endif

	kproc("main", disinit, imod, KPDUPFDG|KPDUPPG|KPDUPENVG);

	for(;;)
		ospause(); 
}

void
errorf(char *fmt, ...)
{
	va_list arg;
	char buf[PRINTSIZE];

	va_start(arg, fmt);
	vseprint(buf, buf+sizeof(buf), fmt, arg);
	va_end(arg);
	error(buf);
}

void
error(char *err)
{
	if(err == nil)
		err = "unknown error";
	if(up != nil && up->env != nil && up->env->errstr != nil && err != up->env->errstr)
		kstrcpy(up->env->errstr, err, ERRMAX);
//	ossetjmp(up->estack[NERR-1]);
	nexterror();
}

void
exhausted(char *resource)
{
	char buf[64];
	int n;

	n = snprint(buf, sizeof(buf), "no free %s\n", resource);
	iprint(buf);
	buf[n-1] = 0;
	error(buf);
}

void
nexterror(void)
{
	oslongjmp(nil, up->estack[--up->nerr], 1);
}

/* for dynamic modules - functions not macros */

void*
waserr(void)
{
	up->nerr++;
	return up->estack[up->nerr-1];
}

void
poperr(void)
{
	up->nerr--;
}

char*
enverror(void)
{
	return up->env->errstr;
}

void
panic(char *fmt, ...)
{
	va_list arg;
	char buf[512];

	va_start(arg, fmt);
	vseprint(buf, buf+sizeof(buf), fmt, arg);
	va_end(arg);
	fprint(2, "panic: %s\n", buf);
	if(sflag)
		abort();

	cleanexit(1);
}

int
iprint(char *fmt, ...)
{

	int n;	
	va_list va;
	char buf[1024];

	va_start(va, fmt);
	n = vseprint(buf, buf+sizeof buf, fmt, va) - buf;
	va_end(va);

	if(write(1, buf, n)){/*nothing*/}
	return 1;
}

void
_assert(char *fmt)
{
	panic("assert failed: %s", fmt);
}

/*
 * mainly for libmp
 */
void
sysfatal(char *fmt, ...)
{
	va_list arg;
	char buf[64];

	va_start(arg, fmt);
	vsnprint(buf, sizeof(buf), fmt, arg);
	va_end(arg);
	error(buf);
}

void
oserror(void)
{
	oserrstr(up->env->errstr, ERRMAX);
	error(up->env->errstr);
}
