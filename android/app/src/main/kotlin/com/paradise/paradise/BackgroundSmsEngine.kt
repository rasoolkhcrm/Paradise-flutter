// Background SMS engine — Android side (old R-020, D-021).
//
// Runs the `smsBackgroundMain` Dart entry point in a background
// Flutter engine when a bank SMS arrives while the UI engine is
// dead, so the message is applied without opening the app. The
// engine reads the inbox through the native SMS channel and
// applies every message to the ledger, exactly like the in-app
// re-scan — a message is never lost and never applied twice (the
// ledger dedupes by SMS hash).
//
// Lifecycle: [start] runs on the main thread, registers the
// plugins (SharedPreferences and friends) and the SMS channel on
// the background engine, then executes the entry point. Dart
// reports done through the `paradise/android/background` channel
// (`backgroundSmsDone`); a 60-second watchdog destroys the engine
// when Dart never reports, so a stuck engine can never linger.
// At most one background engine runs at a time.
//
// The SMS channel is a process-wide singleton
// (ParadiseSmsChannel): the background engine is only ever
// started when the UI engine is dead (ParadiseSmsReceiver checks
// MainActivity.uiAlive first), so the two engines never share
// the channel. [stop] unregisters it again.

package com.paradise.paradise

import android.content.Context
import android.os.Handler
import android.os.Looper
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugins.GeneratedPluginRegistrant

/** Runs one background Flutter engine for SMS application. */
object BackgroundSmsEngine {

    private const val CHANNEL_NAME = "paradise/android/background"

    /** Watchdog: a background run that never reports done is
     * destroyed after this long. Applying the inbox takes seconds;
     * 60 seconds leaves ample room on a slow device. */
    private const val DONE_TIMEOUT_MS = 60_000L

    private val mainHandler = Handler(Looper.getMainLooper())

    @Volatile
    var isRunning = false
        private set

    private var engine: FlutterEngine? = null
    private var watchdog: Runnable? = null

    /** Starts the background engine on the main thread. No-op when
     * one is already running. Never throws. */
    fun start(context: Context) {
        mainHandler.post {
            try {
                startOnMain(context.applicationContext)
            } catch (_: Exception) {
                // A failed start leaves no engine behind; the
                // inbox re-scan applies the message later.
                stop()
            }
        }
    }

    private fun startOnMain(context: Context) {
        if (isRunning) {
            return
        }
        isRunning = true
        val engine = FlutterEngine(context)
        this.engine = engine
        try {
            // Plugins the background Dart code needs:
            // SharedPreferences (ledger, outbox) and the SMS
            // channel (inbox read).
            GeneratedPluginRegistrant.registerWith(engine)
            ParadiseSmsChannel.register(engine, context)
            val channel = MethodChannel(
                engine.dartExecutor.binaryMessenger,
                CHANNEL_NAME
            )
            channel.setMethodCallHandler { call, result ->
                if (call.method == "backgroundSmsDone") {
                    result.success(null)
                    stop()
                } else {
                    result.notImplemented()
                }
            }
            val entrypoint = DartExecutor.DartEntrypoint(
                FlutterInjector.instance().flutterLoader()
                    .findAppBundlePath(),
                "smsBackgroundMain"
            )
            engine.dartExecutor.executeDartEntrypoint(entrypoint)
            val watchdog = Runnable { stop() }
            this.watchdog = watchdog
            mainHandler.postDelayed(watchdog, DONE_TIMEOUT_MS)
        } catch (_: Exception) {
            stop()
        }
    }

    /** Destroys the background engine, if any. Never throws. */
    fun stop() {
        try {
            watchdog?.let { mainHandler.removeCallbacks(it) }
        } catch (_: Exception) {
        }
        watchdog = null
        try {
            ParadiseSmsChannel.unregister()
        } catch (_: Exception) {
        }
        try {
            engine?.destroy()
        } catch (_: Exception) {
        }
        engine = null
        isRunning = false
    }
}
