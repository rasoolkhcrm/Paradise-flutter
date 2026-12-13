// Paradise crypto channel — Android side (R-343).
//
// MethodChannel `paradise/android/crypto`: native
// PBKDF2-HMAC-SHA256 for the PIN unlock. Verifying the PIN costs
// 600,000 iterations on purpose (OWASP target, R-314); pure Dart
// needed ~2 seconds for that on the owner's phone, while
// javax.crypto does the identical computation in a few hundred
// milliseconds. The output is deterministic (RFC 8018), so the
// derived bytes match the pure-Dart reference in
// lib/auth/pin_auth.dart exactly and every stored PIN record
// verifies unchanged.
//
// Methods:
// - pbkdf2Sha256 {password: ByteArray, salt: ByteArray,
//   iterations: Int, keyLength: Int} -> ByteArray (keyLength
//   bytes). The password bytes are always ASCII digits (the
//   normalized PIN), so widening each byte to a char for
//   PBEKeySpec cannot differ from the Dart UTF-8 encoding.
//   "PBKDF2WithHmacSHA256" needs API 26+; on older Android the
//   call errors and Dart falls back to its pure-Dart isolate, so
//   unlocking works (slower) on every version.
//
// The derivation runs on a background thread; the result is
// posted back on the main looper, as MethodChannel replies must
// be delivered on the platform thread.
//
// WIRING: MainActivity (same package) calls
// `ParadiseCryptoChannel.register(flutterEngine)` inside
// `configureFlutterEngine`, and `ParadiseCryptoChannel.unregister()`
// in `onDestroy`.

package com.paradise.paradise

import android.os.Handler
import android.os.Looper
import java.util.concurrent.Executors
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.PBEKeySpec
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/** Android-side bridge for native PBKDF2 (PIN unlock, R-343). */
object ParadiseCryptoChannel {

    private const val CHANNEL_NAME = "paradise/android/crypto"

    private var cryptoChannel: MethodChannel? = null

    /** Single background thread for derivations: unlock attempts
     * are one at a time by design (the lockout serializes them),
     * and the platform thread must never block on 600,000
     * iterations. Recreated on every register. */
    private var executor = Executors.newSingleThreadExecutor()

    private val mainHandler = Handler(Looper.getMainLooper())

    /**
     * Registers the `paradise/android/crypto` channel on
     * [flutterEngine]. Call from MainActivity.configureFlutterEngine.
     */
    fun register(flutterEngine: FlutterEngine) {
        if (executor.isShutdown) {
            executor = Executors.newSingleThreadExecutor()
        }
        val channel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CHANNEL_NAME
        )
        cryptoChannel = channel
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "pbkdf2Sha256" -> {
                    val password = call.argument<ByteArray>("password")
                    val salt = call.argument<ByteArray>("salt")
                    val iterations = call.argument<Int>("iterations")
                    val keyLength = call.argument<Int>("keyLength")
                    if (password == null || salt == null ||
                        iterations == null || keyLength == null ||
                        iterations < 1 || keyLength < 1
                    ) {
                        result.error(
                            "badArguments",
                            "pbkdf2Sha256 needs password, salt, " +
                                "iterations and keyLength",
                            null
                        )
                    } else {
                        executor.execute {
                            try {
                                val derived = pbkdf2Sha256(
                                    password, salt, iterations, keyLength
                                )
                                mainHandler.post { result.success(derived) }
                            } catch (e: Exception) {
                                // Includes NoSuchAlgorithmException
                                // below API 26: Dart falls back to
                                // its pure-Dart implementation.
                                mainHandler.post {
                                    result.error(
                                        "pbkdf2Failed",
                                        e.message ?: "PBKDF2 failed",
                                        null
                                    )
                                }
                            }
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    /** Detaches the channel and stops the derivation thread.
     * Call from MainActivity.onDestroy. */
    fun unregister() {
        cryptoChannel?.setMethodCallHandler(null)
        cryptoChannel = null
        executor.shutdown()
    }

    /** PBKDF2-HMAC-SHA256 through javax.crypto. [keyLength] is
     * in bytes; PBEKeySpec wants bits. The password copy inside
     * the spec is cleared after use. */
    private fun pbkdf2Sha256(
        password: ByteArray,
        salt: ByteArray,
        iterations: Int,
        keyLength: Int
    ): ByteArray {
        // Bytes widen to chars 1:1: the PIN is ASCII digits only,
        // so this is the same byte sequence Dart hashed.
        val passwordChars = CharArray(password.size) { i ->
            (password[i].toInt() and 0xFF).toChar()
        }
        val spec = PBEKeySpec(
            passwordChars, salt, iterations, keyLength * 8
        )
        try {
            val factory =
                SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256")
            return factory.generateSecret(spec).encoded
        } finally {
            spec.clearPassword()
            passwordChars.fill('\u0000')
        }
    }
}
