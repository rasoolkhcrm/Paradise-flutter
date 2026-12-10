// Paradise foreground service — Android side (R-020, D-021, R-244).
//
// The app must always run in the background so the SMS listener
// keeps working. A foreground service with a persistent notification
// keeps Android from killing the app process. The service is
// started from Dart (BackgroundService) only after the permission
// gate passes, and restarted after a reboot by ParadiseBootReceiver.
//
// The persistent notification's text is LIVE (R-244): Dart
// rebuilds it from the real state — Supabase connected or not,
// and how many new bank SMS transactions have no reason assigned
// yet — and pushes it through updateNotification(). Tapping it
// opens the Bank SMS review page, never the home tab. The text is
// stored in SharedPreferences so a service restart (START_STICKY,
// reboot) restores the last text instead of a stale default; the
// default before any update is the honest offline line.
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

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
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

        /** Intent extra carrying the deep-link target (R-244). */
        const val EXTRA_OPEN_TARGET = "paradise_open_target"

        /** Deep-link target: open the Bank SMS review page. */
        const val TARGET_BANK_SMS = "bank_sms"

        /** Stored persistent-notification text (R-244): the last
         * text Dart pushed, so a service restart restores it. */
        private const val PREFS_NAME = "paradise_service_notification"
        private const val PREF_TITLE = "title"
        private const val PREF_BODY = "body"

        /** Default text before any Dart update: the honest offline
         * line. The old "running" text is gone by owner order
         * (R-244) and must never come back. */
        const val DEFAULT_TITLE = "پارادایس"
        const val DEFAULT_BODY = "آفلاین — به‌محض اتصال همگام می‌شود"

        /** The live service instance, so updateNotification can
         * re-post through startForeground. Null when stopped. */
        @Volatile
        private var instance: ParadiseForegroundService? = null

        /** Tap target for the persistent notification and for
         * transaction alerts (R-244): opens MainActivity with
         * the Bank SMS review target. FLAG_IMMUTABLE: the intent
         * carries no mutable extras. */
        fun contentIntent(context: Context): PendingIntent {
            val intent = Intent(context, MainActivity::class.java).apply {
                action = "com.paradise.paradise.OPEN_BANK_SMS"
                putExtra(EXTRA_OPEN_TARGET, TARGET_BANK_SMS)
            }
            return PendingIntent.getActivity(
                context,
                0,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
        }

        /** The persistent notification for [title] and [body],
         * ongoing so the owner cannot swipe it away. */
        fun buildServiceNotification(
            context: Context,
            title: String,
            body: String
        ): Notification {
            return NotificationCompat.Builder(context, CHANNEL_ID_BACKGROUND)
                .setContentTitle(title)
                .setContentText(body)
                .setSmallIcon(smallIcon(context))
                .setContentIntent(contentIntent(context))
                .setOngoing(true)
                .build()
        }

        /** The last stored persistent-notification text, or the
         * honest offline default when nothing was stored yet. */
        fun storedText(context: Context): Pair<String, String> {
            val prefs = context.getSharedPreferences(
                PREFS_NAME,
                Context.MODE_PRIVATE
            )
            val title = prefs.getString(PREF_TITLE, DEFAULT_TITLE)
                ?: DEFAULT_TITLE
            val body = prefs.getString(PREF_BODY, DEFAULT_BODY)
                ?: DEFAULT_BODY
            return title to body
        }

        /** Replaces the persistent notification's text (R-244).
         * Stores it first, then re-posts it: through the live
         * service when it exists, otherwise straight through the
         * notification manager. Never throws. */
        fun updateNotification(context: Context, title: String, body: String) {
            try {
                context.getSharedPreferences(
                    PREFS_NAME,
                    Context.MODE_PRIVATE
                ).edit()
                    .putString(PREF_TITLE, title)
                    .putString(PREF_BODY, body)
                    .apply()
                val notification = buildServiceNotification(context, title, body)
                val live = instance
                if (live != null) {
                    live.startForeground(NOTIFICATION_ID_SERVICE, notification)
                } else {
                    val manager = context.getSystemService(
                        Context.NOTIFICATION_SERVICE
                    ) as? NotificationManager ?: return
                    manager.notify(NOTIFICATION_ID_SERVICE, notification)
                }
            } catch (_: Exception) {
                // Best-effort: the notification keeps its old text.
            }
        }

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
                    // Tapping an alert opens the Bank SMS review
                    // page (R-244), the same target as the
                    // persistent notification.
                    .setContentIntent(contentIntent(context))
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
        instance = this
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
        // The text is the last one Dart pushed (or the honest
        // offline default before any update) — the old "running"
        // text is gone by owner order (R-244).
        val (title, body) = storedText(this)
        val notification = buildServiceNotification(this, title, body)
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
        if (instance === this) {
            instance = null
        }
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null
}
