package com.hans.pigeon.reader

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Fill
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp

// All glyphs share a 24-unit grid and use the reader's ink rather than a
// platform emoji font, so the e-ink palette also applies to the icons.
internal enum class SidebarGlyph(val path: String, val filled: Boolean = false) {
    PICKS("M14 4 Q15 12 23 13 Q15 14 14 23 Q13 14 5 13 Q13 12 14 4 Z " +
        "M6 1 Q6.5 5.5 11 6 Q6.5 6.5 6 11 Q5.5 6.5 1 6 Q5.5 5.5 6 1Z", true),
    UNREAD("M12 3 A9 9 0 1 1 12 21 A9 9 0 1 1 12 3Z"),
    STAR("M12 2 L15 9 H22 L16.5 13.5 L18.5 21 L12 16.5 L5.5 21 L7.5 13.5 L2 9 H9Z"),
    BOOKMARK("M6 21 V4 Q6 2.5 7.5 2.5 H16.5 Q18 2.5 18 4 V21 L12 16Z"),
    CALENDAR("M5 4 H19 Q21 4 21 6 V19 Q21 21 19 21 H5 Q3 21 3 19 V6 Q3 4 5 4Z " +
        "M7 2 V6 M17 2 V6 M3 9 H21 M7 13 H8 M12 13 H13 M17 13 H17.1 M7 17 H8 M12 17 H13"),
    WEEK("M10 20 H5 Q3 20 3 18 V6 Q3 4 5 4 H18 Q20 4 20 6 V10 M7 2 V6 M16 2 V6 M3 9 H20 " +
        "M7 13 H8 M7 16 H8 M17 12 A5 5 0 1 1 17 22 A5 5 0 1 1 17 12 M17 14.5 V17 H15"),
    NEWSPAPER("M4 21 H19 Q22 21 22 18 V4 Q22 2.5 20.5 2.5 H7.5 Q6 2.5 6 4 V19 A2 2 0 0 1 2 19 V10 H6 " +
        "M9 7 H19 M9 10 H19 M9 13.5 H12.5 V17 H9Z M15.5 13.5 H19 M15.5 17 H19"),
    LINKS("M10 8 L14 4 A4.5 4.5 0 0 1 20 10 L16 14 A4.5 4.5 0 0 1 10 14 " +
        "M14 16 L10 20 A4.5 4.5 0 0 1 4 14 L8 10 A4.5 4.5 0 0 1 14 10"),
    STORIES("M12 2 A10 10 0 1 1 12 22 A10 10 0 1 1 12 2Z M8.8 17 V7 H15.2 V17 L12 14Z"),
    GRID("M3 3 H10 V10 H3Z M14 3 H21 V10 H14Z M3 14 H10 V21 H3Z M14 14 H21 V21 H14Z"),
    SEARCH("M10.5 3 A7.5 7.5 0 1 1 10.5 18 A7.5 7.5 0 1 1 10.5 3Z M16 16 L22 22"),
    SETTINGS("M2 7 H6 M11 7 H22 M8.5 4.5 A2.5 2.5 0 1 1 8.5 9.5 A2.5 2.5 0 1 1 8.5 4.5Z " +
        "M2 17 H13 M18 17 H22 M15.5 14.5 A2.5 2.5 0 1 1 15.5 19.5 A2.5 2.5 0 1 1 15.5 14.5Z"),
    SIDEBAR("M5 4 H19 Q22 4 22 7 V17 Q22 20 19 20 H5 Q2 20 2 17 V7 Q2 4 5 4Z M9 4 V20 M5 8 H6 M5 11 H6 M5 14 H6"),
    DOWN("M5 8 H19 L12 18Z", true),
    RIGHT("M8 5 V19 L18 12Z", true),
}

@Composable
internal fun SidebarIcon(icon: SidebarGlyph, color: Color, side: Dp = 22.dp) {
    val path = remember(icon) { PathParser().parsePathString(icon.path).toPath() }
    Canvas(Modifier.size(side)) {
        scale(size.width / 24f, pivot = Offset.Zero) {
            drawPath(path, color, style = if (icon.filled) Fill
                else Stroke(width = 1.9f, cap = StrokeCap.Round, join = StrokeJoin.Round))
        }
    }
}
