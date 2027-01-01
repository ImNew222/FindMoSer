package find.mo.serCompany

import android.content.Intent
import android.provider.Settings
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "findmoser/device_id")
            .setMethodCallHandler { call, result ->
                if (call.method != "getAndroidId") {
                    result.notImplemented()
                } else {
                    try {
                        val id = Settings.Secure.getString(
                            contentResolver,
                            Settings.Secure.ANDROID_ID
                        )
                        if (id.isNullOrBlank()) {
                            result.error("UNAVAILABLE", "Android ID is unavailable", null)
                        } else {
                            result.success(id)
                        }
                    } catch (_: Exception) {
                        result.error("UNAVAILABLE", "Unable to read Android ID", null)
                    }
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "findmoser/system_settings")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "openLocationSettings" -> {
                        try {
                            startActivity(Intent(Settings.ACTION_LOCATION_SOURCE_SETTINGS))
                            result.success(true)
                        } catch (_: Exception) {
                            result.error("UNAVAILABLE", "Unable to open location settings", null)
                        }
                    }
                    "openBluetoothSettings" -> {
                        try {
                            startActivity(Intent(Settings.ACTION_BLUETOOTH_SETTINGS))
                            result.success(true)
                        } catch (_: Exception) {
                            result.error("UNAVAILABLE", "Unable to open Bluetooth settings", null)
                        }
                    }
                    "setKeepScreenOn" -> {
                        val enabled = call.argument<Boolean>("enabled") ?: false
                        runOnUiThread {
                            if (enabled) {
                                window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            } else {
                                window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            }
                        }
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
    }
}
