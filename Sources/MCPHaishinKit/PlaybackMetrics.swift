@preconcurrency import AVFoundation
import Foundation
import HaishinKit
import MCP

/// Opt-in bounded numerical playback measurements. No PCM or video history is retained.
/// Video is observed at paced StreamOutput delivery, audio after AudioPlayer enqueue;
/// these are not pre-scheduling decoder callbacks, physical display, speaker, or latency measurements.
public final class PlaybackMetrics: StreamOutput, @unchecked Sendable {
    private let lock = NSLock()
    private var enabled = false
    private var stoppedAt: Double?
    private var baseline = ProcessInfo.processInfo.systemUptime
    private var videoCount = 0, audioCount = 0, pcmBytes = 0, pcmFrames = 0
    private var firstVideo: Double?, firstAudio: Double?, lastVideo: Double?, lastPTS: Double?, maxGap: Double?
    private var backsteps = 0
    private var energy = 0.0
    private var sampleCount = 0
    private var rate: Double?, channels: Int?
    private var windows = 0, failedWindows = 0, unsupported = 0, windowFrames = 0
    private var windowEnergy = [Double](repeating: 0, count: 2)
    private var real = [Double](repeating: 0, count: 10), imaginary = [Double](repeating: 0, count: 10)
    private var minRMS = [Double?](repeating: nil, count: 2), minFraction = [Double?](repeating: nil, count: 2)
    /// Creates a disabled tracker. Attach it only to the receive stream being measured.
    public init() {}
    /// Clears all numerical counters and enables observation. Call before connect for startup timings.
    public func start() {
        lock.lock(); defer { lock.unlock() }
        enabled = true; stoppedAt = nil; baseline = ProcessInfo.processInfo.systemUptime
        videoCount = 0; audioCount = 0; pcmBytes = 0; pcmFrames = 0; sampleCount = 0; energy = 0
        firstVideo = nil; firstAudio = nil; lastVideo = nil; lastPTS = nil; maxGap = nil; backsteps = 0
        rate = nil; channels = nil; windows = 0; failedWindows = 0; unsupported = 0; windowFrames = 0
        windowEnergy = [0,0]; real = Array(repeating: 0, count: 10); imaginary = Array(repeating: 0, count: 10); minRMS = [nil,nil]; minFraction = [nil,nil]
    }
    /// Disables callbacks and preserves the last counters; late callbacks are ignored.
    public func stop() { lock.lock(); if enabled { stoppedAt = ProcessInfo.processInfo.systemUptime }; enabled = false; lock.unlock() }
    /// Returns numerical values; unavailable observations are JSON null.
    public func snapshot() -> Value {
        lock.lock(); defer { lock.unlock() }
        func value(_ number: Double?) -> Value { number.map(Value.double) ?? .null }
        let elapsed = max(0, (stoppedAt ?? ProcessInfo.processInfo.systemUptime) - baseline)
        let tone: Value = failedWindows > 0 ? .bool(false) : (windows > 0 && unsupported == 0 ? .bool(true) : .null)
        return .object([
            "active": .bool(enabled), "boundary": .string("StreamOutput: paced video delivery; PCM after AudioPlayer enqueue"),
            "elapsedMillis": .double(elapsed * 1000), "decodedVideoBuffers": .int(videoCount), "decodedAudioBuffers": .int(audioCount),
            "firstOutputVideoMillis": value(firstVideo.map { $0 * 1000 }), "firstOutputAudioMillis": value(firstAudio.map { $0 * 1000 }),
            "outputCallbackFps": value(firstVideo.flatMap { first in lastVideo.flatMap { last in last > first ? Double(max(0,videoCount-1))/(last-first) : nil } }),
            "maximumVideoCallbackGapMillis": value(maxGap.map { $0 * 1000 }), "outputVideoPtsBacksteps": .int(backsteps),
            "decodedPcmBytes": .int(pcmBytes), "measuredSamplesAcrossChannels": .int(sampleCount), "observedVideoSpanMillis": value(firstVideo.flatMap { first in lastVideo.map { ($0-first)*1000 } }), "pcmFrames": .int(pcmFrames), "pcmRmsAcrossChannels": value(sampleCount > 0 ? sqrt(energy/Double(sampleCount)) : nil),
            "lastAudioSampleRate": value(rate), "lastAudioChannels": channels.map(Value.int) ?? .null, "toneVerified": tone,
            "stereoTones": .object(["verified": tone, "frequencyToleranceHz": .int(2), "expectedLeftHz": .int(440), "expectedRightHz": .int(880), "completeWindows": .int(windows), "failedWindows": .int(failedWindows), "partialWindowFrames": .int(windowFrames), "unsupportedBuffers": .int(unsupported),
                "minimumLeftRms": value(minRMS[0]), "minimumRightRms": value(minRMS[1]), "minimumLeftToneFraction": value(minFraction[0]), "minimumRightToneFraction": value(minFraction[1])]),
            "physicalOutputVerified": .null, "oneWayLatencyMillis": .null, "avSyncMillis": .null
        ])
    }
    /// Counts decoded video at its paced delivery point and checks delivery-order PTS backsteps.
    public func stream(_ stream: some StreamConvertible, didOutput video: CMSampleBuffer) {
        lock.lock(); defer { lock.unlock() }; guard enabled, video.imageBuffer != nil else { return }
        let now = ProcessInfo.processInfo.systemUptime - baseline
        if firstVideo == nil { firstVideo = now }
        if let lastVideo { maxGap = max(maxGap ?? 0, now-lastVideo) }; lastVideo = now; videoCount += 1
        let pts = video.presentationTimeStamp.seconds
        if pts.isFinite { if let lastPTS, pts < lastPTS { backsteps += 1 }; lastPTS = pts }
    }
    /// Measures supported float32/Int16 PCM RMS and each complete one-second L440/R880 window.
    public func stream(_ stream: some StreamConvertible, didOutput audio: AVAudioBuffer, when: AVAudioTime) {
        lock.lock(); defer { lock.unlock() }; guard enabled else { return }; audioCount += 1
        guard let pcm = audio as? AVAudioPCMBuffer else { unsupported += 1; return }
        if firstAudio == nil { firstAudio = ProcessInfo.processInfo.systemUptime-baseline }
        let buffers = UnsafeMutableAudioBufferListPointer(pcm.mutableAudioBufferList)
        pcmBytes += buffers.reduce(0) { $0 + Int($1.mDataByteSize) }; pcmFrames += Int(pcm.frameLength)
        let count = Int(pcm.format.channelCount), sampleRate = pcm.format.sampleRate
        guard sampleRate.isFinite, sampleRate >= 8000, sampleRate <= 192000, count > 0,
              pcm.format.commonFormat == .pcmFormatFloat32 || pcm.format.commonFormat == .pcmFormatInt16 else { unsupported += 1; return }
        if let rate, rate != sampleRate || channels != count { unsupported += 1; windowFrames = 0; windowEnergy = [0,0]; real = Array(repeating: 0, count: 10); imaginary = Array(repeating: 0, count: 10) }
        rate = sampleRate; channels = count
        if count != 2 { unsupported += 1 }
        for frame in 0..<Int(pcm.frameLength) {
            for channel in 0..<count {
                let index = pcm.format.isInterleaved ? frame*count+channel : frame
                let plane = pcm.format.isInterleaved ? 0 : channel
                let sample: Double
                if let data = pcm.floatChannelData { sample = Double(data[plane][index]) }
                else if let data = pcm.int16ChannelData { sample = Double(data[plane][index])/32768 }
                else { continue }
                guard sample.isFinite else { unsupported += 1; continue }
                energy += sample*sample; sampleCount += 1
                if count == 2 {
                    windowEnergy[channel] += sample*sample
                    for delta in -2...2 {
                        let index = channel*5+delta+2
                        let phase = 2*Double.pi*((channel == 0 ? 440.0 : 880.0)+Double(delta))*Double(windowFrames)/sampleRate
                        real[index] += sample*cos(phase); imaginary[index] += sample*sin(phase)
                    }
                }
            }
            if count == 2 {
                windowFrames += 1
                if windowFrames >= Int(sampleRate.rounded()) {
                    windows += 1; var passed = true
                    for channel in 0..<2 {
                        let rms = sqrt(windowEnergy[channel]/Double(windowFrames))
                        let candidates = (0..<5).map { offset in
                            let index = channel*5+offset
                            return 2*(real[index]*real[index]+imaginary[index]*imaginary[index])/(Double(windowFrames)*windowEnergy[channel])
                        }
                        let fraction: Double = windowEnergy[channel] > 0 ? (candidates.max() ?? 0) : 0
                        minRMS[channel] = min(minRMS[channel] ?? rms, rms); minFraction[channel] = min(minFraction[channel] ?? fraction, fraction)
                        passed = passed && rms >= 0.005 && fraction >= 0.25
                    }
                    if !passed { failedWindows += 1 }
                    windowFrames = 0; windowEnergy = [0,0]; real = Array(repeating: 0, count: 10); imaginary = Array(repeating: 0, count: 10)
                }
            }
        }
    }
}
