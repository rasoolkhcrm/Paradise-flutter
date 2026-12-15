// Incoming-SMS receiver — Android side (old R-020, D-021).
//
// A manifest receiver for SMS_RECEIVED, so a bank SMS that
// arrives while the app process is dead still gets applied. It
// stands down only while the UI engine's live listener is
// actually registered (MainActivity.uiAlive, audit F-04): the
// app merely being open — locked, or with a failed listener
// registration — no longer silences this path while monitoring
// is dead.
//
// Otherwise it asks the foreground service to run the
// background Flutter engine (BackgroundSmsEngine). Starting a
// foreground service from a dead process is refused on Android
// 12+ in some states, so when that start throws, the receiver
// falls back to running the engine directly in its own process
// with goAsync. The budgets compose (audit F-03): Dart budgets
// its run at 45 seconds, this fallback waits 50, and the engine
// watchdog destroys a stuck run at 60. Either way a failure
// here loses nothing: the checkpoint only advances after
// apply, and the next run or app open re-delivers.
//
// The receiver is exported only to the system (BROADCAST_SMS
// permission): no other app can trigger it.

package com.paradise.paradise

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.provider.Telephony
import androidx.core.content.ContextCompat

/** Applies bank SMS received while the UI engine is dead. */
class ParadiseSmsReceiver : BroadcastReceiver() {

    companion object {
        /** How long the goAsync fallback keeps the process alive
         * while the background engine works: past Dart's 45 s
         * run budget, inside the engine's 60 s watchdog (audit
         * F-03). Android may still cut a broadcast short; the
         * checkpoint-after-apply sweep makes that loss-free. */
        private const val FALLBACK_WAIT_MS = 50_000L

        /** SharedPreferences file the Dart shared_preferences
         * plugin uses (shared_preferences_android, default
         * `flutter.` key prefix). */
        private const val FLUTTER_PREFS_NAME = "FlutterSharedPreferences"

        /** The background-processing flag (F-03), written by Dart
         * only after the first successful PIN unlock. Stored under
         * this key by the plugin. */
        private const val BACKGROUND_FLAG_KEY =
            "flutter.background_processing_enabled"

        /** The "a PIN is set" marker (F-03, R-313), written by
         * Dart on every successful PIN-record write and cleared
         * on every delete. A plain boolean, no secret: the PIN
         * record itself lives in secure storage since R-313 and
         * the native side cannot read it, so this marker is what
         * lets the receivers keep gating on "a PIN is set". */
        private const val PIN_SET_MARKER_KEY = "flutter.pin_auth_set"

        /** True only when background SMS work is allowed (F-03):
         * the flag is set AND a PIN is set. The PIN requirement
         * is what stops background work after a wipe or PIN
         * removal even if the flag value itself survives (the
         * wipe clears the marker together with the record).
         * Fail-closed: an absent or false flag, a missing or
         * false marker, or any read error means NO background
         * work. The SMS stays in the system inbox; the
         * foreground re-scan applies it when the owner opens
         * the app. The record's own validity (readable,
         * version-1) is checked on the Dart side by
         * BackgroundProcessingGate; this native check is only
         * the first layer, so a stray receiver start still does
         * no work without a valid record. */
        fun isBackgroundProcessingEnabled(context: Context): Boolean {
            return try {
                val prefs = context.getSharedPreferences(
                    FLUTTER_PREFS_NAME,
                    Context.MODE_PRIVATE
                )
                if (!prefs.getBoolean(BACKGROUND_FLAG_KEY, false)) {
                    return false
                }
                prefs.getBoolean(PIN_SET_MARKER_KEY, false)
            } catch (_: Exception) {
                false
            }
        }

        /** True only when BOTH SMS permissions are granted right
         * now: RECEIVE_SMS (live delivery) and READ_SMS (inbox
         * re-scan). Monitoring needs both; with either one
         * revoked the app cannot honestly claim it is checking
         * bank SMS, so the boot/restart receivers and the
         * foreground service use this to show the honest
         * stopped state instead of restoring the stored live
         * card (audit Batch 1, item 10). Fail-closed on error. */
        fun hasSmsPermissions(context: Context): Boolean {
            return try {
                ContextCompat.checkSelfPermission(
                    context,
                    android.Manifest.permission.RECEIVE_SMS
                ) == PackageManager.PERMISSION_GRANTED &&
                    ContextCompat.checkSelfPermission(
                        context,
                        android.Manifest.permission.READ_SMS
                    ) == PackageManager.PERMISSION_GRANTED
            } catch (_: Exception) {
                false
            }
        }
    }

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Telephony.Sms.Intents.SMS_RECEIVED_ACTION) {
            return
        }
        // The in-app live listener is actually registered: it
        // owns this message. (App open but locked / listener
        // failed falls through to the background engine, gated
        // below — audit F-04.)
        if (MainActivity.uiAlive) {
            return
        }
        // F-03: background SMS work starts only after the owner
        // unlocked with the PIN at least once (with the permission
        // gate complete). Before that the SMS stays in the system
        // inbox, untouched — no engine, no service, no read.
        if (!isBackgroundProcessingEnabled(context)) {
            return
        }
        // The permission gate has not passed (or the permission was
        // revoked): no background work may start.
        if (ContextCompat.checkSelfPermission(
                context,
                android.Manifest.permission.RECEIVE_SMS
            ) != PackageManager.PERMISSION_GRANTED
        ) {
            return
        }
        try {
            // Preferred path: the foreground service runs the
            // background engine in the (possibly already alive)
            // app process.
            ParadiseForegroundService.startBackgroundSmsProcessing(context)
        } catch (_: Exception) {
            // Android 12+ can refuse a foreground-service start
            // from a dead process: run the engine here instead,
            // bounded by goAsync.
            val pending = goAsync()
            Thread {
                try {
                    BackgroundSmsEngine.start(context)
                    val deadline =
                        System.currentTimeMillis() + FALLBACK_WAIT_MS
                    while (BackgroundSmsEngine.isRunning &&
                        System.currentTimeMillis() < deadline
                    ) {
                        Thread.sleep(500)
                    }
                } catch (_: Exception) {
                    // Best-effort only; the re-scan is the fallback.
                } finally {
                    try {
                        pending.finish()
                    } catch (_: Exception) {
                    }
                }
            }.start()
        }
    }
}
