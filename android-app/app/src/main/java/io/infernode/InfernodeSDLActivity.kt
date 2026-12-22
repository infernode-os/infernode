package io.infernode

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Color
import android.graphics.drawable.ColorDrawable
import android.os.Build
import android.os.Bundle
import android.util.Log
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import org.libsdl.app.SDLActivity
import java.io.File

/**
 * Phase 2b.1 Activity — SDL3-hosted variant for the Lucifer / wm port.
 *
 * Two activities coexist in this APK:
 *
 *   * [InfernodeActivity]    — the Phase 2a interactive shell, an
 *                              ordinary View hierarchy on top of a
 *                              headless emu boot.
 *   * [InfernodeSDLActivity] — *this* class, an SDLActivity subclass
 *                              that hands the screen to SDL3 so emu's
 *                              draw-sdl3 backend can render Lucifer.
 *
 * SDL3 owns the lifecycle of this Activity completely — surface
 * creation, input dispatch, IME, pause/resume. We just point it at
 * the right shared libraries and provide the argv that gets passed
 * to `SDL_main` (defined in jni-emu.c when -DGUI_SDL3 is set).
 *
 * The Inferno asset tree is extracted into `filesDir/inferno-root/`
 * on first launch (same shape as [InfernodeActivity]). emu then
 * boots with `-r` pointing at that directory.
 */
class InfernodeSDLActivity : SDLActivity(), InfernodeAssistantRole.Callback {

    // The Digital assistant app page is open: once InferNode has gone
    // behind it (onStop) and comes back (onResume), ask for the runtime
    // permissions. Settings' activity result is not used: it can arrive
    // at once, cancelled, before the user has even seen the page.
    private var awaitingAssistantSettings = false
    private var leftForAssistantSettings = false

    /**
     * Load order matters: libSDL3 first, then libemu (which declares
     * libSDL3.so as a NEEDED entry and resolves SDL_* symbols against
     * it at load time). PackageManager already has them in
     * jniLibs/arm64-v8a/ thanks to build-android-apk.sh --gui sdl3.
     */
    override fun getLibraries(): Array<String> = arrayOf("SDL3", "emu")

    /**
     * `getMainSharedObject` tells SDL3 which loaded library to look
     * up SDL_main in. Default is "main" → libmain.so; ours is in
     * libemu.so.
     */
    override fun getMainSharedObject(): String = "libemu.so"

    /**
     * Symbol to call as the application entry. Default is "SDL_main";
     * jni-emu.c defines it when -DGUI_SDL3 is on.
     */
    override fun getMainFunction(): String = "SDL_main"

    /**
     * argv passed to SDL_main. Mirrors the canonical macOS/Linux
     * developer-launch shape from CLAUDE.md:
     *
     *   emu -c1 -pheap=... -r$ROOT sh -l /lib/lucifer/boot.sh
     *
     * `sh -l /lib/lucifer/boot.sh` is what actually brings Lucifer up:
     * sh runs as a login shell so /lib/sh/profile fires (sets up /n,
     * mntgen, secstore binds, etc.), then boot.sh executes wm/logon
     * which puts the login screen + window manager on screen.
     *
     * Trying to invoke /dis/wm/wm.dis directly skips both stages and
     * dies with "mount /mnt/wm: '/mnt' file does not exist" — Phase
     * 2b.1's first integration on the A55 showed exactly this.
     *
     * Pool sizes: the macOS launch passes -pheap/-pmain/-pimage=1024m
     * each. Inferno's default pools are stingy and Lucifer + Veltro +
     * an LLM client outgrow them. Match the desktop launch numbers
     * here; the A55 has 8 GB and we're a single foreground app.
     */
    override fun getArguments(): Array<String> {
        val infernoRoot = File(filesDir, "inferno-root")
        val args = mutableListOf(
            "-s",
            // JIT compile mode is ABI-aware. arm64-v8a uses -c1 (the
            // libinterp/comp-arm64.c JIT is the validated, shipped path
            // and is what every phone runs). x86_64 falls back to -c0
            // (interpreter only) because libinterp/comp-amd64.c hasn't
            // been validated against Bionic yet — without the override
            // the APK SIGSEGVs in rungc walking partially-compiled
            // Modlinks on the emulator. Flip x86_64 to -c1 once the
            // amd64 JIT is validated (INFR-67 follow-up).
            jitFlagForRuntime(),
            "-pheap=1024m",
            "-pmain=1024m",
            "-pimage=1024m",
            "-r", infernoRoot.absolutePath,
            "sh",
            // boot-mobile.sh applies mobile-only setup (bigger fonts,
            // future hit-target tuning, swipe-nav hooks) and then
            // sources the regular boot.sh. Keeps desktop boot.sh
            // untouched.
            "-l", "/lib/lucifer/boot-mobile.sh",
        )
        if (DEV_SKIP_LOGON) {
            args += "--no-logon"
        }
        return args.toTypedArray()
    }

    /**
     * Brought back with a file (one shared to InferNode, through the
     * splash): SDL's onCreate hands a launch's file to emu, but this
     * activity is single-instance, so a running one is given it here.
     * Its path reaches /dev/hostopen as a dropped file's does.
     */
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val path = intent.data?.path ?: return
        try {
            SDLActivity.onNativeDropFile(path)
        } catch (e: UnsatisfiedLinkError) {
            Log.w("InfernodeSDL", "no emu yet for $path", e)
        }
    }

    override fun onDestroy() {
        if (isFinishing)
            InfernodeService.stop(this)
        super.onDestroy()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        // The asset tree must exist before SDLActivity.onCreate calls
        // SDL_main (emu's argv references it). InfernodeSplashActivity
        // normally extracts it off the main thread before we get here, so
        // this is a fast no-op safety; it only does real (synchronous) work
        // if the SDL activity was launched directly (harness / am start) on
        // a fresh install.
        AssetExtractor.extractInfernoRootIfNeeded(this)
        // The durable home, outside the emu root: emu gives it to the
        // profile as $emuhome, which makes /usr's overlay in it as on a
        // desktop (docs/PERSISTENCE.md). filesDir survives upgrades and
        // is not backed up (allowBackup="false").
        val home = File(filesDir, "home").apply { mkdirs() }
        android.system.Os.setenv("EMUHOME", home.absolutePath, true)
        writeTimezone()
        InfernodePhoneBridge.attach(this)
        InfernodeLocationBridge.attach(this)
        InfernodeNetBridge.attach(this)
        InfernodeBiometric.attach(this)
        InfernodeSensorBridge.attach(this)
        InfernodeVideoBridge.attach(this)
        InfernodeMediaBridge.attach(this)
        super.onCreate(savedInstanceState)
        // Serving on while the phone is locked: InfernodeService.
        InfernodeService.start(this)

        // Runtime permissions (mic, call, SMS) must be requested *after*
        // super.onCreate() and in a single batched call. Two faults bit
        // us before (crash on fresh install, INFR-211 follow-up):
        //
        //  1. super.onCreate() is where SDLActivity.loadLibraries()
        //     loads libSDL3 / libemu. SDL overrides
        //     onRequestPermissionsResult to call the *native*
        //     nativePermissionResult(). Any permission result delivered
        //     before the native lib is loaded throws UnsatisfiedLinkError
        //     and kills the app.
        //  2. Android serialises permission dialogs. Firing several
        //     requestPermissions() calls back-to-back makes the framework
        //     deliver a *synchronous* cancellation for the 2nd+ request —
        //     which, pre-load, is exactly fault (1). One batched request
        //     means one dialog sequence and one async callback.
        //
        // Dev devices never saw this: their permissions were already
        // granted, so requestPermissions() was never called. A fresh
        // Play Store install hits it on first launch.
        //
        // Texting needs InferNode to be the phone's assistant first
        // (InfernodeAssistantRole): ask for that once, and ask for the
        // permissions when its dialog returns.
        // Google Play's Prominent Disclosure: say what InferNode reads and
        // why, in the app, before any of those permission prompts.
        InfernodeDisclosure.showOnce(this) {
            if (!InfernodeAssistantRole.askOnce(this, REQ_ASSISTANT_ROLE))
                ensureRuntimePermissions()
        }

        // Phase 2b.2 / INFR-115 — keep Lucifer's SDL surface inside the
        // safe rectangle (no overlap with the status bar at top or
        // gesture / nav bar at bottom).
        //
        // Android 15 (targetSdk=35) is edge-to-edge by default and
        // setDecorFitsSystemWindows(true) didn't actually inset the
        // SDLSurface — it kept extending to the screen edges. So we
        // stay edge-to-edge but pad the surface ourselves via
        // SDLActivity.mLayout (the SurfaceView's parent).
        //
        // Background: in edge-to-edge mode the system bars are a
        // transparent overlay. The status bar's white icons need to
        // contrast with whatever's underneath. The activity's default
        // window background is light (Theme.AppCompat.Light), which
        // showed through the top inset as a white bar that hid the
        // status bar icons. Force the window background to black —
        // matches Lucifer's brimstone palette (#080808) and gives the
        // status bar icons a dark backdrop. The Inferno wm draws over
        // it inside the safe rectangle.
        WindowCompat.setDecorFitsSystemWindows(window, false)
        window.setBackgroundDrawable(ColorDrawable(Color.BLACK))

        val layout = mLayout
        if (layout != null) {
            ViewCompat.setOnApplyWindowInsetsListener(layout) { v, insets ->
                // System bars + display cutout: permanent safe-area
                // (status bar, notch, navigation bar).
                val bars = insets.getInsets(
                    WindowInsetsCompat.Type.systemBars()
                            or WindowInsetsCompat.Type.displayCutout()
                )
                // IME (soft keyboard): transient inset that grows when
                // the keyboard opens. Lucifer's text input row lives at
                // the very bottom of the canvas; without this inset the
                // keyboard hides it. iOS handles the same problem in
                // shared draw-sdl3 via SDL_SetTextInputArea (see
                // update_text_input_area, gated TARGET_OS_IOS) — this
                // is the Android counterpart of that fix. Same behaviour
                // visible to the user, mechanism differs because Android
                // soft-keyboard avoidance goes through Insets, not SDL.
                val ime = insets.getInsets(WindowInsetsCompat.Type.ime())
                val bottom = if (ime.bottom > bars.bottom) ime.bottom else bars.bottom
                Log.i(
                    TAG,
                    "applying insets: top=${bars.top} bottom=$bottom " +
                        "left=${bars.left} right=${bars.right} " +
                        "(bars.bottom=${bars.bottom} ime.bottom=${ime.bottom})"
                )
                v.setPadding(bars.left, bars.top, bars.right, bottom)
                WindowInsetsCompat.CONSUMED
            }
        } else {
            Log.w(TAG, "mLayout was null in onCreate; safe-area insets not applied")
        }

        Log.i(TAG, "InfernodeSDLActivity created; SDL_main will boot wm")
    }

    /**
     * Request every runtime permission the app needs in one batched
     * call. Single dialog sequence, single request code — see the long
     * note in [onCreate] for why batching + post-super ordering is
     * load-bearing.
     *
     *   * RECORD_AUDIO — AAudio capture in /dev/audio (returns zeros
     *     without it).
     *   * CALL_PHONE   — INFR-201: InfernodePhoneBridge.dial fires
     *     ACTION_CALL without bouncing through the system dialer.
     *   * SEND_SMS     — INFR-182: InfernodePhoneBridge.sendSms calls
     *     SmsManager.sendTextMessage.
     *   * RECEIVE_SMS / READ_SMS — INFR-182: InfernodeSmsReceiver picks
     *     up SMS_RECEIVED. Same perm group, granted together.
     *   * ACCESS_FINE_LOCATION / ACCESS_COARSE_LOCATION — #o: the
     *     phone's location for gpsfs(4), through InfernodeLocationBridge.
     *     Updates run only while something reads #o/nmea.
     *
     *   * CAMERA — #Λ: a camera as a live stream (video(3)), through
     *     InfernodeVideoBridge. It runs only while something reads it.
     *
     * Android collapses consecutive prompts within a group, so the user
     * sees one dialog per group, not one per permission.
     */
    private fun ensureRuntimePermissions() {
        val sms = if (InfernodeAssistantRole.held(this)) arrayOf(
            Manifest.permission.SEND_SMS,
            Manifest.permission.RECEIVE_SMS,
            Manifest.permission.READ_SMS,
        ) else emptyArray()     // Play: only while InferNode is the assistant
        val wanted = arrayOf(
            Manifest.permission.RECORD_AUDIO,
            Manifest.permission.CALL_PHONE,
            Manifest.permission.ANSWER_PHONE_CALLS,
            Manifest.permission.READ_PHONE_STATE,   // whether a call rings
        ) + sms + arrayOf(
            Manifest.permission.ACCESS_FINE_LOCATION,
            Manifest.permission.ACCESS_COARSE_LOCATION,
            Manifest.permission.CAMERA,
        ) + (if (Build.VERSION.SDK_INT >= 33)
                arrayOf(Manifest.permission.POST_NOTIFICATIONS)    // InfernodeService's notice
            else emptyArray())
        val missing = wanted.filter {
            ContextCompat.checkSelfPermission(this, it) != PackageManager.PERMISSION_GRANTED
        }
        if (missing.isNotEmpty()) {
            ActivityCompat.requestPermissions(
                this,
                missing.toTypedArray(),
                REQ_RUNTIME_PERMS
            )
        }
    }

    // The Digital assistant app page in Settings returns here;
    // the runtime permissions (texting among them, if it was accepted)
    // are asked for only after it, so the two dialogs never overlap.
    @Suppress("DEPRECATION", "OVERRIDE_DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == REQ_ASSISTANT_ROLE) return   // see onResume
        if (requestCode == InfernodeCallScreen.REQ_CALLERID) {
            InfernodeCallScreen.answered(this)
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onStop() {
        super.onStop()
        InfernodeContacts.front(null)
        if (awaitingAssistantSettings) leftForAssistantSettings = true
    }

    /**
     * The phone's time zone for daytime(2), which reads /locale/timezone:
     * the tree's own is Britain's. Its name and offset now, with no
     * daylight-saving table, as the iOS app writes it; again whenever the
     * app comes to the front, for a phone that has travelled.
     */
    private fun writeTimezone() {
        try {
            val tz = java.util.TimeZone.getDefault()
            val now = java.util.Date()
            val off = tz.getOffset(now.time) / 1000
            val name = tz.getDisplayName(tz.inDaylightTime(now),
                java.util.TimeZone.SHORT, java.util.Locale.US)
                .filterNot { it.isWhitespace() }.ifEmpty { "LOCAL" }
            val dir = File(File(filesDir, "inferno-root"), "locale").apply { mkdirs() }
            val part = File(dir, "timezone.new")
            part.writeText("$name $off $name $off\n")
            if (!part.renameTo(File(dir, "timezone")))
                Log.w(TAG, "time zone not written")
        } catch (e: java.io.IOException) {
            Log.w(TAG, "time zone not written: $e")
        }
    }

    override fun onResume() {
        super.onResume()
        InfernodeContacts.front(this)
        writeTimezone()
        if (awaitingAssistantSettings && leftForAssistantSettings) {
            awaitingAssistantSettings = false
            leftForAssistantSettings = false
            ensureRuntimePermissions()
        }
    }

    // Settings > Digital assistant app is being opened.
    override fun assistantSettingsOpened() {
        awaitingAssistantSettings = true
        leftForAssistantSettings = false
    }

    // The assistant offer was declined, or Settings could not be opened.
    override fun assistantOfferDone(requestCode: Int) {
        if (requestCode == REQ_ASSISTANT_ROLE) ensureRuntimePermissions()
    }

    /**
     * Intercept the result for our batched runtime-permission request so
     * it does *not* reach SDLActivity.onRequestPermissionsResult — that
     * override calls the native nativePermissionResult() with the request
     * code, but SDL never issued REQ_RUNTIME_PERMS and treating it as an
     * SDL request is wrong. Our permissions are read via
     * checkSelfPermission at point of use (audio capture, dialing, SMS),
     * not through SDL's callback, so swallowing the result here is safe.
     * SDL's own permission flow uses its own request codes and still
     * forwards to super.
     */
    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        if (requestCode == InfernodeContacts.REQ_CONTACTS) {
            InfernodeContacts.answered()
            return
        }
        if (requestCode == REQ_RUNTIME_PERMS) {
            InfernodeService.refresh(this)
            InfernodeMediaBridge.watchCalls()
            return
        }
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }

    /**
     * Pick the JIT compile-mode flag (-c0 / -c1) based on the running
     * ABI. Returns "-c1" on arm64-v8a (the validated JIT path), "-c0"
     * everywhere else.  Build.SUPPORTED_ABIS[0] is the preferred ABI
     * the loader chose for this process, which is what Android's
     * dynamic loader picked when loading libemu.so out of jniLibs/
     * — so it matches the architecture libemu.so was compiled for.
     */
    private fun jitFlagForRuntime(): String {
        val abi = Build.SUPPORTED_ABIS.firstOrNull() ?: ""
        return if (abi == "arm64-v8a") "-c1" else "-c0"
    }

    companion object {
        private const val TAG = "InfernodeSDL"

        /**
         * Request code for our single batched runtime-permission request.
         * Deliberately high and distinctive so it never collides with the
         * codes SDL issues from its native side; [onRequestPermissionsResult]
         * also intercepts it before it can reach SDL.
         */
        private const val REQ_RUNTIME_PERMS = 1001

        /** The one-time "make InferNode your assistant" dialog. */
        private const val REQ_ASSISTANT_ROLE = 1002

        /**
         * The login screen (wm/logon) runs: it unlocks secstore, puts the
         * user's keys in factotum, and makes the account on first run.
         * Without it there is no factotum, so nothing to hold keys and
         * nobody to ask whether to allow a server (CNSA mode, tls(2)).
         * `--no-logon` (boot-mobile.sh's skiplogon) is for UI iteration
         * on a debug build: set this true by hand there, never shipped.
         */
        private const val DEV_SKIP_LOGON = false
    }
}
