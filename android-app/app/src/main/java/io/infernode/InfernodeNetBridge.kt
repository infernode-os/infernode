package io.infernode

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Handler
import android.os.Looper
import android.util.Log

/**
 * The phone's cellular data as a network of its own for `#I1`
 * (emu/port/devip.c), through emu/Android/netbridge.c: a socket made
 * there is bound to it, so a conversation of `#I1` leaves by the
 * carrier while Wi-Fi is up and `#I0` (the system's default) uses it.
 *
 * [start] asks the system for a cellular network that reaches the
 * internet, once, when the first socket of `#I1` wants one; it is
 * called on an Inferno kproc's thread, so it only posts to the main
 * looper and returns. The network's handle (for android_setsocknetwork)
 * comes back through [nativeNetwork] when the system has it up, and 0
 * when it is lost. The request is kept from then on, so the cellular
 * radio stays up for the app while it runs, as it does for any app that
 * asked; with no SIM or no data plan the request is never answered and
 * `#I1`'s sockets say so.
 */
object InfernodeNetBridge {
    private const val TAG = "InfernodeNetBridge"

    @Volatile
    private var appContext: Context? = null
    @Volatile
    private var requested = false

    @JvmStatic
    fun attach(ctx: Context) {
        appContext = ctx.applicationContext
    }

    /** 0 once the cellular network is asked for (asynchronously), -1 with no service. */
    @JvmStatic
    fun start(): Int {
        val ctx = appContext ?: return -1
        val cm = ctx.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return -1
        if (requested)
            return 0
        requested = true
        Handler(Looper.getMainLooper()).post {
            val req = NetworkRequest.Builder()
                .addTransportType(NetworkCapabilities.TRANSPORT_CELLULAR)
                .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                .build()
            try {
                cm.requestNetwork(req, object : ConnectivityManager.NetworkCallback() {
                    override fun onAvailable(network: Network) {
                        Log.i(TAG, "cellular network up")
                        nativeNetwork(network.networkHandle)
                    }
                    override fun onLost(network: Network) {
                        Log.i(TAG, "cellular network lost")
                        nativeNetwork(0)
                    }
                })
            } catch (e: SecurityException) {
                Log.w(TAG, "cellular network refused: ${e.message}")
                requested = false
            }
        }
        return 0
    }

    @JvmStatic
    external fun nativeNetwork(handle: Long)
}
