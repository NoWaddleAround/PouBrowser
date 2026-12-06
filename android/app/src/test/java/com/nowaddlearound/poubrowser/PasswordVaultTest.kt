package com.nowaddlearound.poubrowser

import javax.crypto.spec.SecretKeySpec
import org.junit.Assert.*
import org.junit.Test

class PasswordVaultTest {
    @Test fun transferFilesAcceptEquivalentLiteralIpv6WithoutChangingOriginScope() {
        val scope = EncryptedPasswordImport.Format.TRANSFER
        val apple = "https://[2001:0db8:0:0:0:0:0:1]"
        assertEquals("https://[2001:db8::1]:8443", scope.credential("$apple:8443", "demo", "fixture")?.origin)
        assertEquals("https://[2001:db8::1]", scope.credential(apple, "demo", "fixture")?.origin)
        assertNull(scope.credential("$apple:443", "demo", "fixture"))
        assertNull(scope.credential("https://[2001%3Adb8::1]:8443", "demo", "fixture"))
        assertNull(scope.credential("https://[::ffff:192.0.2.1]:8443", "demo", "fixture"))
    }

    @Test fun transferFilesContainOnlyCiphertextAndUseANewSaltAndNonce() {
        val login = VaultLogin("https://example.test:8443", "exported-user", "dummy-export-secret")
        val passphrase = "Datei-Passwort 🔑".toCharArray()
        val first = PasswordTransfer.export(listOf(login), passphrase)
        val second = PasswordTransfer.export(listOf(login), passphrase)
        val encoded = first.toString(Charsets.UTF_8)
        assertFalse(encoded.contains(login.origin))
        assertFalse(encoded.contains(login.user))
        assertFalse(encoded.contains(login.password))
        val root = org.json.JSONObject(encoded)
        assertEquals("PouBrowser-PasswordTransfer", root.getString("format"))
        assertFalse(root.has("parts"))
        val part = root.getJSONObject("passwords")
        val repeat = org.json.JSONObject(second.toString(Charsets.UTF_8)).getJSONObject("passwords")
        assertNotEquals(part.getString("salt"), repeat.getString("salt"))
        val nonce = java.util.Base64.getDecoder().decode(part.getString("data")).take(12)
        val repeatNonce = java.util.Base64.getDecoder().decode(repeat.getString("data")).take(12)
        assertNotEquals(nonce, repeatNonce)
        val salt = part.getString("salt")
        val sealed = part.getString("data")
        val transfer = EncryptedPasswordImport.Envelope(salt, sealed, EncryptedPasswordImport.Format.TRANSFER)
        val plain = org.json.JSONArray(transfer.decrypt(passphrase).toString(Charsets.UTF_8)).getJSONObject(0)
        assertEquals(login.origin, plain.getString("origin"))
        assertEquals(login.user, plain.getString("user"))
        assertEquals(login.password, plain.getString("password"))
        assertThrows(javax.crypto.AEADBadTagException::class.java) {
            transfer.decrypt("wrong file password".toCharArray())
        }
        val flipped = java.util.Base64.getDecoder().decode(sealed).apply {
            this[lastIndex] = (this[lastIndex].toInt() xor 1).toByte()
        }
        val modified = java.util.Base64.getEncoder().encodeToString(flipped)
        assertThrows(javax.crypto.AEADBadTagException::class.java) {
            EncryptedPasswordImport.Envelope(salt, modified, EncryptedPasswordImport.Format.TRANSFER).decrypt(passphrase)
        }
        assertThrows(javax.crypto.AEADBadTagException::class.java) {
            EncryptedPasswordImport.Envelope(salt, sealed, EncryptedPasswordImport.Format.APPLE_SYNC).decrypt(passphrase)
        }
    }

    @Test fun appleSyncEncryptionOpensOnlyWithTheCorrectPasswordAndOriginScope() {
        // Generated with Apple's CommonCrypto and CryptoKit, using dummy credentials.
        val salt = "AAECAwQFBgcICQoLDA0ODw=="
        val sealed = "ISIjJCUmJygpKiss4rSVKeawWyIXKpybpco1Axm/2ALNLEzAPvi+162l8/Cu5P+dB3Hccm5/E9NV" +
            "HxRXoij9Lg2+OvBajaM8V+x9QP9WZgezdgDtgtdFkifhs665o+fKWyQpCRVTFMas6qUOGp17fykM" +
            "/Jeco0crewvDos1GlAjR9W1k3DBKmMRyESUNmX2LwHwR/3WzvoiYPxYFyTfmTH+BycVkU37U1Tzk" +
            "UqDHPvaCC9mpsU0mEyAqLm8vJRb6q7+vTlGA9hqc90RrLZUmrLYj8NlELUUe7ry9K4OWclwAAyMI" +
            "+6X70/jYoMW18IOql52peRFaWz0MeiLfrARzlpnZ4q/Jjinj6dO/Nag3+J+jtVnpBf73SIroUqX5" +
            "5xzcUQN9UpZ+l2uAMl7vIbtMnbTFmW0N42EZOxkBUSIMPpNI01up78RdYT6N4flhWmdzAtAOf7DQ" +
            "1IGVr6x3pGPKCLwb"
        val passphrase = "Prüf-Passwort 🔑".toCharArray()
        val envelope = EncryptedPasswordImport.Envelope(salt, sealed, EncryptedPasswordImport.Format.APPLE_SYNC)
        val decoded = envelope.decrypt(passphrase)
        val rows = org.json.JSONArray(decoded.toString(Charsets.UTF_8))
        assertEquals("https://example.test:8443", rows.getJSONObject(0).getString("origin"))
        assertEquals("dummy-ä", rows.getJSONObject(0).getString("password"))
        assertEquals("http://localhost:9000", rows.getJSONObject(1).getString("origin"))
        assertEquals("https://[2001:0db8:0:0:0:0:0:1]:8443", rows.getJSONObject(2).getString("origin"))
        assertThrows(javax.crypto.AEADBadTagException::class.java) {
            envelope.decrypt("wrong password".toCharArray())
        }
        assertThrows(javax.crypto.AEADBadTagException::class.java) {
            EncryptedPasswordImport.Envelope(salt, "A" + sealed.drop(1), EncryptedPasswordImport.Format.APPLE_SYNC).decrypt(passphrase)
        }
        assertThrows(IllegalArgumentException::class.java) {
            EncryptedPasswordImport.Envelope("AA==", sealed, EncryptedPasswordImport.Format.APPLE_SYNC).decrypt(passphrase)
        }
    }

    @Test fun entriesCanBeAddedAndEditedWithoutReplacingAnotherAccount() {
        val original = requireNotNull(VaultLogin.fromInput(" https://example.org:8443/login ", "", " original "))
        assertEquals(VaultLogin("https://example.org:8443", "", " original "), original)
        val second = original.copy(user = "second")
        val otherPort = original.copy(origin = "https://example.org", user = "renamed")
        val saved = listOf(original, second, otherPort)
        val renamed = original.copy(user = "renamed", password = "new dummy value")
        assertEquals(listOf(renamed), VaultEdit(null, renamed).applyTo(emptyList()))
        assertEquals(listOf(renamed, second, otherPort), VaultEdit(original, renamed).applyTo(saved))
        assertNull(VaultEdit(null, original.copy(password = "duplicate")).applyTo(saved))
        assertNull(VaultEdit(original, second.copy(password = "duplicate")).applyTo(saved))
        assertNull(VaultEdit(original.copy(password = "stale"), renamed).applyTo(saved))
        assertThrows(IllegalArgumentException::class.java) { VaultEdit(original, otherPort) }
        assertThrows(IllegalArgumentException::class.java) { VaultEdit(null, original.copy(origin = "https://example.org/a")) }
    }

    @Test fun manualEntriesUseTheSameOriginAndFieldLimitsAsImports() {
        for (invalid in listOf("https://name@example.org", "https://@example.org",
            "http://example.org", "javascript:void(0)", "https://example.org:65536",
            "https://example.org\\other", "https://example.org/a\u0000")) {
            assertNull(VaultLogin.fromInput(invalid, "", "dummy"))
        }
        assertEquals("http://localhost:9000", VaultLogin.fromInput("http://localhost:9000/test", "", "dummy")?.origin)
        assertEquals("https://example.org", VaultLogin.fromInput("https://example.org:443", "", "dummy")?.origin)
        assertNull(VaultLogin.fromInput("https://example.org", "", ""))
        assertNull(VaultLogin.fromInput("https://example.org", "user\u0000", "dummy"))
        assertNull(VaultLogin.fromInput("https://example.org", "", "ä".repeat(2049)))
        assertNull(VaultLogin.fromInput("https://example.org", "user\uD800", "dummy"))
        assertNull(VaultLogin.fromInput("https://example.org", "", "dummy\uDC00"))
        assertNull(VaultLogin.fromInput("https://example.org/\uD800", "", "dummy"))
        assertEquals("🔑", VaultLogin.fromInput("https://example.org", "", "🔑")?.password)
    }

    @Test fun fillAuthorizationChecksTheOriginAndActiveDocumentBeforeSending() {
        var current = true
        var sent = 0
        val target = PasswordFillTarget("https://www.example.org:8443", { current }) { _, done ->
            sent++
            done(PasswordFillResult.FILLED)
        }
        val login = VaultLogin(target.origin, "test", "example-only")
        for (different in listOf("https://www.example.org", "https://example.org:8443", "http://www.example.org:8443")) {
            target.fill(login.copy(origin = different)) { assertEquals(PasswordFillResult.PAGE_CHANGED, it) }
        }
        target.fill(login) { assertEquals(PasswordFillResult.FILLED, it) }
        current = false
        target.fill(login) { assertEquals(PasswordFillResult.PAGE_CHANGED, it) }
        assertEquals(1, sent)
    }

    @Test fun csvRetainsTheExactOriginAndQuotedSecrets() {
        val source = "\uFEFFname,url,username,password,note\r\n" +
            "Example,https://www.example.org:8443/login,\"demo,user\",\"  quote \"\" and\r\nnewline  \",ignored\r\n" +
            "Repeated,https://www.example.org:8443/other,\"demo,user\",other,\r\n" +
            "Unsafe,http://example.org/,demo,dummy,\r\n" +
            "App,android://demo@example.org,demo,dummy,\r\n" +
            "Empty,https://example.net/,demo,,\n"
        val result = PasswordCsv.decode(source.toByteArray())
        assertEquals(listOf(VaultLogin("https://www.example.org:8443", "demo,user", "  quote \" and\r\nnewline  ")), result.entries)
        assertEquals(1, result.duplicates)
        assertEquals(3, result.skipped)
        val badPort = "url,username,password\nhttps://example.net:99999999999999999999/,demo,dummy"
        assertTrue(PasswordCsv.decode(badPort.toByteArray()).entries.isEmpty())
        val malformed = "url,username,password\nhttps://example.net/,demo,\"open"
        assertThrows(IllegalArgumentException::class.java) { PasswordCsv.decode(malformed.toByteArray()) }
        val tooMany = "url,username,password\n" + "https://example.net/,demo,dummy\n".repeat(3001)
        assertThrows(IllegalArgumentException::class.java) { PasswordCsv.decode(tooMany.toByteArray()) }
    }

    @Test fun ciphertextIsAuthenticatedAndBoundToTheProfile() {
        val key = SecretKeySpec(ByteArray(32) { it.toByte() }, "AES")
        val item = VaultLogin("https://example.org", "demo", "dummy-local-value")
        val encrypted = VaultCodec.seal(listOf(item), key, "first")
        assertEquals(listOf(item), VaultCodec.open(encrypted, key, "first"))
        assertFalse(encrypted.toString(Charsets.ISO_8859_1).contains(item.password))
        assertThrows(Exception::class.java) { VaultCodec.open(encrypted, key, "other") }
        encrypted[encrypted.lastIndex] = (encrypted.last().toInt() xor 1).toByte()
        assertThrows(Exception::class.java) { VaultCodec.open(encrypted, key, "first") }
        assertEquals(listOf(item), VaultLogin.merge(listOf(item), listOf(item.copy(password = "another"))))
        assertNotEquals(item.copy(user = "demo\n").userLabel(), item.copy(user = "demo\\u000a").userLabel())
        val longUser = "a".repeat(181)
        assertNotEquals(item.copy(user = longUser + "a").userLabel(), item.copy(user = longUser + "b").userLabel())
    }
}
