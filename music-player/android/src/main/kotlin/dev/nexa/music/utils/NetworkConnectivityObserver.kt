package dev.nexa.music.utils

import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.coroutines.flow.conflate
import kotlinx.coroutines.flow.distinctUntilChanged

class NetworkConnectivityObserver {
    val networkStatus: Flow<Boolean> = callbackFlow {
        fun NetworkCapabilities?.isConnected(): Boolean =
            this?.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) == true &&
                this.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)

        fun emit(network: Network?) {
            trySend(
                FSUtils.connectivityManager
                    .getNetworkCapabilities(network)
                    .isConnected()
            )
        }

        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onCapabilitiesChanged(
                network: Network,
                capabilities: NetworkCapabilities
            ) {
                trySend(capabilities.isConnected())
            }

            override fun onLost(network: Network) {
                trySend(false)
            }
        }

        emit(FSUtils.connectivityManager.activeNetwork)
        FSUtils.connectivityManager.registerDefaultNetworkCallback(callback)

        awaitClose {
            FSUtils.connectivityManager.unregisterNetworkCallback(callback)
        }
    }
        .conflate()
        .distinctUntilChanged()
}
