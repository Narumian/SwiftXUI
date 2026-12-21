import Foundation

/// Where frames' time goes, part by part, and how often a frame came late. Any thread may record into it.
///
/// Lag is felt in the frames that take too long, not in the average: each part keeps its worst of the last second
/// beside its average, and each loop that draws frames counts the ones that came later than it wants them.
public final class FrameTimes: @unchecked Sendable {
    public static let shared = FrameTimes()

    public struct Part: Equatable, Sendable {
        public var name: String
        /// Milliseconds, over the last second.
        public var average: Double
        public var worst: Double
        /// How many times it was measured in the last second (a part that runs only when something changes runs seldom).
        public var count: Int
        /// What `average` and `worst` count: milliseconds, unless the part was recorded as something else.
        public var unit = "ms"
    }
    public struct Loop: Equatable, Sendable {
        public var name: String
        public var fps: Double
        /// The longest wait between two of its frames in the last second, in milliseconds.
        public var worstGap: Double
        /// Frames that came later than half a frame past their time, over the last ten seconds.
        public var late: Int
        /// The frames per second it wants.
        public var wants: Double
    }
    public struct Report: Equatable, Sendable {
        public var parts: [Part]
        public var loops: [Loop]
        /// Whether a loop has come late in the last ten seconds.
        public var lags: Bool { loops.contains { $0.late > 0 } }
    }

    private struct Sample { var at: Double; var value: Double }
    private struct Line { var wants: Double; var last: Double?; var gaps: [Sample] = []; var late: [Double] = [] }
    private let lock = NSLock()
    private var parts: [String: [Sample]] = [:]
    private var order: [String] = []
    private var units: [String: String] = [:]
    private var lines: [String: Line] = [:]
    private let clock: @Sendable () -> Double

    /// `clock` in seconds; the system's uptime by default.
    public init(clock: @escaping @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime }) { self.clock = clock }

    public static let window = 1.0
    public static let lateWindow = 10.0

    /// Told every value as it is recorded, for whoever keeps more than the last second of them (a tool that sums a run).
    public var heard: (@Sendable (String, Double) -> Void)? {
        get { lock.withLock { listener } }
        set { lock.withLock { listener = newValue } }
    }
    private var listener: (@Sendable (String, Double) -> Void)?

    /// Says how long a part took this time.
    public func record(_ part: String, milliseconds: Double) { record(part, value: milliseconds, unit: nil) }

    /// Says how much of something a part came to this time, counted in `unit` (such as "%").
    public func record(_ part: String, value: Double, unit: String?) {
        let now = clock()
        lock.withLock { listener }?(part, value)
        lock.withLock {
            if let unit { units[part] = unit }
            if parts[part] == nil { order.append(part) }
            parts[part, default: []].append(Sample(at: now, value: value))
            parts[part]!.removeAll { now - $0.at > Self.window }
        }
    }

    /// Runs `work` and records how long it took.
    @discardableResult
    public func measure<T>(_ part: String, _ work: () throws -> T) rethrows -> T {
        let start = clock()
        defer { record(part, milliseconds: (clock() - start) * 1000) }
        return try work()
    }

    /// Runs `work` and records how long it took, waits included.
    @discardableResult
    public func measure<T>(_ part: String, _ work: () async throws -> T) async rethrows -> T {
        let start = clock()
        defer { record(part, milliseconds: (clock() - start) * 1000) }
        return try await work()
    }

    /// Says a loop has finished a frame. `wants` is how many it means to draw a second.
    public func frame(_ loop: String, wants: Double = 60) {
        let now = clock()
        lock.withLock {
            var line = lines[loop] ?? Line(wants: wants)
            if lines[loop] == nil { order.append("\u{0}" + loop) }
            line.wants = wants
            if let last = line.last {
                let gap = now - last
                // A gap of seconds is a loop that was stopped (a hidden window), not a late frame.
                if gap < 1 {
                    line.gaps.append(Sample(at: now, value: gap))
                    if gap > 1.5 / max(1, wants) { line.late.append(now) }
                }
            }
            line.last = now
            line.gaps.removeAll { now - $0.at > Self.window }
            line.late.removeAll { now - $0 > Self.lateWindow }
            lines[loop] = line
        }
    }

    public var report: Report {
        let now = clock()
        return lock.withLock {
            var report = Report(parts: [], loops: [])
            for key in order {
                if key.hasPrefix("\u{0}") {
                    let name = String(key.dropFirst())
                    guard let line = lines[name], let last = line.last, now - last < Self.lateWindow else { continue }
                    let gaps = line.gaps.filter { now - $0.at <= Self.window }
                    let fps = gaps.isEmpty ? 0 : Double(gaps.count) / max(0.001, gaps.reduce(0) { $0 + $1.value })
                    report.loops.append(Loop(name: name, fps: fps, worstGap: (gaps.map(\.value).max() ?? 0) * 1000,
                                             late: line.late.filter { now - $0 <= Self.lateWindow }.count, wants: line.wants))
                } else {
                    let samples = (parts[key] ?? []).filter { now - $0.at <= Self.window }
                    guard !samples.isEmpty else { continue }
                    report.parts.append(Part(name: key, average: samples.reduce(0) { $0 + $1.value } / Double(samples.count),
                                             worst: samples.map(\.value).max() ?? 0, count: samples.count, unit: units[key] ?? "ms"))
                }
            }
            return report
        }
    }

    /// One line for each loop and part, for a readout or an agent.
    public var summary: String {
        let report = report
        let loops = report.loops.map {
            String(format: "%@: %.0f fps of %.0f, worst gap %.1f ms, %d late in %.0f s", $0.name, $0.fps, $0.wants, $0.worstGap, $0.late, Self.lateWindow)
        }
        let parts = report.parts.map {
            String(format: "%@: %.2f %@, worst %.2f %@ (%d×)", $0.name, $0.average, $0.unit, $0.worst, $0.unit, $0.count)
        }
        return (loops + parts).joined(separator: "\n")
    }
}
