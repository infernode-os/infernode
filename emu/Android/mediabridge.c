/*
 * mediabridge — Android: AudioManager, through android-app/.../
 * InfernodeMediaBridge.kt, for devmedia (#Ω, media(3); mediabridge.h).
 * Everything is one Kotlin call,
 * ask(op, arg), which does the work on a thread with a stack for it and
 * answers "+what it found" or "-why not".
 */

#include <stdio.h>
#include <string.h>
#include <pthread.h>
#include <jni.h>
#include "mediabridge.h"

extern JavaVM *g_vm;	/* phonebridge.c */
extern int	audio_playing(void);	/* audio-aaudio.c */

static jclass	g_media_class;
static jmethodID	g_media_ask;

void
mediabridge_jni_init(JNIEnv *env)
{
	jclass local;

	local = (*env)->FindClass(env, "io/infernode/InfernodeMediaBridge");
	if(local == NULL){
		(*env)->ExceptionClear(env);
		fprintf(stderr, "media: JNI_OnLoad: FindClass(InfernodeMediaBridge) failed\n");
		return;
	}
	g_media_ask = (*env)->GetStaticMethodID(env, local, "ask",
		"(Ljava/lang/String;[B)[B");
	if(g_media_ask == NULL){
		(*env)->ExceptionClear(env);
		(*env)->DeleteLocalRef(env, local);
		fprintf(stderr, "media: JNI_OnLoad: ask not found\n");
		return;
	}
	g_media_class = (*env)->NewGlobalRef(env, local);
	(*env)->DeleteLocalRef(env, local);
}

void
mediabridge_init(void)
{
}

/*
 * One request, on a thread of its own: an Inferno kproc's stack (about
 * 28 KB) is enough for Kotlin code on one phone and not on the next.
 */
typedef struct Ask Ask;
struct Ask
{
	const char	*op;
	const char	*arg;
	char	*buf;
	int	n;
	int	r;
};

static void
askenv(JNIEnv *env, Ask *a)
{
	jstring jop;
	jbyteArray jarg, js;
	jbyte c;
	int n;

	jop = (*env)->NewStringUTF(env, a->op);
	/* bytes: NewStringUTF does not take UTF-8's four-byte letters */
	n = strlen(a->arg);	/* Flawfinder: ignore — a C string */
	jarg = (*env)->NewByteArray(env, n);
	if(jarg != NULL)
		(*env)->SetByteArrayRegion(env, jarg, 0, n, (const jbyte*)a->arg);
	js = NULL;
	if(jop != NULL && jarg != NULL)
		js = (jbyteArray)(*env)->CallStaticObjectMethod(env, g_media_class, g_media_ask, jop, jarg);
	if((*env)->ExceptionCheck(env)){
		(*env)->ExceptionDescribe(env);	/* to the log */
		(*env)->ExceptionClear(env);
		return;
	}
	if(js == NULL || (n = (*env)->GetArrayLength(env, js) - 1) < 0)
		return;
	(*env)->GetByteArrayRegion(env, js, 0, 1, &c);
	if(n > a->n - 1)
		n = a->n - 1;
	(*env)->GetByteArrayRegion(env, js, 1, n, (jbyte*)a->buf);
	a->buf[n] = 0;
	if(c == '+')
		a->r = n;
}

static void*
askproc(void *v)
{
	JNIEnv *env;

	if((*g_vm)->AttachCurrentThread(g_vm, &env, NULL) == JNI_OK){
		askenv(env, v);
		(*g_vm)->DetachCurrentThread(g_vm);	/* frees the local references */
	}
	return NULL;
}

/* the answer's length in buf, or -1 and why in buf */
int
mediabridge_ask(const char *op, const char *arg, char *buf, int n)
{
	Ask a;
	pthread_t t;
	pthread_attr_t attr;
	int e;

	snprintf(buf, n, "media: cannot reach the app");
	if(g_vm == NULL || g_media_class == NULL)
		return -1;
	a.op = op;
	a.arg = arg;
	a.buf = buf;
	a.n = n;
	a.r = -1;
	pthread_attr_init(&attr);
	pthread_attr_setstacksize(&attr, 512*1024);
	e = pthread_create(&t, &attr, askproc, &a);
	pthread_attr_destroy(&attr);
	if(e != 0)
		return -1;
	pthread_join(t, NULL);	/* the app answers within its own few seconds */
	return a.r;
}

int
mediabridge_volumes(char *buf, int n, char *err, int errlen)
{
	int r;

	r = mediabridge_ask("volumes", "", buf, n);
	if(r < 0)
		snprintf(err, errlen, "%s", buf);
	return r;
}

int
mediabridge_volume(const char *stream, int how, int n, char *err, int errlen)
{
	static const char *verb[] = {"set", "add", "mute", "unmute"};
	char arg[64];	/* Flawfinder: ignore — written by snprintf bounded by its size */

	snprintf(arg, sizeof arg, "%s %s %d", stream, verb[how], n);
	return mediabridge_ask("volume", arg, err, errlen) < 0 ? -1 : 0;
}

int
mediabridge_playing(char *err, int errlen)
{
	if(mediabridge_ask("playing", audio_playing() ? "1" : "0", err, errlen) < 0)
		return -1;
	return err[0] == '1';
}

int
mediabridge_key(const char *key, char *err, int errlen)
{
	return mediabridge_ask("key", key, err, errlen) < 0 ? -1 : 0;
}
