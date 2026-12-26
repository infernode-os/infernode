/*
 * devspeech.c -- a speech engine in the emulator: speech(4)'s engine
 * contract, served as #W, so speech9p has an engine on a machine with
 * nothing else (a phone) and needs no host program.
 *
 *	ctl	start, end, cancel: an utterance; voice v, lang l, model m,
 *		hint words.
 *		read: name native, rate (tts's), stt and tts (what is built
 *		in, or none), the model and whether it is loaded, the voice,
 *		the language, and counts
 *	audio	the utterance's sound, written between start and end:
 *		16 kHz, mono, 16-bit little-endian
 *	text	records, a line each, to every reader from its open on:
 *		final confidence=N words, or error reason
 *	tts	write text, then read its sound on the same open file to end
 *		of file: 16 kHz, mono, 16-bit little-endian; the reads follow
 *		on from the write whatever their offset
 *	voices	a voice a line
 *
 * Recognition is whisper.cpp's (HAVE_WHISPER), on the utterance at its
 * end, in a kproc of its own, so end returns at once and the final
 * comes when it is done; finals only.  Synthesis is flite's
 * (HAVE_FLITE), on the writer's own call.  Built without either, the
 * device is there and says so: ctl reads stt none or tts none, an
 * utterance's end gives "error no recogniser built in", a write of tts
 * is refused.  With $INFERNODE_SPEECH_FAKE set when the emulator starts
 * (for tests), tts is a tone, 100 ms for each byte written, whatever
 * is built in, and ctl reads tts fake.
 *
 * A model is named, never given as a path: m is a file of
 * /lib/speech/models (under the emulator's root), a name of letters,
 * digits, '.', '-' and '_', so whoever holds ctl cannot have the
 * device read anything else.  It is loaded at the first utterance
 * after it is set.
 *
 * Nothing here waits holding a lock: the kproc sleeps on a Rendez for
 * work; a reader of text sleeps in its own queue (qio), killable.
 *
 * A tts file's sound is its Said's, under the Said's lock: several
 * Progs may read and write one open file at once.  A write makes the
 * new sound first and then puts it in the old one's place (setsaid);
 * a read copies under the lock, so the sound it copies from is not
 * freed nor its length changed beneath it.
 */

#ifdef _WIN32
/*
 * flite's headers include <windows.h>, which has to come before the
 * emulator's own: both have a Sleep and an Unknown (as in emu/Nt/os.c)
 */
#define Unknown win_Unknown
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#undef Unknown
#endif
#include "dat.h"
#include "fns.h"
#include "error.h"

#ifdef _WIN32
/* a path here is UTF-8, which Windows' own access does not take (emu/Nt/os.c) */
extern int utfaccess(char*, int);
#define access	utfaccess
#ifndef R_OK
#define R_OK	4
#endif
#endif

#ifdef HAVE_WHISPER
#include <whisper.h>
#endif
#ifdef HAVE_FLITE
/*
 * Where up is a macro (emu.h on Android: getup()), it is put aside for
 * flite's headers, which have a field of that name (cst_rateconv.up).
 */
#pragma push_macro("up")
#undef up
#include <flite/flite.h>
#pragma pop_macro("up")
extern cst_voice *register_cmu_us_slt(const char *voxdir);
extern cst_voice *register_cmu_us_rms(const char *voxdir);
extern cst_voice *register_cmu_us_awb(const char *voxdir);
extern cst_voice *register_cmu_us_kal16(const char *voxdir);
#endif
#if defined(HAVE_ONNX) && defined(HAVE_FLITE)
/*
 * the onnx backend: Kokoro's voices, where ONNX Runtime's header was
 * found at build time; whether the library and a voice are there is
 * found out when one is asked for (speechkokoro.c)
 */
#define KOKORO
#include "speechkokoro.c"
#endif
#ifdef HAVE_ONNX
/*
 * and its recogniser: Parakeet, for a model whose name ends .onnx
 * (speechparakeet.c); any other model is whisper's
 */
#define PARAKEET
#include "speechparakeet.c"
#endif

enum {
	Qdir = 0,
	Qctl,
	Qaudio,
	Qtext,
	Qtts,
	Qvoices,

	Rate	= 16000,
	Maxsecs	= 60,			/* an utterance, at most */
	Maxutter	= Rate*Maxsecs,	/* samples */
	Maxtts	= 4096,			/* bytes of text to say at once */
	Textq	= 64*1024,		/* a reader's records not yet read */
	Namelen	= 64,
	Hintlen		= 128,
	Pktext		= 4096,	/* the words of one utterance, at most */
	Pkpool		= 3072UL*1024*1024,	/* the main pool's limit once a Parakeet model is wanted */
	Minctx		= 512,	/* the encoder's frames (20 ms each), at least */
	Ctxmargin	= 64,	/* and beyond the utterance's own */
};

static
Dirtab speechtab[] = {
	".",		{Qdir, 0, QTDIR},	0,	0555,
	"ctl",		{Qctl},			0,	0666,
	"audio",	{Qaudio},		0,	0222,
	"text",		{Qtext},		0,	0444,
	"tts",		{Qtts},			0,	0666,
	"voices",	{Qvoices},		0,	0444,
};

typedef struct Reader Reader;
struct Reader {
	Queue	*q;
	Reader	*next;
};

/* what a tts file holds: the sound of what was written to it */
typedef struct Said Said;
struct Said {
	QLock	l;		/* pcm, n, rate and pos: a read beside a write of the same file */
	short	*pcm;
	long	n;		/* samples */
	int	rate;
	long	pos;		/* bytes read: reads follow on from the write, whatever its offset */
};

static struct {
	QLock	l;		/* the settings and the utterance */
	int	active;		/* between start and end */
	short	*pcm;		/* the utterance */
	long	npcm;
	char	voice[Namelen];
	char	lang[16];
	char	hint[Hintlen];	/* said before, to the recogniser: words it may hear */
	char	model[Namelen];
	int	modelset;	/* model changed: load it at the next utterance */
	long	utterances;
	long	finals;

	Lock	rl;		/* the readers of text */
	Reader	*readers;

	Lock	wl;		/* the recogniser's work */
	Rendez	wr;
	short	*job;		/* an utterance waiting to be recognised */
	long	njob;
	int	working;	/* the kproc runs */

	QLock	tl;		/* synthesis, one at a time */
	char	ttswhy[256];	/* why the voice set was not used the last time, if it was not */
	vlong	ttsmade;	/* ms spent making the voice set's speech (a fetched voice) */
	vlong	ttsspoke;	/* ms of sound that gave */
	int	ttswarm;	/* a fetched voice has spoken once */
#ifdef HAVE_WHISPER
	struct whisper_context	*wctx;
	char	loaded[Namelen];
#endif
#ifdef HAVE_FLITE
	int	fliteup;
#endif
	int	pkroom;		/* the main pool has been given room for a Parakeet model */
	int	warm;		/* the model is to be loaded before there is anything to recognise */
	int	voicewarming;	/* the voice's model has been set loading */
	int	fake;		/* $INFERNODE_SPEECH_FAKE: tts is a tone */
} sp;

static char *voicenames[] = {
#ifdef HAVE_FLITE
	"slt", "rms", "awb", "kal16",
#endif
	nil
};

static int
safename(char *s, int max)
{
	int i;

	if(s == nil || s[0] == 0 || strlen(s) >= max)
		return 0;
	if(strcmp(s, ".") == 0 || strcmp(s, "..") == 0)
		return 0;
	for(i = 0; s[i]; i++)
		if(!(s[i] >= 'a' && s[i] <= 'z' || s[i] >= 'A' && s[i] <= 'Z' ||
		     s[i] >= '0' && s[i] <= '9' || s[i] == '.' || s[i] == '-' || s[i] == '_'))
			return 0;
	return 1;
}

static int
isvoice(char *v)
{
	int i;

	for(i = 0; voicenames[i] != nil; i++)
		if(strcmp(voicenames[i], v) == 0)
			return 1;
#ifdef KOKORO
	if(safename(v, Namelen) && kk_isvoice(rootdir, v))
		return 1;
#endif
	return 0;
}

/* the rate of the sound the voice set will make */
static int
voicerate(char *v)
{
#ifdef KOKORO
	if(sp.ttswhy[0] == 0 && kk_isvoice(rootdir, v))
		return 2 * KKrate;
#endif
	USED(v);
	return Rate;
}

/* a record to every reader of text */
static void
post(char *rec)
{
	Reader *r;
	int n;

	n = strlen(rec);
	lock(&sp.rl);
	for(r = sp.readers; r != nil; r = r->next){
		qproduce(r->q, rec, n);
		qproduce(r->q, "\n", 1);
	}
	unlock(&sp.rl);
}

static void
speechinit(void)
{
	kstrcpy(sp.lang, "en", sizeof sp.lang);
	kstrcpy(sp.model, "ggml-base.en.bin", sizeof sp.model);
	sp.modelset = 1;
#ifdef HAVE_FLITE
	kstrcpy(sp.voice, "slt", sizeof sp.voice);
#endif
	sp.fake = getenv("INFERNODE_SPEECH_FAKE") != nil;	/* Flawfinder: ignore — only its presence is read */
}

static Chan*
speechattach(char *spec)
{
	return devattach('W', spec);
}

static Walkqid*
speechwalk(Chan *c, Chan *nc, char **name, int nname)
{
	return devwalk(c, nc, name, nname, speechtab, nelem(speechtab), devgen);
}

static int
speechstat(Chan *c, uchar *db, int n)
{
	return devstat(c, db, n, speechtab, nelem(speechtab), devgen);
}

static Chan*
speechopen(Chan *c, int omode)
{
	Reader *r;

	c = devopen(c, omode, speechtab, nelem(speechtab), devgen);
	switch((ulong)c->qid.path){
	case Qtext:
		r = malloc(sizeof *r);
		if(r == nil)
			error(Enomem);
		r->q = qopen(Textq, 0, nil, nil);
		if(r->q == nil){
			free(r);
			error(Enomem);
		}
		lock(&sp.rl);
		r->next = sp.readers;
		sp.readers = r;
		unlock(&sp.rl);
		c->aux = r;
		break;
	case Qtts:
		c->aux = mallocz(sizeof(Said), 1);
		if(c->aux == nil)
			error(Enomem);
		break;
	}
	return c;
}

static void
speechclose(Chan *c)
{
	Reader *r, **l;
	Said *s;

	if((c->flag & COPEN) == 0)
		return;
	switch((ulong)c->qid.path){
	case Qtext:
		r = c->aux;
		if(r == nil)
			break;
		lock(&sp.rl);
		for(l = &sp.readers; *l != nil; l = &(*l)->next)
			if(*l == r){
				*l = r->next;
				break;
			}
		unlock(&sp.rl);
		qfree(r->q);
		free(r);
		c->aux = nil;
		break;
	case Qtts:
		s = c->aux;
		if(s != nil){
			free(s->pcm);
			free(s);
			c->aux = nil;
		}
		break;
	}
}

/*
 * Recognition
 */

#ifdef HAVE_WHISPER
static void
quiet(enum ggml_log_level level, const char *text, void *a)
{
	USED(level); USED(text); USED(a);
}

#ifdef _WIN32
/*
 * On Windows whisper.cpp is a DLL beside the emulator, loaded when first
 * wanted (build-speech-windows.ps1 says why).  Calling into one that is
 * not there, or an instruction the processor has not, would end the
 * emulator: why it cannot be used, or nil.
 */
static char*
nowhisper(void)
{
	if(!IsProcessorFeaturePresent(40))	/* PF_AVX2_INSTRUCTIONS_AVAILABLE */
		return "recognition needs a processor with AVX2";
	if(LoadLibraryExW(L"infernode-whisper.dll", NULL, LOAD_LIBRARY_SEARCH_APPLICATION_DIR|LOAD_LIBRARY_SEARCH_SYSTEM32) == NULL)
		return "no recogniser: infernode-whisper.dll is not beside the emulator";
	return nil;
}
#else
#define nowhisper()	nil
#endif

/* the model named, loaded if it is not; nil, and why, if it cannot be */
static char*
loadmodel(void)
{
	char path[MAXROOT+128], model[Namelen];
	struct whisper_context_params cp;
	struct whisper_context *ctx;
	char *why;
	int set;

	qlock(&sp.l);
	set = sp.modelset;
	sp.modelset = 0;
	kstrcpy(model, sp.model, sizeof model);
	qunlock(&sp.l);
	if(!set && sp.wctx != nil)
		return nil;
	if(sp.wctx != nil && strcmp(sp.loaded, model) == 0)
		return nil;
	if((why = nowhisper()) != nil)
		return why;
	snprint(path, sizeof path, "%s/lib/speech/models/%s", rootdir, model);
#ifdef PARAKEET
	pk_drop();	/* one recogniser's model at a time */
#endif
	whisper_log_set(quiet, nil);
	cp = whisper_context_default_params();
	ctx = whisper_init_from_file_with_params(path, cp);
	if(ctx == nil)
		return "no model";
	if(sp.wctx != nil)
		whisper_free(sp.wctx);
	sp.wctx = ctx;
	kstrcpy(sp.loaded, model, sizeof sp.loaded);
	return nil;
}

static void
recognise(short *pcm, long n)
{
	struct whisper_full_params p;
	float *f;
	char *rec, *e, lang[16], hint[Hintlen];
	int ns, nt, i, j, k, len;
	whisper_token eot;
	double psum;
	long ptok;

	if((e = loadmodel()) != nil){
		char buf[160];
		qlock(&sp.l);
		snprint(buf, sizeof buf, "error %s: %s (lib/speech/models)", e, sp.model);
		qunlock(&sp.l);
		post(buf);
		return;
	}
	f = malloc(n * sizeof(float));
	if(f == nil){
		post("error out of memory");
		return;
	}
	for(i = 0; i < n; i++)
		f[i] = pcm[i] / 32768.0f;
	qlock(&sp.l);
	kstrcpy(lang, sp.lang, sizeof lang);
	kstrcpy(hint, sp.hint, sizeof hint);
	qunlock(&sp.l);
	p = whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
	p.print_progress = false;
	p.print_realtime = false;
	p.print_timestamps = false;
	p.print_special = false;
	p.no_timestamps = true;
	p.single_segment = false;
	p.language = lang;
	p.n_threads = 4;
	/*
	 * the hint is given as what was said before: whisper spells a name
	 * it does not know (a wake phrase's) as the hint does
	 */
	if(hint[0] != 0)
		p.initial_prompt = hint;
	/*
	 * whisper encodes thirty seconds whatever is said (1500 frames of
	 * 20 ms); a command is two.  The encoder is given the utterance's
	 * length and a margin, not less than Minctx (ten seconds): on a
	 * phone that is most of the wait between the last word and the
	 * words appearing.  With less than ten seconds (256, 384 frames)
	 * whisper now and then said a command twice or ran on for seconds;
	 * at 512 it heard as well as at 1500 and in a third of the time.
	 */
	{
		int ctx;

		ctx = n / 320 + Ctxmargin;
		if(ctx < Minctx)
			ctx = Minctx;
		if(ctx < 1500)
			p.audio_ctx = ctx;
	}
	if(whisper_full(sp.wctx, p, f, n) != 0){
		free(f);
		post("error the recogniser failed");
		return;
	}
	free(f);
	ns = whisper_full_n_segments(sp.wctx);
	eot = whisper_token_eot(sp.wctx);
	len = 64;
	for(i = 0; i < ns; i++)
		len += strlen(whisper_full_get_segment_text(sp.wctx, i)) + 1;
	rec = malloc(len);
	if(rec == nil){
		post("error out of memory");
		return;
	}
	psum = 0;
	ptok = 0;
	for(i = 0; i < ns; i++){
		nt = whisper_full_n_tokens(sp.wctx, i);
		for(j = 0; j < nt; j++)
			if(whisper_full_get_token_id(sp.wctx, i, j) < eot){
				psum += whisper_full_get_token_p(sp.wctx, i, j);
				ptok++;
			}
	}
	k = snprint(rec, len, "final confidence=%.2f", ptok > 0 ? psum/ptok : 0.0);
	for(i = 0; i < ns; i++){
		const char *t = whisper_full_get_segment_text(sp.wctx, i);
		/* a line each record: the words with no newline, one space apart */
		for(; *t; t++){
			int ch = *t == '\n' || *t == '\r' || *t == '\t' ? ' ' : *t;
			if(ch == ' ' && rec[k-1] == ' ')
				continue;
			if(k < len - 1)
				rec[k++] = ch;
		}
		if(k < len - 1 && rec[k-1] != ' ')
			rec[k++] = ' ';
	}
	while(k > 0 && rec[k-1] == ' ')
		k--;
	rec[k] = 0;
	/* "final confidence=N" and a space before the words */
	post(rec);
	free(rec);
	qlock(&sp.l);
	sp.finals++;
	qunlock(&sp.l);
}
#endif

#ifdef PARAKEET
/*
 * Room for a Parakeet model, and for one recogniser's model only.
 *
 * Where the C library's malloc is the emulator's (Linux, macOS), ONNX
 * Runtime takes the model's memory from the main pool, and this model
 * is larger than that pool's 512 MB: "bad_alloc" at its load.  The
 * pool's limit is only a count (its arenas are mapped as they are
 * needed), so it is raised once, when such a model is first wanted.
 *
 * Whisper's model is let go: with both loaded a phone's app held
 * 2.3 GB (Galaxy A55, base.en and Parakeet).
 */
static void
pkroom(void)
{
	if(!sp.pkroom){
		poolsetsize("main", Pkpool);
		sp.pkroom = 1;
	}
#ifdef HAVE_WHISPER
	if(sp.wctx != nil){
		whisper_free(sp.wctx);
		sp.wctx = nil;
		sp.loaded[0] = 0;
	}
#endif
}

static void
recognisepk(short *pcm, long n)
{
	char model[Namelen], *text, *rec;
	float *f;
	double conf;
	long i;

	qlock(&sp.l);
	kstrcpy(model, sp.model, sizeof model);
	sp.modelset = 0;
	qunlock(&sp.l);
	f = malloc(n * sizeof(float));
	text = malloc(Pktext);
	rec = malloc(Pktext + 64);
	if(f == nil || text == nil || rec == nil){
		free(f);
		free(text);
		free(rec);
		post("error out of memory");
		return;
	}
	for(i = 0; i < n; i++)
		f[i] = pcm[i] / 32768.0f;
	if(!pk_isloaded(model))
		pkroom();
	if(pk_hear(rootdir, model, f, n, text, Pktext, &conf) < 0){
		snprint(rec, Pktext + 64, "error %s: %s (lib/speech/models)", pk_why(), model);
		post(rec);
	}else{
		snprint(rec, Pktext + 64, "final confidence=%.2f %s", conf, text);
		post(rec);
		qlock(&sp.l);
		sp.finals++;
		qunlock(&sp.l);
	}
	free(f);
	free(text);
	free(rec);
}
#endif

/* whether the model set is the onnx backend's */
static int
onnxmodel(void)
{
#ifdef PARAKEET
	int r;

	qlock(&sp.l);
	r = pk_ismodel(sp.model);
	qunlock(&sp.l);
	return r;
#else
	return 0;
#endif
}

static int
haswork(void *a)
{
	USED(a);
	return sp.job != nil || sp.warm;
}

/*
 * The model set, loaded while the user is still speaking: the first
 * utterance after a start does not then wait for it (4.4 s for
 * Parakeet's and 0.8 s for whisper's base.en on a Galaxy A55).  What
 * goes wrong is said when there is an utterance to say it about.
 */
static void
warm(void)
{
#ifdef PARAKEET
	if(onnxmodel()){
		char model[Namelen], text[8];
		double conf;

		qlock(&sp.l);
		kstrcpy(model, sp.model, sizeof model);
		qunlock(&sp.l);
		if(!pk_isloaded(model)){
			pkroom();
			pk_hear(rootdir, model, nil, 0, text, sizeof text, &conf);
		}
		return;
	}
#endif
#ifdef HAVE_WHISPER
	loadmodel();
#endif
}

static void
worker(void *a)
{
	short *pcm;
	long n;

	USED(a);
	for(;;){
		int w;

		Sleep(&sp.wr, haswork, nil);
		lock(&sp.wl);
		pcm = sp.job;
		n = sp.njob;
		sp.job = nil;
		w = sp.warm;
		sp.warm = 0;
		unlock(&sp.wl);
		if(w)
			warm();
		if(pcm == nil)
			continue;
#ifdef PARAKEET
		if(onnxmodel()){
			recognisepk(pcm, n);
			free(pcm);
			continue;
		}
#endif
#ifdef HAVE_WHISPER
		recognise(pcm, n);
#else
		USED(n);
		post("error no recogniser for this model (the emulator was built without whisper.cpp)");
#endif
		free(pcm);
	}
}

/* the utterance ended: to the recogniser */
static void
ended(short *pcm, long n)
{
	int start;

#if !defined(HAVE_WHISPER) && !defined(PARAKEET)
	free(pcm);
	USED(n);
	post("error no recogniser built in (the emulator was built without whisper.cpp)");
	return;
#endif
	lock(&sp.wl);
	if(sp.job != nil){
		unlock(&sp.wl);
		free(pcm);
		post("error the recogniser is busy");
		return;
	}
	sp.job = pcm;
	sp.njob = n;
	start = !sp.working;
	sp.working = 1;
	unlock(&sp.wl);
	if(start)
		kproc("speechrec", worker, nil, 0);
	Wakeup(&sp.wr);
}

#ifdef KOKORO
static void fliteup(void);

/*
 * The voice made ready as well: a question spoken is answered aloud,
 * and the first answer after the app starts waited 4.2 s for a neural
 * voice's model where a later one waited 1.8 (Galaxy A55).  A word is
 * made and thrown away, which loads the model, the voice and the
 * dictionary.  Its own process: the recogniser's is not kept from the
 * utterance by it.
 */
static void
voicewarm(void *a)
{
	char voice[Namelen];
	short *pcm;
	long n;

	USED(a);
	qlock(&sp.l);
	kstrcpy(voice, sp.voice, sizeof voice);
	qunlock(&sp.l);
	qlock(&sp.tl);
	fliteup();
	if(!sp.ttswarm && kk_isvoice(rootdir, voice) && kk_say(rootdir, voice, "Ready.", &pcm, &n) == 0){
		(free)(pcm);
		sp.ttswarm = 1;
	}
	sp.voicewarming = 0;
	qunlock(&sp.tl);
}
#endif

/* the microphone opened: the model made ready meanwhile */
static void
warmstart(void)
{
	int start;

#ifdef KOKORO
	if(!sp.ttswarm && !sp.voicewarming){
		sp.voicewarming = 1;
		kproc("speechvoice", voicewarm, nil, 0);
	}
#endif

#if defined(HAVE_WHISPER) || defined(PARAKEET)
	lock(&sp.wl);
	sp.warm = 1;
	start = !sp.working;
	sp.working = 1;
	unlock(&sp.wl);
	if(start)
		kproc("speechrec", worker, nil, 0);
	Wakeup(&sp.wr);
#else
	USED(start);
#endif
}

/*
 * Synthesis
 */

#ifdef HAVE_FLITE
static cst_voice *flitevoices[nelem(voicenames)];

/* called with sp.tl held */
static void
fliteup(void)
{
	if(sp.fliteup)
		return;
	/* in voicenames' order */
	flite_init();
	flitevoices[0] = register_cmu_us_slt(nil);
	flitevoices[1] = register_cmu_us_rms(nil);
	flitevoices[2] = register_cmu_us_awb(nil);
	flitevoices[3] = register_cmu_us_kal16(nil);
	sp.fliteup = 1;
#ifdef KOKORO
	kk_flite = flitevoices[0];	/* its text analysis is the onnx backend's too */
#endif
}
#endif

/*
 * A tts file's new sound, in the place of the one it had.  The old is
 * freed only once no read can be copying from it: a read holds s->l
 * from finding the length to the end of its copy.
 */
static void
setsaid(Said *s, short *pcm, long n, int rate)
{
	short *old;

	qlock(&s->l);
	old = s->pcm;
	s->pcm = pcm;
	s->n = n;
	s->rate = rate;
	s->pos = 0;
	qunlock(&s->l);
	free(old);
}

/* $INFERNODE_SPEECH_FAKE: a 440 Hz square wave, 100 ms a byte of text */
static void
fakesay(Said *s, char *text)
{
	short *pcm;
	long n, j;

	n = (long)strlen(text) * (Rate / 10);
	pcm = malloc(n * sizeof(short) + 1);
	if(pcm == nil)
		error(Enomem);
	for(j = 0; j < n; j++)
		pcm[j] = (j / (Rate / 880)) & 1 ? -8000 : 8000;
	setsaid(s, pcm, n, Rate);
}

static void
say(Said *s, char *text)
{
#ifdef HAVE_FLITE
	cst_voice *v;
	cst_wave *w;
	char voice[Namelen];
	short *out;
	long nout;
	int i;
#endif

	if(sp.fake){
		fakesay(s, text);
		return;
	}
#ifdef HAVE_FLITE
	qlock(&sp.l);
	kstrcpy(voice, sp.voice, sizeof voice);
	qunlock(&sp.l);
	qlock(&sp.tl);
	if(waserror()){
		qunlock(&sp.tl);
		nexterror();
	}
	fliteup();
#ifdef KOKORO
	if(kk_isvoice(rootdir, voice)){
		short *pcm;
		long n;
		vlong t0;

		t0 = osusectime();
		if(kk_say(rootdir, voice, text, &pcm, &n) == 0){
			long j;

			/* not the first: that one loads the model as well */
			if(sp.ttswarm){
				sp.ttsmade += (osusectime() - t0) / 1000;
				sp.ttsspoke += (vlong)n * 1000 / KKrate;
			}
			sp.ttswarm = 1;

			/*
			 * its sound is at 24 kHz, which audio(3) does not play:
			 * given out at twice that, each sample and the mean of
			 * it and the next
			 */
			out = malloc(2 * n * sizeof(short) + 1);
			if(out == nil){
				(free)(pcm);
				error(Enomem);
			}
			for(j = 0; j < n; j++){
				out[2*j] = pcm[j];
				out[2*j+1] = j+1 < n ? (pcm[j] + pcm[j+1]) / 2 : pcm[j];
			}
			(free)(pcm);
			setsaid(s, out, 2 * n, 2 * KKrate);
			sp.ttswhy[0] = 0;
			poperror();
			qunlock(&sp.tl);
			return;
		}
		/*
		 * the voice set cannot speak: the first built in does, and
		 * ctl says so and why (never silently, never another machine)
		 */
		snprint(sp.ttswhy, sizeof sp.ttswhy, "voice %s: %s; using %s", voice, kk_why(), voicenames[0]);
		kstrcpy(voice, voicenames[0], sizeof voice);
	}
#endif
	v = nil;
	for(i = 0; voicenames[i] != nil; i++)
		if(strcmp(voicenames[i], voice) == 0)
			v = flitevoices[i];
	if(v == nil)
		error("no such voice");
	w = flite_text_to_wave(text, v);
	if(w == nil)
		error("the synthesiser failed");
	if(cst_wave_sample_rate(w) != Rate)
		cst_wave_resample(w, Rate);
	nout = cst_wave_num_samples(w);
	out = malloc(nout * sizeof(short) + 1);
	if(out == nil){
		delete_wave(w);
		error(Enomem);
	}
	memmove(out, cst_wave_samples(w), nout * sizeof(short));
	delete_wave(w);
	setsaid(s, out, nout, Rate);
	poperror();
	qunlock(&sp.tl);
#else
	USED(s); USED(text);
	error("no synthesiser built in (the emulator was built without flite)");
#endif
}

/*
 * The files
 */

static long
speechread(Chan *c, void *va, long n, vlong off)
{
	char buf[512];
	int k, i;
	Said *s;
	long nb;

	switch((ulong)c->qid.path){
	case Qdir:
		return devdirread(c, va, n, speechtab, nelem(speechtab), devgen);
	case Qctl:
		qlock(&sp.l);
		k = snprint(buf, sizeof buf, "name native\nrate %d\n", Rate);
#if defined(HAVE_WHISPER) || defined(PARAKEET)
		{
			int loaded = 0;
#ifdef HAVE_WHISPER
			k += snprint(buf+k, sizeof buf-k, "stt whisper\n");
			loaded = sp.wctx != nil && strcmp(sp.loaded, sp.model) == 0;
#endif
#ifdef PARAKEET
			k += snprint(buf+k, sizeof buf-k, "stt onnx\n");
			if(pk_ismodel(sp.model))
				loaded = pk_isloaded(sp.model);
#endif
			k += snprint(buf+k, sizeof buf-k, "model %s %s\n", sp.model, loaded ? "loaded" : "not loaded");
		}
#else
		k += snprint(buf+k, sizeof buf-k, "stt none\n");
#endif
#ifdef HAVE_FLITE
		k += snprint(buf+k, sizeof buf-k, "tts flite\nvoice %s\n", sp.voice);
#ifdef KOKORO
		k += snprint(buf+k, sizeof buf-k, "tts onnx\n");
#endif
		k += snprint(buf+k, sizeof buf-k, "ttsrate %d\n", voicerate(sp.voice));
		if(sp.ttsspoke >= 1000)
			k += snprint(buf+k, sizeof buf-k, "ttspace %lld\n", sp.ttsmade * 100 / sp.ttsspoke);
		if(sp.ttswhy[0] != 0)
			k += snprint(buf+k, sizeof buf-k, "%s\n", sp.ttswhy);
#else
		if(!sp.fake)
			k += snprint(buf+k, sizeof buf-k, "tts none\n");
#endif
		if(sp.fake)
			k += snprint(buf+k, sizeof buf-k, "tts fake\n");
		k += snprint(buf+k, sizeof buf-k, "lang %s\nutterances %ld\nfinals %ld\n",
			sp.lang, sp.utterances, sp.finals);
		if(sp.hint[0] != 0)
			k += snprint(buf+k, sizeof buf-k, "hint %s\n", sp.hint);
		qunlock(&sp.l);
		USED(k);
		return readstr(off, va, n, buf);
	case Qvoices:
		k = 0;
		buf[0] = 0;
		for(i = 0; voicenames[i] != nil; i++)
			k += snprint(buf+k, sizeof buf-k, "%s\n", voicenames[i]);
#ifdef KOKORO
		kk_voices(rootdir, buf+k, sizeof buf-k);
#endif
		return readstr(off, va, n, buf);
	case Qtext:
		return qread(((Reader*)c->aux)->q, va, n);
	case Qtts:
		/*
		 * under the Said's lock: a write of the same file by another
		 * Prog replaces the sound, and without it this copied from
		 * the freed one, or past the end of a shorter new one
		 */
		s = c->aux;
		qlock(&s->l);
		nb = s->n * sizeof(short);
		if(n < 0 || s->pos >= nb)
			n = 0;
		else if(n > nb - s->pos)
			n = nb - s->pos;
		if(n > 0){
			memmove(va, (uchar*)s->pcm + s->pos, n);
			s->pos += n;
		}
		qunlock(&s->l);
		return n;
	case Qaudio:
		error("audio is written");
	}
	error(Egreg);
	return 0;
}

static int
hintword(char *s)
{
	if(*s == 0)
		return 0;
	for(; *s; s++)
		if(!(*s >= 'a' && *s <= 'z') && !(*s >= 'A' && *s <= 'Z') && !(*s >= '0' && *s <= '9') && *s != '.')
			return 0;
	return 1;
}

static long
ctlwrite(char *a, long n)
{
	Cmdbuf *cb;
	short *pcm;
	long np;
	int warmup;

	cb = parsecmd(a, n);
	if(waserror()){
		free(cb);
		nexterror();
	}
	if(cb->nf < 1)
		error(Ebadctl);
	pcm = nil;
	np = 0;
	warmup = 0;
	qlock(&sp.l);
	if(waserror()){
		qunlock(&sp.l);
		nexterror();
	}
	if(strcmp(cb->f[0], "start") == 0){
#if defined(HAVE_WHISPER) || defined(PARAKEET)
		/* nothing can be made of what is heard: said now, not after the user has spoken */
		{
			char path[MAXROOT+128];
			snprint(path, sizeof path, "%s/lib/speech/models/%s", rootdir, sp.model);
			if(access(path, R_OK) < 0)	/* Flawfinder: ignore — a message for the user; the model is opened, and checked, when loaded */
				error("no recognition model: fetch one in Settings, Speech");
#ifdef HAVE_WHISPER
			{
				char *why;

				/* a model of the onnx backend's is not whisper's to run */
#ifdef PARAKEET
				if(!pk_ismodel(sp.model))
#endif
				if((why = nowhisper()) != nil)
					error(why);
			}
#endif
		}
#endif
		if(sp.pcm == nil){
			sp.pcm = malloc(Maxutter * sizeof(short));
			if(sp.pcm == nil)
				error(Enomem);
		}
		sp.npcm = 0;
		sp.active = 1;
		sp.utterances++;
		warmup = 1;
	}else if(strcmp(cb->f[0], "end") == 0){
		if(sp.active){
			sp.active = 0;
			np = sp.npcm;
			pcm = malloc(np * sizeof(short) + 1);
			if(pcm == nil)
				error(Enomem);
			memmove(pcm, sp.pcm, np * sizeof(short));
		}
	}else if(strcmp(cb->f[0], "warm") == 0){
		/* the models made ready with nothing yet to hear or say */
		warmup = 1;
	}else if(strcmp(cb->f[0], "cancel") == 0){
		sp.active = 0;
		sp.npcm = 0;
	}else if(cb->nf == 2 && strcmp(cb->f[0], "voice") == 0){
		if(!isvoice(cb->f[1]))
			error("no such voice");
		if(strcmp(sp.voice, cb->f[1]) != 0)
			sp.ttsmade = sp.ttsspoke = 0;
		kstrcpy(sp.voice, cb->f[1], sizeof sp.voice);
		sp.ttswhy[0] = 0;
	}else if(cb->nf == 2 && strcmp(cb->f[0], "lang") == 0){
		if(!safename(cb->f[1], sizeof sp.lang))
			error("a language is a name");
		kstrcpy(sp.lang, cb->f[1], sizeof sp.lang);
	}else if(cb->nf == 2 && strcmp(cb->f[0], "model") == 0){
		if(!safename(cb->f[1], sizeof sp.model))
			error("a model is a name in /lib/speech/models");
		kstrcpy(sp.model, cb->f[1], sizeof sp.model);
		sp.modelset = 1;
	}else if(strcmp(cb->f[0], "hint") == 0){
		char h[Hintlen];
		int i, k;

		/* hint alone: none; else words of letters, digits and stops */
		k = 0;
		h[0] = 0;
		for(i = 1; i < cb->nf; i++){
			if(!hintword(cb->f[i]) || k + strlen(cb->f[i]) + 2 > sizeof h)
				error("a hint is words of letters, digits and full stops, 127 bytes at most");
			if(k > 0)
				h[k++] = ' ';
			memmove(h+k, cb->f[i], strlen(cb->f[i])+1);
			k += strlen(cb->f[i]);
		}
		kstrcpy(sp.hint, h, sizeof sp.hint);
	}else
		error(Ebadctl);
	poperror();
	qunlock(&sp.l);
	poperror();
	free(cb);
	if(warmup)
		warmstart();
	if(pcm != nil)
		ended(pcm, np);
	return n;
}

static long
speechwrite(Chan *c, void *va, long n, vlong off)
{
	long k;
	char *t;

	USED(off);
	switch((ulong)c->qid.path){
	case Qctl:
		return ctlwrite(va, n);
	case Qaudio:
		qlock(&sp.l);
		if(sp.active && sp.pcm != nil){
			k = n / sizeof(short);
			if(k > Maxutter - sp.npcm)
				k = Maxutter - sp.npcm;
			memmove(sp.pcm + sp.npcm, va, k * sizeof(short));
			sp.npcm += k;
		}
		qunlock(&sp.l);
		return n;
	case Qtts:
		if(n > Maxtts)
			error("too much to say at once");
		t = malloc(n + 1);
		if(t == nil)
			error(Enomem);
		memmove(t, va, n);
		t[n] = 0;
		if(waserror()){
			free(t);
			nexterror();
		}
		say(c->aux, t);
		poperror();
		free(t);
		return n;
	}
	error(Eperm);
	return 0;
}

Dev speechdevtab = {
	'W',
	"speech",

	speechinit,
	speechattach,
	speechwalk,
	speechstat,
	speechopen,
	devcreate,
	speechclose,
	speechread,
	devbread,
	speechwrite,
	devbwrite,
	devremove,
	devwstat
};
