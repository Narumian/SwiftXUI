import Foundation
import XUI

/// Where a frame of the host's own loop went, for a debug readout: its parts in `FrameTimes.shared`, as "build",
/// "compile" and "submit", and its frames as the loop "window".
public enum FrameProbe {
    /// Milliseconds spent building the view tree and laying it out (the app's update runs before this).
    public static var build: Double { average("build") }
    /// Milliseconds spent compiling the scene into draw lists.
    public static var compile: Double { average("compile") }
    /// Milliseconds spent encoding and submitting the frame to the GPU (it includes waiting for a drawable).
    public static var submit: Double { average("submit") }
    /// Frames per second drawn.
    public static var fps: Double { FrameTimes.shared.report.loops.first { $0.name == "window" }?.fps ?? 0 }

    static func record(build: Double, compile: Double, submit: Double) {
        let times = FrameTimes.shared
        times.record("build", milliseconds: build)
        times.record("compile", milliseconds: compile)
        times.record("submit", milliseconds: submit)
        times.frame("window")
    }

    static var now: Double { ProcessInfo.processInfo.systemUptime * 1000 }

    private static func average(_ part: String) -> Double { FrameTimes.shared.report.parts.first { $0.name == part }?.average ?? 0 }

    public static var summary: String {
        String(format: "%.0ffps  build %.1f  compile %.1f  submit %.1f ms", fps, build, compile, submit)
    }
}
