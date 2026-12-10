// Incoming-SMS receiver — Android side (old R-020, D-021).
//
// A manifest receiver for SMS_RECEIVED, so a bank SMS that
// arrives while the app process is dead still gets applied. It
// only fires when the UI engine is dead: when the app is open,
// MainActivity.uiAlive is true and the in-app listener handles
// the message, so this receiver does nothing.
//
// When the UI is dead it asks the foreground service to run the
// background Flutter engine (BackgroundSmsEngine). Starting a
// foreground service from a dead process is refused on Android
// 12+ in some states, so when that start throws, the receiver
// falls back to running the engine directly in its own process
// with goAsync, bounded to 35 seconds. Either way a failure
// here loses nothing: the bank accounts page re-scans the whole
// inbox when it opens and applies every missed message.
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
         * while the background engine works. */
        private const val FALLBACK_WAIT_MS = 35_000L
    }

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Telephony.Sms.Intents.SMS_RECEIVED_ACTION) {
            return
        }
        // The app is open: the in-app listener owns this message.
        if (MainActivity.uiAlive) {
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
