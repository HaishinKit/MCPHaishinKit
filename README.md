# 🔌 MCPHaishinKit

Optional, application-owned MCP tools for HaishinKit Swift. Uses the official MCP
Swift SDK 0.12.0 with authenticated Streamable HTTP on IPv4 loopback.

## 📦 Local development

Requires Swift 6.2+, macOS 13, iOS/tvOS/Mac Catalyst 16, or visionOS 1.3.
This local prototype references the adjacent `../swift-mcp` checkout. No remote
repository or release is available yet. Add this directory as a local Swift package
and link the `MCPHaishinKit` product. Existing HaishinKit minimum OS versions are unchanged.

```swift
import MCPHaishinKit
let capture = FrameCapture()
let server = McpServer(configuration: try .init())
try await server.addCaptureTools(capture)
// Attach capture to an application-approved mixer or playback stream.
try await server.start()
// Share configuration.bearerToken through trusted application UI, never a URL.
// When the owning controller ends: detach the output, clear it, and stop the server.
```

## 🎛️ Capabilities

- Official MCP tools, JSON responses, application-defined tool registration.
- JPEG capture from one explicitly attached composition/playback output.
- Opt-in bounded playback video/PCM metrics and L440/R880 test-tone checks.
- Debug and Release support; no automatic device capture, permission requests, or logging.

The application owns approval, lifecycle and thread isolation. The listener accepts
only IPv4 loopback, exact local Host headers and bearer authentication; all Origin
headers are rejected. Browser/LAN exposure, SSE sessions, OAuth and TLS termination
are outside this API. Each active window/server needs its own port.

Playback metrics observe paced StreamOutput video and PCM after AudioPlayer enqueue.
They do not measure pre-scheduling decoder callbacks, physical display/speakers,
perceptual sync or one-way latency. Missing measurements remain null. Tone checks
measure complete one-second PCM content windows, not packet-PTS continuity.

## 🖥️ macOS sample

The adjacent Swift example workspace references this local package. Its ordinary
Publish/Playback screens expose stream control, generated-signal recording and
measurements in both Debug and Release. The Debug settings page shows the endpoint
and offers a token-copy button. This is a sample endpoint, not a hosted MCP service.

The current adapter uses port 18081 and retains MCP destinations in memory without
changing saved connection preferences. HTTP bearer signaling is explicitly rejected
until the Swift HTTP session supports it. RTMP/SRT and unauthenticated WHIP/WHEP use
the normal session builder. Inspect each tool schema for arguments.
