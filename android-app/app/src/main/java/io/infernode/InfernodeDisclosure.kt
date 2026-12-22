package io.infernode

import android.app.Activity
import android.app.AlertDialog
import android.content.Context

/**
 * Google Play's Prominent Disclosure, shown in the app before the
 * permission prompts: what InferNode reads (microphone, location,
 * camera, texts, calls; contacts are InfernodeContacts'), what it does with it, and where it goes.
 *
 * Continue goes on to the prompts (the assistant role first, then the
 * runtime permissions) and the disclosure is not shown again. Not now
 * asks for nothing this launch, and the disclosure comes back on the
 * next one, as Play requires consent before the prompts.
 */
object InfernodeDisclosure {
    private const val PREFS = "infernode.disclosure"
    private const val ACCEPTED = "accepted"

    private const val TEXT =
        "InferNode runs a node of a distributed operating system on this phone. " +
        "If you allow it, it uses:\n\n" +
        "• The microphone, to hear you when you speak to it.\n\n" +
        "• Your location and the camera, which programs on this phone and " +
        "machines you have authorised can read while InferNode runs, " +
        "including while the phone is locked.\n\n" +
        "• Your texts (SMS), only if you make InferNode your digital assistant " +
        "app: it sends the texts you ask it to and receives incoming texts so it " +
        "can act on them for you.\n\n" +
        "• Phone calls that you ask it to place, answer or end, and whether one is ringing.\n\n" +
        "This data stays on your phone. It goes only to machines you have " +
        "authorised, and to an AI service only when you choose to use one. " +
        "You can change each permission in Settings at any time."

    fun accepted(ctx: Context) =
        ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean(ACCEPTED, false)

    fun showOnce(act: Activity, onAccept: () -> Unit) {
        val prefs = act.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        if (prefs.getBoolean(ACCEPTED, false)) {
            onAccept()
            return
        }
        AlertDialog.Builder(act)
            .setTitle("What InferNode uses")
            .setMessage(TEXT)
            .setCancelable(false)
            .setPositiveButton("Continue") { _, _ ->
                prefs.edit().putBoolean(ACCEPTED, true).apply()
                onAccept()
            }
            .setNegativeButton("Not now", null)
            .show()
    }
}
