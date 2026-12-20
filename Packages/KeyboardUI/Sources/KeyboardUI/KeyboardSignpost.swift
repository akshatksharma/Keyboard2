import OSLog

/// Zero-overhead OSSignposter intervals for Xcode Instruments (Time Profiler,
/// Animation Hitches, and Points of Interest) across every keyboard pipeline stage.
enum KeyboardSignpost {
    static let signposter = OSSignposter(
        subsystem: "com.akshatksharma.keyboard2",
        category: "perf"
    )
}
