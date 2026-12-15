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
// - updateServiceNotification {title, body, status, warning,
//   dollar, gold, connected, pending}: replaces the persistent
//   foreground-service notification's card content (R-244,
//   R-345).
// - getLaunchTarget: returns the deep-link target the app was
//   launched from ('bank_sms' / 'add_reason' from a notification
//   tap), once, then clears it (R-244, R-345). A tap while the
//   app is already running is pushed to Dart as a 'launchTarget'
//   call instead (R-345).
// - setFlagSecure {enabled}: sets or clears FLAG_SECURE on the
//   activity window (R-339, the owner's opt-in screenshot
//   blocking, default off).
//
// WIRING: MainActivity (same package) calls
// `ParadiseBackgroundChannel.register(flutterEngine, this)` inside
// `configureFlutterEngine`, and `ParadiseBackgroundChannel.unregister()`
// in `onDestroy`.

package com.paradise.paradise

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.view.WindowManager
import java.lang.ref.WeakReference
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/** Android-side bridge for the background service and notifications. */
object ParadiseBackgroundChannel {

    private const val CHANNEL_NAME = "paradise/android/background"

    private var backgroundChannel: MethodChannel? = null
    private var appContext: Context? = null

    /** The activity whose window FLAG_SECURE applies to
     * (R-339). Weak, so a destroyed activity is never leaked;
     * cleared in unregister(). */
    private var activityRef: WeakReference<Activity>? = null

    /** Deep-link target from the launch intent, if any (R-244,
     * R-345): 'bank_sms' («مشاهده» / alert tap) or 'add_reason'
     * (card body / «ثبت دلیل»). Read once by Dart through
     * getLaunchTarget, which clears it; a warm tap is pushed
     * live instead and never lands here. */
    @Volatile
    private var pendingLaunchTarget: String? = null

    /** Stashes the launch target from an activity intent, if it
     * carries one. Called from MainActivity.onCreate/onNewIntent.
     * An intent without the extra leaves the stored target alone. */
    fun setLaunchTarget(intent: Intent?) {
        // Only our own notifications' action+target pair is
        // honoured (audit Low, batch 11): MainActivity is
        // exported, so a foreign app's bare extra must not
        // steer navigation.
        val target = ServiceNotificationLogic.validatedLaunchTarget(
            intent?.action,
            intent?.getStringExtra(
                ParadiseForegroundService.EXTRA_OPEN_TARGET
            )
        )
        if (target != null) {
            val channel = backgroundChannel
            if (channel != null) {
                // Warm tap (R-345): the Dart side is alive, push
                // the target now. Dart honours it in the shell,
                // which mounts only after the PIN unlock, so a
                // locked app still unlocks first.
                channel.invokeMethod("launchTarget", target)
            } else {
                pendingLaunchTarget = target
            }
        }
    }

    /**
     * Registers the `paradise/android/background` channel on
     * [flutterEngine]. Call from MainActivity.configureFlutterEngine.
     */
    fun register(flutterEngine: FlutterEngine, context: Context) {
        appContext = context.applicationContext
        // MainActivity passes itself, so the window is reachable
        // for setFlagSecure (R-339).
        activityRef = (context as? Activity)?.let { WeakReference(it) }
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
                            result.success(
                                ParadiseForegroundService.start(context)
                            )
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
                                call.argument<String>("body") ?: "",
                                call.argument<String>("itemKey")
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
                            // F-35: Dart is told whether the
                            // card actually posted.
                            result.success(
                                ParadiseForegroundService.updateNotification(
                                context,
                                ServiceNotificationLogic.fromArguments(
                                    (call.arguments as? Map<*, *>)
                                        ?.entries
                                        ?.associate {
                                            it.key.toString() to it.value
                                        }
                                        ?: emptyMap()
                                )
                                )
                            )
                        }
                    } catch (e: Exception) {
                        result.error(
                            "notificationUpdateFailed",
                            e.message ?: "notification update failed",
                            null
                        )
                    }
                }
                "clearNotificationsForWipe" -> {
                    try {
                        appContext?.let {
                            ParadiseForegroundService
                                .clearNotificationsForWipe(it)
                        }
                        result.success(true)
                    } catch (e: Exception) {
                        result.error(
                            "clearNotificationsFailed",
                            e.message ?: "clear notifications failed",
                            null
                        )
                    }
                }
                "setFlagSecure" -> {
                    // R-339: apply the owner's screenshot-blocking
                    // choice to the window immediately. Window
                    // flags must change on the UI thread; the
                    // channel handler already runs there, but
                    // runOnUiThread keeps that true regardless.
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    val activity = activityRef?.get()
                    if (activity == null) {
                        result.success(false)
                    } else {
                        activity.runOnUiThread {
                            if (enabled) {
                                activity.window.addFlags(
                                    WindowManager.LayoutParams.FLAG_SECURE
                                )
                            } else {
                                activity.window.clearFlags(
                                    WindowManager.LayoutParams.FLAG_SECURE
                                )
                            }
                        }
                        result.success(true)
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
        activityRef = null
    }
}
