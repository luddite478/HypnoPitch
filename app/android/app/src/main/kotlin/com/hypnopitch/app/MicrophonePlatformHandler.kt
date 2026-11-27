package com.hypnopitch.app

import android.content.Context
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.security.DigestInputStream
import java.security.MessageDigest
import java.util.concurrent.Executors

/** Android device discovery and immutable model installation. Native owns audio. */
class MicrophonePlatformHandler(context: Context, messenger: BinaryMessenger) {
    private val context = context.applicationContext
    private val channel = MethodChannel(messenger, "hypnopitch/microphone")
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private data class Verified(val length: Long, val modified: Long, val hash: String)
    private val verified = mutableMapOf<String, Verified>() // Worker-only, per artifact/version.

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "builtinDevices" -> {
                    val audio = this.context.getSystemService(AudioManager::class.java)
                    val input = audio.getDevices(AudioManager.GET_DEVICES_INPUTS)
                        .firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_MIC }
                    val output = audio.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
                        .firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER }
                    if (input == null || output == null) {
                        result.error("builtin_unavailable", "Phone microphone and speaker are unavailable.", null)
                    } else {
                        result.success(mapOf("input" to input.id, "output" to output.id))
                    }
                }
                "audioRoutes", "selectDevices" -> {
                    val audio = this.context.getSystemService(AudioManager::class.java)
                    val inputs = audio.getDevices(AudioManager.GET_DEVICES_INPUTS)
                    val outputs = audio.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
                    fun wired(device: AudioDeviceInfo) = device.type in setOf(
                        AudioDeviceInfo.TYPE_WIRED_HEADSET, AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
                        AudioDeviceInfo.TYPE_USB_HEADSET, AudioDeviceInfo.TYPE_USB_DEVICE,
                        AudioDeviceInfo.TYPE_LINE_ANALOG)
                    val wiredInput = inputs.firstOrNull { wired(it) }
                    val wiredOutput = outputs.firstOrNull { wired(it) }
                    if (call.method == "audioRoutes") {
                        result.success(mapOf("mask" to
                            ((if (wiredInput != null) 1 else 0) or (if (wiredOutput != null) 2 else 0))))
                    } else {
                        val useWiredInput = call.argument<Boolean>("wiredInput") == true
                        val useWiredOutput = call.argument<Boolean>("wiredOutput") == true
                        val input = if (useWiredInput) wiredInput else inputs.firstOrNull {
                            it.type == AudioDeviceInfo.TYPE_BUILTIN_MIC }
                        val output = if (useWiredOutput) wiredOutput else outputs.firstOrNull {
                            it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER }
                        if (input == null || output == null) {
                            result.error("route_unavailable", "Selected wired device is unavailable. Check microphone settings.", null)
                        } else result.success(mapOf("input" to input.id, "output" to output.id))
                    }
                }
                "prepareModels" -> {
                    val hashes = call.arguments as? Map<*, *>
                    if (hashes == null || hashes.isEmpty() || hashes.any { (name, hash) ->
                            name !is String || !name.matches(Regex("[A-Za-z0-9_.-]+")) ||
                                hash !is String || !hash.matches(Regex("[0-9a-f]{64}"))
                        }) {
                        result.error("invalid_models", "Invalid microphone model manifest.", null)
                    } else worker.execute {
                        try {
                            val directory = File(this.context.filesDir, "mic_models")
                            check(directory.isDirectory || directory.mkdirs())
                            for ((name, hash) in hashes) install(directory, name as String, hash as String)
                            main.post { result.success(directory.path) }
                        } catch (error: Exception) {
                            main.post { result.error("model_install", "Could not verify microphone models: ${error.message}", null) }
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun install(directory: File, name: String, expected: String) {
        val destination = File(directory, name)
        val stamp = Verified(destination.length(), destination.lastModified(), expected)
        if (destination.isFile && verified[name] == stamp) return
        if (destination.isFile && digest(destination) == expected) {
            verified[name] = stamp
            return
        }
        val temporary = File.createTempFile(name, ".tmp", directory)
        try {
            val digest = MessageDigest.getInstance("SHA-256")
            DigestInputStream(context.assets.open("mic_models/$name"), digest).use { input ->
                temporary.outputStream().use { output -> input.copyTo(output) }
            }
            check(hex(digest.digest()) == expected) { "Bundled model integrity check failed." }
            Files.move(temporary.toPath(), destination.toPath(),
                StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
            verified[name] = Verified(destination.length(), destination.lastModified(), expected)
        } finally {
            temporary.delete()
        }
    }

    private fun digest(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        DigestInputStream(file.inputStream(), digest).use { input ->
            val buffer = ByteArray(16384)
            while (input.read(buffer) >= 0) { /* Streaming avoids a model-sized allocation. */ }
        }
        return hex(digest.digest())
    }

    private fun hex(bytes: ByteArray) = bytes.joinToString("") { "%02x".format(it.toInt() and 255) }

    fun dispose() {
        channel.setMethodCallHandler(null)
        worker.shutdown()
    }
}
