package com.deployee.app

import android.app.ActivityManager
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.BatteryManager
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.StatFs
import android.provider.Settings
import android.util.Base64
import androidx.core.content.ContextCompat
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.lang.ref.WeakReference
import java.security.KeyStore
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.zip.ZipFile
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties

internal class HostRuntime(private val context: Context) {
    companion object {
        private var instance: HostRuntime? = null
        fun get(context: Context): HostRuntime =
            instance ?: HostRuntime(context.applicationContext).also { instance = it }
    }

    val engine = FlutterEngine(context)
    private val channel = MethodChannel(engine.dartExecutor.binaryMessenger, "com.deployee.app/host")
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private val jobs = ConcurrentHashMap<String, AtomicBoolean>()
    private val credentials = Credentials(context)
    private val runnerCredentials = Credentials(context, "secure_runner", "deployee-runner-session")
    private val vmRuntime = VmRuntime(
        context = context,
        runnerCredentials = runnerCredentials,
        onEnsureForeground = { main.post { ensureVmForeground() } },
        onReleaseForeground = { main.post { releaseVmForeground() } },
        onStateChanged = { status -> main.post { channel.invokeMethod("vmStateChanged", status) } },
    )
    private val foregroundWaiters = mutableListOf<MethodChannel.Result>()
    private var foregroundRequested = false
    var activity = WeakReference<MainActivity>(null)
    var activeCount = 0
        private set
    val vmActive: Boolean
        get() = vmRuntime.isRunningOrBooting()
    var since = 0L
        private set

    init {
        channel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "documentsDirectory" -> result.success(documents().path)
                    "foreground" -> setForeground((call.arguments as Int).coerceAtLeast(0), result)
                    "notifications" -> {
                        activity.get()?.askForNotifications()
                        result.success(null)
                    }
                    "extract" -> {
                        val id = requireNotNull(call.argument<String>("id"))
                        require(id.matches(Regex("[0-9a-f]{32}")))
                        val parent = File(documents(), "deployee/staging/$id").canonicalFile
                        val zip = File(requireNotNull(call.argument<String>("zip"))).canonicalFile
                        val out = File(requireNotNull(call.argument<String>("output"))).canonicalFile
                        require(zip == File(parent, "source.zip") && out == File(parent, "source"))
                        val cancel = AtomicBoolean()
                        check(jobs.putIfAbsent(id, cancel) == null)
                        worker.execute {
                            try {
                                extract(zip, out, cancel)
                                main.post { result.success(null) }
                            } catch (_: Exception) {
                                main.post {
                                    result.error("archive", if (cancel.get()) "Extraction cancelled."
                                        else "The ZIP is invalid, unsafe, or exceeds extraction limits.", null)
                                }
                            } finally {
                                jobs.remove(id)
                            }
                        }
                    }
                    "cancelExtraction" -> {
                        jobs[call.arguments as String]?.set(true)
                        result.success(null)
                    }
                    "readSession" -> result.success(credentials.read())
                    "writeSession" -> {
                        credentials.write(call.arguments as String?)
                        result.success(null)
                    }
                    "readRunnerPairing" -> result.success(runnerCredentials.read())
                    "writeRunnerPairing" -> {
                        runnerCredentials.write(call.arguments as String?)
                        result.success(null)
                    }
                    "metrics" -> result.success(metrics())
                    "batterySettings" -> {
                        val screen = activity.get() ?: error("No visible activity.")
                        screen.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                            android.net.Uri.parse("package:" + context.packageName)))
                        result.success(null)
                    }
                    "powerSettings" -> {
                        val screen = activity.get() ?: error("No visible activity.")
                        val settings = Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)
                        try {
                            screen.startActivity(settings)
                        } catch (_: android.content.ActivityNotFoundException) {
                            screen.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                android.net.Uri.parse("package:" + context.packageName)))
                        }
                        result.success(null)
                    }
                    "requestIgnoreBatteryOptimization" -> {
                        val screen = activity.get() ?: error("No visible activity.")
                        val direct = Intent(
                            Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                            android.net.Uri.parse("package:" + context.packageName),
                        )
                        try {
                            screen.startActivity(direct)
                        } catch (_: Exception) {
                            try {
                                screen.startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                            } catch (_: android.content.ActivityNotFoundException) {
                                screen.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                    android.net.Uri.parse("package:" + context.packageName)))
                            }
                        }
                        result.success(null)
                    }
                    "share" -> {
                        val screen = activity.get() ?: error("No visible activity.")
                        screen.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).apply {
                            type = "text/plain"
                            putExtra(Intent.EXTRA_TEXT, call.arguments as String)
                        }, "Share site"))
                        result.success(null)
                    }
                    "vmStatus" -> result.success(vmRuntime.status())
                    "vmSetup" -> {
                        val url = requireNotNull(call.argument<String>("manifestUrl"))
                        vmRuntime.setupPayload(url) { outcome ->
                            main.post {
                                outcome.fold(
                                    onSuccess = { result.success(it) },
                                    onFailure = { err ->
                                        val code = if (err is VmRuntime.LowStorageException) "low_storage" else "vm_setup"
                                        result.error(code, err.message ?: "Runtime setup failed.", null)
                                    },
                                )
                            }
                        }
                    }
                    "vmCancelSetup" -> {
                        vmRuntime.cancelSetup()
                        result.success(null)
                    }
                    "vmStart" -> {
                        val cores = call.argument<Int>("cpuCores") ?: VmRuntime.DEFAULT_CPU_CORES
                        val memory = call.argument<Int>("memoryMib") ?: VmRuntime.DEFAULT_MEMORY_MIB
                        vmRuntime.startVm(cores, memory) { outcome ->
                            main.post {
                                outcome.fold(
                                    onSuccess = { result.success(it) },
                                    onFailure = { err ->
                                        result.error("vm_start", err.message ?: "Could not start Docker VM.", null)
                                    },
                                )
                            }
                        }
                    }
                    "vmStop" -> {
                        vmRuntime.stopVm {
                            main.post { result.success(vmRuntime.status()) }
                        }
                    }
                    else -> result.notImplemented()
                }
            } catch (_: Exception) {
                result.error("host", "Android could not complete this operation.", null)
            }
        }
        engine.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault())
    }

    private fun documents(): File = context.getDir("flutter", Context.MODE_PRIVATE)

    private fun setForeground(count: Int, result: MethodChannel.Result) {
        val service = ServerForegroundService.running
        if (count == 0) {
            activeCount = 0
            rejectForegroundWaiters()
            if (!vmActive) {
                since = 0
                service?.finishHosting()
            } else {
                service?.refresh()
            }
            result.success(null)
            return
        }
        if (service != null) {
            activeCount = count
            service.refresh()
            result.success(null)
            return
        }
        if (!foregroundRequested) {
            ContextCompat.startForegroundService(context, Intent(context, ServerForegroundService::class.java))
            foregroundRequested = true
        }
        if (activeCount == 0 && since == 0L) since = System.currentTimeMillis()
        activeCount = count
        foregroundWaiters.add(result)
    }

    private fun ensureVmForeground() {
        val service = ServerForegroundService.running
        if (since == 0L) since = System.currentTimeMillis()
        if (service != null) {
            service.refresh()
            return
        }
        if (!foregroundRequested) {
            ContextCompat.startForegroundService(context, Intent(context, ServerForegroundService::class.java))
            foregroundRequested = true
        }
    }

    private fun releaseVmForeground() {
        val service = ServerForegroundService.running
        if (activeCount == 0 && !vmActive) {
            since = 0
            service?.finishHosting()
        } else {
            service?.refresh()
        }
    }

    fun foregroundReady() {
        foregroundRequested = false
        val pending = foregroundWaiters.toList()
        foregroundWaiters.clear()
        pending.forEach { it.success(null) }
    }

    private fun rejectForegroundWaiters() {
        val pending = foregroundWaiters.toList()
        foregroundWaiters.clear()
        pending.forEach { it.error("hosting", "Android hosting stopped before it could start.", null) }
    }

    fun foregroundInterrupted() {
        foregroundRequested = false
        rejectForegroundWaiters()
        if (vmActive) vmRuntime.stopVm()
        if (activeCount == 0) return
        activeCount = 0
        since = 0
        stopRequested()
    }

    fun stopAllFromNotification() {
        if (vmActive) vmRuntime.stopVm()
        if (activeCount > 0) stopRequested()
    }

    fun stopRequested() = channel.invokeMethod("stopHosting", null)

    fun networkAvailable() = channel.invokeMethod("networkAvailable", null)

    private fun metrics(): Map<String, Any?> {
        val battery = context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        val level = battery?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
        val scale = battery?.getIntExtra(BatteryManager.EXTRA_SCALE, -1) ?: -1
        val status = battery?.getIntExtra(BatteryManager.EXTRA_STATUS, -1) ?: -1
        val network = context.getSystemService(ConnectivityManager::class.java)
        val connection = network.getNetworkCapabilities(network.activeNetwork)
        val memory = context.getSystemService(ActivityManager::class.java)
            .getProcessMemoryInfo(intArrayOf(android.os.Process.myPid())).firstOrNull()
        return mapOf(
            "battery" to if (level >= 0 && scale > 0) level * 100 / scale else null,
            "charging" to if (status < 0) null else
                (status == BatteryManager.BATTERY_STATUS_CHARGING || status == BatteryManager.BATTERY_STATUS_FULL),
            "storage" to StatFs(context.filesDir.path).availableBytes,
            "memory" to memory?.totalPss?.toLong()?.times(1024),
            "batteryExempt" to context.getSystemService(PowerManager::class.java)
                .isIgnoringBatteryOptimizations(context.packageName),
            "network" to when {
                connection == null -> "Offline"
                connection.hasTransport(NetworkCapabilities.TRANSPORT_VPN) -> "VPN"
                connection.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "Wi-Fi"
                connection.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "Mobile data"
                connection.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "Ethernet"
                else -> "Connected"
            }
        )
    }

    private fun extract(input: File, output: File, cancelled: AtomicBoolean) {
        val totalLimit = 256L * 1024 * 1024
        val fileLimit = 48L * 1024 * 1024
        check(input.length() in 1..(80L * 1024 * 1024))
        check(output.mkdir())
        var bytes = 0L
        val buffer = ByteArray(32 * 1024)
        val seen = HashSet<String>()
        var root: String? = null
        ZipFile(input).use { zip ->
            check(zip.size() in 1..16000)
            val entries = zip.entries()
            while (entries.hasMoreElements()) {
                check(!cancelled.get())
                val entry = entries.nextElement()
                val name = entry.name.removeSuffix("/")
                val parts = name.split('/')
                check(name.length <= 1024 && parts.size <= 32)
                check(parts.none { part -> part.isEmpty() || part.length > 240 ||
                    part == "." || part == ".." || part.any { it == '\\' || it == ':' || it.code < 32 } })
                if (root == null) root = parts.first()
                check(root == parts.first() && seen.add(name))
                if (parts.size == 1) {
                    check(entry.isDirectory)
                    continue
                }
                val target = File(output, parts.drop(1).joinToString("/")).canonicalFile
                check(target.path.startsWith(output.path + File.separator))
                if (entry.isDirectory) {
                    check(target.isDirectory || target.mkdirs())
                    continue
                }
                check(!target.exists() && entry.size in 0..fileLimit)
                check(target.parentFile!!.isDirectory || target.parentFile!!.mkdirs())
                val crc = java.util.zip.CRC32()
                zip.getInputStream(entry).use { stream ->
                    target.outputStream().buffered().use { sink ->
                        var written = 0L
                        while (true) {
                            check(!cancelled.get())
                            val count = stream.read(buffer)
                            if (count < 0) break
                            written += count
                            bytes += count
                            check(written <= entry.size && bytes <= totalLimit)
                            crc.update(buffer, 0, count)
                            sink.write(buffer, 0, count)
                        }
                        check(written == entry.size && crc.value == entry.crc)
                    }
                }
            }
        }
    }
}

internal class Credentials(
    context: Context,
    preferences: String = "secure_session",
    private val alias: String = "deployee-github-session",
) {
    private val prefs = context.getSharedPreferences(preferences, Context.MODE_PRIVATE)
    private fun cipher() = Cipher.getInstance("AES/GCM/NoPadding")

    private fun key(create: Boolean): SecretKey? {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey(alias, null) as? SecretKey)?.let { return it }
        if (!create) return null
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").run {
            init(KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .build())
            generateKey()
        }
    }

    fun read(): String? {
        val value = prefs.getString("session", null) ?: return null
        return try {
            val blob = Base64.decode(value, Base64.NO_WRAP)
            val secret = requireNotNull(key(false))
            val cipher = cipher()
            cipher.init(Cipher.DECRYPT_MODE, secret, GCMParameterSpec(128, blob, 0, 12))
            String(cipher.doFinal(blob, 12, blob.size - 12), Charsets.UTF_8)
        } catch (_: Exception) {
            prefs.edit().remove("session").commit()
            KeyStore.getInstance("AndroidKeyStore").apply { load(null); deleteEntry(alias) }
            null
        }
    }

    fun write(value: String?) {
        val edit = prefs.edit()
        if (value == null) {
            check(edit.remove("session").commit())
            return
        }
        val cipher = cipher()
        cipher.init(Cipher.ENCRYPT_MODE, requireNotNull(key(true)))
        val blob = cipher.iv + cipher.doFinal(value.toByteArray(Charsets.UTF_8))
        check(edit.putString("session", Base64.encodeToString(blob, Base64.NO_WRAP)).commit())
    }
}
