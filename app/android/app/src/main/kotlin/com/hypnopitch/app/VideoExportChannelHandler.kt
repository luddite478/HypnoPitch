package com.hypnopitch.app

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ImageDecoder
import android.graphics.RectF
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.MediaExtractor
import android.media.MediaMetadataRetriever
import android.media.MediaMuxer
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.nio.ByteBuffer
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.roundToInt

class VideoExportChannelHandler(messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, CHANNEL_NAME)
    private val exportExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())
    private val rgbaEncoders = ConcurrentHashMap<String, RgbaFrameVideoEncoder>()

    init {
        channel.setMethodCallHandler(::handle)
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "createVideoExport" -> {
                val args = call.arguments as? Map<*, *>
                if (args == null) {
                    result.error(
                        VideoExportError.INVALID_ARGS.code,
                        "Expected a dictionary of export arguments.",
                        null
                    )
                    return
                }
                exportExecutor.execute {
                    try {
                        val outputPath = createVideoExport(args)
                        mainHandler.post { result.success(outputPath) }
                    } catch (e: VideoExportException) {
                        mainHandler.post { result.error(e.code, e.message, null) }
                    } catch (e: Exception) {
                        mainHandler.post {
                            result.error(
                                VideoExportError.EXPORT_FAILED.code,
                                e.message ?: "The video export failed.",
                                null
                            )
                        }
                    }
                }
            }
            "getAudioPeakEnvelope" -> {
                val args = call.arguments as? Map<*, *>
                if (args == null) {
                    result.error(VideoExportError.INVALID_ARGS.code, "Expected a dictionary.", null)
                    return
                }
                exportExecutor.execute {
                    try {
                        val path = args.requireString("audioPath")
                        val frameCount = (args["frameCount"] as? Number)?.toInt()
                            ?: throw VideoExportException(
                                VideoExportError.INVALID_ARGS,
                                "frameCount is required."
                            )
                        val targetMs = (args["targetDurationMs"] as? Number)?.toLong() ?: 0L
                        val peaks = AudioPeakEnvelopeExtractor.extractPcmRmsPerFrame(
                            path,
                            frameCount,
                            targetMs
                        )
                        mainHandler.post { result.success(peaks.toList()) }
                    } catch (e: VideoExportException) {
                        mainHandler.post { result.error(e.code, e.message, null) }
                    } catch (e: Exception) {
                        mainHandler.post {
                            result.error(
                                VideoExportError.EXPORT_FAILED.code,
                                e.message ?: "getAudioPeakEnvelope failed.",
                                null
                            )
                        }
                    }
                }
            }
            "getAudioSpectrumBands" -> {
                val args = call.arguments as? Map<*, *>
                if (args == null) {
                    result.error(VideoExportError.INVALID_ARGS.code, "Expected a dictionary.", null)
                    return
                }
                exportExecutor.execute {
                    try {
                        val path = args.requireString("audioPath")
                        val frameCount = (args["frameCount"] as? Number)?.toInt()
                            ?: throw VideoExportException(
                                VideoExportError.INVALID_ARGS,
                                "frameCount is required."
                            )
                        val bandCount = (args["bandCount"] as? Number)?.toInt()
                            ?: throw VideoExportException(
                                VideoExportError.INVALID_ARGS,
                                "bandCount is required."
                            )
                        val targetMs = (args["targetDurationMs"] as? Number)?.toLong() ?: 0L
                        val spectrum = AudioPeakEnvelopeExtractor.extractSpectrumPerFrame(
                            audioPath = path,
                            frameCount = frameCount,
                            targetDurationMs = targetMs,
                            bandCount = bandCount
                        )
                        mainHandler.post { result.success(spectrum.toList()) }
                    } catch (e: VideoExportException) {
                        mainHandler.post { result.error(e.code, e.message, null) }
                    } catch (e: Exception) {
                        mainHandler.post {
                            result.error(
                                VideoExportError.EXPORT_FAILED.code,
                                e.message ?: "getAudioSpectrumBands failed.",
                                null
                            )
                        }
                    }
                }
            }
            "startRgbaVideoEncode" -> {
                val args = call.arguments as? Map<*, *>
                if (args == null) {
                    result.error(VideoExportError.INVALID_ARGS.code, "Expected a dictionary.", null)
                    return
                }
                exportExecutor.execute {
                    try {
                        val w = (args["width"] as? Number)?.toInt()
                            ?: throw VideoExportException(
                                VideoExportError.INVALID_ARGS,
                                "width is required."
                            )
                        val h = (args["height"] as? Number)?.toInt()
                            ?: throw VideoExportException(
                                VideoExportError.INVALID_ARGS,
                                "height is required."
                            )
                        val fps = (args["fps"] as? Number)?.toInt() ?: FRAME_RATE
                        val out = args.requireString("outputPath")
                        val id = UUID.randomUUID().toString()
                        val enc = RgbaFrameVideoEncoder(
                            width = w,
                            height = h,
                            fps = fps,
                            outputPath = out
                        )
                        rgbaEncoders[id] = enc
                        mainHandler.post { result.success(id) }
                    } catch (e: VideoExportException) {
                        mainHandler.post { result.error(e.code, e.message, null) }
                    } catch (e: Exception) {
                        mainHandler.post {
                            result.error(
                                VideoExportError.EXPORT_FAILED.code,
                                e.message ?: "startRgbaVideoEncode failed.",
                                null
                            )
                        }
                    }
                }
            }
            "appendRgbaVideoFrame" -> {
                val args = call.arguments as? Map<*, *>
                if (args == null) {
                    result.error(VideoExportError.INVALID_ARGS.code, "Expected a dictionary.", null)
                    return
                }
                exportExecutor.execute {
                    try {
                        val id = args.requireString("sessionId")
                        val framePath = args.requireString("framePath")
                        val bytes = File(framePath).readBytes()
                        val enc = rgbaEncoders[id]
                            ?: throw VideoExportException(
                                VideoExportError.INVALID_ARGS,
                                "Invalid sessionId."
                            )
                        enc.appendRgbaFrame(bytes)
                        mainHandler.post { result.success(null) }
                    } catch (e: VideoExportException) {
                        mainHandler.post { result.error(e.code, e.message, null) }
                    } catch (e: Exception) {
                        mainHandler.post {
                            result.error(
                                VideoExportError.EXPORT_FAILED.code,
                                e.message ?: "appendRgbaVideoFrame failed.",
                                null
                            )
                        }
                    }
                }
            }
            "appendRgbaVideoFrameBytes" -> {
                val args = call.arguments as? Map<*, *>
                if (args == null) {
                    result.error(VideoExportError.INVALID_ARGS.code, "Expected a dictionary.", null)
                    return
                }
                exportExecutor.execute {
                    try {
                        val id = args.requireString("sessionId")
                        val rgba = args["rgba"] as? ByteArray
                            ?: throw VideoExportException(
                                VideoExportError.INVALID_ARGS,
                                "rgba bytes required."
                            )
                        val enc = rgbaEncoders[id]
                            ?: throw VideoExportException(
                                VideoExportError.INVALID_ARGS,
                                "Invalid sessionId."
                            )
                        enc.appendRgbaFrame(rgba)
                        mainHandler.post { result.success(null) }
                    } catch (e: VideoExportException) {
                        mainHandler.post { result.error(e.code, e.message, null) }
                    } catch (e: Exception) {
                        mainHandler.post {
                            result.error(
                                VideoExportError.EXPORT_FAILED.code,
                                e.message ?: "appendRgbaVideoFrameBytes failed.",
                                null
                            )
                        }
                    }
                }
            }
            "finishRgbaVideoEncode" -> {
                val args = call.arguments as? Map<*, *>
                if (args == null) {
                    result.error(VideoExportError.INVALID_ARGS.code, "Expected a dictionary.", null)
                    return
                }
                exportExecutor.execute {
                    try {
                        val id = args.requireString("sessionId")
                        val enc = rgbaEncoders.remove(id)
                            ?: throw VideoExportException(
                                VideoExportError.INVALID_ARGS,
                                "Invalid sessionId."
                            )
                        enc.finish()
                        val path = args.requireString("outputPath")
                        mainHandler.post { result.success(path) }
                    } catch (e: VideoExportException) {
                        mainHandler.post { result.error(e.code, e.message, null) }
                    } catch (e: Exception) {
                        mainHandler.post {
                            result.error(
                                VideoExportError.EXPORT_FAILED.code,
                                e.message ?: "finishRgbaVideoEncode failed.",
                                null
                            )
                        }
                    }
                }
            }
            "cancelRgbaVideoEncode" -> {
                val args = call.arguments as? Map<*, *>
                if (args == null) {
                    result.error(VideoExportError.INVALID_ARGS.code, "Expected a dictionary.", null)
                    return
                }
                exportExecutor.execute {
                    try {
                        val id = args["sessionId"] as? String
                        val enc = id?.let { rgbaEncoders.remove(it) }
                        try {
                            enc?.abort()
                        } catch (_: Exception) {
                        }
                        mainHandler.post { result.success(null) }
                    } catch (e: Exception) {
                        mainHandler.post { result.error(VideoExportError.EXPORT_FAILED.code, e.message, null) }
                    }
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun createVideoExport(args: Map<*, *>): String {
        val audioPath = args.requireString("audioPath")
        val mediaPath = args.requireString("mediaPath")
        val mediaType = args.requireString("mediaType")
        val outputPath = args.requireString("outputPath")
        val targetDurationMs = (args["targetDurationMs"] as? Number)?.toLong()

        val audioFile = File(audioPath)
        if (!audioFile.exists()) {
            throw VideoExportException(
                VideoExportError.INVALID_ARGS,
                "Audio file does not exist."
            )
        }
        val mediaFile = File(mediaPath)
        if (!mediaFile.exists()) {
            throw VideoExportException(
                VideoExportError.INVALID_ARGS,
                "Media file does not exist."
            )
        }

        val outputFile = File(outputPath)
        outputFile.parentFile?.mkdirs()
        if (outputFile.exists()) {
            outputFile.delete()
        }

        val targetDurationUs = resolveTargetDurationUs(audioPath, targetDurationMs)
        when (mediaType) {
            "photo" -> exportPhotoVideo(
                imagePath = mediaPath,
                audioPath = audioPath,
                outputPath = outputPath,
                targetDurationUs = targetDurationUs
            )
            "video" -> exportLoopedVideo(
                videoPath = mediaPath,
                audioPath = audioPath,
                outputPath = outputPath,
                targetDurationUs = targetDurationUs
            )
            else -> throw VideoExportException(
                VideoExportError.INVALID_ARGS,
                "Unsupported mediaType: $mediaType"
            )
        }

        if (!File(outputPath).exists()) {
            throw VideoExportException(
                VideoExportError.EXPORT_FAILED,
                "Video export did not create an output file."
            )
        }
        return outputPath
    }

    private fun resolveTargetDurationUs(audioPath: String, overrideMs: Long?): Long {
        if (overrideMs != null && overrideMs > 0) {
            return overrideMs * 1000L
        }
        val metadataDurationMs = readDurationMs(audioPath)
        if (metadataDurationMs > 0) {
            return metadataDurationMs * 1000L
        }
        return 1_000_000L
    }

    private fun exportPhotoVideo(
        imagePath: String,
        audioPath: String,
        outputPath: String,
        targetDurationUs: Long
    ) {
        val audioFormat = firstTrackFormat(audioPath, "audio/")
            ?: throw VideoExportException(
                VideoExportError.MISSING_AUDIO_TRACK,
                "The selected audio file does not contain an audio track."
            )
        val bitmap = decodeImage(imagePath)
            ?: throw VideoExportException(
                VideoExportError.IMAGE_LOAD_FAILED,
                "The selected image could not be loaded."
            )
        val renderBitmap = createRenderBitmap(bitmap)
        val yuvFrame = argbToI420(renderBitmap)

        val muxer = MediaMuxer(outputPath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        var muxerStarted = false
        var encoder: MediaCodec? = null
        try {
            val videoFormat = MediaFormat.createVideoFormat(
                MIME_AVC,
                renderBitmap.width,
                renderBitmap.height
            ).apply {
                setInteger(
                    MediaFormat.KEY_COLOR_FORMAT,
                    MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420Flexible
                )
                setInteger(MediaFormat.KEY_BIT_RATE, bitrateFor(renderBitmap.width, renderBitmap.height))
                setInteger(MediaFormat.KEY_FRAME_RATE, FRAME_RATE)
                setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
            }
            encoder = MediaCodec.createEncoderByType(MIME_AVC)
            encoder.configure(videoFormat, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            encoder.start()

            val bufferInfo = MediaCodec.BufferInfo()
            var videoTrackIndex = -1
            var audioTrackIndex = -1
            val totalFrames = max(ceil(targetDurationUs / 1_000_000.0 * FRAME_RATE).toInt(), 1)
            var submittedFrames = 0
            var inputDone = false
            var outputDone = false

            while (!outputDone) {
                if (!inputDone) {
                    val inputIndex = encoder.dequeueInputBuffer(TIMEOUT_US)
                    if (inputIndex >= 0) {
                        val inputBuffer = encoder.getInputBuffer(inputIndex)
                            ?: throw VideoExportException(
                                VideoExportError.COMPOSITION_FAILED,
                                "Unable to access encoder input buffer."
                            )
                        if (submittedFrames < totalFrames) {
                            inputBuffer.clear()
                            inputBuffer.put(yuvFrame)
                            val ptsUs = submittedFrames * 1_000_000L / FRAME_RATE
                            encoder.queueInputBuffer(
                                inputIndex,
                                0,
                                yuvFrame.size,
                                ptsUs,
                                0
                            )
                            submittedFrames++
                        } else {
                            val ptsUs = targetDurationUs
                            encoder.queueInputBuffer(
                                inputIndex,
                                0,
                                0,
                                ptsUs,
                                MediaCodec.BUFFER_FLAG_END_OF_STREAM
                            )
                            inputDone = true
                        }
                    }
                }

                val outputIndex = encoder.dequeueOutputBuffer(bufferInfo, TIMEOUT_US)
                when {
                    outputIndex == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        videoTrackIndex = muxer.addTrack(encoder.outputFormat)
                        audioTrackIndex = muxer.addTrack(audioFormat)
                        muxer.start()
                        muxerStarted = true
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
                    }
                }
            }

            copyAudioSamples(
                muxer = muxer,
                audioPath = audioPath,
                muxerTrackIndex = audioTrackIndex,
                targetDurationUs = targetDurationUs
            )
        } finally {
            try {
                encoder?.stop()
            } catch (_: Exception) {
            }
            encoder?.release()
            if (muxerStarted) {
                try {
                    muxer.stop()
                } catch (_: Exception) {
                }
            }
            muxer.release()
        }
    }

    private fun exportLoopedVideo(
        videoPath: String,
        audioPath: String,
        outputPath: String,
        targetDurationUs: Long
    ) {
        val sourceVideoFormat = firstTrackFormat(videoPath, "video/")
            ?: throw VideoExportException(
                VideoExportError.MISSING_VIDEO_TRACK,
                "The selected media file does not contain a video track."
            )
        val audioFormat = firstTrackFormat(audioPath, "audio/")
            ?: throw VideoExportException(
                VideoExportError.MISSING_AUDIO_TRACK,
                "The selected audio file does not contain an audio track."
            )
        val sourceDurationUs = readDurationMs(videoPath) * 1000L
        if (sourceDurationUs <= 0) {
            throw VideoExportException(
                VideoExportError.INVALID_SOURCE_DURATION,
                "The selected source video has an invalid duration."
            )
        }

        val muxer = MediaMuxer(outputPath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        var muxerStarted = false
        try {
            val videoTrackIndex = muxer.addTrack(sourceVideoFormat)
            val audioTrackIndex = muxer.addTrack(audioFormat)
            readRotationDegrees(videoPath)?.let { muxer.setOrientationHint(it) }
            muxer.start()
            muxerStarted = true

            copyLoopedVideoSamples(
                muxer = muxer,
                sourcePath = videoPath,
                muxerTrackIndex = videoTrackIndex,
                sourceDurationUs = sourceDurationUs,
                targetDurationUs = targetDurationUs
            )
            copyAudioSamples(
                muxer = muxer,
                audioPath = audioPath,
                muxerTrackIndex = audioTrackIndex,
                targetDurationUs = targetDurationUs
            )
        } finally {
            if (muxerStarted) {
                try {
                    muxer.stop()
                } catch (_: Exception) {
                }
            }
            muxer.release()
        }
    }

    private fun copyLoopedVideoSamples(
        muxer: MediaMuxer,
        sourcePath: String,
        muxerTrackIndex: Int,
        sourceDurationUs: Long,
        targetDurationUs: Long
    ) {
        val bufferInfo = MediaCodec.BufferInfo()
        var timeOffsetUs = 0L

        while (timeOffsetUs < targetDurationUs) {
            val extractor = MediaExtractor()
            try {
                extractor.setDataSource(sourcePath)
                val trackIndex = selectTrack(extractor, "video/")
                    ?: throw VideoExportException(
                        VideoExportError.MISSING_VIDEO_TRACK,
                        "The selected media file does not contain a video track."
                    )
                extractor.selectTrack(trackIndex)
                val buffer = ByteBuffer.allocate(
                    sampleBufferCapacity(extractor.getTrackFormat(trackIndex))
                )

                while (true) {
                    val sampleTimeUs = extractor.sampleTime
                    if (sampleTimeUs < 0) break
                    val presentationTimeUs = timeOffsetUs + sampleTimeUs
                    if (presentationTimeUs >= targetDurationUs) break
                    val sampleSize = extractor.readSampleData(buffer, 0)
                    if (sampleSize < 0) break
                    bufferInfo.set(
                        0,
                        sampleSize,
                        presentationTimeUs,
                        extractor.sampleFlags
                    )
                    muxer.writeSampleData(muxerTrackIndex, buffer, bufferInfo)
                    buffer.clear()
                    extractor.advance()
                }
            } finally {
                extractor.release()
            }
            timeOffsetUs += sourceDurationUs
        }
    }

    private fun copyAudioSamples(
        muxer: MediaMuxer,
        audioPath: String,
        muxerTrackIndex: Int,
        targetDurationUs: Long
    ) {
        val extractor = MediaExtractor()
        val bufferInfo = MediaCodec.BufferInfo()
        try {
            extractor.setDataSource(audioPath)
            val audioTrackIndex = selectTrack(extractor, "audio/")
                ?: throw VideoExportException(
                    VideoExportError.MISSING_AUDIO_TRACK,
                    "The selected audio file does not contain an audio track."
                )
            extractor.selectTrack(audioTrackIndex)
            val format = extractor.getTrackFormat(audioTrackIndex)
            val buffer = ByteBuffer.allocate(sampleBufferCapacity(format))

            while (true) {
                val sampleTimeUs = extractor.sampleTime
                if (sampleTimeUs < 0 || sampleTimeUs >= targetDurationUs) break
                val sampleSize = extractor.readSampleData(buffer, 0)
                if (sampleSize < 0) break
                bufferInfo.set(0, sampleSize, sampleTimeUs, extractor.sampleFlags)
                muxer.writeSampleData(muxerTrackIndex, buffer, bufferInfo)
                buffer.clear()
                extractor.advance()
            }
        } finally {
            extractor.release()
        }
    }

    private fun sampleBufferCapacity(format: MediaFormat): Int {
        val maxInputSize = if (format.containsKey(MediaFormat.KEY_MAX_INPUT_SIZE)) {
            format.getInteger(MediaFormat.KEY_MAX_INPUT_SIZE)
        } else {
            DEFAULT_SAMPLE_BUFFER_SIZE
        }
        return max(DEFAULT_SAMPLE_BUFFER_SIZE, maxInputSize)
    }

    private fun decodeImage(path: String): Bitmap? {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                ImageDecoder.decodeBitmap(ImageDecoder.createSource(File(path))) { decoder, _, _ ->
                    decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                    decoder.isMutableRequired = false
                }
            } else {
                BitmapFactory.decodeFile(path)
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun createRenderBitmap(source: Bitmap): Bitmap {
        val sourceWidth = source.width.toFloat()
        val sourceHeight = source.height.toFloat()
        val scale = if (max(sourceWidth, sourceHeight) > MAX_RENDER_DIMENSION) {
            MAX_RENDER_DIMENSION / max(sourceWidth, sourceHeight)
        } else {
            1f
        }
        var width = max((sourceWidth * scale).roundToInt(), 2)
        var height = max((sourceHeight * scale).roundToInt(), 2)
        if (width % 2 != 0) width += 1
        if (height % 2 != 0) height += 1

        val output = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(output)
        canvas.drawColor(Color.BLACK)
        val fitted = aspectFitRect(
            contentWidth = source.width.toFloat(),
            contentHeight = source.height.toFloat(),
            boundsWidth = width.toFloat(),
            boundsHeight = height.toFloat()
        )
        canvas.drawBitmap(source, null, fitted, null)
        return output
    }

    private fun aspectFitRect(
        contentWidth: Float,
        contentHeight: Float,
        boundsWidth: Float,
        boundsHeight: Float
    ): RectF {
        val scale = minOf(boundsWidth / contentWidth, boundsHeight / contentHeight)
        val width = contentWidth * scale
        val height = contentHeight * scale
        val left = (boundsWidth - width) / 2f
        val top = (boundsHeight - height) / 2f
        return RectF(left, top, left + width, top + height)
    }

    private fun argbToI420(bitmap: Bitmap): ByteArray {
        val width = bitmap.width
        val height = bitmap.height
        val pixels = IntArray(width * height)
        bitmap.getPixels(pixels, 0, width, 0, 0, width, height)
        val yuv = ByteArray(width * height * 3 / 2)
        var yIndex = 0
        var uIndex = width * height
        var vIndex = uIndex + (width * height / 4)

        for (j in 0 until height) {
            for (i in 0 until width) {
                val pixel = pixels[j * width + i]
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

    private fun firstTrackFormat(path: String, mimePrefix: String): MediaFormat? {
        val extractor = MediaExtractor()
        return try {
            extractor.setDataSource(path)
            val index = selectTrack(extractor, mimePrefix)
            if (index == null) null else extractor.getTrackFormat(index)
        } finally {
            extractor.release()
        }
    }

    private fun selectTrack(extractor: MediaExtractor, mimePrefix: String): Int? {
        for (i in 0 until extractor.trackCount) {
            val format = extractor.getTrackFormat(i)
            val mime = format.getString(MediaFormat.KEY_MIME)
            if (mime?.startsWith(mimePrefix) == true) {
                return i
            }
        }
        return null
    }

    private fun readDurationMs(path: String): Long {
        val retriever = MediaMetadataRetriever()
        return try {
            retriever.setDataSource(path)
            retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)
                ?.toLongOrNull() ?: 0L
        } catch (_: Exception) {
            0L
        } finally {
            retriever.release()
        }
    }

    private fun readRotationDegrees(path: String): Int? {
        val retriever = MediaMetadataRetriever()
        return try {
            retriever.setDataSource(path)
            retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)
                ?.toIntOrNull()
        } catch (_: Exception) {
            null
        } finally {
            retriever.release()
        }
    }

    private fun bitrateFor(width: Int, height: Int): Int {
        return (width * height * 4).coerceIn(1_500_000, 8_000_000)
    }

    private fun Map<*, *>.requireString(key: String): String {
        val value = this[key] as? String
        if (value.isNullOrBlank()) {
            throw VideoExportException(
                VideoExportError.INVALID_ARGS,
                "$key is required."
            )
        }
        return value
    }

    private class VideoExportException(
        val error: VideoExportError,
        override val message: String
    ) : Exception(message) {
        val code: String
            get() = error.code
    }

    private enum class VideoExportError(val code: String) {
        INVALID_ARGS("invalid_args"),
        MISSING_AUDIO_TRACK("missing_audio_track"),
        MISSING_VIDEO_TRACK("missing_video_track"),
        INVALID_SOURCE_DURATION("invalid_source_duration"),
        IMAGE_LOAD_FAILED("image_load_failed"),
        COMPOSITION_FAILED("composition_failed"),
        EXPORT_FAILED("export_failed")
    }

    companion object {
        private const val CHANNEL_NAME = "hypnopitch/video_export"
        private const val MIME_AVC = "video/avc"
        private const val FRAME_RATE = 30
        private const val TIMEOUT_US = 10_000L
        private const val MAX_RENDER_DIMENSION = 1080f
        private const val DEFAULT_SAMPLE_BUFFER_SIZE = 1024 * 1024
    }
}
