package com.deployee.app

import android.content.Context
import android.os.Build
import android.os.StatFs
import android.util.Base64
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedReader
import java.io.File
import java.io.FileOutputStream
import java.io.InputStreamReader
import java.io.OutputStreamWriter
import java.net.HttpURLConnection
import java.net.URL
import java.security.KeyFactory
import java.security.MessageDigest
import java.security.Signature
import java.security.spec.X509EncodedKeySpec
import java.util.ArrayDeque
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import javax.net.ssl.HttpsURLConnection
import javax.net.ssl.SSLContext
import javax.net.ssl.TrustManager
import javax.net.ssl.X509TrustManager
import java.security.cert.X509Certificate

internal enum class VmState {
    STOPPED,
    DOWNLOADING,
    VERIFYING,
    BOOTING,
    RUNNING,
    ERROR,
}

internal class VmRuntime(
    private val context: Context,
    private val runnerCredentials: Credentials,
    private val onEnsureForeground: () -> Unit,
    private val onReleaseForeground: () -> Unit,
    private val onStateChanged: (Map<String, Any?>) -> Unit,
) {
    companion object {
        const val MANAGEMENT_PORT = 9731
        const val WORKLOAD_PORT = 18080
        const val DEFAULT_CPU_CORES = 2
        const val DEFAULT_MEMORY_MIB = 1536
        private const val MIN_API = 28
        private const val REQUIRED_FALLBACK_BYTES = 1_200_000_000L
        private const val DOWNLOAD_FALLBACK_BYTES = 160_000_000L

        // Pinned ECDSA P-256 SPKI DER public key for signed guest runtime manifests.
        private const val MANIFEST_PUBLIC_KEY_B64 =
            "MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAE9i995sqNHNRlfxEPOjbw8kDGqlVEv0ZH9eGVCyXMfqCuB73K42Ld1yGKp//ogg+CvVIyInmvVbiPKrGu97cQCw=="
    }

    private val worker = Executors.newSingleThreadExecutor()
    private val prefs = context.getSharedPreferences("deployee_vm_runtime", Context.MODE_PRIVATE)
    private val rootDir = File(context.filesDir, "vm-runtime")
    private val activeDir = File(rootDir, "active")
    private val stagingDir = File(rootDir, "staging")

    @Volatile
    var state: VmState = VmState.STOPPED
        private set

    @Volatile
    var stageMessage: String = "Stopped"
        private set

    @Volatile
    var lastError: String? = null
        private set

    @Volatile
    var errorCode: String? = null
        private set

    @Volatile
    var phase: String = "stopped"
        private set

    @Volatile
    var speedBytesPerSec: Long = 0L
        private set

    @Volatile
    var downloadBytes: Long = DOWNLOAD_FALLBACK_BYTES
        private set

    @Volatile
    var downloadedBytes: Long = 0L
        private set

    @Volatile
    var requiredStorageBytes: Long = REQUIRED_FALLBACK_BYTES
        private set

    @Volatile
    var killedUnexpectedly: Boolean = false
        private set

    @Volatile
    private var qemuProcess: Process? = null

    @Volatile
    private var qemuStdin: OutputStreamWriter? = null

    private val setupCancel = AtomicBoolean(false)
    private val vmStopRequested = AtomicBoolean(false)
    private val consoleLogs = ArrayDeque<String>(64)

    init {
        if (prefs.getBoolean("desired_running", false)) {
            killedUnexpectedly = true
            prefs.edit().putBoolean("desired_running", false).apply()
            stageMessage = "Stopped unexpectedly by Android"
            phase = "error"
            errorCode = "vm_killed"
        }
        loadInstalledMetadata()
    }

    private fun loadInstalledMetadata() {
        val metaFile = File(activeDir, "active.json")
        if (!metaFile.isFile) return
        try {
            val obj = JSONObject(metaFile.readText(Charsets.UTF_8))
            downloadBytes = obj.optLong("downloadBytes", DOWNLOAD_FALLBACK_BYTES)
            requiredStorageBytes = obj.optLong("requiredStorageBytes", REQUIRED_FALLBACK_BYTES)
        } catch (_: Exception) {
        }
    }

    private fun qemuBinary(): File =
        File(context.applicationInfo.nativeLibraryDir, "libqemu_system_aarch64.so")

    private fun kvmAvailable(): Boolean {
        val dev = File("/dev/kvm")
        return dev.exists() && dev.canRead() && dev.canWrite()
    }

    private fun payloadInstalled(): Boolean {
        if (!File(activeDir, "active.json").isFile) return false
        return listOf("kernel", "initramfs", "root.qcow2").all { File(activeDir, it).let { f -> f.isFile && f.length() > 0 } }
    }

    private fun installedVersion(): String? {
        val meta = File(activeDir, "active.json")
        if (!meta.isFile) return null
        return try {
            JSONObject(meta.readText(Charsets.UTF_8)).optString("version").ifBlank { null }
        } catch (_: Exception) {
            null
        }
    }

    fun isRunningOrBooting(): Boolean =
        state == VmState.BOOTING || state == VmState.RUNNING

    fun status(): Map<String, Any?> {
        val abis = Build.SUPPORTED_ABIS.toList()
        val isArm64 = abis.contains("arm64-v8a")
        val apiOk = Build.VERSION.SDK_INT >= MIN_API
        val binary = qemuBinary()
        val binaryReady = binary.isFile && binary.canExecute()
        val supported = isArm64 && apiOk && binaryReady
        val unsupportedReason = when {
            !isArm64 -> "Embedded Docker VM requires an ARM64 (arm64-v8a) device."
            !apiOk -> "Embedded Docker VM requires Android 9 (API 28) or newer."
            !binaryReady -> "Embedded QEMU binary is not available in this build."
            else -> null
        }
        val availableBytes = StatFs(context.filesDir.path).availableBytes
        return mapOf(
            "supported" to supported,
            "reason" to unsupportedReason,
            "arch" to (abis.firstOrNull() ?: "unknown"),
            "qemuBinaryReady" to binaryReady,
            "kvmAvailable" to kvmAvailable(),
            "payloadInstalled" to payloadInstalled(),
            "payloadVersion" to installedVersion(),
            "availableStorageBytes" to availableBytes,
            "state" to state.name.lowercase(),
            "phase" to phase,
            "stage" to stageMessage,
            "downloadBytes" to downloadBytes,
            "totalBytes" to downloadBytes,
            "downloadedBytes" to downloadedBytes,
            "bytesDownloaded" to downloadedBytes,
            "speedBytesPerSec" to speedBytesPerSec,
            "requiredStorageBytes" to requiredStorageBytes,
            "managementPort" to MANAGEMENT_PORT,
            "workloadPort" to WORKLOAD_PORT,
            "lastError" to lastError,
            "errorCode" to errorCode,
            "killedUnexpectedly" to killedUnexpectedly,
            "consoleTail" to synchronized(consoleLogs) { consoleLogs.joinToString("\n") },
        )
    }

    private fun emitState() {
        onStateChanged(status())
    }

    fun setupPayload(manifestUrl: String, onDone: (Result<Map<String, Any?>>) -> Unit) {
        if (state == VmState.DOWNLOADING || state == VmState.VERIFYING) {
            onDone(Result.failure(IllegalStateException("Runtime setup is already in progress.")))
            return
        }
        setupCancel.set(false)
        killedUnexpectedly = false
        lastError = null
        errorCode = null
        speedBytesPerSec = 0L
        state = VmState.DOWNLOADING
        phase = "downloading"
        stageMessage = "Fetching signed runtime manifest"
        emitState()

        worker.execute {
            try {
                val manifestBytes = downloadBytesSimple(manifestUrl)
                val envelope = JSONObject(String(manifestBytes, Charsets.UTF_8))
                val payloadB64 = envelope.getString("payload")
                val signatureB64 = envelope.getString("signature")
                val payloadBytes = Base64.decode(payloadB64, Base64.DEFAULT)
                val sigBytes = Base64.decode(signatureB64, Base64.DEFAULT)
                verifyManifestSignature(payloadBytes, sigBytes)

                val manifest = JSONObject(String(payloadBytes, Charsets.UTF_8))
                val version = manifest.getString("version")
                require(version.matches(Regex("[A-Za-z0-9._-]{1,64}"))) { "Invalid runtime version." }
                require(manifest.getString("arch") == "arm64") { "Unsupported runtime architecture." }

                val totalDownload = manifest.getLong("downloadBytes")
                val requiredBytes = manifest.getLong("requiredStorageBytes")
                downloadBytes = totalDownload
                requiredStorageBytes = requiredBytes

                val available = StatFs(context.filesDir.path).availableBytes
                if (available < requiredBytes) {
                    val neededMb = (requiredBytes / (1024 * 1024)).coerceAtLeast(1)
                    val availMb = (available / (1024 * 1024)).coerceAtLeast(0)
                    throw LowStorageException(
                        "Not enough free storage. Need ${neededMb} MiB free, have ${availMb} MiB."
                    )
                }

                val versionStage = File(stagingDir, version)
                versionStage.mkdirs()

                val files: JSONArray = manifest.getJSONArray("files")
                var completedBefore = 0L
                val expectedNames = setOf("kernel", "initramfs", "root.qcow2")
                val seenNames = mutableSetOf<String>()

                for (i in 0 until files.length()) {
                    if (setupCancel.get()) throw InterruptedException("Setup cancelled.")
                    val entry = files.getJSONObject(i)
                    val name = entry.getString("name")
                    require(name in expectedNames && seenNames.add(name)) { "Unexpected payload file: $name" }
                    val expectedSize = entry.getLong("size")
                    val expectedSha = entry.getString("sha256").lowercase()
                    val fileUrl = entry.getString("url")

                    val finalPart = File(versionStage, "$name.part")
                    val verifiedFile = File(versionStage, name)
                    if (verifiedFile.isFile && verifiedFile.length() == expectedSize &&
                        sha256File(verifiedFile) == expectedSha
                    ) {
                        completedBefore += expectedSize
                        downloadedBytes = completedBefore
                        emitState()
                        continue
                    }

                    stageMessage = "Downloading $name"
                    phase = "downloading"
                    emitState()
                    downloadWithResume(fileUrl, finalPart, expectedSize, completedBefore)
                    completedBefore += expectedSize

                    state = VmState.VERIFYING
                    phase = "verifying"
                    speedBytesPerSec = 0L
                    stageMessage = "Verifying $name"
                    emitState()
                    if (finalPart.length() != expectedSize) {
                        finalPart.delete()
                        throw IllegalStateException("Size mismatch for $name.")
                    }
                    val actualSha = sha256File(finalPart)
                    if (actualSha != expectedSha) {
                        finalPart.delete()
                        throw IllegalStateException("Checksum verification failed for $name.")
                    }
                    if (verifiedFile.exists()) verifiedFile.delete()
                    check(finalPart.renameTo(verifiedFile)) { "Could not stage $name." }
                    state = VmState.DOWNLOADING
                }

                require(seenNames == expectedNames) { "Runtime manifest is incomplete." }

                stageMessage = "Activating runtime $version"
                state = VmState.VERIFYING
                phase = "extracting"
                emitState()
                activeDir.mkdirs()
                for (name in expectedNames) {
                    val src = File(versionStage, name)
                    val dst = File(activeDir, name)
                    if (dst.exists()) dst.delete()
                    check(src.renameTo(dst)) { "Could not activate $name." }
                }
                File(activeDir, "active.json").writeText(
                    JSONObject()
                        .put("version", version)
                        .put("downloadBytes", totalDownload)
                        .put("requiredStorageBytes", requiredBytes)
                        .toString(),
                    Charsets.UTF_8,
                )
                versionStage.deleteRecursively()
                state = VmState.STOPPED
                phase = "ready"
                speedBytesPerSec = 0L
                stageMessage = "Runtime ready ($version)"
                emitState()
                onDone(Result.success(status()))
            } catch (error: Exception) {
                state = VmState.ERROR
                phase = "error"
                speedBytesPerSec = 0L
                errorCode = when (error) {
                    is LowStorageException -> "low_storage"
                    is SecurityException -> "signature_invalid"
                    is InterruptedException -> "cancelled"
                    is java.io.IOException -> "network_error"
                    else -> "vm_setup"
                }
                lastError = error.message ?: "Runtime setup failed."
                stageMessage = "Setup failed"
                emitState()
                onDone(Result.failure(error))
            }
        }
    }

    fun cancelSetup() {
        setupCancel.set(true)
    }

    fun startVm(
        cpuCores: Int = DEFAULT_CPU_CORES,
        memoryMib: Int = DEFAULT_MEMORY_MIB,
        onDone: (Result<Map<String, Any?>>) -> Unit,
    ) {
        if (state == VmState.RUNNING && qemuProcess?.isAlive == true) {
            onDone(Result.success(status()))
            return
        }
        if (state == VmState.BOOTING) {
            onDone(Result.failure(IllegalStateException("VM is already booting.")))
            return
        }
        val binary = qemuBinary()
        if (!binary.isFile || !binary.canExecute()) {
            val err = IllegalStateException("Embedded QEMU binary is missing or not executable.")
            state = VmState.ERROR
            lastError = err.message
            emitState()
            onDone(Result.failure(err))
            return
        }
        if (!payloadInstalled()) {
            val err = IllegalStateException("Docker runtime payload is not installed yet.")
            state = VmState.ERROR
            lastError = err.message
            emitState()
            onDone(Result.failure(err))
            return
        }

        vmStopRequested.set(false)
        killedUnexpectedly = false
        lastError = null
        errorCode = null
        state = VmState.BOOTING
        phase = "booting"
        stageMessage = "Starting Android foreground service"
        synchronized(consoleLogs) { consoleLogs.clear() }
        emitState()

        onEnsureForeground()

        worker.execute {
            try {
                prefs.edit().putBoolean("desired_running", true).apply()
                val cores = cpuCores.coerceIn(1, 8)
                val mem = memoryMib.coerceIn(768, 4096)
                val accel = if (kvmAvailable()) "kvm" else "tcg,thread=multi"

                val cmd = listOf(
                    binary.absolutePath,
                    "-machine", "virt",
                    "-cpu", "max",
                    "-accel", accel,
                    "-smp", cores.toString(),
                    "-m", mem.toString(),
                    "-kernel", File(activeDir, "kernel").absolutePath,
                    "-initrd", File(activeDir, "initramfs").absolutePath,
                    "-append", "root=/dev/vda rootfstype=ext4 rw console=ttyAMA0",
                    "-drive", "file=${File(activeDir, "root.qcow2").absolutePath},if=none,id=root,format=qcow2",
                    "-device", "virtio-blk-pci,drive=root",
                    "-netdev", "user,id=net,hostfwd=tcp:127.0.0.1:$MANAGEMENT_PORT-:$MANAGEMENT_PORT,hostfwd=tcp:127.0.0.1:$WORKLOAD_PORT-:$WORKLOAD_PORT",
                    "-device", "virtio-net-pci,netdev=net,romfile=",
                    "-display", "none",
                    "-monitor", "none",
                    "-serial", "stdio",
                )

                stageMessage = "Booting Alpine Linux ARM64 guest"
                emitState()

                val pb = ProcessBuilder(cmd)
                    .directory(activeDir)
                    .redirectErrorStream(true)
                Log.i("DePloyeeVm", "Launching QEMU: cores=$cores mem=${mem}M accel=$accel")
                val process = pb.start()
                qemuProcess = process
                qemuStdin = OutputStreamWriter(process.outputStream, Charsets.UTF_8)

                val bootstrapLine = AtomicBoolean(false)
                var parsedToken: String? = null
                var parsedFingerprint: String? = null
                val readerThread = Thread({
                    try {
                        val reader = BufferedReader(InputStreamReader(process.inputStream, Charsets.UTF_8))
                        var line: String?
                        while (reader.readLine().also { line = it } != null) {
                            val text = line!!
                            if (text.contains("DEPLOYEE_BOOTSTRAP:")) {
                                val raw = text.substringAfter("DEPLOYEE_BOOTSTRAP:").trim()
                                try {
                                    val json = JSONObject(raw)
                                    parsedToken = json.optString("token").ifBlank { null }
                                    parsedFingerprint = json.optString("fingerprint").ifBlank { null }
                                    bootstrapLine.set(true)
                                } catch (_: Exception) {
                                }
                                continue
                            }
                            synchronized(consoleLogs) {
                                if (consoleLogs.size >= 60) consoleLogs.removeFirst()
                                consoleLogs.addLast(text)
                            }
                            Log.i("DePloyeeVm", text)
                        }
                    } catch (_: Exception) {
                    }
                    // Process exited
                    if (!vmStopRequested.get() && state != VmState.STOPPED) {
                        state = VmState.ERROR
                        lastError = "QEMU exited unexpectedly."
                        stageMessage = "VM stopped unexpectedly"
                        killedUnexpectedly = true
                        prefs.edit().putBoolean("desired_running", false).apply()
                        onReleaseForeground()
                        emitState()
                    }
                }, "deployee-qemu-console")
                readerThread.isDaemon = true
                readerThread.start()

                // Poll guest console for bootstrap credentials (and/or existing saved credentials)
                val bootDeadline = System.currentTimeMillis() + 240_000L
                while (System.currentTimeMillis() < bootDeadline) {
                    if (vmStopRequested.get() || !process.isAlive) {
                        throw IllegalStateException("VM stopped before finishing boot.")
                    }
                    if (!bootstrapLine.get()) {
                        try {
                            qemuStdin?.apply {
                                write(
                                    "if [ -f /var/lib/deployee/runner/bootstrap.json ]; then " +
                                        "printf '\\nDEPLOYEE_BOOTSTRAP:%s\\n' \"$(cat /var/lib/deployee/runner/bootstrap.json)\"; fi\n"
                                )
                                flush()
                            }
                        } catch (_: Exception) {
                        }
                    }
                    if (parsedToken != null && parsedFingerprint != null) {
                        break
                    }
                    Thread.sleep(2000)
                }

                val token = parsedToken
                val fingerprint = parsedFingerprint
                if (token == null || fingerprint == null) {
                    throw IllegalStateException("Timed out waiting for guest runner bootstrap.")
                }

                val pairingJson = JSONObject()
                    .put("address", "https://127.0.0.1:$MANAGEMENT_PORT")
                    .put("token", token)
                    .put("fingerprint", fingerprint)
                    .toString()
                runnerCredentials.write(pairingJson)

                stageMessage = "Waiting for Docker Engine inside VM"
                phase = "probing"
                emitState()

                val dockerDeadline = System.currentTimeMillis() + 120_000L
                var dockerReady = false
                while (System.currentTimeMillis() < dockerDeadline) {
                    if (vmStopRequested.get() || !process.isAlive) {
                        throw IllegalStateException("VM stopped while waiting for Docker.")
                    }
                    if (probeRunnerResources(token, fingerprint)) {
                        dockerReady = true
                        break
                    }
                    Thread.sleep(2000)
                }
                if (!dockerReady) {
                    throw IllegalStateException("Docker Engine inside the VM did not become ready in time.")
                }

                state = VmState.RUNNING
                phase = "ready"
                stageMessage = "Docker VM running"
                emitState()
                onDone(Result.success(status()))
            } catch (error: Exception) {
                Log.e("DePloyeeVm", "startVm failed: ${error.message}", error)
                stopVmInternal(clearDesired = true)
                state = VmState.ERROR
                phase = "error"
                errorCode = "vm_launch_failed"
                lastError = error.message ?: "Failed to start Docker VM."
                stageMessage = "Boot failed"
                emitState()
                onDone(Result.failure(error))
            }
        }
    }

    fun stopVm(onDone: (() -> Unit)? = null) {
        worker.execute {
            stopVmInternal(clearDesired = true)
            onDone?.invoke()
        }
    }

    private fun stopVmInternal(clearDesired: Boolean) {
        vmStopRequested.set(true)
        if (clearDesired) {
            prefs.edit().putBoolean("desired_running", false).apply()
        }
        val proc = qemuProcess
        if (proc != null && proc.isAlive) {
            try {
                qemuStdin?.apply {
                    write("poweroff\n")
                    flush()
                }
                var waited = 0
                while (proc.isAlive && waited < 6000) {
                    Thread.sleep(250)
                    waited += 250
                }
            } catch (_: Exception) {
            }
            if (proc.isAlive) {
                proc.destroy()
                Thread.sleep(500)
                if (proc.isAlive) proc.destroyForcibly()
            }
        }
        qemuProcess = null
        qemuStdin = null
        if (state != VmState.ERROR) {
            state = VmState.STOPPED
            phase = "stopped"
            stageMessage = "Stopped"
        }
        onReleaseForeground()
        emitState()
    }

    private fun verifyManifestSignature(payloadBytes: ByteArray, sigBytes: ByteArray) {
        val pubBytes = Base64.decode(MANIFEST_PUBLIC_KEY_B64, Base64.DEFAULT)
        val keySpec = X509EncodedKeySpec(pubBytes)
        val publicKey = KeyFactory.getInstance("EC").generatePublic(keySpec)
        val sig = Signature.getInstance("SHA256withECDSA")
        sig.initVerify(publicKey)
        sig.update(payloadBytes)
        if (!sig.verify(sigBytes)) {
            throw SecurityException("Runtime manifest signature verification failed.")
        }
    }

    private fun downloadBytesSimple(urlString: String): ByteArray {
        val url = URL(urlString)
        require(url.protocol == "https" || (url.protocol == "http" && url.host == "127.0.0.1")) {
            "Runtime manifest URL must use HTTPS."
        }
        val conn = (url.openConnection() as HttpURLConnection).apply {
            connectTimeout = 15_000
            readTimeout = 30_000
            instanceFollowRedirects = true
        }
        try {
            val code = conn.responseCode
            if (code !in 200..299) {
                throw IllegalStateException("Manifest download failed (HTTP $code).")
            }
            return conn.inputStream.use { it.readBytes() }
        } finally {
            conn.disconnect()
        }
    }

    private fun downloadWithResume(
        urlString: String,
        partFile: File,
        expectedSize: Long,
        completedBefore: Long,
    ) {
        val url = URL(urlString)
        require(url.protocol == "https" || (url.protocol == "http" && url.host == "127.0.0.1")) {
            "Runtime payload URL must use HTTPS."
        }
        var existing = if (partFile.isFile) partFile.length() else 0L
        if (existing > expectedSize) {
            partFile.delete()
            existing = 0L
        }
        if (existing == expectedSize && expectedSize > 0L) {
            downloadedBytes = completedBefore + existing
            emitState()
            return
        }

        val conn = (url.openConnection() as HttpURLConnection).apply {
            connectTimeout = 15_000
            readTimeout = 60_000
            instanceFollowRedirects = true
            if (existing > 0L) {
                setRequestProperty("Range", "bytes=$existing-")
            }
        }
        try {
            val code = conn.responseCode
            val append = when {
                existing > 0L && code == 206 -> true
                code in 200..299 -> {
                    existing = 0L
                    false
                }
                else -> throw IllegalStateException("Payload download failed (HTTP $code).")
            }
            var total = existing
            var lastEmit = System.currentTimeMillis()
            var bytesSinceEmit = 0L
            conn.inputStream.use { input ->
                FileOutputStream(partFile, append).use { output ->
                    val buf = ByteArray(64 * 1024)
                    while (true) {
                        if (setupCancel.get()) throw InterruptedException("Setup cancelled.")
                        val n = input.read(buf)
                        if (n < 0) break
                        output.write(buf, 0, n)
                        total += n
                        bytesSinceEmit += n
                        downloadedBytes = completedBefore + total
                        val now = System.currentTimeMillis()
                        val elapsedMs = now - lastEmit
                        if (elapsedMs > 300) {
                            speedBytesPerSec = (bytesSinceEmit * 1000L) / elapsedMs.coerceAtLeast(1L)
                            bytesSinceEmit = 0L
                            lastEmit = now
                            emitState()
                        }
                    }
                }
            }
            speedBytesPerSec = 0L
            downloadedBytes = completedBefore + total
            emitState()
        } finally {
            conn.disconnect()
        }
    }

    private fun sha256File(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buf = ByteArray(64 * 1024)
            while (true) {
                val n = input.read(buf)
                if (n < 0) break
                digest.update(buf, 0, n)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    private fun probeRunnerResources(token: String, expectedFingerprint: String): Boolean {
        return try {
            val trustManager = object : X509TrustManager {
                override fun checkClientTrusted(chain: Array<X509Certificate>, authType: String) {}
                override fun checkServerTrusted(chain: Array<X509Certificate>, authType: String) {
                    val cert = chain.firstOrNull() ?: throw SecurityException("No server certificate.")
                    val fp = MessageDigest.getInstance("SHA-256").digest(cert.encoded)
                        .joinToString("") { "%02x".format(it) }
                    if (fp != expectedFingerprint.lowercase()) {
                        throw SecurityException("Pinned certificate fingerprint mismatch.")
                    }
                }
                override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
            }
            val sslCtx = SSLContext.getInstance("TLS")
            sslCtx.init(null, arrayOf<TrustManager>(trustManager), null)
            val url = URL("https://127.0.0.1:$MANAGEMENT_PORT/v1/resources")
            val conn = (url.openConnection() as HttpsURLConnection).apply {
                sslSocketFactory = sslCtx.socketFactory
                hostnameVerifier = javax.net.ssl.HostnameVerifier { hostname, _ -> hostname == "127.0.0.1" }
                connectTimeout = 4000
                readTimeout = 10000
                setRequestProperty("Authorization", "Bearer $token")
            }
            try {
                val code = conn.responseCode
                if (code != 200) {
                    Log.w("DePloyeeVm", "probeRunnerResources HTTP $code")
                }
                code == 200
            } finally {
                conn.disconnect()
            }
        } catch (e: Exception) {
            Log.w("DePloyeeVm", "probeRunnerResources failed: ${e.javaClass.simpleName}: ${e.message}")
            false
        }
    }

    class LowStorageException(message: String) : IllegalStateException(message)
}
