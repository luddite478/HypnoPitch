import AVFoundation
import Accelerate
import Foundation

/// Matches Android [AudioPeakEnvelopeExtractor]: one RMS value per video frame, normalized ~0.02...1 for drawing.
enum AudioPeakEnvelopeExtractor {
  private static let defaultFloor: Float = 0.02

  static func extractPcmRmsPerFrame(
    audioPath: String,
    frameCount: Int,
    targetDurationMs: Int64
  ) throws -> [Float] {
    guard frameCount > 0 else {
      throw VideoExportError.invalidArguments("frameCount must be positive.")
    }
    let url = URL(fileURLWithPath: audioPath)
    let file = try AVAudioFile(forReading: url)
    let format = file.processingFormat
    let capacity = AVAudioFrameCount(file.length)
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
      throw VideoExportError.invalidArguments("Could not allocate audio buffer.")
    }
    try file.read(into: buffer)
    let read = Int(buffer.frameLength)
    guard read > 0 else {
      return Array(repeating: 0.05, count: frameCount)
    }

    let ch = Int(format.channelCount)
    guard let chData = buffer.floatChannelData else {
      return Array(repeating: 0.05, count: frameCount)
    }

    var mono = [Float](repeating: 0, count: read)
    if ch >= 2 {
      vDSP_vadd(chData[0], 1, chData[1], 1, &mono, 1, vDSP_Length(read))
      var half: Float = 0.5
      vDSP_vsmul(mono, 1, &half, &mono, 1, vDSP_Length(read))
    } else {
      memcpy(&mono, chData[0], read * MemoryLayout<Float>.size)
    }

    let sampleRate = format.sampleRate
    let durationMs =
      targetDurationMs > 0
      ? targetDurationMs
      : Int64(Double(read) * 1000.0 / sampleRate)
    if durationMs <= 0 {
      return Array(repeating: 0.05, count: frameCount)
    }

    var out = [Float](repeating: 0.02, count: frameCount)
    for f in 0..<frameCount {
      let start = Int((Int64(f) * Int64(read)) / Int64(frameCount))
      let end = Int((Int64(f + 1) * Int64(read)) / Int64(frameCount))
      let e = max(end, start)
      if start >= read {
        out[f] = 0.02
        continue
      }
      let lim = min(e, read)
      var sumSq: Float = 0
      var c: Int = 0
      for i in start..<lim {
        let v = mono[i]
        sumSq += v * v
        c += 1
      }
      if c > 0 {
        let rms = sqrt(sumSq / Float(c))
        out[f] = max(0.02, min(1.0, rms))
      }
    }
    return out
  }

  static func extractSpectrumPerFrame(
    audioPath: String,
    frameCount: Int,
    targetDurationMs: Int64,
    bandCount: Int
  ) throws -> [Float] {
    guard frameCount > 0 else {
      throw VideoExportError.invalidArguments("frameCount must be positive.")
    }
    guard bandCount > 0 else {
      throw VideoExportError.invalidArguments("bandCount must be positive.")
    }
    let url = URL(fileURLWithPath: audioPath)
    let file = try AVAudioFile(forReading: url)
    let format = file.processingFormat
    let capacity = AVAudioFrameCount(file.length)
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
      throw VideoExportError.invalidArguments("Could not allocate audio buffer.")
    }
    try file.read(into: buffer)
    let read = Int(buffer.frameLength)
    guard read > 0 else {
      return Array(repeating: defaultFloor, count: frameCount * bandCount)
    }
    let ch = Int(format.channelCount)
    guard let chData = buffer.floatChannelData else {
      return Array(repeating: defaultFloor, count: frameCount * bandCount)
    }
    var mono = [Float](repeating: 0, count: read)
    if ch >= 2 {
      vDSP_vadd(chData[0], 1, chData[1], 1, &mono, 1, vDSP_Length(read))
      var half: Float = 0.5
      vDSP_vsmul(mono, 1, &half, &mono, 1, vDSP_Length(read))
    } else {
      memcpy(&mono, chData[0], read * MemoryLayout<Float>.size)
    }

    let sampleRate = format.sampleRate
    let minFreq = 30.0
    let nyquist = sampleRate * 0.5
    let maxFreq = min(18_000.0, nyquist * 0.98)
    if maxFreq <= minFreq {
      return Array(repeating: defaultFloor, count: frameCount * bandCount)
    }
    let hzRatio = maxFreq / minFreq

    let analysisWindowSize: Int = {
      if read >= 4096 { return 4096 }
      if read >= 2048 { return 2048 }
      if read >= 1024 { return 1024 }
      if read >= 512 { return 512 }
      return read
    }()
    var raw = [Float](repeating: 0, count: frameCount * bandCount)
    var globalMax: Float = 0
    for f in 0..<frameCount {
      let center = Int(((Double(f) + 0.5) * Double(read)) / Double(frameCount))
      var start = center - (analysisWindowSize / 2)
      if start < 0 { start = 0 }
      if start + analysisWindowSize > read {
        start = max(0, read - analysisWindowSize)
      }
      let len = min(analysisWindowSize, read - start)
      if len < 8 {
        continue
      }
      for b in 0..<bandCount {
        let t0 = Double(b) / Double(bandCount)
        let t1 = Double(b + 1) / Double(bandCount)
        let low = minFreq * pow(hzRatio, t0)
        let high = minFreq * pow(hzRatio, t1)
        let centerHz = sqrt(low * high)
        let mag = goertzelMagnitude(
          samples: mono,
          start: start,
          length: len,
          sampleRate: sampleRate,
          targetHz: centerHz
        )
        let idx = f * bandCount + b
        raw[idx] = mag
        if mag > globalMax {
          globalMax = mag
        }
      }
    }

    if globalMax <= 0 {
      return Array(repeating: defaultFloor, count: frameCount * bandCount)
    }
    let logDen = log(1.0 + 18.0)
    for i in 0..<raw.count {
      let nrm = min(max(Double(raw[i] / globalMax), 0.0), 1.0)
      let logAmp = log(1.0 + nrm * 18.0) / logDen
      raw[i] = Float(min(max(logAmp, Double(defaultFloor)), 1.0))
    }
    return raw
  }

  private static func goertzelMagnitude(
    samples: [Float],
    start: Int,
    length: Int,
    sampleRate: Double,
    targetHz: Double
  ) -> Float {
    let k = max(1, Int(0.5 + (Double(length) * targetHz / sampleRate)))
    let omega = (2.0 * Double.pi * Double(k)) / Double(length)
    let coeff = 2.0 * cos(omega)
    var sPrev = 0.0
    var sPrev2 = 0.0
    let denom = Double(max(length - 1, 1))
    for i in 0..<length {
      let w = 0.5 - 0.5 * cos((2.0 * Double.pi * Double(i)) / denom)
      let sample = Double(samples[start + i]) * w
      let s = sample + coeff * sPrev - sPrev2
      sPrev2 = sPrev
      sPrev = s
    }
    let power = sPrev2 * sPrev2 + sPrev * sPrev - coeff * sPrev * sPrev2
    if power <= 0 {
      return 0
    }
    return Float(sqrt(power) / Double(length))
  }
}
