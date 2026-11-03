import AVFoundation
import CoreVideo
import Foundation

/// Silent H.264 MP4 from RGBA frames (Flutter [ImageByteFormat.rawRgba] row-major). Width/height even; fps 30 typical.
final class RgbaFrameVideoEncoder {
  private let width: Int
  private let height: Int
  private let fps: Int32
  private let outputPath: String

  private var writer: AVAssetWriter?
  private var input: AVAssetWriterInput?
  private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
  private var frameIndex = 0
  private var startedSession = false
  private var completed = false

  init(width: Int, height: Int, fps: Int, outputPath: String, expectsRealtime: Bool = false) throws {
    guard width % 2 == 0, height % 2 == 0 else {
      throw VideoExportError.invalidArguments("width and height must be even.")
    }
    self.width = width
    self.height = height
    self.fps = Int32(fps)
    self.outputPath = outputPath

    let url = URL(fileURLWithPath: outputPath)
    try? FileManager.default.removeItem(at: url)

    let w = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let settings: [String: Any] = [
      AVVideoCodecKey: AVVideoCodecType.h264,
      AVVideoWidthKey: width,
      AVVideoHeightKey: height,
    ]
    let inp = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
    inp.expectsMediaDataInRealTime = expectsRealtime

    let attrs: [String: Any] = [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
      kCVPixelBufferWidthKey as String: width,
      kCVPixelBufferHeightKey as String: height,
    ]
    let ad = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: inp, sourcePixelBufferAttributes: attrs)

    guard w.canAdd(inp) else {
      throw VideoExportError.writerSetupFailed
    }
    w.add(inp)
    guard w.startWriting() else {
      throw w.error ?? VideoExportError.writerSetupFailed
    }

    writer = w
    input = inp
    adaptor = ad
  }

  func appendRgbaFrame(_ rgba: Data) throws {
    guard !completed else { return }
    let expected = width * height * 4
    guard rgba.count == expected else {
      throw VideoExportError.invalidArguments("Bad RGBA size.")
    }
    guard let ad = adaptor, let inp = input, let w = writer else {
      throw VideoExportError.writerSetupFailed
    }

    if !startedSession {
      w.startSession(atSourceTime: .zero)
      startedSession = true
    }

    var spin = 0
    while !inp.isReadyForMoreMediaData, spin < 2_000_000 {
      Thread.sleep(forTimeInterval: 0.00005)
      spin += 1
    }
    if !inp.isReadyForMoreMediaData {
      throw VideoExportError.writerFailed
    }

    let renderSize = CGSize(width: width, height: height)
    guard let pixelBuffer = makePixelBuffer(rgba: rgba, renderSize: renderSize) else {
      throw VideoExportError.pixelBufferCreationFailed
    }

    let frameTime = CMTime(value: CMTimeValue(frameIndex), timescale: fps)
    let ok = ad.append(pixelBuffer, withPresentationTime: frameTime)
    if !ok {
      throw w.error ?? VideoExportError.writerFailed
    }
    frameIndex += 1
  }

  func finish(completion: @escaping (Result<Void, Error>) -> Void) {
    guard !completed else {
      completion(.success(()))
      return
    }
    completed = true
    guard let inp = input, let w = writer else {
      completion(.failure(VideoExportError.writerFailed))
      return
    }
    inp.markAsFinished()
    w.finishWriting {
      if w.status == .completed {
        completion(.success(()))
      } else {
        completion(.failure(w.error ?? VideoExportError.writerFailed))
      }
    }
  }

  func abort() {
    completed = true
    try? FileManager.default.removeItem(atPath: outputPath)
    writer?.cancelWriting()
  }

  private func makePixelBuffer(rgba: Data, renderSize: CGSize) -> CVPixelBuffer? {
    let w = Int(renderSize.width)
    let h = Int(renderSize.height)
    let attrs: [String: Any] = [
      kCVPixelBufferCGImageCompatibilityKey as String: true,
      kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
      kCVPixelBufferWidthKey as String: w,
      kCVPixelBufferHeightKey as String: h,
      kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32ARGB),
    ]
    var pixelBuffer: CVPixelBuffer?
    let status = CVPixelBufferCreate(
      kCFAllocatorDefault, w, h, kCVPixelFormatType_32ARGB, attrs as CFDictionary, &pixelBuffer)
    guard status == kCVReturnSuccess, let buffer = pixelBuffer else { return nil }

    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }

    guard let dest = CVPixelBufferGetBaseAddress(buffer) else { return nil }
    let destRow = CVPixelBufferGetBytesPerRow(buffer)
    let destPtr = dest.assumingMemoryBound(to: UInt8.self)

    rgba.withUnsafeBytes { raw in
      guard let sp = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
      for y in 0..<h {
        for x in 0..<w {
          let s = (y * w + x) * 4
          let r = sp[s]
          let g = sp[s + 1]
          let b = sp[s + 2]
          let a = sp[s + 3]
          let d = y * destRow + x * 4
          destPtr[d] = a
          destPtr[d + 1] = r
          destPtr[d + 2] = g
          destPtr[d + 3] = b
        }
      }
    }
    return buffer
  }
}
