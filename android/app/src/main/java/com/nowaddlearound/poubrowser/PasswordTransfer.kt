package com.nowaddlearound.poubrowser

import org.json.JSONArray
import org.json.JSONObject
import java.nio.CharBuffer
import java.security.SecureRandom
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.PBEKeySpec
import javax.crypto.spec.SecretKeySpec

internal object PasswordTransfer {
    const val FILE_NAME = "PouBrowser-Passworttransfer.json"
    const val MIN_PASSWORD_LENGTH = 12
    const val MAX_ROWS = 3000
    const val MAX_PLAINTEXT = 8 * 1024 * 1024
    const val MAX_FILE_BYTES = 16 * 1024 * 1024
    const val FORMAT_ID = "PouBrowser-PasswordTransfer"
    const val VERSION = 1
    const val ITERATIONS = 600_000
    const val AAD = "PouBrowser passwordTransfer v1"

    fun export(logins: List<VaultLogin>, passphrase: CharArray): ByteArray {
        require(logins.size in 1..MAX_ROWS && Character.codePointCount(passphrase, 0, passphrase.size) >= MIN_PASSWORD_LENGTH)
        val salt = ByteArray(16).apply { SecureRandom().nextBytes(this) }
        val key = deriveKey(passphrase, salt, ITERATIONS)
        try {
            val rows = JSONArray()
            for (login in logins) {
                require(VaultLogin.fromInput(login.origin, login.user, login.password) == login)
                rows.put(JSONObject().put("origin", login.origin).put("user", login.user).put("password", login.password))
            }
            val plain = rows.toString().toByteArray(Charsets.UTF_8)
            try {
                require(plain.size <= MAX_PLAINTEXT)
                val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"))
                require(cipher.iv.size == 12)
                cipher.updateAAD(AAD.toByteArray(Charsets.UTF_8))
                val encoder = Base64.getEncoder()
                return JSONObject().put("format", FORMAT_ID).put("version", VERSION)
                    .put("passwords", JSONObject()
                        .put("salt", encoder.encodeToString(salt))
                        .put("data", encoder.encodeToString(cipher.iv + cipher.doFinal(plain))))
                    .toString().toByteArray(Charsets.UTF_8)
            } finally {
                plain.fill(0)
            }
        } finally {
            key.fill(0)
        }
    }

    internal fun deriveKey(passphrase: CharArray, salt: ByteArray, iterations: Int): ByteArray {
        require(passphrase.isNotEmpty() && Charsets.UTF_8.newEncoder().canEncode(CharBuffer.wrap(passphrase)))
        val spec = PBEKeySpec(passphrase, salt, iterations, 256)
        return try {
            SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(spec).encoded
        } finally {
            spec.clearPassword()
        }
    }
}
