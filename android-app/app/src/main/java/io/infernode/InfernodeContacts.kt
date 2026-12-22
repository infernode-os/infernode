package io.infernode

import android.Manifest
import android.app.Activity
import android.app.AlertDialog
import android.content.Context
import android.content.pm.PackageManager
import android.provider.ContactsContract.CommonDataKinds.Phone
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import java.lang.ref.WeakReference

/**
 * The phone's address book for /phone/contacts (emu/Android/phonebridge.c):
 * a line "name TAB kind TAB number" for each number, as on iOS, and lines
 * beginning "#" that say why there is nothing or not everything.
 *
 * The permission is asked for when the file is first read, not at the
 * start: what it is for is said first (Google Play's Prominent
 * Disclosure), once in a run of the app.
 */
object InfernodeContacts {
    const val REQ_CONTACTS = 1003
    @Volatile internal var front = WeakReference<Activity>(null)
        private set
    private var asked = false
    @Volatile private var asking = false

    /** The activity in front, or null when none is. */
    fun front(a: Activity?) { front = WeakReference(a) }

    fun list(ctx: Context, room: Int): String {
        if (ContextCompat.checkSelfPermission(ctx, Manifest.permission.READ_CONTACTS)
            != PackageManager.PERMISSION_GRANTED)
            return if (askLeave())
                "# contacts: permission not given yet; the phone is asking the user now, try again once they have answered\n"
            else
                "# contacts: permission denied; the user can allow it in Android's Settings, Apps, InferNode, Permissions, Contacts\n"
        val out = StringBuilder()
        val seen = HashSet<String>()    // one person in two accounts
        var used = 0
        var left = 0
        ctx.contentResolver.query(Phone.CONTENT_URI,
            arrayOf(Phone.DISPLAY_NAME, Phone.TYPE, Phone.LABEL, Phone.NUMBER),
            null, null, Phone.DISPLAY_NAME + " COLLATE LOCALIZED ASC")?.use { c ->
            while (c.moveToNext()) {
                val number = word(c.getString(3))
                if (number == "") continue
                val name = word(c.getString(0)).trimStart('#', ' ').ifEmpty { "(no name)" }
                if (!seen.add(name + "\t" + number.filter { it.isDigit() || it == '+' || it == '*' || it == '#' })) continue
                val line = "$name\t${kind(c.getInt(1), c.getString(2))}\t$number\n"
                val n = line.toByteArray().size
                if (left > 0 || used + n > room - 100) { left++; continue }
                out.append(line)
                used += n
            }
        }
        if (left > 0) out.append("# contacts: $left more numbers did not fit\n")
        return out.toString()
    }

    // a field of a line: no tab or newline of its own
    private fun word(s: String?) = (s ?: "").map { if (it.isISOControl()) ' ' else it }.joinToString("").trim()

    private fun kind(type: Int, label: String?) = when (type) {
        Phone.TYPE_MOBILE, Phone.TYPE_WORK_MOBILE -> "mobile"
        Phone.TYPE_HOME -> "home"
        Phone.TYPE_WORK, Phone.TYPE_COMPANY_MAIN -> "work"
        Phone.TYPE_MAIN -> "main"
        Phone.TYPE_CUSTOM -> word(label).lowercase().ifEmpty { "other" }
        else -> "other"
    }

    /** The user has answered Android's question. */
    fun answered() { asking = false }

    /**
     * Whether the user is being asked: once in a run, with the app in
     * front, and not over the first run's own disclosure.
     */
    @Synchronized private fun askLeave(): Boolean {
        if (asking) return true
        val act = front.get() ?: return false
        if (asked || !InfernodeDisclosure.accepted(act)) return false
        asked = true
        asking = true
        act.runOnUiThread {
            if (act.isFinishing) { asking = false; return@runOnUiThread }
            AlertDialog.Builder(act)
                .setTitle("Your contacts")
                .setMessage("InferNode can look up a name in this phone's contacts, " +
                    "so that you can say \"call Sarah\". It reads their names and " +
                    "phone numbers when you or a program you run looks someone up. " +
                    "They stay on your phone, but for those that match a name you " +
                    "ask about, which go to the AI service you have chosen, and " +
                    "machines you have authorised, which can read them all.")
                .setPositiveButton("Continue") { _, _ ->
                    ActivityCompat.requestPermissions(act, arrayOf(Manifest.permission.READ_CONTACTS), REQ_CONTACTS)
                }
                .setNegativeButton("Not now") { _, _ -> asking = false }
                .setOnCancelListener { asking = false }
                .show()
        }
        return true
    }
}
