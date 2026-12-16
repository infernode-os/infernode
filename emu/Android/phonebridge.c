/*
 * phonebridge — Android stub.
 *
 * Today: logging stub so the devphone namespace mounts cleanly on
 * Android builds (Termux, the SDL Activity APK) — Veltro tools / msg9p
 * plumbing can be exercised end-to-end against this stub, nothing real
 * goes over the air yet.
 *
 * INFR-182 fills in the real bodies, mapping to modern Android
 * telephony APIs (the original Hellaphone's RIL parcel impl in
 * Plan9-Archive/hellaphone is a structural reference, ~13 years old):
 *
 *   send_sms     → SmsManager.sendTextMessage (CALL_PHONE / SEND_SMS)
 *   inbound SMS  → ContentResolver observer on content://sms/inbox
 *                  (READ_SMS + RECEIVE_SMS). The observer callback
 *                  formats the canonical wire record and calls
 *                  phonebridge_post_sms(line, len) — devphone fans
 *                  it out to every open reader of /phone/sms.
 *   dial         → TelecomManager.placeCall (CALL_PHONE)
 *   answer / hangup → TelecomManager.acceptRingingCall /
 *                  endCall (ANSWER_PHONE_CALLS, API 26+)
 *   call events  → TelephonyManager TelephonyCallback for
 *                  STATE_RINGING / STATE_OFFHOOK / STATE_IDLE;
 *                  callback formats and calls
 *                  phonebridge_post_call_event().
 *
 * Wiring lives in android-app/.../InfernodeService.kt (the existing
 * JNI surface — see the SDL Activity's JNI bridge for the pattern;
 * INFR-182 documents the two options [direct JNI vs unix socket]).
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <jni.h>
#include "phonebridge.h"

/* Owns the JavaVM* used by both the JNI bridge and our dial path.
 * jni-emu.c (built into libemu.so) extern-declares this and assigns
 * to it in JNI_OnLoad; the headless o.emu links this translation unit
 * with g_vm staying NULL, and android_dial() handles that as a clean
 * "JNI not initialised" failure. */
JavaVM *g_vm = NULL;

/*
 * Cached references to io.infernode.InfernodePhoneBridge so android_dial
 * can call into Kotlin from any (Inferno kproc) thread.
 *
 * FindClass from an AttachCurrentThread'd pthread uses the SYSTEM
 * classloader, not the app classloader — so it cannot resolve
 * `io/infernode/InfernodePhoneBridge`. Cache the jclass as a global ref
 * here, populated from JNI_OnLoad in jni-emu.c (which runs under the
 * app classloader because that's what loaded libemu.so).
 *
 * Populated by phonebridge_jni_init below, invoked from JNI_OnLoad.
 * Stays NULL on builds without the JNI surface (headless o.emu) and
 * android_dial fails cleanly in that case.
 */
jclass    g_bridge_class;        /* global ref, owned */
jmethodID g_bridge_dial_mid;     /* dial(Ljava/lang/String;)I */
jmethodID g_bridge_sendsms_mid;  /* sendSms(Ljava/lang/String;Ljava/lang/String;)I */

void
phonebridge_jni_init(JNIEnv *env)
{
	jclass local;
	jmethodID mid;

	local = (*env)->FindClass(env, "io/infernode/InfernodePhoneBridge");
	if(local == NULL){
		(*env)->ExceptionClear(env);
		fprintf(stderr,
			"phone: JNI_OnLoad: FindClass(InfernodePhoneBridge) failed\n");
		return;
	}
	mid = (*env)->GetStaticMethodID(env, local, "dial",
		"(Ljava/lang/String;)I");
	if(mid == NULL){
		(*env)->ExceptionClear(env);
		(*env)->DeleteLocalRef(env, local);
		fprintf(stderr,
			"phone: JNI_OnLoad: GetStaticMethodID(dial) failed\n");
		return;
	}
	g_bridge_class = (*env)->NewGlobalRef(env, local);
	(*env)->DeleteLocalRef(env, local);
	g_bridge_dial_mid = mid;
	g_bridge_sendsms_mid = (*env)->GetStaticMethodID(env, g_bridge_class,
		"sendSms", "(Ljava/lang/String;Ljava/lang/String;)I");
	if(g_bridge_sendsms_mid == NULL){
		(*env)->ExceptionClear(env);
		fprintf(stderr,
			"phone: JNI_OnLoad: GetStaticMethodID(sendSms) failed\n");
		/* Non-fatal — dial still works without it. */
	}
	fprintf(stderr,
		"phone: JNI_OnLoad: InfernodePhoneBridge dial=%p sendSms=%p cached\n",
		(void*)g_bridge_dial_mid, (void*)g_bridge_sendsms_mid);
}

/*
 * INFR-201: fire Intent.ACTION_CALL via InfernodePhoneBridge.dial.
 *
 * Runs on whichever thread called phonebridge_phone_ctl (Inferno
 * kproc), which the JVM doesn't know about. AttachCurrentThread is
 * mandatory; we detach before returning so a long-lived Inferno
 * thread doesn't accumulate JVM attachments.
 *
 * Returns 0 on success, -1 on any failure (no JVM, lookup miss,
 * Kotlin reported failure, exception). Caller surfaces the error
 * string the C side already populated.
 */
static int
android_dial(const char *number, char *err, int errlen)
{
	JNIEnv *env;
	jclass cls;
	jmethodID mid;
	jstring jnum;
	jint rc;
	int attached = 0;

	if(g_vm == NULL){
		snprintf(err, errlen, "phone: JNI not initialised (g_vm null)");
		return -1;
	}
	switch((*g_vm)->GetEnv(g_vm, (void**)&env, JNI_VERSION_1_6)){
	case JNI_OK:
		break;
	case JNI_EDETACHED:
		if((*g_vm)->AttachCurrentThread(g_vm, &env, NULL) != JNI_OK){
			snprintf(err, errlen, "phone: AttachCurrentThread failed");
			return -1;
		}
		attached = 1;
		break;
	default:
		snprintf(err, errlen, "phone: GetEnv failed");
		return -1;
	}

	cls = g_bridge_class;
	mid = g_bridge_dial_mid;
	if(cls == NULL || mid == NULL){
		snprintf(err, errlen,
			"phone: bridge class/methodID not cached "
			"(JNI_OnLoad lookup failed; check libemu.so loader)");
		if(attached) (*g_vm)->DetachCurrentThread(g_vm);
		return -1;
	}
	jnum = (*env)->NewStringUTF(env, number ? number : "");
	rc = (*env)->CallStaticIntMethod(env, cls, mid, jnum);
	if((*env)->ExceptionCheck(env)){
		(*env)->ExceptionDescribe(env);
		(*env)->ExceptionClear(env);
		rc = -1;
	}

	(*env)->DeleteLocalRef(env, jnum);
	if(attached)
		(*g_vm)->DetachCurrentThread(g_vm);

	if(rc != 0){
		snprintf(err, errlen,
			"phone: Android dial returned %d "
			"(no context attached, CALL_PHONE not granted, or no tel: resolver)",
			(int)rc);
		return -1;
	}
	return 0;
}

void
phonebridge_init(void)
{
	fprintf(stderr, "phone: bridge=Android-stub (Telephony not yet wired — INFR-182)\n");
}

int
phonebridge_ctl(const char *verb, const char *rest, char *err, int errlen)
{
	fprintf(stderr, "phone: Android ctl %s%s%s (stub)\n",
		verb ? verb : "", rest ? " " : "", rest ? rest : "");
	(void)err; (void)errlen;
	return 0;
}

int
phonebridge_ctl_status(char *buf, int buflen)
{
	return snprintf(buf, buflen, "stub (Telephony not wired)\n");
}

/*
 * INFR-182 SMS-send slice: hop through the cached
 * InfernodePhoneBridge.sendSms static. Same attach/cache pattern as
 * android_dial — see that function's comment for why we cache in
 * JNI_OnLoad and main-thread-post the SmsManager call.
 */
static int
android_send_sms(const char *number, const char *body, char *err, int errlen)
{
	JNIEnv *env;
	jclass cls;
	jmethodID mid;
	jstring jnum, jbody;
	jint rc;
	int attached = 0;

	if(g_vm == NULL){
		snprintf(err, errlen, "phone: JNI not initialised (g_vm null)");
		return -1;
	}
	switch((*g_vm)->GetEnv(g_vm, (void**)&env, JNI_VERSION_1_6)){
	case JNI_OK:
		break;
	case JNI_EDETACHED:
		if((*g_vm)->AttachCurrentThread(g_vm, &env, NULL) != JNI_OK){
			snprintf(err, errlen, "phone: AttachCurrentThread failed");
			return -1;
		}
		attached = 1;
		break;
	default:
		snprintf(err, errlen, "phone: GetEnv failed");
		return -1;
	}

	cls = g_bridge_class;
	mid = g_bridge_sendsms_mid;
	if(cls == NULL || mid == NULL){
		snprintf(err, errlen,
			"phone: sendSms class/methodID not cached "
			"(JNI_OnLoad lookup failed; check libemu.so loader)");
		if(attached) (*g_vm)->DetachCurrentThread(g_vm);
		return -1;
	}
	jnum  = (*env)->NewStringUTF(env, number ? number : "");
	jbody = (*env)->NewStringUTF(env, body   ? body   : "");
	rc = (*env)->CallStaticIntMethod(env, cls, mid, jnum, jbody);
	if((*env)->ExceptionCheck(env)){
		(*env)->ExceptionDescribe(env);
		(*env)->ExceptionClear(env);
		rc = -1;
	}

	(*env)->DeleteLocalRef(env, jnum);
	(*env)->DeleteLocalRef(env, jbody);
	if(attached)
		(*g_vm)->DetachCurrentThread(g_vm);

	if(rc != 0){
		snprintf(err, errlen,
			"phone: Android sendSms returned %d "
			"(no context attached, SEND_SMS not granted, or SmsManager null)",
			(int)rc);
		return -1;
	}
	return 0;
}

int
phonebridge_send_sms(const char *number, const char *body, char *err, int errlen)
{
	if(number == NULL || number[0] == 0){
		snprintf(err, errlen, "send_sms: missing number");
		return -1;
	}
	if(body == NULL || body[0] == 0){
		snprintf(err, errlen, "send_sms: missing body");
		return -1;
	}
	fprintf(stderr, "phone: Android send_sms to=%s body=%s\n", number, body);
	return android_send_sms(number, body, err, errlen);
}

/*
 * INFR-182 SMS-receive slice. Kotlin's InfernodeSmsReceiver formats
 * the canonical devphone wire record ("from <num> <ts>\n<body>\n") and
 * calls this entry point. We forward the UTF-8 bytes verbatim into
 * phonebridge_post_sms, which fans them to every /phone/sms reader.
 *
 * Naming convention path — works without RegisterNatives.
 */
/*
 * A Java string as UTF-8. Not GetStringUTFChars: that is JNI's
 * "modified" UTF-8, which writes a character beyond U+FFFF (an emoji
 * in a text message) as its two surrogates, three bytes each, and
 * Inferno takes a surrogate for an encoding error. The UTF-16 is
 * converted here instead, a pair to one four-byte sequence.
 * The caller frees the result.
 */
static char*
jstrutf8(JNIEnv *env, jstring js, int *np)
{
	const jchar *u;
	jsize i, n;
	unsigned long r;
	char *b, *p;

	n = (*env)->GetStringLength(env, js);
	u = (*env)->GetStringChars(env, js, NULL);
	if(u == NULL){
		(*env)->ExceptionClear(env);
		return NULL;
	}
	b = malloc(3*(size_t)n + 1);	/* a unit is at most three bytes, a pair four */
	if(b == NULL){
		(*env)->ReleaseStringChars(env, js, u);
		return NULL;
	}
	p = b;
	for(i = 0; i < n; i++){
		r = u[i];
		if(r >= 0xD800 && r <= 0xDBFF && i+1 < n && u[i+1] >= 0xDC00 && u[i+1] <= 0xDFFF){
			r = 0x10000 + ((r - 0xD800) << 10) + (u[i+1] - 0xDC00);
			i++;
		}else if(r >= 0xD800 && r <= 0xDFFF)
			r = 0xFFFD;	/* an unpaired surrogate */
		if(r < 0x80)
			*p++ = r;
		else if(r < 0x800){
			*p++ = 0xC0 | (r >> 6);
			*p++ = 0x80 | (r & 0x3F);
		}else if(r < 0x10000){
			*p++ = 0xE0 | (r >> 12);
			*p++ = 0x80 | ((r >> 6) & 0x3F);
			*p++ = 0x80 | (r & 0x3F);
		}else{
			*p++ = 0xF0 | (r >> 18);
			*p++ = 0x80 | ((r >> 12) & 0x3F);
			*p++ = 0x80 | ((r >> 6) & 0x3F);
			*p++ = 0x80 | (r & 0x3F);
		}
	}
	*p = 0;
	(*env)->ReleaseStringChars(env, js, u);
	*np = p - b;
	return b;
}

JNIEXPORT void JNICALL
Java_io_infernode_InfernodePhoneBridge_postSms(JNIEnv *env, jclass cls,
                                               jstring jrecord)
{
	char *bytes;
	int n;

	(void)cls;
	if(jrecord == NULL)
		return;
	bytes = jstrutf8(env, jrecord, &n);
	if(bytes == NULL)
		return;
	if(n > 0){
		phonebridge_post_sms(bytes, n);
		fprintf(stderr, "phone: Android postSms forwarded %d bytes\n", n);
	}
	free(bytes);
}

/* Inbound paths land via phonebridge_post_sms / phonebridge_post_call_event
 * once INFR-182 wires the ContentObserver + TelephonyCallback through the
 * JNI surface. Stub does nothing — readers of /phone/sms and /phone/phone
 * block forever, which is the correct behaviour. */

int
phonebridge_phone_ctl(const char *verb, const char *rest, char *err, int errlen)
{
	/* INFR-201: dial is the only verb wired today. answer / hangup
	 * need TelecomManager.acceptRingingCall + endCall (API 26+,
	 * ANSWER_PHONE_CALLS perm) and live with the rest of INFR-182. */
	if(verb != NULL && strcmp(verb, "dial") == 0){
		if(rest == NULL || rest[0] == 0){
			snprintf(err, errlen, "phone: dial: missing number");
			return -1;
		}
		fprintf(stderr, "phone: Android dial %s\n", rest);
		return android_dial(rest, err, errlen);
	}
	/*
	 * Everything else is refused with its reason, as iOS refuses: a
	 * write that "succeeds" with nothing done is worse than an error
	 * (docs/HELLAPHONE.md, "Why no desktop stub"). It returned 0 here,
	 * so a hangup looked done and the call went on.
	 */
	fprintf(stderr, "phone: Android phone_ctl %s%s%s refused\n",
		verb ? verb : "", rest ? " " : "", rest ? rest : "");
	if(verb != NULL && strcmp(verb, "dtmf") == 0)
		snprintf(err, errlen,
			"Android: tones in a call are sent by the default phone app "
			"(an InCallService); use its keypad");
	else if(verb != NULL && (strcmp(verb, "answer") == 0 || strcmp(verb, "hangup") == 0))
		snprintf(err, errlen,
			"Android: %s is not wired yet (INFR-182); use the call screen", verb);
	else
		snprintf(err, errlen, "phone_ctl: unknown verb %s", verb ? verb : "");
	return -1;
}

int
phonebridge_signal(void)
{
	return -1;
}

int
phonebridge_status(char *buf, int buflen)
{
	return snprintf(buf, buflen, "Android stub — Telephony not wired (INFR-182)\n");
}

int
phonebridge_calls(char *buf, int buflen)
{
	(void)buf; (void)buflen;
	return 0;
}

int
phonebridge_contacts(char *buf, int buflen)
{
	/* INFR-182 will wire ContactsContract via the JNI surface. Same
	 * line format as the iOS bridge: <name>\t<kind>\t<number>\n. */
	return snprintf(buf, buflen, "# contacts: Android bridge not wired (INFR-182)\n");
}

/*
 * Biometric-protected secret storage (/phone/bio_*): InfernodeBiometric
 * (Kotlin), an AES-256-GCM key of the Android Keystore per slot needing
 * a strong biometric for each use and invalidated when the biometrics
 * enrolled change, StrongBox where there is one; the sealed secret in
 * noBackupFilesDir.  The same contract as emu/iOS/phonebridge.m.
 *
 * Called on an Inferno kproc.  The Kotlin side posts the work and the
 * system's prompt to the main thread and waits a bounded time (two
 * minutes), so a prompt nobody answers returns an error rather than
 * holding the kproc for ever.
 */
static jclass    g_bio_class;		/* global ref, owned */
static jmethodID g_bio_available_mid;	/* available()I */
static jmethodID g_bio_store_mid;	/* store(String, byte[])String */
static jmethodID g_bio_retrieve_mid;	/* retrieve(String)byte[] */
static jmethodID g_bio_lasterror_mid;	/* lastError()String */

void
biobridge_jni_init(JNIEnv *env)
{
	jclass local;

	local = (*env)->FindClass(env, "io/infernode/InfernodeBiometric");
	if(local == NULL){
		(*env)->ExceptionClear(env);
		fprintf(stderr, "phone: JNI_OnLoad: FindClass(InfernodeBiometric) failed\n");
		return;
	}
	g_bio_class = (*env)->NewGlobalRef(env, local);
	(*env)->DeleteLocalRef(env, local);
	g_bio_available_mid = (*env)->GetStaticMethodID(env, g_bio_class, "available", "()I");
	g_bio_store_mid = (*env)->GetStaticMethodID(env, g_bio_class, "store",
		"(Ljava/lang/String;[B)Ljava/lang/String;");
	g_bio_retrieve_mid = (*env)->GetStaticMethodID(env, g_bio_class, "retrieve",
		"(Ljava/lang/String;)[B");
	g_bio_lasterror_mid = (*env)->GetStaticMethodID(env, g_bio_class, "lastError",
		"()Ljava/lang/String;");
	if((*env)->ExceptionCheck(env) || g_bio_available_mid == NULL || g_bio_store_mid == NULL ||
	   g_bio_retrieve_mid == NULL || g_bio_lasterror_mid == NULL){
		(*env)->ExceptionClear(env);
		fprintf(stderr, "phone: JNI_OnLoad: InfernodeBiometric methods not found\n");
		g_bio_available_mid = NULL;
	}
}

/* The JNIEnv for this thread, attaching it if need be (*attached set). */
static JNIEnv*
bioenv(int *attached, char *err, int errlen)
{
	JNIEnv *env;

	*attached = 0;
	if(g_vm == NULL || g_bio_class == NULL || g_bio_available_mid == NULL){
		snprintf(err, errlen, "biometric bridge not initialised");
		return NULL;
	}
	switch((*g_vm)->GetEnv(g_vm, (void**)&env, JNI_VERSION_1_6)){
	case JNI_OK:
		return env;
	case JNI_EDETACHED:
		if((*g_vm)->AttachCurrentThread(g_vm, &env, NULL) != JNI_OK){
			snprintf(err, errlen, "biometric: AttachCurrentThread failed");
			return NULL;
		}
		*attached = 1;
		return env;
	}
	snprintf(err, errlen, "biometric: GetEnv failed");
	return NULL;
}

static void
biodetach(int attached)
{
	if(attached)
		(*g_vm)->DetachCurrentThread(g_vm);
}

/* InfernodeBiometric.lastError() into err */
static void
biolasterror(JNIEnv *env, char *err, int errlen)
{
	jstring js;
	const char *s;

	js = (jstring)(*env)->CallStaticObjectMethod(env, g_bio_class, g_bio_lasterror_mid);
	if((*env)->ExceptionCheck(env) || js == NULL){
		(*env)->ExceptionClear(env);
		snprintf(err, errlen, "biometric: failed");
		return;
	}
	s = (*env)->GetStringUTFChars(env, js, NULL);
	snprintf(err, errlen, "biometric: %s", s != NULL ? s : "failed");
	if(s != NULL)
		(*env)->ReleaseStringUTFChars(env, js, s);
	(*env)->DeleteLocalRef(env, js);
}

int
phonebridge_bio_available(void)
{
	JNIEnv *env;
	int attached;
	jint r;
	char err[64];

	env = bioenv(&attached, err, sizeof err);
	if(env == NULL)
		return -1;
	r = (*env)->CallStaticIntMethod(env, g_bio_class, g_bio_available_mid);
	if((*env)->ExceptionCheck(env)){
		(*env)->ExceptionClear(env);
		r = -1;
	}
	biodetach(attached);
	return r;
}

int
phonebridge_bio_store(const char *name, const char *payload, int n,
                      char *err, int errlen)
{
	JNIEnv *env;
	int attached, rc;
	jstring jname, jerr;
	jbyteArray jdata;
	const char *s;

	if(name == NULL || name[0] == 0 || payload == NULL || n <= 0){
		snprintf(err, errlen, "bio_store: missing name or payload");
		return -1;
	}
	env = bioenv(&attached, err, errlen);
	if(env == NULL)
		return -1;
	jname = (*env)->NewStringUTF(env, name);
	jdata = (*env)->NewByteArray(env, n);
	if(jname == NULL || jdata == NULL){
		(*env)->ExceptionClear(env);
		snprintf(err, errlen, "bio_store: out of memory");
		biodetach(attached);
		return -1;
	}
	(*env)->SetByteArrayRegion(env, jdata, 0, n, (const jbyte*)payload);
	jerr = (jstring)(*env)->CallStaticObjectMethod(env, g_bio_class, g_bio_store_mid, jname, jdata);
	rc = 0;
	if((*env)->ExceptionCheck(env)){
		(*env)->ExceptionClear(env);
		snprintf(err, errlen, "bio_store: exception");
		rc = -1;
	}else if(jerr != NULL){
		s = (*env)->GetStringUTFChars(env, jerr, NULL);
		snprintf(err, errlen, "bio_store: %s", s != NULL ? s : "failed");
		if(s != NULL)
			(*env)->ReleaseStringUTFChars(env, jerr, s);
		(*env)->DeleteLocalRef(env, jerr);
		rc = -1;
	}
	/* the secret's copy in the JVM: zeroed, as far as we can */
	{
		jbyte *z = (*env)->GetByteArrayElements(env, jdata, NULL);
		if(z != NULL){
			memset(z, 0, n);
			(*env)->ReleaseByteArrayElements(env, jdata, z, 0);
		}
	}
	(*env)->DeleteLocalRef(env, jdata);
	(*env)->DeleteLocalRef(env, jname);
	biodetach(attached);
	return rc;
}

int
phonebridge_bio_retrieve(const char *name, char *buf, int buflen,
                         char *err, int errlen)
{
	JNIEnv *env;
	int attached, n;
	jstring jname;
	jbyteArray jdata;
	jbyte *b;

	if(name == NULL || name[0] == 0 || buf == NULL || buflen <= 0){
		snprintf(err, errlen, "bio_retrieve: missing name or buffer");
		return -1;
	}
	env = bioenv(&attached, err, errlen);
	if(env == NULL)
		return -1;
	jname = (*env)->NewStringUTF(env, name);
	jdata = (jbyteArray)(*env)->CallStaticObjectMethod(env, g_bio_class, g_bio_retrieve_mid, jname);
	if((*env)->ExceptionCheck(env)){
		(*env)->ExceptionClear(env);
		jdata = NULL;
	}
	(*env)->DeleteLocalRef(env, jname);
	if(jdata == NULL){
		biolasterror(env, err, errlen);
		biodetach(attached);
		return -1;
	}
	n = (*env)->GetArrayLength(env, jdata);
	if(n > buflen)
		n = buflen;
	b = (*env)->GetByteArrayElements(env, jdata, NULL);
	if(b != NULL){
		memcpy(buf, b, n);
		memset(b, 0, n);
		(*env)->ReleaseByteArrayElements(env, jdata, b, 0);
	}else
		n = 0;
	(*env)->DeleteLocalRef(env, jdata);
	biodetach(attached);
	return n;
}
