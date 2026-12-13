package io.infernode

import android.app.Activity
import android.app.AlertDialog
import android.app.role.RoleManager
import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.os.Build
import android.provider.Settings
import android.util.Log

/**
 * Texting (SEND_SMS / RECEIVE_SMS / READ_SMS) only while InferNode is the
 * phone's digital assistant app.
 *
 * Google Play lets an app hold the SMS permissions only while it is the
 * user's default SMS, Phone or Assistant handler (or under a listed
 * exception). InferNode qualifies for the Assistant role through the
 * ACTION_ASSIST filter on InfernodeSplashActivity. Play's rules this
 * enforces:
 *   - ask to be the assistant BEFORE asking for the SMS permissions;
 *   - stop using them as soon as InferNode is no longer the assistant
 *     (every send and receive checks [held]).
 *
 * We offer once, on first launch, and open the Digital assistant app
 * page in Settings (apps cannot request this role directly). If the
 * user declines we do not ask again; they can choose InferNode later in Settings > Apps >
 * Default apps > Digital assistant app, and the next launch then asks
 * for the SMS permissions.
 *
 * A debuggable (development) build is not gated, so SMS can still be
 * exercised on a dev device without changing its assistant.
 *
 * RoleManager is API 29+. On Android 9 (API 28) the gate stays closed:
 * no texting from the Play build there.
 */
object InfernodeAssistantRole {
    private const val TAG = "InfernodeAssistant"
    private const val PREFS = "infernode.assistant"
    private const val ASKED = "asked"

    fun debuggable(ctx: Context) =
        (ctx.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0

    /** May InferNode use the SMS permissions right now? */
    fun held(ctx: Context): Boolean {
        if (debuggable(ctx)) return true
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return false
        val rm = ctx.getSystemService(RoleManager::class.java) ?: return false
        return rm.isRoleAvailable(RoleManager.ROLE_ASSISTANT) &&
            rm.isRoleHeld(RoleManager.ROLE_ASSISTANT)
    }

    /**
     * Offer, once ever, to make InferNode the phone's assistant. Returns
     * true if the offer was shown; the caller then waits for
     * onActivityResult with [requestCode] before asking for permissions.
     *
     * Android does not let an app request the Assistant role itself
     * (it is not requestable through RoleManager.createRequestRoleIntent:
     * that intent returns at once, cancelled, with no dialog). The user
     * picks the digital assistant app in Settings, so we explain why and
     * open that page. On return, the caller asks for the permissions,
     * texting among them only if InferNode is now the assistant.
     */
    fun askOnce(act: Activity, requestCode: Int): Boolean {
        if (held(act) || Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return false
        val prefs = act.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        if (prefs.getBoolean(ASKED, false)) return false
        val rm = act.getSystemService(RoleManager::class.java) ?: return false
        if (!rm.isRoleAvailable(RoleManager.ROLE_ASSISTANT)) return false
        prefs.edit().putBoolean(ASKED, true).apply()
        AlertDialog.Builder(act)
            .setTitle("Let InferNode handle texts?")
            .setMessage(
                "InferNode can send texts you ask for and act on texts you receive, " +
                "but only while it is your phone's digital assistant app.\n\n" +
                "To allow this, choose InferNode under Digital assistant app on the " +
                "next screen, then come back. You can change it in Settings at any time."
            )
            .setCancelable(false)
            .setPositiveButton("Open settings") { _, _ ->
                if (!openSettings(act, requestCode)) act.onActivityResultCompat(requestCode)
            }
            .setNegativeButton("Not now") { _, _ -> act.onActivityResultCompat(requestCode) }
            .show()
        return true
    }

    /** Settings > Default apps > Digital assistant app, or the nearest page. */
    private fun openSettings(act: Activity, requestCode: Int): Boolean {
        for (action in listOf(
            Settings.ACTION_VOICE_INPUT_SETTINGS,
            Settings.ACTION_MANAGE_DEFAULT_APPS_SETTINGS,
        )) {
            try {
                (act as? Callback)?.assistantSettingsOpened()
                @Suppress("DEPRECATION")
                act.startActivityForResult(Intent(action), requestCode)
                return true
            } catch (t: Throwable) {
                Log.w(TAG, "$action: ${t.javaClass.simpleName} ${t.message}")
            }
        }
        return false
    }

    /** Hand the "done" back to the activity as if Settings had returned. */
    private fun Activity.onActivityResultCompat(requestCode: Int) {
        (this as? Callback)?.assistantOfferDone(requestCode)
    }

    /** Implemented by the activity that asked (InfernodeSDLActivity). */
    interface Callback {
        fun assistantOfferDone(requestCode: Int)
        fun assistantSettingsOpened()
    }
}
