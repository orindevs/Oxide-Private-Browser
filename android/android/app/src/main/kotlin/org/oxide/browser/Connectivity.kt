package org.oxide.browser

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities

/** Validated internet state. Null = unknown (never claim offline on a guess). */
object Connectivity {
    fun online(context: Context): Boolean? = try {
        val cm = context.getSystemService(ConnectivityManager::class.java) ?: return null
        val net = cm.activeNetwork ?: return false
        val caps = cm.getNetworkCapabilities(net) ?: return false
        caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) &&
            caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
    } catch (_: Exception) { null }
}
