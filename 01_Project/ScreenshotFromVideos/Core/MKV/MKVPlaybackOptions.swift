//
//  MKVPlaybackOptions.swift
//  ScreenshotFromVideos
//
//  libmpv options for the MKV player (direct-MKV task 2.2), ported from the experiment's adapter
//  (scripts/tests/mkv-spike/player/mkv_player.c). They lock libmpv to the one selected file: no
//  user configuration, scripts, sidecars, external references or playlists, and the container's
//  own timeline (`rebase-start-time=no`, so the clip clock is the source PTS).
//

import Foundation

/// Settings a caller may vary. Everything that isolates libmpv is fixed in `MKVPlaybackOptions`.
struct MKVPlaybackConfiguration: Sendable {
    /// libmpv `ao`; nil keeps libmpv's default (Core Audio). Headless tests pass "null".
    var audioOutput: String?
    /// libmpv `hwdec`. "no" is software decoding: measured 3.2, it cut the first picture from 172 to 60 ms
    /// and exact seeks from 21 to 2 ms against VideoToolbox copy-back.
    var hardwareDecoding: String
    /// Receives the player's log lines (also sent to the unified log). Called on any thread.
    var log: (@Sendable (String) -> Void)?

    static let standard = MKVPlaybackConfiguration(audioOutput: nil, hardwareDecoding: "no", log: nil)
}

enum MKVPlaybackOptions {
    struct Option: Sendable {
        let name: String
        let value: String
        /// Refusal makes the open fail.
        let required: Bool
        /// "Option not found" is accepted because the pinned build compiled the feature out
        /// (Lua/JavaScript scripting and the scripts that use it: ytdl hook, OSC, stats, console,
        /// select, auto profiles), which isolates at least as well.
        let compiledOutIsFine: Bool

        init(_ name: String, _ value: String, required: Bool = true, compiledOutIsFine: Bool = false) {
            self.name = name
            self.value = value
            self.required = required
            self.compiledOutIsFine = compiledOutIsFine
        }
    }

    /// Options set before `mpv_initialize`, in order.
    static func options(for configuration: MKVPlaybackConfiguration) -> [Option] {
        var list: [Option] = [
            // No user or global configuration, profiles, scripts or network helpers.
            Option("config", "no"),
            Option("load-scripts", "no", compiledOutIsFine: true),
            Option("ytdl", "no", compiledOutIsFine: true),
            Option("load-auto-profiles", "no", required: false, compiledOutIsFine: true),
            Option("load-stats-overlay", "no", required: false, compiledOutIsFine: true),
            Option("load-osd-console", "no", required: false, compiledOutIsFine: true),
            Option("load-select", "no", required: false, compiledOutIsFine: true),
            Option("use-filedir-conf", "no"),
            Option("resume-playback", "no"),
            Option("save-position-on-quit", "no"),
            // No input handling, on-screen controller or OSD: the app owns transport and overlays.
            Option("input-default-bindings", "no"),
            Option("input-builtin-bindings", "no", required: false),
            Option("input-vo-keyboard", "no", required: false),
            Option("input-terminal", "no", required: false),
            Option("terminal", "no", required: false),
            Option("osc", "no", required: false, compiledOutIsFine: true),
            Option("osd-level", "0", required: false),
            Option("osd-bar", "no", required: false),
            // Only the selected file: no sidecar subtitles or audio, no playlists, references,
            // linked segments, directory expansion or cover-art discovery.
            Option("sub-auto", "no"),
            Option("audio-file-auto", "no"),
            Option("cover-art-auto", "no", required: false),
            Option("autoload-files", "no", required: false),
            Option("autocreate-playlist", "no"),
            Option("load-unsafe-playlists", "no"),
            Option("access-references", "no"),
            Option("ordered-chapters", "no"),
            Option("directory-mode", "ignore", required: false),
            Option("demuxer-lavf-o", "protocol_whitelist=file"),
            Option("audio-display", "no", required: false),
            Option("sid", "no"),
            // Matroska only (no probing of other demuxers) and only the supported codecs. mpv 0.42 appends
            // every other decoder of the track's codec after the listed ones unless the list ends in "-"
            // (deprecated, logs a warning but still honoured), so the list ends in "-". An unsupported
            // audio codec then has no decoder and the video plays silent.
            Option("demuxer", "mkv"),
            Option("vd", "h264,-"),
            Option("ad", "aac,-"),
            // The video track is chosen in the on_preloaded hook by picture-track position; nothing is
            // decoded before that, so no picture of another track can reach the surface.
            Option("vid", "no"),
            Option("idle", "yes"),
            Option("vo", "libmpv"),
            Option("hwdec", configuration.hardwareDecoding, required: false),
            Option("keep-open", "always"),
            Option("pause", "yes"),
            Option("hr-seek", "yes"),
            Option("hr-seek-framedrop", "no", required: false),
            Option("interpolation", "no"),
            Option("video-sync", "audio", required: false),
            // Ordered dither: the default error-diffusion path cost ~20 ms on every first picture (3.2).
            Option("dither", "ordered", required: false),
            // The audio clock starts at play, not at the seek target, so video paces at 1x (3.2: 457 ms for 2,000 ms).
            Option("initial-audio-sync", "no", required: false),
            // Container timeline: time-pos, seeks and the drawn-frame tag use the demuxer's own timestamps.
            Option("rebase-start-time", "no"),
            Option("msg-level", "all=warn", required: false),
        ]
        if let audioOutput = configuration.audioOutput {
            list.append(Option("ao", audioOutput, required: false))
        }
        return list
    }
}
