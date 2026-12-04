package nl.wiebenieuwenhuis.tender.ui.playback

import androidx.compose.foundation.focusable
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isAltPressed
import androidx.compose.ui.input.key.isCtrlPressed
import androidx.compose.ui.input.key.isMetaPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onKeyEvent
import androidx.compose.ui.input.key.type

/**
 * Playback with a keyboard, as in Frigate's player: left and right go back and forward 10 seconds,
 * down and up 1 second, and Space plays and pauses. Goes on the screen's root, which takes focus
 * when the screen opens ([rememberKeyFocus]). The keys reach it after the focused element, so a
 * text field keeps its own. Esc is Back (MainActivity), which leaves full screen or closes the
 * screen.
 */
fun Modifier.playbackKeys(focus: FocusRequester, onSeek: (Double) -> Unit, onTogglePlay: () -> Unit): Modifier =
    onKeyEvent { e ->
        if (e.type != KeyEventType.KeyDown || e.isCtrlPressed || e.isMetaPressed || e.isAltPressed) return@onKeyEvent false
        when (e.key) {
            Key.DirectionLeft -> { onSeek(-10.0); true }
            Key.DirectionRight -> { onSeek(10.0); true }
            Key.DirectionDown -> { onSeek(-1.0); true }
            Key.DirectionUp -> { onSeek(1.0); true }
            // Held down: once, not on and off.
            Key.Spacebar -> { if (e.nativeKeyEvent.repeatCount == 0) onTogglePlay(); true }
            else -> false
        }
    }.focusRequester(focus).focusable()

/** Focus for [playbackKeys], taken when the screen opens. */
@Composable
fun rememberKeyFocus(): FocusRequester {
    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) { runCatching { focus.requestFocus() } }
    return focus
}
