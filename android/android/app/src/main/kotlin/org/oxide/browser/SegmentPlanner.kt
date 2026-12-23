package org.oxide.browser

/**
 * Splits a download into byte ranges. Pure Kotlin, so the native checks can run it on the JVM.
 * Ranges are inclusive (start, end). An unknown size gives one range (0, -1), meaning "to the end".
 */
object SegmentPlanner {
    const val MAX_SEGMENTS = 4
    const val MIN_SEGMENT = 8L * 1024 * 1024

    fun plan(total: Long, ranges: Boolean, parallel: Boolean): List<Pair<Long, Long>> {
        if (total <= 0) return listOf(Pair(0L, -1L))
        if (!ranges || !parallel) return listOf(Pair(0L, total - 1))
        val count = minOf(MAX_SEGMENTS.toLong(), maxOf(1L, total / MIN_SEGMENT)).toInt()
        val size = total / count
        return (0 until count).map { i ->
            val start = i * size
            val end = if (i == count - 1) total - 1 else start + size - 1
            Pair(start, end)
        }
    }
}
