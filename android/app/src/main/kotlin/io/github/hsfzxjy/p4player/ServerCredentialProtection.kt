package io.github.hsfzxjy.p4player

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.security.KeyStore
import java.security.ProviderException
import javax.crypto.BadPaddingException
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

internal object ServerCredentialProtection {
    private const val channelName = "io.github.hsfzxjy.p4player/server-credentials"
    private const val provider = "AndroidKeyStore"
    private const val alias = "p4player.server-credentials.aes.v1"
    private const val transformation = "AES/GCM/NoPadding"
    private const val maxPlaintext = 1024 * 1024
    private const val nonceBytes = 12
    private const val tagBytes = 16
    private val header = byteArrayOf(0x50, 0x34, 0x43, 0x01)
    private val keyLock = Any()

    fun configure(messenger: BinaryMessenger): MethodChannel {
        val queue = messenger.makeBackgroundTaskQueue()
        return MethodChannel(messenger, channelName, StandardMethodCodec.INSTANCE, queue).apply {
            setMethodCallHandler { call, result ->
                val encrypt = when (call.method) {
                    "protect" -> true
                    "unprotect" -> false
                    else -> {
                        result.notImplemented()
                        return@setMethodCallHandler
                    }
                }
                val input = call.arguments as? ByteArray
                val overhead = header.size + nonceBytes + tagBytes
                val validRange = if (encrypt) 1..maxPlaintext else (overhead + 1)..(maxPlaintext + overhead)
                if (input == null || input.size !in validRange) {
                    result.error("invalid_input", null, null)
                    return@setMethodCallHandler
                }

                try {
                    val output = if (encrypt) protect(input) else unprotect(input)
                    try {
                        result.success(output)
                    } finally {
                        // MethodChannel encodes the reply synchronously. Wipe
                        // our plaintext array, not Flutter's immutable reply.
                        if (!encrypt) output.fill(0)
                    }
                } catch (_: InvalidCiphertext) {
                    result.error("invalid_ciphertext", null, null)
                } catch (_: BadPaddingException) {
                    result.error("invalid_ciphertext", null, null)
                } catch (_: MissingKey) {
                    result.error("credentials_key_missing", null, null)
                } catch (error: Exception) {
                    val operation = if (encrypt) "protect" else "unprotect"
                    // Report only the error category, never the message or bytes.
                    Log.w("P4PlayerCredentials", "$operation failed: ${error.javaClass.simpleName}")
                    result.error("credential_protection_unavailable", null, null)
                } finally {
                    if (encrypt) input.fill(0)
                }
            }
        }
    }

    private fun key(create: Boolean): SecretKey = synchronized(keyLock) {
        val store = KeyStore.getInstance(provider).apply { load(null) }
        if (store.containsAlias(alias)) {
            return@synchronized store.getKey(alias, null) as? SecretKey
                ?: throw ProviderException("Unusable credential key")
        }
        if (!create) throw MissingKey()
        val params = KeyGenParameterSpec.Builder(
            alias,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setKeySize(256)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setRandomizedEncryptionRequired(true)
            .build()
        KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, provider).apply { init(params) }
            .generateKey()
    }

    private fun protect(input: ByteArray): ByteArray {
        val cipher = Cipher.getInstance(transformation)
        cipher.init(Cipher.ENCRYPT_MODE, key(create = true))
        val nonce = cipher.iv
        if (nonce == null || nonce.size != nonceBytes) {
            throw ProviderException("Unexpected GCM nonce")
        }
        cipher.updateAAD(header)
        return header + nonce + cipher.doFinal(input)
    }

    private fun unprotect(input: ByteArray): ByteArray {
        if (header.indices.any { input[it] != header[it] }) {
            throw InvalidCiphertext()
        }
        val dataStart = header.size + nonceBytes
        val nonce = input.copyOfRange(header.size, dataStart)
        val cipher = Cipher.getInstance(transformation)
        cipher.init(
            Cipher.DECRYPT_MODE,
            key(create = false),
            GCMParameterSpec(tagBytes * Byte.SIZE_BITS, nonce),
        )
        cipher.updateAAD(header)
        return cipher.doFinal(input, dataStart, input.size - dataStart)
    }

    private class MissingKey : Exception()
    private class InvalidCiphertext : Exception()
}
