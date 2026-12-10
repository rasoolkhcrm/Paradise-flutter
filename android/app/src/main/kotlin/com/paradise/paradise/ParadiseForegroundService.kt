// Paradise foreground service — Android side (R-020, D-021).
//
// The app must always run in the background so the SMS listener
// keeps working. A foreground service with a persistent notification
// ("Paradise is running") keeps Android from killing the app
// process. The service is started from Dart (BackgroundService)
// only after the permission gate passes, and restarted after a
// reboot by ParadiseBootReceiver.
//
// What this service does NOT do: it keeps the app process alive so
// the existing in-app SMS listener keeps running. SMS received
// while the UI engine is dead are applied by a background Flutter
// engine (BackgroundSmsEngine, started through
// ACTION_PROCESS_SMS by ParadiseSmsReceiver): the engine runs the
// `smsBackgroundMain` Dart entry point, applies the inbox to the
// ledger, and is destroyed when Dart reports done. If Android
// kills the process anyway, SMS received in the meantime are NOT
// lost — the bank accounts page re-scans the whole inbox when it
// opens and applies every missed message. The background engine
// itself is compile-verified only: there is no Android device on
// the build machine, so its first real-device run is still to be
// confirmed by the owner.
//
// Notifications (R-020, D-020) are also posted from here:
// showNotification() only ever shows the title and body Dart gives
// it, and Dart never puts an amount in either field — bank name and
// direction only.

package com.paradise.paradise

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat

/** Foreground service that keeps Paradise alive in the background. */
class ParadiseForegroundService : Service() {

    companion object {
        /** Quiet, low-priority channel for the persistent service notice. */
        const val CHANNEL_ID_BACKGROUND = "paradise_background"

        /** Default-priority channel for transaction and sync alerts. */
        const val CHANNEL_ID_ALERTS = "paradise_alerts"

        const val NOTIFICATION_ID_SERVICE = 1
        const val NOTIFICATION_ID_TRANSACTION = 2
        const val NOTIFICATION_ID_SYNC = 3

        /** Start command: run the background SMS engine once
         * (ParadiseSmsReceiver sends this when a bank SMS arrives
         * while the UI engine is dead). */
        const val ACTION_PROCESS_SMS = "com.paradise.paradise.PROCESS_SMS"

        /** True while the service is running. Read by the Dart side. */
        @Volatile
        var isRunning = false
            private set

        /** Starts the service. Safe to call repeatedly: an already
         * running service just receives another start command. */
        fun start(context: Context) {
            try {
                val intent = Intent(context, ParadiseForegroundService::class.java)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
            } catch (_: Exception) {
                // The system refused the start (for example the app
                // was force-stopped): the app keeps working in the
                // foreground without the service.
            }
        }

        /** Stops the service. No-op when it is not running. */
        fun stop(context: Context) {
            try {
                context.stopService(
                    Intent(context, ParadiseForegroundService::class.java)
                )
            } catch (_: Exception) {
                // Already stopped.
            }
        }

        /** Asks the service to run the background SMS engine once.
         * Called by ParadiseSmsReceiver when a bank SMS arrives
         * while the UI engine is dead. Throws when Android refuses
         * the foreground-service start from a dead process
         * (Android 12+): the receiver then falls back to running
         * the engine directly. */
        fun startBackgroundSmsProcessing(context: Context) {
            val intent =
                Intent(context, ParadiseForegroundService::class.java).apply {
                    action = ACTION_PROCESS_SMS
                }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        /** Creates the notification channels (Android 8+). Safe to
         * call repeatedly: creating an existing channel is a no-op. */
        fun createChannels(context: Context) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
                return
            }
            val manager =
                context.getSystemService(Context.NOTIFICATION_SERVICE)
                    as? NotificationManager ?: return
            manager.createNotificationChannel(
                NotificationChannel(
                    CHANNEL_ID_BACKGROUND,
                    "Paradise background service",
                    NotificationManager.IMPORTANCE_LOW
                ).apply {
                    description = "Keeps Paradise running in the background"
                }
            )
            manager.createNotificationChannel(
                NotificationChannel(
                    CHANNEL_ID_ALERTS,
                    "Paradise alerts",
                    NotificationManager.IMPORTANCE_DEFAULT
                ).apply {
                    description = "New bank transactions and sync problems"
                }
            )
        }

        /** Shows one alert notification. [kind] is 'transaction' for
         * a new bank transaction and 'sync' for a sync problem; the
         * two kinds get different ids so neither replaces the other.
         * The [title] and [body] come from Dart, which never puts an
         * amount in either field (R-020, D-020). */
        fun showNotification(
            context: Context,
            kind: String,
            title: String,
            body: String
        ) {
            try {
                createChannels(context)
                val notificationId = when (kind) {
                    "sync" -> NOTIFICATION_ID_SYNC
                    else -> NOTIFICATION_ID_TRANSACTION
                }
                val notification = NotificationCompat.Builder(
                    context,
                    CHANNEL_ID_ALERTS
                )
                    .setContentTitle(title)
                    .setContentText(body)
                    .setSmallIcon(smallIcon(context))
                    .setAutoCancel(true)
                    .build()
                val manager =
                    context.getSystemService(Context.NOTIFICATION_SERVICE)
                        as? NotificationManager ?: return
                manager.notify(notificationId, notification)
            } catch (_: Exception) {
                // Notifications are best-effort: a failure here must
                // never take down the caller.
            }
        }

        /** The app icon as the notification icon, with a system
         * fallback when the app has none. */
        private fun smallIcon(context: Context): Int {
            val icon = context.applicationInfo.icon
            return if (icon != 0) icon else android.R.drawable.ic_dialog_info
        }
    }

    override fun onCreate() {
        super.onCreate()
        isRunning = true
        createChannels(this)
    }

    override fun onStartCommand(
        intent: Intent?,
        flags: Int,
        startId: Int
    ): Int {
        // The persistent notification: ongoing, so the owner cannot
        // swipe it away and Android cannot kill the service silently.
        // The type (dataSync) is declared on the service in the
        // manifest; the two-argument startForeground uses it.
        val notification = NotificationCompat.Builder(this, CHANNEL_ID_BACKGROUND)
            .setContentTitle("پارادایس")
            .setContentText("پارادایس در حال اجراست — پیامک‌های بانکی بررسی می‌شوند")
            .setSmallIcon(smallIcon(this))
            .setOngoing(true)
            .build()
        startForeground(NOTIFICATION_ID_SERVICE, notification)
        // A bank SMS arrived while the UI engine was dead: run the
        // background Flutter engine once (BackgroundSmsEngine).
        // The service itself keeps running afterwards.
        if (intent?.action == ACTION_PROCESS_SMS) {
            BackgroundSmsEngine.start(this)
        }
        // START_STICKY: if Android does kill the service, it is
        // recreated with a null intent and the notification returns.
        return START_STICKY
    }

    override fun onDestroy() {
        isRunning = false
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null
}
