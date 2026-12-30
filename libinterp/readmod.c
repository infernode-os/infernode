#include "lib9.h"
#include "isa.h"
#include "interp.h"
#include "kernel.h"
#include "mp.h"
#include "libsec.h"

/* the kernel's (discall.c): parsemod under an error label */
extern	Module*	libparsemod(char*, uchar*, ulong, Dir*);

Module*
readmod(char *path, Module *m, int sync)
{
	Dir *d;
	int fd, n;
	uchar *code;
	Module *ans;
	ulong length;

	if(path[0] == '$') {
		if(m == nil)
			kwerrstr("module not built-in");
		return m;
	}

	ans = nil;
	code = nil;
	length = 0;

	if(sync)
		release();

	d = nil;
	fd = kopen(path, OREAD);
	if(fd < 0)
		goto done;

	if((d = kdirfstat(fd)) == nil)
		goto done;

	if(m != nil) {
		if(d->dev == m->dev && d->type == m->dtype &&
		   d->mtime == m->mtime &&
		   d->qid.type == m->qid.type && d->qid.path == m->qid.path && d->qid.vers == m->qid.vers) {
			ans = m;
			goto done;
		}
	}

	if(d->length < 0 || d->length >= 8*1024*1024){
		kwerrstr("implausible length");
		goto done;
	}
	length = d->length;
	code = mallocz(length, 0);
	if(code == nil)
		goto done;

	n = kread(fd, code, length);
	if(n != length) {
		free(code);
		code = nil;
	}
done:
	if(fd >= 0)
		kclose(fd);
done1:
	if(sync)
		acquire();
	if(m != nil && ans == nil)
		unload(m);
	if(code != nil) {
		/* (if it raises, code and d are freed there) */
		ans = libparsemod(path, code, length, d);
		if(ans != nil)
			sha384(code, length, ans->hash, nil);
		free(code);
	}
	free(d);
	return ans;
}
