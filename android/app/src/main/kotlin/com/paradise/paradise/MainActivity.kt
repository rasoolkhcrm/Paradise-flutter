package com.paradise.paradise

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    companion object {
        /** True while the UI Flutter engine is alive. Read by
         * ParadiseSmsReceiver: when the app is open, the in-app
         * SMS listener owns incoming messages and the receiver
         * does nothing. Defaults to false, so a fresh process
         * (app dead) always counts as "UI dead". */
        @Volatile
        var uiAlive = false
            private set
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        uiAlive = true
        // Wires the native SMS channel (paradise/android/sms) so Dart
        // can read the inbox and listen for incoming bank SMS (R-011).
        ParadiseSmsChannel.register(flutterEngine, this)
        // Wires the background channel (paradise/android/background)
        // so Dart can start the foreground service and show
        // notifications (R-020).
        ParadiseBackgroundChannel.register(flutterEngine, this)
    }

    override fun onDestroy() {
        uiAlive = false
        ParadiseSmsChannel.unregister()
        ParadiseBackgroundChannel.unregister()
        super.onDestroy()
    }
}
