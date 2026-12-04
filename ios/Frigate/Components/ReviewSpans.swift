import Foundation

/// Finds the event under a stretch of a timeline quickly. Timelines ask for every bar or row on
/// each frame; going through the whole day's events for each made fast scrolling stall on a busy
/// day (a wide window has hundreds of bars, a busy day hundreds of events).
struct ReviewSpans {
    private let sorted: [ReviewItem]
    private let ends: [Double]
    /// The latest end among the events up to each index, so a search can stop early.
    private let maxEnd: [Double]

    /// `openEnd`: where an event that is still going on ends.
    init(_ reviews: [ReviewItem], openEnd: Double) {
        sorted = reviews.sorted { $0.startTime < $1.startTime }
        ends = sorted.map { $0.endTime ?? openEnd }
        var running = -Double.infinity
        maxEnd = ends.map { running = max(running, $0); return running }
    }

    /// The latest-starting event that overlaps `from..<to`, as the newest-first list used to give.
    func event(from: Double, to: Double) -> ReviewItem? {
        // Events starting before `to`.
        var lo = 0, hi = sorted.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if sorted[mid].startTime < to { lo = mid + 1 } else { hi = mid }
        }
        var i = lo - 1
        while i >= 0, maxEnd[i] > from {
            if ends[i] > from { return sorted[i] }
            i -= 1
        }
        return nil
    }
}
