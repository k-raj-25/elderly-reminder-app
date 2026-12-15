package com.dawaireminder.app

import android.app.NotificationManager
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Android 14+ lets users (and Play) revoke full-screen alarms; the
        // alarm plugin has no API for it, so check and open the setting here.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dawai/fullscreen")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "canUse" -> result.success(
                        Build.VERSION.SDK_INT < 34 ||
                            getSystemService(NotificationManager::class.java).canUseFullScreenIntent()
                    )
                    "openSettings" -> {
                        if (Build.VERSION.SDK_INT >= 34) {
                            startActivity(Intent(Settings.ACTION_MANAGE_APP_USE_FULL_SCREEN_INTENT,
                                Uri.parse("package:$packageName")))
                        }
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }
}
