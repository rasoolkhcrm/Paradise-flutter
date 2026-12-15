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
        /** True only while the UI engine's live SMS listener is
         * actually registered (audit F-04). Read by
         * ParadiseSmsReceiver: only then does the in-app listener
         * own incoming messages and the receiver do nothing.
         * The activity merely existing (app open but locked, or
         * the listener registration failed) no longer counts —
         * that claim used to silence BOTH paths while monitoring
         * was dead. Defaults to false in a fresh process. */
        val uiAlive: Boolean
            get() = ParadiseSmsChannel.isUiListening()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        requestHighestRefreshRate()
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
        // Wires the native SMS channel (paradise/android/sms) so Dart
        // can read the inbox and listen for incoming bank SMS
        // (R-011), registered under the UI owner so the background
        // engine can never unregister it (audit F-04).
        ParadiseSmsChannel.register(
            flutterEngine,
            this,
            SmsEngineOwner.UI
        )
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
    /** No FPS cap (R-365): ask the window for the panel's
     * highest-refresh display mode so Flutter follows the full
     * 90/120 Hz rate where the device offers it instead of an
     * OEM-default 60 Hz mode. Best-effort; any failure keeps
     * the system default. */
    private fun requestHighestRefreshRate() {
        try {
            val display = if (android.os.Build.VERSION.SDK_INT >= 30) {
                display
            } else {
                @Suppress("DEPRECATION")
                windowManager.defaultDisplay
            }
            val modes = display?.supportedModes ?: return
            val best = modes.maxByOrNull { it.refreshRate } ?: return
            val params = window.attributes
            params.preferredDisplayModeId = best.modeId
            window.attributes = params
        } catch (_: Exception) {
            // Best-effort only.
        }
    }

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
        // Only the UI owner's registration goes away; a running
        // background engine keeps its own channel (audit F-04).
        ParadiseSmsChannel.unregister(SmsEngineOwner.UI)
        ParadiseBackgroundChannel.unregister()
        ParadiseCryptoChannel.unregister()
        super.onDestroy()
    }
}
