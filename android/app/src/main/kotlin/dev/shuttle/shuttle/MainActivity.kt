package dev.shuttle.shuttle

import android.content.Context
import android.net.wifi.WifiManager
import android.os.Build
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var multicastLock: WifiManager.MulticastLock? = null

    private fun usableDeviceName(value: String?): String? {
        val name = value?.trim().orEmpty()
        if (name.isEmpty()) return null
        val lower = name.lowercase()
        if (lower == "localhost" || lower == "localhost.localdomain" ||
            lower == "127.0.0.1" || lower == "::1"
        ) {
            return null
        }
        return name
    }

    private fun resolveDeviceName(): String {
        // Prefer the user-visible Android device name, then manufacturer/model.
        val configured = try {
            usableDeviceName(
                Settings.Global.getString(contentResolver, Settings.Global.DEVICE_NAME)
            )
        } catch (_: Throwable) {
            null
        }
        val model = usableDeviceName(Build.MODEL)
        val manufacturer = usableDeviceName(Build.MANUFACTURER)
        val combined = when {
            model != null && manufacturer != null &&
                !model.lowercase().startsWith(manufacturer.lowercase()) ->
                "$manufacturer $model"
            model != null -> model
            else -> null
        }
        return configured ?: combined ?: model ?: "Shuttle Device"
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "dev.shuttle.shuttle/device",
        ).setMethodCallHandler { call, result ->
            if (call.method == "deviceName") {
                result.success(resolveDeviceName())
            } else {
                result.notImplemented()
            }
        }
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
