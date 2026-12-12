/*
 * speechkokoro.c -- the onnx backend of the speech engine (devspeech.c):
 * Kokoro's voices (Apache-2.0 weights) on ONNX Runtime (MIT).
 *
 * Optional twice over.  It is compiled only where ONNX Runtime's C
 * header is found (HAVE_ONNX) and flite is built in (its text analysis
 * says numbers as words and sounds out a word no dictionary has).  And
 * the library itself is opened when a voice is first wanted, never
 * linked: an emulator built with this starts and speaks with flite on a
 * machine that has no libonnxruntime, and kk_why says what is missing.
 * Nothing outside this file knows ONNX Runtime exists.
 *
 * A voice is files in <root>/lib/speech/voices (fetched; none is
 * shipped):
 *	kokoro-v1.0.onnx	the model, shared by every voice
 *	<name>.bin		a voice: 510 rows of 256 floats (bf_isabella.bin)
 * and a pronouncing dictionary, which is shipped, in
 * <root>/lib/speech/dict (or beside the voices):
 *	gb_gold.json, gb_silver.json
 *				the British one (misaki's, Apache-2.0), for
 *				voices whose name begins b; us_gold.json,
 *				us_silver.json for the others (not shipped)
 *
 * Pronunciation follows misaki's English rules (hexgrad/misaki, en.py)
 * without its tagger: a word's DEFAULT entry is used whatever its part
 * of speech (so "read" is always the present).  No espeak-ng.
 *
 * Plain C and the C library only, so that it can be tried outside the
 * emulator: cc -DKOKORO_MAIN -DHAVE_FLITE speechkokoro.c ... (the rig's
 * rig/kokoro-test).
 */

#include <dlfcn.h>
#include <pthread.h>
#include <dirent.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <ctype.h>
#ifdef KOKORO_MAIN
#include <flite/flite.h>
cst_voice *register_cmu_us_slt(const char *voxdir);
#endif
#include "onnxruntime_c_api.h"

enum {
	KKrate	= 24000,	/* the model's sound */
	KKstyle	= 256,
	KKrows	= 510,
	KKmaxtok	= 500,	/* tokens a run, under the model's 510 */
	KKhash	= 1<<18,
	KKthreads	= 4,
};

/*
 * the dictionary: word -> phonemes, from a JSON object of strings and
 * of objects by part of speech (DEFAULT is kept, and "used"'s VBD)
 */
typedef struct KKent KKent;
struct KKent {
	char	*k;
	char	*v;
	KKent	*next;
};
typedef struct KKlex KKlex;
struct KKlex {
	KKent	**h;
	char	*text;		/* the file, cut into strings in place */
};

static unsigned
kk_hash(const char *s)
{
	unsigned h = 2166136261u;
	for(; *s; s++)
		h = (h ^ (unsigned char)*s) * 16777619u;
	return h & (KKhash-1);
}

static void
kk_put(KKlex *l, char *k, char *v)
{
	KKent *e = malloc(sizeof *e);
	unsigned h = kk_hash(k);
	if(e == NULL)
		return;
	e->k = k; e->v = v;
	e->next = l->h[h];
	l->h[h] = e;
}

static char*
kk_get(KKlex *l, const char *k)
{
	KKent *e;
	if(l == NULL || l->h == NULL)
		return NULL;
	for(e = l->h[kk_hash(k)]; e != NULL; e = e->next)
		if(strcmp(e->k, k) == 0)
			return e->v;
	return NULL;
}

/* a JSON string at *pp, unescaped in place; nil if there is none */
static char*
kk_jstr(char **pp)
{
	char *p = *pp, *s, *w;
	while(*p && *p != '"'){
		if(*p == '}' || *p == '{' || *p == 'n')	/* null, or the end */
			return NULL;
		p++;
	}
	if(*p != '"')
		return NULL;
	s = w = ++p;
	while(*p && *p != '"'){
		if(*p == '\\' && p[1]){
			p++;
			switch(*p){
			case 'n': *w++ = '\n'; break;
			case 't': *w++ = '\t'; break;
			default: *w++ = *p; break;	/* \" \\ \/ ; \u does not occur in these files */
			}
			p++;
		}else
			*w++ = *p++;
	}
	if(*p == '"')
		p++;
	*w = 0;
	*pp = p;
	return s;
}

static KKlex*
kk_lexload(const char *path)
{
	FILE *f;
	long n;
	KKlex *l;
	char *p, *k, *v, *tag, *e;

	f = fopen(path, "rb");
	if(f == NULL)
		return NULL;
	fseek(f, 0, SEEK_END);
	n = ftell(f);
	fseek(f, 0, SEEK_SET);
	l = calloc(1, sizeof *l);
	if(l == NULL || (l->text = malloc(n+1)) == NULL || (l->h = calloc(KKhash, sizeof(KKent*))) == NULL){
		fclose(f);
		return NULL;
	}
	if(fread(l->text, 1, n, f) != (size_t)n){
		fclose(f);
		return NULL;
	}
	fclose(f);
	l->text[n] = 0;
	p = strchr(l->text, '{');
	if(p == NULL)
		return l;
	p++;
	for(;;){
		k = kk_jstr(&p);
		if(k == NULL)
			break;
		while(*p == ':' || *p == ' ' || *p == '\n')
			p++;
		if(*p == '{'){
			/* by part of speech */
			p++;
			for(;;){
				while(*p == ' ' || *p == '\n' || *p == ',')
					p++;
				if(*p == '}'){
					p++;
					break;
				}
				tag = kk_jstr(&p);
				if(tag == NULL)
					break;
				while(*p == ':' || *p == ' ')
					p++;
				if(*p == 'n'){		/* null */
					p += 4;
					continue;
				}
				v = kk_jstr(&p);
				if(v == NULL)
					break;
				if(strcmp(tag, "DEFAULT") == 0)
					kk_put(l, k, v);
				else{
					/* word/TAG */
					char *tk = malloc(strlen(k) + strlen(tag) + 2);
					if(tk != NULL){
						sprintf(tk, "%s/%s", k, tag);
						kk_put(l, tk, v);
					}
				}
			}
		}else{
			v = kk_jstr(&p);
			if(v == NULL)
				break;
			kk_put(l, k, v);
		}
		e = strchr(p, ',');
		if(e == NULL)
			break;
		p = e+1;
	}
	return l;
}

/*
 * misaki's rules (en.py).  Phonemes are UTF-8; a "char" below is a code
 * point.
 */
static const char *KKvowels[] = {"A","I","O","Q","W","Y","a","i","u","æ","ɑ","ɒ","ɔ","ə","ɛ","ɜ","ɪ","ʊ","ʌ","ᵻ",NULL};
static const char *KKcons[] = {"b","d","f","h","j","k","l","m","n","p","s","t","v","w","z","ð","ŋ","ɡ","ɹ","ɾ","ʃ","ʒ","ʤ","ʧ","θ",NULL};
#define KKprimary "ˈ"
#define KKsecondary "ˌ"

static int
kk_ulen(const char *s)
{
	unsigned char c = *s;
	if(c < 0x80) return 1;
	if(c < 0xE0) return 2;
	if(c < 0xF0) return 3;
	return 4;
}

static int
kk_in(const char *s, const char **set)
{
	int n = kk_ulen(s), i;
	for(i = 0; set[i] != NULL; i++)
		if((int)strlen(set[i]) == n && memcmp(s, set[i], n) == 0)
			return 1;
	return 0;
}

static int
kk_has(const char *ps, const char *mark)
{
	return strstr(ps, mark) != NULL;
}

static int
kk_hasvowel(const char *ps)
{
	for(; *ps; ps += kk_ulen(ps))
		if(kk_in(ps, KKvowels))
			return 1;
	return 0;
}

/* a stress mark put before the first vowel (restress of a mark at the front) */
static void
kk_markfirst(char *out, int nout, const char *ps, const char *mark)
{
	const char *p;
	for(p = ps; *p; p += kk_ulen(p))
		if(kk_in(p, KKvowels))
			break;
	snprintf(out, nout, "%.*s%s%s", (int)(p-ps), ps, mark, p);
}

/* every mark a replaced by b */
static void
kk_swap(char *out, int nout, const char *ps, const char *a, const char *b)
{
	int la = strlen(a), k = 0;
	while(*ps && k < nout-8){
		if(strncmp(ps, a, la) == 0){
			k += snprintf(out+k, nout-k, "%s", b);
			ps += la;
		}else
			out[k++] = *ps++;
	}
	out[k] = 0;
}

/* apply_stress for the stresses that arise without a tagger: none (-100), 0.5 (a Capital), 2 (CAPITALS) */
enum { KKnone = -100, KKcap = 1, KKcaps = 4 };	/* twice misaki's 0.5 and 2 */

static void
kk_stress(char *out, int nout, const char *ps, int stress)
{
	int marked = kk_has(ps, KKprimary) || kk_has(ps, KKsecondary);
	if(stress == KKcap && !marked && kk_hasvowel(ps))
		kk_markfirst(out, nout, ps, KKsecondary);
	else if(stress == KKcaps && !kk_has(ps, KKprimary) && kk_has(ps, KKsecondary))
		kk_swap(out, nout, ps, KKsecondary, KKprimary);
	else if(stress == KKcaps && !marked && kk_hasvowel(ps))
		kk_markfirst(out, nout, ps, KKprimary);
	else
		snprintf(out, nout, "%s", ps);
}

typedef struct KKg2p KKg2p;
struct KKg2p {
	KKlex	*gold;
	KKlex	*silver;
	int	british;
	/* of the word being looked up */
	const char	*tag;	/* VERB, NOUN, ADJ, VBD or nil: flite's tagger's opinion */
	int	last;		/* nothing follows it before punctuation or the end */
};

static void
kk_lower(char *d, const char *s, int n)
{
	int i;
	for(i = 0; s[i] && i < n-1; i++)
		d[i] = tolower((unsigned char)s[i]);
	d[i] = 0;
}

static int
kk_isupperw(const char *s)
{
	int any = 0;
	for(; *s; s++){
		if(islower((unsigned char)*s))
			return 0;
		if(isupper((unsigned char)*s))
			any = 1;
	}
	return any;
}

static int
kk_islowerw(const char *s)
{
	for(; *s; s++)
		if(isupper((unsigned char)*s))
			return 0;
	return 1;
}

/* a dictionary as misaki grows it: a lower-case word is also known Capitalised, and the other way */
static char*
kk_dict(KKlex *l, const char *w)
{
	char b[128], *v;
	v = kk_get(l, w);
	if(v != NULL || strlen(w) < 2 || strlen(w) >= sizeof b)
		return v;
	if(isupper((unsigned char)w[0]) && kk_islowerw(w+1)){
		kk_lower(b, w, sizeof b);
		return kk_get(l, b);
	}
	if(kk_islowerw(w)){
		snprintf(b, sizeof b, "%s", w);
		b[0] = toupper((unsigned char)b[0]);
		return kk_get(l, b);
	}
	return NULL;
}

static int
kk_ingold(KKg2p *g, const char *w)
{
	return kk_dict(g->gold, w) != NULL;
}

static int
kk_inany(KKg2p *g, const char *w)
{
	return kk_dict(g->gold, w) != NULL || kk_dict(g->silver, w) != NULL;
}

static int
kk_isalphaw(const char *s)
{
	if(*s == 0)
		return 0;
	for(; *s; s++)
		if(!isalpha((unsigned char)*s))
			return 0;
	return 1;
}

static int
kk_known(KKg2p *g, const char *w)
{
	char b[128];
	if(kk_inany(g, w))
		return 1;
	if(!kk_isalphaw(w))
		return 0;
	if(strlen(w) == 1)
		return 1;
	if(strlen(w) < sizeof b && kk_isupperw(w)){
		kk_lower(b, w, sizeof b);
		if(kk_ingold(g, b))
			return 1;
	}
	return kk_isupperw(w+1);
}

/* the letters of a word said one by one (misaki's get_NNP) */
static int
kk_spell(KKg2p *g, char *out, int nout, const char *w)
{
	char l[2], tmp[512], *v, *last;
	int k = 0;
	tmp[0] = 0;
	for(; *w; w++){
		if(!isalpha((unsigned char)*w))
			continue;
		l[0] = toupper((unsigned char)*w); l[1] = 0;
		v = kk_get(g->gold, l);
		if(v == NULL)
			return 0;
		k += snprintf(tmp+k, sizeof tmp-k, "%s", v);
		if(k >= (int)sizeof tmp - 16)
			break;
	}
	if(k == 0)
		return 0;
	/* every stress made secondary, then the last made primary */
	{
		char t2[512];
		kk_swap(t2, sizeof t2, tmp, KKprimary, KKsecondary);
		last = NULL;
		for(v = t2; (v = strstr(v, KKsecondary)) != NULL; v += strlen(KKsecondary))
			last = v;
		if(last != NULL)
			snprintf(out, nout, "%.*s%s%s", (int)(last-t2), t2, KKprimary, last+strlen(KKsecondary));
		else
			snprintf(out, nout, "%s", t2);
	}
	return 1;
}

static int
kk_lookup(KKg2p *g, char *out, int nout, const char *word, int stress)
{
	char b[128], *ps;
	const char *w = word;

	if(strlen(word) >= sizeof b)
		return 0;
	if(kk_isupperw(word) && !kk_ingold(g, word)){
		kk_lower(b, word, sizeof b);
		w = b;
	}
	ps = NULL;
	if(strlen(w) < sizeof b - 8){
		/* an entry for its part of speech, or for standing last, before the common one */
		char tk[sizeof b + 16], wl[sizeof b];
		const char *w0 = w;
		kk_lower(wl, w, sizeof wl);
		if(isupper((unsigned char)w[0]) && kk_islowerw(w+1) && kk_get(g->gold, w) == NULL)
			w = wl;		/* Record a message: the entry is record's */
		if(g->last){
			snprintf(tk, sizeof tk, "%s/None", w);
			ps = kk_get(g->gold, tk);
		}
		if(ps == NULL && g->tag != NULL){
			snprintf(tk, sizeof tk, "%s/%s", w, g->tag);
			ps = kk_get(g->gold, tk);
			if(ps == NULL && strcmp(g->tag, "VBD") == 0){
				snprintf(tk, sizeof tk, "%s/VERB", w);
				ps = kk_get(g->gold, tk);
			}
		}
		w = w0;
	}
	if(ps == NULL)
		ps = kk_dict(g->gold, w);
	if(ps == NULL)
		ps = kk_dict(g->silver, w);
	if(ps == NULL)
		return kk_spell(g, out, nout, w);
	kk_stress(out, nout, ps, stress);
	return 1;
}

/* the last code point of s is one of the bytes' worth in set (a string of code points) */
static int
kk_endsin(const char *s, const char *set)
{
	const char *p, *last = s;
	int n;
	if(*s == 0)
		return 0;
	for(p = s; *p; p += kk_ulen(p))
		last = p;
	n = kk_ulen(last);
	for(p = set; *p; p += kk_ulen(p))
		if(kk_ulen(p) == n && memcmp(p, last, n) == 0)
			return 1;
	return 0;
}

static int kk_stem(KKg2p*, char*, int, const char*, int, int);

/* misaki's get_word, after its special cases; 0 if the word is not to be had */
static int
kk_word(KKg2p *g, char *out, int nout, const char *word, int stress)
{
	char wl[128], b[128];
	int n = strlen(word);
	const char *w = word;

	if(n >= (int)sizeof wl - 4)
		return 0;
	kk_lower(wl, word, sizeof wl);
	if(n > 1 && !kk_islowerw(word) && !kk_inany(g, word)
	&& (kk_isupperw(word) || kk_islowerw(word+1))
	&& (kk_inany(g, wl) || kk_stem(g, b, sizeof b, wl, stress, 1)))
		w = wl;
	if(kk_known(g, w))
		return kk_lookup(g, out, nout, w, stress);
	n = strlen(w);
	if(n > 2 && strcmp(w+n-2, "s'") == 0){
		snprintf(b, sizeof b, "%.*s's", n-2, w);
		if(kk_known(g, b))
			return kk_lookup(g, out, nout, b, stress);
	}
	if(n > 1 && w[n-1] == '\''){
		snprintf(b, sizeof b, "%.*s", n-1, w);
		if(kk_known(g, b))
			return kk_lookup(g, out, nout, b, stress);
	}
	return kk_stem(g, out, nout, w, stress, 0);
}

/* -s, -ed, -ing on a word the dictionary has (stem_s, stem_ed, stem_ing) */
static int
kk_stem(KKg2p *g, char *out, int nout, const char *w, int stress, int probe)
{
	char stem[128], ps[256];
	int n = strlen(w), found;
	const char *r;

	if(n >= (int)sizeof stem - 2)
		return 0;
	/* -s */
	found = 0;
	if(n >= 3 && w[n-1] == 's'){
		if(strcmp(w+n-2, "ss") != 0 && (snprintf(stem, sizeof stem, "%.*s", n-1, w), kk_known(g, stem)))
			found = 1;
		else if((strcmp(w+n-2, "'s") == 0 || (n > 4 && strcmp(w+n-2, "es") == 0 && strcmp(w+n-3, "ies") != 0))
		&& (snprintf(stem, sizeof stem, "%.*s", n-2, w), kk_known(g, stem)))
			found = 1;
		else if(n > 4 && strcmp(w+n-3, "ies") == 0 && (snprintf(stem, sizeof stem, "%.*sy", n-3, w), kk_known(g, stem)))
			found = 1;
		if(found && kk_lookup(g, ps, sizeof ps, stem, stress) && ps[0]){
			if(probe)
				return 1;
			if(kk_endsin(ps, "ptkfθ"))
				snprintf(out, nout, "%ss", ps);
			else if(kk_endsin(ps, "szʃʒʧʤ"))
				snprintf(out, nout, "%s%sz", ps, g->british ? "ɪ" : "ᵻ");
			else
				snprintf(out, nout, "%sz", ps);
			return 1;
		}
	}
	/* -ed */
	found = 0;
	if(n >= 4 && w[n-1] == 'd'){
		if(strcmp(w+n-2, "dd") != 0 && (snprintf(stem, sizeof stem, "%.*s", n-1, w), kk_known(g, stem)))
			found = 1;
		else if(n > 4 && strcmp(w+n-2, "ed") == 0 && strcmp(w+n-3, "eed") != 0
		&& (snprintf(stem, sizeof stem, "%.*s", n-2, w), kk_known(g, stem)))
			found = 1;
		if(found && kk_lookup(g, ps, sizeof ps, stem, stress) && ps[0]){
			if(probe)
				return 1;
			if(kk_endsin(ps, "pkfθʃsʧ"))
				snprintf(out, nout, "%st", ps);
			else if(kk_endsin(ps, "d"))
				snprintf(out, nout, "%s%sd", ps, g->british ? "ɪ" : "ᵻ");
			else if(!kk_endsin(ps, "t"))
				snprintf(out, nout, "%sd", ps);
			else
				snprintf(out, nout, "%s%sd", ps, g->british ? "ɪ" : "ᵻ");
			return 1;
		}
	}
	/* -ing */
	found = 0;
	if(n >= 5 && strcmp(w+n-3, "ing") == 0){
		if(n > 5 && (snprintf(stem, sizeof stem, "%.*s", n-3, w), kk_known(g, stem)))
			found = 1;
		else if((snprintf(stem, sizeof stem, "%.*se", n-3, w), kk_known(g, stem)))
			found = 1;
		else if(n > 5 && ((w[n-4] == w[n-5] && strchr("bcdgklmnprstvxz", w[n-4]) != NULL) || strcmp(w+n-5, "cking") == 0)
		&& (snprintf(stem, sizeof stem, "%.*s", n-4, w), kk_known(g, stem)))
			found = 1;
		if(found && kk_lookup(g, ps, sizeof ps, stem, stress == KKnone ? KKcap : stress) && ps[0]){
			if(g->british && kk_endsin(ps, "əː"))
				return 0;
			if(probe)
				return 1;
			r = "ɪŋ";
			snprintf(out, nout, "%s%s", ps, r);
			return 1;
		}
	}
	return 0;
}

/* what the words to the right begin with: 1 a vowel, 0 a consonant, -1 nothing (the end, or punctuation) */
typedef struct KKctx KKctx;
struct KKctx {
	int	vowel;
	int	to;
};

/* the few words misaki treats by hand; 0 if this is not one */
static int
kk_special(KKg2p *g, char *out, int nout, const char *w, int stress, KKctx *ctx)
{
	char l[16], *v;

	if(strlen(w) >= sizeof l)
		return 0;
	kk_lower(l, w, sizeof l);
	if(strcmp(w, "a") == 0 || strcmp(w, "A") == 0){
		/* the article, unless it stands alone */
		snprintf(out, nout, "%s", ctx->vowel < 0 ? "ˈA" : "ɐ");
		return 1;
	}
	if(strcmp(w, "am") == 0 && ctx->vowel >= 0 && stress == KKnone){
		snprintf(out, nout, "ɐm");
		return 1;
	}
	if(strcmp(l, "an") == 0 && strcmp(w, "AN") != 0){
		snprintf(out, nout, "ɐn");
		return 1;
	}
	if(strcmp(w, "I") == 0){
		snprintf(out, nout, "ˌI");
		return 1;
	}
	if(strcmp(w, "to") == 0 || strcmp(w, "To") == 0){
		if(ctx->vowel < 0){
			v = kk_get(g->gold, "to");
			snprintf(out, nout, "%s", v != NULL ? v : "tuː");
		}else
			snprintf(out, nout, "%s", ctx->vowel ? "tʊ" : "tə");
		return 1;
	}
	if(strcmp(w, "in") == 0 || strcmp(w, "In") == 0){
		snprintf(out, nout, "%sɪn", ctx->vowel < 0 ? KKprimary : "");
		return 1;
	}
	if(strcmp(l, "that") == 0 && ctx->vowel < 0 && (v = kk_get(g->gold, "that/DT")) != NULL){
		snprintf(out, nout, "%s", v);
		return 1;
	}
	if(strcmp(w, "the") == 0 || strcmp(w, "The") == 0){
		snprintf(out, nout, "%s", ctx->vowel == 1 ? "ði" : "ðə");
		return 1;
	}
	if(strcmp(l, "used") == 0){
		v = ctx->to ? kk_get(g->gold, "used/VBD") : NULL;
		if(v == NULL)
			v = kk_get(g->gold, "used");
		if(v == NULL)
			return 0;
		snprintf(out, nout, "%s", v);
		return 1;
	}
	return 0;
}

#ifdef HAVE_FLITE
/*
 * flite's text analysis, as far as the words and their sounds and no
 * further (no wave is made): a number or an abbreviation as the words
 * it is said as, and a word no dictionary has by flite's own lexicon
 * and letter-to-sound rules (American, which is better than silence).
 */
static cst_voice *kk_flite;	/* any flite voice: the front end is the same */

static const cst_synth_module kk_front[] = {
	{ "tokenizer_func", default_tokenization },
	{ "textanalysis_func", default_textanalysis },
	{ "pos_tagger_func", default_pos_tagger },
	{ "phrasing_func", default_phrasing },
	{ "lexical_insertion_func", default_lexical_insertion },
	{ NULL, NULL }
};

static cst_utterance*
kk_analyse(const char *text)
{
	cst_utterance *u;
	if(kk_flite == NULL)
		return NULL;
	u = new_utterance();
	utt_set_input_text(u, text);
	utt_init(u, kk_flite);
	if(apply_synth_method(u, kk_front) == NULL)
		return NULL;	/* it has deleted u */
	return u;
}

static const char *KKarpa[][2] = {
	{"aa","ɑː"},{"ae","a"},{"ah","ʌ"},{"ao","ɔː"},{"aw","W"},{"ax","ə"},{"ay","I"},{"b","b"},{"ch","ʧ"},
	{"d","d"},{"dh","ð"},{"eh","ɛ"},{"er","ɜː"},{"ey","A"},{"f","f"},{"g","ɡ"},{"hh","h"},{"ih","ɪ"},
	{"iy","iː"},{"jh","ʤ"},{"k","k"},{"l","l"},{"m","m"},{"n","n"},{"ng","ŋ"},{"ow","Q"},{"oy","Y"},
	{"p","p"},{"r","ɹ"},{"s","s"},{"sh","ʃ"},{"t","t"},{"th","θ"},{"uh","ʊ"},{"uw","uː"},{"v","v"},
	{"w","w"},{"y","j"},{"z","z"},{"zh","ʒ"},{NULL,NULL}
};
static const char *KKarpaus[][2] = {
	{"aa","ɑ"},{"ae","æ"},{"ao","ɔ"},{"er","ɜɹ"},{"iy","i"},{"ow","O"},{"uw","u"},{NULL,NULL}
};

static const char*
kk_arpa(KKg2p *g, const char *ph)
{
	int i;
	if(!g->british)
		for(i = 0; KKarpaus[i][0] != NULL; i++)
			if(strcmp(KKarpaus[i][0], ph) == 0)
				return KKarpaus[i][1];
	for(i = 0; KKarpa[i][0] != NULL; i++)
		if(strcmp(KKarpa[i][0], ph) == 0)
			return KKarpa[i][1];
	return "";
}

/* the sounds flite gives one of its words, as phonemes */
static void
kk_flitephones(KKg2p *g, char *out, int nout, cst_item *word)
{
	cst_item *syl, *seg;
	const char *ph, *ipa;
	int k = 0, stressed, marked;

	out[0] = 0;
	for(syl = item_daughter(item_as(word, "SylStructure")); syl != NULL; syl = item_next(syl)){
		stressed = strcmp(item_feat_string(syl, "stress"), "1") == 0;
		marked = 0;
		for(seg = item_daughter(syl); seg != NULL; seg = item_next(seg)){
			ph = item_feat_string(seg, "name");
			ipa = kk_arpa(g, ph);
			if(stressed && !marked && kk_in(ipa, KKvowels)){
				k += snprintf(out+k, nout-k, "%s", KKprimary);
				marked = 1;
			}
			k += snprintf(out+k, nout-k, "%s", ipa);
			if(k >= nout-16)
				return;
		}
	}
}
#endif

#define USED_NAME(x) ((void)(x))

/* tokens of the text */
enum { KKtword, KKtpunct };
typedef struct KKtok KKtok;
struct KKtok {
	int	type;
	char	text[96];	/* a word as written, or punctuation as phonemes */
	char	ps[256];
	int	have;		/* ps is its phonemes */
	int	space;		/* white space follows */
	const char	*tag;	/* its part of speech, if flite gave one */
};

static int
kk_ispunct(const char *s)
{
	static const char *p[] = {";",":",",",".","!","?","—","…","\"","“","”","(",")",NULL};
	return kk_in(s, p);
}

static int
kk_wordchar(const char *s)
{
	return isalpha((unsigned char)*s);
}

/*
 * text to Kokoro's phonemes.  out is at least 8 times the text.
 */
static void
kk_phonemise(KKg2p *g, const char *text, char *out, int nout)
{
	KKtok *t;
	int nt = 0, max, i, k, n, stress;
	const char *p, *q;
	char w[96];
	KKctx ctx;

	max = strlen(text) + 16;
	t = calloc(max, sizeof *t);
	if(t == NULL){
		out[0] = 0;
		return;
	}
	for(p = text; *p && nt < max-8; ){
		if(*p == ' ' || *p == '\n' || *p == '\t' || *p == '\r'){
			if(nt > 0)
				t[nt-1].space = 1;
			p++;
			continue;
		}
		/* a curly apostrophe is an apostrophe */
		if(kk_wordchar(p)){
			n = 0;
			while(*p && n < (int)sizeof w - 4){
				if(kk_wordchar(p))
					w[n++] = *p++;
				else if(*p == '\'' && kk_wordchar(p+1))
					w[n++] = *p++;
				else if(strncmp(p, "’", 3) == 0 && kk_wordchar(p+3)){
					w[n++] = '\'';
					p += 3;
				}else
					break;
			}
			w[n] = 0;
			/* what will not fit a word's place is left for the next token */
			t[nt].type = KKtword;
			snprintf(t[nt].text, sizeof t[nt].text, "%s", w);
			nt++;
			continue;
		}
		if(kk_ispunct(p)){
			n = kk_ulen(p);
			t[nt].type = KKtpunct;
			memcpy(t[nt].ps, p, n);
			t[nt].ps[n] = 0;
			t[nt].have = 1;
			nt++;
			p += n;
			continue;
		}
		if(isdigit((unsigned char)*p) || strchr("$%&+@#", *p) != NULL || (unsigned char)*p >= 0x80){
			/* a number, a sum of money, a sign: as flite says it */
			q = p;
			while(*q && *q != ' ' && *q != '\n' && *q != '\t' && !(kk_ispunct(q) && (q[kk_ulen(q)] == 0 || q[kk_ulen(q)] == ' ' || q[kk_ulen(q)] == '\n')))
				q += kk_ulen(q);
			n = q - p;
			if(n >= (int)sizeof w)
				n = sizeof w - 1;
			memcpy(w, p, n);
			w[n] = 0;
			p = q;
#ifdef HAVE_FLITE
			{
				cst_utterance *u = kk_analyse(w);
				cst_item *it;
				if(u != NULL){
					for(it = relation_head(utt_relation(u, "Word")); it != NULL && nt < max-8; it = item_next(it)){
						t[nt].type = KKtword;
						snprintf(t[nt].text, sizeof t[nt].text, "%s", item_feat_string(it, "name"));
						t[nt].space = 1;
						nt++;
					}
					if(nt > 0)
						t[nt-1].space = 0;
					delete_utterance(u);
				}
			}
#endif
			continue;
		}
		/* a hyphen, a slash and the like part words and say nothing */
		if(nt > 0)
			t[nt-1].space = 1;
		p++;
	}
#ifdef HAVE_FLITE
	/*
	 * parts of speech, from flite's tagger on the whole text (n, v, j):
	 * its words are matched to these in order, by name, and a word it
	 * has respelt (read as "red") by its neighbours
	 */
	{
		cst_utterance *u = kk_analyse(text);
		cst_item *it, *look;
		char lw[96];
		const char *name, *pos;
		int j;
		if(u != NULL){
			it = relation_head(utt_relation(u, "Word"));
			for(i = 0; i < nt && it != NULL; i++){
				if(t[i].type != KKtword)
					continue;
				kk_lower(lw, t[i].text, sizeof lw);
				look = it;
				for(j = 0; j < 4 && look != NULL; j++, look = item_next(look))
					if(strcmp(item_feat_string(look, "name"), lw) == 0)
						break;
				if(j == 4 || look == NULL){
					/* respelt, if the next of each agree */
					look = NULL;
					for(j = i+1; j < nt && t[j].type != KKtword; j++)
						;
					if(j < nt && item_next(it) != NULL){
						kk_lower(lw, t[j].text, sizeof lw);
						if(strcmp(item_feat_string(item_next(it), "name"), lw) == 0)
							look = it;
					}
					if(look == NULL)
						continue;
				}
				name = item_feat_string(look, "name");
				pos = item_feat_present(look, "pos") ? item_feat_string(look, "pos") : "";
				if(strcmp(pos, "v") == 0)
					t[i].tag = "VERB";
				else if(strcmp(pos, "n") == 0)
					t[i].tag = "NOUN";
				else if(strcmp(pos, "j") == 0)
					t[i].tag = "ADJ";
				USED_NAME(name);
				it = item_next(look);
			}
			delete_utterance(u);
		}
	}
#endif
	/*
	 * the first word of a sentence that can be a verb is taken for one
	 * unless flite calls it an adjective: what is said to and by an
	 * assistant begins with commands ("Record a message"), which a
	 * tagger made for prose takes for nouns
	 */
	for(i = 0; i < nt; i++){
		if(t[i].type != KKtword)
			continue;
		if(i == 0 || (t[i-1].type == KKtpunct && strchr(".!?", t[i-1].ps[0]) != NULL))
			if(t[i].tag == NULL || strcmp(t[i].tag, "ADJ") != 0)
				t[i].tag = "VERB";
	}
	/* right to left, as misaki: a word's sound can hang on what follows it */
	g->tag = NULL;
	g->last = 0;
	ctx.vowel = -1;
	ctx.to = 0;
	for(i = nt-1; i >= 0; i--){
		if(t[i].type == KKtword && !t[i].have){
			const char *word = t[i].text;
			stress = KKnone;
			if(!kk_islowerw(word))
				stress = kk_isupperw(word) ? KKcaps : KKcap;
			g->tag = t[i].tag;
			g->last = ctx.vowel < 0;
			if(kk_special(g, t[i].ps, sizeof t[i].ps, word, stress, &ctx)
			|| kk_word(g, t[i].ps, sizeof t[i].ps, word, stress))
				t[i].have = 1;
			g->tag = NULL;
			g->last = 0;
#ifdef HAVE_FLITE
			if(!t[i].have){
				cst_utterance *u = kk_analyse(word);
				cst_item *it;
				char one[128];
				if(u != NULL){
					k = 0;
					for(it = relation_head(utt_relation(u, "Word")); it != NULL; it = item_next(it)){
						kk_flitephones(g, one, sizeof one, it);
						k += snprintf(t[i].ps+k, sizeof t[i].ps-k, "%s", one);
						if(k >= (int)sizeof t[i].ps - 130)
							break;
					}
					delete_utterance(u);
					t[i].have = t[i].ps[0] != 0;
				}
			}
#endif
		}
		/* the context for the token to the left */
		if(t[i].type == KKtpunct){
			if(strcmp(t[i].ps, "\"") != 0 && strcmp(t[i].ps, "“") != 0 && strcmp(t[i].ps, "”") != 0
			&& strcmp(t[i].ps, "(") != 0 && strcmp(t[i].ps, ")") != 0)
				ctx.vowel = -1;
		}else if(t[i].have){
			for(p = t[i].ps; *p; p += kk_ulen(p)){
				if(kk_in(p, KKvowels)){
					ctx.vowel = 1;
					break;
				}
				if(kk_in(p, KKcons)){
					ctx.vowel = 0;
					break;
				}
			}
		}
		ctx.to = t[i].type == KKtword && (strcmp(t[i].text, "to") == 0 || strcmp(t[i].text, "To") == 0);
	}
	k = 0;
	out[0] = 0;
	for(i = 0; i < nt && k < nout-300; i++){
		if(!t[i].have)
			continue;
		k += snprintf(out+k, nout-k, "%s", t[i].ps);
		if(t[i].space && i < nt-1)
			out[k++] = ' ';
		out[k] = 0;
	}
	while(k > 0 && out[k-1] == ' ')
		out[--k] = 0;
	free(t);
}

/* Kokoro v1.0's symbols and their numbers (its config.json) */
static const struct { const char *s; int id; } KKvocab[] = {
	{";",1},{":",2},{",",3},{".",4},{"!",5},{"?",6},{"—",9},{"…",10},{"\"",11},{"(",12},{")",13},{"“",14},{"”",15},
	{" ",16},{"̃",17},{"ʣ",18},{"ʥ",19},{"ʦ",20},{"ʨ",21},{"ᵝ",22},{"ꭧ",23},{"A",24},{"I",25},{"O",31},{"Q",33},
	{"S",35},{"T",36},{"W",39},{"Y",41},{"ᵊ",42},{"a",43},{"b",44},{"c",45},{"d",46},{"e",47},{"f",48},{"h",50},
	{"i",51},{"j",52},{"k",53},{"l",54},{"m",55},{"n",56},{"o",57},{"p",58},{"q",59},{"r",60},{"s",61},{"t",62},
	{"u",63},{"v",64},{"w",65},{"x",66},{"y",67},{"z",68},{"ɑ",69},{"ɐ",70},{"ɒ",71},{"æ",72},{"β",75},{"ɔ",76},
	{"ɕ",77},{"ç",78},{"ɖ",80},{"ð",81},{"ʤ",82},{"ə",83},{"ɚ",85},{"ɛ",86},{"ɜ",87},{"ɟ",90},{"ɡ",92},{"ɥ",99},
	{"ɨ",101},{"ɪ",102},{"ʝ",103},{"ɯ",110},{"ɰ",111},{"ŋ",112},{"ɳ",113},{"ɲ",114},{"ɴ",115},{"ø",116},{"ɸ",118},
	{"θ",119},{"œ",120},{"ɹ",123},{"ɾ",125},{"ɻ",126},{"ʁ",128},{"ɽ",129},{"ʂ",130},{"ʃ",131},{"ʈ",132},{"ʧ",133},
	{"ʊ",135},{"ʋ",136},{"ʌ",138},{"ɣ",139},{"ɤ",140},{"χ",142},{"ʎ",143},{"ʒ",147},{"ʔ",148},{"ˈ",156},{"ˌ",157},
	{"ː",158},{"ʰ",162},{"ʲ",164},{"↓",169},{"→",171},{"↗",172},{"↘",173},{"ᵻ",177},{NULL,0}
};

static int
kk_symbol(const char *s, int n)
{
	int i;
	for(i = 0; KKvocab[i].s != NULL; i++)
		if((int)strlen(KKvocab[i].s) == n && memcmp(KKvocab[i].s, s, n) == 0)
			return KKvocab[i].id;
	return -1;
}

/*
 * ONNX Runtime, found when first wanted
 */
static struct {
	int	tried;
	void	*lib;
	const OrtApi	*api;
	OrtEnv	*env;
	OrtSession	*sess;
	OrtMemoryInfo	*mi;
	char	tokname[32];	/* the model's first input: tokens, or input_ids */
	char	outname[32];	/* and its output: audio, or waveform */
	char	voice[64];
	float	*style;		/* KKrows rows of KKstyle */
	KKg2p	g2p;
	int	g2pbritish;	/* which dictionary is loaded: -1 none */
	char	why[256];
} kk = { .g2pbritish = -1 };

/* why the last call failed, or what is missing */
static const char*
kk_why(void)
{
	return kk.why;
}

static int
kk_fail(const char *fmt, const char *a)
{
	snprintf(kk.why, sizeof kk.why, fmt, a);
	return -1;
}

static int
kk_ortfail(OrtStatus *s)
{
	if(s == NULL)
		return 0;
	snprintf(kk.why, sizeof kk.why, "onnx runtime: %s", kk.api->GetErrorMessage(s));
	kk.api->ReleaseStatus(s);
	return 1;
}

static int
kk_exists(const char *path)
{
	FILE *f = fopen(path, "rb");
	if(f == NULL)
		return 0;
	fclose(f);
	return 1;
}

/* the library: where the user's files are, then where the system keeps its own */
static int
kk_runtime(const char *root)
{
	char path[1024];
	const char *names[] = { path, "libonnxruntime.so", "libonnxruntime.so.1", "libonnxruntime.dylib", NULL };
	const OrtApiBase *(*base)(void);
	int i;

	if(kk.api != NULL)
		return 0;
	if(kk.tried)
		return -1;	/* why is as it was left */
	kk.tried = 1;
	snprintf(path, sizeof path, "%s/lib/speech/voices/libonnxruntime.so", root);
	for(i = 0; names[i] != NULL && kk.lib == NULL; i++)
		kk.lib = dlopen(names[i], RTLD_NOW|RTLD_LOCAL);
	if(kk.lib == NULL)
		return kk_fail("no ONNX Runtime on this machine (libonnxruntime.so): %s", "these voices need it");
	base = (const OrtApiBase *(*)(void))dlsym(kk.lib, "OrtGetApiBase");
	if(base == NULL)
		return kk_fail("%s", "libonnxruntime.so has no OrtGetApiBase");
	/* an older library than the header gives nil for the header's version: ask for what every 1.x since 1.14 has */
	kk.api = base()->GetApi(ORT_API_VERSION);
	if(kk.api == NULL)
		kk.api = base()->GetApi(14);
	if(kk.api == NULL)
		return kk_fail("%s", "this ONNX Runtime is too old");
	if(kk_ortfail(kk.api->CreateEnv(ORT_LOGGING_LEVEL_ERROR, "infernode", &kk.env))
	|| kk_ortfail(kk.api->CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &kk.mi))){
		kk.api = NULL;
		return -1;
	}
	return 0;
}

static int
kk_model(const char *root)
{
	char path[1024], *name;
	OrtSessionOptions *so;
	OrtAllocator *al;

	if(kk.sess != NULL)
		return 0;
	snprintf(path, sizeof path, "%s/lib/speech/voices/kokoro-v1.0.onnx", root);
	if(!kk_exists(path))
		return kk_fail("%s", "no voice model (kokoro-v1.0.onnx is not fetched)");
	if(kk_ortfail(kk.api->CreateSessionOptions(&so)))
		return -1;
	kk.api->SetIntraOpNumThreads(so, KKthreads);
	kk.api->SetSessionGraphOptimizationLevel(so, ORT_ENABLE_ALL);
	if(kk_ortfail(kk.api->CreateSession(kk.env, path, so, &kk.sess))){
		kk.api->ReleaseSessionOptions(so);
		kk.sess = NULL;
		return -1;
	}
	kk.api->ReleaseSessionOptions(so);
	snprintf(kk.tokname, sizeof kk.tokname, "tokens");
	if(!kk_ortfail(kk.api->GetAllocatorWithDefaultOptions(&al))
	&& !kk_ortfail(kk.api->SessionGetInputName(kk.sess, 0, al, &name))){
		snprintf(kk.tokname, sizeof kk.tokname, "%s", name);
		al->Free(al, name);
	}
	snprintf(kk.outname, sizeof kk.outname, "audio");
	if(!kk_ortfail(kk.api->GetAllocatorWithDefaultOptions(&al))
	&& !kk_ortfail(kk.api->SessionGetOutputName(kk.sess, 0, al, &name))){
		snprintf(kk.outname, sizeof kk.outname, "%s", name);
		al->Free(al, name);
	}
	return 0;
}

static int
kk_voicefile(const char *root, const char *voice)
{
	char path[1024];
	FILE *f;
	size_t n;

	if(kk.style != NULL && strcmp(kk.voice, voice) == 0)
		return 0;
	snprintf(path, sizeof path, "%s/lib/speech/voices/%s.bin", root, voice);
	f = fopen(path, "rb");
	if(f == NULL)
		return kk_fail("no such voice: %s", voice);
	if(kk.style == NULL)
		kk.style = malloc(KKrows*KKstyle*sizeof(float));
	if(kk.style == NULL){
		fclose(f);
		return kk_fail("%s", "no memory");
	}
	n = fread(kk.style, sizeof(float), KKrows*KKstyle, f);
	fclose(f);
	kk.voice[0] = 0;
	if(n != KKrows*KKstyle)
		return kk_fail("voice %s is not a Kokoro voice (510 rows of 256)", voice);
	snprintf(kk.voice, sizeof kk.voice, "%s", voice);
	return 0;
}

static int
kk_dictionary(const char *root, int british)
{
	char path[1024];
	const char *pre = british ? "gb" : "us";

	if(kk.g2pbritish == british)
		return 0;
	/* shipped in dict; beside the voices is where one was fetched to before, or is put by hand */
	snprintf(path, sizeof path, "%s/lib/speech/dict/%s_gold.json", root, pre);
	kk.g2p.gold = kk_lexload(path);
	if(kk.g2p.gold == NULL){
		snprintf(path, sizeof path, "%s/lib/speech/voices/%s_gold.json", root, pre);
		kk.g2p.gold = kk_lexload(path);
	}
	if(kk.g2p.gold == NULL)
		return kk_fail("no pronouncing dictionary (%s_gold.json is not in /lib/speech/dict)", pre);
	snprintf(path, sizeof path, "%s/lib/speech/dict/%s_silver.json", root, pre);
	kk.g2p.silver = kk_lexload(path);	/* the smaller half may be absent */
	if(kk.g2p.silver == NULL){
		snprintf(path, sizeof path, "%s/lib/speech/voices/%s_silver.json", root, pre);
		kk.g2p.silver = kk_lexload(path);
	}
	kk.g2p.british = british;
	kk.g2pbritish = british;
	return 0;
}

/* one run of the model: the sound of at most KKmaxtok tokens, added to *pcm */
static int
kk_run(int64_t *tok, int ntok, short **pcm, long *npcm)
{
	OrtValue *in[3] = {NULL, NULL, NULL}, *out = NULL;
	OrtTensorTypeAndShapeInfo *ti;
	const char *inn[3], *outn[1] = {kk.outname};
	int64_t d1[2], d2[2] = {1, KKstyle}, d3[1] = {1};
	float speed = 1.0f, *a, *style;
	size_t n, i;
	short *p;
	int row, r = -1;

	row = ntok - 2;		/* tok has a 0 at each end */
	if(row > KKrows)
		row = KKrows;
	if(row < 1)
		return 0;
	style = kk.style + (row-1)*KKstyle;
	d1[0] = 1; d1[1] = ntok;
	inn[0] = kk.tokname; inn[1] = "style"; inn[2] = "speed";
	if(kk_ortfail(kk.api->CreateTensorWithDataAsOrtValue(kk.mi, tok, ntok*sizeof(int64_t), d1, 2, ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64, &in[0]))
	|| kk_ortfail(kk.api->CreateTensorWithDataAsOrtValue(kk.mi, style, KKstyle*sizeof(float), d2, 2, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &in[1]))
	|| kk_ortfail(kk.api->CreateTensorWithDataAsOrtValue(kk.mi, &speed, sizeof speed, d3, 1, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &in[2]))
	|| kk_ortfail(kk.api->Run(kk.sess, NULL, inn, (const OrtValue*const*)in, 3, outn, 1, &out)))
		goto done;
	if(kk_ortfail(kk.api->GetTensorTypeAndShape(out, &ti)))
		goto done;
	kk.api->GetTensorShapeElementCount(ti, &n);
	kk.api->ReleaseTensorTypeAndShapeInfo(ti);
	if(kk_ortfail(kk.api->GetTensorMutableData(out, (void**)&a)))
		goto done;
	p = realloc(*pcm, (*npcm + n + 1) * sizeof(short));
	if(p == NULL){
		kk_fail("%s", "no memory");
		goto done;
	}
	*pcm = p;
	for(i = 0; i < n; i++){
		float v = a[i] * 32767.0f;
		p[*npcm + i] = v > 32767.0f ? 32767 : v < -32768.0f ? -32768 : (short)v;
	}
	*npcm += n;
	r = 0;
done:
	for(i = 0; i < 3; i++)
		if(in[i] != NULL)
			kk.api->ReleaseValue(in[i]);
	if(out != NULL)
		kk.api->ReleaseValue(out);
	return r;
}

/* whether voice is one of these: its file is there */
static int
kk_isvoice(const char *root, const char *voice)
{
	char path[1024];
	if(strlen(voice) < 4 || voice[2] != '_' || strchr(voice, '/') != NULL || strchr(voice, '.') != NULL)
		return 0;
	snprintf(path, sizeof path, "%s/lib/speech/voices/%s.bin", root, voice);
	return kk_exists(path);
}

/* the voices whose files are there, a line each, into buf */
static void
kk_voices(const char *root, char *buf, int n)
{
	char path[1024];
	DIR *d;
	struct dirent *e;
	int k = 0, l;

	buf[0] = 0;
	snprintf(path, sizeof path, "%s/lib/speech/voices", root);
	d = opendir(path);
	if(d == NULL)
		return;
	while((e = readdir(d)) != NULL){
		l = strlen(e->d_name);
		if(l > 8 && l < 60 && e->d_name[2] == '_' && strcmp(e->d_name+l-4, ".bin") == 0 && k + l < n - 2)
			k += snprintf(buf+k, n-k, "%.*s\n", l-4, e->d_name);
	}
	closedir(d);
}

/*
 * text said in voice: 16-bit samples at KKrate in *pcm (malloc'd, the
 * caller's to free), *n of them.  0, or -1 and kk_why.  One at a time:
 * the caller holds the engine's synthesis lock.
 */
static int
kk_say1(const char *root, const char *voice, const char *text, short **pcm, long *n)
{
	char *ph, *p, *cut;
	int64_t tok[KKmaxtok+2];
	int nt, id, l, nph;

	*pcm = NULL;
	*n = 0;
	kk.why[0] = 0;
	if(kk_runtime(root) < 0 || kk_model(root) < 0 || kk_voicefile(root, voice) < 0
	|| kk_dictionary(root, voice[0] == 'b') < 0)
		return -1;
	nph = strlen(text)*8 + 1024;
	ph = malloc(nph);
	if(ph == NULL)
		return kk_fail("%s", "no memory");
	kk_phonemise(&kk.g2p, text, ph, nph);
	/* a run at a time, ended at a sentence where one ends in reach, else at a space */
	p = ph;
	while(*p){
		nt = 0;
		tok[nt++] = 0;
		cut = NULL;
		{
			char *q = p, *sent = NULL, *space = NULL;
			int k = 0;
			while(*q && k < KKmaxtok){
				l = kk_ulen(q);
				if(*q == '.' || *q == '!' || *q == '?' || strncmp(q, "…", 3) == 0)
					sent = q + l;
				else if(*q == ' ')
					space = q + 1;
				if(kk_symbol(q, l) >= 0)
					k++;
				q += l;
			}
			if(*q == 0)
				cut = q;
			else
				cut = sent != NULL ? sent : space != NULL ? space : q;
		}
		for(; p < cut; p += l){
			l = kk_ulen(p);
			id = kk_symbol(p, l);
			if(id >= 0 && nt <= KKmaxtok)
				tok[nt++] = id;
		}
		while(*p == ' ')
			p++;
		tok[nt++] = 0;
		if(nt > 2 && kk_run(tok, nt, pcm, n) < 0){
			free(ph);
			free(*pcm);
			*pcm = NULL;
			*n = 0;
			return -1;
		}
	}
	free(ph);
	if(*n == 0)
		return kk_fail("%s", "nothing in that to say");
	return 0;
}

/*
 * The work is done on a thread of its own with a stack of its own: the
 * emulator's threads have small ones, and ONNX Runtime wants a deep one.
 * The caller waits for it.
 */
typedef struct KKjob KKjob;
struct KKjob {
	const char	*root, *voice, *text;
	short	**pcm;
	long	*n;
	int	r;
};

static void*
kk_thread(void *a)
{
	KKjob *j = a;
	j->r = kk_say1(j->root, j->voice, j->text, j->pcm, j->n);
	return NULL;
}

static int
kk_say(const char *root, const char *voice, const char *text, short **pcm, long *n)
{
	KKjob j = { root, voice, text, pcm, n, -1 };
	pthread_attr_t at;
	pthread_t t;

	*pcm = NULL;
	*n = 0;
	pthread_attr_init(&at);
	pthread_attr_setstacksize(&at, 8*1024*1024);
	if(pthread_create(&t, &at, kk_thread, &j) != 0){
		pthread_attr_destroy(&at);
		return kk_fail("%s", "cannot start a thread to speak on");
	}
	pthread_attr_destroy(&at);
	pthread_join(t, NULL);
	return j.r;
}

#ifdef KOKORO_MAIN
/* kokoro root voice 'text' [out.raw]: the phonemes, and the sound if a file is named; -p: phonemes only, with only the dictionary */
int
main(int argc, char **argv)
{
	short *pcm;
	long n;
	char ph[8192];
	FILE *f;

	flite_init();
	kk_flite = register_cmu_us_slt(NULL);
	if(argc >= 5 && strcmp(argv[1], "-p") == 0){
		if(kk_dictionary(argv[2], argv[3][0] == 'b') < 0){
			fprintf(stderr, "%s\n", kk_why());
			return 1;
		}
		kk_phonemise(&kk.g2p, argv[4], ph, sizeof ph);
		printf("%s\n", ph);
		return 0;
	}
	if(argc < 4){
		fprintf(stderr, "usage: kokoro [-p] root voice text [out.raw]\n");
		return 2;
	}
	if(kk_say(argv[1], argv[2], argv[3], &pcm, &n) < 0){
		fprintf(stderr, "kokoro: %s\n", kk_why());
		return 1;
	}
	fprintf(stderr, "%ld samples, %.2f s\n", n, n/(double)KKrate);
	if(argc > 4 && (f = fopen(argv[4], "wb")) != NULL){
		fwrite(pcm, 2, n, f);
		fclose(f);
	}
	_Exit(0);
}
#endif
