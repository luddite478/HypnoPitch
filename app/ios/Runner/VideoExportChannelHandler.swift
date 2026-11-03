import AVFoundation
import Flutter
import UIKit

final class VideoExportChannelHandler: NSObject {
  static let channelName = "hypnopitch/video_export"

  private let exportQueue = DispatchQueue(
    label: "com.hypnopitch.video-export",
    qos: .userInitiated
  )
  private var rgbaEncoders: [String: RgbaFrameVideoEncoder] = [:]
  private let channel: FlutterMethodChannel

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: Self.channelName, binaryMessenger: messenger)
    super.init()
    channel.setMethodCallHandler(handle)
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "createVideoExport":
      guard let args = call.arguments as? [String: Any] else {
        result(
          FlutterError(
            code: "invalid_args",
            message: "Expected a dictionary of export arguments.",
            details: nil
          )
        )
        return
      }
      exportQueue.async {
        self.createVideoExport(args: args, result: result)
      }
    case "getAudioPeakEnvelope":
      guard let args = call.arguments as? [String: Any] else {
        result(FlutterError(code: "invalid_args", message: "Expected a dictionary.", details: nil))
        return
      }
      exportQueue.async {
        do {
          let path = try self.requireString(args, key: "audioPath")
          let n: Int
          if let v = args["frameCount"] as? Int {
            n = v
          } else if let num = args["frameCount"] as? NSNumber {
            n = num.intValue
          } else {
            n = 0
          }
          guard n > 0 else {
            throw VideoExportError.invalidArguments("frameCount is required.")
          }
          let targetMs: Int64
          if let v = args["targetDurationMs"] as? Int64 {
            targetMs = v
          } else if let v = args["targetDurationMs"] as? Int {
            targetMs = Int64(v)
          } else if let num = args["targetDurationMs"] as? NSNumber {
            targetMs = num.int64Value
          } else {
            targetMs = 0
          }
          let peaks = try AudioPeakEnvelopeExtractor.extractPcmRmsPerFrame(
            audioPath: path, frameCount: n, targetDurationMs: targetMs
          )
          DispatchQueue.main.async {
            result(peaks)
          }
        } catch {
          self.finishRgbaError(result: result, error: error)
        }
      }
    case "getAudioSpectrumBands":
      guard let args = call.arguments as? [String: Any] else {
        result(FlutterError(code: "invalid_args", message: "Expected a dictionary.", details: nil))
        return
      }
      exportQueue.async {
        do {
          let path = try self.requireString(args, key: "audioPath")
          let frameCount: Int
          if let v = args["frameCount"] as? Int {
            frameCount = v
          } else if let num = args["frameCount"] as? NSNumber {
            frameCount = num.intValue
          } else {
            frameCount = 0
          }
          let bandCount: Int
          if let v = args["bandCount"] as? Int {
            bandCount = v
          } else if let num = args["bandCount"] as? NSNumber {
            bandCount = num.intValue
          } else {
            bandCount = 0
          }
          guard frameCount > 0 else {
            throw VideoExportError.invalidArguments("frameCount is required.")
          }
          guard bandCount > 0 else {
            throw VideoExportError.invalidArguments("bandCount is required.")
          }
          let targetMs: Int64
          if let v = args["targetDurationMs"] as? Int64 {
            targetMs = v
          } else if let v = args["targetDurationMs"] as? Int {
            targetMs = Int64(v)
          } else if let num = args["targetDurationMs"] as? NSNumber {
            targetMs = num.int64Value
          } else {
            targetMs = 0
          }
          let spectrum = try AudioPeakEnvelopeExtractor.extractSpectrumPerFrame(
            audioPath: path,
            frameCount: frameCount,
            targetDurationMs: targetMs,
            bandCount: bandCount
          )
          DispatchQueue.main.async {
            result(spectrum)
          }
        } catch {
          self.finishRgbaError(result: result, error: error)
        }
      }
    case "startRgbaVideoEncode":
      guard let args = call.arguments as? [String: Any] else {
        result(FlutterError(code: "invalid_args", message: "Expected a dictionary.", details: nil))
        return
      }
      exportQueue.async {
        do {
          let w = try self.requireInt(args, key: "width")
          let h = try self.requireInt(args, key: "height")
          let fps = (args["fps"] as? Int) ?? 30
          let out = try self.requireString(args, key: "outputPath")
          let realtime = (args["realtime"] as? Bool) ?? false
          let id = UUID().uuidString
          let enc = try RgbaFrameVideoEncoder(
            width: w, height: h, fps: fps, outputPath: out, expectsRealtime: realtime
          )
          self.rgbaEncoders[id] = enc
          DispatchQueue.main.async { result(id) }
        } catch {
          self.finishRgbaError(result: result, error: error)
        }
      }
    case "appendRgbaVideoFrame":
      guard let args = call.arguments as? [String: Any] else {
        result(FlutterError(code: "invalid_args", message: "Expected a dictionary.", details: nil))
        return
      }
      exportQueue.async {
        do {
          let id = try self.requireString(args, key: "sessionId")
          let framePath = try self.requireString(args, key: "framePath")
          let data = try Data(contentsOf: URL(fileURLWithPath: framePath))
          guard let enc = self.rgbaEncoders[id] else {
            throw VideoExportError.invalidArguments("Invalid sessionId.")
          }
          try enc.appendRgbaFrame(data)
          DispatchQueue.main.async { result(nil) }
        } catch {
          self.finishRgbaError(result: result, error: error)
        }
      }
    case "appendRgbaVideoFrameBytes":
      guard let args = call.arguments as? [String: Any] else {
        result(FlutterError(code: "invalid_args", message: "Expected a dictionary.", details: nil))
        return
      }
      exportQueue.async {
        do {
          let id = try self.requireString(args, key: "sessionId")
          guard let enc = self.rgbaEncoders[id] else {
            throw VideoExportError.invalidArguments("Invalid sessionId.")
          }
          let data: Data
          if let td = args["rgba"] as? FlutterStandardTypedData {
            data = td.data
          } else if let d = args["rgba"] as? Data {
            data = d
          } else {
            throw VideoExportError.invalidArguments("rgba bytes required.")
          }
          try enc.appendRgbaFrame(data)
          DispatchQueue.main.async { result(nil) }
        } catch {
          self.finishRgbaError(result: result, error: error)
        }
      }
    case "finishRgbaVideoEncode":
      guard let args = call.arguments as? [String: Any] else {
        result(FlutterError(code: "invalid_args", message: "Expected a dictionary.", details: nil))
        return
      }
      exportQueue.async {
        do {
          let id = try self.requireString(args, key: "sessionId")
          let outPath = try self.requireString(args, key: "outputPath")
          guard let enc = self.rgbaEncoders.removeValue(forKey: id) else {
            throw VideoExportError.invalidArguments("Invalid sessionId.")
          }
          enc.finish { r in
            switch r {
            case .success:
              DispatchQueue.main.async { result(outPath) }
            case .failure(let err):
              self.finishRgbaError(result: result, error: err)
            }
          }
        } catch {
          self.finishRgbaError(result: result, error: error)
        }
      }
    case "cancelRgbaVideoEncode":
      guard let args = call.arguments as? [String: Any] else {
        result(FlutterError(code: "invalid_args", message: "Expected a dictionary.", details: nil))
        return
      }
      exportQueue.async {
        if let id = args["sessionId"] as? String, let enc = self.rgbaEncoders.removeValue(forKey: id) {
          enc.abort()
        }
        DispatchQueue.main.async { result(nil) }
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func requireString(_ args: [String: Any], key: String) throws -> String {
    guard let s = args[key] as? String, !s.isEmpty else {
      throw VideoExportError.invalidArguments("\(key) is required.")
    }
    return s
  }

  private func requireInt(_ args: [String: Any], key: String) throws -> Int {
    guard let n = args[key] as? Int else {
      throw VideoExportError.invalidArguments("\(key) is required.")
    }
    return n
  }

  private func finishRgbaError(result: @escaping FlutterResult, error: Error) {
    let exp = error as? VideoExportError
    DispatchQueue.main.async {
      result(
        FlutterError(
          code: exp?.code ?? "export_failed",
          message: error.localizedDescription,
          details: nil
        )
      )
    }
  }

  private func createVideoExport(args: [String: Any], result: @escaping FlutterResult) {
    do {
      guard let audioPath = args["audioPath"] as? String, !audioPath.isEmpty else {
        throw VideoExportError.invalidArguments("audioPath is required.")
      }
      guard let mediaPath = args["mediaPath"] as? String, !mediaPath.isEmpty else {
        throw VideoExportError.invalidArguments("mediaPath is required.")
      }
      guard let mediaType = args["mediaType"] as? String, !mediaType.isEmpty else {
        throw VideoExportError.invalidArguments("mediaType is required.")
      }
      guard let outputPath = args["outputPath"] as? String, !outputPath.isEmpty else {
        throw VideoExportError.invalidArguments("outputPath is required.")
      }

      let audioURL = URL(fileURLWithPath: audioPath)
      let mediaURL = URL(fileURLWithPath: mediaPath)
      let outputURL = URL(fileURLWithPath: outputPath)

      guard FileManager.default.fileExists(atPath: audioURL.path) else {
        throw VideoExportError.invalidArguments("Audio file does not exist.")
      }
      guard FileManager.default.fileExists(atPath: mediaURL.path) else {
        throw VideoExportError.invalidArguments("Media file does not exist.")
      }

      try removeFileIfPresent(at: outputURL)

      let audioAsset = AVURLAsset(
        url: audioURL,
        options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]
      )
      let targetDuration = resolvedTargetDuration(
        for: audioAsset,
        overrideMilliseconds: args["targetDurationMs"] as? Int
      )

      switch mediaType {
      case "photo":
        exportPhotoVideo(
          imageURL: mediaURL,
          audioAsset: audioAsset,
          outputURL: outputURL,
          targetDuration: targetDuration
        ) { exportResult in
          self.finish(result: result, exportResult: exportResult)
        }
      case "video":
        exportLoopedVideo(
          videoURL: mediaURL,
          audioAsset: audioAsset,
          outputURL: outputURL,
          targetDuration: targetDuration
        ) { exportResult in
          self.finish(result: result, exportResult: exportResult)
        }
      default:
        throw VideoExportError.invalidArguments("Unsupported mediaType: \(mediaType)")
      }
    } catch {
      finish(result: result, exportResult: .failure(error))
    }
  }

  private func finish(result: @escaping FlutterResult, exportResult: Result<URL, Error>) {
    DispatchQueue.main.async {
      switch exportResult {
      case .success(let url):
        result(url.path)
      case .failure(let error):
        let exportError = error as? VideoExportError
        result(
          FlutterError(
            code: exportError?.code ?? "video_export_failed",
            message: error.localizedDescription,
            details: nil
          )
        )
      }
    }
  }

  private func resolvedTargetDuration(
    for audioAsset: AVAsset,
    overrideMilliseconds: Int?
  ) -> CMTime {
    if let overrideMilliseconds, overrideMilliseconds > 0 {
      return CMTime(
        value: CMTimeValue(overrideMilliseconds),
        timescale: 1000
      )
    }

    let audioDuration = audioAsset.duration
    if CMTIME_IS_NUMERIC(audioDuration), audioDuration.seconds > 0 {
      return audioDuration
    }

    return CMTime(seconds: 1, preferredTimescale: 600)
  }

  private func exportPhotoVideo(
    imageURL: URL,
    audioAsset: AVAsset,
    outputURL: URL,
    targetDuration: CMTime,
    completion: @escaping (Result<URL, Error>) -> Void
  ) {
    let tempVisualURL = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("hypnopitch_photo_visual_\(UUID().uuidString).mov")

    createStillImageVideo(
      imageURL: imageURL,
      outputURL: tempVisualURL,
      duration: targetDuration
    ) { visualResult in
      switch visualResult {
      case .failure(let error):
        completion(.failure(error))
      case .success(let visualURL):
        self.mergeAudioWithVideo(
          videoURL: visualURL,
          audioAsset: audioAsset,
          outputURL: outputURL,
          targetDuration: targetDuration
        ) { mergeResult in
          try? self.removeFileIfPresent(at: visualURL)
          completion(mergeResult)
        }
      }
    }
  }

  private func exportLoopedVideo(
    videoURL: URL,
    audioAsset: AVAsset,
    outputURL: URL,
    targetDuration: CMTime,
    completion: @escaping (Result<URL, Error>) -> Void
  ) {
    let sourceAsset = AVURLAsset(
      url: videoURL,
      options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]
    )
    guard let sourceTrack = sourceAsset.tracks(withMediaType: .video).first else {
      completion(.failure(VideoExportError.missingVideoTrack))
      return
    }

    let sourceDuration = sourceAsset.duration
    guard CMTIME_IS_NUMERIC(sourceDuration), sourceDuration.seconds > 0 else {
      completion(.failure(VideoExportError.invalidSourceDuration))
      return
    }

    let composition = AVMutableComposition()
    guard let compositionVideoTrack = composition.addMutableTrack(
      withMediaType: .video,
      preferredTrackID: kCMPersistentTrackID_Invalid
    ) else {
      completion(.failure(VideoExportError.compositionFailed))
      return
    }
    guard let compositionAudioTrack = composition.addMutableTrack(
      withMediaType: .audio,
      preferredTrackID: kCMPersistentTrackID_Invalid
    ) else {
      completion(.failure(VideoExportError.compositionFailed))
      return
    }
    guard let audioTrack = audioAsset.tracks(withMediaType: .audio).first else {
      completion(.failure(VideoExportError.missingAudioTrack))
      return
    }

    do {
      var insertTime = CMTime.zero
      while CMTimeCompare(insertTime, targetDuration) < 0 {
        let remainingDuration = CMTimeSubtract(targetDuration, insertTime)
        let segmentDuration =
          CMTimeCompare(remainingDuration, sourceDuration) < 0
          ? remainingDuration
          : sourceDuration
        try compositionVideoTrack.insertTimeRange(
          CMTimeRange(start: .zero, duration: segmentDuration),
          of: sourceTrack,
          at: insertTime
        )
        insertTime = CMTimeAdd(insertTime, segmentDuration)
      }

      try compositionAudioTrack.insertTimeRange(
        CMTimeRange(start: .zero, duration: targetDuration),
        of: audioTrack,
        at: .zero
      )
    } catch {
      completion(.failure(error))
      return
    }

    let videoComposition = configuredVideoComposition(
      for: compositionVideoTrack,
      sourceTrack: sourceTrack,
      targetDuration: targetDuration
    )

    exportComposition(
      composition,
      videoComposition: videoComposition,
      outputURL: outputURL,
      completion: completion
    )
  }

  private func mergeAudioWithVideo(
    videoURL: URL,
    audioAsset: AVAsset,
    outputURL: URL,
    targetDuration: CMTime,
    completion: @escaping (Result<URL, Error>) -> Void
  ) {
    let videoAsset = AVURLAsset(
      url: videoURL,
      options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]
    )
    guard let sourceVideoTrack = videoAsset.tracks(withMediaType: .video).first else {
      completion(.failure(VideoExportError.missingVideoTrack))
      return
    }
    guard let audioTrack = audioAsset.tracks(withMediaType: .audio).first else {
      completion(.failure(VideoExportError.missingAudioTrack))
      return
    }

    let composition = AVMutableComposition()
    guard let compositionVideoTrack = composition.addMutableTrack(
      withMediaType: .video,
      preferredTrackID: kCMPersistentTrackID_Invalid
    ) else {
      completion(.failure(VideoExportError.compositionFailed))
      return
    }
    guard let compositionAudioTrack = composition.addMutableTrack(
      withMediaType: .audio,
      preferredTrackID: kCMPersistentTrackID_Invalid
    ) else {
      completion(.failure(VideoExportError.compositionFailed))
      return
    }

    do {
      try compositionVideoTrack.insertTimeRange(
        CMTimeRange(start: .zero, duration: targetDuration),
        of: sourceVideoTrack,
        at: .zero
      )
      try compositionAudioTrack.insertTimeRange(
        CMTimeRange(start: .zero, duration: targetDuration),
        of: audioTrack,
        at: .zero
      )
    } catch {
      completion(.failure(error))
      return
    }

    exportComposition(
      composition,
      videoComposition: nil,
      outputURL: outputURL,
      completion: completion
    )
  }

  private func exportComposition(
    _ composition: AVMutableComposition,
    videoComposition: AVMutableVideoComposition?,
    outputURL: URL,
    completion: @escaping (Result<URL, Error>) -> Void
  ) {
    try? removeFileIfPresent(at: outputURL)

    guard let exportSession = AVAssetExportSession(
      asset: composition,
      presetName: AVAssetExportPresetHighestQuality
    ) else {
      completion(.failure(VideoExportError.exportSessionUnavailable))
      return
    }

    exportSession.outputURL = outputURL
    exportSession.outputFileType = .mp4
    exportSession.shouldOptimizeForNetworkUse = true
    exportSession.videoComposition = videoComposition

    exportSession.exportAsynchronously {
      switch exportSession.status {
      case .completed:
        completion(.success(outputURL))
      case .failed:
        completion(.failure(exportSession.error ?? VideoExportError.exportFailed))
      case .cancelled:
        completion(.failure(VideoExportError.exportCancelled))
      default:
        completion(.failure(VideoExportError.exportFailed))
      }
    }
  }

  private func configuredVideoComposition(
    for compositionTrack: AVCompositionTrack,
    sourceTrack: AVAssetTrack,
    targetDuration: CMTime
  ) -> AVMutableVideoComposition {
    let preferredTransform = sourceTrack.preferredTransform
    let naturalRect = CGRect(origin: .zero, size: sourceTrack.naturalSize)
    let transformedRect = naturalRect.applying(preferredTransform)
    let renderSize = CGSize(
      width: abs(transformedRect.width.rounded()),
      height: abs(transformedRect.height.rounded())
    )
    let translation = CGAffineTransform(
      translationX: -transformedRect.origin.x,
      y: -transformedRect.origin.y
    )

    let layerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: compositionTrack)
    layerInstruction.setTransform(
      preferredTransform.concatenating(translation),
      at: .zero
    )

    let instruction = AVMutableVideoCompositionInstruction()
    instruction.timeRange = CMTimeRange(start: .zero, duration: targetDuration)
    instruction.layerInstructions = [layerInstruction]

    let videoComposition = AVMutableVideoComposition()
    videoComposition.instructions = [instruction]
    videoComposition.frameDuration = CMTime(value: 1, timescale: 30)
    videoComposition.renderSize = renderSize
    return videoComposition
  }

  private func createStillImageVideo(
    imageURL: URL,
    outputURL: URL,
    duration: CMTime,
    completion: @escaping (Result<URL, Error>) -> Void
  ) {
    guard let image = UIImage(contentsOfFile: imageURL.path)?.normalizedImage() else {
      completion(.failure(VideoExportError.imageLoadFailed))
      return
    }

    let renderSize = normalizedRenderSize(for: image.size)
    let frameRate: Int32 = 30
    let totalFrames = max(Int(ceil(duration.seconds * Double(frameRate))), 1)

    do {
      try removeFileIfPresent(at: outputURL)
      let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mov)
      let settings: [String: Any] = [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: Int(renderSize.width),
        AVVideoHeightKey: Int(renderSize.height),
      ]
      let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
      input.expectsMediaDataInRealTime = false

      let attributes: [String: Any] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
        kCVPixelBufferWidthKey as String: Int(renderSize.width),
        kCVPixelBufferHeightKey as String: Int(renderSize.height),
      ]
      let adaptor = AVAssetWriterInputPixelBufferAdaptor(
        assetWriterInput: input,
        sourcePixelBufferAttributes: attributes
      )

      guard writer.canAdd(input) else {
        completion(.failure(VideoExportError.writerSetupFailed))
        return
      }
      writer.add(input)

      guard writer.startWriting() else {
        completion(.failure(writer.error ?? VideoExportError.writerSetupFailed))
        return
      }
      writer.startSession(atSourceTime: .zero)

      guard let pixelBuffer = makePixelBuffer(from: image, renderSize: renderSize) else {
        completion(.failure(VideoExportError.pixelBufferCreationFailed))
        return
      }

      let mediaQueue = DispatchQueue(label: "com.hypnopitch.video-export.still")
      var currentFrame = 0
      var hasCompleted = false
      input.requestMediaDataWhenReady(on: mediaQueue) {
        if hasCompleted {
          return
        }
        while input.isReadyForMoreMediaData && currentFrame < totalFrames {
          let frameTime = CMTime(
            value: CMTimeValue(currentFrame),
            timescale: frameRate
          )
          if !adaptor.append(pixelBuffer, withPresentationTime: frameTime) {
            hasCompleted = true
            input.markAsFinished()
            writer.cancelWriting()
            completion(.failure(writer.error ?? VideoExportError.writerFailed))
            return
          }
          currentFrame += 1
        }

        if currentFrame >= totalFrames {
          hasCompleted = true
          input.markAsFinished()
          writer.finishWriting {
            switch writer.status {
            case .completed:
              completion(.success(outputURL))
            case .failed:
              completion(.failure(writer.error ?? VideoExportError.writerFailed))
            case .cancelled:
              completion(.failure(VideoExportError.exportCancelled))
            default:
              completion(.failure(VideoExportError.writerFailed))
            }
          }
        }
      }
    } catch {
      completion(.failure(error))
    }
  }

  private func normalizedRenderSize(for imageSize: CGSize) -> CGSize {
    let maxDimension: CGFloat = 1080
    let longestSide = max(imageSize.width, imageSize.height)
    let scale = longestSide > maxDimension ? maxDimension / longestSide : 1

    var width = max(Int((imageSize.width * scale).rounded()), 2)
    var height = max(Int((imageSize.height * scale).rounded()), 2)

    if width % 2 != 0 { width += 1 }
    if height % 2 != 0 { height += 1 }

    return CGSize(width: width, height: height)
  }

  private func makePixelBuffer(from image: UIImage, renderSize: CGSize) -> CVPixelBuffer? {
    let attributes: [String: Any] = [
      kCVPixelBufferCGImageCompatibilityKey as String: true,
      kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
      kCVPixelBufferWidthKey as String: Int(renderSize.width),
      kCVPixelBufferHeightKey as String: Int(renderSize.height),
      kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32ARGB),
    ]

    var pixelBuffer: CVPixelBuffer?
    let status = CVPixelBufferCreate(
      kCFAllocatorDefault,
      Int(renderSize.width),
      Int(renderSize.height),
      kCVPixelFormatType_32ARGB,
      attributes as CFDictionary,
      &pixelBuffer
    )

    guard status == kCVReturnSuccess, let buffer = pixelBuffer else {
      return nil
    }

    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }

    guard let context = CGContext(
      data: CVPixelBufferGetBaseAddress(buffer),
      width: Int(renderSize.width),
      height: Int(renderSize.height),
      bitsPerComponent: 8,
      bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
    ) else {
      return nil
    }

    context.setFillColor(UIColor.black.cgColor)
    context.fill(CGRect(origin: .zero, size: renderSize))

    let fittedRect = aspectFitRect(
      contentSize: image.size,
      bounds: CGRect(origin: .zero, size: renderSize)
    )

    // Pixel buffers use a Core Graphics coordinate space (origin at bottom-left),
    // while UIImage drawing expects UIKit coordinates (origin at top-left).
    context.saveGState()
    context.translateBy(x: 0, y: renderSize.height)
    context.scaleBy(x: 1, y: -1)
    UIGraphicsPushContext(context)
    image.draw(in: fittedRect)
    UIGraphicsPopContext()
    context.restoreGState()

    return buffer
  }

  private func aspectFitRect(contentSize: CGSize, bounds: CGRect) -> CGRect {
    guard contentSize.width > 0, contentSize.height > 0 else { return bounds }

    let widthRatio = bounds.width / contentSize.width
    let heightRatio = bounds.height / contentSize.height
    let scale = min(widthRatio, heightRatio)
    let fittedSize = CGSize(
      width: contentSize.width * scale,
      height: contentSize.height * scale
    )
    let origin = CGPoint(
      x: bounds.midX - fittedSize.width / 2,
      y: bounds.midY - fittedSize.height / 2
    )
    return CGRect(origin: origin, size: fittedSize)
  }

  private func removeFileIfPresent(at url: URL) throws {
    if FileManager.default.fileExists(atPath: url.path) {
      try FileManager.default.removeItem(at: url)
    }
  }
}

private extension UIImage {
  func normalizedImage() -> UIImage {
    guard imageOrientation != .up else { return self }

    UIGraphicsBeginImageContextWithOptions(size, false, scale)
    draw(in: CGRect(origin: .zero, size: size))
    let normalized = UIGraphicsGetImageFromCurrentImageContext()
    UIGraphicsEndImageContext()
    return normalized ?? self
  }
}

enum VideoExportError: LocalizedError {
  case invalidArguments(String)
  case missingAudioTrack
  case missingVideoTrack
  case invalidSourceDuration
  case imageLoadFailed
  case pixelBufferCreationFailed
  case writerSetupFailed
  case writerFailed
  case compositionFailed
  case exportSessionUnavailable
  case exportFailed
  case exportCancelled

  var code: String {
    switch self {
    case .invalidArguments:
      return "invalid_args"
    case .missingAudioTrack:
      return "missing_audio_track"
    case .missingVideoTrack:
      return "missing_video_track"
    case .invalidSourceDuration:
      return "invalid_source_duration"
    case .imageLoadFailed:
      return "image_load_failed"
    case .pixelBufferCreationFailed:
      return "pixel_buffer_failed"
    case .writerSetupFailed:
      return "writer_setup_failed"
    case .writerFailed:
      return "writer_failed"
    case .compositionFailed:
      return "composition_failed"
    case .exportSessionUnavailable:
      return "export_session_unavailable"
    case .exportFailed:
      return "export_failed"
    case .exportCancelled:
      return "export_cancelled"
    }
  }

  var errorDescription: String? {
    switch self {
    case .invalidArguments(let message):
      return message
    case .missingAudioTrack:
      return "The selected audio file does not contain an audio track."
    case .missingVideoTrack:
      return "The selected media file does not contain a video track."
    case .invalidSourceDuration:
      return "The selected source video has an invalid duration."
    case .imageLoadFailed:
      return "The selected image could not be loaded."
    case .pixelBufferCreationFailed:
      return "Unable to prepare the still image video buffer."
    case .writerSetupFailed:
      return "Unable to configure the video writer."
    case .writerFailed:
      return "The temporary still-image video could not be created."
    case .compositionFailed:
      return "Unable to build the export composition."
    case .exportSessionUnavailable:
      return "Video export is not available on this device."
    case .exportFailed:
      return "The video export failed."
    case .exportCancelled:
      return "The video export was cancelled."
    }
  }
}
