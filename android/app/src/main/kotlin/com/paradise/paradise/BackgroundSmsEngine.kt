// Background SMS engine — Android side (old R-020, D-021).
//
// Runs the `smsBackgroundMain` Dart entry point in a background
// Flutter engine when a bank SMS arrives while the UI listener is
// not registered, so the message is applied without opening the
// app. The engine reads the inbox through the native SMS channel
// and applies every message to the ledger, exactly like the
// in-app re-scan — a message is never lost and never applied
// twice (the ledger dedupes by SMS hash, and the sweep checkpoint
// advances only after apply, audit F-03).
//
// Lifecycle: [start] registers the plugins (SharedPreferences and
// friends) and the SMS channel — under the BACKGROUND owner, so
// it can never unregister the UI engine's channel or live
// listener, and live SMS is never delivered into this isolate
// (audit F-04) — then executes the entry point. Dart reports done
// through the `paradise/android/background` channel
// (`backgroundSmsDone`).
//
// One run at a time, with a queued re-run (audit F-03): a start
// request during a run queues exactly one re-run behind it, so an
// SMS arriving after the running sweep read the inbox is applied
// by the re-run instead of waiting for the next trigger. The
// pure scheduling rules live in BackgroundSmsRunScheduler.
//
// Time budgets compose (audit F-03), innermost first:
// - Dart budgets its whole run at 45 s (sweep + apply + flush +
//   a connect capped at 20 s and at the budget remainder — see
//   backgroundConnectTimeout in lib/background/background_sms.dart)
//   and then reports done.
// - The ParadiseSmsReceiver goAsync fallback keeps the process
//   for 50 s: past the Dart budget, so it normally observes the
//   done report instead of expiring mid-run.
// - The watchdog here destroys a run that never reports done
//   after 60 s, so a stuck engine can never linger. A watchdog
//   kill loses nothing: the checkpoint only advances after
//   apply, so the next run or app open re-delivers.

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
     * destroyed after this long. Dart budgets 45 s and the
     * broadcast fallback waits 50 s (see the file header), so
     * 60 s only ever fires on a genuinely stuck engine. */
    private const val DONE_TIMEOUT_MS = 60_000L

    private val mainHandler = Handler(Looper.getMainLooper())

    /** Run/queue state (audit F-03); synchronized internally. */
    private val scheduler = BackgroundSmsRunScheduler()

    /** True while a run (or its queued re-run chain) is active.
     * The receiver's fallback loop polls this. */
    val isRunning: Boolean
        get() = scheduler.isRunning()

    private var engine: FlutterEngine? = null
    private var watchdog: Runnable? = null
    private var appContext: Context? = null

    /** Generation of the current run. The done handler and the
     * watchdog capture it, so a duplicate/late finish signal
     * from a destroyed engine can never finish (or unregister)
     * the queued re-run that replaced it. Main-thread only:
     * runs start and finish on the main handler. */
    private var runGeneration = 0

    /**
     * Requests a background run. When one is already running the
     * request queues a single re-run behind it instead of being
     * dropped (audit F-03). Never throws.
     */
    fun start(context: Context) {
        val appContext = context.applicationContext
        this.appContext = appContext
        if (scheduler.requestRun() ==
            BackgroundSmsRunScheduler.Request.QUEUED
        ) {
            return
        }
        mainHandler.post { startOnMain(appContext) }
    }

    private fun startOnMain(context: Context) {
        val generation = ++runGeneration
        try {
            val engine = FlutterEngine(context)
            this.engine = engine
            // Plugins the background Dart code needs:
            // SharedPreferences (ledger, outbox) and the SMS
            // channel (inbox read), the latter under the
            // BACKGROUND owner (audit F-04).
            GeneratedPluginRegistrant.registerWith(engine)
            ParadiseSmsChannel.register(
                engine,
                context,
                SmsEngineOwner.BACKGROUND
            )
            val channel = MethodChannel(
                engine.dartExecutor.binaryMessenger,
                CHANNEL_NAME
            )
            channel.setMethodCallHandler { call, result ->
                if (call.method == "backgroundSmsDone") {
                    result.success(null)
                    finishRun(generation)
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
            val watchdog = Runnable { finishRun(generation) }
            this.watchdog = watchdog
            mainHandler.postDelayed(watchdog, DONE_TIMEOUT_MS)
        } catch (_: Exception) {
            // A failed start leaves no engine behind; the inbox
            // re-scan applies the message later.
            finishRun(generation)
        }
    }

    /**
     * The current run ended — Dart reported done, the watchdog
     * fired, or the start failed. Destroys the engine, then
     * immediately starts the queued re-run when one was
     * requested during the run (audit F-03). Unregisters only
     * the BACKGROUND SMS owner: the UI engine's channel and live
     * listener are untouched (audit F-04). Never throws.
     */
    @Synchronized
    private fun finishRun(generation: Int) {
        if (generation != runGeneration) {
            // Stale signal from an already-finished run; the
            // current run (possibly the queued re-run) is not
            // this signal's to finish.
            return
        }
        // Invalidate this run's other finish signals.
        runGeneration++
        try {
            watchdog?.let { mainHandler.removeCallbacks(it) }
        } catch (_: Exception) {
        }
        watchdog = null
        try {
            ParadiseSmsChannel.unregister(SmsEngineOwner.BACKGROUND)
        } catch (_: Exception) {
        }
        try {
            engine?.destroy()
        } catch (_: Exception) {
        }
        engine = null
        if (scheduler.finishRun()) {
            val context = appContext
            if (context == null) {
                // Cannot happen (start() stores the context
                // before requesting), but never leave the
                // scheduler claiming a run that will not start.
                scheduler.finishRun()
                return
            }
            mainHandler.post { startOnMain(context) }
        }
    }
}
