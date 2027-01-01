#include	"u.h"
#include	"../port/lib.h"
#include	"mem.h"
#include	"dat.h"
#include	"fns.h"
#include	"../port/error.h"

#include	"interp.h"
#include	<isa.h>
#include	"mp.h"
#include	"libsec.h"
#include	"../../libinterp/keyringif.h"
#include	"../../libkeyring/keys.h"

/*
 * experimental version of signed modules
 */

enum
{
	Qdir,
	Qkey,
	Qctl,

	Maxkey = 8192,

	Skeylock = 1<<0,	/* Skeyset.flags: no more keys, for good, but those allowed before */

	Algsha384mldsa87 = 3	/* 2 was SHA1/RSA */
};

static Dirtab signdir[] =
{
	".",		{Qdir, 0, QTDIR},	0,	DMDIR|0555,
	"signerkey",	{Qkey},	0,			0644,
	"signerctl",	{Qctl},	0,			0600,
};

typedef struct Get Get;
struct Get {
	uchar*	p;
	uchar*	ep;
};

#define	G32(b)	((b[0]<<24)|(b[1]<<16)|(b[2]<<8)|b[3])

static	int	vc(Get*);
static	int	vs(void*, int, Get*, int);
static Signerkey* findsignerkey(Skeyset*, char*, int, char*);
extern vlong		osusectime(void);
extern int		enc64(char*, int, uchar*, int);	/* lib9 */

/*
 * alg[1] issued[4] expires[4] footprint[2] signer[n] sig[m]
 *
 * What is signed, as Keyring->sign and factotum's sign protocol sign it, is
 * the text "dis sha384 <hash>", the hash of the rest of the file in
 * hexadecimal, then "signer expires".  The text says what the signature is
 * for: a key that signs other things (an auditfs(4) log) signs no module by
 * it.  Factotum gives all it signs the expiry 1, so that none is a
 * certificate for logging in with; here 1 is no expiry, as 0 is.
 * Issued and footprint are not covered, so they are 0.
 */
int
verifysigner(uchar *sign, int len, uchar *data, ulong ndata)
{
	Get sig;
	ulong expires, now;
	int r, n, i;
	uchar buf[128], digest[SHA384dlen];
	char *b64, text[16+2*SHA384dlen];
	void *s;
	DigestState *ds;
	SigAlgVec *sa;
	Signerkey *key;
	Skeyset *sigs;

	sigs = up->env->sigs;
	if(sigs == nil || sigs->nkey == 0)
		return 1;	/* not enforcing signed modules */
	sig.p = sign;
	sig.ep = sign+len;
	if(vc(&sig) != Algsha384mldsa87)
		return 0;
	sa = findsigalg("mldsa87");
	if(sa == nil)
		return 0;
	if(vs(buf, sizeof(buf), &sig, 4) < 0 || G32(buf) != 0)
		return 0;
	if(vs(buf, sizeof(buf), &sig, 4) < 0)
		return 0;
	now = osusectime()/1000000;
	expires = G32(buf);
	if(expires > 1 && now >= expires)
		return 0;
	if(vc(&sig) != 0 || vc(&sig) != 0)
		return 0;
	if((n = vs(buf, sizeof(buf)-NUMSIZE-1, &sig, -1)) < 0)	/* owner */
		return 0;
	buf[n] = 0;
	if(strlen((char*)buf) != n)
		return 0;
	i = sig.ep - sig.p;
	if(i != MLDSA87_SIGLEN)
		return 0;
	b64 = malloc(2*i);
	if(b64 == nil)
		return 0;
	enc64(b64, 2*i, sig.p, i);
	s = (*sa->str2sig)(b64, nil);
	free(b64);
	if(s == nil)
		return 0;
	sha384(data, ndata, digest, nil);
	i = snprint(text, sizeof(text), "dis sha384 ");
	for(r = 0; r < SHA384dlen; r++)
		i += snprint(text+i, sizeof(text)-i, "%.2ux", digest[r]);
	ds = sha384((uchar*)text, i, nil, nil);
	if(ds == nil){
		(*sa->sigfree)(s);
		return 0;
	}
	i = snprint((char*)buf+n+1, sizeof(buf)-n-1, " %d", (int)expires);
	sha384(buf, n, nil, ds);
	sha384(buf+n+1, i, digest, ds);
	r = 0;
	qlock(&sigs->l);
	key = findsignerkey(sigs, sa->name, 0, (char*)buf);
	if(key != nil)
		r = (*sa->verifyb)(digest, SHA384dlen, s, key->pk) == 1;
	qunlock(&sigs->l);
	(*sa->sigfree)(s);
	return r;
}

int
mustbesigned(char *path, uchar *code, ulong length, Dir *dir)
{
	USED(code); USED(length);
if(0)print("load %s: %d %C\n", path, up->env->sigs!=nil, dir==nil?'?':dir->type);
	/* allow only signed modules and those in #/; already loaded modules are reloaded from cache */
	return up->env->sigs != nil && up->env->sigs->nkey > 0 && (dir == nil || dir->type != '/');
}

static int
vc(Get *g)
{
	return g->p < g->ep? *g->p++: -1;
}

static int
vs(void *s, int lim, Get *g, int n)
{
	int nr;

	if(n < 0){
		if(g->p >= g->ep)
			return -1;
		n = *g->p++;
		lim--;
	}
	if(n > lim)
		return -1;
	nr = g->ep - g->p;
	if(n > nr)
		return -1;
	if(s != nil)
		memmove(s, g->p, n);
	g->p += n;
	return n;
}

static char*
cstring(char *str, char **strp)
{
	char *p, *s;
	int n;

	p = strchr(str, '\n');
	if(p == 0)
		p = str + strlen(str);
	n = p - str;
	s = malloc(n+1);
	if(s == nil)
		return nil;
	memmove(s, str, n);
	s[n] = 0;

	if(strp){
		if(*p)
			p++;
		*strp = p;
	}

	return s;
}

static SigAlgVec*
cstrtoalg(char *str, char **strp)
{
	int n;
	char *p, name[KNAMELEN];

	p = strchr(str, '\n');
	if(p == 0){
		p = str + strlen(str);
		if(strp)
			*strp = p;
	} else {
		if(strp)
			*strp = p+1;
	}

	n = p - str;
	if(n >= sizeof(name))
		return nil;
	strncpy(name, str, n);
	name[n] = 0;
	return findsigalg(name);
}

static Signerkey*
strtopk(char *buf)
{
	SigAlgVec *sa;
	char *p;
	Signerkey *key;

	key = malloc(sizeof(*key));
	if(key == nil)
		return nil;
	key->r.ref = 1;
	sa = cstrtoalg(buf, &p);
	if(sa == nil){
		free(key);
		return nil;
	}
	key->alg = sa;
	key->pkfree = sa->pkfree;
	key->owner = cstring(p, &p);
	if(key->owner == nil){
		free(key);
		return nil;
	}
	key->pk = (*sa->str2pk)(p, &p);
	if(key->pk == nil){
		free(key->owner);
		free(key);
		return nil;
	}
	return key;
}

static Signerkey*
findsignerkey(Skeyset *sigs, char *alg, int footprint, char *owner)
{
	int i;
	Signerkey *key;

	for(i=0; i<sigs->nkey; i++){
		key = sigs->keys[i];
		if(key->footprint == footprint &&
		   strcmp(alg, ((SigAlgVec*)key->alg)->name) == 0 &&
		   strcmp(key->owner, owner) == 0)
			return key;
	}
	return nil;
}

static Chan*
signattach(char *spec)
{
	return devattach(0x03A3, spec);	 /* L'Σ' */
}

static Walkqid*
signwalk(Chan *c, Chan *nc, char **name, int nname)
{
	return devwalk(c, nc, name, nname, signdir, nelem(signdir), devgen);
}

static int
signstat(Chan *c, uchar *db, int n)
{
	return devstat(c, db, n, signdir, nelem(signdir), devgen);
}

static Skeyset*
newsigs(void)
{
	Skeyset *sigs;

	sigs = mallocz(sizeof(*sigs), 1);
	if(sigs == nil)
		error(Enomem);
	sigs->r.ref = 1;
	return sigs;
}

static Chan*
signopen(Chan *c, int omode)
{
	if(c->qid.type & QTDIR) {
		if(omode != OREAD)
			error(Eisdir);
		c->mode = openmode(omode);
		c->flag |= COPEN;
		c->offset = 0;
		return c;
	}

	switch((ulong)c->qid.path){
	case Qctl:
		if(!iseve())
			error(Eperm);
		break;

	case Qkey:
		if(omode != OREAD && !iseve())
			error(Eperm);
		/*
		 * A set with no key yet restricts nothing.  It is made when
		 * the file is opened, so that what the first program of the
		 * system opens is the set of all that it starts, whichever
		 * of them writes the keys.
		 */
		if(omode != OREAD && up->env->sigs == nil)
			up->env->sigs = newsigs();
		break;
	}

	c->mode = openmode(omode);
	c->flag |= COPEN;
	c->offset = 0;
	return c;
}

static void
signclose(Chan *c)
{
	USED(c);
}

static long
signread(Chan *c, void *va, long n, vlong offset)
{
	char *buf, *p;
	SigAlgVec *sa;
	Skeyset *sigs;
	Signerkey *key;
	int i;

	if(c->qid.type & QTDIR)
		return devdirread(c, va, n, signdir, nelem(signdir), devgen);
	sigs = up->env->sigs;
	if(sigs == nil)
		return 0;
	switch((ulong)c->qid.path){
	case Qkey:
		buf = smalloc(Maxkey);
		if(waserror()){
			free(buf);
			nexterror();
		}
		qlock(&sigs->l);
		if(waserror()){
			qunlock(&sigs->l);
			nexterror();
		}
		p = buf;
		for(i=0; i<sigs->nkey; i++){
			key = sigs->keys[i];
			sa = key->alg;
			p = seprint(p, buf+Maxkey, "owner=%s alg=%s footprint=%ud expires=%lud\n",
				key->owner, sa->name, key->footprint, key->expires);
		}
		poperror();
		qunlock(&sigs->l);
		n = readstr(offset, va, n, buf);
		poperror();
		free(buf);
		return n;

	case Qctl:
		return readnum(offset, va, n, sigs->nkey, NUMSIZE);
	}
	return 0;
}

static int
hexdigit(int c)
{
	if(c >= '0' && c <= '9')
		return c-'0';
	if(c >= 'a' && c <= 'f')
		return c-'a'+10;
	return -1;
}

static long
signwrite(Chan *c, void *va, long n, vlong offset)
{
	char *buf;
	Skeyset *sigs;
	Signerkey *okey, *key;
	uchar digest[SHA384dlen];
	int i, n1;

	if(c->qid.type & QTDIR)
		error(Eisdir);
	USED(offset);
	switch((ulong)c->qid.path){
	case Qkey:
		if(n >= Maxkey)
			error(Etoobig);
		buf = smalloc(Maxkey);
		if(waserror()){
			free(buf);
			nexterror();
		}
		memmove(buf, va, n);
		buf[n] = 0;

		key = strtopk(buf);
		if(key == nil)
			error("bad key syntax");
		sha384((uchar*)buf, n, digest, nil);
		poperror();
		free(buf);

		if(waserror()){
			freeskey(key);
			nexterror();
		}
		sigs = up->env->sigs;
		if(sigs == nil)		/* opened by another, with a set of its own */
			sigs = up->env->sigs = newsigs();
		qlock(&sigs->l);
		if(waserror()){
			qunlock(&sigs->l);
			nexterror();
		}
		if(sigs->flags & Skeylock){
			/* one allowed before, and never in the place of another */
			for(i=0; i<sigs->nallow; i++)
				if(memcmp(sigs->allow[i], digest, SHA384dlen) == 0)
					break;
			if(i >= sigs->nallow)
				error(Eperm);
			for(i=0; i<sigs->nkey; i++)
				if(strcmp(sigs->keys[i]->owner, key->owner) == 0)
					error(Eperm);
		}
		for(i=0; i<sigs->nkey; i++){
			okey = sigs->keys[i];
			if(strcmp(okey->owner, key->owner) == 0){
				/* replace existing key */
				sigs->keys[i] = key;
				freeskey(okey);
				break;
			}
		}
		if(i >= sigs->nkey){
			if(sigs->nkey >= nelem(sigs->keys))
				error("too many keys");
			sigs->keys[sigs->nkey++] = key;
		}
		poperror();
		qunlock(&sigs->l);
		poperror();	/* key */

		return n;
	case Qctl:
		if(n > 0 && ((char*)va)[n-1] == '\n')
			n--;
		/* lock, or allow and the SHA-384 of a key's text in hexadecimal */
		if(n == 6+2*SHA384dlen && memcmp(va, "allow ", 6) == 0){
			for(i=0; i<2*SHA384dlen; i++){
				n1 = hexdigit(((uchar*)va)[6+i]);
				if(n1 < 0)
					error(Ebadctl);
				if(i & 1)
					digest[i/2] |= n1;
				else
					digest[i/2] = n1<<4;
			}
		}else if(n != 4 || memcmp(va, "lock", 4) != 0)
			error(Ebadctl);
		sigs = up->env->sigs;
		if(sigs == nil || sigs->nkey == 0)
			error("no keys");
		qlock(&sigs->l);
		if(waserror()){
			qunlock(&sigs->l);
			nexterror();
		}
		if(n == 4)
			sigs->flags |= Skeylock;
		else{
			if(sigs->flags & Skeylock)
				error(Eperm);
			if(sigs->nallow >= nelem(sigs->allow))
				error("too many keys");
			memmove(sigs->allow[sigs->nallow++], digest, SHA384dlen);
		}
		poperror();
		qunlock(&sigs->l);
		return n;
	}
	return 0;
}

Dev signdevtab = {
	0x03A3,	/* U+03A3, capital sigma */
	"sign",

	devreset,
	devinit,
	devshutdown,
	signattach,
	signwalk,
	signstat,
	signopen,
	devcreate,
	signclose,
	signread,
	devbread,
	signwrite,
	devbwrite,
	devremove,
	devwstat,
};
