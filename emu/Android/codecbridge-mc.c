/*
 * codecbridge — Android: MediaCodec through the NDK (libmediandk), for
 * devcodec (#Ψ, codec(3); codecbridge.h).  C alone, no JVM.
 *
 * Encode: each I420 frame copied into an input buffer in the layout
 * the encoder asked for (NV12 or I420, at its stride and slice height),
 * queued with its time; a thread of the session's own takes the output
 * off as it comes (a hardware encoder may hold a frame or two) and
 * gives out each picture, Annex B as MediaCodec makes it, with the
 * parameter sets (MediaCodec's codec-config buffer) before every key
 * picture that does not already have them.
 *
 * Decode: each access unit queued as it is; the same thread takes the
 * frames off, in the output format MediaCodec says (NV12 or I420 at its
 * stride and crop), and gives them out as packed I420 of the size
 * asked.
 *
 * Every wait is bounded (MediaCodec's dequeues take a timeout), so a
 * kproc in codecbridge_write can always be killed between them.  malloc
 * here is the emulator's (its pools); nothing malloc'd is given to the
 * NDK to free.
 */

#include <media/NdkMediaCodec.h>
#include <media/NdkMediaFormat.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include "codecbridge.h"

enum
{
	NV12	= 21,	/* COLOR_FormatYUV420SemiPlanar */
	I420	= 19,	/* COLOR_FormatYUV420Planar */
	Flex	= 0x7F420888,	/* COLOR_FormatYUV420Flexible */
	Keyflag	= 1,	/* BUFFER_FLAG_KEY_FRAME */
	Cfgflag	= 2,	/* BUFFER_FLAG_CODEC_CONFIG */
};

typedef struct Sess Sess;
struct Sess
{
	int	enc;
	int	w, h, fps;
	Codecout	out;
	void	*arg;
	AMediaCodec	*mc;
	int	colour, stride, slice;		/* encode: the input's layout */
	int	ocolour, ostride, oslice, cropx, cropy;	/* decode: the output's */
	unsigned char	*cfg;		/* encode: the parameter sets */
	int	ncfg;
	unsigned char	*buf;
	size_t	nbuf;
	long	nin, nmade;		/* inputs queued, outputs given */
	long	frame;
	pthread_t	drainer;
	int	running;
	volatile int	stop;
	pthread_mutex_t	lk;
};

static int
grow(Sess *s, size_t need)
{
	unsigned char *b;

	if(need <= s->nbuf)
		return 0;
	b = realloc(s->buf, need);
	if(b == NULL)
		return -1;
	s->buf = b;
	s->nbuf = need;
	return 0;
}

static int
fmtint(AMediaFormat *f, const char *k, int def)
{
	int32_t v;

	if(f != NULL && AMediaFormat_getInt32(f, k, &v))
		return v;
	return def;
}

static int
hasunit(const unsigned char *p, size_t n, int type)
{
	size_t i;

	for(i = 0; i+3 < n; i++)
		if(p[i] == 0 && p[i+1] == 0 && p[i+2] == 1 && (p[i+3] & 0x1F) == type)
			return 1;
	return 0;
}

/* the decoder's output format, read when MediaCodec says it changed */
static void
outformat(Sess *s)
{
	AMediaFormat *f;
	int32_t l, t;

	f = AMediaCodec_getOutputFormat(s->mc);
	if(f == NULL)
		return;
	s->ocolour = fmtint(f, "color-format", NV12);
	s->ostride = fmtint(f, "stride", s->w);
	s->oslice = fmtint(f, "slice-height", s->h);
	if(s->ostride < s->w)
		s->ostride = s->w;
	if(s->oslice < s->h)
		s->oslice = s->h;
	s->cropx = s->cropy = 0;
	if(AMediaFormat_getInt32(f, "crop-left", &l) && AMediaFormat_getInt32(f, "crop-top", &t)){
		s->cropx = l;
		s->cropy = t;
	}
	AMediaFormat_delete(f);
}

/* a decoded frame in MediaCodec's layout given out as packed I420 */
static void
giveframe(Sess *s, const unsigned char *p, size_t n)
{
	const unsigned char *y, *u, *v, *uv;
	unsigned char *d, *du, *dv;
	int i, j, cw, ch;
	size_t ysz;

	cw = s->w/2;
	ch = s->h/2;
	ysz = (size_t)s->ostride * s->oslice;
	if(n < ysz + (size_t)s->ostride*(ch + s->cropy/2) || grow(s, (size_t)s->w*s->h + 2*(size_t)cw*ch) < 0)
		return;
	y = p + (size_t)s->cropy*s->ostride + s->cropx;
	d = s->buf;
	for(j = 0; j < s->h; j++)
		memcpy(d + (size_t)j*s->w, y + (size_t)j*s->ostride, s->w);
	du = d + (size_t)s->w*s->h;
	dv = du + (size_t)cw*ch;
	if(s->ocolour == I420){
		u = p + ysz + (size_t)(s->cropy/2)*(s->ostride/2) + s->cropx/2;
		v = p + ysz + (size_t)(s->ostride/2)*(s->oslice/2) + (size_t)(s->cropy/2)*(s->ostride/2) + s->cropx/2;
		for(j = 0; j < ch; j++){
			memcpy(du + (size_t)j*cw, u + (size_t)j*(s->ostride/2), cw);
			memcpy(dv + (size_t)j*cw, v + (size_t)j*(s->ostride/2), cw);
		}
	}else{	/* NV12, and Flexible as most give it */
		uv = p + ysz + (size_t)(s->cropy/2)*s->ostride + (s->cropx & ~1);
		for(j = 0; j < ch; j++)
			for(i = 0; i < cw; i++){
				du[(size_t)j*cw + i] = uv[(size_t)j*s->ostride + 2*i];
				dv[(size_t)j*cw + i] = uv[(size_t)j*s->ostride + 2*i + 1];
			}
	}
	s->out(s->arg, s->buf, s->w*s->h + 2*cw*ch);
}

/* an encoder's picture, the parameter sets put before a key one lacking them */
static void
givepicture(Sess *s, const unsigned char *p, size_t n, int flags)
{
	size_t o;

	if(flags & Cfgflag){
		free(s->cfg);
		s->cfg = malloc(n);
		s->ncfg = 0;
		if(s->cfg != NULL){
			memcpy(s->cfg, p, n);
			s->ncfg = n;
		}
		return;
	}
	o = 0;
	if((flags & Keyflag) && s->ncfg > 0 && !hasunit(p, n, 7))
		o = s->ncfg;
	if(grow(s, n + o) < 0)
		return;
	if(o > 0)
		memcpy(s->buf, s->cfg, o);
	memcpy(s->buf + o, p, n);
	s->out(s->arg, s->buf, (int)(n + o));
}

static void*
drain(void *a)
{
	Sess *s;
	AMediaCodecBufferInfo info;
	ssize_t i;
	size_t sz;
	uint8_t *p;

	s = a;
	while(!s->stop){
		i = AMediaCodec_dequeueOutputBuffer(s->mc, &info, 20000);
		if(i == AMEDIACODEC_INFO_OUTPUT_FORMAT_CHANGED){
			if(!s->enc)
				outformat(s);
			continue;
		}
		if(i < 0)
			continue;	/* try again later, buffers changed */
		p = AMediaCodec_getOutputBuffer(s->mc, i, &sz);
		if(p != NULL && info.size > 0 && (size_t)info.offset + info.size <= sz){
			pthread_mutex_lock(&s->lk);
			if(s->enc)
				givepicture(s, p + info.offset, info.size, info.flags);
			else
				giveframe(s, p + info.offset, info.size);
			if(!(info.flags & Cfgflag))
				s->nmade++;
			pthread_mutex_unlock(&s->lk);
		}
		AMediaCodec_releaseOutputBuffer(s->mc, i, 0);
	}
	return NULL;
}

static int
softname(AMediaCodec *mc)
{
	char *name;
	int r;

	name = NULL;
	r = 0;
	if(AMediaCodec_getName(mc, &name) == AMEDIA_OK && name != NULL){
		r = strncmp(name, "c2.android.", 11) == 0 || strncmp(name, "OMX.google.", 11) == 0;
		AMediaCodec_releaseName(mc, name);
	}
	return r;
}

static int
encopen(Sess *s, int bitrate, int keyint, char *err, int errlen)
{
	AMediaFormat *f, *in;
	media_status_t st;
	static const int colours[] = {NV12, I420};
	int i;

	s->mc = AMediaCodec_createEncoderByType("video/avc");
	if(s->mc == NULL){
		snprintf(err, errlen, "mediacodec: no H.264 encoder");
		return -1;
	}
	st = AMEDIA_ERROR_UNKNOWN;
	for(i = 0; i < 2; i++){
		f = AMediaFormat_new();
		AMediaFormat_setString(f, "mime", "video/avc");
		AMediaFormat_setInt32(f, "width", s->w);
		AMediaFormat_setInt32(f, "height", s->h);
		AMediaFormat_setInt32(f, "bitrate", bitrate);
		AMediaFormat_setInt32(f, "frame-rate", s->fps);
		AMediaFormat_setFloat(f, "i-frame-interval", (float)keyint / (float)s->fps);
		AMediaFormat_setInt32(f, "color-format", colours[i]);
		AMediaFormat_setInt32(f, "priority", 0);		/* real time */
		AMediaFormat_setInt32(f, "latency", 1);		/* a frame in, its picture out */
		AMediaFormat_setInt32(f, "prepend-sps-pps-to-idr-frames", 1);
		st = AMediaCodec_configure(s->mc, f, NULL, NULL, AMEDIACODEC_CONFIGURE_FLAG_ENCODE);
		AMediaFormat_delete(f);
		if(st == AMEDIA_OK){
			s->colour = colours[i];
			break;
		}
	}
	if(st != AMEDIA_OK){
		snprintf(err, errlen, "mediacodec: encoder refused %dx%d: %d", s->w, s->h, (int)st);
		return -1;
	}
	if((st = AMediaCodec_start(s->mc)) != AMEDIA_OK){
		snprintf(err, errlen, "mediacodec: encoder not started: %d", (int)st);
		return -1;
	}
	in = AMediaCodec_getInputFormat(s->mc);
	s->stride = fmtint(in, "stride", s->w);
	s->slice = fmtint(in, "slice-height", s->h);
	if(in != NULL)
		AMediaFormat_delete(in);
	if(s->stride < s->w)
		s->stride = s->w;
	if(s->slice < s->h)
		s->slice = s->h;
	return 0;
}

static int
decopen(Sess *s, char *err, int errlen)
{
	AMediaFormat *f;
	media_status_t st;

	s->mc = AMediaCodec_createDecoderByType("video/avc");
	if(s->mc == NULL){
		snprintf(err, errlen, "mediacodec: no H.264 decoder");
		return -1;
	}
	f = AMediaFormat_new();
	AMediaFormat_setString(f, "mime", "video/avc");
	AMediaFormat_setInt32(f, "width", s->w);
	AMediaFormat_setInt32(f, "height", s->h);
	AMediaFormat_setInt32(f, "color-format", NV12);
	AMediaFormat_setInt32(f, "low-latency", 1);
	AMediaFormat_setInt32(f, "priority", 0);
	st = AMediaCodec_configure(s->mc, f, NULL, NULL, 0);
	AMediaFormat_delete(f);
	if(st != AMEDIA_OK){
		snprintf(err, errlen, "mediacodec: decoder refused %dx%d: %d", s->w, s->h, (int)st);
		return -1;
	}
	if((st = AMediaCodec_start(s->mc)) != AMEDIA_OK){
		snprintf(err, errlen, "mediacodec: decoder not started: %d", (int)st);
		return -1;
	}
	s->ocolour = NV12;
	s->ostride = s->w;
	s->oslice = s->h;
	return 0;
}

/* an input buffer, waiting at most a second in pieces */
static ssize_t
inbuf(Sess *s)
{
	ssize_t i;
	int k;

	for(k = 0; k < 20; k++){
		i = AMediaCodec_dequeueInputBuffer(s->mc, 50000);
		if(i >= 0)
			return i;
	}
	return -1;
}

static int
encwrite(Sess *s, const unsigned char *p, char *err, int errlen)
{
	ssize_t i;
	size_t sz, need;
	uint8_t *b, *uv, *bu, *bv;
	const unsigned char *u, *v;
	int j, k, cw, ch;

	i = inbuf(s);
	if(i < 0){
		snprintf(err, errlen, "mediacodec: the encoder took no input for a second");
		return -1;
	}
	b = AMediaCodec_getInputBuffer(s->mc, i, &sz);
	cw = s->w/2;
	ch = s->h/2;
	need = (size_t)s->stride*s->slice + (size_t)s->stride*ch;
	if(b == NULL || sz < need){
		AMediaCodec_queueInputBuffer(s->mc, i, 0, 0, 0, 0);
		snprintf(err, errlen, "mediacodec: an input buffer of %zu bytes, %zu wanted", sz, need);
		return -1;
	}
	for(j = 0; j < s->h; j++)
		memcpy(b + (size_t)j*s->stride, p + (size_t)j*s->w, s->w);
	u = p + (size_t)s->w*s->h;
	v = u + (size_t)cw*ch;
	if(s->colour == I420){
		bu = b + (size_t)s->stride*s->slice;
		bv = bu + (size_t)(s->stride/2)*(s->slice/2);
		for(j = 0; j < ch; j++){
			memcpy(bu + (size_t)j*(s->stride/2), u + (size_t)j*cw, cw);
			memcpy(bv + (size_t)j*(s->stride/2), v + (size_t)j*cw, cw);
		}
	}else{
		uv = b + (size_t)s->stride*s->slice;
		for(j = 0; j < ch; j++)
			for(k = 0; k < cw; k++){
				uv[(size_t)j*s->stride + 2*k] = u[(size_t)j*cw + k];
				uv[(size_t)j*s->stride + 2*k + 1] = v[(size_t)j*cw + k];
			}
	}
	pthread_mutex_lock(&s->lk);
	s->nin++;
	pthread_mutex_unlock(&s->lk);
	AMediaCodec_queueInputBuffer(s->mc, i, 0, need, (uint64_t)s->frame * 1000000 / s->fps, 0);
	s->frame++;
	return 0;
}

static int
decwrite(Sess *s, const unsigned char *p, int n, char *err, int errlen)
{
	ssize_t i;
	size_t sz;
	uint8_t *b;

	i = inbuf(s);
	if(i < 0){
		snprintf(err, errlen, "mediacodec: the decoder took no input for a second");
		return -1;
	}
	b = AMediaCodec_getInputBuffer(s->mc, i, &sz);
	if(b == NULL || sz < (size_t)n){
		AMediaCodec_queueInputBuffer(s->mc, i, 0, 0, 0, 0);
		snprintf(err, errlen, "mediacodec: an access unit of %d bytes, room for %zu", n, sz);
		return -1;
	}
	memcpy(b, p, n);
	pthread_mutex_lock(&s->lk);
	s->nin++;
	pthread_mutex_unlock(&s->lk);
	AMediaCodec_queueInputBuffer(s->mc, i, 0, n, (uint64_t)s->frame * 33333, 0);
	s->frame++;
	return 0;
}

void*
codecbridge_open(int enc, const char *codec, int w, int h, int fps, int bitrate, int keyint,
	Codecout out, void *arg, char *err, int errlen)
{
	Sess *s;
	int r;

	if(strcmp(codec, "h264") != 0){
		snprintf(err, errlen, "mediacodec: no codec %s", codec);
		return NULL;
	}
	s = calloc(1, sizeof *s);
	if(s == NULL){
		snprintf(err, errlen, "mediacodec: no memory");
		return NULL;
	}
	s->enc = enc;
	s->w = w;
	s->h = h;
	s->fps = fps > 0 ? fps : 30;
	s->out = out;
	s->arg = arg;
	pthread_mutex_init(&s->lk, NULL);
	r = enc ? encopen(s, bitrate, keyint, err, errlen) : decopen(s, err, errlen);
	if(r < 0 || pthread_create(&s->drainer, NULL, drain, s) != 0){
		if(r == 0)
			snprintf(err, errlen, "mediacodec: no thread");
		codecbridge_close(s);
		return NULL;
	}
	s->running = 1;
	return s;
}

int
codecbridge_write(void *v, const unsigned char *p, int n, char *err, int errlen)
{
	Sess *s;

	s = v;
	if(s->enc){
		if(n != s->w*s->h + 2*(s->w/2)*(s->h/2)){
			snprintf(err, errlen, "mediacodec: a frame is %d bytes", s->w*s->h + 2*(s->w/2)*(s->h/2));
			return -1;
		}
		return encwrite(s, p, err, errlen);
	}
	return decwrite(s, p, n, err, errlen);
}

/* the outputs of every input queued, given out: at most two seconds */
void
codecbridge_flush(void *v)
{
	Sess *s;
	int k, done;

	s = v;
	for(k = 0; k < 400; k++){
		pthread_mutex_lock(&s->lk);
		done = s->nmade >= s->nin;
		pthread_mutex_unlock(&s->lk);
		if(done)
			return;
		usleep(5000);
	}
}

void
codecbridge_close(void *v)
{
	Sess *s;

	s = v;
	if(s == NULL)
		return;
	if(s->running){
		s->stop = 1;
		pthread_join(s->drainer, NULL);
	}
	if(s->mc != NULL){
		AMediaCodec_stop(s->mc);
		AMediaCodec_delete(s->mc);
	}
	free(s->cfg);
	free(s->buf);
	pthread_mutex_destroy(&s->lk);
	free(s);
}

int
codecbridge_offers(char *buf, int n)
{
	AMediaCodec *mc;
	int k;

	k = 0;
	buf[0] = 0;
	if((mc = AMediaCodec_createEncoderByType("video/avc")) != NULL){
		k += snprintf(buf+k, n-k, "h264 encode %s\n", softname(mc) ? "software" : "hardware");
		AMediaCodec_delete(mc);
	}
	if(k < n && (mc = AMediaCodec_createDecoderByType("video/avc")) != NULL){
		k += snprintf(buf+k, n-k, "h264 decode %s\n", softname(mc) ? "software" : "hardware");
		AMediaCodec_delete(mc);
	}
	return k < n ? k : n - 1;
}
