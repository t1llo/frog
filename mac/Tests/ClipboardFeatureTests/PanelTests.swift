import AppKit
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

    @Test func keyEquivalentsRespectIMEPhysicalDigitsAndTextSelection() async throws {
        let harness = try await harness(copying: ["one", "two", "three"])
        try await open(harness)
        let pointer = PointerGate()
        var closed = 0
        let coordinator = ClipboardSearchField.Coordinator(model: harness.model, pointer: pointer) { closed += 1 }

        func key(_ chars: String, code: UInt16, flags: NSEvent.ModifierFlags) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                          windowNumber: 0, context: nil, characters: chars,
                                          charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code))
        }

        // IME composition suppresses all key equivalents.
        #expect(!coordinator.handleKeyEquivalent(try key("c", code: 8, flags: .command), composing: true, hasSelection: false))
        #expect(!coordinator.handleKeyEquivalent(try key("p", code: 35, flags: .command), composing: true, hasSelection: false))
        #expect(!coordinator.handleKeyEquivalent(try key("&", code: 18, flags: .command), composing: true, hasSelection: false))
        #expect(!coordinator.handleKeyEquivalent(try key("\r", code: 36, flags: .shift), composing: true, hasSelection: false))

        // ⌘C passes through when text is selected (search field or preview), and copies the entry when nothing is selected.
        #expect(!coordinator.handleKeyEquivalent(try key("c", code: 8, flags: .command), composing: false, hasSelection: true))
        #expect(harness.panel?.isShown == true)

        let textView = NSTextView()
        textView.string = "preview text"
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(!ClipboardTextField.hasTextSelection(in: textView))
        textView.setSelectedRange(NSRange(location: 0, length: 7))
        #expect(ClipboardTextField.hasTextSelection(in: textView))

        // ⌘C with no selection copies the selected entry and closes.
        #expect(coordinator.handleKeyEquivalent(try key("c", code: 8, flags: [.command, .capsLock]), composing: false, hasSelection: false))
        #expect(harness.panel?.isShown == false)
        try await eventually { harness.pasteboard.access.string(item: 0, type: PasteboardType.string) == "three" }

        // ⌘1–⌘9 match physical keyCodes (AZERTY "&" on keyCode 18 and numpad 2 on keyCode 84 with .numericPad).
        try await open(harness)
        #expect(coordinator.handleKeyEquivalent(try key("&", code: 18, flags: [.command, .capsLock]), composing: false, hasSelection: false))
        await harness.model.delivery?.value
        #expect(harness.pasteboard.access.string(item: 0, type: PasteboardType.string) == "three")

        try await open(harness)
        #expect(coordinator.handleKeyEquivalent(try key("2", code: 84, flags: [.command, .numericPad]), composing: false, hasSelection: false))
        await harness.model.delivery?.value
        #expect(harness.pasteboard.access.string(item: 0, type: PasteboardType.string) == "two")

        // Top-row and numpad digit maps cover 1...9.
        #expect((1...9).allSatisfy { d in [18, 19, 20, 21, 23, 22, 26, 28, 25].compactMap(ClipboardSearchField.Coordinator.digit).contains(d) })
        #expect((1...9).allSatisfy { d in [83, 84, 85, 86, 87, 88, 89, 91, 92].compactMap(ClipboardSearchField.Coordinator.digit).contains(d) })

        // ⌘⌫ only deletes when query is empty.
        try await open(harness)
        harness.model.query = "two"
        #expect(!coordinator.handleKeyEquivalent(try key("\u{7f}", code: 51, flags: .command), composing: false, hasSelection: false))
        harness.model.query = ""
        #expect(coordinator.handleKeyEquivalent(try key("\u{7f}", code: 51, flags: .command), composing: false, hasSelection: false))
        try await eventually { harness.model.latest.count == 2 }

        _ = closed
        await harness.feature.stop()
    }

    @Test func cachedTotalWhitespaceListsChangedAndSearchErrorClearResults() async throws {
        enum FakeSearchError: Error { case broken }

        let harness = try await harness(copying: ["alpha", "beta", "gamma"])
        try await open(harness)
        let model = harness.model
        #expect(model.total == 3)

        // Whitespace-only query stays on the full list even when new copies arrive.
        model.query = "   "
        await harness.pasteboard.copy("delta")
        try await eventually { model.latest.count == 4 }
        #expect(model.total == 4)
        #expect(model.visible.count == 4)

        // Successful search shows matches; a subsequent search error clears stale searchResults instead of keeping them.
        model.query = "alpha"
        try await eventually { model.visible.map(\.row.preview) == ["alpha"] }

        model.searchOverride = { _, _ in throw FakeSearchError.broken }
        model.query = "beta"
        try await eventually { model.visible.isEmpty }
        #expect(model.visible.isEmpty)

        model.searchOverride = nil
        await harness.feature.stop()
    }

    @Test func actionsOverlayTracksSelectionAndCommandK() async throws {
        let harness = try await harness(copying: ["alpha", "beta"])
        try await open(harness)
        let model = harness.model
        let coordinator = ClipboardSearchField.Coordinator(model: model, pointer: PointerGate(), close: {})
        let keyK = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                 timestamp: 0, windowNumber: 0, context: nil,
                                                 characters: "k", charactersIgnoringModifiers: "k",
                                                 isARepeat: false, keyCode: 40))

        #expect(!model.actionsShown)
        #expect(model.selectedActions.map(\.title) == ["Paste", "Paste as plain text", "Copy", "Pin", "Delete"])
        #expect(coordinator.handleKeyEquivalent(keyK, composing: false, hasSelection: false))
        #expect(model.actionsShown)

        model.moveActionSelection(by: 1)
        #expect(model.actionSelection == 1)
        model.moveActionSelection(by: 99)
        #expect(model.actionSelection == 4)
        model.moveActionSelection(by: -99)
        #expect(model.actionSelection == 0)

        // Changing row selection dismisses the actions menu.
        model.select(index: 1)
        #expect(!model.actionsShown)

        // Running Pin from the actions menu pins the selected item and closes the overlay.
        model.toggleActions()
        #expect(model.actionsShown)
        model.runAction(3)
        #expect(!model.actionsShown)
        try await eventually { model.pinned.count == 1 }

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
