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

enum class Link { OFFLINE, SEARCHING, WIFI, BLUETOOTH }

data class MacSummary(val id: UUID, val name: String)

data class CompanionStatus(
    val paired: Boolean,
    val macName: String?,
    val link: Link,
    val macId: UUID? = null,
    val macs: List<MacSummary> = emptyList(),
)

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
 * and a Mac Mini), switching manually between them, and automatically connecting to whichever paired
 * Mac answers over Wi-Fi (direct TCP / NSD) or Bluetooth.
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
    private val kick = Channel<Unit>(Channel.CONFLATED)
    private var networkCallback: ConnectivityManager.NetworkCallback? = null

    @Volatile
    private var session: Session? = null

    /**
     * When the user explicitly picks a Mac, try only that Mac for a short grace window so switching
     * to a waking Mac doesn't immediately bounce back to another nearby Mac.
     */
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
    fun start() {
        if (loopJob?.isActive == true) {
            kick.trySend(Unit)
            return
        }
        if (store.pairedMacs().isEmpty()) return
        registerNetworkCallback()
        loopJob = scope.launch { connectionLoop() }
    }

    @Synchronized
    fun stop() {
        loopJob?.cancel()
        loopJob = null
        session?.close()
        unregisterNetworkCallback()
        _status.value = snapshotStatus(Link.OFFLINE)
    }

    /** Adds or updates a paired Mac (keeping any other paired Macs) and connects to it now. */
    fun pair(code: PairingCode) {
        stop()
        store.savePairing(code)
        synchronized(receivedLock) { receivedIdsByMac.remove(code.macId) }
        preferOnlyMacId = code.macId
        preferOnlyUntilMs = System.currentTimeMillis() + MANUAL_PREFER_MS
        _status.value = snapshotStatus(Link.SEARCHING)
        start()
    }

    /** Switches the preferred Mac and reconnects to it. */
    fun selectMac(id: UUID) {
        if (!store.setActiveMac(id)) return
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
        start()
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
            stop()
            scope.launch { outboxLock.withLock { outbox.clear() } }
            history.clear()
            _status.value = CompanionStatus(false, null, Link.OFFLINE)
            CompanionService.stop(app)
        } else {
            if (wasConnected || wasActive) {
                stop()
                _status.value = snapshotStatus(Link.SEARCHING)
                start()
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
        start()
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
        var backoff = MIN_BACKOFF
        while (true) {
            val candidates = candidateMacs()
            if (candidates.isEmpty()) return
            if (_status.value.link != Link.WIFI && _status.value.link != Link.BLUETOOTH) setLink(Link.SEARCHING)

            val tcpMatch = findTcpAny(candidates)
            val startedAt = System.currentTimeMillis()
            if (tcpMatch != null) {
                runSession(tcpMatch.first, tcpMatch.second)
            } else {
                val blePipe = connectBle()
                if (blePipe != null) {
                    val handover = runBleSession(blePipe, candidates)
                    if (handover != null) runSession(handover.first, handover.second)
                } else {
                    setLink(Link.OFFLINE)
                    waitForAnyMac(candidates, backoff)
                    backoff = (backoff * 2).coerceAtMost(MAX_BACKOFF)
                    continue
                }
            }
            setLink(Link.SEARCHING)
            if (System.currentTimeMillis() - startedAt < 10_000) {
                waitForAnyMac(candidates, backoff)
                backoff = (backoff * 2).coerceAtMost(MAX_BACKOFF)
            } else {
                backoff = MIN_BACKOFF
            }
        }
    }

    /**
     * Waits up to [ms] for a reason to try again: a kick (Wi-Fi came up, a clip to send, the app opened)
     * or, on Wi-Fi, any paired Mac's Bonjour service appearing.
     */
    private suspend fun waitForAnyMac(candidates: List<PairedMac>, ms: Long) = coroutineScope {
        val appeared = Channel<Unit>(Channel.CONFLATED)
        val watcher = if (onLocalNetwork()) {
            launch {
                val match = nsd.findAny(candidates.map { it.id }.toSet(), ms)
                if (match != null) {
                    store.rememberEndpoint(match.macId, match.host, match.port)
                    appeared.trySend(Unit)
                }
            }
        } else {
            null
        }
        withTimeoutOrNull(ms) {
            select {
                kick.onReceive {}
                appeared.onReceive {}
            }
        }
        watcher?.cancel()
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

    /**
     * Runs a BLE session against whichever candidate paired Mac answers the handshake, retrying TCP
     * every 30 s so Wi-Fi takes over seamlessly when available.
     */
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

    /** Tries known TCP hosts in priority order, then discovers any candidate Mac over NSD. */
    private suspend fun findTcpAny(candidates: List<PairedMac>): Pair<TcpPipe, PairedMac>? {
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

    private suspend fun connectBle(): BytePipe? {
        if (!hasBlePermissions() || !ble.isAvailable()) return null
        val device = ble.findMac(BLE_SCAN_MS) ?: return null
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
                kick.trySend(Unit)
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
        private const val MIN_BACKOFF = 3_000L
        // Short, so a Mac that wakes or comes into Bluetooth range is found within seconds.
        private const val MAX_BACKOFF = 15_000L
        private const val NSD_TIMEOUT_MS = 4_000L
        private const val BLE_SCAN_MS = 10_000L
        private const val MANUAL_PREFER_MS = 15_000L
    }
}
