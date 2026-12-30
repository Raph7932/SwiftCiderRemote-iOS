#if PRIVATE_PLAYER
import AudioToolbox
import Foundation

// One continuously running output queue. Only numeric levels ever arrive from
// the PC. Silence at the queue's volume control leaves device volume alone.
final class MutedPeakPlayer {
    private static let rate = 24_000.0
    private static let frames = 480
    private static let bytes = UInt32(frames * MemoryLayout<Float>.stride)

    // The callback and peak updates share a serial queue. A callback never
    // waits for the UI or the network. Do not retain the parent in the block.
    private final class Renderer: @unchecked Sendable {
        var signal = PeakSignal()
        var level: UInt8 = 0
        var sequence: UInt64 = 0
        var bands: UInt64 = 0
        var bandSequence: UInt64 = 0
        var closed = false

        func fill(_ queue: AudioQueueRef, _ buffer: AudioQueueBufferRef) {
            guard !closed else { return }
            let samples = UnsafeMutableBufferPointer(
                start: buffer.pointee.mAudioData.assumingMemoryBound(to: Float.self),
                count: MutedPeakPlayer.frames
            )
            if MutedPeakPlayer.isMuted(queue) {
                signal.render(into: samples, sampleRate: MutedPeakPlayer.rate,
                              level: level, sequence: sequence, bands: bands, bandSequence: bandSequence)
            } else {
                // Never submit a nonzero buffer if mute cannot be verified.
                for i in samples.indices { samples[i] = 0 }
            }
            buffer.pointee.mAudioDataByteSize = MutedPeakPlayer.bytes
            if AudioQueueEnqueueBuffer(queue, buffer, 0, nil) != noErr { closed = true }
        }
    }

    private let worker = DispatchQueue(label: "SwiftCider.mutedLevels", qos: .userInitiated)
    private let renderer = Renderer()
    private var output: AudioQueueRef?

    init?() {
        var format = AudioStreamBasicDescription(
            mSampleRate: Self.rate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagsNativeFloatPacked,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
            mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0
        )
        let state = renderer
        var queue: AudioQueueRef?
        let created = AudioQueueNewOutputWithDispatchQueue(&queue, &format, 0, worker) { queue, buffer in
            state.fill(queue, buffer)
        }
        guard created == noErr, let queue else { return nil }
        output = queue
        guard AudioQueueSetParameter(queue, kAudioQueueParam_Volume, 0) == noErr,
              Self.isMuted(queue) else { stop(); return nil }
        // Prime with digital silence before accepting any live peaks.
        for _ in 0..<3 {
            var buffer: AudioQueueBufferRef?
            guard AudioQueueAllocateBuffer(queue, Self.bytes, &buffer) == noErr,
                  let buffer else { stop(); return nil }
            memset(buffer.pointee.mAudioData, 0, Int(Self.bytes))
            buffer.pointee.mAudioDataByteSize = Self.bytes
            guard AudioQueueEnqueueBuffer(queue, buffer, 0, nil) == noErr else { stop(); return nil }
        }
        guard AudioQueueStart(queue, nil) == noErr, Self.isMuted(queue) else { stop(); return nil }
    }

    private static func isMuted(_ queue: AudioQueueRef) -> Bool {
        var volume: Float = 1
        return AudioQueueGetParameter(queue, kAudioQueueParam_Volume, &volume) == noErr && volume == 0
    }

    var running: Bool {
        guard let output, Self.isMuted(output) else { return false }
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioQueueGetProperty(output, kAudioQueueProperty_IsRunning, &value, &size) == noErr
            && value != 0 && worker.sync { !renderer.closed }
    }

    func accept(_ peak: UInt8) {
        worker.async { [renderer] in
            renderer.sequence &+= 1
            renderer.level = peak
        }
    }

    func acceptBands(_ bands: UInt64) {
        guard bands >> 48 == 1 else { return }
        worker.async { [renderer] in
            renderer.bandSequence &+= 1
            renderer.bands = bands
        }
    }

    func reset() {
        worker.async { [renderer] in
            renderer.level = 0
            renderer.sequence = 0
            renderer.bands = 0
            renderer.bandSequence = 0
            renderer.signal = PeakSignal()
        }
    }

    func stop() {
        guard let queue = output else { return }
        output = nil
        worker.sync { renderer.closed = true }
        AudioQueueStop(queue, true)
        AudioQueueDispose(queue, true)
    }

    deinit { stop() }
}
#endif
