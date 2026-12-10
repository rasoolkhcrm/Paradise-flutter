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
// direction only. Premium rendering (R-250): the small icon is a
// white palm silhouette (a full-colour launcher icon renders as a
// broken blue circle on the lock screen), the large icon is the
// golden palm, the accent is the brand emerald, the expanded text
// uses BigTextStyle, and every notification carries a "مشاهده"
// action that opens the Bank SMS review page.

package com.paradise.paradise

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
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
        const val NOTIFICATION_ID_DUE = 4

        /** Brand accent colour (R-207 deep emerald, #012D28):
         * tints the notification small icon and title, so the
         * notification renders in brand colour instead of the
         * system default. */
        private val NOTIFICATION_COLOR = Color.parseColor("#012D28")

        /** Label of the "view" action on every notification. */
        private const val ACTION_VIEW = "مشاهده"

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
         * (R-244) and must never come back. The title is the
         * status headline (R-250), not a repeated app name. */
        const val DEFAULT_TITLE = "آفلاین"
        const val DEFAULT_BODY = "به‌محض اتصال همگام می‌شود"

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
         * ongoing so the owner cannot swipe it away. Premium
         * layout (R-250): BigTextStyle so the expanded text is
         * fully readable, the white palm small icon on the brand
         * emerald accent, the golden palm large icon, and a
         * "مشاهده" action that opens the Bank SMS review page.
         * The title is a real headline (status or "N تراکنش
         * جدید"), never a repeated app name — Android already
         * shows "Paradise" in the notification header. */
        fun buildServiceNotification(
            context: Context,
            title: String,
            body: String
        ): Notification {
            return NotificationCompat.Builder(context, CHANNEL_ID_BACKGROUND)
                .setContentTitle(title)
                .setContentText(body)
                .setStyle(NotificationCompat.BigTextStyle().bigText(body))
                .setSmallIcon(R.drawable.ic_notification)
                .setLargeIcon(largeIcon(context))
                .setColor(NOTIFICATION_COLOR)
                .setContentIntent(contentIntent(context))
                .addAction(
                    R.drawable.ic_notification,
                    ACTION_VIEW,
                    contentIntent(context)
                )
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
         * call repeatedly: creating an existing channel is a no-op.
         * Names and descriptions are Persian (R-250). Note: a
         * channel's name only applies when it is first created —
         * on a phone that already has the old English channel
         * names, Android keeps showing those until the app data
         * is cleared or the channel is deleted; nothing in code
         * can rename an existing channel. */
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
                    "سرویس پس‌زمینهٔ پارادایس",
                    NotificationManager.IMPORTANCE_LOW
                ).apply {
                    description =
                        "پارادایس را در پس‌زمینه فعال نگه می‌دارد تا پیامک‌های بانکی بررسی شوند"
                }
            )
            manager.createNotificationChannel(
                NotificationChannel(
                    CHANNEL_ID_ALERTS,
                    "هشدارهای پارادایس",
                    NotificationManager.IMPORTANCE_DEFAULT
                ).apply {
                    description =
                        "تراکنش‌های بانکی جدید، سررسیدها و مشکلات همگام‌سازی"
                }
            )
        }

        /** Shows one alert notification. [kind] is 'transaction'
         * for a new bank transaction, 'sync' for a sync problem
         * and 'due' for a due obligation; the kinds get different
         * ids so none replaces another. The [title] and [body]
         * come from Dart, which never puts an amount in either
         * field (R-020, D-020). Premium layout (R-250), same as
         * the persistent notification: BigTextStyle, white palm
         * small icon, golden palm large icon, brand emerald
         * accent, and a "مشاهده" action. */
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
                    "due" -> NOTIFICATION_ID_DUE
                    else -> NOTIFICATION_ID_TRANSACTION
                }
                val notification = NotificationCompat.Builder(
                    context,
                    CHANNEL_ID_ALERTS
                )
                    .setContentTitle(title)
                    .setContentText(body)
                    .setStyle(NotificationCompat.BigTextStyle().bigText(body))
                    .setSmallIcon(R.drawable.ic_notification)
                    .setLargeIcon(largeIcon(context))
                    .setColor(NOTIFICATION_COLOR)
                    // Tapping an alert opens the Bank SMS review
                    // page (R-244), the same target as the
                    // persistent notification.
                    .setContentIntent(contentIntent(context))
                    .addAction(
                        R.drawable.ic_notification,
                        ACTION_VIEW,
                        contentIntent(context)
                    )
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

        /** The notification small icon (R-250): a WHITE palm
         * silhouette on transparent background. Android draws a
         * small icon using only its alpha channel and tints it
         * with the notification colour, so a full-colour launcher
         * icon renders as a broken light-blue circle with a dark
         * square — exactly what the owner saw on his lock screen.
         * The icon lives in res/drawable-*/ic_notification.png
         * (24/36/48/72/96 px per density), derived from the
         * golden palm artwork. */
        private fun smallIcon(context: Context): Int {
            return R.drawable.ic_notification
        }

        /** The notification large icon (R-250): the golden palm
         * launcher icon (192 px), shown in the expanded
         * notification. Null when the resource cannot be decoded
         * — the notification still posts without it. */
        private fun largeIcon(context: Context): Bitmap? {
            return try {
                BitmapFactory.decodeResource(
                    context.resources,
                    R.drawable.ic_notification_large
                )
            } catch (_: Exception) {
                null
            }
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
