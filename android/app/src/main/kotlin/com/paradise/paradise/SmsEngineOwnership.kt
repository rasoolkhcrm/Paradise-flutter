// Pure SMS engine ownership + background run scheduling logic
// (audit F-03/F-04): who owns the process-wide SMS channel, who
// may hold the live incoming-SMS receiver, and when a background
// run must be queued behind the one already running — with NO
// Android imports, so JVM unit tests (android/app/src/test)
// cover it in CI without a device. ParadiseSmsChannel and
// BackgroundSmsEngine keep only the Android objects around this
// logic.
//
// The defect this replaces (F-04): ParadiseSmsChannel was a
// single set of fields (one channel, one receiver, one context)
// that register()/unregister() overwrote unconditionally. The UI
// engine and the background engine share the process, so either
// one finishing unregistered the other's channel and killed its
// live listener, while MainActivity.uiAlive stayed true and the
// manifest receiver also did nothing: monitoring silently dead
// until process restart, with the card still claiming it.

package com.paradise.paradise

/** The two Flutter engines that can register the SMS channel. */
enum class SmsEngineOwner {
    /** The UI engine (MainActivity). The only owner allowed to
     * hold the live incoming-SMS receiver. */
    UI,

    /** The background engine (BackgroundSmsEngine). It reads the
     * inbox through the channel; it must never receive live SMS
     * deliveries and never unregister the UI's listener. */
    BACKGROUND
}

/**
 * Owner-aware registration state for the SMS channel.
 *
 * Rules:
 * - Each owner registers/unregisters only itself; unregistering
 *   one owner never disturbs the other.
 * - Only [SmsEngineOwner.UI] may start live listening; a
 *   background start request is refused, so a live SMS can never
 *   be delivered into the background isolate.
 * - Only the listening owner may stop listening.
 * - [isUiListening] is the honest "the in-app listener owns
 *   incoming SMS" signal the manifest receiver gates on: true
 *   only while the UI owner is registered AND its receiver is
 *   actually registered — never merely because the activity
 *   exists.
 *
 * All methods are synchronized: registration happens on the main
 * thread, but the manifest receiver and the watchdog can read or
 * finish from other threads.
 */
class SmsChannelOwnership {

    private val registered = mutableSetOf<SmsEngineOwner>()
    private var listeningOwner: SmsEngineOwner? = null

    /** Registers [owner]. Re-registering the same owner (engine
     * recreated) replaces its channel; its listening state is
     * kept only if it was already listening, and the caller
     * re-registers the Android receiver as needed. */
    @Synchronized
    fun register(owner: SmsEngineOwner) {
        registered.add(owner)
    }

    /**
     * Unregisters [owner] and only [owner]. Returns true when the
     * caller must tear down the Android live receiver (the
     * unregistering owner was the one listening).
     */
    @Synchronized
    fun unregister(owner: SmsEngineOwner): Boolean {
        registered.remove(owner)
        if (listeningOwner == owner) {
            listeningOwner = null
            return true
        }
        return false
    }

    @Synchronized
    fun isRegistered(owner: SmsEngineOwner): Boolean =
        registered.contains(owner)

    @Synchronized
    fun anyRegistered(): Boolean = registered.isNotEmpty()

    /**
     * Asks to start live listening for [owner]. Returns true when
     * [owner] may hold the receiver (UI owner, registered, nobody
     * else listening); the caller registers the Android receiver
     * and then calls [markListening]. A background request always
     * returns false.
     */
    @Synchronized
    fun mayStartListening(owner: SmsEngineOwner): Boolean {
        if (owner != SmsEngineOwner.UI) return false
        if (!registered.contains(owner)) return false
        return listeningOwner == null || listeningOwner == owner
    }

    /** Records that [owner]'s Android receiver is registered. */
    @Synchronized
    fun markListening(owner: SmsEngineOwner) {
        if (mayStartListening(owner)) {
            listeningOwner = owner
        }
    }

    /**
     * Asks to stop live listening for [owner]. Returns true when
     * [owner] was the listening owner and the caller must tear
     * down the Android receiver. A non-listening owner's stop is
     * a no-op: the background engine can never stop the UI's
     * listener.
     */
    @Synchronized
    fun stopListening(owner: SmsEngineOwner): Boolean {
        if (listeningOwner != owner) return false
        listeningOwner = null
        return true
    }

    @Synchronized
    fun isListening(owner: SmsEngineOwner): Boolean =
        listeningOwner == owner

    /** True only while the UI engine is registered and its live
     * receiver is actually registered (audit F-04). */
    @Synchronized
    fun isUiListening(): Boolean =
        listeningOwner == SmsEngineOwner.UI &&
            registered.contains(SmsEngineOwner.UI)
}

/**
 * Single-run scheduler with a queued re-run for the background
 * SMS engine (audit F-03).
 *
 * Before this, a start request while a run was in flight was
 * silently dropped: an SMS arriving during a run (after that
 * run's sweep had already read the inbox) waited for the next
 * trigger or the next app open. Now the request queues exactly
 * one re-run (further requests coalesce into it), and finishing
 * a run starts the queued re-run immediately.
 *
 * [maxConsecutiveRuns] bounds a pathological loop (e.g. Dart
 * hanging and being watchdog-killed while requests keep
 * arriving): after that many back-to-back runs the queue is
 * dropped and the engine goes idle. Nothing is lost by dropping
 * — the checkpoint only advances after apply, so the next
 * trigger or app open re-delivers whatever is unapplied.
 */
class BackgroundSmsRunScheduler(
    private val maxConsecutiveRuns: Int = 5
) {
    enum class Request {
        /** Idle: the caller starts a run now. */
        START,

        /** A run is in flight: one re-run is queued behind it. */
        QUEUED
    }

    private var running = false
    private var rerunQueued = false
    private var consecutiveRuns = 0

    @Synchronized
    fun requestRun(): Request {
        if (!running) {
            running = true
            consecutiveRuns = 1
            rerunQueued = false
            return Request.START
        }
        rerunQueued = true
        return Request.QUEUED
    }

    /**
     * The current run finished (done, watchdog, or start
     * failure). Returns true when a queued re-run must start
     * immediately; the scheduler stays in the running state.
     * Returns false when the engine goes idle.
     */
    @Synchronized
    fun finishRun(): Boolean {
        if (!running) return false
        if (rerunQueued && consecutiveRuns < maxConsecutiveRuns) {
            rerunQueued = false
            consecutiveRuns++
            return true
        }
        running = false
        rerunQueued = false
        consecutiveRuns = 0
        return false
    }

    @Synchronized
    fun isRunning(): Boolean = running

    @Synchronized
    fun isRerunQueued(): Boolean = rerunQueued
}
