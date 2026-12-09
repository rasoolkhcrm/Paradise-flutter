package com.paradise.paradise

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Wires the native SMS channel (paradise/android/sms) so Dart
        // can read the inbox and listen for incoming bank SMS (R-011).
        ParadiseSmsChannel.register(flutterEngine, this)
        // Wires the background channel (paradise/android/background)
        // so Dart can start the foreground service and show
        // notifications (R-020).
        ParadiseBackgroundChannel.register(flutterEngine, this)
    }

    override fun onDestroy() {
        ParadiseSmsChannel.unregister()
        ParadiseBackgroundChannel.unregister()
        super.onDestroy()
    }
}
