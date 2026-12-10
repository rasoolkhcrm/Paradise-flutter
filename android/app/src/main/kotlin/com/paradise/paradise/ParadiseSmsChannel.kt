// Paradise SMS channel — Android side (SMS section only).
//
// SOURCE: Locket SMS Engine v0.15.0, `android/MainActivity.kt` (SMS
// channel section only, R-141, D-158). Logic preserved verbatim; the
// only change is the MethodChannel name: Locket used
// `locket/android/sms`, Paradise uses `paradise/android/sms`, matching
// `paradise/lib/sms/sms_service.dart`.
//
// WIRING: MainActivity (same package) calls
// `ParadiseSmsChannel.register(flutterEngine, this)` inside
// `configureFlutterEngine`, and `ParadiseSmsChannel.unregister()` in
// `onDestroy`. The
// channel replaces the another_telephony plugin, whose
// permission-result handler re-executed a stale channel reply
// whenever any permission result with request code 1 arrived,
// crashing the app the moment the notification dialog was granted.
//
// Methods on the `paradise/android/sms` channel:
// - readSmsInbox: one bounded ContentResolver query over the SMS inbox
//   (address/body/date, newest first, limit from Dart), returned as a
//   list of maps {sender, body, dateMillis}; failures report a
//   channel error, never throw. Without READ_SMS the empty list is
//   returned — the Dart side keeps its own "permission needed" flow.
// - startSmsListening: registers a RECEIVE_SMS-guarded receiver that
//   forwards incoming messages to Dart as onIncomingSms invokes.
//   Returns false when RECEIVE_SMS is missing, so Dart keeps the app
//   on the inbox re-scan path. Repeated calls are no-ops.
// - stopSmsListening: unregisters the receiver.

package com.paradise.paradise

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.provider.Telephony
import androidx.core.content.ContextCompat
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/** Android-side bridge for SMS inbox reading and live listening. */
object ParadiseSmsChannel {

    private const val CHANNEL_NAME = "paradise/android/sms"

    private var smsChannel: MethodChannel? = null
    private var smsReceiver: BroadcastReceiver? = null
    private var appContext: Context? = null

    /**
     * Registers the `paradise/android/sms` channel on [flutterEngine].
     * Call from MainActivity.configureFlutterEngine. [context] is used
     * only for permission checks and receiver registration.
     */
    fun register(flutterEngine: FlutterEngine, context: Context) {
        appContext = context.applicationContext
        val channel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CHANNEL_NAME
        )
        smsChannel = channel
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "readSmsInbox" -> readSmsInbox(
                    call.argument<Int>("limit") ?: 500,
                    (call.argument<Number>("beforeDateMillis"))?.toLong(),
                    result
                )
                "startSmsListening" -> startSmsListening(result)
                "stopSmsListening" -> {
                    stopSmsListening()
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
    }

    /** Unregisters the receiver and drops the channel reference. */
    fun unregister() {
        stopSmsListening()
        smsChannel?.setMethodCallHandler(null)
        smsChannel = null
        appContext = null
    }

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
        try {
            if (!hasPermission(android.Manifest.permission.READ_SMS)) {
                result.success(emptyList<Map<String, Any>>())
                return
            }
            val context = appContext
                ?: run {
                    result.success(emptyList<Map<String, Any>>())
                    return
                }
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
            result.success(rows)
        } catch (e: Exception) {
            result.error("smsReadFailed", e.message ?: "inbox read failed", null)
        }
    }

    /**
     * Registers the incoming-SMS receiver. Returns false when the
     * RECEIVE_SMS permission is missing so Dart keeps the app on the
     * inbox re-scan path. Repeated calls are no-ops.
     */
    private fun startSmsListening(result: MethodChannel.Result) {
        try {
            if (smsReceiver != null) {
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
                    smsChannel?.invokeMethod(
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
            result.success(true)
        } catch (e: Exception) {
            result.error("smsListenFailed", e.message ?: "listening failed", null)
        }
    }

    /** Unregisters the incoming-SMS receiver when it is active. */
    private fun stopSmsListening() {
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
