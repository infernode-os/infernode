package io.infernode

import android.app.Activity
import android.content.Context
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import android.os.Build
import android.os.CancellationSignal
import android.os.Handler
import android.os.Looper
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import android.security.keystore.StrongBoxUnavailableException
import android.util.Log
import java.io.File
import java.lang.ref.WeakReference
import java.security.KeyStore
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * The phone's biometric store, behind /phone/bio_status, bio_store and
 * bio_retrieve (devphone(3), bioauth(2)), for emu/Android/phonebridge.c:
 * the Android half of what emu/iOS/phonebridge.m does with the Keychain.
 *
 * A slot's secret is sealed with an AES-256-GCM key of the Android
 * Keystore made for that slot, which:
 *   - needs a strong biometric (class 3) for each use, no device
 *     credential (PIN, pattern) in its place;
 *   - is invalidated when the biometrics enrolled change (a face or
 *     finger added could be a thief's), so the slot is lost with it and
 *     the password is asked for again;
 *   - is in StrongBox where the phone has one, else the TEE;
 *   - never leaves the device.
 * The sealed secret (IV and ciphertext) is in noBackupFilesDir/bio, never
 * backed up.  Sealing and opening each show the system's prompt.
 *
 * Called on an Inferno kproc's thread (attached to the JVM, its stack
 * about 28 KB): the work and the prompt are posted to the main thread
 * and waited for, at most WAIT_S, so a prompt nobody answers cannot hold
 * the caller for ever.
 */
object InfernodeBiometric {

    private const val TAG = "InfernodeBiometric"
    private const val WAIT_S = 120L
    private const val ALIAS = "infernode.bio."

    @Volatile private var activity: WeakReference<Activity>? = null
    @Volatile private var lastError: String = ""
    private val main = Handler(Looper.getMainLooper())

    /** The activity the prompt shows over: the SDL activity's onCreate. */
    @JvmStatic
    fun attach(a: Activity) {
        activity = WeakReference(a)
    }

    /** Why the last store or retrieve failed. */
    @JvmStatic
    fun lastError(): String = lastError

    /** 1 available, 0 hardware but none enrolled (or locked out), -1 none. */
    @JvmStatic
    fun available(): Int {
        val ctx = activity?.get() ?: return -1
        var r = -1
        onMain(10) {
            r = try {
                if (Build.VERSION.SDK_INT >= 30) {
                    val bm = ctx.getSystemService(BiometricManager::class.java)
                    when (bm?.canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_STRONG)) {
                        BiometricManager.BIOMETRIC_SUCCESS -> 1
                        BiometricManager.BIOMETRIC_ERROR_NONE_ENROLLED,
                        BiometricManager.BIOMETRIC_ERROR_HW_UNAVAILABLE -> 0
                        else -> -1
                    }
                } else -1
            } catch (e: Exception) {
                Log.w(TAG, "available: $e")
                -1
            }
        }
        return r
    }

    /** Seal data in slot name; null, or why not. */
    @JvmStatic
    fun store(name: String, data: ByteArray): String? {
        val a = activity?.get() ?: return fail("no activity to show the prompt over")
        val dir = File(a.noBackupFilesDir, "bio")
        var err: String? = "timed out"
        val done = CountDownLatch(1)
        val sig = CancellationSignal()
        main.post {
            try {
                val key = newKey(ALIAS + name)
                val c = Cipher.getInstance("AES/GCM/NoPadding")
                c.init(Cipher.ENCRYPT_MODE, key)
                prompt(a, "Use your fingerprint or face to unlock InferNode",
                    c, sig, { ok ->
                        try {
                            val ct = ok.doFinal(data)
                            dir.mkdirs()
                            val f = File(dir, name)
                            f.writeBytes(byteArrayOf(ok.iv.size.toByte()) + ok.iv + ct)
                            err = null
                        } catch (e: Exception) {
                            err = "seal: $e"
                        }
                        done.countDown()
                    }, { why -> err = why; done.countDown() })
            } catch (e: Exception) {
                err = "keystore: $e"
                done.countDown()
            }
        }
        giveup(done, sig)
        return err?.let { fail(it) }
    }

    /** The secret in slot name, or null (lastError says why). */
    @JvmStatic
    fun retrieve(name: String): ByteArray? {
        val a = activity?.get() ?: run { fail("no activity to show the prompt over"); return null }
        val f = File(File(a.noBackupFilesDir, "bio"), name)
        if (!f.exists()) {
            fail("no such slot")
            return null
        }
        var out: ByteArray? = null
        var err: String? = "timed out"
        val done = CountDownLatch(1)
        val sig = CancellationSignal()
        main.post {
            try {
                val b = f.readBytes()
                val n = b[0].toInt()
                val iv = b.copyOfRange(1, 1 + n)
                val ct = b.copyOfRange(1 + n, b.size)
                val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
                val key = ks.getKey(ALIAS + name, null) as SecretKey?
                    ?: throw IllegalStateException("no key for the slot")
                val c = Cipher.getInstance("AES/GCM/NoPadding")
                try {
                    c.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, iv))
                } catch (e: KeyPermanentlyInvalidatedException) {
                    // the biometrics changed: the slot goes with its key
                    ks.deleteEntry(ALIAS + name)
                    f.delete()
                    err = "biometrics changed since it was stored"
                    done.countDown()
                    return@post
                }
                prompt(a, "Unlock InferNode", c, sig, { ok ->
                    try {
                        out = ok.doFinal(ct)
                        err = null
                    } catch (e: Exception) {
                        err = "open: $e"
                    }
                    done.countDown()
                }, { why -> err = why; done.countDown() })
            } catch (e: Exception) {
                err = "keystore: $e"
                done.countDown()
            }
        }
        giveup(done, sig)
        if (err != null) {
            fail(err!!)
            return null
        }
        return out
    }

    private fun newKey(alias: String): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        if (ks.containsAlias(alias))
            ks.deleteEntry(alias)
        fun spec(strongbox: Boolean): KeyGenParameterSpec {
            val b = KeyGenParameterSpec.Builder(alias,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .setUserAuthenticationRequired(true)
                .setInvalidatedByBiometricEnrollment(true)
            if (Build.VERSION.SDK_INT >= 30)
                b.setUserAuthenticationParameters(0, KeyProperties.AUTH_BIOMETRIC_STRONG)
            else
                @Suppress("DEPRECATION") b.setUserAuthenticationValidityDurationSeconds(-1)
            if (strongbox)
                b.setIsStrongBoxBacked(true)
            return b.build()
        }
        val kg = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        return try {
            kg.init(spec(true))
            kg.generateKey()
        } catch (e: StrongBoxUnavailableException) {
            kg.init(spec(false))
            kg.generateKey()
        }
    }

    private fun prompt(a: Activity, title: String, c: Cipher, sig: CancellationSignal,
                       ok: (Cipher) -> Unit, failed: (String) -> Unit) {
        val exec = a.mainExecutor
        val b = BiometricPrompt.Builder(a)
            .setTitle(title)
            .setNegativeButton("Use password", exec) { _, _ -> failed("declined") }
        if (Build.VERSION.SDK_INT >= 30)
            b.setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_STRONG)
        b.build().authenticate(BiometricPrompt.CryptoObject(c), sig, exec,
            object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(r: BiometricPrompt.AuthenticationResult) {
                    val rc = r.cryptoObject?.cipher
                    if (rc == null) failed("no cipher") else ok(rc)
                }
                override fun onAuthenticationError(code: Int, msg: CharSequence) {
                    failed("$msg ($code)")
                }
                // onAuthenticationFailed: one try that did not match; the
                // prompt stays up for another
            })
    }

    /*
     * Wait for the prompt's answer; past WAIT_S the prompt is taken down
     * (cancelled), so an answer given after the wait gave up is not one
     * nothing hears: it stayed on the screen, and a face accepted then
     * unlocked nothing.
     */
    private fun giveup(done: CountDownLatch, sig: CancellationSignal) {
        if (!done.await(WAIT_S, TimeUnit.SECONDS))
            main.post { sig.cancel() }
    }

    private fun onMain(waitS: Long, f: () -> Unit) {
        val done = CountDownLatch(1)
        main.post {
            try { f() } finally { done.countDown() }
        }
        done.await(waitS, TimeUnit.SECONDS)
    }

    private fun fail(why: String): String {
        lastError = why
        Log.w(TAG, why)
        return why
    }
}
