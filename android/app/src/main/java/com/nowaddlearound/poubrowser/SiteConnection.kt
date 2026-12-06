package com.nowaddlearound.poubrowser

import android.net.http.SslCertificate
import android.os.Build
import okhttp3.HttpUrl
import java.security.MessageDigest
import java.util.Date
import java.util.Locale

internal data class WebsiteOrigin private constructor(val address: String, val usesHttps: Boolean) {
    fun isCurrentDocument(committed: WebsiteOrigin?, visible: WebsiteOrigin?, loading: Boolean): Boolean =
        !loading && committed == this && visible == this

    companion object {
        fun from(url: HttpUrl?): WebsiteOrigin? {
            if (url == null || url.username.isNotEmpty() || url.password.isNotEmpty()) return null
            return WebsiteOrigin(TrackerBlocker.origin(url), url.isHttps)
        }

        fun forPendingCertificateError(failed: HttpUrl?, requested: HttpUrl?, committed: Boolean): WebsiteOrigin? {
            if (committed || failed == null || requested == null || !failed.isHttps) return null
            val matches = failed.newBuilder().fragment(null).build() == requested.newBuilder().fragment(null).build()
            return if (matches) from(failed) else null
        }

        fun certificateLabel(value: String?) = value.orEmpty().filterNot {
            it.isISOControl() || it == '\u061c' || it in '\u200e'..'\u200f' || it in '\u202a'..'\u202e' || it in '\u2066'..'\u2069'
        }.take(512)
    }
}

internal data class SiteConnectionPage(
    val tab: BrowserSession.Tab,
    val address: HttpUrl?,
    val origin: WebsiteOrigin,
    val document: Any?,
    val visibleOrigin: WebsiteOrigin?,
    val loading: Boolean,
    val failed: Boolean,
    val certificateErrorOrigin: WebsiteOrigin?,
)

internal data class SiteConnectionDetails(val page: SiteConnectionPage, val origin: WebsiteOrigin, val certificate: Certificate?) {
    val status get() = when {
        !origin.usesHttps -> L("Unverschlüsselte Verbindung (HTTP)", "Unencrypted connection (HTTP)")
        page.certificateErrorOrigin == origin -> L("Sichere Verbindung fehlgeschlagen", "Secure connection failed")
        certificate != null -> L("Verschlüsselte Verbindung (HTTPS)", "Encrypted connection (HTTPS)")
        else -> L("Verbindung nicht bestätigt", "Connection unconfirmed")
    }

    data class Certificate(val subject: String, val issuer: String, val validFrom: Date?, val validUntil: Date?, val sha256: String?) {
        companion object {
            fun read(certificate: SslCertificate): Certificate {
                val fingerprint = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) runCatching {
                    certificate.x509Certificate?.encoded?.let { der ->
                        MessageDigest.getInstance("SHA-256").digest(der).joinToString(":") { String.format(Locale.ROOT, "%02X", it.toInt() and 0xff) }
                    }
                }.getOrNull() else null
                return Certificate(WebsiteOrigin.certificateLabel(certificate.issuedTo?.dName),
                    WebsiteOrigin.certificateLabel(certificate.issuedBy?.dName), certificate.validNotBeforeDate,
                    certificate.validNotAfterDate, fingerprint)
            }
        }
    }
}
