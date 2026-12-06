package com.nowaddlearound.poubrowser

import android.app.Application
import android.content.pm.ApplicationInfo
import android.webkit.ServiceWorkerClient
import android.webkit.ServiceWorkerController
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import androidx.webkit.Profile
import androidx.webkit.ProfileStore
import androidx.webkit.WebViewFeature
import java.util.UUID

class PouBrowserApp : Application() {
    internal val profiles by lazy { BrowserProfiles(this) }
    private val downloads = mutableMapOf<UUID?, MediaDownloads>()
    private val configuredWebProfiles = mutableSetOf<String>()
    internal val supportsProfiles by lazy { WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE) }
    internal val pendingProfileUrls = ArrayDeque<String>()

    internal fun downloads(profile: BrowserProfile): MediaDownloads = downloads.getOrPut(profile.id) {
        if (downloads.isEmpty()) MediaDownloads.removeStalePartials(this)
        MediaDownloads(this, profile)
    }

    internal fun webProfile(name: String): Profile {
        val profile = ProfileStore.getInstance().getOrCreateProfile(name)
        if (name !in configuredWebProfiles) {
            configureServiceWorkers(profile.serviceWorkerController, blocker)
            configuredWebProfiles.add(name)
        }
        return profile
    }

    override fun onCreate() {
        super.onCreate()
        ChromiumHistory.removeStaleSnapshots(cacheDir)
        // chrome://inspect on a desktop can attach to the pages (full element tree), in debug builds only:
        // in a release anyone with adb access could read the open pages and their logins.
        if (applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0) WebView.setWebContentsDebuggingEnabled(true)
    }

    internal val blocker by lazy {
        TrackerBlocker(this).also { filter ->
            configureServiceWorkers(ServiceWorkerController.getInstance(), filter)
            if (supportsProfiles) ProfileStore.getInstance().let { store ->
                store.allProfileNames.filter { it.startsWith("private-") }.forEach { runCatching { store.deleteProfile(it) } }
            }
            filter.refresh()
        }
    }

    private fun configureServiceWorkers(controller: ServiceWorkerController, filter: TrackerBlocker) {
        controller.serviceWorkerWebSettings.allowFileAccess = false
        controller.serviceWorkerWebSettings.allowContentAccess = false
        controller.setServiceWorkerClient(object : ServiceWorkerClient() {
            override fun shouldInterceptRequest(request: WebResourceRequest): WebResourceResponse? = filter.intercept(request)
        })
    }
}
