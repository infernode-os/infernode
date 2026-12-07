/*
 * codecbridge — VideoToolbox, for devcodec (#Ψ, codec(3); codecbridge.h).
 *
 * Encode: I420 frames copied into the session's pool's pixel buffers
 * (NV12, as the hardware takes them), encoded in real time with no
 * frames reordered, each picture's stream given out as Annex B: the
 * parameter sets before a key frame, then the picture's units with
 * start codes where the session gives lengths.
 *
 * Decode: an access unit's parameter sets make (or remake) the format
 * and the session; its slices, given lengths for start codes, decoded
 * synchronously, and the picture given out as I420 at the size asked.
 *
 * C alone (VideoToolbox, CoreMedia and CoreVideo are C interfaces); no
 * emulator header, whose names clash with the frameworks'.  malloc and
 * free here are the emulator's (its pools): nothing malloc'd is given to
 * the frameworks to free, and nothing of theirs is freed here.
 */

#include <VideoToolbox/VideoToolbox.h>
#include <CoreMedia/CoreMedia.h>
#include <CoreVideo/CoreVideo.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "codecbridge.h"

typedef struct Sess Sess;
struct Sess
{
	int	enc;
	int	w, h, fps;
	Codecout	out;
	void	*arg;
	long	frame;		/* encode: the next frame's number */
	VTCompressionSessionRef	cs;
	VTDecompressionSessionRef	ds;
	CMVideoFormatDescriptionRef	fmt;
	unsigned char	*sps, *pps;	/* decode: the parameter sets the format was made of */
	int	nsps, npps;
	unsigned char	*buf;	/* encode: a picture's stream; decode: a frame of I420 */
	size_t	nbuf;
	pthread_mutex_t	lk;	/* out, against close */
	int	closed;
	int	made;		/* decode: a picture given out since the last write */
	OSStatus	decerr;	/* decode: the last picture's status */
	int	swenc;		/* encode: VideoToolbox's software encoder, not the hardware's */
};

static const unsigned char startcode[4] = {0, 0, 0, 1};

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

static void
emit(Sess *s, const unsigned char *p, int n)
{
	pthread_mutex_lock(&s->lk);
	if(!s->closed)
		s->out(s->arg, p, n);
	pthread_mutex_unlock(&s->lk);
}

static void
seterr(char *err, int errlen, const char *what, OSStatus st)
{
	snprintf(err, errlen, "videotoolbox: %s: %d", what, (int)st);
}

/*
 * Encoding
 */

static void
encoded(void *ref, void *frameref, OSStatus st, VTEncodeInfoFlags flags, CMSampleBufferRef sb)
{
	Sess *s;
	CFArrayRef att;
	CFDictionaryRef d;
	CMFormatDescriptionRef f;
	CMBlockBufferRef bb;
	size_t len, i, n, o, k, need;
	const uint8_t *ps;
	unsigned char *data;
	int key;
	size_t np;

	(void)frameref; (void)flags;
	s = ref;
	if(st != noErr || sb == NULL || !CMSampleBufferDataIsReady(sb))
		return;
	key = 1;
	att = CMSampleBufferGetSampleAttachmentsArray(sb, 0);
	if(att != NULL && CFArrayGetCount(att) > 0){
		d = CFArrayGetValueAtIndex(att, 0);
		if(CFDictionaryContainsKey(d, kCMSampleAttachmentKey_NotSync))
			key = 0;
	}
	bb = CMSampleBufferGetDataBuffer(sb);
	len = CMBlockBufferGetDataLength(bb);
	need = len + 64;
	f = CMSampleBufferGetFormatDescription(sb);
	np = 0;
	if(key && f != NULL){
		CMVideoFormatDescriptionGetH264ParameterSetAtIndex(f, 0, NULL, NULL, &np, NULL);
		for(i = 0; i < np; i++){
			if(CMVideoFormatDescriptionGetH264ParameterSetAtIndex(f, i, &ps, &n, NULL, NULL) == noErr)
				need += n + 4;
		}
	}
	data = malloc(len);
	if(data == NULL || grow(s, need) < 0){
		free(data);
		return;
	}
	if(CMBlockBufferCopyDataBytes(bb, 0, len, data) != kCMBlockBufferNoErr){
		free(data);
		return;
	}
	o = 0;
	for(i = 0; i < np; i++){
		if(CMVideoFormatDescriptionGetH264ParameterSetAtIndex(f, i, &ps, &n, NULL, NULL) != noErr)
			continue;
		memcpy(s->buf+o, startcode, 4);
		memcpy(s->buf+o+4, ps, n);
		o += n + 4;
	}
	/* the session's units, each after a 4-byte big-endian length */
	for(k = 0; k + 4 <= len; k += 4 + n){
		n = (size_t)data[k]<<24 | (size_t)data[k+1]<<16 | (size_t)data[k+2]<<8 | data[k+3];
		if(n > len - k - 4)
			break;
		memcpy(s->buf+o, startcode, 4);
		memcpy(s->buf+o+4, data+k+4, n);
		o += n + 4;
	}
	free(data);
	emit(s, s->buf, (int)o);
}

static void
setint(VTCompressionSessionRef cs, CFStringRef key, int v)
{
	CFNumberRef n;

	n = CFNumberCreate(NULL, kCFNumberIntType, &v);
	VTSessionSetProperty(cs, key, n);
	CFRelease(n);
}

static int
encopen(Sess *s, int bitrate, int keyint, char *err, int errlen)
{
	CFMutableDictionaryRef spec, attrs;
	CFNumberRef n;
	CFBooleanRef hw;
	OSStatus st;
	int v;

	spec = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
	CFDictionarySetValue(spec, kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder, kCFBooleanTrue);
	/*
	 * Not EnableLowLatencyRateControl: it keeps to the bitrate by
	 * dropping frames (noise at 1 Mbit/s: 15 of 30 came out), and every
	 * frame written must come out.  RealTime and no reordering keep
	 * each frame's stream following it.
	 */
	attrs = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
	v = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange;
	n = CFNumberCreate(NULL, kCFNumberIntType, &v);
	CFDictionarySetValue(attrs, kCVPixelBufferPixelFormatTypeKey, n);
	CFRelease(n);
	n = CFNumberCreate(NULL, kCFNumberIntType, &s->w);
	CFDictionarySetValue(attrs, kCVPixelBufferWidthKey, n);
	CFRelease(n);
	n = CFNumberCreate(NULL, kCFNumberIntType, &s->h);
	CFDictionarySetValue(attrs, kCVPixelBufferHeightKey, n);
	CFRelease(n);
	st = VTCompressionSessionCreate(NULL, s->w, s->h, kCMVideoCodecType_H264, spec, attrs, NULL, encoded, s, &s->cs);
	CFRelease(spec);
	CFRelease(attrs);
	if(st != noErr){
		seterr(err, errlen, "no H.264 encoder", st);
		return -1;
	}
	VTSessionSetProperty(s->cs, kVTCompressionPropertyKey_RealTime, kCFBooleanTrue);
	VTSessionSetProperty(s->cs, kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse);
	/*
	 * Nor held back: with no hardware encoder (an Intel Mac without
	 * one, as CI's) the software encoder kept frames for lookahead, and
	 * a frame's stream came after the next frames, or never (codec_test
	 * OneByOne waited its 900 s; vidcodec's decoder ran dry).
	 */
	setint(s->cs, kVTCompressionPropertyKey_MaxFrameDelayCount, 0);
	VTSessionSetProperty(s->cs, kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_Main_AutoLevel);
	setint(s->cs, kVTCompressionPropertyKey_AverageBitRate, bitrate);
	setint(s->cs, kVTCompressionPropertyKey_MaxKeyFrameInterval, keyint);
	setint(s->cs, kVTCompressionPropertyKey_ExpectedFrameRate, s->fps);
	st = VTCompressionSessionPrepareToEncodeFrames(s->cs);
	if(st != noErr){
		seterr(err, errlen, "encoder not prepared", st);
		return -1;
	}
	hw = NULL;
	s->swenc = 1;
	if(VTSessionCopyProperty(s->cs, kVTCompressionPropertyKey_UsingHardwareAcceleratedVideoEncoder, NULL, &hw) == noErr && hw != NULL){
		s->swenc = !CFBooleanGetValue(hw);
		CFRelease(hw);
	}
	return 0;
}

static int
encwrite(Sess *s, const unsigned char *p, char *err, int errlen)
{
	CVPixelBufferPoolRef pool;
	CVPixelBufferRef pb;
	const unsigned char *u, *v;
	unsigned char *y, *uv, *r;
	size_t ys, uvs;
	int i, j, cw, ch;
	OSStatus st;

	pool = VTCompressionSessionGetPixelBufferPool(s->cs);
	if(pool == NULL || CVPixelBufferPoolCreatePixelBuffer(NULL, pool, &pb) != kCVReturnSuccess){
		snprintf(err, errlen, "videotoolbox: no pixel buffer");
		return -1;
	}
	CVPixelBufferLockBaseAddress(pb, 0);
	y = CVPixelBufferGetBaseAddressOfPlane(pb, 0);
	ys = CVPixelBufferGetBytesPerRowOfPlane(pb, 0);
	uv = CVPixelBufferGetBaseAddressOfPlane(pb, 1);
	uvs = CVPixelBufferGetBytesPerRowOfPlane(pb, 1);
	for(j = 0; j < s->h; j++)
		memcpy(y + j*ys, p + (size_t)j*s->w, s->w);
	cw = s->w/2;
	ch = s->h/2;
	u = p + (size_t)s->w*s->h;
	v = u + (size_t)cw*ch;
	for(j = 0; j < ch; j++){
		r = uv + j*uvs;
		for(i = 0; i < cw; i++){
			r[2*i] = u[j*cw + i];
			r[2*i+1] = v[j*cw + i];
		}
	}
	CVPixelBufferUnlockBaseAddress(pb, 0);
	st = VTCompressionSessionEncodeFrame(s->cs, pb, CMTimeMake(s->frame, s->fps), CMTimeMake(1, s->fps), NULL, NULL, NULL);
	CVPixelBufferRelease(pb);
	if(st == noErr && s->swenc){
		/*
		 * The software encoder (an Intel Mac with no hardware one, as
		 * CI's) holds frames whatever MaxFrameDelayCount says: a
		 * frame's stream never came (codec_test OneByOne waited its
		 * 900 s).  Each frame is finished as it is written, as the
		 * hardware encoder does of itself.
		 */
		st = VTCompressionSessionCompleteFrames(s->cs, CMTimeMake(s->frame, s->fps));
	}
	s->frame++;
	if(st != noErr){
		seterr(err, errlen, "encode", st);
		return -1;
	}
	return 0;
}

/*
 * Decoding
 */

static void
decoded(void *ref, void *frameref, OSStatus st, VTDecodeInfoFlags flags, CVImageBufferRef ib, CMTime pts, CMTime dur)
{
	Sess *s;
	unsigned char *y, *uv, *du, *dv;
	size_t ys, uvs;
	int i, j, w, h, cw, ch;

	(void)frameref; (void)flags; (void)pts; (void)dur;
	s = ref;
	s->decerr = st;
	if(st != noErr || ib == NULL)
		return;
	w = (int)CVPixelBufferGetWidth(ib);
	h = (int)CVPixelBufferGetHeight(ib);
	if(w < s->w || h < s->h || CVPixelBufferGetPlaneCount(ib) < 2)
		return;
	cw = s->w/2;
	ch = s->h/2;
	if(grow(s, (size_t)s->w*s->h + 2*(size_t)cw*ch) < 0)
		return;
	CVPixelBufferLockBaseAddress(ib, kCVPixelBufferLock_ReadOnly);
	y = CVPixelBufferGetBaseAddressOfPlane(ib, 0);
	ys = CVPixelBufferGetBytesPerRowOfPlane(ib, 0);
	uv = CVPixelBufferGetBaseAddressOfPlane(ib, 1);
	uvs = CVPixelBufferGetBytesPerRowOfPlane(ib, 1);
	for(j = 0; j < s->h; j++)
		memcpy(s->buf + (size_t)j*s->w, y + j*ys, s->w);
	du = s->buf + (size_t)s->w*s->h;
	dv = du + (size_t)cw*ch;
	for(j = 0; j < ch; j++)
		for(i = 0; i < cw; i++){
			du[j*cw + i] = uv[j*uvs + 2*i];
			dv[j*cw + i] = uv[j*uvs + 2*i + 1];
		}
	CVPixelBufferUnlockBaseAddress(ib, kCVPixelBufferLock_ReadOnly);
	emit(s, s->buf, s->w*s->h + 2*cw*ch);
	s->made = 1;
}

static void
decend(Sess *s)
{
	if(s->ds != NULL){
		VTDecompressionSessionWaitForAsynchronousFrames(s->ds);
		VTDecompressionSessionInvalidate(s->ds);
		CFRelease(s->ds);
		s->ds = NULL;
	}
	if(s->fmt != NULL){
		CFRelease(s->fmt);
		s->fmt = NULL;
	}
}

static int
same(unsigned char *a, int na, const unsigned char *b, int nb)
{
	return a != NULL && na == nb && memcmp(a, b, nb) == 0;
}

static int
keep(unsigned char **a, int *na, const unsigned char *b, int nb)
{
	free(*a);
	*a = malloc(nb);
	if(*a == NULL){
		*na = 0;
		return -1;
	}
	memcpy(*a, b, nb);
	*na = nb;
	return 0;
}

/* the format and the session, from the parameter sets kept */
static int
decstart(Sess *s, char *err, int errlen)
{
	const uint8_t *sets[2];
	size_t sizes[2];
	CFMutableDictionaryRef attrs;
	CFNumberRef n;
	VTDecompressionOutputCallbackRecord cb;
	OSStatus st;
	int v;

	decend(s);
	sets[0] = s->sps;
	sizes[0] = s->nsps;
	sets[1] = s->pps;
	sizes[1] = s->npps;
	st = CMVideoFormatDescriptionCreateFromH264ParameterSets(NULL, 2, sets, sizes, 4, &s->fmt);
	if(st != noErr){
		seterr(err, errlen, "parameter sets refused", st);
		return -1;
	}
	attrs = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
	v = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange;
	n = CFNumberCreate(NULL, kCFNumberIntType, &v);
	CFDictionarySetValue(attrs, kCVPixelBufferPixelFormatTypeKey, n);
	CFRelease(n);
	cb.decompressionOutputCallback = decoded;
	cb.decompressionOutputRefCon = s;
	st = VTDecompressionSessionCreate(NULL, s->fmt, NULL, attrs, &cb, &s->ds);
	CFRelease(attrs);
	if(st != noErr){
		seterr(err, errlen, "no H.264 decoder", st);
		return -1;
	}
	return 0;
}

/* the units of an Annex B access unit, one at a time */
static const unsigned char*
nextnal(const unsigned char *p, const unsigned char *e, const unsigned char **ne)
{
	const unsigned char *q;

	for(; p+3 <= e; p++)
		if(p[0] == 0 && p[1] == 0 && p[2] == 1)
			break;
	if(p+3 > e)
		return NULL;
	p += 3;
	for(q = p; q+3 <= e; q++)
		if(q[0] == 0 && q[1] == 0 && (q[2] == 1 || (q[2] == 0 && q+4 <= e && q[3] == 1)))
			break;
	if(q+3 > e)
		q = e;
	*ne = q;
	return p;
}

static int
decwrite(Sess *s, const unsigned char *p, int n, char *err, int errlen)
{
	const unsigned char *e, *u, *ue;
	unsigned char *avcc;
	size_t na, len, cap;
	int t, newsets;
	CMBlockBufferRef bb = NULL;
	CMSampleBufferRef sb;
	OSStatus st;

	e = p + n;
	/*
	 * A unit after a three-byte start code (00 00 01) takes a
	 * four-byte length here: one byte more than it had.  The most
	 * units n bytes hold is n/4 (a start code and a byte each), so
	 * n/3 more is room for any input; and each copy is checked
	 * against it, should that ever not be so.  (n + 64 was
	 * overrun by an access unit of one-byte slices.)
	 */
	cap = (size_t)n + (size_t)n/3 + 64;
	avcc = malloc(cap);
	if(avcc == NULL){
		snprintf(err, errlen, "videotoolbox: no memory");
		return -1;
	}
	na = 0;
	newsets = 0;
	for(u = p; (u = nextnal(u, e, &ue)) != NULL; u = ue){
		len = ue - u;
		if(len < 1)
			continue;
		t = u[0] & 0x1F;
		if(t == 7){
			if(!same(s->sps, s->nsps, u, (int)len)){
				keep(&s->sps, &s->nsps, u, (int)len);
				newsets = 1;
			}
		}else if(t == 8){
			if(!same(s->pps, s->npps, u, (int)len)){
				keep(&s->pps, &s->npps, u, (int)len);
				newsets = 1;
			}
		}else if(t >= 1 && t <= 5){
			if(len > cap - na || cap - na - len < 4){
				free(avcc);
				snprintf(err, errlen, "videotoolbox: access unit does not fit its buffer");
				return -1;
			}
			avcc[na] = len>>24;
			avcc[na+1] = len>>16;
			avcc[na+2] = len>>8;
			avcc[na+3] = len;
			memcpy(avcc+na+4, u, len);
			na += len + 4;
		}
	}
	if((newsets || s->ds == NULL) && s->sps != NULL && s->pps != NULL)
		if(decstart(s, err, errlen) < 0){
			free(avcc);
			return -1;
		}
	if(na == 0){
		free(avcc);
		return 0;
	}
	if(s->ds == NULL){
		free(avcc);
		return 0;	/* a picture before any parameter set: nothing to decode it with */
	}
	/*
	 * CoreMedia's own block, the bytes copied in: malloc here is the
	 * emulator's (its pools), which CoreMedia's allocator cannot free
	 */
	st = CMBlockBufferCreateWithMemoryBlock(NULL, NULL, na, kCFAllocatorDefault, NULL, 0, na, kCMBlockBufferAssureMemoryNowFlag, &bb);
	if(st == kCMBlockBufferNoErr)
		st = CMBlockBufferReplaceDataBytes(avcc, bb, 0, na);
	free(avcc);
	if(st != kCMBlockBufferNoErr){
		if(bb != NULL)
			CFRelease(bb);
		seterr(err, errlen, "block buffer", st);
		return -1;
	}
	st = CMSampleBufferCreateReady(NULL, bb, s->fmt, 1, 0, NULL, 1, &na, &sb);
	CFRelease(bb);
	if(st != noErr){
		seterr(err, errlen, "sample buffer", st);
		return -1;
	}
	/* synchronous: the picture, or why not, is given before this returns */
	s->made = 0;
	s->decerr = noErr;
	st = VTDecompressionSessionDecodeFrame(s->ds, sb, 0, NULL, NULL);
	CFRelease(sb);
	if(st == noErr)
		st = s->decerr;
	if(st != noErr){
		seterr(err, errlen, "picture not decoded", st);
		return -1;
	}
	if(!s->made){
		snprintf(err, errlen, "videotoolbox: picture not decoded (not %dx%d, or no picture)", s->w, s->h);
		return -1;
	}
	return 0;
}

/*
 * The bridge
 */

void*
codecbridge_open(int enc, const char *codec, int w, int h, int fps, int bitrate, int keyint,
	Codecout out, void *arg, char *err, int errlen)
{
	Sess *s;

	if(strcmp(codec, "h264") != 0){
		snprintf(err, errlen, "videotoolbox: no codec %s", codec);
		return NULL;
	}
	s = calloc(1, sizeof *s);
	if(s == NULL){
		snprintf(err, errlen, "videotoolbox: no memory");
		return NULL;
	}
	s->enc = enc;
	s->w = w;
	s->h = h;
	s->fps = fps > 0 ? fps : 30;
	s->out = out;
	s->arg = arg;
	pthread_mutex_init(&s->lk, NULL);
	if(enc && encopen(s, bitrate, keyint, err, errlen) < 0){
		codecbridge_close(s);
		return NULL;
	}
	return s;
}

int
codecbridge_write(void *v, const unsigned char *p, int n, char *err, int errlen)
{
	Sess *s;

	s = v;
	if(s->enc){
		if(n != s->w*s->h + 2*(s->w/2)*(s->h/2)){
			snprintf(err, errlen, "videotoolbox: a frame is %d bytes", s->w*s->h + 2*(s->w/2)*(s->h/2));
			return -1;
		}
		return encwrite(s, p, err, errlen);
	}
	return decwrite(s, p, n, err, errlen);
}

void
codecbridge_flush(void *v)
{
	Sess *s;

	s = v;
	if(s->cs != NULL)
		VTCompressionSessionCompleteFrames(s->cs, kCMTimeInvalid);
	if(s->ds != NULL)
		VTDecompressionSessionWaitForAsynchronousFrames(s->ds);
}

void
codecbridge_close(void *v)
{
	Sess *s;

	s = v;
	if(s == NULL)
		return;
	if(s->cs != NULL){
		VTCompressionSessionCompleteFrames(s->cs, kCMTimeInvalid);
		VTCompressionSessionInvalidate(s->cs);
		CFRelease(s->cs);
		s->cs = NULL;
	}
	decend(s);
	pthread_mutex_lock(&s->lk);
	s->closed = 1;
	pthread_mutex_unlock(&s->lk);
	free(s->sps);
	free(s->pps);
	free(s->buf);
	pthread_mutex_destroy(&s->lk);
	free(s);
}

/* whether VideoToolbox's H.264 encoder is the hardware's, asked of a small session */
static int
hwencoder(void)
{
	VTCompressionSessionRef cs;
	CFMutableDictionaryRef spec;
	CFBooleanRef hw;
	int r;

	spec = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
	CFDictionarySetValue(spec, kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder, kCFBooleanTrue);
	cs = NULL;
	r = -1;
	if(VTCompressionSessionCreate(NULL, 320, 240, kCMVideoCodecType_H264, spec, NULL, NULL, NULL, NULL, &cs) == noErr){
		hw = NULL;
		r = 0;
		if(VTSessionCopyProperty(cs, kVTCompressionPropertyKey_UsingHardwareAcceleratedVideoEncoder, NULL, &hw) == noErr && hw != NULL){
			r = CFBooleanGetValue(hw);
			CFRelease(hw);
		}
		VTCompressionSessionInvalidate(cs);
		CFRelease(cs);
	}
	CFRelease(spec);
	return r;
}

int
codecbridge_offers(char *buf, int n)
{
	int k, e;

	e = hwencoder();
	k = 0;
	if(e >= 0)
		k = snprintf(buf, n, "h264 encode %s\n", e ? "hardware" : "software");
	if(k < n)
		k += snprintf(buf+k, n-k, "h264 decode %s\n", VTIsHardwareDecodeSupported(kCMVideoCodecType_H264) ? "hardware" : "software");
	return k < n ? k : n - 1;
}
