/*
 * sensorbridge — Android: the phone's compass, barometer, accelerometer
 * with gyroscope and battery, through android-app/.../
 * InfernodeSensorBridge.kt, for devsensor (#Θ, sensor(3);
 * sensorbridge.h).  The JNI's shape is locationbridge.c's: the class
 * cached at load (JNI_OnLoad, the app's class loader), calls from a
 * kproc attaching the thread and posting the work to the main looper.
 */

#include <stdio.h>
#include <string.h>
#include <jni.h>
#include "sensorbridge.h"

extern JavaVM *g_vm;	/* phonebridge.c */

static jclass	g_sen_class;
static jmethodID	g_sen_present, g_sen_start, g_sen_stop, g_sen_power;

void
sensorbridge_jni_init(JNIEnv *env)
{
	jclass local;

	local = (*env)->FindClass(env, "io/infernode/InfernodeSensorBridge");
	if(local == NULL){
		(*env)->ExceptionClear(env);
		fprintf(stderr, "sensor: JNI_OnLoad: FindClass(InfernodeSensorBridge) failed\n");
		return;
	}
	g_sen_present = (*env)->GetStaticMethodID(env, local, "present", "(I)Z");
	g_sen_start = (*env)->GetStaticMethodID(env, local, "start", "(I)I");
	g_sen_stop = (*env)->GetStaticMethodID(env, local, "stop", "(I)V");
	g_sen_power = (*env)->GetStaticMethodID(env, local, "power", "()Ljava/lang/String;");
	if((*env)->ExceptionCheck(env) || g_sen_present == NULL || g_sen_start == NULL ||
	   g_sen_stop == NULL || g_sen_power == NULL){
		(*env)->ExceptionClear(env);
		(*env)->DeleteLocalRef(env, local);
		fprintf(stderr, "sensor: JNI_OnLoad: methods not found\n");
		return;
	}
	g_sen_class = (*env)->NewGlobalRef(env, local);
	(*env)->DeleteLocalRef(env, local);
}

void
sensorbridge_init(void)
{
}

static JNIEnv*
envattached(int *attached)
{
	JNIEnv *env;

	*attached = 0;
	if(g_vm == NULL || g_sen_class == NULL)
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

static void
detach(int attached)
{
	if(attached)
		(*g_vm)->DetachCurrentThread(g_vm);
}

int
sensorbridge_present(int s)
{
	JNIEnv *env;
	int attached;
	jboolean r;

	env = envattached(&attached);
	if(env == NULL)
		return 0;
	r = (*env)->CallStaticBooleanMethod(env, g_sen_class, g_sen_present, (jint)s);
	if((*env)->ExceptionCheck(env)){
		(*env)->ExceptionClear(env);
		r = JNI_FALSE;
	}
	detach(attached);
	return r == JNI_TRUE;
}

int
sensorbridge_start(int s, char *err, int errlen)
{
	JNIEnv *env;
	int attached;
	jint rc;

	env = envattached(&attached);
	if(env == NULL){
		snprintf(err, errlen, "sensor: cannot attach to the JVM");
		return -1;
	}
	rc = (*env)->CallStaticIntMethod(env, g_sen_class, g_sen_start, (jint)s);
	if((*env)->ExceptionCheck(env)){
		(*env)->ExceptionClear(env);
		rc = -1;
	}
	detach(attached);
	if(rc < 0){
		snprintf(err, errlen, "sensor: not available");
		return -1;
	}
	return 0;
}

void
sensorbridge_stop(int s)
{
	JNIEnv *env;
	int attached;

	env = envattached(&attached);
	if(env == NULL)
		return;
	(*env)->CallStaticVoidMethod(env, g_sen_class, g_sen_stop, (jint)s);
	if((*env)->ExceptionCheck(env))
		(*env)->ExceptionClear(env);
	detach(attached);
}

int
sensorbridge_power(char *buf, int n)
{
	JNIEnv *env;
	int attached, m;
	jstring js;
	const char *s;

	env = envattached(&attached);
	if(env == NULL)
		return -1;
	js = (jstring)(*env)->CallStaticObjectMethod(env, g_sen_class, g_sen_power);
	if((*env)->ExceptionCheck(env)){
		(*env)->ExceptionClear(env);
		js = NULL;
	}
	m = -1;
	if(js != NULL){
		s = (*env)->GetStringUTFChars(env, js, NULL);
		if(s != NULL){
			m = snprintf(buf, n, "%s", s);
			if(m >= n)
				m = n - 1;
			(*env)->ReleaseStringUTFChars(env, js, s);
		}
		(*env)->DeleteLocalRef(env, js);
	}
	detach(attached);
	return m;
}

JNIEXPORT void JNICALL
Java_io_infernode_InfernodeSensorBridge_nativeHeading(JNIEnv *env, jclass cls,
	jdouble t, jdouble heading, jdouble mheading, jdouble acc)
{
	(void)env;
	(void)cls;
	sensorbridge_post_heading(t, heading, mheading, acc);
}

JNIEXPORT void JNICALL
Java_io_infernode_InfernodeSensorBridge_nativePressure(JNIEnv *env, jclass cls, jdouble t, jdouble hpa)
{
	(void)env;
	(void)cls;
	sensorbridge_post_pressure(t, hpa);
}

JNIEXPORT void JNICALL
Java_io_infernode_InfernodeSensorBridge_nativeMotion(JNIEnv *env, jclass cls, jdouble t,
	jdouble ax, jdouble ay, jdouble az, jdouble gx, jdouble gy, jdouble gz)
{
	(void)env;
	(void)cls;
	sensorbridge_post_motion(t, ax, ay, az, gx, gy, gz);
}
