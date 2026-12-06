package com.nowaddlearound.poubrowser

import android.util.JsonReader
import android.util.JsonToken
import java.io.InputStreamReader
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/** Reads exact-origin credentials from a PouBrowser transfer or Apple sync file. */
internal object EncryptedPasswordImport {
    private const val NONCE_BYTES = 12
    private const val TAG_BYTES = 16
    private const val MAX_BOX = PasswordTransfer.MAX_PLAINTEXT + NONCE_BYTES + TAG_BYTES
    private const val MAX_ENCODED_BOX = (MAX_BOX + 2) / 3 * 4

    enum class Format(val iterations: Int, val aad: String) {
        APPLE_SYNC(200_000, "PouBrowser originPasswords v1"),
        TRANSFER(PasswordTransfer.ITERATIONS, PasswordTransfer.AAD);

        fun credential(address: String, user: String, password: String): VaultLogin? {
            val authority = address.substringAfter("://", "")
            if (address != address.trim() || authority.any { it in "/?#@" }) return null
            val login = VaultLogin.fromInput(address, user, password) ?: return null
            if (address == login.origin) return login
            // Apple preserves IPv6 spelling. Never equate it with an IPv4 address.
            if (!authority.startsWith('[') || !login.origin.startsWith("https://[") || !address.startsWith("https://")) return null
            if (this == APPLE_SYNC) return login
            val host = authority.substringBefore(']').drop(1)
            return login.takeIf {
                host.all { it in "0123456789abcdefABCDEF:." } && address.substringAfter(']') == login.origin.substringAfter(']')
            }
        }
    }

    class Envelope(private val encodedSalt: String, private val encodedBox: String, private val format: Format) {
        fun decrypt(passphrase: CharArray): ByteArray {
            require(encodedSalt.length == 24 && encodedBox.length <= MAX_ENCODED_BOX)
            val salt = Base64.getDecoder().decode(encodedSalt)
            val box = Base64.getDecoder().decode(encodedBox)
            require(salt.size == 16 && box.size in (NONCE_BYTES + TAG_BYTES)..MAX_BOX)
            val key = PasswordTransfer.deriveKey(passphrase, salt, format.iterations)
            return try {
                val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, box, 0, NONCE_BYTES))
                cipher.updateAAD(format.aad.toByteArray(Charsets.UTF_8))
                cipher.doFinal(box, NONCE_BYTES, box.size - NONCE_BYTES)
            } finally {
                key.fill(0)
            }
        }

        fun unlock(passphrase: CharArray): PasswordCsv.Preview {
            val plain = decrypt(passphrase)
            return try {
                credentials(plain, format)
            } finally {
                plain.fill(0)
            }
        }
    }

    fun readAppleSync(bytes: ByteArray): Envelope? {
        require(bytes.size <= SyncMerge.MAX_FILE_BYTES)
        return reader(bytes).use { json ->
            var version = false
            var hasParts = false
            var envelope: Envelope? = null
            json.fields { name ->
                when (name) {
                    "format" -> version = json.number() == 1.0
                    "parts" -> {
                        hasParts = true
                        json.fields(unique = false) { key ->
                            if (key == "originPasswords") {
                                require(envelope == null)
                                envelope = json.envelope(Format.APPLE_SYNC)
                            } else json.skipBounded()
                        }
                    }
                    else -> json.skipBounded()
                }
            }
            require(version && hasParts && json.peek() == JsonToken.END_DOCUMENT)
            envelope
        }
    }

    fun readTransfer(bytes: ByteArray): Envelope {
        require(bytes.size <= PasswordTransfer.MAX_FILE_BYTES)
        return reader(bytes).use { json ->
            var matches = false
            var version = false
            var envelope: Envelope? = null
            json.fields { name ->
                when (name) {
                    "format" -> matches = json.text() == PasswordTransfer.FORMAT_ID
                    "version" -> {
                        require(json.peek() == JsonToken.NUMBER)
                        version = json.nextString() == PasswordTransfer.VERSION.toString()
                    }
                    "passwords" -> envelope = json.envelope(Format.TRANSFER)
                    else -> json.skipBounded()
                }
            }
            require(matches && version && json.peek() == JsonToken.END_DOCUMENT)
            requireNotNull(envelope)
        }
    }

    private fun JsonReader.envelope(format: Format): Envelope {
        var salt: String? = null
        var box: String? = null
        var stamped = false
        fields { name ->
            when (name) {
                "salt" -> salt = text().takeIf { it.length == 24 }
                "data" -> box = text().takeIf { it.length in 1..MAX_ENCODED_BOX }
                "updated" -> if (format == Format.APPLE_SYNC) {
                    stamped = number().let { it.isFinite() && it > 0 }
                } else skipBounded()
                else -> skipBounded()
            }
        }
        require(format != Format.APPLE_SYNC || stamped)
        return Envelope(requireNotNull(salt), requireNotNull(box), format)
    }

    private fun credentials(bytes: ByteArray, format: Format): PasswordCsv.Preview = reader(bytes).use { json ->
        val entries = mutableListOf<VaultLogin>()
        val identities = mutableSetOf<Pair<String, String>>()
        var count = 0
        var skipped = 0
        var duplicates = 0
        json.beginArray()
        while (json.hasNext()) {
            require(++count <= PasswordTransfer.MAX_ROWS)
            var origin: String? = null
            var user: String? = null
            var password: String? = null
            json.fields { name ->
                when (name) {
                    "origin" -> origin = json.text()
                    "user" -> user = json.text()
                    "password" -> password = json.text()
                    "host" -> throw IllegalArgumentException("Expected an exact-origin credential")
                    else -> json.skipBounded()
                }
            }
            val login = format.credential(requireNotNull(origin), requireNotNull(user), requireNotNull(password))
            if (login == null) skipped++
            else if (identities.add(login.identity)) entries += login
            else duplicates++
        }
        json.endArray()
        require(json.peek() == JsonToken.END_DOCUMENT)
        PasswordCsv.Preview(entries, duplicates, skipped)
    }

    private fun reader(bytes: ByteArray) =
        JsonReader(InputStreamReader(bytes.inputStream(), Charsets.UTF_8.newDecoder()))

    private fun JsonReader.text(): String {
        require(peek() == JsonToken.STRING)
        return nextString()
    }

    private fun JsonReader.number(): Double {
        require(peek() == JsonToken.NUMBER)
        return nextDouble()
    }

    private fun JsonReader.fields(unique: Boolean = true, readField: (String) -> Unit) {
        val names = if (unique) mutableSetOf<String>() else null
        beginObject()
        while (hasNext()) {
            val name = nextName()
            require(names == null || (names.size < 64 && names.add(name)))
            readField(name)
        }
        endObject()
    }

    private fun JsonReader.skipBounded(depth: Int = 0) {
        require(depth < 64)
        when (peek()) {
            JsonToken.BEGIN_OBJECT -> fields(unique = false) { skipBounded(depth + 1) }
            JsonToken.BEGIN_ARRAY -> {
                beginArray()
                while (hasNext()) skipBounded(depth + 1)
                endArray()
            }
            else -> skipValue()
        }
    }
}
