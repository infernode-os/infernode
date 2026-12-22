package io.infernode

import android.Manifest
import android.annotation.SuppressLint
import android.app.AlarmManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioManager
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.PowerManager
import android.telecom.TelecomManager
import android.telephony.TelephonyCallback
import android.telephony.TelephonyManager
import android.util.Log
import android.view.KeyEvent
import androidx.core.content.ContextCompat
import java.util.concurrent.FutureTask
import java.util.concurrent.TimeUnit

/**
 * The phone's volume, its media keys, and the call in hand, for
 * emu/Android/mediabridge.c (devmedia, #Ω, media(3)) and phonebridge.c
 * (/phone/phone's dial, answer and hangup, /phone/sms's send, /phone/calls, /phone/contacts,
 * /phone/ctl's wake).
 *
 * ask is called on a thread of mediabridge.c's; the work is done on one
 * of this object's own, in turn, and its answer waited for.  "+" and
 * what was found, or "-" and why not, in UTF-8 (JNI's own strings are
 * not, for an emoji in a contact's name).
 */
object InfernodeMediaBridge {

    private const val TAG = "InfernodeMediaBridge"
    private const val WAIT_S = 4L

    @Volatile private var appContext: Context? = null
    private val worker by lazy { HandlerThread("inferno-media").also { it.start() } }
    private val handler by lazy { Handler(worker.looper) }

    // the call's state (state, below); who is calling is
    // InfernodeCallScreen's
    @Volatile private var callState = "idle"
    @Volatile private var callSince = 0L
    @Volatile private var caller = "-"

    /**
     * A call is coming in, which Android says before the phone rings:
     * its number, or null if it was withheld. Kept until the call is
     * over; one that comes during another is not taken for it.
     */
    fun calledBy(number: String?) {
        val n = number?.filter { it.isDigit() || it in "+*#" }.orEmpty().ifEmpty { "withheld" }
        handler.post {
            if (callState == "active") return@post
            caller = n
            // a call that never rang here (turned away by another app)
            handler.postDelayed({ if (callState == "idle" && caller == n) caller = "-" }, 15_000)
        }
    }

    private val streams = linkedMapOf(
        "media" to AudioManager.STREAM_MUSIC,
        "ring" to AudioManager.STREAM_RING,
        "call" to AudioManager.STREAM_VOICE_CALL,
        "alarm" to AudioManager.STREAM_ALARM,
        "notification" to AudioManager.STREAM_NOTIFICATION,
    )

    private val keys = mapOf(
        "play" to KeyEvent.KEYCODE_MEDIA_PLAY,
        "pause" to KeyEvent.KEYCODE_MEDIA_PAUSE,
        "next" to KeyEvent.KEYCODE_MEDIA_NEXT,
        "previous" to KeyEvent.KEYCODE_MEDIA_PREVIOUS,
        "stop" to KeyEvent.KEYCODE_MEDIA_STOP,
    )

    @JvmStatic
    fun attach(ctx: Context) {
        val first = appContext == null
        appContext = ctx.applicationContext
        if (!first || Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return
        val a = am() ?: return
        a.addOnModeChangedListener({ r -> handler.post(r) }) { callChanged(state(a)) }
        watchCalls()
    }

    private var watching: Any? = null

    /** The telephone's own word on its calls, once it may be had. */
    fun watchCalls() {
        val ctx = appContext ?: return
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S || !mayAskTelephone(ctx)) return
        handler.post {
            if (watching != null) return@post
            val cb = object : TelephonyCallback(), TelephonyCallback.CallStateListener {
                override fun onCallStateChanged(state: Int) = callChanged(stateOfLine(state))
            }
            try {
                ctx.getSystemService(TelephonyManager::class.java)
                    ?.registerTelephonyCallback({ r -> handler.post(r) }, cb) ?: return@post
                watching = cb
            } catch (e: RuntimeException) {
                Log.w(TAG, "call state: ${e.message}")
            }
        }
    }

    private fun mayAskTelephone(ctx: Context) =
        ContextCompat.checkSelfPermission(ctx, Manifest.permission.READ_PHONE_STATE) ==
            PackageManager.PERMISSION_GRANTED

    /*
     * By the telephone if it may be asked; else by the phone's audio,
     * which needs no permission but does not change for a call that
     * rings in silence (the ringer off, or on vibrate).
     */
    @Suppress("DEPRECATION")
    @SuppressLint("MissingPermission")
    private fun state(a: AudioManager): String {
        val ctx = appContext
        if (ctx != null && mayAskTelephone(ctx))
            ctx.getSystemService(TelephonyManager::class.java)?.let { return stateOfLine(it.callState) }
        return stateOf(a.mode)
    }

    private fun stateOfLine(s: Int) = when (s) {
        TelephonyManager.CALL_STATE_RINGING -> "ringing"
        TelephonyManager.CALL_STATE_OFFHOOK -> "active"
        else -> "idle"
    }

    private fun am() = appContext?.getSystemService(Context.AUDIO_SERVICE) as? AudioManager

    private fun stateOf(mode: Int) = when (mode) {
        AudioManager.MODE_RINGTONE, AudioManager.MODE_CALL_SCREENING -> "ringing"
        AudioManager.MODE_IN_CALL -> "active"
        else -> "idle"      // MODE_IN_COMMUNICATION is an app's own call
    }

    private fun callChanged(s: String) {
        if (s == callState) return
        val was = callState
        callState = s
        callSince = System.currentTimeMillis()
        val say = if (s == "idle") "ended" else s
        Log.i(TAG, "call: $was -> $s")
        try {
            InfernodePhoneBridge.postCall("$say $caller ${iso(callSince)}\n")
        } catch (e: UnsatisfiedLinkError) {
            Log.w(TAG, "call event before libemu.so")
        }
        if (s == "idle") caller = "-"
    }

    private fun iso(ms: Long): String =
        java.time.Instant.ofEpochMilli(ms).truncatedTo(java.time.temporal.ChronoUnit.SECONDS).toString()

    @JvmStatic
    fun ask(op: String, arg: ByteArray): ByteArray = asked(op, String(arg)).toByteArray()

    private fun asked(op: String, arg: String): String {
        val t = FutureTask { answer(op, arg) }
        handler.post(t)
        return try {
            t.get(WAIT_S, TimeUnit.SECONDS)
        } catch (e: Exception) {
            t.cancel(false)
            "-$op: the phone did not answer"
        }
    }

    private fun answer(op: String, arg: String): String {
        val a = am() ?: return "-$op: the app is not ready"
        return try {
            when (op) {
                "volumes" -> "+" + streams.entries.joinToString("") { (n, s) -> "$n ${percent(a, s)}\n" }
                "volume" -> volume(a, arg)
                "playing" -> if (players(a) > arg.toInt()) "+1" else "+0"
                "key" -> {
                    val k = keys[arg] ?: return "-no such key: $arg"
                    a.dispatchMediaKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, k))
                    a.dispatchMediaKeyEvent(KeyEvent(KeyEvent.ACTION_UP, k))
                    "+"
                }
                "call" -> call(a, arg)
                "calls" -> calls(a)
                "dial" -> InfernodePhoneBridge.dial(arg)?.let { "-$it" } ?: "+".also { calledBy(arg) }
                "sms" -> InfernodePhoneBridge.sendSms(arg.substringBefore(' '), arg.substringAfter(' '))
                    ?.let { "-$it" } ?: "+"
                "contacts" -> "+" + (appContext?.let { InfernodeContacts.list(it, arg.toInt()) } ?: "")
                "wake" -> wake(arg.trim().toLongOrNull() ?: return "-usage: wake seconds-since-the-epoch|0")
                "wakes" -> "+wake=$wakeAt held=${if (lock?.isHeld == true) "yes" else "no"}\n" +
                    "callerid=${appContext?.let { InfernodeCallScreen.state(it) }}\n"
                "callerid" -> (appContext?.let { InfernodeCallScreen.set(it, arg.trim()) })?.let { "-$it" } ?: "+"
                else -> "-unknown request $op"
            }
        } catch (e: SecurityException) {
            // the ringer while Do Not Disturb is on, for one
            Log.w(TAG, "$op $arg: ${e.message}")
            "-the phone does not allow it: ${e.message}"
        } catch (e: RuntimeException) {
            Log.w(TAG, "$op $arg", e)
            "-$op: ${e.javaClass.simpleName}"
        }
    }

    // those sounding now, but not whose: isMusicActive is true of
    // InferNode's own voice, whose stream stays open after it
    private fun players(a: AudioManager) = a.activePlaybackConfigurations.count {
        when (it.audioAttributes.usage) {
            AudioAttributes.USAGE_MEDIA, AudioAttributes.USAGE_GAME, AudioAttributes.USAGE_UNKNOWN -> true
            else -> false
        }
    }

    private fun percent(a: AudioManager, s: Int): Int {
        val max = a.getStreamMaxVolume(s)
        return if (max <= 0) 0 else Math.round(a.getStreamVolume(s) * 100f / max)
    }

    private fun volume(a: AudioManager, arg: String): String {
        val f = arg.split(' ')
        val s = streams[f[0]] ?: return "-no such stream: ${f[0]}"
        val n = f[2].toInt()
        val max = a.getStreamMaxVolume(s)
        val min = a.getStreamMinVolume(s)
        if (a.isVolumeFixed) return "-this phone's volume cannot be changed"
        when (f[1]) {
            "mute" -> { a.adjustStreamVolume(s, AudioManager.ADJUST_MUTE, 0); return "+" }
            "unmute" -> { a.adjustStreamVolume(s, AudioManager.ADJUST_UNMUTE, 0); return "+" }
        }
        val was = a.getStreamVolume(s)
        // the phone has few steps (15 for media): a change asked for is
        // at least one of them, and only 0 is silence
        var want = if (f[1] == "add") {
            val by = Math.round(n * max / 100f)
            was + (if (by == 0) Integer.signum(n) else by)
        } else {
            val to = Math.round(n * max / 100f)
            if (n > 0 && to == 0) 1 else to
        }
        want = want.coerceIn(min, max)
        a.setStreamVolume(s, want, AudioManager.FLAG_SHOW_UI)
        val now = a.getStreamVolume(s)
        return if (now == want) "+" else "-the phone kept ${f[0]} at ${percent(a, s)}"
    }

    // API 28 has both; endCall is deprecated since, for apps that are the
    // phone's dialler or its companion, and is what there is for others
    @Suppress("DEPRECATION")
    @SuppressLint("MissingPermission")
    private fun call(a: AudioManager, verb: String): String {
        val ctx = appContext ?: return "-the app is not ready"
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return "-$verb needs Android 9"
        if (ContextCompat.checkSelfPermission(ctx, Manifest.permission.ANSWER_PHONE_CALLS)
            != PackageManager.PERMISSION_GRANTED) return "-$verb: InferNode is not allowed to answer and end calls"
        val tm = ctx.getSystemService(Context.TELECOM_SERVICE) as? TelecomManager ?: return "-no telephone"
        return when (verb) {
            "answer" -> {
                if (state(a) != "ringing") return "-no call is ringing"
                tm.acceptRingingCall()
                "+"
            }
            "hangup" -> if (tm.endCall()) "+" else "-no call to end"
            else -> "-unknown verb $verb"
        }
    }

    /*
     * Awake at a time (seconds since the epoch; 0, none), for alarmfs(4).
     *
     * With its screen off a phone's processor stops, and InferNode's
     * clock with it.  Exact alarms need a permission Android gives to
     * alarm clocks, or that the user must find in Settings.  This needs
     * none: the processor is kept running through the last HOLD_S before
     * the time and RING_S after; for a time further off, Android is asked
     * to wake the app when that begins, which it may do up to an hour late.
     */
    private const val HOLD_S = 70 * 60L
    private const val RING_S = 150L
    @Volatile private var wakeAt = 0L
    @Volatile private var lock: PowerManager.WakeLock? = null

    private fun wake(t: Long): String {
        val ctx = appContext ?: return "-the app is not ready"
        val now = System.currentTimeMillis() / 1000
        val am = ctx.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        val pi = PendingIntent.getBroadcast(ctx, 0, Intent(ctx, InfernodeWakeReceiver::class.java),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val was = wakeAt
        wakeAt = t
        am.cancel(pi)
        // one that has just come due is still being sounded: its hold
        // runs out by itself
        if (was == 0L || was > now) { lock?.let { if (it.isHeld) it.release() }; lock = null }
        if (t == 0L) return "+"
        if (t - now > HOLD_S) {
            am.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, (t - HOLD_S) * 1000, pi)
            return "+"
        }
        val pm = ctx.getSystemService(Context.POWER_SERVICE) as PowerManager
        lock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "infernode:alarm").also {
            it.setReferenceCounted(false)
            it.acquire((maxOf(t - now, 0) + RING_S) * 1000)
        }
        return "+"
    }

    /** Android woke the app: hold it awake for the time that is near. */
    internal fun woken() {
        handler.post { if (wakeAt != 0L) wake(wakeAt) }
    }

    private fun calls(a: AudioManager): String {
        val s = state(a)
        if (s == "idle") return "+"
        val since = if (s == callState && callSince != 0L) iso(callSince) else "-"
        return "+$s\t$caller\t$since\t-\n"
    }
}

/** The time InfernodeMediaBridge asked Android to wake the app at. */
class InfernodeWakeReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) = InfernodeMediaBridge.woken()
}
