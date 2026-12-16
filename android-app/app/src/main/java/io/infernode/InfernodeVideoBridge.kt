package io.infernode

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.ImageFormat
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CaptureRequest
import android.media.ImageReader
import android.os.Handler
import android.os.HandlerThread
import android.util.Log
import android.util.Range
import androidx.core.content.ContextCompat

/**
 * A camera for emu/Android/videobridge.c and devvideo (#Λ, video(3)):
 * Camera2, a YUV_420_888 ImageReader at the supported size nearest the
 * one asked, each image copied into packed I420 and given to the
 * device.  Everything runs on a handler thread of its own; start and
 * stop, called on an Inferno kproc's thread, post there and return.
 */
object InfernodeVideoBridge {

    private const val TAG = "InfernodeVideoBridge"

    @Volatile private var appContext: Context? = null
    private var thread: HandlerThread? = null
    private var handler: Handler? = null
    private var device: CameraDevice? = null
    private var session: CameraCaptureSession? = null
    private var reader: ImageReader? = null
    private var i420 = ByteArray(0)

    @JvmStatic
    fun attach(ctx: Context) {
        appContext = ctx.applicationContext
    }

    private fun cameraFor(cm: CameraManager, front: Boolean): String? =
        cm.cameraIdList.firstOrNull {
            val f = cm.getCameraCharacteristics(it).get(CameraCharacteristics.LENS_FACING)
            f == (if (front) CameraCharacteristics.LENS_FACING_FRONT else CameraCharacteristics.LENS_FACING_BACK)
        }

    /**
     * The size the camera will give, as w shl 16 or h, or -1 (no camera,
     * no permission); the stream begins on the camera's thread.
     */
    @JvmStatic
    fun start(front: Boolean, w: Int, h: Int, fps: Int): Int {
        val ctx = appContext ?: return -1
        if (ContextCompat.checkSelfPermission(ctx, Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED)
            return -2
        if (thread == null) {
            thread = HandlerThread("InfernodeVideo").also { it.start() }
            handler = Handler(thread!!.looper)
        }
        // the camera's characteristics are a binder call: made on the
        // camera's thread, not the kproc's small stack, and waited for
        var result = -1
        val done = java.util.concurrent.CountDownLatch(1)
        handler!!.post {
            try {
                val cm = ctx.getSystemService(Context.CAMERA_SERVICE) as? CameraManager
                val id = cm?.let { cameraFor(it, front) }
                if (cm != null && id != null) {
                    val ch = cm.getCameraCharacteristics(id)
                    val size = ch.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)
                        ?.getOutputSizes(ImageFormat.YUV_420_888)
                        ?.filter { it.width % 2 == 0 && it.height % 2 == 0 }
                        ?.minByOrNull { Math.abs(it.width - w) + Math.abs(it.height - h) }
                    val range = ch.get(CameraCharacteristics.CONTROL_AE_AVAILABLE_TARGET_FPS_RANGES)
                        ?.minByOrNull { Math.abs(it.upper - fps) + (it.upper - it.lower) }
                    if (size != null) {
                        result = (size.width shl 16) or size.height
                        open(cm, id, size.width, size.height, range)
                    }
                }
            } catch (e: Exception) {
                Log.w(TAG, "start: $e")
            } finally {
                done.countDown()
            }
        }
        done.await(5, java.util.concurrent.TimeUnit.SECONDS)
        return result
    }

    @JvmStatic
    fun stop() {
        handler?.post { close() }
    }

    private fun close() {
        try { session?.close() } catch (e: Exception) {}
        try { device?.close() } catch (e: Exception) {}
        try { reader?.close() } catch (e: Exception) {}
        session = null
        device = null
        reader = null
    }

    @SuppressLint("MissingPermission")  // checked in start
    private fun open(cm: CameraManager, id: String, w: Int, h: Int, range: Range<Int>?) {
        close()
        val r = ImageReader.newInstance(w, h, ImageFormat.YUV_420_888, 3)
        reader = r
        r.setOnImageAvailableListener({ ir ->
            val img = ir.acquireLatestImage() ?: return@setOnImageAvailableListener
            try {
                val n = w * h + 2 * (w / 2) * (h / 2)
                if (i420.size != n) i420 = ByteArray(n)
                // Y, then U, then V, whatever the planes' strides
                var o = 0
                for ((p, pw, ph) in listOf(Triple(0, w, h), Triple(1, w / 2, h / 2), Triple(2, w / 2, h / 2))) {
                    val pl = img.planes[p]
                    val buf = pl.buffer
                    val rs = pl.rowStride
                    val ps = pl.pixelStride
                    for (y in 0 until ph) {
                        val base = y * rs
                        if (ps == 1) {
                            buf.position(base)
                            buf.get(i420, o, pw)
                            o += pw
                        } else {
                            for (x in 0 until pw) i420[o++] = buf.get(base + x * ps)
                        }
                    }
                }
                nativeFrame(i420, w, h)
            } catch (e: Exception) {
                Log.w(TAG, "frame: $e")
            } finally {
                img.close()
            }
        }, handler)
        cm.openCamera(id, object : CameraDevice.StateCallback() {
            override fun onOpened(d: CameraDevice) {
                device = d
                @Suppress("DEPRECATION")
                d.createCaptureSession(listOf(r.surface), object : CameraCaptureSession.StateCallback() {
                    override fun onConfigured(s: CameraCaptureSession) {
                        session = s
                        val req = d.createCaptureRequest(CameraDevice.TEMPLATE_RECORD)
                        req.addTarget(r.surface)
                        range?.let { req.set(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE, it) }
                        s.setRepeatingRequest(req.build(), null, handler)
                        Log.i(TAG, "camera $id streaming ${w}x$h")
                    }
                    override fun onConfigureFailed(s: CameraCaptureSession) {
                        Log.w(TAG, "camera $id: session not configured")
                    }
                }, handler)
            }
            override fun onDisconnected(d: CameraDevice) { d.close(); device = null }
            override fun onError(d: CameraDevice, e: Int) {
                Log.w(TAG, "camera $id: error $e")
                d.close()
                device = null
            }
        }, handler)
    }

    @JvmStatic external fun nativeFrame(i420: ByteArray, w: Int, h: Int)
}
