package com.example.parking

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.pm.PackageManager
import android.net.wifi.WifiManager
import android.os.Build
import android.provider.Settings
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Reads this POS's own Wi-Fi state for the app's network recorder, so an offline checkout
 * can be explained afterwards (Wi-Fi off, which box, signal, address).
 *
 * Kept apart from MainActivity on purpose: the printer, scanner and NFC code there is not
 * touched beyond the two calls that hook this in, and anything that goes wrong here is
 * caught and answered as an "error" field instead of reaching the rest of the app.
 */
object NetworkProbe {
    private const val CHANNEL = "com.example.test/network"
    private const val LOCATION_REQUEST = 4711

    fun register(activity: Activity, engine: FlutterEngine) {
        MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "snapshot" -> result.success(snapshot(activity.applicationContext))
                "device" -> result.success(device(activity))
                else -> result.notImplemented()
            }
        }
    }

    /** Android shows the Wi-Fi name and box (BSSID) only to apps with location permission. */
    fun askLocationOnce(activity: Activity) {
        try {
            if (activity.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) != PackageManager.PERMISSION_GRANTED) {
                activity.requestPermissions(
                    arrayOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION),
                    LOCATION_REQUEST,
                )
            }
        } catch (e: Exception) {
            // Never stop the app from starting over this
        }
    }

    private fun snapshot(context: Context): Map<String, Any?> = try {
        val wifi = context.getSystemService(Context.WIFI_SERVICE) as WifiManager
        @Suppress("DEPRECATION")
        val info = wifi.connectionInfo
        val ip = info?.ipAddress ?: 0
        mapOf(
            "wifi_enabled" to wifi.isWifiEnabled,
            "ssid" to (info?.ssid ?: ""),
            "bssid" to (info?.bssid ?: ""),
            "rssi" to info?.rssi,
            "link_mbps" to info?.linkSpeed,
            "freq" to info?.frequency,
            "supplicant" to (info?.supplicantState?.name ?: ""),
            "ip" to if (ip == 0) "" else "${ip and 0xff}.${ip shr 8 and 0xff}.${ip shr 16 and 0xff}.${ip shr 24 and 0xff}",
        )
    } catch (e: Exception) {
        mapOf("error" to e.toString())
    }

    private fun device(activity: Activity): Map<String, Any?> {
        val androidId = try {
            Settings.Secure.getString(activity.contentResolver, Settings.Secure.ANDROID_ID)
        } catch (e: Exception) {
            null
        }
        val serial = try {
            val props = Class.forName("android.os.SystemProperties")
            props.getMethod("get", String::class.java).invoke(null, "ro.serialno") as String
        } catch (e: Exception) {
            ""
        }
        val id = if (serial.isNotBlank() && serial != "unknown") serial else (androidId ?: "unknown")
        return mapOf("device_id" to id, "android_id" to androidId, "model" to Build.MODEL)
    }
}
