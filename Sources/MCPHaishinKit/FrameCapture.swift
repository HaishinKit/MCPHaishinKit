@preconcurrency import AVFoundation
import CoreImage
import Foundation
import HaishinKit
import ImageIO
import MCP
import UniformTypeIdentifiers

/// Keeps only the latest approved composition/playback image for the `capture_frame` tool.
/// Attach this output to the application's mixer or stream and detach it before disposal.
/// Playback images are paced StreamOutput callbacks, not pre-scheduling decoder callbacks.
public final class FrameCapture: StreamOutput, MediaMixerOutput, @unchecked Sendable {
    /// Composed video track (UInt8.max), never a raw camera track.
    public var videoTrackId: UInt8? { UInt8.max }
    /// Audio is not captured.
    public var audioTrackId: UInt8? { nil }
    private let lock = NSLock()
    private var active = true
    private var generation = 0
    private var image: CVPixelBuffer?
    /// Creates an empty frame source; no devices or capture are started.
    public init() {}
    /// Discards retained pixels and rejects subsequent callbacks until `activate()` is called.
    /// Use this when permission to capture is revoked.
    public func clear() { lock.lock(); active = false; generation += 1; image = nil; lock.unlock() }
    /// Reapproves this output after detachment/clear. Call before attaching a new source.
    /// Discards the old frame and invalidates any earlier JPEG conversion.
    public func activate() { lock.lock(); active = true; generation += 1; image = nil; lock.unlock() }
    /// Produces a JPEG of the latest available output, with bounded output dimensions.
    /// - Parameters:
    ///   - maxWidth: Maximum width in 32...1920 pixels. Images are never enlarged.
    ///   - quality: JPEG quality in 1...100.
    /// - Returns: MCP image and structured width/height/readback metadata.
    /// - Throws: Invalid arguments, missing image, or encoding failure.
    /// The timestamp is conversion completion, not camera exposure or network latency.
    public func capture(maxWidth: Int = 1280, quality: Int = 85) throws -> CallTool.Result {
        guard (32...1920).contains(maxWidth), (1...100).contains(quality) else { throw MCPError.invalidParams("Capture dimensions or quality invalid") }
        lock.lock(); let buffer = active ? image : nil; let revision = generation; lock.unlock()
        guard let buffer else { throw MCPError.invalidRequest("No approved frame available") }
        let input = CIImage(cvPixelBuffer: buffer)
        let scale = min(1, Double(maxWidth) / input.extent.width)
        let scaled = input.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cgImage = CIContext().createCGImage(scaled, from: scaled.extent) else { throw MCPError.internalError("Image conversion failed") }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { throw MCPError.internalError("JPEG unavailable") }
        CGImageDestinationAddImage(destination, cgImage, [kCGImageDestinationLossyCompressionQuality: Double(quality)/100] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw MCPError.internalError("JPEG failed") }
        lock.lock(); let approved = active && generation == revision; lock.unlock()
        guard approved else { throw MCPError.invalidRequest("Frame access revoked") }
        let metadata: Value = .object(["width": .int(cgImage.width), "height": .int(cgImage.height), "renderer": .string("CoreImage"), "readbackCompletedAtMillis": .double(Date().timeIntervalSince1970 * 1000)])
        return try .init(content: [.image(data: (data as Data).base64EncodedString(), mimeType: "image/jpeg", annotations: nil, _meta: nil)], structuredContent: metadata)
    }
    /// Receives an approved decoded playback frame; retains at most one pixel buffer.
    public func stream(_ stream: some StreamConvertible, didOutput video: CMSampleBuffer) { store(video) }
    /// Ignores audio; no PCM is retained by frame capture.
    public func stream(_ stream: some StreamConvertible, didOutput audio: AVAudioBuffer, when: AVAudioTime) {}
    /// Receives the application's approved composed video output.
    public func mixer(_ mixer: MediaMixer, didOutput sampleBuffer: CMSampleBuffer) { store(sampleBuffer) }
    /// Ignores mixer audio.
    public func mixer(_ mixer: MediaMixer, didOutput buffer: AVAudioPCMBuffer, when: AVAudioTime) {}
    /// Track selection is fixed to the composed video; requests have no effect.
    public func selectTrack(_ id: UInt8?, mediaType: CMFormatDescription.MediaType) async {}
    private func store(_ sample: CMSampleBuffer) { lock.lock(); if active { image = sample.imageBuffer }; lock.unlock() }
}
