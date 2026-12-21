package com.muhajir.sfet_lehulum

import android.provider.Settings
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// FlutterFragmentActivity (not FlutterActivity) is required so the
// BiometricPrompt shown by local_auth attaches to this activity correctly.
class MainActivity : FlutterFragmentActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Stable per-device install identifier used for device binding.
        // ANDROID_ID is scoped to (device, user, app signing key): it is
        // stable across app updates and resets only on a factory reset.
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "sfet/device"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "androidId" -> {
                    val id = Settings.Secure.getString(
                        contentResolver,
                        Settings.Secure.ANDROID_ID
                    )
                    if (id.isNullOrEmpty()) {
                        result.error("unavailable", "ANDROID_ID is null", null)
                    } else {
                        result.success(id)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }
}
