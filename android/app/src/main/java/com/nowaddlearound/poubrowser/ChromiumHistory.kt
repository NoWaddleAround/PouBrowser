package com.nowaddlearound.poubrowser

import android.database.Cursor
import android.database.sqlite.SQLiteDatabase
import android.os.CancellationSignal
import okhttp3.HttpUrl
import java.io.DataInputStream
import java.io.File
import java.io.IOException
import java.io.InputStream

internal object ChromiumHistory {
    private const val WINDOWS_EPOCH = 11_644_473_600_000_000L
    private const val MAX_FILE_SIZE = 64 * 1024 * 1024
    private const val MAX_URL_BYTES = 8192
    private const val SNAPSHOT_PREFIX = "chromium-history-"
    private const val SNAPSHOT_SUFFIX = ".sqlite"
    private val signature = "SQLite format 3\u0000".toByteArray()
    private val whitespace = Regex("\\s+")
    // Older Android SQLite versions lack trusted_schema. Only query Chromium's ordinary table definition.
    private val historyTable = Regex(
        """CREATE TABLE (?:urls|"urls")\s*\(\s*id INTEGER PRIMARY KEY(?: AUTOINCREMENT)?\s*,\s*""" +
            """url LONGVARCHAR\s*,\s*title LONGVARCHAR\s*,\s*visit_count INTEGER DEFAULT 0 NOT NULL\s*,\s*""" +
            """typed_count INTEGER DEFAULT 0 NOT NULL\s*,\s*last_visit_time INTEGER NOT NULL\s*,\s*""" +
            """hidden INTEGER DEFAULT 0 NOT NULL\s*\)""",
        RegexOption.IGNORE_CASE,
    )

    data class Row(val url: String, val title: String?, val visits: Long, val chromiumTime: Long)

    fun isHistoryTable(sql: String): Boolean = historyTable.matches(sql.trim().replace(whitespace, " "))

    fun removeStaleSnapshots(cache: File) {
        cache.listFiles { _, name -> name.startsWith(SNAPSHOT_PREFIX) && name.endsWith(SNAPSHOT_SUFFIX) }
            ?.forEach { SQLiteDatabase.deleteDatabase(it) }
    }

    fun read(input: InputStream, cache: File, cancel: CancellationSignal, including: (HttpUrl) -> Boolean): List<Page> {
        val snapshot = File.createTempFile(SNAPSHOT_PREFIX, SNAPSHOT_SUFFIX, cache)
        try {
            cancel.setOnCancelListener { runCatching { input.close() } }
            try {
                copySnapshot(input, snapshot, cancel)
            } finally {
                cancel.setOnCancelListener(null)
            }
            return SQLiteDatabase.openDatabase(snapshot.path, null, SQLiteDatabase.OPEN_READONLY) { }.use { db ->
                db.execSQL("PRAGMA trusted_schema = OFF")
                db.execSQL("PRAGMA temp_store = MEMORY")
                db.rawQuery(
                    "SELECT sql FROM main.sqlite_master WHERE type = 'table' AND name = 'urls' AND rootpage > 0 AND length(sql) <= 1024",
                    null, cancel,
                ).use { schema ->
                    if (!schema.moveToFirst() || !isHistoryTable(schema.getString(0))) throw IOException("Unrecognized Chromium history table")
                }
                val now = System.currentTimeMillis()
                val latest = WINDOWS_EPOCH + now * 1000
                db.rawQuery(
                    """
                    SELECT url, substr(title, 1, 4096), visit_count, last_visit_time
                      FROM main.urls NOT INDEXED
                     WHERE hidden = 0 AND visit_count > 0 AND last_visit_time BETWEEN ? AND ?
                       AND typeof(url) = 'text' AND length(CAST(url AS BLOB)) <= $MAX_URL_BYTES
                       AND typeof(visit_count) = 'integer' AND typeof(last_visit_time) = 'integer'
                     ORDER BY last_visit_time DESC, id DESC
                    """.trimIndent(),
                    arrayOf(WINDOWS_EPOCH.toString(), latest.toString()), cancel,
                ).use { rows ->
                    pages(sequence {
                        while (rows.moveToNext()) {
                            cancel.throwIfCanceled()
                            val title = if (rows.getType(1) == Cursor.FIELD_TYPE_STRING) rows.getString(1) else null
                            yield(Row(rows.getString(0), title, rows.getLong(2), rows.getLong(3)))
                        }
                    }, now, including)
                }
            }
        } finally {
            SQLiteDatabase.deleteDatabase(snapshot)
        }
    }

    private fun copySnapshot(input: InputStream, snapshot: File, cancel: CancellationSignal) {
        val header = ByteArray(100)
        DataInputStream(input).readFully(header)
        if (!header.copyOf(signature.size).contentEquals(signature) || header[18].toInt() !in 1..2 || header[19].toInt() !in 1..2) {
            throw IOException("Invalid Chromium history file")
        }
        // A closed and checkpointed browser can leave WAL mode set in the header.
        header[18] = 1
        header[19] = 1
        snapshot.outputStream().buffered().use { output ->
            output.write(header)
            var size = header.size
            val chunk = ByteArray(32 * 1024)
            while (true) {
                cancel.throwIfCanceled()
                val count = input.read(chunk)
                if (count < 0) break
                if (count == 0 || count > MAX_FILE_SIZE - size) throw IOException("Invalid Chromium history size")
                output.write(chunk, 0, count)
                size += count
            }
        }
    }

    /** Rows arrive newest first. Exclusions and page identity are applied before the history limit. */
    fun pages(rows: Sequence<Row>, now: Long, including: (HttpUrl) -> Boolean): List<Page> {
        val latest = WINDOWS_EPOCH + now * 1000
        val seen = mutableSetOf<String>()
        return rows.mapNotNull { row ->
            if (row.visits <= 0 || row.chromiumTime !in WINDOWS_EPOCH..latest ||
                row.url.any { it.isWhitespace() || it.isISOControl() || it.category == CharCategory.FORMAT } ||
                '@' in row.url.substringAfter("://", "").takeWhile { it !in "/?#" }) return@mapNotNull null
            val address = BrowserPolicy.webUrl(row.url)?.takeIf(including) ?: return@mapNotNull null
            val key = pageKey(address)
            if (!seen.add(key)) return@mapNotNull null
            val title = row.title.orEmpty().map { ch ->
                if (ch.isISOControl() || ch == '\u061c' || ch in '\u200e'..'\u200f' ||
                    ch in '\u202a'..'\u202e' || ch in '\u2066'..'\u2069') ' ' else ch
            }
                .joinToString("").trim().ifEmpty { address.host }
            Page(key, title, (row.chromiumTime - WINDOWS_EPOCH) / 1000, row.visits.coerceAtMost(Int.MAX_VALUE.toLong()).toInt())
        }.take(HISTORY_LIMIT).toList()
    }
}
