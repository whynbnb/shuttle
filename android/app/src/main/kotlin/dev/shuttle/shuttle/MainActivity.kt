package dev.shuttle.shuttle

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import android.provider.Settings
import android.view.DragEvent
import android.view.ViewGroup
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    private var multicastLock: WifiManager.MulticastLock? = null
    private var dropChannel: MethodChannel? = null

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
        dropChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "dev.shuttle.shuttle/drop",
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                if (call.method == "discard") {
                    val args = call.arguments as? Map<*, *>
                    val paths = (args?.get("paths") as? List<*>)
                        ?.filterIsInstance<String>()
                        ?: emptyList()
                    result.success(discardDroppedCopies(paths))
                } else {
                    result.notImplemented()
                }
            }
        }
        cleanupDropCache()
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "dev.shuttle.shuttle/background",
        ).setMethodCallHandler { call, result ->
            if (call.method != "setActive") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val active = call.argument<Boolean>("active") ?: false
            val text = call.argument<String>("text").orEmpty()
            try {
                if (active) {
                    requestNotificationPermissionIfNeeded()
                    ShuttleForegroundService.start(
                        applicationContext,
                        text.ifBlank { "Transferring files / 正在传输" },
                    )
                } else {
                    ShuttleForegroundService.stop(applicationContext)
                }
                result.success(null)
            } catch (t: Throwable) {
                // Some Android versions restrict starting a foreground service
                // from the background; the transfer still runs while visible.
                result.error("background_service", t.message, null)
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

    override fun onPostResume() {
        super.onPostResume()
        // Take over drag handling from desktop_drop so content:// URIs can be
        // copied into our cache while the drag permission is still granted.
        val content = findViewById<ViewGroup>(android.R.id.content) ?: return
        content.setOnDragListener { _, event -> handleDragEvent(event) }
    }

    private fun handleDragEvent(event: DragEvent): Boolean {
        val channel = dropChannel ?: return false
        when (event.action) {
            DragEvent.ACTION_DRAG_STARTED -> return event.clipDescription != null
            DragEvent.ACTION_DRAG_ENTERED -> {
                channel.invokeMethod("entered", null)
                return true
            }
            DragEvent.ACTION_DRAG_LOCATION -> return true
            DragEvent.ACTION_DRAG_EXITED -> {
                channel.invokeMethod("exited", null)
                return true
            }
            DragEvent.ACTION_DROP -> {
                channel.invokeMethod("exited", null)
                handleAndroidDrop(event)
                return true
            }
            DragEvent.ACTION_DRAG_ENDED -> return true
        }
        return true
    }

    private fun handleAndroidDrop(event: DragEvent) {
        val channel = dropChannel ?: return
        val clip = event.clipData ?: return
        val uris = mutableListOf<Uri>()
        for (i in 0 until clip.itemCount) {
            val item = clip.getItemAt(i)
            val uri = item.uri ?: item.intent?.data
            if (uri != null) uris.add(uri)
        }
        if (uris.isEmpty()) return
        val permission = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            try {
                requestDragAndDropPermissions(event)
            } catch (_: Throwable) {
                null
            }
        } else {
            null
        }
        Thread {
            val paths = mutableListOf<String>()
            try {
                for ((index, uri) in uris.withIndex()) {
                    val copied = copyDroppedUri(uri, index)
                    if (copied != null) paths.add(copied)
                }
            } finally {
                Handler(Looper.getMainLooper()).post {
                    try {
                        permission?.release()
                    } catch (_: Throwable) {
                    }
                    try {
                        channel.invokeMethod("dropped", mapOf("paths" to paths))
                    } catch (_: Throwable) {
                    }
                }
            }
        }.start()
    }

    private fun copyDroppedUri(uri: Uri, index: Int): String? {
        return try {
            if (uri.scheme == "file") {
                val path = uri.path ?: return null
                return if (File(path).exists()) path else null
            }
            var displayName = "dropped-file"
            try {
                contentResolver.query(
                    uri,
                    arrayOf(OpenableColumns.DISPLAY_NAME),
                    null,
                    null,
                    null,
                )?.use { cursor ->
                    if (cursor.moveToFirst()) {
                        val col = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                        if (col >= 0) {
                            val value = cursor.getString(col)
                            if (!value.isNullOrBlank()) displayName = value
                        }
                    }
                }
            } catch (_: Throwable) {
            }
            displayName = displayName
                .substringAfterLast('/')
                .substringAfterLast('\\')
                .replace(Regex("[\\u0000-\\u001f]"), "_")
            if (displayName.isBlank() || displayName == "." || displayName == "..") {
                displayName = "dropped-file"
            }
            if (displayName.length > 180) {
                displayName = displayName.takeLast(180)
            }
            val dir = File(cacheDir, "shuttle_drop")
            if (!dir.exists()) dir.mkdirs()
            val target = File(dir, "${System.nanoTime()}_${index}_$displayName")
            val input = contentResolver.openInputStream(uri) ?: return null
            input.use { ins ->
                target.outputStream().use { out ->
                    ins.copyTo(out, 64 * 1024)
                }
            }
            target.absolutePath
        } catch (_: Throwable) {
            null
        }
    }

    private fun discardDroppedCopies(paths: List<String>): Int {
        return try {
            val root = File(cacheDir, "shuttle_drop").canonicalFile
            var removed = 0
            for (path in paths) {
                try {
                    val file = File(path).canonicalFile
                    if (file.path.startsWith(root.path + File.separator) &&
                        file.exists() &&
                        file.deleteRecursively()
                    ) {
                        removed++
                    }
                } catch (_: Throwable) {
                }
            }
            removed
        } catch (_: Throwable) {
            0
        }
    }

    private fun cleanupDropCache() {
        try {
            File(cacheDir, "shuttle_drop").listFiles()?.forEach {
                it.deleteRecursively()
            }
        } catch (_: Throwable) {
        }
    }

    private fun requestNotificationPermissionIfNeeded() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        try {
            if (checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) !=
                PackageManager.PERMISSION_GRANTED
            ) {
                requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 1001)
            }
        } catch (_: Throwable) {
            // Notification permission is optional for the transfer itself.
        }
    }

    override fun onDestroy() {
        try {
            multicastLock?.let { if (it.isHeld) it.release() }
        } catch (_: Throwable) {
        }
        multicastLock = null
        dropChannel?.setMethodCallHandler(null)
        dropChannel = null
        super.onDestroy()
    }
}
