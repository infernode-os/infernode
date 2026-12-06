/*
 * netbridge — Android: the phone's cellular data as #I1, through
 * android-app/.../InfernodeNetBridge.kt.
 *
 * devip makes #I1's sockets as it makes #I0's and gives each to
 * ipnetbind, which binds it to the cellular network
 * (android_setsocknetwork), so a conversation of #I1 leaves by the
 * carrier whatever the system's default network is.  The network is
 * asked for when #I1 is attached: Kotlin posts the request to the main
 * looper and returns, and the network's handle comes back on the main
 * thread through nativeNetwork.  The attach waits for it a bounded
 * while (the emulator's kill reaches no wait of ours), then is refused,
 * saying why.
 *
 * ipnetbind is set in JNI_OnLoad (jni-emu.c calls netbridge_jni_init),
 * so a build with no JVM (the headless o.emu) has no #I1.
 */

#include <stdio.h>
#include <string.h>
#include <jni.h>
#include <android/multinetwork.h>
#include "dat.h"
#include "fns.h"
#include "ip.h"

extern JavaVM *g_vm;	/* phonebridge.c */

static jclass	g_net_class;
static jmethodID	g_net_start;
static volatile jlong	g_net_handle;	/* the cellular network's, 0 while there is none */

enum
{
	Waitms	= 10000,	/* for the system to bring the network up */
	Stepms	= 50,
};

/* the calling thread's JNIEnv, attaching it if need be */
static JNIEnv*
getenv_attached(int *attached)
{
	JNIEnv *env;

	*attached = 0;
	if(g_vm == NULL)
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

static int
netstart(void)
{
	JNIEnv *env;
	jint rc;
	int attached;

	env = getenv_attached(&attached);
	if(env == NULL)
		return -1;
	rc = (*env)->CallStaticIntMethod(env, g_net_class, g_net_start);
	if((*env)->ExceptionCheck(env)){
		(*env)->ExceptionClear(env);
		rc = -1;
	}
	if(attached)
		(*g_vm)->DetachCurrentThread(g_vm);
	return rc;
}

/*
 * fd -1: devip's attach of #I1, holding no lock, asks for the network
 * and waits for it.  Otherwise bind fd to it, at once: devip holds its
 * protocol's and conversation's locks here, and nothing may wait under
 * them.
 */
static char*
netbind(int fd, int net)
{
	jlong h;
	int ms;

	if(net != 1)
		return "no such network";
	h = g_net_handle;
	if(h == 0){
		if(netstart() < 0)
			return "cellular: no connectivity service";
		if(fd >= 0)
			return "cellular: no cellular data network now";
		for(ms = 0; (h = g_net_handle) == 0 && ms < Waitms; ms += Stepms)
			osmillisleep(Stepms);
		if(h == 0)
			return "cellular: no cellular data network (no SIM, data off, or no signal)";
	}
	if(fd < 0)
		return nil;
	if(android_setsocknetwork((net_handle_t)h, fd) < 0)
		return "cellular: cannot bind a socket to the cellular network";
	return nil;
}

void
netbridge_jni_init(JNIEnv *env)
{
	jclass local;

	local = (*env)->FindClass(env, "io/infernode/InfernodeNetBridge");
	if(local == NULL){
		(*env)->ExceptionClear(env);
		fprintf(stderr, "net: JNI_OnLoad: FindClass(InfernodeNetBridge) failed\n");
		return;
	}
	g_net_start = (*env)->GetStaticMethodID(env, local, "start", "()I");
	if(g_net_start == NULL){
		(*env)->ExceptionClear(env);
		(*env)->DeleteLocalRef(env, local);
		fprintf(stderr, "net: JNI_OnLoad: start not found\n");
		return;
	}
	g_net_class = (*env)->NewGlobalRef(env, local);
	(*env)->DeleteLocalRef(env, local);
	ipnetbind = netbind;
}

JNIEXPORT void JNICALL
Java_io_infernode_InfernodeNetBridge_nativeNetwork(JNIEnv *env, jclass cls, jlong handle)
{
	(void)env;
	(void)cls;
	g_net_handle = handle;
}
