package com.steplayer.app.ui.components

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.border
import androidx.compose.foundation.focusGroup
import androidx.compose.foundation.focusable
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusDirection
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.unit.dp
import com.steplayer.app.ui.theme.Dimens
import com.steplayer.app.ui.theme.LocalIsTv
import com.steplayer.app.ui.theme.Palette
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * Visible focus for D-pad navigation: scale + accent gradient border.
 * Place it BEFORE clickable/focusable in the modifier chain.
 */
@Composable
fun Modifier.focusHighlight(
    shape: Shape = RoundedCornerShape(Dimens.CardRadius),
    scale: Float = 1.06f,
    /** false = keep tracking focus but draw nothing (e.g. while a button shows a spinner). */
    enabled: Boolean = true,
    /** Ring colour; pass a contrasting one where the element itself is filled with the accent gradient. */
    brush: Brush = Palette.AccentGradient,
): Modifier {
    var hasFocus by remember { mutableStateOf(false) }
    val focused = hasFocus && enabled
    val s by animateFloatAsState(if (focused) scale else 1f, tween(180), label = "focusScale")
    return this
        .onFocusChanged { hasFocus = it.isFocused || it.hasFocus }
        .graphicsLayer {
            scaleX = s
            scaleY = s
        }
        // Border node only while focused: thousands of list rows don't each carry an idle border.
        .then(if (focused) Modifier.border(2.5.dp, brush, shape) else Modifier)
}

/**
 * Requests focus as soon as the target is attached. A dialog (its own window) or a lazy list item
 * may not be laid out on the first frame, and a plain `requestFocus()` then fails silently: the
 * user's first D-pad press is spent just moving focus into the content, with nothing highlighted.
 */
suspend fun FocusRequester.requestFocusWhenReady(attempts: Int = 20) {
    repeat(attempts) {
        // Not attached yet: returns false (it does not throw), so poll until the target is laid out.
        if (runCatching { requestFocus(FocusDirection.Enter) }.getOrDefault(false)) return
        delay(25)
    }
}

/**
 * TV: makes a non-interactive block (a paragraph, a card) a D-pad focus stop, so a scrolling list
 * can be read to the end with the remote even where there is nothing to click. No-op on touch screens.
 */
@Composable
fun Modifier.tvFocusStop(shape: Shape = RoundedCornerShape(12.dp)): Modifier =
    if (!LocalIsTv.current) this else focusHighlight(shape, 1f).focusable()

/**
 * TV, lazy list of choices with one selected entry (category rail, category / season chips): D-pad into the
 * list lands on the selected entry ([selectedFocus] is attached to it), not on whichever one happens to be
 * geometrically closest. When focus leaves the list after scrolling it, the selected entry is scrolled back
 * into view, so the next entry finds it (an entry that isn't laid out can't take focus). No-op on touch screens.
 */
@Composable
fun Modifier.enterOnSelected(state: LazyListState, selectedIndex: Int, selectedFocus: FocusRequester, leadingItems: Int = 0): Modifier {
    if (!LocalIsTv.current) return this
    val scope = rememberCoroutineScope()
    fun selectedVisible() = state.layoutInfo.visibleItemsInfo.any { it.index == selectedIndex }
    return this
        .focusProperties {
            onEnter = {
                if (selectedIndex >= 0 && selectedVisible()) runCatching { selectedFocus.requestFocus() }
            }
        }
        .onFocusChanged { f ->
            if (!f.hasFocus && selectedIndex >= 0 && !selectedVisible()) {
                scope.launch { state.scrollToItem((selectedIndex - leadingItems).coerceAtLeast(0)) }
            }
        }
        .focusGroup()
}
