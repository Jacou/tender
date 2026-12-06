package nl.wiebenieuwenhuis.tender.push

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.withTimeoutOrNull
import nl.wiebenieuwenhuis.tender.R
import nl.wiebenieuwenhuis.tender.api.Format
import nl.wiebenieuwenhuis.tender.api.FrigateClient
import nl.wiebenieuwenhuis.tender.api.FrigateException
import nl.wiebenieuwenhuis.tender.api.FrigateJson
import nl.wiebenieuwenhuis.tender.api.Http
import nl.wiebenieuwenhuis.tender.api.L
import nl.wiebenieuwenhuis.tender.api.dbl
import nl.wiebenieuwenhuis.tender.api.get
import nl.wiebenieuwenhuis.tender.api.jsonOf
import nl.wiebenieuwenhuis.tender.api.str
import nl.wiebenieuwenhuis.tender.app.AppModel
import nl.wiebenieuwenhuis.tender.app.ServerConfig
import nl.wiebenieuwenhuis.tender.app.ServerConnection
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import java.io.IOException

/**
 * "Pause for …" on a camera's notification: Frigate's own pause for that camera, the command its
 * camera menu sends (`<camera>/notifications/suspend`). Done in the background, without opening the
 * app: it signs in to the server as when connecting, sends the command over Frigate's websocket and
 * waits for Frigate's answer, then tells how it went in a quiet notification. Frigate takes the
 * command only from admins, so only their notifications offer it ([PushSubscription.canPause]).
 * As the iOS app's `NotificationPause`.
 */
class NotificationPause : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val serverId = intent.getStringExtra(EXTRA_SERVER) ?: return
        val camera = intent.getStringExtra(EXTRA_CAMERA) ?: return
        val minutes = intent.getIntExtra(EXTRA_MINUTES, 0).takeIf { it > 0 } ?: return
        val app = context.applicationContext
        val pending = goAsync()
        CoroutineScope(Dispatchers.IO).launch {
            try {
                perform(app, serverId, camera, minutes)
            } finally {
                pending.finish()
            }
        }
    }

    private class Failure(message: String) : IOException(message)

    companion object {
        /** How long the actions pause, as on iOS: Android shows at most three actions. */
        val MINUTES = listOf(30, 60, 480)
        private const val EXTRA_SERVER = "server"
        private const val EXTRA_CAMERA = "camera"
        private const val EXTRA_MINUTES = "minutes"

        /** The actions for a camera's notification. */
        fun actions(context: Context, serverId: String, camera: String): List<NotificationCompat.Action> = MINUTES.map { minutes ->
            val intent = Intent(context, NotificationPause::class.java)
                .putExtra(EXTRA_SERVER, serverId).putExtra(EXTRA_CAMERA, camera).putExtra(EXTRA_MINUTES, minutes)
            val code = "pause:$serverId/$camera/$minutes".hashCode()
            val pending = PendingIntent.getBroadcast(context, code, intent, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
            val title = when (minutes) {
                30 -> R.string.push_pause_30_minutes
                60 -> R.string.push_pause_1_hour
                else -> R.string.push_pause_8_hours
            }
            NotificationCompat.Action.Builder(R.drawable.ic_notification, context.getString(title), pending).build()
        }

        private suspend fun perform(context: Context, serverId: String, camera: String, minutes: Int) {
            val subs = PushStore.load()
            val sub = subs.firstOrNull { it.serverId == serverId }
            val text = try {
                // Within the ten seconds a receiver may take.
                val until = withTimeout(9_000) { send(serverId, camera, minutes) }
                L(R.string.push_paused_until, Format.time(until))
            } catch (e: Exception) {
                L(R.string.push_pause_failed, e.message ?: e.javaClass.simpleName)
            }
            val group = "$serverId/$camera"
            val notification = NotificationCompat.Builder(context, PushService.CHANNEL)
                .setSmallIcon(R.drawable.ic_notification)
                .setContentTitle(sub?.cameraNames?.get(camera) ?: Format.prettyName(camera))
                .setContentText(text)
                .setSubText(sub?.serverName?.takeIf { subs.size > 1 })
                .setGroup(group)
                .setSilent(true)
                .setAutoCancel(true)
                .build()
            PushService.createChannel(context)
            try {
                // One per camera: pausing again replaces it.
                NotificationManagerCompat.from(context).notify("pause:$group", 1, notification)
            } catch (e: SecurityException) {
                // Notifications not allowed.
            }
        }

        /** Through the first of the server's addresses that works. Returns until when Frigate pauses (seconds since 1970). */
        private suspend fun send(serverId: String, camera: String, minutes: Int): Double {
            val server = AppModel.servers.firstOrNull { it.id == serverId } ?: throw Failure(L(R.string.push_pause_no_server))
            val urls = listOfNotNull(
                ServerConfig.normalizedUrl(server.url),
                server.remoteUrl?.takeIf { it.isNotBlank() }?.let { ServerConfig.normalizedUrl(it) },
            )
            var last: Exception = FrigateException.InvalidUrl()
            for (url in urls) {
                try {
                    return send(url, server, camera, minutes)
                } catch (e: Exception) {
                    last = e
                }
            }
            throw last
        }

        private suspend fun send(url: String, server: ServerConfig, camera: String, minutes: Int): Double {
            val client = FrigateClient.of(url) ?: throw FrigateException.InvalidUrl()
            ServerConnection.authenticate(client, server, server.password)
            val sent = System.currentTimeMillis() / 1000.0
            val answer = CompletableDeferred<Double>()
            val listener = object : WebSocketListener() {
                override fun onOpen(webSocket: WebSocket, response: Response) {
                    webSocket.send(jsonOf(mapOf("topic" to "$camera/notifications/suspend", "payload" to minutes.toString(), "retain" to false)).toString())
                }

                // Frigate answers with the camera's new pause time. Without that answer (a viewer, or
                // the camera's notifications are off in Frigate) nothing was paused.
                override fun onMessage(webSocket: WebSocket, text: String) {
                    val message = runCatching { FrigateJson.parseToJsonElement(text) }.getOrNull() ?: return
                    if (message["topic"].str() != "$camera/notifications/suspended") return
                    val until = message["payload"].str()?.toDoubleOrNull() ?: message["payload"].dbl() ?: return
                    if (until > sent) answer.complete(until)
                }

                override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                    answer.completeExceptionally(t)
                }
            }
            val socket = Http.client.newWebSocket(Request.Builder().url(client.socketUrl("ws")).build(), listener)
            try {
                return withTimeoutOrNull(6_000) { answer.await() } ?: throw Failure(L(R.string.push_pause_no_answer))
            } finally {
                socket.close(1000, null)
            }
        }
    }
}
