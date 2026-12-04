import AVFoundation
import CoreAudio
import CoreMedia
import Foundation
import os

struct LiveAudioChunk: Sendable {
    let start: Double
    let sampleRate: Double
    let samples: [Float]

    var end: Double { start + Double(samples.count) / sampleRate }
}

// The capture callback only writes into preallocated memory. File recording can continue
// even when the transcript reader is busy or still preparing its language model.
final class LiveAudioTrack: Sendable {
    private static let slots = 256
    private static let samplesPerSlot = 2048

    private struct Packet: Sendable {
        var start = 0.0
        var rate = 1.0
        var count = 0
    }

    private struct Ring: Sendable {
        var samples = [Float](repeating: 0, count: slots * samplesPerSlot)
        var packets = [Packet](repeating: Packet(), count: slots)
        var first = 0
        var count = 0
    }

    private let ring = OSAllocatedUnfairLock(initialState: Ring())

    func append(_ buffers: UnsafeMutableAudioBufferListPointer, frames: Int, format: AudioStreamBasicDescription,
                hostTime: UInt64) {
        guard frames > 0, let firstData = buffers.first?.mData else { return }
        let channels = max(1, Int(format.mChannelsPerFrame))
        let interleaved = buffers.count == 1
        let rate = format.mSampleRate
        guard rate > 0 else { return }
        let origin = AVAudioTime.seconds(forHostTime: hostTime == 0 ? mach_absolute_time() : hostTime)
        let firstPointer = firstData.assumingMemoryBound(to: Float.self)

        _ = ring.withLockIfAvailableUnchecked { state in
            for chunkStart in stride(from: 0, to: frames, by: Self.samplesPerSlot) {
                let slot = (state.first + state.count) % Self.slots
                let destination = slot * Self.samplesPerSlot
                let count = min(frames - chunkStart, Self.samplesPerSlot)
                state.packets[slot] = Packet(start: origin + Double(chunkStart) / rate, rate: rate, count: count)
                state.samples.withUnsafeMutableBufferPointer { target in
                    if channels == 1 {
                        for index in 0..<count {
                            target[destination + index] = firstPointer[chunkStart + index]
                        }
                    } else if interleaved {
                        let scale: Float = channels == 2 ? 0.5 : 1.0
                        for index in 0..<count {
                            let base = (chunkStart + index) * channels
                            var sum: Float = 0
                            for ch in 0..<channels { sum += firstPointer[base + ch] }
                            let sample = sum * scale
                            target[destination + index] = channels == 2 ? sample : max(-1, min(1, sample))
                        }
                    } else {
                        let activePlanes = min(channels, buffers.count)
                        let scale: Float = activePlanes == 2 ? 0.5 : 1.0
                        for index in 0..<count {
                            let frame = chunkStart + index
                            var sum: Float = 0
                            for plane in 0..<activePlanes {
                                if let raw = buffers[plane].mData {
                                    sum += raw.assumingMemoryBound(to: Float.self)[frame]
                                }
                            }
                            let sample = sum * scale
                            target[destination + index] = activePlanes == 2 ? sample : max(-1, min(1, sample))
                        }
                    }
                }
                if state.count == Self.slots {
                    state.first = (state.first + 1) % Self.slots
                } else {
                    state.count += 1
                }
            }
        }
    }

    func drain() -> [LiveAudioChunk] {
        ring.withLock { state in
            let chunks = (0..<state.count).map { offset in
                let slot = (state.first + offset) % Self.slots
                let packet = state.packets[slot]
                let start = slot * Self.samplesPerSlot
                return LiveAudioChunk(start: packet.start, sampleRate: packet.rate,
                                      samples: Array(state.samples[start..<(start + packet.count)]))
            }
            state.first = (state.first + state.count) % Self.slots
            state.count = 0
            return chunks
        }
    }
}

struct LiveAudioFeed: Sendable {
    let system: LiveAudioTrack?
    let microphone: LiveAudioTrack?

    init(system: Bool, microphone: Bool) {
        self.system = system ? LiveAudioTrack() : nil
        self.microphone = microphone ? LiveAudioTrack() : nil
    }

    var gain: Float { system != nil && microphone != nil ? 0.5 : 1 }

    func drain() -> [LiveAudioChunk] {
        (system?.drain() ?? []) + (microphone?.drain() ?? [])
    }
}
