package xyz.beffa.frog.companion.data

import android.content.Context
import android.content.SharedPreferences
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.put
import xyz.beffa.frog.companion.protocol.PairingCode
import java.security.KeyStore
import java.util.UUID
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

data class PairedMac(
    val id: UUID,
    val name: String,
    val secret: ByteArray,
    val port: Int,
    /** Last successful host first, then the hosts from the QR code. */
    val hosts: List<String>,
)

/**
 * Pure, Android-free representation of paired Macs and active-Mac selection so multi-Mac state
 * transitions (add/upsert, switch active, remember endpoint, remove) can be unit-tested directly.
 */
data class StoredMacRecord(
    val id: UUID,
    val name: String,
    val wrappedSecretBase64: String,
    val port: Int,
    val hosts: List<String>,
)

data class PairedMacRegistry(
    val macs: List<StoredMacRecord> = emptyList(),
    val activeId: UUID? = null,
) {
    fun active(): StoredMacRecord? =
        macs.firstOrNull { it.id == activeId } ?: macs.firstOrNull()

    fun upsert(record: StoredMacRecord, makeActive: Boolean = true): PairedMacRegistry {
        val existingIdx = macs.indexOfFirst { it.id == record.id }
        val updated = if (existingIdx >= 0) {
            macs.toMutableList().apply { this[existingIdx] = record }
        } else {
            macs + record
        }
        return copy(macs = updated, activeId = if (makeActive || activeId == null) record.id else activeId)
    }

    fun select(id: UUID): PairedMacRegistry =
        if (macs.any { it.id == id }) copy(activeId = id) else this

    fun updateName(id: UUID, name: String): PairedMacRegistry {
        if (name.isBlank()) return this
        return copy(macs = macs.map { if (it.id == id) it.copy(name = name) else it })
    }

    fun rememberEndpoint(id: UUID, host: String, port: Int): PairedMacRegistry =
        copy(
            macs = macs.map { m ->
                if (m.id != id) m else {
                    val hosts = (listOf(host) + m.hosts.filter { it != host }).take(6)
                    m.copy(hosts = hosts, port = port)
                }
            },
        )

    fun remove(id: UUID): PairedMacRegistry {
        val remaining = macs.filterNot { it.id == id }
        val nextActive = when {
            remaining.isEmpty() -> null
            activeId == id -> remaining.first().id
            else -> activeId
        }
        return copy(macs = remaining, activeId = nextActive)
    }

    /** Active Mac first, then the remaining paired Macs in stored order. */
    fun connectionOrder(): List<StoredMacRecord> {
        val primary = active() ?: return emptyList()
        return listOf(primary) + macs.filter { it.id != primary.id }
    }

    fun encodeJson(): String = buildJsonArray {
        for (m in macs) add(
            buildJsonObject {
                put("id", m.id.toString().lowercase())
                put("name", m.name)
                put("secret", m.wrappedSecretBase64)
                put("port", m.port)
                put("hosts", buildJsonArray { m.hosts.forEach { add(JsonPrimitive(it)) } })
            },
        )
    }.toString()

    companion object {
        fun decodeJson(raw: String?, activeIdRaw: String?): PairedMacRegistry {
            val activeId = activeIdRaw?.let { runCatching { UUID.fromString(it) }.getOrNull() }
            if (raw.isNullOrBlank()) return PairedMacRegistry(emptyList(), activeId)
            val parsed = runCatching {
                (Json.parseToJsonElement(raw) as JsonArray).mapNotNull { elem ->
                    val o = elem as? JsonObject ?: return@mapNotNull null
                    val id = (o["id"] as? JsonPrimitive)?.contentOrNull?.let { runCatching { UUID.fromString(it) }.getOrNull() }
                        ?: return@mapNotNull null
                    val secret = (o["secret"] as? JsonPrimitive)?.contentOrNull?.takeIf { it.isNotBlank() }
                        ?: return@mapNotNull null
                    val name = (o["name"] as? JsonPrimitive)?.contentOrNull?.takeIf { it.isNotBlank() } ?: "Mac"
                    val port = (o["port"] as? JsonPrimitive)?.intOrNull ?: 47321
                    val hosts = (o["hosts"] as? JsonArray)?.mapNotNull {
                        (it as? JsonPrimitive)?.contentOrNull?.takeIf { h -> h.isNotBlank() }
                    }.orEmpty()
                    StoredMacRecord(id, name, secret, port, hosts)
                }
            }.getOrDefault(emptyList())
            val resolvedActive = if (parsed.any { it.id == activeId }) activeId else parsed.firstOrNull()?.id
            return PairedMacRegistry(parsed, resolvedActive)
        }
    }
}

/**
 * Persistent pairing state for one or more Macs. Each Mac's pairing secret is wrapped with a
 * non-exportable Android Keystore key; legacy single-Mac prefs are migrated automatically.
 */
class CompanionStore(context: Context) {
    private val prefs: SharedPreferences = context.getSharedPreferences("frog_companion", Context.MODE_PRIVATE)

    val deviceId: UUID by lazy {
        prefs.getString(KEY_DEVICE_ID, null)?.let { runCatching { UUID.fromString(it) }.getOrNull() }
            ?: UUID.randomUUID().also { prefs.edit().putString(KEY_DEVICE_ID, it.toString()).apply() }
    }

    var onboardingDone: Boolean
        get() = prefs.getBoolean(KEY_ONBOARDED, false)
        set(value) = prefs.edit().putBoolean(KEY_ONBOARDED, value).apply()

    @Synchronized
    private fun loadRegistry(): PairedMacRegistry {
        val raw = prefs.getString(KEY_PAIRED_MACS, null)
        if (raw != null) {
            return PairedMacRegistry.decodeJson(raw, prefs.getString(KEY_ACTIVE_MAC_ID, null))
        }
        // Seamless one-time migration from single-Mac storage.
        val legacyId = prefs.getString(KEY_MAC_ID, null)?.let { runCatching { UUID.fromString(it) }.getOrNull() }
        val legacySecret = prefs.getString(KEY_SECRET, null)
        if (legacyId != null && !legacySecret.isNullOrBlank()) {
            val record = StoredMacRecord(
                id = legacyId,
                name = prefs.getString(KEY_MAC_NAME, null) ?: "Mac",
                wrappedSecretBase64 = legacySecret,
                port = prefs.getInt(KEY_PORT, 47321),
                hosts = prefs.getString(KEY_HOSTS, "").orEmpty().split(',').filter { it.isNotBlank() },
            )
            val migrated = PairedMacRegistry(listOf(record), legacyId)
            val legacyReceived = prefs.getString(KEY_RECEIVED_IDS, null)
            val edit = prefs.edit()
                .putString(KEY_PAIRED_MACS, migrated.encodeJson())
                .putString(KEY_ACTIVE_MAC_ID, legacyId.toString().lowercase())
                .remove(KEY_MAC_ID).remove(KEY_MAC_NAME).remove(KEY_SECRET)
                .remove(KEY_PORT).remove(KEY_HOSTS).remove(KEY_RECEIVED_IDS)
            if (!legacyReceived.isNullOrBlank()) {
                edit.putString(receivedKey(legacyId), legacyReceived)
            }
            edit.commit()
            return migrated
        }
        return PairedMacRegistry()
    }

    @Synchronized
    private fun saveRegistry(registry: PairedMacRegistry) {
        val edit = prefs.edit().putString(KEY_PAIRED_MACS, registry.encodeJson())
        if (registry.activeId != null) {
            edit.putString(KEY_ACTIVE_MAC_ID, registry.activeId.toString().lowercase())
        } else {
            edit.remove(KEY_ACTIVE_MAC_ID)
        }
        edit.commit()
    }

    private fun unwrapRecord(record: StoredMacRecord): PairedMac? {
        val secret = runCatching { unwrap(Base64.decode(record.wrappedSecretBase64, Base64.NO_WRAP)) }.getOrNull()
            ?: return null
        return PairedMac(
            id = record.id,
            name = record.name,
            secret = secret,
            port = record.port,
            hosts = record.hosts,
        )
    }

    /** All paired Macs in stable stored order. */
    fun pairedMacs(): List<PairedMac> = loadRegistry().macs.mapNotNull(::unwrapRecord)

    /** Paired Macs ordered with the preferred/active Mac first. */
    fun connectionOrder(): List<PairedMac> = loadRegistry().connectionOrder().mapNotNull(::unwrapRecord)

    /** Currently active/preferred paired Mac, or null if no Mac is paired. */
    fun activeMac(): PairedMac? = loadRegistry().active()?.let(::unwrapRecord)

    /** Alias for [activeMac] for compatibility. */
    fun pairedMac(): PairedMac? = activeMac()

    fun pairedMac(id: UUID): PairedMac? = loadRegistry().macs.firstOrNull { it.id == id }?.let(::unwrapRecord)

    fun setActiveMac(id: UUID): Boolean {
        val reg = loadRegistry()
        if (reg.macs.none { it.id == id }) return false
        saveRegistry(reg.select(id))
        return true
    }

    /** Adds a new Mac (or updates an existing pairing for the same Mac) and makes it active. */
    fun savePairing(code: PairingCode) {
        val record = StoredMacRecord(
            id = code.macId,
            name = code.macName,
            wrappedSecretBase64 = Base64.encodeToString(wrap(code.secret), Base64.NO_WRAP),
            port = code.port,
            hosts = code.hosts,
        )
        val updated = loadRegistry().upsert(record, makeActive = true)
        saveRegistry(updated)
        prefs.edit().remove(receivedKey(code.macId)).apply()
    }

    fun updateMacName(id: UUID, name: String) {
        if (name.isBlank()) return
        saveRegistry(loadRegistry().updateName(id, name))
    }

    /** Remembers a host and port that worked for [id], ahead of the QR hosts. */
    fun rememberEndpoint(id: UUID, host: String, port: Int) {
        saveRegistry(loadRegistry().rememberEndpoint(id, host, port))
    }

    /** Forgets a single paired Mac; if it was active, promotes the next paired Mac. */
    fun forgetPairing(id: UUID) {
        saveRegistry(loadRegistry().remove(id))
        prefs.edit().remove(receivedKey(id)).commit()
    }

    /** Forgets every paired Mac. */
    fun forgetAllPairings() {
        val reg = loadRegistry()
        val edit = prefs.edit()
            .remove(KEY_PAIRED_MACS).remove(KEY_ACTIVE_MAC_ID)
            .remove(KEY_MAC_ID).remove(KEY_MAC_NAME).remove(KEY_SECRET)
            .remove(KEY_PORT).remove(KEY_HOSTS).remove(KEY_RECEIVED_IDS)
        reg.macs.forEach { edit.remove(receivedKey(it.id)) }
        edit.commit()
    }

    /** The last 64 clip IDs received from [macId], oldest first. */
    fun receivedIds(macId: UUID): List<String> =
        prefs.getString(receivedKey(macId), "").orEmpty().split(',').filter { it.isNotBlank() }

    fun saveReceivedIds(macId: UUID, ids: List<String>) {
        prefs.edit().putString(receivedKey(macId), ids.joinToString(",")).apply()
    }

    private fun receivedKey(id: UUID) = "${KEY_RECEIVED_IDS}_${id.toString().lowercase()}"

    private fun key(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(KEY_ALIAS, null) as? SecretKey)?.let { return it }
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        gen.init(
            KeyGenParameterSpec.Builder(KEY_ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build(),
        )
        return gen.generateKey()
    }

    private fun wrap(plain: ByteArray): ByteArray {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key())
        return cipher.iv + cipher.doFinal(plain)
    }

    private fun unwrap(blob: ByteArray): ByteArray {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, blob, 0, 12))
        return cipher.doFinal(blob, 12, blob.size - 12)
    }

    private companion object {
        const val KEY_ALIAS = "frog-companion-pairing"
        const val KEY_DEVICE_ID = "device_id"
        const val KEY_ONBOARDED = "onboarded"
        const val KEY_PAIRED_MACS = "paired_macs_v2"
        const val KEY_ACTIVE_MAC_ID = "active_mac_id"
        // Legacy single-Mac keys migrated automatically on load.
        const val KEY_MAC_ID = "mac_id"
        const val KEY_MAC_NAME = "mac_name"
        const val KEY_SECRET = "mac_secret"
        const val KEY_PORT = "mac_port"
        const val KEY_HOSTS = "mac_hosts"
        const val KEY_RECEIVED_IDS = "received_ids"
    }
}
