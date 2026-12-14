// Pure persistent-notification logic (R-357): the data Dart
// pushes, the honest offline default, the tap-target choice,
// the stored-card restore rules and the channel-argument
// parsing — with NO Android imports, so JVM unit tests
// (android/app/src/test) cover it in CI without a device.
// ParadiseForegroundService keeps only the Android rendering
// and storage around this logic.
//
// Owner rules encoded here: the word «سوپابیس» never appears
// in the notification (a stored card carrying it is never
// restored), the default before any Dart update is the honest
// offline line, and tapping the card goes directly to adding
// the reason when transactions are pending (R-345).

package com.paradise.paradise

/** The structured persistent-notification content Dart
 * pushes (R-345): headline, plain fallback body, live
 * status line, optional warning row and rate chips, and
 * the state behind the tap targets. Built in pure Dart
 * (buildServiceNotificationContent) so no amount or
 * account identifier can appear; the technical service
 * name never appears either (owner order 2026-12-13). */
data class ServiceNotificationData(
    val title: String,
    val body: String,
    val status: String,
    val warning: String?,
    val dollarChip: String?,
    val goldChip: String?,
    val connected: Boolean,
    val pendingCount: Int
)

object ServiceNotificationLogic {

    /** Deep-link target: open the Bank SMS review page
     * (the transactions view, «مشاهده»). */
    const val TARGET_BANK_SMS = "bank_sms"

    /** Deep-link target (R-345): open the Bank SMS review
     * page with the reason sheet for the newest pending
     * transaction already up (card body / «ثبت دلیل»). */
    const val TARGET_ADD_REASON = "add_reason"

    /** Default text before any Dart update: the honest offline
     * line. The old "running" text is gone by owner order
     * (R-244) and must never come back. The title is the
     * status headline (R-250), not a repeated app name. */
    const val DEFAULT_TITLE = "آفلاین"
    const val DEFAULT_BODY = "به‌محض اتصال همگام می‌شود"

    /** The technical service name the owner banned from the
     * notification (R-345). */
    const val BANNED_WORD = "سوپابیس"

    /** Default content before any Dart update: the honest
     * offline card. The old "running" text is gone by owner
     * order (R-244) and must never come back. */
    val DEFAULT_DATA = ServiceNotificationData(
        title = DEFAULT_TITLE,
        body = "$DEFAULT_TITLE — $DEFAULT_BODY",
        status = "$DEFAULT_TITLE — $DEFAULT_BODY",
        warning = null,
        dollarChip = null,
        goldChip = null,
        connected = false,
        pendingCount = 0
    )

    /** Tap target for the card body (R-345): straight to the
     * add-reason flow while transactions wait for a reason,
     * otherwise the transactions view. */
    fun bodyTarget(pendingCount: Int): String =
        if (pendingCount > 0) TARGET_ADD_REASON else TARGET_BANK_SMS

    /** Restores the stored card from its persisted fields, or
     * the honest offline default when nothing was stored yet
     * (no title) or the stored card carries the banned word.
     * A card stored by an older version (title/body only)
     * restores with the body as its status line. */
    fun restoreData(
        title: String?,
        body: String?,
        status: String?,
        warning: String?,
        dollarChip: String?,
        goldChip: String?,
        connected: Boolean,
        pendingCount: Int
    ): ServiceNotificationData {
        if (title == null) return DEFAULT_DATA
        val safeBody = body ?: DEFAULT_BODY
        if (title.contains(BANNED_WORD) || safeBody.contains(BANNED_WORD)) {
            return DEFAULT_DATA
        }
        return ServiceNotificationData(
            title = title,
            body = safeBody,
            status = status ?: safeBody,
            warning = warning,
            dollarChip = dollarChip,
            goldChip = goldChip,
            connected = connected,
            pendingCount = pendingCount
        )
    }

    /** Parses the updateServiceNotification channel arguments
     * into the card data, with the same defaults the channel
     * always applied: a missing title falls back to the app
     * name, a missing status to the body. Wrong-typed values
     * read as missing instead of crashing the channel. */
    fun fromArguments(arguments: Map<String, Any?>): ServiceNotificationData {
        fun text(key: String): String? = arguments[key] as? String
        val body = text("body") ?: ""
        return ServiceNotificationData(
            title = text("title") ?: "پارادایس",
            body = body,
            status = text("status") ?: body,
            warning = text("warning"),
            dollarChip = text("dollar"),
            goldChip = text("gold"),
            connected = arguments["connected"] as? Boolean ?: false,
            pendingCount = (arguments["pending"] as? Number)?.toInt() ?: 0
        )
    }
}
