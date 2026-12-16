package com.nowaddlearound.poubrowser

import android.webkit.WebViewClient
import java.util.UUID

internal data class PageFailure(
    val id: String = UUID.randomUUID().toString(),
    val reason: Reason,
    val url: String,
    val userMethod: String? = null,
    val replacesCommittedPage: Boolean = false,
) {
    enum class Reason { OFFLINE, HOST_NOT_FOUND, TIMEOUT, CERTIFICATE, CRASHED }

    val retryOnReconnect: Boolean
        get() = reason == Reason.OFFLINE && userMethod?.equals("GET", ignoreCase = true) == true

    companion object {
        fun reasonForWebViewError(errorCode: Int): Reason? = when (errorCode) {
            WebViewClient.ERROR_CONNECT,
            WebViewClient.ERROR_IO,
            WebViewClient.ERROR_PROXY_AUTHENTICATION -> Reason.OFFLINE
            WebViewClient.ERROR_HOST_LOOKUP -> Reason.HOST_NOT_FOUND
            WebViewClient.ERROR_TIMEOUT -> Reason.TIMEOUT
            WebViewClient.ERROR_FAILED_SSL_HANDSHAKE -> Reason.CERTIFICATE
            else -> null
        }

        fun reasonForSsl(): Reason = Reason.CERTIFICATE

        fun reasonForCrash(): Reason = Reason.CRASHED
    }
}
