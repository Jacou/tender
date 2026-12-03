package nl.wiebenieuwenhuis.tender.ui.playback

import nl.wiebenieuwenhuis.tender.api.ReviewItem

/**
 * Finds the event under a stretch of a timeline quickly. Timelines ask for every bar or row on
 * each frame; going through the whole day's events for each made fast scrolling stall on a busy
 * day (a wide window has hundreds of bars, a busy day hundreds of events).
 *
 * [openEnd]: where an event that is still going on ends.
 */
class ReviewSpans(reviews: List<ReviewItem>, openEnd: Double) {
    private val sorted = reviews.sortedBy { it.startTime }
    private val ends = DoubleArray(sorted.size) { sorted[it].endTime ?: openEnd }

    /** The latest end among the events up to each index, so a search can stop early. */
    private val maxEnd = DoubleArray(sorted.size).also { out ->
        var running = Double.NEGATIVE_INFINITY
        for (i in ends.indices) { running = maxOf(running, ends[i]); out[i] = running }
    }

    /** The latest-starting event that overlaps [from, to), as the newest-first list used to give. */
    fun event(from: Double, to: Double): ReviewItem? {
        // Events starting before `to`.
        var lo = 0
        var hi = sorted.size
        while (lo < hi) {
            val mid = (lo + hi) / 2
            if (sorted[mid].startTime < to) lo = mid + 1 else hi = mid
        }
        var i = lo - 1
        while (i >= 0 && maxEnd[i] > from) {
            if (ends[i] > from) return sorted[i]
            i--
        }
        return null
    }
}
