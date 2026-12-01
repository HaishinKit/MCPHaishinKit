# ``MCPHaishinKit``

Expose application-approved HaishinKit tools through an authenticated local MCP server.

## Overview

Create a ``McpServer`` with explicit ``McpServer/Configuration-swift.struct``, register tools before starting,
and share its instance token only with an approved local client. Start and stop the
server with your controller. No devices are started by this module. The application
must attach ``FrameCapture`` to an approved mixer or receive stream, then detach and
clear it when capture approval ends. Protect destination credentials in custom tools.

``PlaybackMetrics`` retains numerical counters only. Video callbacks are paced for
playback; PCM is observed after AudioPlayer enqueue. These boundaries differ from
pre-scheduling decoder output. Neither metrics nor JPEG capture proves physical
presentation, speaker output, A/V synchronization or one-way latency. A complete
one-second stereo window is necessary for a tone verdict; missing values are null.

The HTTP adapter accepts bounded Content-Length requests only and closes each TCP
connection after one response. Use the endpoint's exact Host port and bearer header.
All Origin headers are rejected. GET/SSE and session management are unsupported.

## Topics

### Server lifecycle
- ``McpServer``

### Approved media observation
- ``FrameCapture``
- ``PlaybackMetrics``
