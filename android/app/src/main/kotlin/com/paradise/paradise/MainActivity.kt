package com.paradise.paradise

import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.view.WindowManager
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine

// FlutterFragmentActivity (not FlutterActivity): local_auth shows
// the system biometric prompt from a fragment, so the activity
// must be a FragmentActivity (R-252, fingerprint unlock).
class MainActivity : FlutterFragmentActivity() {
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

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        applyStoredFlagSecure()
        // A tap on the persistent notification (or a transaction
        // alert) launches the app with the Bank SMS review target
        // (R-244): stash it where Dart reads it once the engine
        // is up, so the review page opens instead of the home tab.
        ParadiseBackgroundChannel.setLaunchTarget(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        ParadiseBackgroundChannel.setLaunchTarget(intent)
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
        // Wires the crypto channel (paradise/android/crypto) so
        // the PIN unlock derives its 600,000-iteration PBKDF2
        // hash with the platform crypto instead of pure Dart
        // (R-343).
        ParadiseCryptoChannel.register(flutterEngine)
    }

    /** Screenshot blocking (R-339): applies the owner's stored
     * opt-in choice (default OFF) before the Flutter UI draws,
     * so the first frame and the Recents card are already
     * protected. Dart writes the choice through
     * shared_preferences, whose Android file is
     * FlutterSharedPreferences with a `flutter.` key prefix;
     * the key must stay in sync with screenshotBlockKey in
     * lib/ui/screen_security_store.dart. Toggling later goes
     * through ParadiseBackgroundChannel.setFlagSecure. */
    private fun applyStoredFlagSecure() {
        try {
            val enabled = getSharedPreferences(
                "FlutterSharedPreferences",
                Context.MODE_PRIVATE
            ).getBoolean("flutter.screenshot_block_enabled", false)
            if (enabled) {
                window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
            }
        } catch (_: Exception) {
            // Best-effort: Dart applies the stored choice at
            // startup through the channel as well.
        }
    }

    override fun onDestroy() {
        uiAlive = false
        ParadiseSmsChannel.unregister()
        ParadiseBackgroundChannel.unregister()
        ParadiseCryptoChannel.unregister()
        super.onDestroy()
    }
}
