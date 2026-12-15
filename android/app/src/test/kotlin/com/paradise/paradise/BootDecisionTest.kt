package com.paradise.paradise

import org.junit.Assert.assertEquals
import org.junit.Test

/** Boot-restart decision table (audit F-42). */
class BootDecisionTest {
    @Test
    fun `non-boot action is ignored`() {
        assertEquals(
            BootDecision.Action.IGNORE,
            BootDecision.decide(
                isBootCompleted = false,
                backgroundEnabled = true,
                hasSmsPermissions = true,
            ),
        )
    }

    @Test
    fun `before first unlock nothing starts`() {
        assertEquals(
            BootDecision.Action.IGNORE,
            BootDecision.decide(
                isBootCompleted = true,
                backgroundEnabled = false,
                hasSmsPermissions = true,
            ),
        )
    }

    @Test
    fun `revoked SMS permission shows stopped state`() {
        assertEquals(
            BootDecision.Action.SHOW_STOPPED,
            BootDecision.decide(
                isBootCompleted = true,
                backgroundEnabled = true,
                hasSmsPermissions = false,
            ),
        )
    }

    @Test
    fun `all gates pass starts the service`() {
        assertEquals(
            BootDecision.Action.START,
            BootDecision.decide(
                isBootCompleted = true,
                backgroundEnabled = true,
                hasSmsPermissions = true,
            ),
        )
    }
}
