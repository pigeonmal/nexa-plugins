import AVFoundation
import MediaToolbox

/// Detects sustained low-amplitude audio without changing the PCM samples.
/// Seeking is performed by AVPlayer on the main actor, outside the real-time tap.
final class SilenceSkipAudioTap: @unchecked Sendable {
    private enum SampleFormat {
        case float32
        case int16
    }

    private let lock = NSLock()
    private var silenceStart: Double?
    private var silenceEnd: Double?
    private var sampleFormat: SampleFormat?

    private let minimumSilenceDuration = 2.0
    private let silenceThreshold: Float = 0.01

    func prepare(format: AudioStreamBasicDescription) {
        let isFloat = (format.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        lock.lock()
        if isFloat && format.mBitsPerChannel == 32 {
            sampleFormat = .float32
        } else if !isFloat && format.mBitsPerChannel == 16 {
            sampleFormat = .int16
        } else {
            sampleFormat = nil
        }
        lock.unlock()
    }

    func record(bufferList: UnsafeMutableAudioBufferListPointer, timeRange: CMTimeRange) {
        guard timeRange.start.isNumeric, timeRange.duration.isNumeric else {
            reset()
            return
        }

        let start = CMTimeGetSeconds(timeRange.start)
        let end = CMTimeGetSeconds(CMTimeRangeGetEnd(timeRange))
        guard start.isFinite, end.isFinite, end > start else {
            reset()
            return
        }

        let peak = peakAmplitude(in: bufferList)
        guard let peak, peak <= silenceThreshold else {
            reset()
            return
        }

        lock.lock()
        defer { lock.unlock() }

        if let priorEnd = silenceEnd, abs(start - priorEnd) <= 0.15 {
            silenceEnd = max(priorEnd, end)
        } else {
            silenceStart = start
            silenceEnd = end
        }
    }

    func skipTarget(currentTime: Double) -> Double? {
        lock.lock()
        defer { lock.unlock() }

        guard let start = silenceStart, let end = silenceEnd,
              end - start >= minimumSilenceDuration,
              currentTime >= start + minimumSilenceDuration,
              currentTime + 0.05 < end else {
            return nil
        }
        return end
    }

    func reset() {
        lock.lock()
        silenceStart = nil
        silenceEnd = nil
        lock.unlock()
    }

    static func makeTap(for detector: SilenceSkipAudioTap) -> MTAudioProcessingTap? {
        let retainedDetector = Unmanaged.passRetained(detector)
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: retainedDetector.toOpaque(),
            init: { _, clientInfo, storageOut in
                storageOut.pointee = clientInfo
            },
            finalize: { tap in
                let storage = MTAudioProcessingTapGetStorage(tap)
                Unmanaged<SilenceSkipAudioTap>.fromOpaque(storage).release()
            },
            prepare: { tap, _, format in
                let detector = Unmanaged<SilenceSkipAudioTap>
                    .fromOpaque(MTAudioProcessingTapGetStorage(tap))
                    .takeUnretainedValue()
                detector.prepare(format: format.pointee)
            },
            unprepare: { _ in },
            process: { tap, frames, _, bufferList, framesOut, flagsOut in
                var sourceFlags: MTAudioProcessingTapFlags = 0
                var timeRange = CMTimeRange.invalid
                let status = MTAudioProcessingTapGetSourceAudio(
                    tap,
                    frames,
                    bufferList,
                    &sourceFlags,
                    &timeRange,
                    framesOut
                )
                flagsOut.pointee = sourceFlags
                guard status == noErr, framesOut.pointee > 0 else { return }

                let detector = Unmanaged<SilenceSkipAudioTap>
                    .fromOpaque(MTAudioProcessingTapGetStorage(tap))
                    .takeUnretainedValue()
                detector.record(
                    bufferList: UnsafeMutableAudioBufferListPointer(bufferList),
                    timeRange: timeRange
                )
            }
        )

        var tap: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(
            kCFAllocatorDefault,
            &callbacks,
            kMTAudioProcessingTapCreationFlag_PreEffects,
            &tap
        )
        guard status == noErr, let tap else {
            retainedDetector.release()
            return nil
        }
        return tap
    }

    private func peakAmplitude(in buffers: UnsafeMutableAudioBufferListPointer) -> Float? {
        lock.lock()
        let format = sampleFormat
        lock.unlock()
        guard let format else { return nil }

        var peak: Float = 0
        var foundSamples = false

        for buffer in buffers {
            guard let data = buffer.mData, buffer.mDataByteSize > 0 else { continue }
            let byteCount = Int(buffer.mDataByteSize)

            if format == .float32, byteCount.isMultiple(of: MemoryLayout<Float>.size) {
                let samples = data.assumingMemoryBound(to: Float.self)
                for index in 0..<(byteCount / MemoryLayout<Float>.size) {
                    let sample = samples[index]
                    guard sample.isFinite else { return nil }
                    peak = max(peak, abs(sample))
                }
                foundSamples = true
            } else if format == .int16, byteCount.isMultiple(of: MemoryLayout<Int16>.size) {
                let samples = data.assumingMemoryBound(to: Int16.self)
                for index in 0..<(byteCount / MemoryLayout<Int16>.size) {
                    peak = max(peak, abs(Float(samples[index]) / Float(Int16.max)))
                }
                foundSamples = true
            } else {
                return nil
            }
        }

        return foundSamples ? peak : nil
    }
}
