package com.deployee.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import androidx.core.app.NotificationCompat

class ServerForegroundService : Service() {
    companion object {
        private const val CHANNEL = "deployee_hosting"
        private const val NOTIFICATION = 4711
        private const val ACTION_STOP = "com.deployee.app.STOP"
        var running: ServerForegroundService? = null
            private set
    }

    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null
    private val main = Handler(Looper.getMainLooper())
    private var networkCallback: ConnectivityManager.NetworkCallback? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        if (Build.VERSION.SDK_INT >= 26) {
            val channel = NotificationChannel(CHANNEL, "DePloyee hosting", NotificationManager.IMPORTANCE_LOW)
            channel.setShowBadge(false)
            getSystemService(NotificationManager::class.java).createNotificationChannel(channel)
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        running = this
        val host = HostRuntime.get(this)
        try {
            refresh()
            if (host.activeCount == 0 && !host.vmActive) {
                host.foregroundReady()
                finishHosting()
            } else {
                acquireLocks()
                watchNetwork()
                host.foregroundReady()
                if (intent?.action == ACTION_STOP) host.stopAllFromNotification()
            }
        } catch (_: RuntimeException) {
            host.foregroundInterrupted()
            finishHosting()
        }
        return START_NOT_STICKY
    }

    fun refresh() {
        val host = HostRuntime.get(this)
        val count = host.activeCount
        val vm = host.vmActive
        val display = when {
            count > 0 && vm -> (if (count == 1) "1 site session" else "$count site sessions") + " • Docker VM"
            vm -> "Docker VM running"
            count == 1 -> "1 site session"
            else -> "$count site sessions"
        }
        startForeground(NOTIFICATION, notification(display, host.since))
    }

    fun finishHosting() {
        if (running === this) running = null
        unwatchNetwork()
        releaseLocks()
        @Suppress("DEPRECATION")
        if (Build.VERSION.SDK_INT >= 24) stopForeground(STOP_FOREGROUND_REMOVE) else stopForeground(true)
        stopSelf()
    }

    override fun onDestroy() {
        if (running === this) {
            running = null
            HostRuntime.get(this).foregroundInterrupted()
        }
        unwatchNetwork()
        releaseLocks()
        super.onDestroy()
    }

    private fun watchNetwork() {
        if (Build.VERSION.SDK_INT < 24 || networkCallback != null) return
        val connectivity = getSystemService(ConnectivityManager::class.java)
        val callback = object : ConnectivityManager.NetworkCallback() {
            private var validated: Network? = null

            override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) {
                val usable = capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
                if (usable && validated != network) {
                    validated = network
                    main.post {
                        if (running === this@ServerForegroundService) {
                            HostRuntime.get(this@ServerForegroundService).networkAvailable()
                        }
                    }
                } else if (!usable && validated == network) {
                    validated = null
                }
            }

            override fun onLost(network: Network) {
                if (validated == network) validated = null
            }
        }
        try {
            connectivity.registerDefaultNetworkCallback(callback)
            networkCallback = callback
        } catch (_: RuntimeException) {
            // The Dart health timer still checks the tunnel on devices without a callback.
        }
    }

    private fun unwatchNetwork() {
        val callback = networkCallback ?: return
        networkCallback = null
        getSystemService(ConnectivityManager::class.java).unregisterNetworkCallback(callback)
    }

    private fun notification(body: String, since: Long): Notification {
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP), flags)
        val stop = PendingIntent.getService(this, 1,
            Intent(this, ServerForegroundService::class.java).setAction(ACTION_STOP), flags)
        return NotificationCompat.Builder(this, CHANNEL)
            .setContentTitle("DePloyee hosting")
            .setContentText(body)
            .setSmallIcon(R.drawable.deployee_notification)
            .setContentIntent(open)
            .setOngoing(true)
            .setWhen(since)
            .setShowWhen(since > 0)
            .setUsesChronometer(since > 0)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .addAction(android.R.drawable.ic_menu_close_clear_cancel, "Stop hosting", stop)
            .build()
    }

    @Suppress("DEPRECATION")
    private fun acquireLocks() {
        if (wakeLock == null) {
            wakeLock = getSystemService(PowerManager::class.java)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "DePloyee::Hosting").apply { acquire() }
        }
        if (wifiLock == null) {
            wifiLock = applicationContext.getSystemService(WifiManager::class.java)
                .createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "DePloyee::Hosting").apply { acquire() }
        }
    }

    private fun releaseLocks() {
        wakeLock?.let { if (it.isHeld) it.release() }
        wakeLock = null
        wifiLock?.let { if (it.isHeld) it.release() }
        wifiLock = null
    }
}
