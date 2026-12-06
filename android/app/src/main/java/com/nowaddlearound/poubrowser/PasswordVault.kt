package com.nowaddlearound.poubrowser

import android.content.Context
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import org.json.JSONArray
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileNotFoundException
import java.io.InputStream
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

internal object VaultCodec {
    const val MAX_BYTES = 16 * 1024 * 1024
    private const val VERSION: Byte = 1
    private const val NONCE = 12

    fun seal(logins: List<VaultLogin>, key: SecretKey, profile: String): ByteArray {
        val data = JSONArray().apply {
            logins.forEach { login -> put(JSONArray(listOf(login.origin, login.user, login.password))) }
        }.toString().toByteArray()
        try {
            require(data.size <= MAX_BYTES - 1 - NONCE - 16)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, key)
            require(cipher.iv.size == NONCE)
            cipher.updateAAD(associatedData(profile))
            return byteArrayOf(VERSION) + cipher.iv + cipher.doFinal(data)
        } finally {
            data.fill(0)
        }
    }

    fun open(bytes: ByteArray, key: SecretKey, profile: String): List<VaultLogin> {
        require(bytes.size in (1 + NONCE + 16)..MAX_BYTES && bytes[0] == VERSION)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, bytes, 1, NONCE))
        cipher.updateAAD(associatedData(profile))
        val data = cipher.doFinal(bytes, 1 + NONCE, bytes.size - 1 - NONCE)
        try {
            val rows = JSONArray(data.toString(Charsets.UTF_8))
            return (0 until rows.length()).map { index ->
                val row = rows.getJSONArray(index)
                require(row.length() == 3)
                val origin = row.get(0) as String
                require(VaultLogin.allowedOrigin(BrowserPolicy.webUrl(origin)) == origin)
                VaultLogin(origin, row.get(1) as String, row.get(2) as String)
            }
        } finally {
            data.fill(0)
        }
    }

    private fun associatedData(profile: String) = "PouBrowser password vault v1\n$profile".toByteArray()
}

internal class VaultEdit(private val original: VaultLogin?, private val replacement: VaultLogin) {
    init {
        require(original == null || original.origin == replacement.origin)
        require(VaultLogin.fromInput(replacement.origin, replacement.user, replacement.password) == replacement)
    }

    fun applyTo(saved: List<VaultLogin>): List<VaultLogin>? {
        val index = original?.let(saved::indexOf)
        if (index == -1 || saved.indices.any { it != index && saved[it].identity == replacement.identity }) return null
        if (index == null) return saved + replacement
        return saved.toMutableList().apply { set(index, replacement) }
    }
}

internal class PasswordVault(context: Context, profile: BrowserProfile) {
    private val profileKey = profile.id?.toString() ?: "default"
    private val alias = "PouBrowser Password Vault $profileKey"
    private val path = File(context.noBackupFilesDir, profile.dataPath("passwords.vault"))
    private val file = AtomicFile(path)

    fun all(): List<VaultLogin> = synchronized(lock) { read() }

    fun save(edit: VaultEdit, stillSelected: () -> Boolean): Boolean = synchronized(lock) {
        val saved = read()
        val updated = edit.applyTo(saved) ?: return@synchronized false
        check(stillSelected())
        if (updated != saved) write(updated, stillSelected)
        true
    }

    fun importNew(entries: List<VaultLogin>, stillSelected: () -> Boolean): Int = synchronized(lock) {
        val saved = read()
        val merged = VaultLogin.merge(saved, entries)
        check(stillSelected())
        if (merged.size != saved.size) write(merged, stillSelected)
        merged.size - saved.size
    }

    fun remove(login: VaultLogin, stillSelected: () -> Boolean): List<VaultLogin> = synchronized(lock) {
        val all = read()
        val remaining = all.filterNot { it == login }
        check(stillSelected())
        if (remaining.size != all.size) write(remaining, stillSelected)
        remaining
    }

    private fun read(): List<VaultLogin> {
        val stream = try {
            file.openRead()
        } catch (_: FileNotFoundException) {
            if (hasData() || path.parentFile?.let { it.exists() && !it.isDirectory } == true) {
                throw FileNotFoundException("Cannot read password vault")
            }
            return emptyList()
        }
        return stream.use { VaultCodec.open(readBounded(it, VaultCodec.MAX_BYTES), key(create = false), profileKey) }
    }

    private fun write(logins: List<VaultLogin>, stillSelected: () -> Boolean) {
        val bytes = VaultCodec.seal(logins, key(create = true), profileKey)
        check(stillSelected())
        val stream = file.startWrite()
        try {
            stream.write(bytes)
            stream.fd.sync()
            check(stillSelected())
            file.finishWrite(stream)
        } catch (error: Exception) {
            file.failWrite(stream)
            throw error
        }
        check(file.openRead().use { readBounded(it, VaultCodec.MAX_BYTES).contentEquals(bytes) })
    }

    @Suppress("DEPRECATION")
    private fun key(create: Boolean): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey(alias, null) as? SecretKey)?.let { return it }
        check(create && !hasData())
        val settings = KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .setUserAuthenticationRequired(true)
        if (Build.VERSION.SDK_INT >= 30) settings.setUserAuthenticationParameters(30, KeyProperties.AUTH_DEVICE_CREDENTIAL)
        else settings.setUserAuthenticationValidityDurationSeconds(30)
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").run {
            init(settings.build())
            generateKey()
        }
    }

    private fun hasData() = path.exists() || File(path.path + ".bak").exists()

    companion object {
        private val lock = Any()

        fun readBounded(input: InputStream, limit: Int): ByteArray {
            val output = ByteArrayOutputStream()
            val buffer = ByteArray(8192)
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                require(count > 0 && count <= limit - output.size())
                output.write(buffer, 0, count)
            }
            return output.toByteArray()
        }
    }
}
