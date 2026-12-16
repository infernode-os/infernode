/*
 * videobridge — Android: a camera through android-app/.../
 * InfernodeVideoBridge.kt (Camera2), for devvideo (#Λ, video(3);
 * videobridge.h).  The JNI's shape is locationbridge.c's.
 */

#include <stdio.h>
#include <string.h>
#include <jni.h>
#include "videobridge.h"

extern JavaVM *g_vm;	/* phonebridge.c */

static jclass	g_vid_class;
static jmethodID	g_vid_start, g_vid_stop;

void
videobridge_jni_init(JNIEnv *env)
{
	jclass local;

	local = (*env)->FindClass(env, "io/infernode/InfernodeVideoBridge");
	if(local == NULL){
		(*env)->ExceptionClear(env);
		fprintf(stderr, "video: JNI_OnLoad: FindClass(InfernodeVideoBridge) failed\n");
		return;
	}
	g_vid_start = (*env)->GetStaticMethodID(env, local, "start", "(ZIII)I");
	g_vid_stop = (*env)->GetStaticMethodID(env, local, "stop", "()V");
	if((*env)->ExceptionCheck(env) || g_vid_start == NULL || g_vid_stop == NULL){
		(*env)->ExceptionClear(env);
		(*env)->DeleteLocalRef(env, local);
		fprintf(stderr, "video: JNI_OnLoad: start/stop not found\n");
		return;
	}
	g_vid_class = (*env)->NewGlobalRef(env, local);
	(*env)->DeleteLocalRef(env, local);
}

void
videobridge_init(void)
{
}

static JNIEnv*
envattached(int *attached)
{
	JNIEnv *env;

	*attached = 0;
	if(g_vm == NULL || g_vid_class == NULL)
		return NULL;
	switch((*g_vm)->GetEnv(g_vm, (void**)&env, JNI_VERSION_1_6)){
	case JNI_OK:
		return env;
	case JNI_EDETACHED:
		if((*g_vm)->AttachCurrentThread(g_vm, &env, NULL) != JNI_OK)
			return NULL;
		*attached = 1;
		return env;
	}
	return NULL;
}

int
videobridge_start(int camera, int *w, int *h, int fps, char *err, int errlen)
{
	JNIEnv *env;
	int attached;
	jint r;

	env = envattached(&attached);
	if(env == NULL){
		snprintf(err, errlen, "video: no camera bridge");
		return -1;
	}
	r = (*env)->CallStaticIntMethod(env, g_vid_class, g_vid_start, (jboolean)(camera != 0), (jint)*w, (jint)*h, (jint)fps);
	if((*env)->ExceptionCheck(env)){
		(*env)->ExceptionClear(env);
		r = -1;
	}
	if(attached)
		(*g_vm)->DetachCurrentThread(g_vm);
	if(r == -2){
		snprintf(err, errlen, "camera permission denied (Settings, Apps, InferNode, Permissions)");
		return -1;
	}
	if(r <= 0){
		snprintf(err, errlen, "no %s camera", camera ? "front" : "back");
		return -1;
	}
	*w = (r >> 16) & 0xFFFF;
	*h = r & 0xFFFF;
	return 0;
}

void
videobridge_stop(void)
{
	JNIEnv *env;
	int attached;

	env = envattached(&attached);
	if(env == NULL)
		return;
	(*env)->CallStaticVoidMethod(env, g_vid_class, g_vid_stop);
	if((*env)->ExceptionCheck(env))
		(*env)->ExceptionClear(env);
	if(attached)
		(*g_vm)->DetachCurrentThread(g_vm);
}

int
videobridge_offers(char *buf, int n)
{
	return snprintf(buf, n, "back front; the sizes and rates the camera's YUV output has");
}

JNIEXPORT void JNICALL
Java_io_infernode_InfernodeVideoBridge_nativeFrame(JNIEnv *env, jclass cls, jbyteArray a, jint w, jint h)
{
	jbyte *b;

	(void)cls;
	b = (*env)->GetByteArrayElements(env, a, NULL);
	if(b == NULL)
		return;
	videobridge_post_frame((const unsigned char*)b, w, h);
	(*env)->ReleaseByteArrayElements(env, a, b, JNI_ABORT);
}
