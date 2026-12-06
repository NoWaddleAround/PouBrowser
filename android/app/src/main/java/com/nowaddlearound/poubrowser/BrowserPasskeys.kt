package com.nowaddlearound.poubrowser

import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import android.webkit.WebSettings
import android.webkit.WebView
import androidx.webkit.WebSettingsCompat
import androidx.webkit.WebViewFeature

internal enum class BrowserPasskeys {
    WEBVIEW_UNSUPPORTED,
    ORIGIN_PERMISSION_MISSING,
    WEBVIEW_DECLINED,
    BROWSER_MODE;

    companion object {
        fun configure(view: WebView) {
            evaluate(view) { settings ->
                WebSettingsCompat.setWebAuthenticationSupport(settings, WebSettingsCompat.WEB_AUTHENTICATION_SUPPORT_FOR_BROWSER)
                isBrowserMode(settings)
            }
        }

        fun status(view: WebView): BrowserPasskeys = evaluate(view, ::isBrowserMode)

        private fun evaluate(view: WebView, browserMode: (WebSettings) -> Boolean): BrowserPasskeys {
            val supported = WebViewFeature.isFeatureSupported(WebViewFeature.WEB_AUTHENTICATION)
            val maySetOrigin = Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE ||
                view.context.checkSelfPermission(Manifest.permission.CREDENTIAL_MANAGER_SET_ORIGIN) == PackageManager.PERMISSION_GRANTED
            return evaluate(supported, maySetOrigin) { browserMode(view.settings) }
        }

        private fun isBrowserMode(settings: WebSettings): Boolean =
            WebSettingsCompat.getWebAuthenticationSupport(settings) == WebSettingsCompat.WEB_AUTHENTICATION_SUPPORT_FOR_BROWSER

        fun evaluate(supported: Boolean, maySetOrigin: Boolean, browserMode: () -> Boolean): BrowserPasskeys {
            if (!supported) return WEBVIEW_UNSUPPORTED
            if (!maySetOrigin) return ORIGIN_PERMISSION_MISSING
            return try {
                if (browserMode()) BROWSER_MODE else WEBVIEW_DECLINED
            } catch (_: RuntimeException) {
                WEBVIEW_DECLINED
            }
        }
    }
}
