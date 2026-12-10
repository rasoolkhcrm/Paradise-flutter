// Paradise background channel — Android side (R-020, D-021).
//
// MethodChannel `paradise/android/background`: the Dart side's
// BackgroundService talks to the foreground service through it.
//
// Methods:
// - startForegroundService: starts ParadiseForegroundService.
// - stopForegroundService: stops it.
// - isServiceRunning: true while the service is running.
// - showNotification {title, body, kind}: posts one alert
//   notification through the service's notification helper.
//   The title and body come from Dart, which never puts an amount in
//   either field (R-020, D-020); this side only shows what it gets.
// - updateServiceNotification {title, body}: replaces the
//   persistent foreground-service notification's text (R-244).
// - getLaunchTarget: returns the deep-link target the app was
//   launched from ('bank_sms' from a notification tap), once,
//   then clears it (R-244).
//
// WIRING: MainActivity (same package) calls
// `ParadiseBackgroundChannel.register(flutterEngine, this)` inside
// `configureFlutterEngine`, and `ParadiseBackgroundChannel.unregister()`
// in `onDestroy`.

package com.paradise.paradise

import android.content.Context
import android.content.Intent
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/** Android-side bridge for the background service and notifications. */
object ParadiseBackgroundChannel {

    private const val CHANNEL_NAME = "paradise/android/background"

    private var backgroundChannel: MethodChannel? = null
    private var appContext: Context? = null

    /** Deep-link target from the launch intent, if any (R-244):
     * 'bank_sms' when the owner tapped the persistent
     * notification or a transaction alert. Read once by Dart
     * through getLaunchTarget, which clears it. */
    @Volatile
    private var pendingLaunchTarget: String? = null

    /** Stashes the launch target from an activity intent, if it
     * carries one. Called from MainActivity.onCreate/onNewIntent.
     * An intent without the extra leaves the stored target alone. */
    fun setLaunchTarget(intent: Intent?) {
        val target = intent?.getStringExtra(
            ParadiseForegroundService.EXTRA_OPEN_TARGET
        )
        if (target != null) {
            pendingLaunchTarget = target
        }
    }

    /**
     * Registers the `paradise/android/background` channel on
     * [flutterEngine]. Call from MainActivity.configureFlutterEngine.
     */
    fun register(flutterEngine: FlutterEngine, context: Context) {
        appContext = context.applicationContext
        val channel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CHANNEL_NAME
        )
        backgroundChannel = channel
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "startForegroundService" -> {
                    try {
                        val context = appContext
                        if (context == null) {
                            result.success(false)
                        } else {
                            ParadiseForegroundService.start(context)
                            result.success(true)
                        }
                    } catch (e: Exception) {
                        result.error(
                            "serviceStartFailed",
                            e.message ?: "service start failed",
                            null
                        )
                    }
                }
                "stopForegroundService" -> {
                    try {
                        appContext?.let { ParadiseForegroundService.stop(it) }
                        result.success(true)
                    } catch (e: Exception) {
                        result.error(
                            "serviceStopFailed",
                            e.message ?: "service stop failed",
                            null
                        )
                    }
                }
                "isServiceRunning" -> {
                    result.success(ParadiseForegroundService.isRunning)
                }
                "showNotification" -> {
                    try {
                        val context = appContext
                        if (context == null) {
                            result.success(false)
                        } else {
                            ParadiseForegroundService.showNotification(
                                context,
                                call.argument<String>("kind") ?: "transaction",
                                call.argument<String>("title") ?: "",
                                call.argument<String>("body") ?: ""
                            )
                            result.success(true)
                        }
                    } catch (e: Exception) {
                        result.error(
                            "notificationFailed",
                            e.message ?: "notification failed",
                            null
                        )
                    }
                }
                "updateServiceNotification" -> {
                    try {
                        val context = appContext
                        if (context == null) {
                            result.success(false)
                        } else {
                            ParadiseForegroundService.updateNotification(
                                context,
                                call.argument<String>("title") ?: "پارادایس",
                                call.argument<String>("body") ?: ""
                            )
                            result.success(true)
                        }
                    } catch (e: Exception) {
                        result.error(
                            "notificationUpdateFailed",
                            e.message ?: "notification update failed",
                            null
                        )
                    }
                }
                "getLaunchTarget" -> {
                    // Read once: a later launch must not re-open
                    // the same page.
                    val target = pendingLaunchTarget
                    pendingLaunchTarget = null
                    result.success(target)
                }
                else -> result.notImplemented()
            }
        }
    }

    /** Drops the channel reference. */
    fun unregister() {
        backgroundChannel?.setMethodCallHandler(null)
        backgroundChannel = null
        appContext = null
    }
}
