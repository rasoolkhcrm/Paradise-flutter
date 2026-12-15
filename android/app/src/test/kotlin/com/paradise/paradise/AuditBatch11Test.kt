// JVM unit tests for audit batch 11 (Low): manufacturer
// autostart ordering, launch-target validation, and the
// banned-word defence on every notification field.
package com.paradise.paradise

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class AuditBatch11Test {

    @Test
    fun `manufacturer candidates come first`() {
        val ordered = AutoStartIntents.orderedFor("Xiaomi")
        assertTrue(ordered.isNotEmpty())
        assertEquals("xiaomi", ordered.first().manufacturer)
        // Every candidate is still present as a fallback.
        assertEquals(
            AutoStartIntents.CANDIDATES.size,
            ordered.size
        )
    }

    @Test
    fun `unknown manufacturer still gets every candidate`() {
        val ordered = AutoStartIntents.orderedFor("SomeBrand")
        assertEquals(AutoStartIntents.CANDIDATES.size, ordered.size)
    }

    @Test
    fun `only own notification action and target pairs validate`() {
        assertEquals(
            "add_reason",
            ServiceNotificationLogic.validatedLaunchTarget(
                "com.paradise.paradise.OPEN_ADD_REASON",
                "add_reason"
            )
        )
        // Bare extra from a foreign app: no action, ignored.
        assertNull(
            ServiceNotificationLogic.validatedLaunchTarget(
                null,
                "add_reason"
            )
        )
        // Mismatched action/target pair: ignored.
        assertNull(
            ServiceNotificationLogic.validatedLaunchTarget(
                "com.paradise.paradise.OPEN_SYNC",
                "add_reason"
            )
        )
        // Unknown target: ignored even with a minted-looking action.
        assertNull(
            ServiceNotificationLogic.validatedLaunchTarget(
                "com.paradise.paradise.OPEN_SETTINGS",
                "settings"
            )
        )
    }

    @Test
    fun `banned word is stripped from every pushed field`() {
        val banned = ServiceNotificationLogic.BANNED_WORD
        val data = ServiceNotificationLogic.fromArguments(
            mapOf(
                "title" to "عنوان $banned",
                "body" to "بدنه $banned",
                "status" to "وضعیت $banned",
                "warning" to "هشدار $banned",
                "dollar" to "دلار $banned",
                "gold" to "طلا $banned"
            )
        )
        for (field in listOf(
            data.title, data.body, data.status,
            data.warning ?: "", data.dollarChip ?: "",
            data.goldChip ?: ""
        )) {
            assertFalse(field.contains(banned))
        }
    }
}
