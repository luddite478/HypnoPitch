package com.hypnopitch.app

import android.graphics.Bitmap
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.MediaMuxer
import java.io.File
import kotlin.math.max

/**
 * Encodes RGBA frames to a silent H.264 MP4. [width]/[height] must be even. [fps] typically 30.
 * Contract: Flutter sends raw RGBA row-major; same as [Bitmap] ARGB after conversion.
 */
class RgbaFrameVideoEncoder(
    private val width: Int,
    private val height: Int,
    private val fps: Int,
    private val outputPath: String
) {
    private val encoder: MediaCodec
    private val muxer: MediaMuxer
    private var muxerStarted = false
    private var videoTrackIndex = -1
    private var frameIndex = 0
    private var inputDone = false
    private var outputDone = false
    private val bufferInfo = MediaCodec.BufferInfo()

    private val yuvScratch: ByteArray

    init {
        require(width % 2 == 0 && height % 2 == 0) { "width and height must be even" }
        val outFile = File(outputPath)
        outFile.parentFile?.mkdirs()
        if (outFile.exists()) outFile.delete()

        val videoFormat = MediaFormat.createVideoFormat(MIME_AVC, width, height).apply {
            setInteger(
                MediaFormat.KEY_COLOR_FORMAT,
                MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420Flexible
            )
            setInteger(MediaFormat.KEY_BIT_RATE, bitrateFor(width, height))
            setInteger(MediaFormat.KEY_FRAME_RATE, fps)
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
        }
        encoder = MediaCodec.createEncoderByType(MIME_AVC)
        encoder.configure(videoFormat, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        encoder.start()

        muxer = MediaMuxer(outputPath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        yuvScratch = ByteArray(width * height * 3 / 2)
    }

    fun appendRgbaFrame(rgba: ByteArray) {
        require(!inputDone) { "Encoder already finished" }
        require(rgba.size == width * height * 4) { "Bad RGBA size" }
        val bitmap = rgbaToBitmap(rgba, width, height)
        val yuv = argbToI420(bitmap)
        bitmap.recycle()

        feedOneI420Frame(yuv)
        drainAfterInput()
    }

    fun abort() {
        inputDone = true
        outputDone = true
        try {
            encoder.stop()
        } catch (_: Exception) {
        }
        try {
            encoder.release()
        } catch (_: Exception) {
        }
        if (muxerStarted) {
            try {
                muxer.stop()
            } catch (_: Exception) {
            }
        }
        try {
            muxer.release()
        } catch (_: Exception) {
        }
        File(outputPath).delete()
    }

    fun finish() {
        if (inputDone) {
            return
        }
        var tries = 0
        while (tries < 2000) {
            if (tryQueueEndOfStream()) {
                break
            }
            drainEncoderOnce(10_000L)
            tries++
        }
        inputDone = true
        while (!outputDone) {
            drainEncoderOnce(1_000_000L)
        }
        try {
            encoder.stop()
        } catch (_: Exception) {
        }
        encoder.release()
        if (muxerStarted) {
            try {
                muxer.stop()
            } catch (_: Exception) {
            }
        }
        muxer.release()
    }

    private fun feedOneI420Frame(yuv: ByteArray) {
        var guard = 0
        while (guard < 2000) {
            val inputIndex = encoder.dequeueInputBuffer(TIMEOUT_US)
            if (inputIndex >= 0) {
                val inputBuffer = encoder.getInputBuffer(inputIndex)!!
                inputBuffer.clear()
                inputBuffer.put(yuv)
                val ptsUs = frameIndex * 1_000_000L / fps
                encoder.queueInputBuffer(inputIndex, 0, yuv.size, ptsUs, 0)
                frameIndex++
                return
            }
            drainEncoderOnce(10_000L)
            guard++
        }
        throw IllegalStateException("Could not get encoder input buffer")
    }

    private fun tryQueueEndOfStream(): Boolean {
        val inputIndex = encoder.dequeueInputBuffer(TIMEOUT_US)
        if (inputIndex < 0) return false
        val lastPts = max(frameIndex, 0) * 1_000_000L / max(fps, 1)
        encoder.queueInputBuffer(
            inputIndex,
            0,
            0,
            lastPts,
            MediaCodec.BUFFER_FLAG_END_OF_STREAM
        )
        return true
    }

    private fun drainAfterInput() {
        var iters = 0
        while (iters < 200 && !outputDone) {
            if (!drainEncoderOnce(10_000L)) {
                iters++
            } else {
                iters = 0
            }
        }
    }

    private fun drainEncoderOnce(timeoutUs: Long): Boolean {
        val outputIndex = encoder.dequeueOutputBuffer(bufferInfo, timeoutUs)
        when {
            outputIndex == MediaCodec.INFO_TRY_AGAIN_LATER -> return false
            outputIndex == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                if (!muxerStarted) {
                    videoTrackIndex = muxer.addTrack(encoder.outputFormat)
                    muxer.start()
                    muxerStarted = true
                }
                return true
            }
            outputIndex >= 0 -> {
                val encoded = encoder.getOutputBuffer(outputIndex)
                if (encoded != null && bufferInfo.size > 0 && muxerStarted) {
                    encoded.position(bufferInfo.offset)
                    encoded.limit(bufferInfo.offset + bufferInfo.size)
                    muxer.writeSampleData(videoTrackIndex, encoded, bufferInfo)
                }
                outputDone = bufferInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                encoder.releaseOutputBuffer(outputIndex, false)
                return true
            }
            else -> return false
        }
    }

    private fun rgbaToBitmap(rgba: ByteArray, w: Int, h: Int): Bitmap {
        val pixels = IntArray(w * h)
        var p = 0
        for (i in pixels.indices) {
            val r = rgba[p].toInt() and 0xff
            val g = rgba[p + 1].toInt() and 0xff
            val b = rgba[p + 2].toInt() and 0xff
            val a = rgba[p + 3].toInt() and 0xff
            p += 4
            pixels[i] = (a shl 24) or (r shl 16) or (g shl 8) or b
        }
        val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        bmp.setPixels(pixels, 0, w, 0, 0, w, h)
        return bmp
    }

    private fun argbToI420(bitmap: Bitmap): ByteArray {
        val w = bitmap.width
        val h = bitmap.height
        val pixels = IntArray(w * h)
        bitmap.getPixels(pixels, 0, w, 0, 0, w, h)
        val yuv = yuvScratch
        var yIndex = 0
        var uIndex = w * h
        var vIndex = uIndex + (w * h / 4)
        for (j in 0 until h) {
            for (i in 0 until w) {
                val pixel = pixels[j * w + i]
                val r = pixel shr 16 and 0xff
                val g = pixel shr 8 and 0xff
                val b = pixel and 0xff
                val y = ((66 * r + 129 * g + 25 * b + 128) shr 8) + 16
                yuv[yIndex++] = y.coerceIn(0, 255).toByte()
                if (j % 2 == 0 && i % 2 == 0) {
                    val u = ((-38 * r - 74 * g + 112 * b + 128) shr 8) + 128
                    val v = ((112 * r - 94 * g - 18 * b + 128) shr 8) + 128
                    yuv[uIndex++] = u.coerceIn(0, 255).toByte()
                    yuv[vIndex++] = v.coerceIn(0, 255).toByte()
                }
            }
        }
        return yuv
    }

    private fun bitrateFor(w: Int, h: Int): Int {
        return (w * h * 4).coerceIn(1_500_000, 8_000_000)
    }

    companion object {
        private const val MIME_AVC = "video/avc"
        private const val TIMEOUT_US = 10_000L
    }
}
