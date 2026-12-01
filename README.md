# 🔌 MCPHaishinKit

[![CI](https://github.com/HaishinKit/MCPHaishinKit/actions/workflows/ci.yml/badge.svg)](https://github.com/HaishinKit/MCPHaishinKit/actions/workflows/ci.yml)
![Swift 6.2+](https://img.shields.io/badge/Swift-6.2%2B-orange)
[![BSD 3-Clause](https://img.shields.io/badge/license-BSD--3--Clause-blue)](LICENSE.md)

Optional MCP tools for HaishinKit Swift, using the official MCP Swift SDK.
Requires macOS 13, iOS/tvOS/Mac Catalyst 16, or visionOS 1.3 and later.
The core HaishinKit package retains its existing platform minimums.

## 📦 Installation

No release tag is available yet. For development, add this Swift package and link
its `MCPHaishinKit` product:

```swift
.package(url: "https://github.com/HaishinKit/MCPHaishinKit.git", branch: "main")
```

The package depends on HaishinKit Swift 2.3.3 or later. Pin a tested commit when
reproducibility is required; a development branch is not a versioned release.

## 🎛️ Features

- Authenticated MCP Streamable HTTP on IPv4 loopback.
- Application-approved JPEG capture from composition or playback output.
- Application-owned tool registration and explicit server lifecycle.
- Opt-in numerical playback video/PCM and stereo test-tone measurements.
- Debug and Release support without automatic device capture or credential logging.

See the [API guide](Sources/MCPHaishinKit/Docs.docc/MCPHaishinKit.md) for lifecycle,
authentication and observation boundaries. CI generates the full DocC reference as
a downloadable `package-validation` artifact. Playback metrics do not establish
physical display/speaker output, perceptual A/V sync or one-way latency.

## 🖥️ Examples

The HaishinKit Swift [macOS sample](https://github.com/HaishinKit/HaishinKit.swift/tree/main/Examples)
provides the integration entry point. Its MCP integration is being developed
separately; check the sample revision before assuming these tools are included.
The sample adapter controls the normal Publish/Playback models rather than a
separate test pipeline.

## 🧪 Development

Use the Xcode version in `.xcode-version`:

```sh
ruby scripts/with_xcode.rb swift test
ruby scripts/with_xcode.rb swift build -c release
```
