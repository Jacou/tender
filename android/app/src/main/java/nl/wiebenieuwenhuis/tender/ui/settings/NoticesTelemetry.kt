package nl.wiebenieuwenhuis.tender.ui.settings

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.outlined.FindInPage
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.launch
import kotlinx.serialization.Serializable
import nl.wiebenieuwenhuis.tender.R
import nl.wiebenieuwenhuis.tender.api.Format
import nl.wiebenieuwenhuis.tender.api.FrigateNotice
import nl.wiebenieuwenhuis.tender.api.L
import nl.wiebenieuwenhuis.tender.api.acknowledgeNotice
import nl.wiebenieuwenhuis.tender.api.analyticsPreview
import nl.wiebenieuwenhuis.tender.api.bool
import nl.wiebenieuwenhuis.tender.api.get
import nl.wiebenieuwenhuis.tender.api.muteNotice
import nl.wiebenieuwenhuis.tender.api.notices
import nl.wiebenieuwenhuis.tender.api.toDate
import nl.wiebenieuwenhuis.tender.api.unhideNotice
import nl.wiebenieuwenhuis.tender.app.AppModel
import nl.wiebenieuwenhuis.tender.app.ServerConnection
import nl.wiebenieuwenhuis.tender.ui.LocalNav
import nl.wiebenieuwenhuis.tender.ui.components.ErrorBanner
import nl.wiebenieuwenhuis.tender.ui.components.LoadingBox
import nl.wiebenieuwenhuis.tender.ui.components.ScreenScaffold
import nl.wiebenieuwenhuis.tender.ui.components.SectionCard
import nl.wiebenieuwenhuis.tender.ui.components.SectionLabel
import nl.wiebenieuwenhuis.tender.ui.components.SmallSpinner
import nl.wiebenieuwenhuis.tender.ui.theme.Palette
import java.util.Calendar

// Frigate 0.19: notices (System › Health) and the opt-in usage report (telemetry).

@Serializable data class TelemetryRoute(val serverId: String)
@Serializable data class TelemetryReportRoute(val serverId: String)

/** Notices Frigate shows as needing attention: known kinds that are not hidden. */
fun ServerConnection.shownNotices(): List<FrigateNotice> =
    if (!isAdmin) emptyList() else (notices ?: emptyList()).filter { it.text != null && !it.isHidden }

// MARK: - Notices

/**
 * Frigate 0.19's notices at the top of System status (admins): each with its severity, what it
 * is about, Frigate's text and when it happened; Acknowledge and Mute, and the hidden ones on request.
 */
@Composable
internal fun NoticesSection(conn: ServerConnection, notices: List<FrigateNotice>) {
    val scope = rememberCoroutineScope()
    /** Acknowledged and muted notices, shown on request. */
    var hiddenNotices by remember { mutableStateOf<List<FrigateNotice>>(emptyList()) }
    var showHidden by remember { mutableStateOf(false) }
    /** "<id>|<action>" while Frigate handles a notice button. */
    var busy by remember { mutableStateOf<String?>(null) }
    var error by remember { mutableStateOf<String?>(null) }

    suspend fun loadHidden() {
        val all = runCatching { conn.client?.notices(hidden = true) }.getOrNull() ?: return
        hiddenNotices = all.filter { it.isHidden }
        if (hiddenNotices.isEmpty()) showHidden = false
    }
    LaunchedEffect(conn) { loadHidden() }

    fun handle(n: FrigateNotice, action: String) {
        val client = conn.client ?: return
        scope.launch {
            busy = "${n.id}|$action"
            error = null
            try {
                when (action) {
                    "ack" -> client.acknowledgeNotice(n.id)
                    "mute" -> client.muteNotice(n.id)
                    else -> client.unhideNotice(n.id)
                }
                // At once, without waiting for Frigate's websocket.
                if (action == "show") {
                    hiddenNotices = hiddenNotices.filter { it.id != n.id }
                    val back = n.copy(acknowledgedAt = null, mutedAt = null)
                    if (conn.notices?.any { it.id == n.id } != true) conn.notices = (conn.notices ?: emptyList()) + back
                } else {
                    conn.notices = conn.notices?.filter { it.id != n.id }
                }
                runCatching { client.notices() }.getOrNull()?.let { conn.notices = it }
                loadHidden()
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (e: Exception) {
                error = e.message ?: e.toString()
            } finally {
                busy = null
            }
        }
    }

    val shown = notices.filter { it.text != null && !it.isHidden }
    val hidden = hiddenNotices.filter { h -> h.text != null && shown.none { it.id == h.id } }
    Row(verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.weight(1f)) {
            SectionLabel(if (shown.isEmpty()) stringResource(R.string.notices_title) else stringResource(R.string.notices_title_count, shown.size))
        }
        if (hidden.isNotEmpty()) {
            TextButton(onClick = { showHidden = !showHidden }, contentPadding = PaddingValues(horizontal = 8.dp), modifier = Modifier.height(30.dp)) {
                Text(if (showHidden) stringResource(R.string.notices_hide_hidden) else stringResource(R.string.notices_hidden_count, hidden.size),
                    maxLines = 1, fontSize = 13.sp)
            }
        }
    }
    error?.let { ErrorBanner(it) }
    SectionCard {
        if (shown.isEmpty()) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Box(Modifier.size(22.dp).background(Palette.status.online, CircleShape), contentAlignment = Alignment.Center) {
                    Icon(Icons.Filled.Check, null, Modifier.size(14.dp), tint = Color.White)
                }
                Text(stringResource(R.string.notices_healthy), style = MaterialTheme.typography.bodyLarge)
            }
        }
        shown.forEachIndexed { i, n ->
            if (i > 0) RowDivider()
            NoticeRow(conn, n, hidden = false, busy = busy, onAction = ::handle)
        }
        if (showHidden) {
            for (n in hidden) {
                RowDivider()
                NoticeRow(conn, n, hidden = true, busy = busy, onAction = ::handle, dim = true)
            }
        }
    }
}

@Composable
private fun NoticeRow(conn: ServerConnection, n: FrigateNotice, hidden: Boolean, busy: String?, onAction: (FrigateNotice, String) -> Unit,
                      dim: Boolean = false) {
    val color = when (n.severity) {
        "error" -> Palette.status.recording
        "warning" -> Palette.status.warning
        else -> MaterialTheme.colorScheme.primary
    }
    Row(Modifier.fillMaxWidth().dimmed(dim).padding(horizontal = 14.dp, vertical = 12.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        Box(Modifier.size(22.dp).background(color, CircleShape), contentAlignment = Alignment.Center) {
            Text(if (n.severity == "info") "i" else "!", color = Color.White, fontSize = 13.sp, fontWeight = FontWeight.Black, maxLines = 1)
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(noticeScope(conn, n), style = MaterialTheme.typography.labelSmall, fontWeight = FontWeight.SemiBold,
                letterSpacing = 0.4.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
            Text(n.text ?: "", style = MaterialTheme.typography.bodyMedium)
            Text(noticeMeta(n), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            Row(Modifier.padding(top = 4.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                if (hidden) {
                    NoticeButton(stringResource(R.string.notices_show_again), n, "show", busy, onAction)
                } else {
                    if (n.acknowledgeable) NoticeButton(stringResource(R.string.notices_acknowledge), n, "ack", busy, onAction)
                    NoticeButton(stringResource(R.string.notices_mute), n, "mute", busy, onAction)
                }
            }
        }
    }
}

@Composable
private fun NoticeButton(title: String, n: FrigateNotice, action: String, busy: String?, onAction: (FrigateNotice, String) -> Unit) {
    val mine = busy == "${n.id}|$action"
    OutlinedButton(onClick = { onAction(n, action) }, enabled = busy == null, contentPadding = PaddingValues(horizontal = 12.dp),
        modifier = Modifier.height(32.dp)) {
        if (mine) { SmallSpinner(size = 14.dp); Spacer(Modifier.width(6.dp)) }
        Text(title, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, softWrap = false)
    }
}

/** The camera for camera notices, else the kind of thing it is about. */
private fun noticeScope(conn: ServerConnection, n: FrigateNotice): String {
    val scope = n.scope
    if (n.category == "camera" && scope != null) return (conn.camera(scope)?.displayName ?: Format.prettyName(scope)).uppercase()
    return L(when (n.category) {
        "detector" -> R.string.notices_scope_detector
        "model" -> R.string.notices_scope_model
        else -> R.string.notices_scope_system
    }).uppercase()
}

private fun noticeMeta(n: FrigateNotice): String {
    fun at(t: Double): String {
        val d = t.toDate()
        val day = Calendar.getInstance().apply { time = d }
        val today = Calendar.getInstance()
        val isToday = day.get(Calendar.YEAR) == today.get(Calendar.YEAR) && day.get(Calendar.DAY_OF_YEAR) == today.get(Calendar.DAY_OF_YEAR)
        return if (isToday) Format.time(d) else Format.dateTime(d)
    }
    n.mutedAt?.let { return L(R.string.notices_muted_at, at(it)) }
    n.acknowledgedAt?.let { return L(R.string.notices_acknowledged_at, at(it)) }
    if (n.count > 1) return L(R.string.notices_last_occurred, at(n.lastSeen), n.count, at(n.firstSeen))
    return L(R.string.notices_occurred, at(n.firstSeen))
}

// MARK: - Telemetry

/** Frigate's opt-in anonymous usage report: once a day, off until switched on. */
@Composable
fun TelemetryScreen(route: TelemetryRoute) {
    val nav = LocalNav.current
    val conn = AppModel.connection(route.serverId)
    val scope = rememberCoroutineScope()
    var on by remember { mutableStateOf<Boolean?>(null) }
    var saving by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(conn) {
        on = runCatching { conn?.client?.rawConfig() }.getOrNull()["telemetry"]["analytics"].bool() ?: false
    }

    fun save(new: Boolean) {
        val c = conn ?: return
        val client = c.client ?: return
        scope.launch {
            saving = true
            error = null
            try {
                // No restart needed: Frigate picks it up through the config/telemetry topic.
                client.setConfig(mapOf("telemetry" to mapOf("analytics" to new)), requiresRestart = false, updateTopic = "config/telemetry")
                on = new
                c.refresh(reloadConfig = true)
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (e: Exception) {
                error = e.message ?: e.toString()
            } finally {
                saving = false
            }
        }
    }

    ScreenScaffold(stringResource(R.string.settings_telemetry), subtitle = conn?.server?.name) { inner ->
        SettingsPage(inner) {
            error?.let { ErrorBanner(it) }
            val value = on
            if (value == null) {
                LoadingBox()
            } else {
                SectionCard {
                    ToggleRow(stringResource(R.string.telemetry_share), value, { save(it) }, pending = saving,
                        subtitle = stringResource(R.string.telemetry_share_detail))
                    RowDivider()
                    SettingsRow(Icons.Outlined.FindInPage, stringResource(R.string.telemetry_preview)) {
                        nav.navigate(TelemetryReportRoute(route.serverId))
                    }
                }
                Footnote(stringResource(R.string.telemetry_footer))
            }
        }
    }
}

/** What the next usage report holds, exactly as Frigate would send it. */
@Composable
fun TelemetryReportScreen(route: TelemetryReportRoute) {
    val conn = AppModel.connection(route.serverId)
    var report by remember { mutableStateOf<String?>(null) }
    var failed by remember { mutableStateOf(false) }
    LaunchedEffect(conn) {
        val text = runCatching { conn?.client?.analyticsPreview() }.getOrNull()
        if (text == null) failed = true else report = text
    }
    ScreenScaffold(stringResource(R.string.telemetry_preview), subtitle = conn?.server?.name) { inner ->
        SettingsPage(inner) {
            val r = report
            when {
                r != null -> SectionCard {
                    SelectionContainer {
                        Text(r, Modifier.fillMaxWidth().padding(12.dp), fontFamily = FontFamily.Monospace, fontSize = 12.sp, lineHeight = 16.sp)
                    }
                }
                failed -> Box(Modifier.fillMaxWidth().heightIn(min = 120.dp), contentAlignment = Alignment.Center) {
                    Text(stringResource(R.string.telemetry_preview_failed), style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                else -> LoadingBox()
            }
        }
    }
}
