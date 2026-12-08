package io.infernode

import android.app.Activity
import android.content.ContentResolver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.provider.OpenableColumns
import android.util.Log
import android.widget.Toast
import androidx.core.content.IntentCompat
import java.io.File
import java.io.IOException
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * What another app shares to InferNode (Android's share sheet: WhatsApp's
 * Export chat, a PDF, a photo, a piece of text) is kept in the durable
 * home's Shared folder — `$home/Shared` inside InferNode — and InferNode
 * is brought up with the file, which reaches /dev/hostopen and is plumbed
 * (lib/lucifer/boot.sh), as a file dropped on a desktop's window is.
 *
 * Only content: URIs are taken. A file: URI names a path this app reads
 * with its own rights, so another app could have it copy InferNode's own
 * files (keys, secstore) into Shared, where an agent may be given them.
 *
 * What is shared is a stranger's data: it is kept, never run or
 * interpreted here; what an agent may do with it is the name space's
 * business (it reads; it can only propose, docs/MESSAGE-INTEGRATION.md).
 */
class InfernodeShareActivity : Activity() {

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val shared = intent
        val dir = sharedDir(this)
        val activity = this
        Thread {
            val got = try {
                SharedInbox.receive(contentResolver, shared, dir)
            } catch (e: Exception) {
                Log.e(TAG, "share failed", e)
                SharedInbox.Result(emptyList(), listOf(e.message ?: e.toString()))
            }
            activity.runOnUiThread {
                val msg = when {
                    got.saved.isEmpty() && got.refused.isEmpty() -> "Nothing to keep in InferNode"
                    got.saved.isEmpty() -> "Not kept: " + got.refused.first()
                    got.saved.size == 1 -> "Kept in InferNode: Shared/" + got.saved[0].name
                    else -> "Kept ${got.saved.size} files in InferNode's Shared folder"
                }
                Toast.makeText(activity, msg, Toast.LENGTH_LONG).show()
                if (got.saved.isNotEmpty()) {
                    // The splash extracts the tree on a first launch and
                    // passes the file on to the SDL activity, which hands
                    // its path to emu (SDL's drop event, /dev/hostopen).
                    val open = Intent(activity, InfernodeSplashActivity::class.java)
                    open.data = Uri.fromFile(got.saved[0])
                    activity.startActivity(open)
                }
                activity.finish()
            }
        }.start()
    }

    companion object {
        private const val TAG = "InfernodeShare"

        /** The durable home's Shared folder (InfernodeSDLActivity's EMUHOME). */
        fun sharedDir(ctx: Context): File = File(File(ctx.filesDir, "home"), "Shared")
    }
}

/**
 * Keeping what was shared: names made safe and unique, sizes bounded,
 * a file appearing under its name only once it is whole.
 */
object SharedInbox {
    /** The most one shared file may hold. */
    const val MAXBYTES: Long = 64L * 1024 * 1024
    /** The most files one share may bring. */
    const val MAXFILES = 32
    /** The longest name kept, in characters. */
    const val MAXNAME = 120

    data class Result(val saved: List<File>, val refused: List<String>)

    fun receive(cr: ContentResolver, intent: Intent, dir: File): Result {
        val saved = ArrayList<File>()
        val refused = ArrayList<String>()
        if (!dir.isDirectory && !dir.mkdirs())
            return Result(saved, listOf("cannot make $dir"))

        val uris = ArrayList<Uri>()
        when (intent.action) {
            Intent.ACTION_SEND ->
                IntentCompat.getParcelableExtra(intent, Intent.EXTRA_STREAM, Uri::class.java)?.let { uris.add(it) }
            Intent.ACTION_SEND_MULTIPLE ->
                IntentCompat.getParcelableArrayListExtra(intent, Intent.EXTRA_STREAM, Uri::class.java)?.let { uris.addAll(it) }
        }

        if (uris.size > MAXFILES) {
            refused.add("${uris.size} files at once (at most $MAXFILES)")
            uris.subList(MAXFILES, uris.size).clear()
        }
        for (uri in uris) {
            if (uri.scheme != ContentResolver.SCHEME_CONTENT) {
                refused.add("not shared content: ${uri.scheme}")
                continue
            }
            try {
                saved.add(copy(cr, uri, dir))
            } catch (e: IOException) {
                refused.add(e.message ?: e.toString())
            }
        }

        // Text shared as text, not as a file: kept as a .txt of its own.
        if (uris.isEmpty()) {
            val text = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()
            if (text != null && text.isNotEmpty()) {
                val b = text.toByteArray(Charsets.UTF_8)
                if (b.size > MAXBYTES)
                    refused.add("text longer than $MAXBYTES bytes")
                else {
                    val subject = intent.getStringExtra(Intent.EXTRA_SUBJECT)
                    val stamp = SimpleDateFormat("yyyy-MM-dd HHmmss", Locale.ROOT).format(Date())
                    val name = safeName(subject, "Shared text") + " " + stamp + ".txt"
                    saved.add(writeWhole(dir, name) { out -> out.write(b) })
                }
            }
        }
        return Result(saved, refused)
    }

    private fun copy(cr: ContentResolver, uri: Uri, dir: File): File {
        var name: String? = null
        var size = -1L
        cr.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use { c ->
            if (c.moveToFirst()) {
                val ni = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                val si = c.getColumnIndex(OpenableColumns.SIZE)
                if (ni >= 0 && !c.isNull(ni)) name = c.getString(ni)
                if (si >= 0 && !c.isNull(si)) size = c.getLong(si)
            }
        }
        if (size > MAXBYTES)
            throw IOException("${name ?: "a file"} is larger than $MAXBYTES bytes")
        val input = cr.openInputStream(uri) ?: throw IOException("cannot read ${name ?: uri}")
        return input.use { ins ->
            writeWhole(dir, safeName(name, "Shared file")) { out ->
                val buf = ByteArray(64 * 1024)
                var total = 0L
                while (true) {
                    val n = ins.read(buf)
                    if (n < 0) break
                    total += n
                    if (total > MAXBYTES)
                        throw IOException("${name ?: "a file"} is larger than $MAXBYTES bytes")
                    out.write(buf, 0, n)
                }
            }
        }
    }

    /**
     * Write to a hidden name and rename it into place, so nothing reading
     * Shared sees half a file; the name taken is one not already there.
     */
    private fun writeWhole(dir: File, want: String, fill: (java.io.OutputStream) -> Unit): File {
        val part = File.createTempFile(".part-", null, dir)
        try {
            part.outputStream().use(fill)
            return synchronized(this) {
                val dst = unique(dir, want)
                if (!part.renameTo(dst))
                    throw IOException("cannot keep ${dst.name}")
                dst
            }
        } finally {
            part.delete()
        }
    }

    /** name, or "name (2).ext", "name (3).ext" ... — the first not in dir. */
    fun unique(dir: File, name: String): File {
        var f = File(dir, name)
        if (!f.exists()) return f
        val dot = name.lastIndexOf('.')
        val (base, ext) = if (dot > 0) name.substring(0, dot) to name.substring(dot) else name to ""
        var i = 2
        while (true) {
            f = File(dir, "$base ($i)$ext")
            if (!f.exists()) return f
            i++
        }
    }

    /**
     * A name for a file in Shared from what the sender called it: its last
     * component, no control characters or characters Inferno's and the
     * host's file systems treat specially, not hidden, not too long (its
     * extension kept). Whatever is left of nothing is the fallback.
     */
    fun safeName(raw: String?, fallback: String): String {
        var s = raw ?: ""
        s = s.substring(maxOf(s.lastIndexOf('/'), s.lastIndexOf('\\')) + 1)
        val b = StringBuilder()
        for (ch in s) {
            when {
                ch < ' ' || ch == '\u007f' -> b.append(' ')
                ch in "/\\:*?\"<>|#" -> b.append('_')
                else -> b.append(ch)
            }
        }
        s = b.toString().trim().trimStart('.').trim()
        if (s.isEmpty() || s == "." || s == "..")
            s = fallback
        if (s.length > MAXNAME) {
            val dot = s.lastIndexOf('.')
            val ext = if (dot > 0 && s.length - dot <= 10) s.substring(dot) else ""
            s = s.substring(0, MAXNAME - ext.length).trimEnd() + ext
        }
        return s
    }
}
