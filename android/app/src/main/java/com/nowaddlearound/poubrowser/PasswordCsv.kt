package com.nowaddlearound.poubrowser

import okhttp3.HttpUrl
import java.nio.ByteBuffer
import java.security.MessageDigest
import java.util.Locale

internal data class VaultLogin(val origin: String, val user: String, val password: String) {
    val identity get() = origin to user

    override fun toString() = "VaultLogin(redacted)"

    fun userLabel(): String {
        val end = user.offsetByCodePoints(0, minOf(180, user.codePointCount(0, user.length)))
        return buildString {
            for (char in user.substring(0, end)) {
                when {
                    char == '\\' -> append("\\\\")
                    char.isISOControl() || char.category == CharCategory.FORMAT -> {
                        append("\\u")
                        append(char.code.toString(16).padStart(4, '0'))
                    }
                    else -> append(char)
                }
            }
            if (end < user.length) {
                val fingerprint = MessageDigest.getInstance("SHA-256").digest(user.toByteArray())
                append(" … [")
                fingerprint.take(4).forEach { append((it.toInt() and 0xff).toString(16).padStart(2, '0')) }
                append(']')
            }
        }
    }

    companion object {
        fun fromInput(site: String, user: String, password: String): VaultLogin? {
            if (password.isEmpty() || !validField(user) || !validField(password)) return null
            val origin = inputOrigin(site) ?: return null
            return VaultLogin(origin, user, password)
        }

        fun validField(value: String) = '\u0000' !in value && fitsUtf8(value, 4096)

        private fun fitsUtf8(value: String, maxBytes: Int) =
            value.length <= maxBytes && Charsets.UTF_8.newEncoder().canEncode(value) && value.toByteArray().size <= maxBytes

        fun inputOrigin(raw: String): String? {
            val text = raw.trim()
            if (!fitsUtf8(text, 8192) ||
                text.any { it.isWhitespace() || it.isISOControl() || it.category == CharCategory.FORMAT } ||
                '@' in text.substringAfter("://", "").takeWhile { it !in "/?#" }) return null
            return allowedOrigin(BrowserPolicy.webUrl(text))
        }

        fun allowedOrigin(url: HttpUrl?): String? {
            if (url == null || (!url.isHttps && url.host !in setOf("localhost", "127.0.0.1"))) return null
            return WebsiteOrigin.from(url)?.address
        }

        fun merge(existing: List<VaultLogin>, incoming: List<VaultLogin>): List<VaultLogin> =
            (existing + incoming).distinctBy(VaultLogin::identity)
    }
}

internal object PasswordCsv {
    const val MAX_BYTES = 4 * 1024 * 1024
    private const val MAX_ROWS = 3000
    data class Preview(val entries: List<VaultLogin>, val duplicates: Int, val skipped: Int)

    fun decode(bytes: ByteArray): Preview {
        require(bytes.size <= MAX_BYTES)
        val source = Charsets.UTF_8.newDecoder().decode(ByteBuffer.wrap(bytes)).toString().removePrefix("\uFEFF")
        val reader = Reader(source)
        val header = requireNotNull(reader.record()).map { it.trim().lowercase(Locale.ROOT) }
        fun column(name: String): Int = header.indices.single { header[it] == name }
        val columns = runCatching { listOf(column("url"), column("username"), column("password")) }
            .getOrElse { throw IllegalArgumentException("Invalid password CSV header") }
        val (url, user, password) = columns
        val logins = mutableListOf<VaultLogin>()
        val identities = mutableSetOf<Pair<String, String>>()
        var skipped = 0
        var duplicates = 0
        var count = 0
        while (true) {
            val row = reader.record() ?: break
            if (row.size == 1 && row[0].isEmpty()) continue
            require(++count <= MAX_ROWS)
            val login = if (row.size == header.size) VaultLogin.fromInput(row[url], row[user], row[password]) else null
            if (login == null) {
                skipped++
                continue
            }
            if (identities.add(login.identity)) logins.add(login) else duplicates++
        }
        return Preview(logins, duplicates, skipped)
    }

    private class Reader(private val source: String) {
        private var position = 0

        fun record(): List<String>? {
            if (position == source.length) return null
            val fields = mutableListOf<String>()
            while (true) {
                require(fields.size < 64)
                fields += field()
                if (position == source.length) return fields
                when (source[position++]) {
                    ',' -> continue
                    '\n' -> return fields
                    '\r' -> {
                        if (source.getOrNull(position) == '\n') position++
                        return fields
                    }
                    else -> throw IllegalArgumentException("Invalid CSV separator")
                }
            }
        }

        private fun field(): String {
            if (source.getOrNull(position) == '"') {
                position++
                val value = StringBuilder()
                while (position < source.length) {
                    val char = source[position++]
                    if (char == '"') {
                        if (source.getOrNull(position) != '"') return value.toString()
                        position++
                    }
                    value.append(char)
                }
                throw IllegalArgumentException("Unclosed CSV field")
            }
            val start = position
            while (position < source.length && source[position] !in ",\r\n") {
                require(source[position] != '"')
                position++
            }
            return source.substring(start, position)
        }
    }
}
