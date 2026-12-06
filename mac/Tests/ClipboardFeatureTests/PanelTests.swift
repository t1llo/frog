import Foundation
import FrogCore
import FrogInput
import FrogPasteboard
import FrogStorage
import Testing
@testable import ClipboardFeature

@MainActor
@Suite(.serialized)
struct PanelTests {
    /// A started harness with `words` copied, the last one newest.
    private func harness(copying words: [String], frontmost: PasteTarget? = .textEdit) async throws -> Harness {
        let harness = Harness(frontmost: frontmost)
        try await harness.start()
        for word in words { await harness.pasteboard.copy(word) }
        try await eventually { harness.model.latest.count == words.count }
        return harness
    }

    private func open(_ harness: Harness) async throws {
        harness.feature.openPanel()
        try await eventually { harness.panel?.isShown == true }
    }

    @Test func capturesTheTargetBeforeShowing() async throws {
        let harness = try await harness(copying: ["a"], frontmost: .chrome)
        try await open(harness)
        // The app in front was asked for before the panel showed.
        #expect(harness.panel?.queriesAtShow == [1])
        #expect(harness.model.target == .chrome)
        await harness.feature.stop()
    }

    @Test func navigationStopsAtTheEndsAndFollowsItsItem() async throws {
        let harness = try await harness(copying: ["one", "two", "three"])
        try await open(harness)
        let model = harness.model
        #expect(model.visible.map(\.row.preview) == ["three", "two", "one"])
        #expect(model.selectedIndex == 0)
        model.moveSelection(by: -1)
        #expect(model.selectedIndex == 0)
        model.moveSelection(by: 1)
        model.moveSelection(by: 1)
        model.moveSelection(by: 1)
        #expect(model.selected?.row.preview == "one")

        // A copy arriving on top moves the selection down with its row.
        model.moveSelection(by: -1)
        #expect(model.selected?.row.preview == "two")
        await harness.pasteboard.copy("four")
        try await eventually { model.visible.count == 4 }
        #expect(model.selected?.row.preview == "two")
        #expect(model.selectedIndex == 2)

        // Its item deleted, the selection stays at its place.
        model.deleteSelected()
        try await eventually { model.visible.count == 3 }
        #expect(model.selectedIndex == 2)
        #expect(model.selected?.row.preview == "one")
        await harness.feature.stop()
    }

    @Test func reopeningStartsAtTheTopWithAnEmptySearch() async throws {
        let harness = try await harness(copying: ["one", "two"])
        try await open(harness)
        harness.model.moveSelection(by: 1)
        harness.model.query = "one"
        harness.feature.togglePanel()
        #expect(harness.panel?.isShown == false)
        try await open(harness)
        #expect(harness.model.query.isEmpty)
        #expect(harness.model.selectedIndex == 0)
        await harness.feature.stop()
    }

    @Test func searchFindsWordsInAnyOrder() async throws {
        let harness = try await harness(copying: ["quick brown fox", "lazy dog", "brown bear", "Café crème"])
        try await open(harness)
        let model = harness.model
        model.query = "brown"
        try await eventually { model.visible.count == 2 }
        #expect(Set(model.visible.map(\.row.preview)) == ["quick brown fox", "brown bear"])
        model.query = "fox qui"
        try await eventually { model.visible.map(\.row.preview) == ["quick brown fox"] }
        model.query = "cafe"
        try await eventually { model.visible.map(\.row.preview) == ["Café crème"] }
        model.query = "nothing like it"
        try await eventually { model.visible.isEmpty }
        model.query = ""
        try await eventually { model.visible.count == 4 }
        await harness.feature.stop()
    }

    @Test func pinnedItemsLead() async throws {
        let harness = try await harness(copying: ["old", "middle", "new"])
        try await open(harness)
        let model = harness.model
        model.select(index: 2)
        #expect(model.selected?.row.preview == "old")
        model.togglePinSelected()
        try await eventually { model.pinnedLeading == 1 }
        #expect(model.visible.map(\.row.preview) == ["old", "new", "middle"])
        // The selection stays on the pinned item as it moves up.
        #expect(model.selected?.row.preview == "old")
        #expect(model.total == 3)

        // Pinned stays through a clear.
        await model.clear()
        try await eventually { model.visible.count == 1 }
        #expect(model.visible.first?.row.pinned == true)

        model.togglePinSelected()
        try await eventually { model.pinnedLeading == 0 && model.visible.count == 1 }
        await harness.feature.stop()
    }

    @Test func returnPastesIntoTheCapturedApp() async throws {
        let harness = try await harness(copying: ["older", "Paste me"], frontmost: .chrome)
        try await open(harness)
        harness.model.chooseSelected()
        #expect(harness.panel?.isShown == false)
        await harness.model.delivery?.value
        #expect(harness.pasteboard.system.menuPastes == [PasteTarget.chrome.pid])
        #expect(harness.pasteboard.access.string(item: 0, type: PasteboardType.string) == "Paste me")
        // Frog's own write is not recorded again.
        await harness.pasteboard.watcher.tick()
        try await Task.sleep(for: .milliseconds(50))
        #expect(try await harness.store().count() == 2)
        await harness.feature.stop()
    }

    @Test func aPasteGoesToTheAppCapturedWhenThePanelOpenedEvenIfAnotherCameForward() async throws {
        let harness = try await harness(copying: ["Paste me"], frontmost: .chrome)
        try await open(harness)
        harness.pasteboard.system.update { $0.frontmost = .textEdit }
        harness.model.chooseSelected()
        await harness.model.delivery?.value
        #expect(harness.pasteboard.system.state.withLock { $0.activations } == [PasteTarget.chrome.pid])
        #expect(harness.pasteboard.system.menuPastes == [PasteTarget.chrome.pid])
        await harness.feature.stop()
    }

    @Test func numberKeysPasteThatRowAndPastedItemsMoveUp() async throws {
        let harness = try await harness(copying: ["one", "two", "three"])
        try await open(harness)
        harness.model.choose(number: 3)
        await harness.model.delivery?.value
        #expect(harness.pasteboard.access.string(item: 0, type: PasteboardType.string) == "one")
        try await eventually { harness.model.latest.first?.row.preview == "one" }
        // A number past the end does nothing.
        harness.model.choose(number: 9)
        #expect(harness.model.delivery == nil)
        await harness.feature.stop()
    }

    @Test func shiftReturnPastesPlainText() async throws {
        let harness = Harness(frontmost: .textEdit)
        try await harness.start()
        let rtf = Data(#"{\rtf1 \b Bold\b0}"#.utf8)
        await harness.pasteboard.copy(PasteboardContents(items: [PasteboardItem([
            (PasteboardType.rtf, rtf), (PasteboardType.string, Data("Bold".utf8)),
        ])]))
        try await eventually { harness.model.latest.count == 1 }
        #expect(harness.model.latest.first?.kind == .richText)
        try await open(harness)

        harness.model.chooseSelected(.plainText)
        await harness.model.delivery?.value
        #expect(harness.pasteboard.access.contents.allTypes.contains(PasteboardType.rtf) == false)
        #expect(harness.pasteboard.access.string(item: 0, type: PasteboardType.string) == "Bold")

        try await open(harness)
        harness.model.chooseSelected(.original)
        await harness.model.delivery?.value
        #expect(harness.pasteboard.access.data(item: 0, type: PasteboardType.rtf) == rtf)
        await harness.feature.stop()
    }

    @Test func withoutATargetTheItemIsCopiedAndTheErrorSaysSo() async throws {
        let harness = try await harness(copying: ["Copy me"], frontmost: nil)
        var errors: [String] = []
        harness.model.onError = { errors.append($0.localizedDescription) }
        try await open(harness)
        harness.model.chooseSelected()
        await harness.model.delivery?.value
        #expect(errors.count == 1)
        #expect(harness.pasteboard.access.string(item: 0, type: PasteboardType.string) == "Copy me")
        await harness.feature.stop()
    }

    @Test func copyPutsItOnTheClipboardWithoutPasting() async throws {
        let harness = try await harness(copying: ["Copy me", "Other"])
        try await open(harness)
        harness.model.moveSelection(by: 1)
        harness.model.copySelected()
        #expect(harness.panel?.isShown == false)
        try await eventually { harness.pasteboard.access.string(item: 0, type: PasteboardType.string) == "Copy me" }
        #expect(harness.pasteboard.system.menuPastes.isEmpty)
        await harness.feature.stop()
    }

    @Test func thePreviewLoadsTheFullText() async throws {
        let long = (1...80).map { "Line \($0) of a long text." }.joined(separator: "\n")
        let harness = try await harness(copying: [long])
        try await open(harness)
        let id = try #require(harness.model.selected?.id)
        try await eventually { harness.model.details[id]?.text == long }
        #expect(harness.model.selected?.row.preview.count ?? 0 <= ClipboardStore.previewLength)
        await harness.feature.stop()
    }
}

@MainActor
struct ContentLoaderTests {
    @Test func buildsWhatToPaste() async throws {
        let store = try await StorageProvider.inMemory().clipboard()
        let rtf = Data("rtf".utf8)
        let rich = try #require(try await store.record(ClipboardItem(kind: .text, text: "Bold", payloads: [
            ClipboardPayload(type: ClipboardPayload.rtf, data: rtf)])).id)
        #expect(try await ClipboardContentLoader.content(id: rich, mode: .original, store: store)
            == .richText(plain: "Bold", rtf: rtf, html: nil))
        #expect(try await ClipboardContentLoader.content(id: rich, mode: .plainText, store: store) == .text("Bold"))

        let files = try #require(try await store.record(.files([URL(fileURLWithPath: "/tmp/a"), URL(fileURLWithPath: "/tmp/b")])).id)
        #expect(try await ClipboardContentLoader.content(id: files, mode: .original, store: store)
            == .files([URL(fileURLWithPath: "/tmp/a"), URL(fileURLWithPath: "/tmp/b")]))
        #expect(try await ClipboardContentLoader.content(id: files, mode: .plainText, store: store) == .text("/tmp/a\n/tmp/b"))

        let png = Data([1, 2, 3])
        let image = try #require(try await store.record(ClipboardItem(kind: .image, text: "Image", payloads: [
            ClipboardPayload(type: ClipboardPayload.png, data: png),
            ClipboardPayload(type: ClipboardPayload.thumbnail, data: Data([9]))])).id)
        let content = try await ClipboardContentLoader.content(id: image, mode: .plainText, store: store)
        #expect(content == .contents(PasteboardContents(items: [PasteboardItem([(PasteboardType.png, png)])])))

        try await store.delete(id: rich)
        await #expect(throws: ClipboardError.gone) {
            try await ClipboardContentLoader.content(id: rich, mode: .original, store: store)
        }
    }
}
