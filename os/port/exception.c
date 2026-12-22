#include "u.h"
#include "../port/lib.h"
#include "mem.h"
#include "dat.h"
#include "fns.h"
#include "../port/error.h"
#include "interp.h"
#include "isa.h"
#include "runt.h"
#include "kernel.h"
#include "raise.h"

static int
ematch(char *pat, char *exp)
{
	int l;

	if(strcmp(pat, exp) == 0)
		return 1;

	l = strlen(pat);
	if(l == 0)
		return 0;
	if(pat[l-1] == '*') {
		if(l == 1)
			return 1;
		if(strncmp(pat, exp, l-1) == 0)
			return 1;
	}
	return 0;
}

static void
setstr(String *s, char *p)
{
	if(s == H)
		return;
	if(s->len < 0 || s->max < 4)
		return;
	kstrcpy(s->Sascii, p, s->max);	/* TO DO: we are assuming they aren't runes */
	s->len = strlen(s->Sascii);
}

static String *exstr;

void
excinit(void)
{
	exstr = newstring(ERRMAX);
	poolimmutable(D2H(exstr));
}

static String*
newestring(char *estr)
{
	String *s;

	if(waserror()){
		setstr(exstr, estr);
		D2H(exstr)->ref++;
		return exstr;
	}
	s = c2string(estr, strlen(estr));
	poperror();
	return s;
}

/*
 * "No handler here" in an exception table: load.c stores (ulong)-1 and
 * patchex() preserves it. This was 0xffffffff -- a 32-bit constant left
 * behind when ulong became 64 bits -- so the comparison below never
 * matched, an exception block whose clauses did not match and had no
 * wildcard was taken as a handler at pc -1, and the Prog was resumed
 * at (ulong)m->prog + (ulong)-1: one byte below its module's compiled
 * code. That was #635 ("misaligned PC in compiled module", four days,
 * two card pulls). emu/port/exception.c had the same bug and fixed it
 * in March 2026 (903d18c70); this file was imported from the older
 * source in August without the fix. docs/PLAN9-C-UNDER-OTHER-COMPILERS.md.
 */
#define NOPC	((ulong)-1)

#define FRTYPE(f)	((f)->t == nil ? SEXTYPE(f)->reg.TR : (f)->t)

/*
 * clear up an uncalled frame
 */
static void
freeframe(uchar *fp, int setsp)
{
	Frame *f;

	f = (Frame*)fp;
	if(f->t == nil)
		unextend(f);
	else if(f->t->np)
		freeptrs(f, f->t);
	if(setsp)
		R.SP = fp;
}

/*
 * "faulttrace" on the boot command line, as emu's -E: a program's own
 * faults (a nil dereference, an index out of range), each with its stack as it is raised, whoever catches it.  A
 * handler for "*" has the text alone, and one that says nothing hides
 * the fault altogether; by the time a fuzzer or a person looks, the
 * frames have gone.  The stack is as /prog/n/stack has it.  Each place
 * is told Faulttimes times.
 */
extern int	progstack(REG*, int, char*, int, long);	/* devprog.c */

enum
{
	Faultsites	= 512,
	Faulttimes	= 3,
};

/* asked once: the command line is in hand long before any program runs */
static int
faulttrace(void)
{
	static int known, on;
	char *p, *q;

	if(known)
		return on;
	p = boardcmdline();
	for(; p != nil && *p != 0; p = q){
		while(*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n')
			p++;
		for(q = p; *q != 0 && *q != ' ' && *q != '\t' && *q != '\r' && *q != '\n'; q++)
			;
		if(q - p == 10 && memcmp(p, "faulttrace", 10) == 0)
			on = 1;
	}
	known = 1;
	return on;
}

static void
tellfault(Prog *p, char *estr)
{
	static char *faults[] = {
		exNilref, exBounds, exNegsize, exZdiv, exRange, exCrange, exInval,
		exItype, exTcheck, exType, exOp, exMathia, exModule, nil
	};
	static struct {
		uchar	*top;
		uchar	*caller;
		int	n;
	} site[Faultsites];
	static char buf[8*1024];
	static Lock lk;	/* (each Dis VM raises its own) */
	int i, n;
	char *l, *q;
	uchar *lr;

	for(i = 0; faults[i] != nil; i++)
		if(strcmp(faults[i], estr) == 0)
			break;
	if(faults[i] == nil)
		return;
	if(!canlock(&lk))
		return;
	lr = nil;
	if(R.FP != nil)
		lr = (uchar*)((Frame*)R.FP)->lr;
	for(i = 0; i < Faultsites && site[i].n != 0; i++)
		if(site[i].top == (uchar*)R.PC && site[i].caller == lr)
			break;
	if(i == Faultsites || site[i].n == Faulttimes){
		unlock(&lk);
		return;
	}
	site[i].top = (uchar*)R.PC;
	site[i].caller = lr;
	site[i].n++;
	n = progstack(&R, Prelease, buf, sizeof(buf), 0);
	/* a line at a time: print's own buffer is shorter than a deep stack */
	print("fault: %d %s\n", p->pid, estr);
	for(l = buf; l < buf+n; l = q+1){
		for(q = l; q < buf+n && *q != '\n'; q++)
			;
		print("%.*s\n", (int)(q-l), l);
	}
	print("fault: end\n");
	unlock(&lk);
}

int
handler(char *estr)
{
	Prog *p;
	Modlink *m, *mr;
	int str, ne;
	ulong pc, newpc;
	long eoff;
	uchar *fp, **eadr;
	Frame *f;
	Type *t, *zt;
	Handler *h;
	Except *e;
	void *v;

	p = currun();
	if(*estr == 0 || p == nil)
		return 0;
	if(faulttrace())
		tellfault(p, estr);
	str = p->exval == H || D2H(p->exval)->t == &Tstring;
	m = R.M;
	if(m->compiled)
		pc = (ulong)R.PC-(ulong)m->prog;
	else
		pc = R.PC-m->prog;
	pc--;
	fp = R.FP;
	while(fp != nil){		/* look for a handler */
		if((h = m->m->htab) != nil){
			for( ; h->etab != nil; h++){
				if(pc < h->pc1 || pc >= h->pc2)
					continue;
				eoff = h->eoff;
				zt = h->t;
				for(e = h->etab, ne = h->ne; e->s != nil; e++, ne--){
					if(ematch(e->s, estr) && (str && ne <= 0 || !str && ne > 0)){
						newpc = e->pc;
						if(newpc != NOPC)
							goto found;
					}
				}
				newpc = e->pc;
				if(newpc != NOPC)
					goto found;
			}
		}
		if(!str && fp != R.FP){		/* becomes a string exception in immediate caller */
			v = p->exval;
			p->exval = *(String**)v;
			D2H(p->exval)->ref++;
			destroy(v);
			str = 1;
			continue;
		}
		f = (Frame*)fp;
		if(f->mr != nil)
			m = f->mr;
		if(m->compiled)
			pc = (ulong)f->lr-(ulong)m->prog;
		else
			pc = f->lr-m->prog;
		pc--;
		fp = f->fp;
	}
	destroy(p->exval);
	p->exval = H;
	return 0;
found:
	{
		int n;
		char name[3*KNAMELEN], *nex;

		pc = modstatus(&R, name, sizeof(name));
		/*
		 * 20 digits: a pc is a ulong, and in a compiled module an
		 * address. Room was left for 10, as a 32-bit one has, and
		 * the end of the exception's text was cut off to make up
		 * (/prog/n/exception gave "plain " for "plain text").
		 * And a failed realloc does not lose the old text's block.
		 */
		n = 20+1+strlen(name)+1+strlen(estr)+1;
		nex = realloc(p->exstr, n);
		if(nex != nil){
			p->exstr = nex;
			snprint(p->exstr, n, "%lud %s %s", pc, name, estr);
		}
	}

	/*
	 * there may be an uncalled frame at the top of the stack
	 */
	f = (Frame*)R.FP;
	t = FRTYPE(f);
	if(R.FP < R.EX || R.FP >= R.TS)
		freeframe(R.EX+OA(Stkext, reg.tos.fr), 0);
	else if(R.FP+t->size < R.SP)
		freeframe(R.FP+t->size, 1);

	m = R.M;
	while(R.FP != fp){
		f = (Frame*)R.FP;
		R.PC = f->lr;
		R.FP = f->fp;
		R.SP = (uchar*)f;
		mr = f->mr;
		if(f->t == nil)
			unextend(f);
		else if(f->t->np)
			freeptrs(f, f->t);
		if(mr != nil){
			m = mr;
			destroy(R.M);
			R.M = m;
			R.MP = m->MP;
		}
	}
	if(zt != nil){
		freeptrs(fp, zt);
		initmem(zt, fp);
	}
	eadr = (uchar**)(fp+eoff);
	destroy(*eadr);
	*eadr = H;
	if(p->exval == H)
		*eadr = (uchar*)newestring(estr);	/* might fail */
	else{
		D2H(p->exval)->ref++;
		*eadr = p->exval;
	}
	if(m->compiled)
		R.PC = (Inst*)((ulong)m->prog+newpc);
	else
		R.PC = m->prog+newpc;
	memmove(&p->reg, &R, sizeof(R));
	/*
	 * Unless it is a kill that came while the frames were freed.
	 * Freeing a file descriptor lets the VM go to close it, and a
	 * Prog killed then is only marked, to be raised when it next
	 * runs: this cleared the mark, and the Prog went on in its
	 * handler with its killer told it had gone (a block that opens a
	 * file and raises, in thirty Progs at once: 130 outlived their
	 * killgrp in ten tries).
	 */
	if((p->flags & Pkilled) == 0)
		p->kill = nil;
	destroy(p->exval);
	p->exval = H;
	return 1;
}
