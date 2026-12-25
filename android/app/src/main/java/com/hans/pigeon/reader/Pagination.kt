package com.hans.pigeon.reader

import kotlin.math.roundToInt

/** Pages use layout coordinates, never character estimates. Every visual
 * line belongs to exactly one page, including headings and large type. */
internal data class Page(val firstLine: Int, val endLine: Int)
internal fun paginate(lines: Int, height: Int, top: (Int) -> Int): List<Page> = buildList {
    var first = 0
    while (first < lines) {
        val bottom = top(first) + height.coerceAtLeast(1)
        var end = first + 1
        while (end < lines && top(end + 1) <= bottom) end++
        add(Page(first, end))
        first = end
    }
}

internal fun pageIndex(fraction: Float, count: Int): Int =
    if (count < 2 || !fraction.isFinite()) 0 else (fraction.coerceIn(0f, 1f) * (count - 1)).roundToInt()

internal fun pageDepth(index: Int, count: Int): Float? =
    if (count < 2) null else index.coerceIn(0, count - 1).toFloat() / (count - 1)
