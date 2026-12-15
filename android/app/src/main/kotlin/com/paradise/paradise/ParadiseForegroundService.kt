// Paradise foreground service — Android side (R-020, D-021, R-244).
//
// The app must always run in the background so the SMS listener
// keeps working. A foreground service with a persistent notification
// keeps Android from killing the app process. The service is
// started from Dart (BackgroundService) only after the permission
// gate passes, and restarted after a reboot by ParadiseBootReceiver.
//
// The persistent notification's content is LIVE (R-244): Dart
// rebuilds it from the real state — connected or not, how many
// new bank SMS transactions have no reason assigned yet, the
// soonest due warning and the dollar/gold rate chips — and
// pushes it through updateNotification(). The card design is
// the owner-approved slim premium card (R-345): subtle dark
// gradient, no big green band, no green side line, white palm
// avatar, live status pill, amber warning row, two rate chips
// (no charts) and the standing «مشاهده» / «ثبت دلیل» actions.
// The word «سوپابیس» never appears in it (owner order
// 2026-12-13). Tapping the card body or «ثبت دلیل» deep-links
// directly to the add-reason flow for the newest pending
// transaction; «مشاهده» opens the transactions view; the PIN
// gate still runs first because the shell mounts after unlock.
// The content is stored in SharedPreferences so a service
// restart (START_STICKY, reboot) restores the last card instead
// of a stale default; the default before any update is the
// honest offline line.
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
// Foreground-service type (R-338): specialUse, NOT dataSync.
// Android 15+ caps dataSync services at 6 hours per 24 hours:
// the system then calls onTimeout() and the service must stop
// within seconds, and no new dataSync service may start until
// the owner brings the app to the foreground (an alarm restart
// does NOT reset that budget) — and dataSync may not be started
// from BOOT_COMPLETED at all. Always-on bank-SMS monitoring
// fits no capped type (remoteMessaging is for messaging apps
// relaying their own messages, shortService lasts ~3 minutes),
// so specialUse — the type for a legitimate always-on use that
// fits nothing else, with the subtype declared in the manifest
// — is the honest type. It has no time cap today. If the app
// is ever distributed through Google Play, specialUse also
// needs a Play Console declaration; the owner installs the APK
// directly, so no declaration gates the runtime behaviour.
//
// onTimeout() is still implemented as defense in depth: if a
// future Android caps specialUse the same way, the service
// persists "restart needed", posts an honest paused
// notification (never claiming monitoring while stopped),
// schedules an alarm retry, and stopSelf()s before the system
// kills it. Even while the service is stopped, SMS are not
// silently lost: ParadiseSmsReceiver still wakes per incoming
// SMS and the inbox re-scan applies anything missed.
//
// Notifications (R-020, D-020) are also posted from here:
// showNotification() only ever shows the title and body Dart gives
// it, and Dart never puts an amount in either field — bank name and
// direction only. Premium rendering (R-250, R-257): the small icon
// is a white palm silhouette (a full-colour launcher icon renders
// as a broken blue circle on the lock screen), the accent is the
// brand deep green, alert text uses BigTextStyle, and every alert
// carries a "مشاهده" action that opens the Bank SMS review page.
// There is NO large icon: the owner said the green-and-gold palm
// logo on the right of the expanded notification is extra, so no
// notification sets one (R-257). The persistent notification
// renders the R-345 custom card (RemoteViews) with the plain
// title/body as fallback if the custom view ever fails.

package com.paradise.paradise

import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.os.Build
import android.os.IBinder
import android.view.View
import android.widget.RemoteViews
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

        /** Brand accent colour (R-332 deep green, #0C5A41):
         * tints the notification small icon and title, so the
         * notification renders in brand colour instead of the
         * system default. */
        private val NOTIFICATION_COLOR = Color.parseColor("#0C5A41")

        /** Label of the "view" action on every notification. */
        private const val ACTION_VIEW = "مشاهده"

        /** Label of the "add reason" action (R-345). */
        private const val ACTION_REASON = "ثبت دلیل"

        /** Amber tint for the warning-row icon (R-345). */
        private val WARNING_COLOR = Color.parseColor("#F5B544")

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

        /** Deep-link target: open the Bank SMS review page
         * (the transactions view, «مشاهده»). */
        const val TARGET_BANK_SMS = ServiceNotificationLogic.TARGET_BANK_SMS

        /** Deep-link target (R-345): open the Bank SMS review
         * page with the reason sheet for the newest pending
         * transaction already up (card body / «ثبت دلیل»). */
        const val TARGET_ADD_REASON =
            ServiceNotificationLogic.TARGET_ADD_REASON

        /** Stored persistent-notification content (R-244,
         * R-345): the last card Dart pushed, so a service
         * restart restores it. */
        private const val PREFS_NAME = "paradise_service_notification"
        private const val PREF_TITLE = "title"
        private const val PREF_BODY = "body"
        private const val PREF_STATUS = "status"
        private const val PREF_WARNING = "warning"
        private const val PREF_DOLLAR = "dollar"
        private const val PREF_GOLD = "gold"
        private const val PREF_CONNECTED = "connected"
        private const val PREF_PENDING = "pending"

        /** True after an onTimeout stop until the service runs
         * again (R-338). Persisted so a process death in the gap
         * does not forget the restart, and so the paused
         * notification is never overwritten by a stale Dart text
         * update while monitoring is actually stopped. */
        private const val PREF_RESTART_NEEDED = "restart_needed"

        /** Honest paused text (R-338): shown instead of the live
         * status while the service is stopped after a timeout.
         * It says monitoring stopped and how to resume it; it
         * never claims the app is monitoring, and carries no
         * amount or account number. Tapping it opens the app,
         * which restarts the service after the PIN unlock. */
        const val PAUSED_TITLE = "پایش پیامک متوقف شده"
        const val PAUSED_BODY = "برای ادامهٔ پایش، پارادایس را باز کنید"

        /** Honest stopped body when the SMS permission is gone
         * (audit Batch 1, item 10): says why monitoring stopped
         * and how to resume it. No amount, no account number. */
        const val SMS_PERMISSION_STOPPED_BODY =
            "دسترسی پیامک قطع شده است؛ برای ادامهٔ پایش، پارادایس را باز کنید"

        /** First alarm retry after a timeout stop, and the
         * interval for later retries while starts keep being
         * refused (R-338). Inexact alarms: no exact-alarm
         * permission is requested for this. */
        private const val RESTART_FIRST_DELAY_MS = 60_000L
        const val RESTART_RETRY_DELAY_MS = 30 * 60_000L
        private const val RESTART_REQUEST_CODE = 7

        /** Default text before any Dart update: the honest offline
         * line. The old "running" text is gone by owner order
         * (R-244) and must never come back. The title is the
         * status headline (R-250), not a repeated app name. */
        const val DEFAULT_TITLE = ServiceNotificationLogic.DEFAULT_TITLE
        const val DEFAULT_BODY = ServiceNotificationLogic.DEFAULT_BODY

        /** The live service instance, so updateNotification can
         * re-post through startForeground. Null when stopped. */
        @Volatile
        private var instance: ParadiseForegroundService? = null

        /** Default content before any Dart update: the honest
         * offline card. The old "running" text is gone by owner
         * order (R-244) and must never come back. */
        val DEFAULT_DATA = ServiceNotificationLogic.DEFAULT_DATA

        /** Tap target opening MainActivity with a deep-link
         * [target] (R-244, R-345). Each target gets its own
         * request code and action so the PendingIntents never
         * overwrite each other. FLAG_IMMUTABLE: the intent
         * carries no mutable extras. The PIN gate is not
         * bypassed: Dart honours the target only in the shell,
         * which mounts after unlock. */
        fun contentIntent(context: Context, target: String): PendingIntent {
            // Distinct request code per target (F-35): one
            // shared code made every PendingIntent carry the
            // first target's extra.
            val intent = Intent(context, MainActivity::class.java).apply {
                action = "com.paradise.paradise.OPEN_" + target.uppercase()
                putExtra(EXTRA_OPEN_TARGET, target)
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP
            }
            val requestCode = 100 + (target.hashCode() and 0x3ff)
            return PendingIntent.getActivity(
                context,
                requestCode,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
        }

        /** The expanded R-345 card (RemoteViews): header with
         * the palm avatar and live status pill, headline,
         * warning row, rate chips and the standing actions.
         * Tapping the card body goes to the add-reason flow when
         * a transaction is pending (the content intent), and
         * each action pill carries its own PendingIntent. */
        private fun expandedCard(
            context: Context,
            data: ServiceNotificationData
        ): RemoteViews {
            val views = RemoteViews(
                context.packageName,
                R.layout.notification_service_expanded
            )
            views.setTextViewText(R.id.notif_title, data.title)
            views.setTextViewText(R.id.notif_status, data.status)
            views.setImageViewResource(
                R.id.notif_dot,
                if (data.connected) {
                    R.drawable.notification_live_dot
                } else {
                    R.drawable.notification_offline_dot
                }
            )
            if (data.warning.isNullOrEmpty()) {
                views.setViewVisibility(R.id.notif_warning_row, View.GONE)
            } else {
                views.setViewVisibility(R.id.notif_warning_row, View.VISIBLE)
                views.setTextViewText(R.id.notif_warning, data.warning)
                views.setInt(
                    R.id.notif_warning_icon,
                    "setColorFilter",
                    WARNING_COLOR
                )
            }
            val hasChips = !data.dollarChip.isNullOrEmpty() ||
                !data.goldChip.isNullOrEmpty()
            views.setViewVisibility(
                R.id.notif_chips_row,
                if (hasChips) View.VISIBLE else View.GONE
            )
            views.setViewVisibility(
                R.id.notif_dollar_chip,
                if (data.dollarChip.isNullOrEmpty()) View.GONE else View.VISIBLE
            )
            views.setTextViewText(R.id.notif_dollar_chip, data.dollarChip ?: "")
            views.setViewVisibility(
                R.id.notif_gold_chip,
                if (data.goldChip.isNullOrEmpty()) View.GONE else View.VISIBLE
            )
            views.setTextViewText(R.id.notif_gold_chip, data.goldChip ?: "")
            views.setOnClickPendingIntent(
                R.id.notif_view_button,
                contentIntent(context, TARGET_BANK_SMS)
            )
            views.setOnClickPendingIntent(
                R.id.notif_reason_button,
                contentIntent(context, TARGET_ADD_REASON)
            )
            return views
        }

        /** The collapsed R-345 card: headline + live status on
         * one slim line, same gradient. */
        private fun collapsedCard(
            context: Context,
            data: ServiceNotificationData
        ): RemoteViews {
            val views = RemoteViews(
                context.packageName,
                R.layout.notification_service_collapsed
            )
            views.setTextViewText(R.id.notif_title_small, data.title)
            views.setTextViewText(R.id.notif_status_small, data.status)
            views.setImageViewResource(
                R.id.notif_dot_small,
                if (data.connected) {
                    R.drawable.notification_live_dot
                } else {
                    R.drawable.notification_offline_dot
                }
            )
            return views
        }

        /** The persistent notification for [data], ongoing so
         * the owner cannot swipe it away. R-345 custom card
         * (DecoratedCustomViewStyle) with the plain title/body
         * kept as the system fallback text; if building the
         * custom views ever fails, the plain BigTextStyle card
         * with the same actions is posted instead — the
         * notification must never disappear over a layout. The
         * body tap goes straight to the add-reason flow while a
         * transaction is pending, else to the transactions
         * view. No large icon is set (R-257). */
        fun buildServiceNotification(
            context: Context,
            data: ServiceNotificationData
        ): Notification {
            val bodyTarget =
                ServiceNotificationLogic.bodyTarget(data.pendingCount)
            val builder = NotificationCompat.Builder(
                context,
                CHANNEL_ID_BACKGROUND
            )
                .setContentTitle(data.title)
                .setContentText(data.body)
                .setSmallIcon(R.drawable.ic_notification)
                .setColor(NOTIFICATION_COLOR)
                .setContentIntent(contentIntent(context, bodyTarget))
                .setVisibility(lockScreenVisibility(context))
                .setOngoing(true)
                .setOnlyAlertOnce(true)
            try {
                builder
                    .setStyle(NotificationCompat.DecoratedCustomViewStyle())
                    .setCustomContentView(collapsedCard(context, data))
                    .setCustomBigContentView(expandedCard(context, data))
            } catch (_: Exception) {
                builder
                    .setStyle(
                        NotificationCompat.BigTextStyle().bigText(data.body)
                    )
                    .addAction(
                        R.drawable.ic_notification,
                        ACTION_VIEW,
                        contentIntent(context, TARGET_BANK_SMS)
                    )
                    .addAction(
                        R.drawable.ic_notification,
                        ACTION_REASON,
                        contentIntent(context, TARGET_ADD_REASON)
                    )
            }
            return builder.build()
        }

        /** A plain persistent notification (the R-338 paused
         * state): BigTextStyle, tap opens the app. Kept plain
         * on purpose — it must read as a stopped state, not as
         * the live card. */
        fun buildPlainServiceNotification(
            context: Context,
            title: String,
            body: String
        ): Notification {
            return NotificationCompat.Builder(context, CHANNEL_ID_BACKGROUND)
                .setContentTitle(title)
                .setContentText(body)
                .setStyle(NotificationCompat.BigTextStyle().bigText(body))
                .setSmallIcon(R.drawable.ic_notification)
                .setColor(NOTIFICATION_COLOR)
                .setContentIntent(contentIntent(context, TARGET_BANK_SMS))
                .setVisibility(lockScreenVisibility(context))
                .setOngoing(true)
                .build()
        }

        /** Lock-screen visibility from the owner's setting
         * (audit Low, batch 11): Settings «پنهان‌کردن محتوای
         * اعلان در صفحهٔ قفل» stores
         * flutter.notification_hide_on_lock_screen in the
         * shared_preferences file. On: VISIBILITY_SECRET (the
         * notification does not appear on the lock screen at
         * all). Off (default): VISIBILITY_PRIVATE (basic info
         * only, content hidden until unlock) — set explicitly
         * on every builder instead of relying on the platform
         * default. */
        fun lockScreenVisibility(context: Context): Int {
            val hide = try {
                context.getSharedPreferences(
                    "FlutterSharedPreferences",
                    Context.MODE_PRIVATE
                ).getBoolean(
                    "flutter.notification_hide_on_lock_screen",
                    false
                )
            } catch (_: Exception) {
                false
            }
            return if (hide) {
                NotificationCompat.VISIBILITY_SECRET
            } else {
                NotificationCompat.VISIBILITY_PRIVATE
            }
        }

        /** The last stored persistent-notification content, or
         * the honest offline default when nothing was stored
         * yet. A card stored by an older version (title/body
         * only) restores with the body as its status line. */
        fun storedData(context: Context): ServiceNotificationData {
            val prefs = context.getSharedPreferences(
                PREFS_NAME,
                Context.MODE_PRIVATE
            )
            return ServiceNotificationLogic.restoreData(
                title = prefs.getString(PREF_TITLE, null),
                body = prefs.getString(PREF_BODY, null),
                status = prefs.getString(PREF_STATUS, null),
                warning = prefs.getString(PREF_WARNING, null),
                dollarChip = prefs.getString(PREF_DOLLAR, null),
                goldChip = prefs.getString(PREF_GOLD, null),
                connected = prefs.getBoolean(PREF_CONNECTED, false),
                pendingCount = prefs.getInt(PREF_PENDING, 0)
            )
        }

        /** Replaces the persistent notification's content
         * (R-244, R-345). Stores it first, then re-posts it:
         * through the live service when it exists, otherwise
         * straight through the notification manager. Never
         * throws. */
        /** Returns true only when the card was actually
         * posted through the live service (F-35). */
        fun updateNotification(
            context: Context,
            data: ServiceNotificationData
        ): Boolean {
            try {
                context.getSharedPreferences(
                    PREFS_NAME,
                    Context.MODE_PRIVATE
                ).edit()
                    .putString(PREF_TITLE, data.title)
                    .putString(PREF_BODY, data.body)
                    .putString(PREF_STATUS, data.status)
                    .putString(PREF_WARNING, data.warning)
                    .putString(PREF_DOLLAR, data.dollarChip)
                    .putString(PREF_GOLD, data.goldChip)
                    .putBoolean(PREF_CONNECTED, data.connected)
                    .putInt(PREF_PENDING, data.pendingCount)
                    .apply()
                val live = instance
                if (!ServiceNotificationLogic.shouldPostServiceCard(
                        live != null
                    )
                ) {
                    // F-35 (incl. the R-338 timeout stop): no
                    // service running — the content above is
                    // stored for the next start, but no fake
                    // ongoing card is posted and Dart is told
                    // the truth.
                    return false
                }
                createChannels(context)
                val notification = buildServiceNotification(context, data)
                live!!.startForeground(NOTIFICATION_ID_SERVICE, notification)
                return true
            } catch (_: Exception) {
                // Best-effort: the notification keeps its old content.
                return false
            }
        }

        /** Starts the service. Safe to call repeatedly: an already
         * running service just receives another start command.
         * Returns false when the system refused the start (for
         * example the app was force-stopped, or a capped type's
         * budget is exhausted): the app keeps working in the
         * foreground without the service, and the restart
         * receiver uses the false to keep retrying (R-338). */
        fun start(context: Context): Boolean {
            return try {
                val intent = Intent(context, ParadiseForegroundService::class.java)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
                true
            } catch (_: Exception) {
                false
            }
        }

        /** True while a timeout stop is waiting for a restart
         * (R-338). Fail-closed the other way: an unreadable flag
         * counts as "no restart pending", because the alarm and
         * the paused notification are already in place by then. */
        fun isRestartNeeded(context: Context): Boolean {
            return try {
                context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                    .getBoolean(PREF_RESTART_NEEDED, false)
            } catch (_: Exception) {
                false
            }
        }

        /** Records (or clears) the pending restart (R-338).
         * commit(), not apply(): onTimeout has only a few seconds
         * before the system kills the service, so the flag must
         * be on disk before stopSelf(). */
        fun setRestartNeeded(context: Context, needed: Boolean) {
            try {
                context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                    .edit()
                    .putBoolean(PREF_RESTART_NEEDED, needed)
                    .commit()
            } catch (_: Exception) {
                // Best-effort: the alarm below is the second layer.
            }
        }

        /** The alarm PendingIntent that fires
         * ParadiseServiceRestartReceiver (R-338). Explicit and
         * immutable; the receiver is not exported, so only this
         * PendingIntent can trigger it. */
        private fun restartPendingIntent(context: Context): PendingIntent {
            val intent = Intent(
                context,
                ParadiseServiceRestartReceiver::class.java
            ).apply {
                action = ParadiseServiceRestartReceiver.ACTION_RESTART_SERVICE
            }
            return PendingIntent.getBroadcast(
                context,
                RESTART_REQUEST_CODE,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
        }

        /** Schedules one inexact wake-up alarm that retries the
         * service start after [delayMs] (R-338).
         * setAndAllowWhileIdle needs no exact-alarm permission
         * (it is inexact and may be deferred by the system), and
         * the battery-optimisation exemption the permission gate
         * already required keeps it prompt. Note the honest
         * limit: if a capped type's budget is exhausted, this
         * retry is refused until the owner foregrounds the app
         * or the 24-hour window passes — the receiver then keeps
         * the paused notification up and retries every
         * RESTART_RETRY_DELAY_MS. With specialUse (no cap) the
         * first retry is expected to succeed. */
        fun scheduleRestart(context: Context, delayMs: Long) {
            try {
                val alarms = context.getSystemService(Context.ALARM_SERVICE)
                    as? AlarmManager ?: return
                alarms.setAndAllowWhileIdle(
                    AlarmManager.RTC_WAKEUP,
                    System.currentTimeMillis() + delayMs,
                    restartPendingIntent(context)
                )
            } catch (_: Exception) {
                // Best-effort: the paused notification's tap and
                // the next app open also restart the service.
            }
        }

        /** Cancels a pending restart alarm; called when the
         * service is running again (R-338). */
        fun cancelScheduledRestart(context: Context) {
            try {
                val alarms = context.getSystemService(Context.ALARM_SERVICE)
                    as? AlarmManager ?: return
                alarms.cancel(restartPendingIntent(context))
            } catch (_: Exception) {
                // A stray alarm firing later is harmless: the
                // receiver no-ops when no restart is needed.
            }
        }

        /** Posts the honest paused notification (R-338) on the
         * persistent notification's id, replacing the live
         * status. The stored live text is NOT overwritten, so
         * the restart restores it. Tapping opens the app. */
        fun showPausedNotification(context: Context) {
            showStoppedNotification(context, PAUSED_BODY)
        }

        /** Posts the honest stopped notification for a revoked
         * SMS permission (audit Batch 1, item 10), replacing any
         * live card on the persistent notification's id. The
         * stored live text is NOT overwritten, so re-granting
         * the permission and unlocking restores it. Tapping
         * opens the app, whose permission gate re-asks. */
        fun showSmsPermissionStoppedNotification(context: Context) {
            showStoppedNotification(context, SMS_PERMISSION_STOPPED_BODY)
        }

        private fun showStoppedNotification(
            context: Context,
            body: String
        ) {
            try {
                createChannels(context)
                val manager = context.getSystemService(
                    Context.NOTIFICATION_SERVICE
                ) as? NotificationManager ?: return
                manager.notify(
                    NOTIFICATION_ID_SERVICE,
                    buildPlainServiceNotification(context, PAUSED_TITLE, body)
                )
            } catch (_: Exception) {
                // Best-effort: opening the app still resumes
                // monitoring through the permission gate.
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
         * field (R-020, D-020). Premium layout (R-250, R-257),
         * same as the persistent notification: BigTextStyle,
         * white palm small icon, brand emerald accent, and a
         * "مشاهده" action. No large icon is set (R-257). */
        fun showNotification(
            context: Context,
            kind: String,
            title: String,
            body: String,
            itemKey: String? = null
        ) {
            try {
                createChannels(context)
                // F-35: distinct id per kind + item.
                val notificationId =
                    ServiceNotificationLogic.alertNotificationId(
                        kind,
                        itemKey
                    )
                val target =
                    ServiceNotificationLogic.alertTarget(kind)
                // Banned-word defence on alert fields too
                // (audit Low, batch 11).
                val safeTitle =
                    ServiceNotificationLogic.sanitizeField(title) ?: title
                val safeBody =
                    ServiceNotificationLogic.sanitizeField(body) ?: body
                val notification = NotificationCompat.Builder(
                    context,
                    CHANNEL_ID_ALERTS
                )
                    .setContentTitle(safeTitle)
                    .setContentText(safeBody)
                    .setVisibility(lockScreenVisibility(context))
                    .setStyle(
                        NotificationCompat.BigTextStyle().bigText(safeBody)
                    )
                    .setSmallIcon(R.drawable.ic_notification)
                    .setColor(NOTIFICATION_COLOR)
                    // Tapping an alert deep-links by kind
                    // (F-35), the «مشاهده» target for that kind.
                    .setContentIntent(contentIntent(context, target))
                    .addAction(
                        R.drawable.ic_notification,
                        ACTION_VIEW,
                        contentIntent(context, target)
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

        /** Cancels every posted alert and clears the stored
         * persistent-notification card (audit F-31): a wipe or
         * PIN reset must not leave pre-wipe alerts in the shade,
         * and the next service start must not restore the
         * pre-wipe pending count, warning or rates. The restart
         * flag/alarm are cleared too, so a wiped install never
         * restarts monitoring on its own. Never throws. */
        fun clearNotificationsForWipe(context: Context) {
            try {
                val manager = context.getSystemService(
                    Context.NOTIFICATION_SERVICE
                ) as? NotificationManager
                manager?.cancel(NOTIFICATION_ID_TRANSACTION)
                manager?.cancel(NOTIFICATION_ID_SYNC)
                manager?.cancel(NOTIFICATION_ID_DUE)
                manager?.cancel(NOTIFICATION_ID_SERVICE)
            } catch (_: Exception) {
                // Best-effort: stored content is cleared below.
            }
            try {
                context.getSharedPreferences(
                    PREFS_NAME,
                    Context.MODE_PRIVATE
                ).edit().clear().commit()
            } catch (_: Exception) {
                // Best-effort.
            }
            cancelScheduledRestart(context)
        }

        /** The notification large icon was removed entirely
         * (R-257): the owner said the green-and-gold palm logo
         * on the right of the expanded notification is extra.
         * No notification sets a large icon; the white palm
         * small icon and the brand emerald accent are the only
         * artwork. The ic_notification_large.png resource was
         * deleted with it. */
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
        // SMS permission gone (audit Batch 1, item 10): never
        // restore the stored live card claiming SMS are being
        // checked when none can be received or read. This
        // covers every start path (boot, restart alarm, sticky
        // restart after a revoke killed the process, a Dart
        // start that somehow raced a revoke). The foreground
        // obligation is honoured first with the honest stopped
        // notification, then the service stops itself and the
        // same stopped text stays up as a plain notification.
        // START_NOT_STICKY: only the owner re-granting the
        // permission and unlocking should bring monitoring back.
        if (!ParadiseSmsReceiver.hasSmsPermissions(this)) {
            try {
                startForeground(
                    NOTIFICATION_ID_SERVICE,
                    buildPlainServiceNotification(
                        this,
                        PAUSED_TITLE,
                        SMS_PERMISSION_STOPPED_BODY
                    )
                )
            } catch (_: Exception) {
                // The plain stopped notification below still posts.
            }
            try {
                stopForeground(STOP_FOREGROUND_REMOVE)
            } catch (_: Exception) {
                // Already not foreground; stopSelf() still applies.
            }
            showSmsPermissionStoppedNotification(this)
            stopSelf()
            return START_NOT_STICKY
        }
        // Running again: any pending timeout restart is done
        // (R-338) — clear the flag and the retry alarm. The
        // notification below restores the stored live text,
        // replacing the honest paused text.
        setRestartNeeded(this, false)
        cancelScheduledRestart(this)
        // The persistent notification: ongoing, so the owner cannot
        // swipe it away and Android cannot kill the service silently.
        // The type (specialUse, R-338) is declared on the service
        // in the manifest; the two-argument startForeground uses it.
        // The text is the last one Dart pushed (or the honest
        // offline default before any update) — the old "running"
        // text is gone by owner order (R-244).
        val notification = buildServiceNotification(this, storedData(this))
        startForeground(NOTIFICATION_ID_SERVICE, notification)
        // A bank SMS arrived while the UI engine was dead: run the
        // background Flutter engine once (BackgroundSmsEngine).
        // The service itself keeps running afterwards.
        // F-03 (SMS gate): the engine starts only when background
        // processing is enabled — the flag set after the first
        // successful PIN unlock, plus a readable PIN record. The
        // receiver checks the same gate before sending this
        // intent; this is the second layer, so a stray
        // ACTION_PROCESS_SMS still starts no engine. Fail-closed.
        if (intent?.action == ACTION_PROCESS_SMS &&
            ParadiseSmsReceiver.isBackgroundProcessingEnabled(this)
        ) {
            BackgroundSmsEngine.start(this)
        }
        // START_STICKY: if Android does kill the service, it is
        // recreated with a null intent and the notification returns.
        return START_STICKY
    }

    /** Android 15+ foreground-service time limit (R-338).
     * specialUse has no cap today, so this is defense in depth
     * for a future cap (and for the old dataSync behaviour if
     * the type is ever changed back): the system gives the
     * service a few seconds to stop itself, after which it is
     * killed with ForegroundServiceDidNotStopInTimeException.
     * So, in order: persist that a restart is needed, schedule
     * the alarm retry, drop foreground state and post the
     * honest paused notification, then stopSelf() — all fast,
     * synchronous work, well inside the grace period. SMS
     * arriving in the gap still wake ParadiseSmsReceiver, and
     * the inbox re-scan applies anything missed, so monitoring
     * degrades loudly instead of stopping silently. This
     * callback exists only on API 35+; older Android never
     * calls it. */
    override fun onTimeout(startId: Int, fgsType: Int) {
        setRestartNeeded(this, true)
        scheduleRestart(this, RESTART_FIRST_DELAY_MS)
        try {
            // STOP_FOREGROUND_REMOVE (API 24+): remove the live
            // status notification; the paused one replaces it
            // on the same id right after.
            stopForeground(STOP_FOREGROUND_REMOVE)
        } catch (_: Exception) {
            // Already not foreground; stopSelf() still applies.
        }
        showPausedNotification(this)
        stopSelf()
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
