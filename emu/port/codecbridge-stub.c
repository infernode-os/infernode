/*
 * codecbridge — hosts with no media hardware the emulator knows.
 * #Ψ is there; a conversation's ctl refuses encode and decode, saying
 * so, and offers is empty.
 */

#include <stdio.h>
#include <stdlib.h>
#include "codecbridge.h"

/*
 * For tests of the device itself (its queue, its writers, its limits),
 * $INFERNODE_CODEC_FAKE set (to anything) gives a session that is no
 * codec: each frame or access unit written comes out as it went in.
 * offers stays empty, so nothing takes it for hardware.
 */
typedef struct Fake Fake;
struct Fake
{
	Codecout	out;
	void	*arg;
};

void*
codecbridge_open(int enc, const char *codec, int w, int h, int fps, int bitrate, int keyint,
	Codecout out, void *arg, char *err, int errlen)
{
	Fake *f;

	(void)enc; (void)codec; (void)w; (void)h; (void)fps; (void)bitrate; (void)keyint;
	if(getenv("INFERNODE_CODEC_FAKE") != NULL){	/* Flawfinder: ignore — only its presence is read */
		f = malloc(sizeof *f);
		if(f != NULL){
			f->out = out;
			f->arg = arg;
			return f;
		}
	}
	snprintf(err, errlen, "no media hardware on this host");
	return NULL;
}

int
codecbridge_write(void *s, const unsigned char *p, int n, char *err, int errlen)
{
	Fake *f;

	f = s;
	if(f == NULL){
		snprintf(err, errlen, "no media hardware on this host");
		return -1;
	}
	f->out(f->arg, p, n);
	return 0;
}

void
codecbridge_flush(void *s)
{
	(void)s;
}

void
codecbridge_close(void *s)
{
	free(s);
}

int
codecbridge_offers(char *buf, int n)
{
	if(n > 0)
		buf[0] = 0;
	return 0;
}
