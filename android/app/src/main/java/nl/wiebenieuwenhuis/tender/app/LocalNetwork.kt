package nl.wiebenieuwenhuis.tender.app

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import nl.wiebenieuwenhuis.tender.MainActivity
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import java.net.Inet6Address
import java.net.InetAddress

/**
 * Android 17 blocks connections to addresses on the local network (a server at home, or a name
 * the home DNS points at one) for apps without ACCESS_LOCAL_NETWORK: they time out. The app asks
 * for it where a local server makes the reason clear: adding one, scanning the network, or once
 * when a saved one fails to connect. After a refusal Live says so, with a way to the settings.
 */
object LocalNetwork {
    private const val PERMISSION = Manifest.permission.ACCESS_LOCAL_NETWORK
    private const val ASKED = "localNetworkAsked"

    /** Whether the app may reach the local network (always below Android 17). */
    var granted by mutableStateOf(true)
        private set

    private var asking = false

    fun update(context: Context) {
        granted = Build.VERSION.SDK_INT < 37 || context.checkSelfPermission(PERMISSION) == PackageManager.PERMISSION_GRANTED
        // Allowed now: if it is taken away later (in Settings, or by an update), ask once more.
        if (granted && Prefs.bool(ASKED, false)) Prefs.setBool(ASKED, false)
    }

    /**
     * Asks for the permission now, for something the user just did with a local server (adding
     * it, scanning the network). Android shows nothing after two refusals; the result is then false.
     */
    suspend fun request(): Boolean {
        val activity = MainActivity.current
        if (activity != null) update(activity)
        if (granted) return true
        if (activity == null || asking) return false
        asking = true
        try {
            // Counts as asked only once the dialog is really launched, with the activity in front.
            val ok = activity.requestPermission(PERMISSION) { Prefs.setBool(ASKED, true) }
            update(activity)
            if (ok) AppModel.refreshAll(reloadConfig = true)
            return ok
        } finally {
            asking = false
        }
    }

    /**
     * A saved server could not connect: asks once when one of its addresses is on the local
     * network or the connection timed out, as after updating to Android 17. Later refusals show
     * in Live instead; asked again only after the permission was allowed and taken away.
     */
    suspend fun askAfterFailure(urls: List<String>, timedOut: Boolean = false) {
        if (granted || asking || Prefs.bool(ASKED, false)) return
        if (!timedOut && urls.none { mayBeLocal(it) }) return
        request()
    }

    /**
     * Whether a failed connection looks like Android 17's block: the connection times out, or
     * is refused or not permitted, rather than the server answering with an error.
     */
    fun looksBlocked(error: Throwable?): Boolean = generateSequence(error) { it.cause }.take(8).any { t ->
        t is java.net.SocketTimeoutException || t is java.net.ConnectException || t is java.net.NoRouteToHostException ||
            t is java.io.InterruptedIOException ||
            (t is java.net.SocketException && (t.message ?: "").contains("not permitted", ignoreCase = true))
    }

    /** Whether the server at this address (a URL or a bare host) is, or may resolve to, a local address. */
    suspend fun mayBeLocal(address: String): Boolean {
        val host = (address.toHttpUrlOrNull() ?: "http://$address".toHttpUrlOrNull())?.host?.lowercase() ?: return false
        if (!host.contains('.') && !host.contains(':')) return true
        if (localSuffixes.any { host.endsWith(it) }) return true
        // A name the home DNS points at a local address (split DNS) looks public; resolve it.
        val addresses = withContext(Dispatchers.IO) {
            withTimeoutOrNull(2000) { runCatching { InetAddress.getAllByName(host).toList() }.getOrNull() }
        } ?: return false
        return addresses.any { isLocal(it) }
    }

    private val localSuffixes = listOf(".local", ".lan", ".home", ".internal", ".home.arpa", ".localdomain")

    /** Private IPv4 ranges, link-local, and IPv6 unique local addresses (fc00::/7). */
    private fun isLocal(a: InetAddress): Boolean =
        a.isSiteLocalAddress || a.isLinkLocalAddress ||
            (a is Inet6Address && (a.address[0].toInt() and 0xfe) == 0xfc)

    /** The app's page in the system settings, where the permission can be switched on. */
    fun openSettings(context: Context) {
        context.startActivity(
            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", context.packageName, null))
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        )
    }
}
