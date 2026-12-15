// JVM unit tests for the pure persistent-notification logic
// (R-357): the honest offline default, the tap-target choice,
// the stored-card restore rules (including the banned-word
// guard) and the channel-argument parsing. No Android runtime
// needed; CI runs these with testDebugUnitTest.
package com.paradise.paradise

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ServiceNotificationLogicTest {

    @Test
    fun `default card is the honest offline line`() {
        val data = ServiceNotificationLogic.DEFAULT_DATA
        assertEquals("آفلاین", data.title)
        assertTrue(data.body.startsWith("آفلاین"))
        assertFalse(data.connected)
        assertEquals(0, data.pendingCount)
        assertNull(data.warning)
        assertNull(data.dollarChip)
        assertNull(data.goldChip)
    }

    @Test
    fun `default card never carries the banned word`() {
        val data = ServiceNotificationLogic.DEFAULT_DATA
        assertFalse(data.title.contains(ServiceNotificationLogic.BANNED_WORD))
        assertFalse(data.body.contains(ServiceNotificationLogic.BANNED_WORD))
        assertFalse(data.status.contains(ServiceNotificationLogic.BANNED_WORD))
    }

    @Test
    fun `body tap goes to add-reason only while transactions pend`() {
        assertEquals(
            ServiceNotificationLogic.TARGET_ADD_REASON,
            ServiceNotificationLogic.bodyTarget(1)
        )
        assertEquals(
            ServiceNotificationLogic.TARGET_ADD_REASON,
            ServiceNotificationLogic.bodyTarget(5)
        )
        assertEquals(
            ServiceNotificationLogic.TARGET_BANK_SMS,
            ServiceNotificationLogic.bodyTarget(0)
        )
    }

    @Test
    fun `restore with nothing stored gives the offline default`() {
        val restored = ServiceNotificationLogic.restoreData(
            title = null,
            body = null,
            status = null,
            warning = null,
            dollarChip = null,
            goldChip = null,
            connected = false,
            pendingCount = 0
        )
        assertEquals(ServiceNotificationLogic.DEFAULT_DATA, restored)
    }

    @Test
    fun `restore of an old title-body card uses body as status`() {
        val restored = ServiceNotificationLogic.restoreData(
            title = "متصل",
            body = "متصل — همگام است",
            status = null,
            warning = null,
            dollarChip = null,
            goldChip = null,
            connected = true,
            pendingCount = 2
        )
        assertEquals("متصل", restored.title)
        assertEquals("متصل — همگام است", restored.status)
        assertTrue(restored.connected)
        assertEquals(2, restored.pendingCount)
    }

    @Test
    fun `restore never resurrects a card carrying the banned word`() {
        val byTitle = ServiceNotificationLogic.restoreData(
            title = "سوپابیس متصل",
            body = "بدنه",
            status = null,
            warning = null,
            dollarChip = null,
            goldChip = null,
            connected = true,
            pendingCount = 0
        )
        assertEquals(ServiceNotificationLogic.DEFAULT_DATA, byTitle)
        val byBody = ServiceNotificationLogic.restoreData(
            title = "متصل",
            body = "اتصال سوپابیس برقرار است",
            status = null,
            warning = null,
            dollarChip = null,
            goldChip = null,
            connected = true,
            pendingCount = 0
        )
        assertEquals(ServiceNotificationLogic.DEFAULT_DATA, byBody)
    }

    @Test
    fun `channel arguments parse with the historical defaults`() {
        val data = ServiceNotificationLogic.fromArguments(
            mapOf(
                "title" to "متصل",
                "body" to "دو تراکنش جدید",
                "warning" to "سررسید نزدیک است",
                "dollar" to "دلار ۱۰۰",
                "connected" to true,
                "pending" to 2
            )
        )
        assertEquals("متصل", data.title)
        assertEquals("دو تراکنش جدید", data.body)
        // Missing status falls back to the body.
        assertEquals("دو تراکنش جدید", data.status)
        assertEquals("سررسید نزدیک است", data.warning)
        assertEquals("دلار ۱۰۰", data.dollarChip)
        assertNull(data.goldChip)
        assertTrue(data.connected)
        assertEquals(2, data.pendingCount)
    }

    @Test
    fun `missing or wrong-typed arguments never crash parsing`() {
        val empty = ServiceNotificationLogic.fromArguments(emptyMap())
        assertEquals("پارادایس", empty.title)
        assertEquals("", empty.body)
        assertFalse(empty.connected)
        assertEquals(0, empty.pendingCount)

        val wrongTypes = ServiceNotificationLogic.fromArguments(
            mapOf(
                "title" to 42,
                "connected" to "yes",
                "pending" to "three"
            )
        )
        assertEquals("پارادایس", wrongTypes.title)
        assertFalse(wrongTypes.connected)
        assertEquals(0, wrongTypes.pendingCount)
    }

    @Test
    fun `alert ids are distinct per kind and item (F-35)`() {
        val dueA = ServiceNotificationLogic.alertNotificationId("due", "obl-1")
        val dueB = ServiceNotificationLogic.alertNotificationId("due", "obl-2")
        val txA = ServiceNotificationLogic.alertNotificationId(
            "transaction",
            "obl-1"
        )
        assertTrue(dueA != dueB)
        assertTrue(dueA != txA)
        // Stable for the same item; legacy id without an item.
        assertEquals(
            dueA,
            ServiceNotificationLogic.alertNotificationId("due", "obl-1")
        )
        assertEquals(
            4,
            ServiceNotificationLogic.alertNotificationId("due", null)
        )
    }

    @Test
    fun `alert targets deep-link by kind (F-35)`() {
        assertEquals(
            "obligations",
            ServiceNotificationLogic.alertTarget("due")
        )
        assertEquals("sync", ServiceNotificationLogic.alertTarget("sync"))
        assertEquals(
            "bank_sms",
            ServiceNotificationLogic.alertTarget("transaction")
        )
    }

    @Test
    fun `service card posts only through a live service (F-35)`() {
        assertTrue(ServiceNotificationLogic.shouldPostServiceCard(true))
        assertFalse(ServiceNotificationLogic.shouldPostServiceCard(false))
    }
}
