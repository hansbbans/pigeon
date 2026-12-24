package com.hans.pigeon.reader

import android.content.Context
import android.graphics.Canvas
import android.graphics.Typeface
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.StaticLayout
import android.text.TextPaint
import android.text.style.ForegroundColorSpan
import android.text.style.RelativeSizeSpan
import android.text.style.StyleSpan
import android.text.style.TypefaceSpan
import android.text.style.URLSpan
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.view.ViewGroup
import android.widget.ScrollView
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.graphics.withClip
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

internal class PageKeys {
    var turn: ((Int) -> Unit)? = null
}

/** A single line layout drives both scrolling and e-ink pages. Drawing a
 * slice of the original layout keeps line wraps, styles and links intact. */
private class Typeset(
    context: Context,
    story: Story,
    article: ArticleText,
    settings: ReadingSettings,
    width: Int,
    val bodySize: Float,
    ink: Int,
    link: Int,
) {
    val copy = SpannableStringBuilder()
    val layout: StaticLayout

    init {
        val paint = TextPaint(TextPaint.ANTI_ALIAS_FLAG).apply {
            color = ink
            linkColor = link
            textSize = bodySize
            typeface = when (settings.font) {
                "allo" -> Typeface.createFromAsset(context.assets, "Allo-Regular.otf")
                "geist" -> Typeface.createFromAsset(context.assets, "GeistSerif-Regular.ttf")
                "serif" -> Typeface.SERIF
                else -> Typeface.SANS_SERIF
            }
        }
        fun span(item: Any, start: Int = 0, end: Int = copy.length) {
            if (end > start) copy.setSpan(item, start, end, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
        }
        copy.append(story.title.ifBlank { "Untitled" }.trim())
        span(RelativeSizeSpan(1.52f))
        if (settings.font != "geist") span(StyleSpan(Typeface.BOLD))
        copy.append('\n')
        val credit = copy.length
        copy.append(listOfNotNull(story.author?.takeIf { it.isNotBlank() && it != story.source },
            story.dateLabel(), story.readingTime(settings), if (story.isPaywalled) "Preview" else null)
            .joinToString("  ·  "))
        span(RelativeSizeSpan(.74f), credit)
        span(TypefaceSpan("sans-serif"), credit)
        span(ForegroundColorSpan(ink), credit)
        copy.append("\n\n")
        val start = copy.length
        copy.append(article.text)
        for (run in article.styles) {
            val style: Any = when (run.style) {
                Style.HEADING -> RelativeSizeSpan(1.26f)
                Style.BOLD -> StyleSpan(Typeface.BOLD)
                Style.ITALIC -> StyleSpan(Typeface.ITALIC)
                Style.CODE -> TypefaceSpan("monospace")
                Style.LINK -> URLSpan(checkNotNull(run.url))
            }
            span(style, start + run.first, start + run.end)
        }
        val metrics = paint.fontMetrics
        val leading = (bodySize * settings.lineHeight - (metrics.descent - metrics.ascent)).coerceAtLeast(0f)
        layout = StaticLayout.Builder.obtain(copy, 0, copy.length, paint, width)
            .setLineSpacing(leading, 1f)
            .setUseLineSpacingFromFallbacks(true)
            .build()
    }

    fun urlAt(x: Float, y: Int): String? {
        if (y !in 0 until layout.height) return null
        val line = layout.getLineForVertical(y)
        if (x !in layout.getLineLeft(line)..layout.getLineRight(line)) return null
        val offset = layout.getOffsetForHorizontal(line, x)
        return copy.getSpans(offset, offset, URLSpan::class.java).firstOrNull()?.url
    }
}

private class Paper(context: Context) : View(context) {
    private var article: Typeset? = null
    private var page: Page? = null
    private var offset = 0
    private var bottom = 0
    var onLink: (String) -> Unit = {}
    var onTurn: ((Int) -> Unit)? = null
    private val slop = ViewConfiguration.get(context).scaledTouchSlop
    private var downX = 0f
    private var downY = 0f

    fun display(text: Typeset, part: Page?) {
        if (article === text && page == part) return
        article = text
        page = part
        offset = part?.let { text.layout.getLineTop(it.firstLine) } ?: 0
        bottom = part?.let { text.layout.getLineTop(it.endLine) } ?: text.layout.height
        contentDescription = if (part == null) text.copy.toString() else text.copy.subSequence(
            text.layout.getLineStart(part.firstLine), text.layout.getLineEnd(part.endLine - 1),
        ).toString()
        invalidate()
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        // A ScrollView measures its child with an unbounded height. Report the
        // full text height there and respect the fixed viewport for a page.
        setMeasuredDimension(
            resolveSize(article?.layout?.width ?: 0, widthMeasureSpec),
            resolveSize(bottom - offset, heightMeasureSpec),
        )
    }

    override fun onDraw(canvas: Canvas) {
        val text = article ?: return
        canvas.withClip(0, 0, width, bottom - offset) {
            translate(0f, -offset.toFloat())
            text.layout.draw(this)
        }
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> { downX = event.x; downY = event.y }
            MotionEvent.ACTION_UP -> {
                val dx = event.x - downX
                val dy = event.y - downY
                if (abs(dx) > slop * 4 && abs(dx) > abs(dy)) {
                    onTurn?.invoke(if (dx < 0) 1 else -1)
                } else if (abs(dx) <= slop && abs(dy) <= slop) {
                    performClick()
                    val url = article?.urlAt(event.x, event.y.toInt() + offset)
                    when {
                        url != null -> onLink(url)
                        event.x < width * .28f -> onTurn?.invoke(-1)
                        event.x > width * .72f -> onTurn?.invoke(1)
                    }
                }
            }
        }
        return true
    }

    override fun performClick(): Boolean {
        super.performClick()
        return true
    }
}

private class ContinuousPaper(context: Context) : ScrollView(context) {
    private val paper = Paper(context)
    private var typeset: Typeset? = null
    private var restore: Float? = null
    private var touched = false
    var onMove: (Float) -> Unit = {}

    init { addView(paper, ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 1)) }

    fun display(text: Typeset, fraction: Float, link: (String) -> Unit) {
        paper.onLink = link
        if (typeset === text) return
        typeset = text
        touched = false
        restore = fraction
        paper.display(text, null)
        paper.layoutParams = paper.layoutParams.apply { height = text.layout.height }
    }

    override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
        super.onLayout(changed, l, t, r, b)
        restore?.let { scrollTo(0, ((paper.height - height).coerceAtLeast(0) * it).roundToInt()) }
        restore = null
    }

    override fun dispatchTouchEvent(ev: MotionEvent): Boolean {
        if (ev.actionMasked == MotionEvent.ACTION_MOVE) touched = true
        return super.dispatchTouchEvent(ev)
    }

    override fun onScrollChanged(l: Int, t: Int, oldl: Int, oldt: Int) {
        super.onScrollChanged(l, t, oldl, oldt)
        val range = paper.height - height
        if (touched && restore == null && range > 0) onMove(t.toFloat() / range)
    }
}

@Composable
internal fun ReadingSurface(
    open: OpenStory,
    settings: ReadingSettings,
    eInk: Boolean,
    keys: PageKeys,
    onLink: (String) -> Unit,
    onFirstLayout: (String, Boolean) -> Unit,
    onMove: (Float, Boolean) -> Unit,
    modifier: Modifier,
) {
    val context = LocalContext.current
    val density = LocalDensity.current
    val colors = LocalInk.current
    val article = open.article ?: return
    BoxWithConstraints(modifier) {
        val cap = minOf(maxWidth, settings.width.dp)
        val margin = minOf(settings.margins.dp, cap / 5)
        val width = with(density) { (cap - margin * 2).roundToPx().coerceAtLeast(1) }
        val size = with(density) { settings.fontSize.sp.toPx() }
        val height = with(density) { (maxHeight - 24.dp - if (eInk) PageControlsHeight else 0.dp).roundToPx() }
        if (height < 1) return@BoxWithConstraints
        val document by produceState<Typeset?>(null, article, settings, width, size, colors) {
            value = withContext(Dispatchers.Default) {
                Typeset(context, open.story, article, settings, width, size, colors.body.toArgb(), colors.link.toArgb())
            }
        }
        val text = document ?: return@BoxWithConstraints
        LaunchedEffect(open.story.id) { onFirstLayout(open.story.id, text.layout.height <= height) }
        val inset = (maxWidth - cap) / 2 + margin
        // AndroidView does not clip its native descendants to the Compose
        // viewport. A long ScrollView child must stay inside the page.
        val area = Modifier.fillMaxWidth().padding(horizontal = inset, vertical = 12.dp).clipToBounds()
        if (eInk) {
            val pages = remember(text, height) { paginate(text.layout.lineCount, height, text.layout::getLineTop) }
            // Key events can arrive faster than frames on an e-ink panel.
            // Read and advance the cursor in the event, not at the next redraw.
            var index by remember(pages) { mutableIntStateOf(pageIndex(open.fraction, pages.size)) }
            val turn by rememberUpdatedState<(Int) -> Unit> { direction ->
                val next = index + direction
                if (next in pages.indices) {
                    index = next
                    pageDepth(next, pages.size)?.let { onMove(it, true) }
                }
            }
            DisposableEffect(keys) {
                keys.turn = { turn(it) }
                onDispose { keys.turn = null }
            }
            Column(Modifier.fillMaxSize()) {
                AndroidView(
                    factory = { Paper(it) },
                    modifier = area.weight(1f).testTag("Reading surface"),
                    update = {
                        it.onLink = onLink
                        it.onTurn = turn
                        it.display(text, pages[index])
                    },
                )
                PageControls(index, pages.size, turn)
            }
        } else {
            AndroidView(
                factory = { ContinuousPaper(it) },
                modifier = area.fillMaxSize().testTag("Reading surface"),
                update = {
                    it.onMove = { value -> onMove(value, false) }
                    it.display(text, open.fraction, onLink)
                },
            )
        }
    }
}
