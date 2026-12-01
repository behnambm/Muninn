package com.muninn.noise

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Persists the phone's long-term X25519 identity with the private half wrapped by an Android
 * Keystore AES-256-GCM key. The raw private key exists only transiently inside the Noise handshake.
 */
class NoiseIdentityStore(context: Context) {
    private val prefs = context.getSharedPreferences("noise-identity", Context.MODE_PRIVATE)

    data class Identity(val privateKey: ByteArray, val publicKey: ByteArray)

    private val wrapKey: SecretKey by lazy {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(WRAP_ALIAS, null) as? SecretKey) ?: KeyGenerator.getInstance(
            KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore"
        ).run {
            init(
                KeyGenParameterSpec.Builder(WRAP_ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .setKeySize(256)
                    .build()
            )
            generateKey()
        }
    }

    /** Load the stored identity, or generate + persist one exactly once. Null on Keystore/storage failure. */
    fun loadOrCreate(): Identity? {
        return try {
            val storedPrivate = prefs.getString(KEY_WRAPPED_PRIVATE, null)
            val storedPublic = prefs.getString(KEY_PUBLIC, null)
            if (storedPrivate != null && storedPublic != null) {
                val publicKey = Base64.decode(storedPublic, Base64.NO_WRAP)
                val identity = Identity(unwrap(storedPrivate), publicKey)
                if (identity.privateKey.size != 32 || identity.publicKey.size != 32) return null
                identity
            } else {
                val (privateKey, publicKey) = NoiseBridge.generateIdentity()
                val wrapped = wrap(privateKey)
                privateKey.fill(0)
                prefs.edit()
                    .putString(KEY_WRAPPED_PRIVATE, wrapped)
                    .putString(KEY_PUBLIC, Base64.encodeToString(publicKey, Base64.NO_WRAP))
                    .commit()
                Identity(unwrap(wrapped), publicKey)
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun wrap(privateKey: ByteArray): String {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, wrapKey)
        val ciphertext = cipher.doFinal(privateKey)
        val encoded = Base64.encodeToString(cipher.iv, Base64.NO_WRAP) + ":" +
            Base64.encodeToString(ciphertext, Base64.NO_WRAP)
        return encoded
    }

    private fun unwrap(encoded: String): ByteArray {
        val (ivText, cipherText) = encoded.split(':', limit = 2)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, wrapKey, GCMParameterSpec(128, Base64.decode(ivText, Base64.NO_WRAP)))
        return cipher.doFinal(Base64.decode(cipherText, Base64.NO_WRAP))
    }

    private companion object {
        const val WRAP_ALIAS = "muninn-noise-identity-wrap"
        const val KEY_WRAPPED_PRIVATE = "wrapped_private"
        const val KEY_PUBLIC = "public"
    }
}
