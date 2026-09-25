package dev.shuttle.shuttle

import android.content.Context
import android.net.wifi.WifiManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    private var multicastLock: WifiManager.MulticastLock? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Android drops multicast/broadcast packets unless a MulticastLock is
        // held. Shuttle's discovery relies on them, so acquire one for the app's
        // lifetime.
        try {
            val wifi =
                applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
            multicastLock = wifi.createMulticastLock("shuttle_multicast").apply {
                setReferenceCounted(true)
                acquire()
            }
        } catch (_: Throwable) {
            // WiFi may be unavailable; discovery still works over TCP/unicast.
        }
    }

    override fun onDestroy() {
        try {
            multicastLock?.let { if (it.isHeld) it.release() }
        } catch (_: Throwable) {
        }
        multicastLock = null
        super.onDestroy()
    }
}
