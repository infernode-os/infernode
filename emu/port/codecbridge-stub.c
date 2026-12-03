/*
 * codecbridge — hosts with no media hardware the emulator knows.
 * #Ψ is there; a conversation's ctl refuses encode and decode, saying
 * so, and offers is empty.
 */

#include <stdio.h>
#include "codecbridge.h"

void*
codecbridge_open(int enc, const char *codec, int w, int h, int fps, int bitrate, int keyint,
	Codecout out, void *arg, char *err, int errlen)
{
	(void)enc; (void)codec; (void)w; (void)h; (void)fps; (void)bitrate; (void)keyint; (void)out; (void)arg;
	snprintf(err, errlen, "no media hardware on this host");
	return NULL;
}

int
codecbridge_write(void *s, const unsigned char *p, int n, char *err, int errlen)
{
	(void)s; (void)p; (void)n;
	snprintf(err, errlen, "no media hardware on this host");
	return -1;
}

void
codecbridge_flush(void *s)
{
	(void)s;
}

void
codecbridge_close(void *s)
{
	(void)s;
}

int
codecbridge_offers(char *buf, int n)
{
	if(n > 0)
		buf[0] = 0;
	return 0;
}
