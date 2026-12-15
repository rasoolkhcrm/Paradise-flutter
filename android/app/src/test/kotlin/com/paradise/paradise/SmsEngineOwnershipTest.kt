// JVM unit tests for the pure SMS engine ownership and
// background run scheduling logic (audit F-03/F-04): neither
// engine can unregister the other's listener, live listening is
// UI-only, uiAlive reflects reality, and a start request during
// a background run queues exactly one re-run. No Android runtime
// needed; CI runs these with testDebugUnitTest.
package com.paradise.paradise

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class SmsChannelOwnershipTest {

    private fun uiListening(): SmsChannelOwnership {
        val ownership = SmsChannelOwnership()
        ownership.register(SmsEngineOwner.UI)
        assertTrue(ownership.mayStartListening(SmsEngineOwner.UI))
        ownership.markListening(SmsEngineOwner.UI)
        return ownership
    }

    @Test
    fun `uiAlive is false until the UI listener actually registers`() {
        val ownership = SmsChannelOwnership()
        assertFalse(ownership.isUiListening())
        // Activity/engine exists but Dart has not registered the
        // live receiver yet (locked, or registration failed):
        // the manifest receiver must not stand down.
        ownership.register(SmsEngineOwner.UI)
        assertFalse(ownership.isUiListening())
        ownership.markListening(SmsEngineOwner.UI)
        assertTrue(ownership.isUiListening())
    }

    @Test
    fun `background finish cannot unregister the UI listener`() {
        val ownership = uiListening()
        // Owner opens the app while the background engine runs,
        // then the background engine finishes and unregisters.
        ownership.register(SmsEngineOwner.BACKGROUND)
        val tearDownReceiver =
            ownership.unregister(SmsEngineOwner.BACKGROUND)
        assertFalse(tearDownReceiver)
        assertTrue(ownership.isUiListening())
        assertTrue(ownership.isRegistered(SmsEngineOwner.UI))
        assertFalse(ownership.isRegistered(SmsEngineOwner.BACKGROUND))
    }

    @Test
    fun `UI close cannot unregister the background registration`() {
        val ownership = SmsChannelOwnership()
        ownership.register(SmsEngineOwner.BACKGROUND)
        ownership.register(SmsEngineOwner.UI)
        ownership.markListening(SmsEngineOwner.UI)
        // UI closes: only its own receiver tears down; the
        // background engine keeps its channel registration.
        assertTrue(ownership.unregister(SmsEngineOwner.UI))
        assertFalse(ownership.isUiListening())
        assertTrue(ownership.isRegistered(SmsEngineOwner.BACKGROUND))
    }

    @Test
    fun `background engine can never hold the live receiver`() {
        val ownership = SmsChannelOwnership()
        ownership.register(SmsEngineOwner.BACKGROUND)
        assertFalse(
            ownership.mayStartListening(SmsEngineOwner.BACKGROUND)
        )
        ownership.markListening(SmsEngineOwner.BACKGROUND)
        assertFalse(ownership.isListening(SmsEngineOwner.BACKGROUND))
        assertFalse(ownership.isUiListening())
    }

    @Test
    fun `background stop cannot stop the UI listener`() {
        val ownership = uiListening()
        ownership.register(SmsEngineOwner.BACKGROUND)
        assertFalse(ownership.stopListening(SmsEngineOwner.BACKGROUND))
        assertTrue(ownership.isUiListening())
        // The owner itself can stop.
        assertTrue(ownership.stopListening(SmsEngineOwner.UI))
        assertFalse(ownership.isUiListening())
    }

    @Test
    fun `unregistering a never-registered owner is a no-op`() {
        val ownership = uiListening()
        assertFalse(ownership.unregister(SmsEngineOwner.BACKGROUND))
        assertTrue(ownership.isUiListening())
        assertTrue(ownership.anyRegistered())
    }

    @Test
    fun `interleaved register and unregister keeps the survivor`() {
        val ownership = SmsChannelOwnership()
        // Background starts first (app dead), UI opens, UI
        // listener registers, background finishes, UI closes,
        // background starts again.
        ownership.register(SmsEngineOwner.BACKGROUND)
        ownership.register(SmsEngineOwner.UI)
        ownership.markListening(SmsEngineOwner.UI)
        assertFalse(ownership.unregister(SmsEngineOwner.BACKGROUND))
        assertTrue(ownership.isUiListening())
        assertTrue(ownership.unregister(SmsEngineOwner.UI))
        assertFalse(ownership.anyRegistered())
        ownership.register(SmsEngineOwner.BACKGROUND)
        assertTrue(ownership.isRegistered(SmsEngineOwner.BACKGROUND))
        assertFalse(ownership.isUiListening())
    }
}

class BackgroundSmsRunSchedulerTest {

    @Test
    fun `first request starts, finish goes idle`() {
        val scheduler = BackgroundSmsRunScheduler()
        assertFalse(scheduler.isRunning())
        assertEquals(
            BackgroundSmsRunScheduler.Request.START,
            scheduler.requestRun()
        )
        assertTrue(scheduler.isRunning())
        assertFalse(scheduler.finishRun())
        assertFalse(scheduler.isRunning())
    }

    @Test
    fun `request during a run queues exactly one re-run`() {
        val scheduler = BackgroundSmsRunScheduler()
        scheduler.requestRun()
        // SMS arrives during the run, then another: both
        // coalesce into one queued re-run.
        assertEquals(
            BackgroundSmsRunScheduler.Request.QUEUED,
            scheduler.requestRun()
        )
        assertEquals(
            BackgroundSmsRunScheduler.Request.QUEUED,
            scheduler.requestRun()
        )
        assertTrue(scheduler.isRerunQueued())
        // Finish starts the re-run; no further queue behind it.
        assertTrue(scheduler.finishRun())
        assertTrue(scheduler.isRunning())
        assertFalse(scheduler.isRerunQueued())
        assertFalse(scheduler.finishRun())
        assertFalse(scheduler.isRunning())
    }

    @Test
    fun `consecutive re-runs are bounded`() {
        val scheduler = BackgroundSmsRunScheduler(
            maxConsecutiveRuns = 3
        )
        scheduler.requestRun()
        repeat(2) {
            scheduler.requestRun()
            assertTrue(scheduler.finishRun())
        }
        // Third consecutive run: a queued request is dropped
        // instead of looping forever (nothing is lost — the
        // checkpoint only advances after apply).
        scheduler.requestRun()
        assertFalse(scheduler.finishRun())
        assertFalse(scheduler.isRunning())
        // A fresh request after going idle starts again.
        assertEquals(
            BackgroundSmsRunScheduler.Request.START,
            scheduler.requestRun()
        )
    }

    @Test
    fun `finish while idle is a no-op`() {
        val scheduler = BackgroundSmsRunScheduler()
        assertFalse(scheduler.finishRun())
        assertFalse(scheduler.isRunning())
    }
}
