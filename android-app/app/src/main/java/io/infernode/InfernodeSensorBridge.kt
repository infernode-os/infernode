package io.infernode

import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.os.BatteryManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.util.Log

/**
 * The phone's sensors that are not a position, for emu/Android/
 * sensorbridge.c and devsensor (#Θ, sensor(3)): the compass (the
 * rotation vector's azimuth, magnetic; true north is location(3)'s, by
 * the fix), the barometer, the accelerometer with the gyroscope, and
 * the battery.
 *
 * start and stop are called on an Inferno kproc's thread: they post to
 * the main looper and return, as InfernodeLocationBridge does.
 */
object InfernodeSensorBridge {

    private const val TAG = "InfernodeSensorBridge"
    private const val HEADING = 0
    private const val PRESSURE = 1
    private const val MOTION = 2

    @Volatile private var appContext: Context? = null
    private val listeners = arrayOfNulls<SensorEventListener>(3)
    private val main = Handler(Looper.getMainLooper())

    // which sensors the phone has, found once at attach (on the main
    // thread: a kproc's stack is small)
    @Volatile private var has = BooleanArray(3)

    @JvmStatic
    fun attach(ctx: Context) {
        appContext = ctx.applicationContext
        val m = sm()
        has = BooleanArray(3) { s -> m != null && types(s).all { m.getDefaultSensor(it) != null } }
    }

    private fun sm(): SensorManager? =
        appContext?.getSystemService(Context.SENSOR_SERVICE) as? SensorManager

    private fun types(s: Int): IntArray = when (s) {
        HEADING -> intArrayOf(Sensor.TYPE_ROTATION_VECTOR)
        PRESSURE -> intArrayOf(Sensor.TYPE_PRESSURE)
        MOTION -> intArrayOf(Sensor.TYPE_ACCELEROMETER, Sensor.TYPE_GYROSCOPE)
        else -> intArrayOf()
    }

    @JvmStatic
    fun present(s: Int): Boolean = s in 0..2 && has[s]

    @JvmStatic
    fun start(s: Int): Int {
        val m = sm() ?: return -1
        if (!present(s)) return -1
        main.post { begin(m, s) }
        return 0
    }

    @JvmStatic
    fun stop(s: Int) {
        val m = sm() ?: return
        main.post {
            listeners[s]?.let { m.unregisterListener(it) }
            listeners[s] = null
        }
    }

    private fun now(e: SensorEvent): Double =
        // the event's time is the boot clock's; the wall clock less the age
        (System.currentTimeMillis() -
            (android.os.SystemClock.elapsedRealtimeNanos() - e.timestamp) / 1_000_000) / 1000.0

    private fun begin(m: SensorManager, s: Int) {
        if (listeners[s] != null) return
        val rot = FloatArray(9)
        val ori = FloatArray(3)
        val gyro = FloatArray(3)
        // the rates asked of Android are hints: what is sent is thinned
        // to sensor(3)'s, motion 50 a second, a heading on a change of a
        // tenth of a degree (or a second on)
        var lastMotion = 0L
        var lastHeading = -1.0
        var lastHeadingAt = 0L
        val l = object : SensorEventListener {
            override fun onSensorChanged(e: SensorEvent) {
                when (e.sensor.type) {
                    Sensor.TYPE_ROTATION_VECTOR -> {
                        SensorManager.getRotationMatrixFromVector(rot, e.values)
                        SensorManager.getOrientation(rot, ori)
                        val mh = (Math.toDegrees(ori[0].toDouble()) + 360.0) % 360.0
                        // values[4], where given, is the heading's accuracy in radians
                        val acc = if (e.values.size > 4 && e.values[4] >= 0)
                            Math.toDegrees(e.values[4].toDouble()) else -1.0
                        val turned = Math.abs(((mh - lastHeading + 540.0) % 360.0) - 180.0)
                        if (lastHeading < 0 || turned >= 0.1 || e.timestamp - lastHeadingAt >= 1_000_000_000L) {
                            lastHeading = mh
                            lastHeadingAt = e.timestamp
                            nativeHeading(now(e), -1.0, mh, acc)
                        }
                    }
                    Sensor.TYPE_PRESSURE -> nativePressure(now(e), e.values[0].toDouble())
                    Sensor.TYPE_GYROSCOPE -> System.arraycopy(e.values, 0, gyro, 0, 3)
                    Sensor.TYPE_ACCELEROMETER -> if (e.timestamp - lastMotion >= 19_000_000L) {
                        lastMotion = e.timestamp
                        nativeMotion(now(e),
                            e.values[0].toDouble(), e.values[1].toDouble(), e.values[2].toDouble(),
                            gyro[0].toDouble(), gyro[1].toDouble(), gyro[2].toDouble())
                    }
                }
            }
            override fun onAccuracyChanged(sn: Sensor, a: Int) {}
        }
        val rate = when (s) {
            MOTION -> 20_000            // 50 Hz
            PRESSURE -> 1_000_000       // 1 Hz
            else -> SensorManager.SENSOR_DELAY_UI
        }
        for (t in types(s))
            m.getDefaultSensor(t)?.let { m.registerListener(l, it, rate) }
        listeners[s] = l
        Log.i(TAG, "sensor $s started")
    }

    /** "battery=0.83 charging=yes thermal=nominal lowpower=no", or null. */
    @JvmStatic
    fun power(): String? {
        val ctx = appContext ?: return null
        return try {
            val b = ctx.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
            val level = b?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
            val scale = b?.getIntExtra(BatteryManager.EXTRA_SCALE, 100) ?: 100
            val status = b?.getIntExtra(BatteryManager.EXTRA_STATUS, -1) ?: -1
            val charging = status == BatteryManager.BATTERY_STATUS_CHARGING ||
                status == BatteryManager.BATTERY_STATUS_FULL
            val pm = ctx.getSystemService(Context.POWER_SERVICE) as PowerManager
            val thermal = if (Build.VERSION.SDK_INT >= 29) when (pm.currentThermalStatus) {
                PowerManager.THERMAL_STATUS_NONE, PowerManager.THERMAL_STATUS_LIGHT -> "nominal"
                PowerManager.THERMAL_STATUS_MODERATE -> "fair"
                PowerManager.THERMAL_STATUS_SEVERE -> "serious"
                else -> "critical"
            } else "nominal"
            String.format(java.util.Locale.ROOT, "battery=%.2f charging=%s thermal=%s lowpower=%s",
                if (level >= 0 && scale > 0) level.toDouble() / scale else 0.0,
                if (charging) "yes" else "no", thermal,
                if (pm.isPowerSaveMode) "yes" else "no")
        } catch (e: Exception) {
            Log.w(TAG, "power: $e")
            null
        }
    }

    @JvmStatic external fun nativeHeading(t: Double, heading: Double, mheading: Double, acc: Double)
    @JvmStatic external fun nativePressure(t: Double, hpa: Double)
    @JvmStatic external fun nativeMotion(t: Double, ax: Double, ay: Double, az: Double,
                                         gx: Double, gy: Double, gz: Double)
}
