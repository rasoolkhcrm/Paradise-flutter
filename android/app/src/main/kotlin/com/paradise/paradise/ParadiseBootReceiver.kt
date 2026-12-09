// Paradise boot receiver — Android side (R-020, D-021).
//
// Restarts the foreground service after the phone reboots, so the
// app keeps listening for bank SMS without the owner having to open
// it first. Declared in AndroidManifest.xml with the BOOT_COMPLETED
// action and the RECEIVE_BOOT_COMPLETED permission.
//
// A started service is best-effort: if the system refuses the start,
// the app still works normally in the foreground, and the inbox
// re-scan applies any SMS received in the meantime when the app
// opens.

package com.paradise.paradise

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/** Restarts the foreground service after a reboot. */
class ParadiseBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Intent.ACTION_BOOT_COMPLETED) {
            return
        }
        // The service's own start() catches a refused start, so this
        // never throws into the receiver.
        ParadiseForegroundService.start(context.applicationContext)
    }
}
