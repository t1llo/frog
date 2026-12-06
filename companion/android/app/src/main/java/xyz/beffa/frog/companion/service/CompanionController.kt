package xyz.beffa.frog.companion.service

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Build
import android.provider.Settings
import android.util.Log
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.selects.select
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withTimeoutOrNull
import xyz.beffa.frog.companion.clipboard.IncomingClips
import xyz.beffa.frog.companion.clipboard.OutgoingItem
import xyz.beffa.frog.companion.clipboard.fingerprint
import xyz.beffa.frog.companion.data.CompanionStore
import xyz.beffa.frog.companion.data.DeliveryState
import xyz.beffa.frog.companion.data.Direction
import xyz.beffa.frog.companion.data.HistoryItem
import xyz.beffa.frog.companion.data.HistoryStore
import xyz.beffa.frog.companion.data.PairedMac
import xyz.beffa.frog.companion.protocol.ClipKind
import xyz.beffa.frog.companion.protocol.Limits
import xyz.beffa.frog.companion.protocol.Message
import xyz.beffa.frog.companion.protocol.PairingCode
import xyz.beffa.frog.companion.transport.BlePipe
import xyz.beffa.frog.companion.transport.BleScanner
import xyz.beffa.frog.companion.transport.BytePipe
import xyz.beffa.frog.companion.transport.NsdFinder
import xyz.beffa.frog.companion.transport.Session
import xyz.beffa.frog.companion.transport.TcpPipe
import xyz.beffa.frog.companion.transport.Transport
import java.util.UUID

enum class Link { OFFLINE, SEARCHING, WIFI, BLUETOOTH, PAUSED }

data class MacSummary(val id: UUID, val name: String)

data class CompanionStatus(
    val paired: Boolean,
    val macName: String?,
    val link: Link,
    val macId: UUID? = null,
    val macs: List<MacSummary> = emptyList(),
)

/**
 * Pure reconnect backoff policy so being away from your Mac stays completely quiet:
 * - Only the first explicit attempt shows SEARCHING; silent background checks never flicker the UI/notification.
 * - Backs off quickly up to 5–10 minutes and stops BLE polling off Wi-Fi until you return or tap Retry.
 */
object ReconnectPolicy {
    fun showSearching(consecutiveFailures: Int): Boolean = consecutiveFailures == 0

    fun shouldScanBle(consecutiveFailures: Int, onWifi: Boolean): Boolean =
        consecutiveFailures == 0 || (onWifi && consecutiveFailures <= 2) || (!onWifi && consecutiveFailures == 1)

    fun backoffMs(consecutiveFailures: Int, onWifi: Boolean): Long {
        val step = consecutiveFailures.coerceAtLeast(1)
        return if (onWifi) {
            when (step) {
                1 -> 15_000L
                2 -> 45_000L
                3 -> 120_000L
                else -> 300_000L
            }
        } else {
            when (step) {
                1 -> 45_000L
                2 -> 180_000L
                else -> 600_000L
            }
        }
    }
}

sealed interface SendResult {
    data object Sending : SendResult
    data object Queued : SendResult
    data object WaitingForWifi : SendResult
    data object AlreadyOnMac : SendResult
    data object TooLarge : SendResult
    data object NotPaired : SendResult
    data object Empty : SendResult
}

/**
 * Owns the link to whichever paired Mac is in reach: supports pairing multiple Macs (e.g. a MacBook
 * and a Mac Mini), switching manually between them, quiet away-from-Mac standby (no reconnect spam),
 * and automatic reconnection when you return to Wi-Fi or Bluetooth range.
 */
class CompanionController(context: Context) : Session.Handler {
    private val app = context.applicationContext
    val store = CompanionStore(app)
    val history = HistoryStore(app)
    private val incoming = IncomingClips(app)
    private val notifications = Notifications(app)
    private val nsd = NsdFinder(app)
    private val ble = BleScanner(app)

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val _status = MutableStateFlow(snapshotStatus(Link.OFFLINE))
    val status: StateFlow<CompanionStatus> = _status.asStateFlow()

    private var loopJob: Job? = null
    private val kick = Channel<Boolean>(Channel.CONFLATED) // true = explicit active wake, false = quiet wake
    private var networkCallback: ConnectivityManager.NetworkCallback? = null

    @Volatile
    private var paused = false

    @Volatile
    private var session: Session? = null

    @Volatile
    private var preferOnlyMacId: UUID? = null

    @Volatile
    private var preferOnlyUntilMs: Long = 0L

    private class Pending(val id: String, val item: OutgoingItem, var sentOn: Session? = null)

    private val outboxLock = Mutex()
    private val outbox = ArrayList<Pending>()
    private val flushLock = Mutex()

    private val receivedLock = Any()
    private val receivedIdsByMac = HashMap<UUID, ArrayDeque<String>>()

    @Volatile
    private var lastReceivedFingerprint: String? = null

    @Volatile
    private var lastSentFingerprint: String? = null

    private fun snapshotStatus(link: Link, activeOverride: PairedMac? = null): CompanionStatus {
        val macs = store.pairedMacs()
        val active = activeOverride ?: store.activeMac()
        return CompanionStatus(
            paired = macs.isNotEmpty(),
            macName = active?.name,
            link = if (macs.isEmpty()) Link.OFFLINE else link,
            macId = active?.id,
            macs = macs.map { MacSummary(it.id, it.name) },
        )
    }

    private fun receivedQueue(macId: UUID): ArrayDeque<String> = synchronized(receivedLock) {
        receivedIdsByMac.getOrPut(macId) { ArrayDeque(store.receivedIds(macId)) }
    }

    // region lifecycle

    @Synchronized
    fun start(explicit: Boolean = false) {
        if (paused && !explicit) return
        if (explicit) paused = false
        if (loopJob?.isActive == true) {
            if (explicit) kick.trySend(true)
            return
        }
        if (store.pairedMacs().isEmpty()) return
        registerNetworkCallback()
        loopJob = scope.launch { connectionLoop() }
    }

    /** User-triggered immediate reconnect (unpauses and runs an active search right away). */
    @Synchronized
    fun reconnectNow() {
        paused = false
        if (store.pairedMacs().isEmpty()) return
        if (loopJob?.isActive == true) {
            kick.trySend(true)
        } else {
            registerNetworkCallback()
            loopJob = scope.launch { connectionLoop() }
        }
    }

    /** Pauses all background reconnects until the user taps Resume or Retry. */
    @Synchronized
    fun setPaused(pause: Boolean) {
        paused = pause
        if (pause) {
            loopJob?.cancel()
            loopJob = null
            session?.close()
            unregisterNetworkCallback()
            _status.value = snapshotStatus(Link.PAUSED)
        } else {
            reconnectNow()
        }
    }

    @Synchronized
    fun stop() {
        loopJob?.cancel()
        loopJob = null
        session?.close()
        unregisterNetworkCallback()
        _status.value = snapshotStatus(if (paused) Link.PAUSED else Link.OFFLINE)
    }

    /** Adds or updates a paired Mac (keeping any other paired Macs) and connects to it now. */
    fun pair(code: PairingCode) {
        paused = false
        stop()
        store.savePairing(code)
        synchronized(receivedLock) { receivedIdsByMac.remove(code.macId) }
        preferOnlyMacId = code.macId
        preferOnlyUntilMs = System.currentTimeMillis() + MANUAL_PREFER_MS
        _status.value = snapshotStatus(Link.SEARCHING)
        start(explicit = true)
    }

    /** Switches the preferred Mac and reconnects to it. */
    fun selectMac(id: UUID) {
        if (!store.setActiveMac(id)) return
        paused = false
        preferOnlyMacId = id
        preferOnlyUntilMs = System.currentTimeMillis() + MANUAL_PREFER_MS
        val current = session
        if (current != null && current.connectedMacId == id && current.isOpen) {
            _status.value = snapshotStatus(
                if (current.transport == Transport.WIFI) Link.WIFI else Link.BLUETOOTH,
            )
            return
        }
        stop()
        _status.value = snapshotStatus(Link.SEARCHING)
        start(explicit = true)
    }

    /** Tells [macId] (or the active Mac, if connected) and forgets just that Mac. */
    suspend fun unpair(macId: UUID? = null) {
        val targetId = macId ?: store.activeMac()?.id ?: return
        val current = session
        if (current != null && current.connectedMacId == targetId) {
            runCatching { withTimeoutOrNull(2_000) { current.send(Message.Unpair) } }
        }
        forget(targetId)
    }

    private fun forget(macId: UUID) {
        val wasConnected = session?.connectedMacId == macId
        val wasActive = store.activeMac()?.id == macId
        if (wasConnected) session?.close()
        store.forgetPairing(macId)
        synchronized(receivedLock) { receivedIdsByMac.remove(macId) }
        if (preferOnlyMacId == macId) preferOnlyMacId = null

        val remaining = store.pairedMacs()
        if (remaining.isEmpty()) {
            paused = false
            stop()
            scope.launch { outboxLock.withLock { outbox.clear() } }
            history.clear()
            _status.value = CompanionStatus(false, null, Link.OFFLINE)
            CompanionService.stop(app)
        } else {
            if (wasConnected || wasActive) {
                stop()
                if (!paused) {
                    _status.value = snapshotStatus(Link.SEARCHING)
                    start(explicit = true)
                }
            } else {
                _status.value = snapshotStatus(_status.value.link)
            }
        }
    }

    // endregion

    // region sending

    /** [automatic] sends (from the keyboard) also skip a repeat of the last clip sent. */
    suspend fun send(item: OutgoingItem, automatic: Boolean = false): SendResult {
        if (store.pairedMacs().isEmpty()) return SendResult.NotPaired
        if (item.body.isEmpty()) return SendResult.Empty
        if (item.fingerprint == lastReceivedFingerprint || (automatic && item.fingerprint == lastSentFingerprint)) return SendResult.AlreadyOnMac
        if (item.body.size > Limits.MAX_CLIP_TCP) return SendResult.TooLarge

        lastSentFingerprint = item.fingerprint
        val id = UUID.randomUUID().toString()
        val uri = if (item.kind == ClipKind.IMAGE) {
            runCatching { incoming.saveImage(id, item.mime, item.body).toString() }.getOrNull()
        } else {
            null
        }
        val tooBigForBle = item.body.size > Limits.MAX_CLIP_BLE
        val current = session?.takeIf { it.isOpen }
        val targetName = current?.connectedMacId?.let { store.pairedMac(it)?.name } ?: store.activeMac()?.name
        history.add(
            HistoryItem(
                id = id,
                direction = Direction.SENT,
                kind = item.kind,
                mime = item.mime,
                name = item.name,
                size = item.body.size.toLong(),
                preview = item.previewText,
                text = if (item.kind == ClipKind.TEXT) item.body.toString(Charsets.UTF_8).take(HistoryItem.MAX_TEXT) else null,
                uri = uri,
                timeMillis = System.currentTimeMillis(),
                state = DeliveryState.QUEUED,
                waitingForWifi = tooBigForBle && current?.transport == Transport.BLUETOOTH,
                macName = targetName,
            ),
        )
        outboxLock.withLock { outbox += Pending(id, item) }
        // Manual send wakes the link actively; automatic copies stay quiet when away from Mac.
        if (!automatic) start(explicit = true) else if (!paused && current == null) kick.trySend(false)
        current?.let { s -> scope.launch { flush(s) } }
        return when {
            current == null -> SendResult.Queued
            tooBigForBle && current.transport == Transport.BLUETOOTH -> SendResult.WaitingForWifi
            else -> SendResult.Sending
        }
    }

    /** Sends every queued clip that fits the session's transport and was not sent on it yet. */
    private suspend fun flush(s: Session) = flushLock.withLock {
        val limit = if (s.transport == Transport.WIFI) Limits.MAX_CLIP_TCP else Limits.MAX_CLIP_BLE
        val targetName = s.connectedMacId?.let { store.pairedMac(it)?.name }
        val todo = outboxLock.withLock { outbox.filter { it.sentOn !== s } }
        for (p in todo) {
            if (!s.isOpen) return@withLock
            if (p.item.body.size > limit) {
                history.update(p.id) { it.copy(waitingForWifi = true) }
                continue
            }
            history.update(p.id) { it.copy(state = DeliveryState.SENDING, waitingForWifi = false, macName = targetName ?: it.macName) }
            try {
                s.send(
                    Message.Clip(
                        id = p.id,
                        kind = p.item.kind,
                        mime = p.item.mime,
                        name = if (p.item.kind == ClipKind.TEXT) null else p.item.name,
                        body = p.item.body,
                    ),
                )
                p.sentOn = s
            } catch (e: OutOfMemoryError) {
                outboxLock.withLock { outbox.remove(p) }
                history.update(p.id) { it.copy(state = DeliveryState.DELIVERED, preview = "Too large to send: ${it.preview}") }
            } catch (e: Exception) {
                history.update(p.id) { it.copy(state = DeliveryState.QUEUED) }
                return@withLock
            }
        }
    }

    // endregion

    // region Session.Handler

    override suspend fun onOpen(session: Session, mac: Message.Hello) {
        val macId = session.connectedMacId
        if (macId != null) {
            if (mac.name.isNotBlank()) store.updateMacName(macId, mac.name)
            store.setActiveMac(macId)
        }
        val active = macId?.let { store.pairedMac(it) } ?: store.activeMac()
        _status.value = snapshotStatus(
            link = if (session.transport == Transport.WIFI) Link.WIFI else Link.BLUETOOTH,
            activeOverride = active,
        )
        scope.launch { flush(session) }
    }

    override suspend fun onClip(session: Session, clip: Message.Clip): Boolean {
        val macId = session.connectedMacId ?: store.activeMac()?.id
        val queue = macId?.let(::receivedQueue)
        if (queue != null && synchronized(receivedLock) { clip.id in queue }) return true
        lastReceivedFingerprint = fingerprint(clip.kind, clip.body)
        val stored = try {
            incoming.store(clip)
        } catch (e: Exception) {
            Log.w(TAG, "could not store clip", e)
            return false
        }
        if (macId != null && queue != null) {
            val snapshot = synchronized(receivedLock) {
                queue.addLast(clip.id)
                while (queue.size > Limits.DEDUPE_WINDOW) queue.removeFirst()
                queue.toList()
            }
            store.saveReceivedIds(macId, snapshot)
        }

        val (preview, text, uri) = when (stored) {
            is IncomingClips.Stored.Text -> Triple(stored.text.trim().take(300), stored.text.take(HistoryItem.MAX_TEXT), null)
            is IncomingClips.Stored.Image -> Triple(clip.name ?: "Image", null, stored.uri.toString())
            is IncomingClips.Stored.File -> Triple(stored.name, null, stored.uri.toString())
        }
        val fromName = macId?.let { store.pairedMac(it)?.name } ?: store.activeMac()?.name
        history.add(
            HistoryItem(
                id = clip.id,
                direction = Direction.RECEIVED,
                kind = clip.kind,
                mime = clip.mime,
                name = clip.name,
                size = clip.size,
                preview = preview,
                text = text,
                uri = uri,
                timeMillis = System.currentTimeMillis(),
                state = DeliveryState.DELIVERED,
                macName = fromName,
            ),
        )
        if (stored is IncomingClips.Stored.File) notifications.fileReceived(stored.uri, stored.name, clip.mime)
        return true
    }

    override suspend fun onAck(session: Session, id: String) {
        val removed = outboxLock.withLock { outbox.removeAll { it.id == id } }
        if (removed) history.update(id) { it.copy(state = DeliveryState.DELIVERED, waitingForWifi = false) }
    }

    override suspend fun onUnpair(session: Session) {
        val macId = session.connectedMacId ?: store.activeMac()?.id ?: return
        scope.launch { forget(macId) }
    }

    // endregion

    // region connection

    private fun candidateMacs(): List<PairedMac> {
        val ordered = store.connectionOrder()
        val locked = preferOnlyMacId
        if (locked != null && System.currentTimeMillis() < preferOnlyUntilMs) {
            val match = ordered.firstOrNull { it.id == locked }
            if (match != null) return listOf(match)
        }
        return ordered
    }

    private suspend fun connectionLoop() {
        var failures = 0
        while (!paused) {
            val candidates = candidateMacs()
            if (candidates.isEmpty()) return
            val onWifi = onLocalNetwork()

            // Only show "Looking for..." on explicit/fresh attempts; quiet background probes stay OFFLINE.
            if (ReconnectPolicy.showSearching(failures) && _status.value.link != Link.WIFI && _status.value.link != Link.BLUETOOTH) {
                setLink(Link.SEARCHING)
            }

            val tcpMatch = if (onWifi) findTcpAny(candidates) else null
            val startedAt = System.currentTimeMillis()
            if (tcpMatch != null) {
                failures = 0
                runSession(tcpMatch.first, tcpMatch.second)
            } else {
                val blePipe = if (ReconnectPolicy.shouldScanBle(failures, onWifi)) {
                    connectBle(lowPower = failures > 0)
                } else {
                    null
                }
                if (blePipe != null) {
                    failures = 0
                    val handover = runBleSession(blePipe, candidates)
                    if (handover != null) runSession(handover.first, handover.second)
                } else {
                    failures++
                    setLink(Link.OFFLINE)
                    val explicitWake = waitForAnyMac(candidates, ReconnectPolicy.backoffMs(failures, onWifi))
                    if (explicitWake) failures = 0
                    continue
                }
            }
            if (paused) return
            if (System.currentTimeMillis() - startedAt < 10_000) {
                failures++
                setLink(Link.OFFLINE)
                val explicitWake = waitForAnyMac(candidates, ReconnectPolicy.backoffMs(failures, onLocalNetwork()))
                if (explicitWake) failures = 0
            } else {
                // Previously healthy session dropped: try one quick silent reconnect before settling to OFFLINE.
                failures = 1
                setLink(Link.OFFLINE)
            }
        }
    }

    /**
     * Sleeps up to [ms] waiting for: an explicit wake (user tapped Retry / Wi-Fi came up), a quiet
     * wake, or (on Wi-Fi) a paired Mac appearing on Bonjour. Returns true if woken explicitly.
     */
    private suspend fun waitForAnyMac(candidates: List<PairedMac>, ms: Long): Boolean = coroutineScope {
        val appeared = Channel<Unit>(Channel.CONFLATED)
        val watcher = if (onLocalNetwork() && NsdFinder.hasLocalNetworkPermission(app)) {
            launch {
                val match = nsd.findAny(candidates.map { it.id }.toSet(), ms.coerceAtMost(NSD_PASSIVE_MS))
                if (match != null) {
                    store.rememberEndpoint(match.macId, match.host, match.port)
                    appeared.trySend(Unit)
                }
            }
        } else {
            null
        }
        var explicitWake = false
        withTimeoutOrNull(ms) {
            select {
                kick.onReceive { explicit -> explicitWake = explicit }
                appeared.onReceive { explicitWake = false }
            }
        }
        watcher?.cancel()
        explicitWake
    }

    private fun onLocalNetwork(): Boolean {
        val cm = app.getSystemService(ConnectivityManager::class.java) ?: return false
        val caps = cm.getNetworkCapabilities(cm.activeNetwork) ?: return false
        return caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) || caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
    }

    private suspend fun runSession(pipe: BytePipe, mac: PairedMac) {
        val s = Session(pipe, store.deviceId, deviceName(), mac.id, mac.secret, this)
        session = s
        try {
            s.run()
        } catch (e: Exception) {
            Log.i(TAG, "session ended: ${e.message}")
        } finally {
            if (session === s) session = null
            markInFlightQueued()
        }
    }

    private suspend fun runBleSession(pipe: BytePipe, candidates: List<PairedMac>): Pair<TcpPipe, PairedMac>? = coroutineScope {
        var handover: Pair<TcpPipe, PairedMac>? = null
        val byId = candidates.associateBy { it.id }
        val s = Session(
            pipe = pipe,
            localId = store.deviceId,
            localName = deviceName(),
            secretForMac = { id -> byId[id]?.secret },
            handler = this@CompanionController,
        )
        session = s
        val retry = launch {
            while (true) {
                withTimeoutOrNull(Limits.BLE_TCP_RETRY_MS) { kick.receive() }
                if (!onLocalNetwork()) continue
                val connected = s.connectedMacId?.let { store.pairedMac(it) }
                val targets = if (connected != null) listOf(connected) else candidateMacs()
                val tcp = findTcpAny(targets)
                if (tcp != null) {
                    handover = tcp
                    s.close()
                    break
                }
            }
        }
        try {
            s.run()
        } catch (e: Exception) {
            Log.i(TAG, "BLE session ended: ${e.message}")
        } finally {
            retry.cancelAndJoin()
            if (session === s) session = null
            markInFlightQueued()
        }
        handover
    }

    private suspend fun markInFlightQueued() {
        val ids = outboxLock.withLock {
            outbox.onEach { it.sentOn = null }.map { it.id }
        }
        ids.forEach { id -> history.update(id) { if (it.state == DeliveryState.SENDING) it.copy(state = DeliveryState.QUEUED) else it } }
    }

    private suspend fun findTcpAny(candidates: List<PairedMac>): Pair<TcpPipe, PairedMac>? {
        if (!NsdFinder.hasLocalNetworkPermission(app)) return null
        for (mac in candidates) {
            for (host in mac.hosts) {
                val pipe = runCatching { TcpPipe.connect(host, mac.port, Limits.CONNECT_TIMEOUT_MS) }.getOrNull()
                if (pipe != null) {
                    store.rememberEndpoint(mac.id, host, mac.port)
                    return pipe to mac
                }
            }
        }
        val match = nsd.findAny(candidates.map { it.id }.toSet(), NSD_TIMEOUT_MS) ?: return null
        val mac = candidates.firstOrNull { it.id == match.macId } ?: return null
        val pipe = runCatching { TcpPipe.connect(match.host, match.port, Limits.CONNECT_TIMEOUT_MS) }.getOrNull() ?: return null
        store.rememberEndpoint(mac.id, match.host, match.port)
        return pipe to mac
    }

    private suspend fun connectBle(lowPower: Boolean = false): BytePipe? {
        if (!hasBlePermissions() || !ble.isAvailable()) return null
        val timeout = if (lowPower) BLE_QUIET_SCAN_MS else BLE_SCAN_MS
        val device = ble.findMac(timeout, lowPower = lowPower) ?: return null
        return runCatching { BlePipe.connect(app, device) }
            .onFailure { Log.i(TAG, "BLE connect failed: ${it.message}") }
            .getOrNull()
    }

    private fun hasBlePermissions(): Boolean {
        val perms = if (Build.VERSION.SDK_INT >= 31) {
            listOf(Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT)
        } else {
            listOf(Manifest.permission.ACCESS_FINE_LOCATION)
        }
        return perms.all { app.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }
    }

    private fun setLink(link: Link) {
        _status.value = snapshotStatus(link)
    }

    private fun registerNetworkCallback() {
        if (networkCallback != null) return
        val cm = app.getSystemService(ConnectivityManager::class.java) ?: return
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                // Quietly probe when Wi-Fi becomes available (e.g. walking back home) without flickering.
                kick.trySend(false)
            }
        }
        val request = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
            .addTransportType(NetworkCapabilities.TRANSPORT_ETHERNET)
            .build()
        runCatching { cm.registerNetworkCallback(request, cb) }.onSuccess { networkCallback = cb }
    }

    private fun unregisterNetworkCallback() {
        val cb = networkCallback ?: return
        runCatching { app.getSystemService(ConnectivityManager::class.java)?.unregisterNetworkCallback(cb) }
        networkCallback = null
    }

    fun deviceName(): String =
        Settings.Global.getString(app.contentResolver, Settings.Global.DEVICE_NAME)?.takeIf { it.isNotBlank() }
            ?: Build.MODEL

    // endregion

    companion object {
        private const val TAG = "FrogCompanion"
        private const val NSD_TIMEOUT_MS = 3_000L
        private const val NSD_PASSIVE_MS = 20_000L
        private const val BLE_SCAN_MS = 6_000L
        private const val BLE_QUIET_SCAN_MS = 4_000L
        private const val MANUAL_PREFER_MS = 15_000L
    }
}
