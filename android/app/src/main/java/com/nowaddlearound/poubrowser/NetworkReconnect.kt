package com.nowaddlearound.poubrowser

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Handler
import android.os.Looper

internal class NetworkReconnect(private val context: Context) {
    private val mainThread = Handler(Looper.getMainLooper())
    private var callback: ConnectivityManager.NetworkCallback? = null
    @Volatile private var sawOffline = false

    fun start(onOnline: () -> Unit) {
        stop()
        val manager = context.getSystemService(ConnectivityManager::class.java) ?: return
        val online = runCatching {
            manager.activeNetwork?.let(manager::getNetworkCapabilities)
                ?.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) == true
        }.getOrDefault(true)
        sawOffline = !online
        val listener = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                if (!sawOffline) return
                sawOffline = false
                mainThread.post { if (callback === this) onOnline() }
            }

            override fun onLost(network: Network) {
                sawOffline = true
            }
        }
        callback = listener
        runCatching { manager.registerDefaultNetworkCallback(listener) }.onFailure {
            callback = null
            sawOffline = false
        }
    }

    fun stop() {
        val listener = callback ?: return
        callback = null
        sawOffline = false
        runCatching { context.getSystemService(ConnectivityManager::class.java)?.unregisterNetworkCallback(listener) }
    }
}
