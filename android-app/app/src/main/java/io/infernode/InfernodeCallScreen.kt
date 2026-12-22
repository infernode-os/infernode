package io.infernode

import android.Manifest
import android.app.Activity
import android.app.AlertDialog
import android.app.role.RoleManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.provider.Settings
import android.telecom.Call
import android.telecom.CallScreeningService
import android.util.Log
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat

/**
 * Who is calling, for /phone/calls and /phone/phone's call events.
 *
 * Android tells the number of a call that comes in to the phone's
 * dialler, to an app that may read the call log (which Google Play
 * restricts), or to the one the user has made the call screening app.
 * InferNode is the last, if the user says so. It screens nothing: every
 * call is let through at once, as it came, and its number noted.
 */
class InfernodeCallScreeningService : CallScreeningService() {
    override fun onScreenCall(details: Call.Details) {
        // first, and whatever happens after: Android holds the call for it
        respondToCall(details, CallResponse.Builder().build())
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q &&
            details.callDirection != Call.Details.DIRECTION_INCOMING) return
        InfernodeMediaBridge.calledBy(details.handle?.schemeSpecificPart)
    }
}

/** The role: whether InferNode has it, and asking the user for it. */
object InfernodeCallScreen {
    const val REQ_CALLERID = 1004
    private const val TAG = "InfernodeCallScreen"

    private fun roles(ctx: Context): RoleManager? =
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) null
        else ctx.getSystemService(RoleManager::class.java)
            ?.takeIf { it.isRoleAvailable(RoleManager.ROLE_CALL_SCREENING) }

    fun state(ctx: Context): String {
        val rm = roles(ctx) ?: return "unavailable"
        return if (rm.isRoleHeld(RoleManager.ROLE_CALL_SCREENING)) "on" else "off"
    }

    /** "callerid on|off": the user is asked; nil, or why not. */
    fun set(ctx: Context, want: String): String? {
        if (want != "on" && want != "off") return "usage: callerid on|off"
        val rm = roles(ctx) ?: return "this phone has no call screening app"
        if (state(ctx) == want) return null
        val act = InfernodeContacts.front.get() ?: return "InferNode is not on the screen, to ask the user"
        act.runOnUiThread {
            if (act.isFinishing) return@runOnUiThread
            if (want == "off") open(act, Intent(Settings.ACTION_MANAGE_DEFAULT_APPS_SETTINGS))
            else AlertDialog.Builder(act)
                .setTitle("Who is calling")
                .setMessage("Android tells the number of a caller to the phone's call " +
                    "screening app. If you make InferNode that app, it can say who is " +
                    "calling. It lets every call through and blocks none.\n\n" +
                    "It takes the place of the app that screens your calls now, if there " +
                    "is one: that app's warnings and blocking of unwanted calls stop.\n\n" +
                    "To know callers who are in your contacts it needs to read your " +
                    "contacts too. When you ask who is calling, the caller's name and " +
                    "number go to the AI service you have chosen; and programs and " +
                    "machines you have authorised can read them.")
                .setPositiveButton("Continue") { _, _ ->
                    open(act, rm.createRequestRoleIntent(RoleManager.ROLE_CALL_SCREENING))
                }
                .setNegativeButton("Not now", null)
                .show()
        }
        return null
    }

    @Suppress("DEPRECATION")
    private fun open(act: Activity, i: Intent) {
        try {
            act.startActivityForResult(i, REQ_CALLERID)
        } catch (e: RuntimeException) {
            Log.w(TAG, "${i.action}: ${e.message}")
        }
    }

    /** Android's question is answered: contacts next, if it was yes. */
    fun answered(act: Activity) {
        if (state(act) == "on" && ContextCompat.checkSelfPermission(act, Manifest.permission.READ_CONTACTS)
            != PackageManager.PERMISSION_GRANTED)
            ActivityCompat.requestPermissions(act, arrayOf(Manifest.permission.READ_CONTACTS),
                InfernodeContacts.REQ_CONTACTS)
    }
}
