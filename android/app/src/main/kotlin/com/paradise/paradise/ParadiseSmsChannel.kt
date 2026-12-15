// Paradise SMS channel — Android side (SMS section only).
//
// SOURCE: Locket SMS Engine v0.15.0, `android/MainActivity.kt` (SMS
// channel section only, R-141, D-158). The inbox read and the
// receiver mechanics are preserved; registration is owner-aware
// since audit F-04 (see SmsEngineOwnership.kt): the UI engine and
// the background engine share this process, so each registers
// under its own SmsEngineOwner and unregistering one can never
// tear down the other's channel or live listener. Only the UI
// owner may hold the live receiver, so an incoming SMS is never
// delivered into the background isolate; the background engine
// only reads the inbox.
//
// WIRING: MainActivity calls
// `ParadiseSmsChannel.register(flutterEngine, this, UI)` inside
// `configureFlutterEngine` and `unregister(UI)` in `onDestroy`.
// BackgroundSmsEngine registers/unregisters BACKGROUND the same
// way. MainActivity.uiAlive delegates to [isUiListening]: the
// manifest receiver trusts the in-app listener only while it is
// actually registered, never merely because the activity exists.
//
// Methods on the `paradise/android/sms` channel (per engine):
// - readSmsInbox: one bounded ContentResolver query over the SMS
//   inbox (address/body/date, newest first, limit from Dart),
//   returned as a list of maps {sender, body, dateMillis};
//   failures report a channel error, never throw — and Dart
//   treats that error as an incomplete sweep, so the checkpoint
//   never advances past unread pages (audit F-03). Without
//   READ_SMS the empty list is returned — the Dart side keeps its
//   own "permission needed" flow and checks the permission
//   before sweeping.
// - startSmsListening: UI owner only; registers a
//   RECEIVE_SMS-guarded receiver that forwards incoming messages
//   to the UI engine as onIncomingSms invokes. Returns false
//   when RECEIVE_SMS is missing or the caller is the background
//   engine, so Dart never claims monitoring it does not have.
//   Repeated calls are no-ops.
// - stopSmsListening: unregisters the receiver, but only for the
//   owner that holds it.

package com.paradise.paradise

import android.content.ActivityNotFoundException
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.provider.Telephony
import androidx.core.content.ContextCompat
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

/** Android-side bridge for SMS inbox reading and live listening. */
object ParadiseSmsChannel {

    private const val CHANNEL_NAME = "paradise/android/sms"

    /** Owner-aware registration state (audit F-04); the Android
     * objects below mirror it. */
    private val ownership = SmsChannelOwnership()

    /** One channel per registered engine, keyed by owner, so a
     * live delivery can only ever go to the UI engine and one
     * engine's teardown cannot null the other's channel. */
    private val channels = mutableMapOf<SmsEngineOwner, MethodChannel>()
    private var smsReceiver: BroadcastReceiver? = null
    private var appContext: Context? = null

    /** Inbox reads run here, never on the main thread (audit
     * Low, batch 11): a large inbox query on the UI thread
     * janked/froze the app. Results post back to the main
     * looper, as MethodChannel.Result requires. */
    private val inboxExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    /** Hard bound for one inbox page (audit Low, batch 11). */
    const val MAX_INBOX_LIMIT = 2000

    /**
     * Registers the `paradise/android/sms` channel on
     * [flutterEngine] under [owner]. [context] is used only for
     * permission checks and receiver registration. Registering
     * one owner never disturbs the other owner's channel or
     * listener.
     */
    @Synchronized
    fun register(
        flutterEngine: FlutterEngine,
        context: Context,
        owner: SmsEngineOwner
    ) {
        appContext = context.applicationContext
        ownership.register(owner)
        val channel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CHANNEL_NAME
        )
        channels[owner] = channel
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "readSmsInbox" -> readSmsInbox(
                    call.argument<Int>("limit") ?: 500,
                    (call.argument<Number>("beforeDateMillis"))?.toLong(),
                    result
                )
                "openAutoStartSettings" ->
                    result.success(openAutoStartSettings())
                "startSmsListening" -> startSmsListening(owner, result)
                "stopSmsListening" -> {
                    stopSmsListening(owner)
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
    }

    /**
     * Unregisters [owner] and only [owner]: its channel handler
     * is dropped, and the live receiver is torn down only when
     * [owner] was the one holding it. The other engine's channel
     * and listener are untouched (audit F-04).
     */
    @Synchronized
    fun unregister(owner: SmsEngineOwner) {
        if (ownership.unregister(owner)) {
            tearDownReceiver()
        }
        channels.remove(owner)?.setMethodCallHandler(null)
        if (!ownership.anyRegistered()) {
            appContext = null
        }
    }

    /** True only while the UI engine is registered and its live
     * receiver is actually registered. This is the honest signal
     * the manifest receiver gates on (audit F-04). */
    fun isUiListening(): Boolean = ownership.isUiListening()

    /** True when the given dangerous permission is granted right now. */
    private fun hasPermission(permission: String): Boolean {
        val context = appContext ?: return false
        return ContextCompat.checkSelfPermission(context, permission) ==
            PackageManager.PERMISSION_GRANTED
    }

    /**
     * Bounded inbox read: newest first, at most [limit] rows.
     * Returns a list of maps {sender, body, dateMillis}. Without the
     * READ_SMS permission the empty list is returned — the caller keeps
     * its own "permission needed" flow.
     *
     * [beforeDateMillis] pages the read (R-123): when given, only
     * messages at or before that date are returned, so the Dart
     * sweep can walk the whole inbox one page at a time. The bound
     * is inclusive (<=) on purpose: a page boundary that cuts
     * through messages sharing one millisecond must not lose the
     * rest of them — the Dart side dedupes the re-read boundary
     * rows. The argument is read as Number because the Dart codec
     * encodes small ints as int32 and millis as int64.
     */
    private fun readSmsInbox(
        limit: Int,
        beforeDateMillis: Long?,
        result: MethodChannel.Result,
    ) {
        // Validated limit + off-main-thread query (audit Low,
        // batch 11). The result is delivered on the main
        // looper exactly once.
        val boundedLimit = limit.coerceIn(1, MAX_INBOX_LIMIT)
        inboxExecutor.execute {
            val outcome: Result<List<Map<String, Any>>> = try {
                Result.success(readSmsInboxRows(boundedLimit, beforeDateMillis))
            } catch (e: Exception) {
                Result.failure(e)
            }
            mainHandler.post {
                outcome.fold(
                    onSuccess = { result.success(it) },
                    onFailure = {
                        result.error(
                            "smsReadFailed",
                            it.message ?: "inbox read failed",
                            null
                        )
                    }
                )
            }
        }
    }

    /** The blocking inbox query itself; call only off the main
     * thread. Empty without READ_SMS (see header). */
    private fun readSmsInboxRows(
        limit: Int,
        beforeDateMillis: Long?,
    ): List<Map<String, Any>> {
        run {
            if (!hasPermission(android.Manifest.permission.READ_SMS)) {
                return emptyList()
            }
            val context = appContext ?: return emptyList()
            val rows = mutableListOf<Map<String, Any>>()
            val selection = if (beforeDateMillis != null) {
                "${Telephony.Sms.DATE} <= ?"
            } else {
                null
            }
            val selectionArgs = if (beforeDateMillis != null) {
                arrayOf(beforeDateMillis.toString())
            } else {
                null
            }
            context.contentResolver.query(
                Telephony.Sms.Inbox.CONTENT_URI,
                arrayOf(
                    Telephony.Sms.ADDRESS,
                    Telephony.Sms.BODY,
                    Telephony.Sms.DATE
                ),
                selection,
                selectionArgs,
                "${Telephony.Sms.DATE} DESC"
            )?.use { cursor ->
                val senderIndex = cursor.getColumnIndex(Telephony.Sms.ADDRESS)
                val bodyIndex = cursor.getColumnIndex(Telephony.Sms.BODY)
                val dateIndex = cursor.getColumnIndex(Telephony.Sms.DATE)
                while (cursor.moveToNext() && rows.size < limit) {
                    rows.add(
                        mapOf(
                            "sender" to
                                (if (senderIndex >= 0) cursor.getString(senderIndex)
                                    ?: "" else ""),
                            "body" to
                                (if (bodyIndex >= 0) cursor.getString(bodyIndex)
                                    ?: "" else ""),
                            "dateMillis" to
                                (if (dateIndex >= 0) cursor.getLong(dateIndex) else 0L)
                        )
                    )
                }
            }
            return rows
        }
    }

    /** Opens the OEM auto-start screen for this device when a
     * known one resolves (audit Low, batch 11); false when
     * none did, so Dart falls back to generic app settings.
     * Never throws. */
    private fun openAutoStartSettings(): Boolean {
        val context = appContext ?: return false
        for (candidate in AutoStartIntents.orderedFor(Build.MANUFACTURER ?: "")) {
            try {
                val intent = Intent().apply {
                    component = ComponentName(
                        candidate.packageName,
                        candidate.className
                    )
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                if (context.packageManager.resolveActivity(intent, 0) != null) {
                    context.startActivity(intent)
                    return true
                }
            } catch (_: ActivityNotFoundException) {
                // Try the next candidate.
            } catch (_: Exception) {
                // Try the next candidate.
            }
        }
        // Generic fallback handled here too: this app's details
        // page is where most OEMs also expose auto-start.
        return try {
            val intent = Intent(
                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                android.net.Uri.parse("package:" + context.packageName)
            ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            context.startActivity(intent)
            true
        } catch (_: Exception) {
            false
        }
    }

    /**
     * Registers the incoming-SMS receiver for the UI owner.
     * Returns false when the caller is the background engine
     * (live SMS must never land in that isolate), when the
     * RECEIVE_SMS permission is missing, or on failure — so Dart
     * keeps the app on the sweep path and never claims live
     * monitoring it does not have. Repeated calls are no-ops.
     */
    @Synchronized
    private fun startSmsListening(
        owner: SmsEngineOwner,
        result: MethodChannel.Result
    ) {
        try {
            if (!ownership.mayStartListening(owner)) {
                result.success(false)
                return
            }
            if (smsReceiver != null) {
                ownership.markListening(owner)
                result.success(true)
                return
            }
            if (!hasPermission(android.Manifest.permission.RECEIVE_SMS)) {
                result.success(false)
                return
            }
            val context = appContext
                ?: run {
                    result.success(false)
                    return
                }
            val receiver = object : BroadcastReceiver() {
                override fun onReceive(context: Context, intent: Intent) {
                    if (intent.action != Telephony.Sms.Intents.SMS_RECEIVED_ACTION) {
                        return
                    }
                    // One broadcast carries ALL parts of ONE message;
                    // join them so long banking SMS stay whole.
                    val parts = Telephony.Sms.Intents.getMessagesFromIntent(intent)
                    if (parts.isEmpty()) {
                        return
                    }
                    val sender = parts[0].originatingAddress ?: ""
                    val body = parts.joinToString("") { it.messageBody ?: "" }
                    val dateMillis = parts[0].timestampMillis
                    // UI engine only, looked up at delivery time:
                    // if the UI has gone, the message stays in
                    // the inbox for the manifest receiver / sweep
                    // instead of landing in the background isolate.
                    channels[SmsEngineOwner.UI]?.invokeMethod(
                        "onIncomingSms",
                        mapOf(
                            "sender" to sender,
                            "body" to body,
                            "dateMillis" to dateMillis
                        )
                    )
                }
            }
            ContextCompat.registerReceiver(
                context,
                receiver,
                IntentFilter(Telephony.Sms.Intents.SMS_RECEIVED_ACTION),
                ContextCompat.RECEIVER_NOT_EXPORTED
            )
            smsReceiver = receiver
            ownership.markListening(owner)
            result.success(true)
        } catch (e: Exception) {
            result.error("smsListenFailed", e.message ?: "listening failed", null)
        }
    }

    /**
     * Unregisters the incoming-SMS receiver, but only when
     * [owner] holds it: the background engine's stop can never
     * kill the UI listener (audit F-04).
     */
    @Synchronized
    private fun stopSmsListening(owner: SmsEngineOwner) {
        if (ownership.stopListening(owner)) {
            tearDownReceiver()
        }
    }

    /** Tears down the Android receiver itself. Callers decide
     * through [ownership] whether they may. */
    private fun tearDownReceiver() {
        val receiver = smsReceiver ?: return
        smsReceiver = null
        val context = appContext ?: return
        try {
            context.unregisterReceiver(receiver)
        } catch (_: Exception) {
            // Already unregistered or the activity is going away.
        }
    }
}
