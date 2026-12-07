//
//  MediaStackVersion.swift
//  ScreenshotFromVideos
//
//  Versions of the bundled media stack (direct-MKV plan, task 1.1), read from
//  the loaded libraries. Also keeps the MediaStackC module import compiled
//  under Swift 6 so later tasks (MKV reader and player) can rely on it.
//

import MediaStackC

enum MediaStackVersion {
    /// FFmpeg release, for example "9.1".
    static var ffmpeg: String { String(cString: av_version_info()) }

    /// libavformat as "major.minor.micro".
    static var libavformat: String { dotted(avformat_version()) }

    /// libmpv client API as "major.minor".
    static var libmpvClientAPI: String {
        let v = mpv_client_api_version()
        return "\(v >> 16).\(v & 0xFFFF)"
    }

    /// The headers declare the patched drawn-frame render parameter.
    static var hasDrawnFrameInfo: Bool { MPV_RENDER_HAS_DRAWN_FRAME_INFO == 1 }

    private static func dotted(_ v: UInt32) -> String {
        "\(v >> 16).\((v >> 8) & 0xFF).\(v & 0xFF)"
    }
}
