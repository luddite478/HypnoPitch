package com.hypnopitch.app

import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.ln
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sqrt

/**
 * Cross-platform contract (mirror iOS): for each of [frameCount] time windows, RMS of mono
 * normalized ~0..1 for drawing in Flutter.
 */
object AudioPeakEnvelopeExtractor {
    private const val DEFAULT_FLOOR = 0.02f

    private data class DecodedMono(
        val samples: FloatArray,
        val sampleRate: Int
    )
    fun extractPcmRmsPerFrame(audioPath: String, frameCount: Int, targetDurationMs: Long): FloatArray {
        require(frameCount > 0) { "frameCount must be positive" }
        val decoded = decodeMonoPcm(audioPath)
        val mono = decoded.samples
        val n = mono.size
        if (n == 0) {
            return FloatArray(frameCount) { 0.05f }
        }

        val durationMs = if (targetDurationMs > 0) {
            targetDurationMs
        } else {
            (n * 1000L) / decoded.sampleRate
        }
        if (durationMs <= 0) {
            return FloatArray(frameCount) { 0.05f }
        }

        val out = FloatArray(frameCount)
        for (f in 0 until frameCount) {
            val start = ((f.toLong() * n) / frameCount).toInt()
            val end = (((f + 1).toLong() * n) / frameCount).toInt()
            var sumSq = 0.0
            var c = 0
            for (i in start until min(max(end, start), n)) {
                val v = mono[i].toDouble()
                sumSq += v * v
                c++
            }
            if (c > 0) {
                val rms = sqrt(sumSq / c)
                out[f] = rms.toFloat().coerceIn(DEFAULT_FLOOR, 1f)
            } else {
                out[f] = DEFAULT_FLOOR
            }
        }
        return out
    }

    fun extractSpectrumPerFrame(
        audioPath: String,
        frameCount: Int,
        targetDurationMs: Long,
        bandCount: Int
    ): FloatArray {
        require(frameCount > 0) { "frameCount must be positive" }
        require(bandCount > 0) { "bandCount must be positive" }

        val decoded = decodeMonoPcm(audioPath)
        val mono = decoded.samples
        val n = mono.size
        if (n == 0) {
            return FloatArray(frameCount * bandCount) { DEFAULT_FLOOR }
        }
        val sampleRate = decoded.sampleRate.toDouble()
        val minFreq = 30.0
        val nyquist = sampleRate * 0.5
        val maxFreq = min(18_000.0, nyquist * 0.98)
        if (maxFreq <= minFreq) {
            return FloatArray(frameCount * bandCount) { DEFAULT_FLOOR }
        }
        val hzRatio = maxFreq / minFreq

        val analysisWindowSize = when {
            n >= 4096 -> 4096
            n >= 2048 -> 2048
            n >= 1024 -> 1024
            n >= 512 -> 512
            else -> n
        }
        val raw = FloatArray(frameCount * bandCount)
        var globalMax = 0f
        for (f in 0 until frameCount) {
            val center = (((f + 0.5) * n) / frameCount).toInt()
            var start = center - analysisWindowSize / 2
            if (start < 0) {
                start = 0
            }
            if (start + analysisWindowSize > n) {
                start = max(0, n - analysisWindowSize)
            }
            val len = min(analysisWindowSize, n - start)
            if (len < 8) {
                continue
            }
            for (b in 0 until bandCount) {
                val t0 = b.toDouble() / bandCount.toDouble()
                val t1 = (b + 1).toDouble() / bandCount.toDouble()
                val low = minFreq * hzRatio.pow(t0)
                val high = minFreq * hzRatio.pow(t1)
                val centerHz = sqrt(low * high)
                val mag = goertzelMagnitude(
                    samples = mono,
                    start = start,
                    length = len,
                    sampleRate = sampleRate,
                    targetHz = centerHz
                )
                val idx = f * bandCount + b
                raw[idx] = mag
                if (mag > globalMax) {
                    globalMax = mag
                }
            }
        }

        if (globalMax <= 0f) {
            return FloatArray(frameCount * bandCount) { DEFAULT_FLOOR }
        }
        val logDen = ln(1.0 + 18.0)
        for (i in raw.indices) {
            val nrm = (raw[i] / globalMax).coerceIn(0f, 1f).toDouble()
            val logAmp = ln(1.0 + nrm * 18.0) / logDen
            raw[i] = logAmp.toFloat().coerceIn(DEFAULT_FLOOR, 1f)
        }
        return raw
    }

    private fun goertzelMagnitude(
        samples: FloatArray,
        start: Int,
        length: Int,
        sampleRate: Double,
        targetHz: Double
    ): Float {
        val k = ((0.5 + (length * targetHz / sampleRate)).toInt()).coerceAtLeast(1)
        val omega = (2.0 * PI * k) / length
        val coeff = 2.0 * cos(omega)
        var sPrev = 0.0
        var sPrev2 = 0.0
        val denom = max(length - 1, 1).toDouble()
        for (i in 0 until length) {
            val w = 0.5 - 0.5 * cos((2.0 * PI * i) / denom)
            val sample = samples[start + i] * w
            val s = sample + coeff * sPrev - sPrev2
            sPrev2 = sPrev
            sPrev = s
        }
        val power = sPrev2 * sPrev2 + sPrev * sPrev - coeff * sPrev * sPrev2
        if (power <= 0.0) {
            return 0f
        }
        return (sqrt(power) / length.toDouble()).toFloat()
    }

    private fun decodeMonoPcm(audioPath: String): DecodedMono {
        val extractor = MediaExtractor()
        extractor.setDataSource(audioPath)
        val trackIndex = selectAudioTrackIndex(extractor)
            ?: run {
                extractor.release()
                throw IllegalStateException("No audio track")
            }
        extractor.selectTrack(trackIndex)
        val format = extractor.getTrackFormat(trackIndex)
        val mime = format.getString(MediaFormat.KEY_MIME) ?: "audio/mpeg"
        val decoder = MediaCodec.createDecoderByType(mime)
        decoder.configure(format, null, null, 0)
        decoder.start()

        val allSamples = ArrayList<Short>(4096 * 4)
        val bufferInfo = MediaCodec.BufferInfo()
        var inputEos = false
        var outputEos = false
        var sampleRate = 44100

        while (!outputEos) {
            if (!inputEos) {
                val inIdx = decoder.dequeueInputBuffer(10_000L)
                if (inIdx >= 0) {
                    val buf = decoder.getInputBuffer(inIdx)!!
                    val sampleSize = extractor.readSampleData(buf, 0)
                    if (sampleSize < 0) {
                        decoder.queueInputBuffer(
                            inIdx,
                            0,
                            0,
                            0L,
                            MediaCodec.BUFFER_FLAG_END_OF_STREAM
                        )
                        inputEos = true
                    } else {
                        val pts = extractor.sampleTime
                        decoder.queueInputBuffer(
                            inIdx,
                            0,
                            sampleSize,
                            pts,
                            0
                        )
                        extractor.advance()
                    }
                }
            }
            val outIdx = decoder.dequeueOutputBuffer(bufferInfo, 10_000L)
            when {
                outIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                    val newFormat = decoder.outputFormat
                    if (newFormat.containsKey(MediaFormat.KEY_SAMPLE_RATE)) {
                        sampleRate = newFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                    }
                }
                outIdx >= 0 -> {
                    val isEos = bufferInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                    val outBuffer = decoder.getOutputBuffer(outIdx)!!
                    if (bufferInfo.size > 0) {
                        outBuffer.position(bufferInfo.offset)
                        outBuffer.limit(bufferInfo.offset + bufferInfo.size)
                        appendPcm16ToMono(outBuffer, allSamples, decoder.outputFormat)
                    }
                    outputEos = isEos
                    decoder.releaseOutputBuffer(outIdx, false)
                }
            }
        }
        decoder.stop()
        decoder.release()
        extractor.release()

        val mono = FloatArray(allSamples.size)
        for (i in allSamples.indices) {
            mono[i] = (allSamples[i].toInt() / 32768.0f).coerceIn(-1f, 1f)
        }
        return DecodedMono(samples = mono, sampleRate = sampleRate)
    }

    private fun selectAudioTrackIndex(extractor: MediaExtractor): Int? {
        for (i in 0 until extractor.trackCount) {
            val format = extractor.getTrackFormat(i)
            val mime = format.getString(MediaFormat.KEY_MIME) ?: continue
            if (mime.startsWith("audio/")) return i
        }
        return null
    }

    private fun appendPcm16ToMono(
        buf: ByteBuffer,
        out: ArrayList<Short>,
        newFormat: MediaFormat
    ) {
        val channelCount = if (newFormat.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) {
            newFormat.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
        } else 2
        buf.order(ByteOrder.LITTLE_ENDIAN)
        if (buf.remaining() < 2) return

        val mime = newFormat.getString(MediaFormat.KEY_MIME) ?: ""
        if (mime.contains("float", ignoreCase = true)) {
            val fc = (buf.remaining() / 4) / max(channelCount, 1)
            repeat(fc) {
                if (channelCount >= 2 && buf.remaining() >= 8) {
                    val f1 = buf.float
                    val f2 = buf.float
                    val m = (f1 + f2) / 2f
                    out.add((m * 32767f).toInt().toShort().coerceIn(Short.MIN_VALUE, Short.MAX_VALUE))
                } else if (buf.remaining() >= 4) {
                    val f1 = buf.float
                    out.add((f1 * 32767f).toInt().toShort().coerceIn(Short.MIN_VALUE, Short.MAX_VALUE))
                }
            }
            return
        }

        when (channelCount) {
            1 -> {
                val samples = buf.remaining() / 2
                repeat(samples) { out.add(buf.short) }
            }
            else -> {
                val pairs = buf.remaining() / 4
                repeat(pairs) {
                    if (buf.remaining() < 4) return
                    val s1 = buf.short
                    val s2 = buf.short
                    out.add(((s1 + s2) / 2).toShort())
                }
            }
        }
    }
}
