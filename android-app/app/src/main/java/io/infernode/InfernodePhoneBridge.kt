package io.infernode

import android.Manifest
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.telephony.SmsManager
import android.util.Log
import androidx.core.content.ContextCompat

/**
 * Calls placed and texts sent for emu/Android/phonebridge.c, asked for
 * through InfernodeMediaBridge.ask (on its thread); texts and call
 * events handed to it (postSms, postCall).
 *
 * dial and sendSms answer null once Android has taken the request, or
 * why not, as the program that wrote to /phone will be told it.  What
 * becomes of a call or a text after that is not known here.
 */
object InfernodePhoneBridge {

    private const val TAG = "InfernodePhoneBridge"

    @Volatile
    private var appContext: Context? = null

    /**
     * Hand the bridge an applicationContext. Call once from the
     * Activity (or Service) onCreate; subsequent calls overwrite.
     * The C side is no-op until this has been called at least once.
     */
    @JvmStatic
    fun attach(ctx: Context) {
        appContext = ctx.applicationContext
        Log.i(TAG, "attached applicationContext for /phone bridge")
    }

    /** Place a call: "dial number" written to /phone/phone. */
    fun dial(number: String): String? {
        val ctx = appContext ?: return "the app is not ready"
        if (ContextCompat.checkSelfPermission(ctx, Manifest.permission.CALL_PHONE)
            != PackageManager.PERMISSION_GRANTED
        ) return "InferNode is not allowed to place calls (Android's Settings, Apps, InferNode, Permissions, Phone)"
        // fromParts, not parse("tel:$number"): parse reads a '#' as the
        // start of the URI's fragment, so "*#06#" or a carrier's "*67#"
        // reached the dialler cut short at it; fromParts encodes it
        // (%23) as part of the number.
        val intent = Intent(Intent.ACTION_CALL, Uri.fromParts("tel", number, null))
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)    // from no Activity
        return try {
            ctx.startActivity(intent)
            null
        } catch (e: ActivityNotFoundException) {
            "this device has no app that places calls"
        }
    }

    /** Send a text, in parts if it is long: "send number body" written to /phone/sms. */
    fun sendSms(number: String, body: String): String? {
        val ctx = appContext ?: return "the app is not ready"
        // Play: SMS only while InferNode is the phone's assistant.
        if (!InfernodeAssistantRole.held(ctx))
            return "InferNode must be the phone's digital assistant app to send texts"
        if (ContextCompat.checkSelfPermission(ctx, Manifest.permission.SEND_SMS)
            != PackageManager.PERMISSION_GRANTED
        ) return "InferNode is not allowed to send texts (Android's Settings, Apps, InferNode, Permissions, SMS)"
        val sms: SmsManager = (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            ctx.getSystemService(SmsManager::class.java)
        } else {
            @Suppress("DEPRECATION")
            SmsManager.getDefault()
        }) ?: return "this device does not send texts"
        val parts = sms.divideMessage(body)
        if (parts.size <= 1) sms.sendTextMessage(number, null, body, null, null)
        else sms.sendMultipartTextMessage(number, null, parts, null, null)
        return null
    }

    /**
     * INFR-182 SMS-receive slice. Pushes a pre-formatted devphone wire
     * record ("from <sender> <ts>\n<body>\n") into native, which calls
     * `phonebridge_post_sms` and fans it out to every open reader of
     * `/phone/sms`. Implementation lives in `emu/Android/phonebridge.c`
     * (`Java_io_infernode_InfernodePhoneBridge_postSms`).
     *
     * Throws `UnsatisfiedLinkError` if libemu.so isn't loaded in the
     * receiver's process — see InfernodeSmsReceiver for how that's
     * handled.
     */
    @JvmStatic
    external fun postSms(record: String)

    /** A call begun, answered or ended, to every reader of /phone/phone. */
    @JvmStatic
    external fun postCall(record: String)

    init {
        // libemu.so is loaded by SDLActivity.loadLibraries() during the
        // Activity bring-up, before InfernodePhoneBridge.attach() runs.
        // But the SMS receiver process may pre-empt that on a cold-start
        // broadcast: ensure the native side is loaded so postSms resolves.
        try {
            System.loadLibrary("SDL3")
            System.loadLibrary("emu")
        } catch (ule: UnsatisfiedLinkError) {
            // Already loaded by SDLActivity in the normal path — ignore.
        }
    }
}
