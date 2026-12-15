// Paradise boot receiver — Android side (R-020, D-021).
//
// Restarts the foreground service after the phone reboots, so the
// app keeps listening for bank SMS without the owner having to open
// it first. Declared in AndroidManifest.xml with the BOOT_COMPLETED
// action and the RECEIVE_BOOT_COMPLETED permission.
//
// Gate (F-03): the service restarts only when background
// processing is enabled — the flag set after the first successful
// PIN unlock, plus a readable PIN record (checked by
// ParadiseSmsReceiver.isBackgroundProcessingEnabled). Before the
// first unlock, a reboot starts nothing.
//
// A started service is best-effort: if the system refuses the start,
// the app still works normally in the foreground, and the inbox
// re-scan applies any SMS received in the meantime when the app
// opens. The service type is specialUse (R-338), which Android
// 15+ allows from BOOT_COMPLETED — the old dataSync type is
// explicitly forbidden from a boot receiver there, so this
// restart would have been refused on Android 15+ before R-338.

package com.paradise.paradise

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/** Pure boot-restart decision (audit F-42: JVM-testable). */
object BootDecision {
    enum class Action { IGNORE, START, SHOW_STOPPED }

    fun decide(
        isBootCompleted: Boolean,
        backgroundEnabled: Boolean,
        hasSmsPermissions: Boolean,
    ): Action = when {
        !isBootCompleted -> Action.IGNORE
        !backgroundEnabled -> Action.IGNORE
        !hasSmsPermissions -> Action.SHOW_STOPPED
        else -> Action.START
    }
}

/** Restarts the foreground service after a reboot. */
class ParadiseBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val isBoot = intent.action == Intent.ACTION_BOOT_COMPLETED
        if (!isBoot) {
            return
        }
        // F-03: no service starts after a reboot before the owner
        // unlocked with the PIN at least once (with the permission
        // gate complete). Before that moment nothing runs in the
        // background and SMS stays in the system inbox until the
        // owner opens the app. Fail-closed when the flag or the
        // PIN record is absent or unreadable.
        val backgroundEnabled =
            ParadiseSmsReceiver.isBackgroundProcessingEnabled(context)
        if (!backgroundEnabled) {
            return
        }
        // SMS permission revoked while the phone was off (audit
        // Batch 1, item 10): starting the service would restore
        // the stored live card claiming SMS are being checked,
        // when no SMS can be received or read. Show the honest
        // stopped state instead and start nothing; opening the
        // app runs the permission gate again, and the unlock
        // after re-granting restarts monitoring.
        when (
            BootDecision.decide(
                isBootCompleted = isBoot,
                backgroundEnabled = backgroundEnabled,
                hasSmsPermissions =
                    ParadiseSmsReceiver.hasSmsPermissions(context),
            )
        ) {
            BootDecision.Action.SHOW_STOPPED -> {
            ParadiseForegroundService
                .showSmsPermissionStoppedNotification(
                    context.applicationContext
                )
                return
            }
            BootDecision.Action.IGNORE -> return
            BootDecision.Action.START -> Unit
        }
        // The service's own start() catches a refused start, so this
        // never throws into the receiver.
        ParadiseForegroundService.start(context.applicationContext)
    }
}
