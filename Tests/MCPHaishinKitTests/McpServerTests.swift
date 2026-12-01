import AVFoundation
import Foundation
import HaishinKit
import MCP
import RTMPHaishinKit
@testable import MCPHaishinKit
import Testing

@Test func rejectsInvalidConfiguration() throws {
    #expect(throws: (any Error).self) { try McpServer.Configuration(port: 0) }
    #expect(throws: (any Error).self) { try McpServer.Configuration(bearerToken: "short") }
    #expect(throws: (any Error).self) { try McpServer.Configuration(bearerToken: String(repeating: "\n", count: 32)) }
}
@Test func httpFramingIsBoundedAndUnambiguous() throws {
    #expect(try HTTPParser.parse(Data("POST /mcp HTTP/1.1\r\nContent-Length: 3\r\n\r\n{".utf8)) == nil)
    #expect(throws: (any Error).self) { try HTTPParser.parse(Data("POST /mcp HTTP/1.1\r\nContent-Length: 1\r\ncontent-length: 1\r\n\r\n{}".utf8)) }
    #expect(throws: (any Error).self) { try HTTPParser.parse(Data("POST /mcp HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n".utf8)) }
    #expect(throws: (any Error).self) { try HTTPParser.parse(Data(repeating: 65, count: 16385)) }
}
@Test func authenticationPrecedesToolDispatch() async throws {
    let config = try McpServer.Configuration()
    let server = McpServer(configuration: config)
    let body = Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#.utf8)
    let headers = ["Host":"127.0.0.1:8080", "Content-Type":"application/json", "Accept":"application/json"]
    #expect(await server.handle(HTTPRequest(method:"POST", headers:headers, body:body, path:"/mcp")).statusCode == 401)
    var authorized = headers; authorized["Authorization"] = "Bearer " + config.bearerToken
    var browser = authorized; browser["Origin"] = "http://localhost"
    #expect(await server.handle(HTTPRequest(method:"POST", headers:browser, body:body, path:"/mcp")).statusCode == 403)
    var wrongHost = authorized; wrongHost["Host"] = "attacker.example:8080"
    #expect(await server.handle(HTTPRequest(method:"POST", headers:wrongHost, body:body, path:"/mcp")).statusCode == 403)
    try await server.addTool(Tool(name:"test", description:"Test", inputSchema:.object(["type":.string("object")]))) { _ in .init(content:[.text("ok")]) }
    let response = await server.handle(HTTPRequest(method:"POST", headers:authorized, body:body, path:"/mcp"))
    #expect(response.statusCode == 200)
    #expect(String(data: response.bodyData ?? Data(), encoding:.utf8)?.contains("test") == true)
    #expect(await server.handle(HTTPRequest(method:"GET", headers:authorized, path:"/mcp")).statusCode == 405)
}
@Test func concurrentClientsCanReuseRequestIDs() async throws {
    let config = try McpServer.Configuration(); let server = McpServer(configuration:config)
    try await server.addTool(Tool(name:"echo", description:"Echo", inputSchema:.object(["type":.string("object")]))) { arguments in
        .init(content:[.text(arguments["message"]?.stringValue ?? "missing")])
    }
    let headers = ["Host":"127.0.0.1:8080", "Authorization":"Bearer " + config.bearerToken, "Content-Type":"application/json", "Accept":"application/json"]
    await withTaskGroup(of: Bool.self) { group in
        for index in 0..<8 {
            group.addTask {
                let body = Data("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"echo\",\"arguments\":{\"message\":\"client-\(index)\"}}}".utf8)
                let result = await server.handle(HTTPRequest(method:"POST",headers:headers,body:body,path:"/mcp"))
                return String(data:result.bodyData ?? Data(),encoding:.utf8)?.contains("client-\(index)") == true
            }
        }
        for await matched in group { #expect(matched) }
    }
}
@Test func metricsStartUnknownAndStopIgnoresLateBuffers() {
    let metrics = PlaybackMetrics(); metrics.start(); metrics.stop()
    let value = metrics.snapshot()
    #expect(value.objectValue?["pcmRmsAcrossChannels"] == .null)
    #expect(value.objectValue?["toneVerified"] == .null)
    #expect(value.objectValue?["firstOutputVideoMillis"] == .null)
    #expect(value.objectValue?["physicalOutputVerified"] == .null)
}
@Test func captureRequiresAnApprovedFrame() throws {
    let capture = FrameCapture()
    #expect(throws:(any Error).self) { try capture.capture() }
    #expect(throws:(any Error).self) { try capture.capture(maxWidth:0) }
}

@Test func stereoPCMWindowsAndLateCallbacks() throws {
    let stream = RTMPStream(connection: RTMPConnection())
    let metrics = PlaybackMetrics(); metrics.start()
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate:48000, channels:2))
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat:format, frameCapacity:48000))
    buffer.frameLength = 48000
    let data = try #require(buffer.floatChannelData)
    for channel in 0..<2 { for sample in 0..<48000 {
        data[channel][sample] = Float(0.08*sin(2 * Double.pi * (channel == 0 ? 440.0 : 880.0)*Double(sample)/48000))
    } }
    metrics.stream(stream, didOutput:buffer, when:AVAudioTime(sampleTime:0,atRate:48000))
    metrics.stream(stream, didOutput:buffer, when:AVAudioTime(sampleTime:48000,atRate:48000))
    let before = metrics.snapshot().objectValue
    #expect(before?["toneVerified"] == .bool(true))
    #expect(before?["stereoTones"]?.objectValue?["completeWindows"] == .int(2))
    #expect(before?["pcmFrames"] == .int(96000))
    metrics.stop()
    metrics.stream(stream, didOutput:buffer, when:AVAudioTime(sampleTime:96000,atRate:48000))
    #expect(metrics.snapshot().objectValue?["pcmFrames"] == .int(96000))
    metrics.start()
    for channel in 0..<2 { for sample in 0..<48000 { data[channel][sample] = 0 } }
    metrics.stream(stream, didOutput:buffer, when:AVAudioTime(sampleTime:0,atRate:48000))
    #expect(metrics.snapshot().objectValue?["toneVerified"] == .bool(false))
}

@Test func listenerLifecycleOverHTTP() async throws {
    let config = try McpServer.Configuration(port: UInt16.random(in: 40000...50000))
    let server = McpServer(configuration: config)
    for _ in 0..<2 {
        try await server.start()
        var request = URLRequest(url: server.endpoint)
        request.timeoutInterval = 3
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#.utf8)
        let (_, response) = try await URLSession.shared.data(for:request)
        #expect((response as? HTTPURLResponse)?.statusCode == 401)
        await server.stop()
    }
}

@Test func stopDuringStartupDoesNotLoseRestartedListener() async throws {
    let config = try McpServer.Configuration(port: UInt16.random(in: 40000...50000))
    let server = McpServer(configuration: config)
    for _ in 0..<12 {
        let first = Task { try await server.start() }
        await Task.yield()
        await server.stop()
        try await server.start()
        _ = try? await first.value
        var request = URLRequest(url: server.endpoint)
        request.timeoutInterval = 3; request.httpMethod = "POST"
        let (_,response) = try await URLSession.shared.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 401)
        await server.stop()
    }
}

@Test func clearedFrameCannotBeRestoredByLateCallback() async throws {
    let stream = RTMPStream(connection: RTMPConnection())
    let capture = FrameCapture()
    var pixel: CVPixelBuffer?
    #expect(CVPixelBufferCreate(nil,64,64,kCVPixelFormatType_32BGRA,nil,&pixel) == kCVReturnSuccess)
    let image = try #require(pixel)
    var format: CMVideoFormatDescription?
    #expect(CMVideoFormatDescriptionCreateForImageBuffer(allocator:nil,imageBuffer:image,formatDescriptionOut:&format) == noErr)
    var timing = CMSampleTimingInfo(duration:CMTime(value:1,timescale:30),presentationTimeStamp:.zero,decodeTimeStamp:.invalid)
    var sample: CMSampleBuffer?
    #expect(CMSampleBufferCreateReadyWithImageBuffer(allocator:nil,imageBuffer:image,formatDescription:try #require(format),sampleTiming:&timing,sampleBufferOut:&sample) == noErr)
    let video = try #require(sample)
    capture.stream(stream,didOutput:video)
    #expect(try capture.capture().isError != true)
    capture.clear()
    capture.stream(stream,didOutput:video)
    #expect(throws:(any Error).self) { try capture.capture() }
    capture.activate()
    #expect(throws:(any Error).self) { try capture.capture() }
    capture.stream(stream,didOutput:video)
    #expect(try capture.capture().isError != true)
}

@Test func concurrentStartReportsBindFailureToEveryCaller() async throws {
    let configuration = try McpServer.Configuration(port:UInt16.random(in:40000...50000))
    let blocker = McpServer(configuration:configuration)
    try await blocker.start()
    let candidate = McpServer(configuration:configuration)
    let first = Task { do { try await candidate.start(); return true } catch { return false } }
    let second = Task { do { try await candidate.start(); return true } catch { return false } }
    #expect(await first.value == false)
    #expect(await second.value == false)
    await candidate.stop(); await blocker.stop()
}

@Test func builtInCaptureRejectsMalformedArguments() async throws {
    let configuration = try McpServer.Configuration()
    let server = McpServer(configuration:configuration)
    let capture = FrameCapture()
    var pixel: CVPixelBuffer?
    #expect(CVPixelBufferCreate(nil,64,64,kCVPixelFormatType_32BGRA,nil,&pixel) == kCVReturnSuccess)
    let image = try #require(pixel)
    var format: CMVideoFormatDescription?
    #expect(CMVideoFormatDescriptionCreateForImageBuffer(allocator:nil,imageBuffer:image,formatDescriptionOut:&format) == noErr)
    var timing = CMSampleTimingInfo(duration:CMTime(value:1,timescale:30),presentationTimeStamp:.zero,decodeTimeStamp:.invalid)
    var sample: CMSampleBuffer?
    #expect(CMSampleBufferCreateReadyWithImageBuffer(allocator:nil,imageBuffer:image,formatDescription:try #require(format),sampleTiming:&timing,sampleBufferOut:&sample) == noErr)
    capture.stream(RTMPStream(connection:RTMPConnection()),didOutput:try #require(sample))
    try await server.addCaptureTools(capture)
    let headers = ["Host":"127.0.0.1:8080", "Authorization":"Bearer " + configuration.bearerToken, "Content-Type":"application/json", "Accept":"application/json"]
    for arguments in ["{\"unknown\":1}", "{\"quality\":\"high\"}", "{\"maxWidth\":null}"] {
        let body = Data("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"capture_frame\",\"arguments\":\(arguments)}}".utf8)
        let response = await server.handle(HTTPRequest(method:"POST",headers:headers,body:body,path:"/mcp"))
        let data = try #require(response.bodyData)
        let raw = try JSONSerialization.jsonObject(with:data)
        let object = try #require(raw as? [String:Any])
        #expect((object["result"] as? [String:Any])?["isError"] as? Bool == true)
    }
}
