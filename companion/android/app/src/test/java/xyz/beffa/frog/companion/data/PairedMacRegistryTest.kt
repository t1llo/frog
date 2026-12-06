package xyz.beffa.frog.companion.data

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import java.util.UUID

class PairedMacRegistryTest {
    private val mbpId = UUID.fromString("11111111-1111-1111-1111-111111111111")
    private val miniId = UUID.fromString("22222222-2222-2222-2222-222222222222")
    private val imacId = UUID.fromString("33333333-3333-3333-3333-333333333333")

    private fun rec(id: UUID, name: String, host: String = "192.168.1.10", port: Int = 47321) =
        StoredMacRecord(id = id, name = name, wrappedSecretBase64 = "c2VjcmV0", port = port, hosts = listOf(host))

    @Test fun upsertSelectOrderAndRemovePreserveOtherMacs() {
        var reg = PairedMacRegistry()
        assertNull(reg.active())

        reg = reg.upsert(rec(mbpId, "MacBook Pro", "192.168.1.10"))
        assertEquals(mbpId, reg.active()?.id)
        assertEquals(1, reg.macs.size)

        // Pairing a second Mac keeps the first and activates the new one.
        reg = reg.upsert(rec(miniId, "Mac Mini", "192.168.1.20"))
        assertEquals(2, reg.macs.size)
        assertEquals(miniId, reg.active()?.id)
        assertEquals(listOf(miniId, mbpId), reg.connectionOrder().map { it.id })

        // Switching back to MacBook Pro puts it first in connectionOrder without reordering stored list.
        reg = reg.select(mbpId)
        assertEquals(mbpId, reg.active()?.id)
        assertEquals(listOf(mbpId, miniId), reg.connectionOrder().map { it.id })
        assertEquals(listOf(mbpId, miniId), reg.macs.map { it.id })

        // Re-pairing an existing Mac updates in place rather than duplicating.
        reg = reg.upsert(rec(mbpId, "MacBook Pro M4", "192.168.1.11", 47322))
        assertEquals(2, reg.macs.size)
        assertEquals("MacBook Pro M4", reg.active()?.name)
        assertEquals(47322, reg.active()?.port)

        // Remembering an endpoint moves the working host to the front for that Mac only.
        reg = reg.rememberEndpoint(miniId, "192.168.1.25", 47399)
        val mini = reg.macs.first { it.id == miniId }
        assertEquals(listOf("192.168.1.25", "192.168.1.20"), mini.hosts)
        assertEquals(47399, mini.port)

        // JSON round-trip preserves every Mac and active selection.
        val decoded = PairedMacRegistry.decodeJson(reg.encodeJson(), reg.activeId.toString())
        assertEquals(reg, decoded)

        // Removing active Mac promotes the remaining Mac.
        val afterRemoveActive = decoded.remove(mbpId)
        assertEquals(listOf(miniId), afterRemoveActive.macs.map { it.id })
        assertEquals(miniId, afterRemoveActive.active()?.id)

        // Removing the last Mac leaves the registry empty.
        val empty = afterRemoveActive.remove(miniId)
        assertEquals(emptyList<StoredMacRecord>(), empty.macs)
        assertNull(empty.active())
    }

    @Test fun ignoringUnknownSelectAndRemovingInactiveKeepsActive() {
        val reg = PairedMacRegistry()
            .upsert(rec(mbpId, "MacBook Pro"))
            .upsert(rec(miniId, "Mac Mini"))
            .select(imacId) // unknown: ignored
        assertEquals(miniId, reg.active()?.id)

        val afterRemoveInactive = reg.remove(mbpId)
        assertEquals(miniId, afterRemoveInactive.active()?.id)
        assertEquals(1, afterRemoveInactive.macs.size)
    }
}
