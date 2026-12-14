// Paradise service-restart receiver — Android side (R-338).
//
// The alarm target ParadiseForegroundService.onTimeout()
// schedules when the system stops the foreground service at a
// time limit (Android 15+ caps dataSync at 6 hours per 24
// hours; the service now runs as specialUse, which has no cap,
// so this is defense in depth for a future cap). When the
// alarm fires, this receiver retries the service start:
//
// - No restart pending (the service already restarted another
//   way): no-op.
// - Background processing not enabled (F-03 gate: no first PIN
//   unlock, or a wipe removed the PIN): clear the pending flag
//   and start nothing — the same fail-closed gate the boot and
//   SMS receivers use.
// - Start accepted: the service clears the flag and cancels
//   the alarm in onStartCommand, and the live notification
//   text replaces the paused text.
// - Start refused (for example a capped type's budget is
//   still exhausted — only foregrounding the app or the
//   24-hour window resets that): keep the honest paused
//   notification up and retry in
//   ParadiseForegroundService.RESTART_RETRY_DELAY_MS. The
//   owner tapping the paused notification opens the app,
//   which also restarts the service after the PIN unlock.
//
// Not exported in the manifest: only the service's own alarm
// PendingIntent can fire it.

package com.paradise.paradise

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/** Retries the foreground-service start after a timeout stop. */
class ParadiseServiceRestartReceiver : BroadcastReceiver() {

    companion object {
        /** The only action this receiver handles. */
        const val ACTION_RESTART_SERVICE =
            "com.paradise.paradise.RESTART_SERVICE"
    }

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != ACTION_RESTART_SERVICE) {
            return
        }
        val appContext = context.applicationContext
        if (!ParadiseForegroundService.isRestartNeeded(appContext)) {
            return
        }
        if (ParadiseForegroundService.isRunning) {
            ParadiseForegroundService.setRestartNeeded(appContext, false)
            return
        }
        // F-03: never restart background work before the first
        // PIN unlock or after a wipe, even for a pending restart.
        if (!ParadiseSmsReceiver.isBackgroundProcessingEnabled(appContext)) {
            ParadiseForegroundService.setRestartNeeded(appContext, false)
            return
        }
        // SMS permission revoked in the gap (audit Batch 1,
        // item 10): a restart would restore the live card
        // claiming monitoring that cannot happen. Keep the
        // honest stopped notification up; the pending flag
        // stays set, and opening the app (permission gate, then
        // unlock) is what resumes monitoring.
        if (!ParadiseSmsReceiver.hasSmsPermissions(appContext)) {
            ParadiseForegroundService
                .showSmsPermissionStoppedNotification(appContext)
            return
        }
        val started = ParadiseForegroundService.start(appContext)
        if (!started) {
            // Still refused: stay honest (paused notification)
            // and retry later. The flag stays set.
            ParadiseForegroundService.showPausedNotification(appContext)
            ParadiseForegroundService.scheduleRestart(
                appContext,
                ParadiseForegroundService.RESTART_RETRY_DELAY_MS
            )
        }
    }
}
