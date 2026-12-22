/*
 * speechparakeet.c — recognition by NVIDIA's Parakeet (TDT 0.6b v2,
 * English) on ONNX Runtime: the onnx backend's recogniser, beside
 * Kokoro's voices (speechkokoro.c).  Included by devspeech.c where
 * ONNX Runtime's C header is found at build time (HAVE_ONNX); the
 * library is opened when a Parakeet model is first used, so the
 * emulator runs on a machine without it, and pk_why says what is
 * missing.  Nothing outside this file knows how it is done.
 *
 * A model is four files of <root>/lib/speech/models (fetched; none is
 * shipped), named for the model, here parakeet-tdt-0.6b-v2:
 *	parakeet-tdt-0.6b-v2.onnx	the encoder (int8): the name given to ctl
 *	parakeet-tdt-0.6b-v2.decoder	the prediction network
 *	parakeet-tdt-0.6b-v2.joiner	the joint network
 *	parakeet-tdt-0.6b-v2.tokens	its 1024 word pieces, a line each
 * as sherpa-onnx exports them (k2-fsa, Apache-2.0); the weights are
 * NVIDIA's, CC-BY-4.0.
 *
 * What is done here is what NeMo does before and after the networks:
 * the sound's log-mel features (pre-emphasis 0.97, a 25 ms Hann window
 * every 10 ms, a 512-point transform, 128 Slaney mel bands to 8 kHz,
 * each band brought to zero mean and unit deviation over the
 * utterance), and the token-and-duration transducer's greedy search
 * (the joint network gives a word piece and how many frames to skip).
 * Checked against sherpa-onnx's own answers on ten spoken commands
 * (the same words, 2026-12-12), and by tests/host/devspeech_test.sh.
 *
 * Built by itself for the tests: cc -DPARAKEET_MAIN speechparakeet.c ...
 */

#include <dlfcn.h>
#include <math.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "onnxruntime_c_api.h"

enum {
	PKrate	= 16000,
	PKfft	= 512,
	PKwin	= 400,
	PKhop	= 160,
	PKmel	= 128,
	PKbins	= PKfft/2 + 1,
	PKenc	= 1024,		/* the encoder's width */
	PKpred	= 640,		/* the prediction network's */
	PKmaxsym	= 10,	/* word pieces at one frame before it is left */
	PKthreads	= 4,
};

static struct {
	int	tried;
	void	*lib;
	const OrtApi	*api;
	OrtEnv	*env;
	OrtMemoryInfo	*mi;
	OrtSession	*enc, *dec, *joi;
	char	loaded[128];	/* the model whose sessions these are */
	char	**tok;
	int	ntok;		/* the blank is the last: ntok-1 */
	int	ndur;		/* durations the joint network chooses among */
	float	*fb;		/* PKmel rows of PKbins */
	float	win[PKfft];
	char	why[256];
} pk;

static const char*
pk_why(void)
{
	return pk.why;
}

static int
pk_fail(const char *fmt, const char *a)
{
	snprintf(pk.why, sizeof pk.why, fmt, a);	/* Flawfinder: ignore — fmt is always a constant of this file */
	return -1;
}

static int
pk_ortfail(OrtStatus *s)
{
	if(s == NULL)
		return 0;
	snprintf(pk.why, sizeof pk.why, "onnx runtime: %s", pk.api->GetErrorMessage(s));
	pk.api->ReleaseStatus(s);
	return 1;
}

/* whether name is one of these models: by its name, not by what is there */
static int
pk_ismodel(const char *name)
{
	int l = strlen(name);
	return l > 5 && strcmp(name + l - 5, ".onnx") == 0;
}

/* the library: where the user's files are, then where the system keeps its own */
static int
pk_runtime(const char *root)
{
	char path[1024];
	/* and in an Apple app, the framework put inside it (an iOS app may open no other) */
	const char *names[] = { path, "libonnxruntime.so", "libonnxruntime.so.1", "libonnxruntime.dylib",
		"@executable_path/Frameworks/onnxruntime.framework/onnxruntime", NULL };
	const OrtApiBase *(*base)(void);
	int i;

	if(pk.api != NULL)
		return 0;
	if(pk.tried)
		return -1;	/* why is as it was left */
	pk.tried = 1;
	snprintf(path, sizeof path, "%s/lib/speech/voices/libonnxruntime.so", root);
	for(i = 0; names[i] != NULL && pk.lib == NULL; i++)
		pk.lib = dlopen(names[i], RTLD_NOW|RTLD_LOCAL);
	if(pk.lib == NULL)
		return pk_fail("no ONNX Runtime on this machine (libonnxruntime.so): %s", "this model needs it");
	base = (const OrtApiBase *(*)(void))dlsym(pk.lib, "OrtGetApiBase");
	if(base == NULL)
		return pk_fail("%s", "libonnxruntime.so has no OrtGetApiBase");
	pk.api = base()->GetApi(ORT_API_VERSION);
	if(pk.api == NULL)
		pk.api = base()->GetApi(14);
	if(pk.api == NULL)
		return pk_fail("%s", "this ONNX Runtime is too old");
	if(pk_ortfail(pk.api->CreateEnv(ORT_LOGGING_LEVEL_ERROR, "infernode-stt", &pk.env))
	|| pk_ortfail(pk.api->CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &pk.mi))){
		pk.api = NULL;
		return -1;
	}
	return 0;
}

/* Slaney's mel scale, as librosa's (and so NeMo's) */
static double
pk_hz2mel(double f)
{
	if(f >= 1000.0)
		return 15.0 + log(f/1000.0) / (log(6.4)/27.0);
	return f / (200.0/3.0);
}

static double
pk_mel2hz(double m)
{
	if(m >= 15.0)
		return 1000.0 * exp((log(6.4)/27.0) * (m - 15.0));
	return m * (200.0/3.0);
}

static int
pk_tables(void)
{
	int i, j;
	double lo, hi, pts[PKmel+2];

	if(pk.fb != NULL)
		return 0;
	pk.fb = calloc(PKmel*PKbins, sizeof(float));
	if(pk.fb == NULL)
		return pk_fail("%s", "no memory");
	lo = pk_hz2mel(0.0);
	hi = pk_hz2mel(PKrate/2.0);
	for(i = 0; i < PKmel+2; i++)
		pts[i] = pk_mel2hz(lo + (hi-lo)*i/(PKmel+1));
	for(i = 0; i < PKmel; i++)
		for(j = 0; j < PKbins; j++){
			double f = (PKrate/2.0)*j/(PKbins-1), a, b, w;
			a = (f - pts[i]) / (pts[i+1] - pts[i]);
			b = (pts[i+2] - f) / (pts[i+2] - pts[i+1]);
			w = a < b ? a : b;
			if(w > 0)
				pk.fb[i*PKbins + j] = w * 2.0/(pts[i+2] - pts[i]);
		}
	/* the Hann window of 400 in the middle of the 512 */
	memset(pk.win, 0, sizeof pk.win);
	for(i = 0; i < PKwin; i++)
		pk.win[(PKfft-PKwin)/2 + i] = 0.5 - 0.5*cos(2.0*M_PI*i/(PKwin-1));
	return 0;
}

/* an in-place transform of PKfft complex points */
static void
pk_fft(float *re, float *im)
{
	int i, j, k, n = PKfft, len;

	for(i = 1, j = 0; i < n; i++){
		int bit = n >> 1;
		for(; j & bit; bit >>= 1)
			j ^= bit;
		j ^= bit;
		if(i < j){
			float t = re[i]; re[i] = re[j]; re[j] = t;
			t = im[i]; im[i] = im[j]; im[j] = t;
		}
	}
	for(len = 2; len <= n; len <<= 1){
		double ang = -2.0*M_PI/len;
		float wr = cos(ang), wi = sin(ang);
		for(i = 0; i < n; i += len){
			float cr = 1, ci = 0;
			for(k = 0; k < len/2; k++){
				float ur = re[i+k], ui = im[i+k];
				float vr = re[i+k+len/2]*cr - im[i+k+len/2]*ci;
				float vi = re[i+k+len/2]*ci + im[i+k+len/2]*cr;
				float t;
				re[i+k] = ur + vr; im[i+k] = ui + vi;
				re[i+k+len/2] = ur - vr; im[i+k+len/2] = ui - vi;
				t = cr*wr - ci*wi;
				ci = cr*wi + ci*wr;
				cr = t;
			}
		}
	}
}

/* the features of n samples: PKmel rows of *pt frames, to be freed; nil, and why */
static float*
pk_features(const float *x, long n, int *pt)
{
	float *y, *m, re[PKfft], im[PKfft];
	int T, t, i, j;

	if(pk_tables() < 0)
		return NULL;
	T = n/PKhop + 1;
	y = malloc((n + PKfft) * sizeof(float));
	m = malloc((size_t)PKmel * T * sizeof(float));
	if(y == NULL || m == NULL){
		free(y);
		free(m);
		pk_fail("%s", "no memory");
		return NULL;
	}
	/* pre-emphasis, then the sound mirrored half a window past each end */
	y[PKfft/2] = x[0];
	for(i = 1; i < n; i++)
		y[PKfft/2 + i] = x[i] - 0.97f*x[i-1];
	for(i = 0; i < PKfft/2; i++){
		long a = PKfft/2 - i, b = n - 2 - i;
		y[i] = y[PKfft/2 + (a < n ? a : n-1)];
		y[PKfft/2 + n + i] = y[PKfft/2 + (b >= 0 ? b : 0)];
	}
	for(t = 0; t < T; t++){
		for(i = 0; i < PKfft; i++){
			re[i] = y[t*PKhop + i] * pk.win[i];
			im[i] = 0;
		}
		pk_fft(re, im);
		for(i = 0; i < PKbins; i++)
			re[i] = re[i]*re[i] + im[i]*im[i];
		for(j = 0; j < PKmel; j++){
			const float *f = pk.fb + j*PKbins;
			double s = 0;
			for(i = 0; i < PKbins; i++)
				s += f[i] * re[i];
			m[(size_t)j*T + t] = log(s + 5.960464477539063e-08);	/* 2^-24 */
		}
	}
	free(y);
	/* each band to zero mean and unit deviation over the utterance */
	for(j = 0; j < PKmel; j++){
		float *r = m + (size_t)j*T;
		double mu = 0, sd = 0;
		for(t = 0; t < T; t++)
			mu += r[t];
		mu /= T;
		for(t = 0; t < T; t++)
			sd += (r[t]-mu)*(r[t]-mu);
		sd = sqrt(T > 1 ? sd/(T-1) : 0) + 1e-5;
		for(t = 0; t < T; t++)
			r[t] = (r[t]-mu)/sd;
	}
	*pt = T;
	return m;
}

static void
pk_unload(void)
{
	int i;

	if(pk.enc != NULL) pk.api->ReleaseSession(pk.enc);
	if(pk.dec != NULL) pk.api->ReleaseSession(pk.dec);
	if(pk.joi != NULL) pk.api->ReleaseSession(pk.joi);
	pk.enc = pk.dec = pk.joi = NULL;
	for(i = 0; i < pk.ntok; i++)
		free(pk.tok[i]);
	free(pk.tok);
	pk.tok = NULL;
	pk.ntok = 0;
	pk.loaded[0] = 0;
}

static OrtSession*
pk_session(const char *path)
{
	OrtSessionOptions *so;
	OrtSession *s = NULL;
	FILE *f;

	if((f = fopen(path, "rb")) == NULL){
		pk_fail("a file of the model is not there: %s", strrchr(path, '/') ? strrchr(path, '/')+1 : path);
		return NULL;
	}
	fclose(f);
	if(pk_ortfail(pk.api->CreateSessionOptions(&so)))
		return NULL;
	if(pk_ortfail(pk.api->SetIntraOpNumThreads(so, PKthreads))
	|| pk_ortfail(pk.api->SetSessionGraphOptimizationLevel(so, ORT_ENABLE_ALL))
	|| pk_ortfail(pk.api->CreateSession(pk.env, path, so, &s)))
		s = NULL;
	pk.api->ReleaseSessionOptions(so);
	return s;
}

/* the model named (its encoder's file, x.onnx), loaded if it is not */
static int
pk_load(const char *root, const char *model)
{
	char base[1024], path[1100], line[256];
	FILE *f;
	int l;
	OrtTypeInfo *ti;
	const OrtTensorTypeAndShapeInfo *si;
	int64_t dims[8];
	size_t nd;

	if(pk.enc != NULL && strcmp(pk.loaded, model) == 0)
		return 0;
	if(!pk_ismodel(model) || strlen(model) >= sizeof pk.loaded)
		return pk_fail("not a Parakeet model: %s", model);
	if(pk_runtime(root) < 0)
		return -1;
	pk_unload();
	snprintf(base, sizeof base, "%s/lib/speech/models/%.*s", root, (int)strlen(model)-5, model);
	snprintf(path, sizeof path, "%s.tokens", base);
	if((f = fopen(path, "rb")) == NULL)
		return pk_fail("a file of the model is not there: %s", strrchr(path, '/')+1);
	while(fgets(line, sizeof line, f) != NULL){
		char *sp, **t;
		l = strlen(line);
		while(l > 0 && (line[l-1] == '\n' || line[l-1] == '\r'))
			line[--l] = 0;
		if((sp = strrchr(line, ' ')) == NULL)
			continue;
		*sp = 0;	/* "piece number": the number is its place */
		t = realloc(pk.tok, (pk.ntok+1) * sizeof(char*));
		if(t == NULL){
			fclose(f);
			pk_unload();
			return pk_fail("%s", "no memory");
		}
		pk.tok = t;
		pk.tok[pk.ntok++] = strdup(line);
	}
	fclose(f);
	if(pk.ntok < 2){
		pk_unload();
		return pk_fail("%s", "the model's tokens file is empty");
	}
	snprintf(path, sizeof path, "%s.onnx", base);
	pk.enc = pk_session(path);
	snprintf(path, sizeof path, "%s.decoder", base);
	if(pk.enc != NULL)
		pk.dec = pk_session(path);
	snprintf(path, sizeof path, "%s.joiner", base);
	if(pk.dec != NULL)
		pk.joi = pk_session(path);
	if(pk.joi == NULL){
		pk_unload();
		return -1;
	}
	/* the joint network's last dimension is the pieces, the blank, and the durations */
	pk.ndur = 5;
	if(!pk_ortfail(pk.api->SessionGetOutputTypeInfo(pk.joi, 0, &ti))){
		if(!pk_ortfail(pk.api->CastTypeInfoToTensorInfo(ti, &si))
		&& !pk_ortfail(pk.api->GetDimensionsCount(si, &nd)) && nd > 0 && nd <= 8
		&& !pk_ortfail(pk.api->GetDimensions(si, dims, nd)) && dims[nd-1] > pk.ntok)
			pk.ndur = dims[nd-1] - pk.ntok;
		pk.api->ReleaseTypeInfo(ti);
	}
	snprintf(pk.loaded, sizeof pk.loaded, "%s", model);
	return 0;
}

/* one step of the prediction network: the piece given, the state moved on, its output in *out */
static int
pk_predict(int32_t piece, OrtValue **s1, OrtValue **s2, OrtValue **out)
{
	const char *inn[4] = {"targets", "target_length", "states.1", "onnx::Slice_3"};
	const char *outn[4] = {"outputs", "prednet_lengths", "states", "162"};
	OrtValue *in[4] = {NULL, NULL, *s1, *s2}, *o[4] = {NULL, NULL, NULL, NULL};
	int64_t d1[2] = {1, 1}, d2[1] = {1};
	int32_t one = 1;
	int r = -1;

	if(pk_ortfail(pk.api->CreateTensorWithDataAsOrtValue(pk.mi, &piece, sizeof piece, d1, 2, ONNX_TENSOR_ELEMENT_DATA_TYPE_INT32, &in[0]))
	|| pk_ortfail(pk.api->CreateTensorWithDataAsOrtValue(pk.mi, &one, sizeof one, d2, 1, ONNX_TENSOR_ELEMENT_DATA_TYPE_INT32, &in[1]))
	|| pk_ortfail(pk.api->Run(pk.dec, NULL, inn, (const OrtValue*const*)in, 4, outn, 4, o)))
		goto done;
	pk.api->ReleaseValue(*s1);
	pk.api->ReleaseValue(*s2);
	*s1 = o[2];
	*s2 = o[3];
	if(*out != NULL)
		pk.api->ReleaseValue(*out);
	*out = o[0];
	pk.api->ReleaseValue(o[1]);
	r = 0;
done:
	if(in[0] != NULL) pk.api->ReleaseValue(in[0]);
	if(in[1] != NULL) pk.api->ReleaseValue(in[1]);
	return r;
}

/*
 * The words of n samples at 16 kHz, in text (at most ntext bytes), and
 * in *conf how sure it was (the mean probability of its pieces).
 * 0, or -1 and pk_why says why.
 */
static int
pk_recognise(const char *root, const char *model, const float *x, long n, char *text, int ntext, double *conf)
{
	OrtValue *in[2] = {NULL, NULL}, *eo[2] = {NULL, NULL};
	OrtValue *s1 = NULL, *s2 = NULL, *pred = NULL, *frame = NULL, *lg = NULL;
	OrtTensorTypeAndShapeInfo *ti;
	const char *inn[2] = {"audio_signal", "length"}, *outn[2] = {"outputs", "encoded_lengths"};
	const char *jin[2] = {"encoder_outputs", "decoder_outputs"}, *jout[1] = {"outputs"};
	const OrtValue *jv[2];
	int64_t d1[3], d2[1] = {1}, len, dims[3], ds[3] = {2, 1, PKpred}, df[3] = {1, PKenc, 1};
	float *feat = NULL, *e, *z, *logit, col[PKenc];
	int T, t, i, k, dur, nsym, blank, r = -1, w = 0;
	int64_t *elen;
	size_t nd;
	double psum = 0;
	long npiece = 0;

	text[0] = 0;
	*conf = 0;
	if(pk_load(root, model) < 0)
		return -1;
	if(n < PKwin)
		return 0;	/* too short to be a word */
	feat = pk_features(x, n, &T);
	if(feat == NULL)
		return -1;
	d1[0] = 1; d1[1] = PKmel; d1[2] = T;
	len = T;
	if(pk_ortfail(pk.api->CreateTensorWithDataAsOrtValue(pk.mi, feat, (size_t)PKmel*T*sizeof(float), d1, 3, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &in[0]))
	|| pk_ortfail(pk.api->CreateTensorWithDataAsOrtValue(pk.mi, &len, sizeof len, d2, 1, ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64, &in[1]))
	|| pk_ortfail(pk.api->Run(pk.enc, NULL, inn, (const OrtValue*const*)in, 2, outn, 2, eo)))
		goto done;
	if(pk_ortfail(pk.api->GetTensorTypeAndShape(eo[0], &ti)))
		goto done;
	pk.api->GetDimensionsCount(ti, &nd);
	if(nd != 3){
		pk.api->ReleaseTensorTypeAndShapeInfo(ti);
		pk_fail("%s", "the encoder's output is not what Parakeet's is");
		goto done;
	}
	pk.api->GetDimensions(ti, dims, 3);
	pk.api->ReleaseTensorTypeAndShapeInfo(ti);
	if(dims[1] != PKenc
	|| pk_ortfail(pk.api->GetTensorMutableData(eo[0], (void**)&e))
	|| pk_ortfail(pk.api->GetTensorMutableData(eo[1], (void**)&elen))){
		if(dims[1] != PKenc)
			pk_fail("%s", "the encoder's output is not what Parakeet's is");
		goto done;
	}
	T = dims[2];
	if(elen[0] < T)
		T = elen[0];
	/* the prediction network starts from nothing said: the blank, and a state of zeros */
	blank = pk.ntok - 1;
	{
		OrtAllocator *al;
		if(pk_ortfail(pk.api->GetAllocatorWithDefaultOptions(&al))
		|| pk_ortfail(pk.api->CreateTensorAsOrtValue(al, ds, 3, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &s1))
		|| pk_ortfail(pk.api->CreateTensorAsOrtValue(al, ds, 3, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &s2)))
			goto done;
	}
	if(pk_ortfail(pk.api->GetTensorMutableData(s1, (void**)&z)))
		goto done;
	memset(z, 0, 2*PKpred*sizeof(float));
	if(pk_ortfail(pk.api->GetTensorMutableData(s2, (void**)&z)))
		goto done;
	memset(z, 0, 2*PKpred*sizeof(float));
	if(pk_predict(blank, &s1, &s2, &pred) < 0)
		goto done;
	if(pk_ortfail(pk.api->CreateTensorWithDataAsOrtValue(pk.mi, col, sizeof col, df, 3, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &frame)))
		goto done;
	nsym = 0;
	for(t = 0; t < T; ){
		double mx, sum;

		for(i = 0; i < PKenc; i++)
			col[i] = e[(size_t)i*dims[2] + t];
		jv[0] = frame;
		jv[1] = pred;
		if(lg != NULL){
			pk.api->ReleaseValue(lg);
			lg = NULL;
		}
		if(pk_ortfail(pk.api->Run(pk.joi, NULL, jin, jv, 2, jout, 1, &lg))
		|| pk_ortfail(pk.api->GetTensorMutableData(lg, (void**)&logit)))
			goto done;
		k = 0;
		for(i = 1; i < pk.ntok; i++)
			if(logit[i] > logit[k])
				k = i;
		dur = 0;
		for(i = 1; i < pk.ndur; i++)
			if(logit[pk.ntok + i] > logit[pk.ntok + dur])
				dur = i;
		if(k != blank){
			const char *p = pk.tok[k];
			/* how sure: this piece's share among all */
			mx = logit[k];
			sum = 0;
			for(i = 0; i < pk.ntok; i++)
				sum += exp(logit[i] - mx);
			psum += 1.0/sum;
			npiece++;
			/* a piece that begins a word begins with U+2581 */
			if((unsigned char)p[0] == 0xE2 && (unsigned char)p[1] == 0x96 && (unsigned char)p[2] == 0x81){
				if(w > 0 && w < ntext-1)
					text[w++] = ' ';
				p += 3;
			}
			for(; *p && w < ntext-1; p++)
				text[w++] = *p;
			if(pk_predict(k, &s1, &s2, &pred) < 0)
				goto done;
			nsym++;
		}
		/* a frame is left when the network says so, and when it will not */
		if(dur == 0 && (k == blank || nsym >= PKmaxsym))
			dur = 1;
		if(dur > 0)
			nsym = 0;
		t += dur;
	}
	text[w] = 0;
	if(npiece > 0)
		*conf = psum/npiece;
	r = 0;
done:
	free(feat);
	if(in[0] != NULL) pk.api->ReleaseValue(in[0]);
	if(in[1] != NULL) pk.api->ReleaseValue(in[1]);
	if(eo[0] != NULL) pk.api->ReleaseValue(eo[0]);
	if(eo[1] != NULL) pk.api->ReleaseValue(eo[1]);
	if(s1 != NULL) pk.api->ReleaseValue(s1);
	if(s2 != NULL) pk.api->ReleaseValue(s2);
	if(pred != NULL) pk.api->ReleaseValue(pred);
	if(frame != NULL) pk.api->ReleaseValue(frame);
	if(lg != NULL) pk.api->ReleaseValue(lg);
	return r;
}

/*
 * pk_recognise on a thread of its own with a stack to spare: ONNX
 * Runtime works on the caller's, and the emulator's are small (as for
 * the voices, speechkokoro.c).
 */
typedef struct PKjob PKjob;
struct PKjob {
	const char	*root;
	const char	*model;
	const float	*x;
	long	n;
	char	*text;
	int	ntext;
	double	*conf;
	int	r;
};

static void*
pk_thread(void *a)
{
	PKjob *j = a;

	j->r = pk_recognise(j->root, j->model, j->x, j->n, j->text, j->ntext, j->conf);
	return NULL;
}

static int
pk_hear(const char *root, const char *model, const float *x, long n, char *text, int ntext, double *conf)
{
	PKjob j = { root, model, x, n, text, ntext, conf, -1 };
	pthread_attr_t at;
	pthread_t t;

	text[0] = 0;
	*conf = 0;
	pthread_attr_init(&at);
	pthread_attr_setstacksize(&at, 8*1024*1024);
	if(pthread_create(&t, &at, pk_thread, &j) != 0){
		pthread_attr_destroy(&at);
		return pk_fail("%s", "cannot start a thread to recognise on");
	}
	pthread_attr_destroy(&at);
	pthread_join(t, NULL);
	return j.r;
}

/* the model let go, if one is held */
static void
pk_drop(void)
{
	if(pk.api != NULL && pk.enc != NULL)
		pk_unload();
}

/* whether the model named is the one loaded */
static int
pk_isloaded(const char *model)
{
	return pk.enc != NULL && strcmp(pk.loaded, model) == 0;
}

#ifdef PARAKEET_MAIN
#include <time.h>
/* parakeet root model file.wav...: the words of each (16 kHz, 16-bit, one channel), and the time taken */
int
main(int argc, char **argv)
{
	int i;

	if(argc < 4){
		fprintf(stderr, "usage: parakeet root model file.wav...\n");
		return 2;
	}
	for(i = 3; i < argc; i++){
		FILE *f = fopen(argv[i], "rb");
		short *s;
		float *x;
		long n, j;
		char text[4096];
		double conf;
		struct timespec a, b;

		if(f == NULL){
			fprintf(stderr, "parakeet: cannot open %s\n", argv[i]);
			return 1;
		}
		fseek(f, 0, SEEK_END);
		n = (ftell(f) - 44) / 2;
		fseek(f, 44, SEEK_SET);
		s = malloc(n * sizeof(short));
		x = malloc(n * sizeof(float));
		if(fread(s, sizeof(short), n, f) != (size_t)n){
			fprintf(stderr, "parakeet: short read of %s\n", argv[i]);
			return 1;
		}
		fclose(f);
		for(j = 0; j < n; j++)
			x[j] = s[j] / 32768.0f;
		clock_gettime(CLOCK_MONOTONIC, &a);
		if(pk_hear(argv[1], argv[2], x, n, text, sizeof text, &conf) < 0){
			fprintf(stderr, "parakeet: %s\n", pk_why());
			return 1;
		}
		clock_gettime(CLOCK_MONOTONIC, &b);
		fprintf(stderr, "%.2f s of sound in %.2f s, confidence %.2f\n", n/(double)PKrate,
			(b.tv_sec - a.tv_sec) + (b.tv_nsec - a.tv_nsec)/1e9, conf);
		printf("%s\n", text);
		free(s);
		free(x);
	}
	return 0;
}
#endif
