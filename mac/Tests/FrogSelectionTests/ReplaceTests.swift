import CoreGraphics
import Foundation
import FrogPasteboard
@testable import FrogSelection
import Testing

/// Replace: Accessibility where the app edits for real and reads back, else paste; never over a changed selection.
@Suite struct ReplaceTests {
    let ax = FakeAX()
    let system = FakeSystem()
    let clipboard = FakeClipboard()

    func service() -> LiveSelectionService {
        let clipboard = clipboard
        return LiveSelectionService(ax: ax, clipboard: clipboard, system: system, sleep: { _ in clipboard.tick() })
    }

    func captureAndReplace(with text: String, service: LiveSelectionService? = nil,
                           between: () -> Void = {}) async -> Result<ReplaceMethod, SelectionError> {
        let service = service ?? self.service()
        do throws(SelectionError) {
            let selection = try await service.capture(.standard)
            between()
            return .success(try await service.replace(selection, with: text))
        } catch {
            return .failure(error)
        }
    }

    func replace(_ selection: Selection, with text: String) async -> Result<ReplaceMethod, SelectionError> {
        do throws(SelectionError) { return .success(try await service().replace(selection, with: text)) } catch {
            return .failure(error)
        }
    }

    @Test func aNativeFieldIsWrittenThroughAccessibilityAndReadBack() async {
        let field = ax.focus(textField("The river bank is muddy.", selected: "river bank"))
        #expect(await captureAndReplace(with: "riverbank") == .success(.accessibility))
        #expect(field.value == "The riverbank is muddy.")
        #expect(clipboard.pastes.isEmpty)
        #expect(clipboard.copies.isEmpty)
        #expect(clipboard.left.isEmpty)
    }

    @Test func anAppThatSaysYesWithoutEditingIsPastedInto() async {
        let field = ax.focus(textField("The river bank is muddy.", selected: "river bank"))
        field.write = .liesWithoutEditing
        #expect(await captureAndReplace(with: "shore") == .success(.paste(.native)))
        #expect(clipboard.pastes.first?.target == PasteTarget(pid: 4242, bundleID: "com.example.editor", name: "Editor",
                                                              windowID: 7))
        #expect(ax.writes == ["shore"])
        #expect(clipboard.pastes.map(\.text) == ["shore"])
    }

    @Test func anAppThatRefusesTheWriteIsPastedInto() async {
        let field = ax.focus(textField("Hello world", selected: "world"))
        field.write = .refuses
        guard case .success(.paste) = await captureAndReplace(with: "there") else { Issue.record("not pasted"); return }
    }

    @Test func aWriteThatTimedOutIsNeverFollowedByAPaste() async {
        let field = ax.focus(textField("Hello world", selected: "world"))
        field.write = .timesOut
        #expect(await captureAndReplace(with: "there") == .failure(.replaceUnverified))
        #expect(clipboard.pastes.isEmpty)
    }

    @Test func aWriteThatChangedSomethingElseIsNotPastedAgain() async {
        let field = ax.focus(textField("Hello world", selected: "world"))
        field.write = .mangles
        #expect(await captureAndReplace(with: "there") == .failure(.replaceUnverified))
        #expect(clipboard.pastes.isEmpty, "pasting now could insert the text twice")
        #expect(clipboard.left == ["there"])
    }

    @Test func chromiumElectronJavaAndTerminalsAreNeverWrittenThroughAccessibility() async {
        for family in [AppFamily.chromium, .electron, .java, .terminal] {
            let ax = FakeAX()
            let field = ax.focus(textField("Hello world", selected: "world"))
            let system = FakeSystem(front: SelectionApp(pid: 4242, bundleID: "com.example", family: family))
            let clipboard = FakeClipboard()
            let service = LiveSelectionService(ax: ax, clipboard: clipboard, system: system, sleep: { _ in clipboard.tick() })
            guard case .success(.paste) = await captureAndReplace(with: "there", service: service) else {
                Issue.record("\(family) not pasted"); continue
            }
            #expect(ax.writes.isEmpty, "\(family)")
            #expect(field.value == "Hello world")
        }
    }

    @Test func officeAndIWorkArePastedInto() async {
        for bundleID in ["com.microsoft.Word", "com.apple.iWork.Pages", "org.libreoffice.script"] {
            let ax = FakeAX()
            ax.focus(textField("Hello world", selected: "world", role: "AXTextArea"))
            let system = FakeSystem(front: SelectionApp(pid: 4242, bundleID: bundleID))
            let clipboard = FakeClipboard()
            let service = LiveSelectionService(ax: ax, clipboard: clipboard, system: system, sleep: { _ in clipboard.tick() })
            guard case .success(.paste) = await captureAndReplace(with: "there", service: service) else {
                Issue.record("\(bundleID) not pasted"); continue
            }
            #expect(ax.writes.isEmpty, "\(bundleID)")
        }
    }

    @Test func aWebTextFieldIsPastedInto() async {
        let page = Node(role: "AXWebArea")
        let group = Node(role: "AXGroup")
        group.parent = page
        let field = ax.focus(textField("Hello world", selected: "world"))
        field.parent = group
        guard case .success(.paste) = await captureAndReplace(with: "there") else { Issue.record("not pasted"); return }
        #expect(ax.writes.isEmpty)
    }

    @Test func aFieldWhoseSelectedTextIsNotSettableIsPastedInto() async {
        let field = ax.focus(textField("Hello world", selected: "world"))
        field.selectedTextSettable = false
        guard case .success(.paste) = await captureAndReplace(with: "there") else { Issue.record("not pasted"); return }
        #expect(ax.writes.isEmpty)
    }

    @Test func aChangedSelectionIsNeverReplaced() async {
        let field = ax.focus(textField("Hello world", selected: "world"))
        #expect(await captureAndReplace(with: "there", between: { field.range = SelectionRange(location: 0, length: 5) })
                == .failure(.selectionChanged))
        #expect(ax.writes.isEmpty)
        #expect(clipboard.pastes.isEmpty)
        #expect(clipboard.left == ["there"], "the result is on the clipboard, as the message says")

        let other = ax.focus(textField("Hello world", selected: "world"))
        let ax = ax
        #expect(await captureAndReplace(with: "there", between: { ax.focus(textField("x", selected: "x")) })
                == .failure(.selectionChanged))
        _ = other

        let typed = ax.focus(textField("Hello world", selected: "world"))
        #expect(await captureAndReplace(with: "there", between: { typed.value = "Hello wurld" })
                == .failure(.selectionChanged))
    }

    @Test func readOnlyTextIsNotReplaced() async {
        let selection = FakeSelectionService.sample("words", editable: .readOnly)
        #expect(await replace(selection, with: "other") == .failure(.notEditable))
        #expect(clipboard.left == ["other"])
        #expect(clipboard.pastes.isEmpty)
    }

    @Test func sameTextIsNotWritten() async {
        ax.focus(textField("Hello world", selected: "world"))
        #expect(await captureAndReplace(with: "world") == .success(.unchanged))
        #expect(ax.writes.isEmpty && clipboard.pastes.isEmpty)
    }

    @Test func aCopiedSelectionIsCopiedAgainAndComparedBeforePasting() async throws {
        clipboard.answer = .text("hidden words")
        let service = service()
        let selection = try await service.capture(.standard)
        ax.pasteMenuEnabled = true
        #expect(await replace(selection, with: "new words").isSuccess)
        #expect(clipboard.copies.count == 2)
        #expect(clipboard.pastes.map(\.text) == ["new words"])

        clipboard.answer = .text("something else")
        #expect(await replace(selection, with: "new words") == .failure(.selectionChanged))
        #expect(clipboard.pastes.count == 1)

        clipboard.answer = .nothing
        #expect(await replace(selection, with: "new words") == .failure(.selectionChanged))
    }

    @Test func unknownEditabilityNeedsAnEnabledPasteCommand() async throws {
        clipboard.answer = .text("page text")
        let selection = try await service().capture(.standard)
        #expect(selection.editable == .unknown)
        ax.pasteMenuEnabled = false
        #expect(await replace(selection, with: "x") == .failure(.notEditable))
        #expect(clipboard.pastes.isEmpty)
        ax.pasteMenuEnabled = true
        #expect(await replace(selection, with: "x").isSuccess)
    }

    @Test func pasteErrorsKeepTheirMessage() async {
        let field = ax.focus(textField("Hello world", selected: "world"))
        field.selectedTextSettable = false
        clipboard.pasteError = .secureInput
        #expect(await captureAndReplace(with: "there") == .failure(.pasteFailed(.secureInput)))
        #expect(clipboard.left.isEmpty, "FrogPasteboard left it on the clipboard already")
        #expect(SelectionError.pasteFailed(.secureInput).errorDescription == PasteError.secureInput.errorDescription)
    }

    @Test func anEmptyResultIsNotPasted() async {
        let field = ax.focus(textField("Hello world", selected: "world"))
        field.selectedTextSettable = false
        #expect(await captureAndReplace(with: "") == .failure(.emptyResult))
    }

    @Test func anEmptyResultRefusesBeforeWritingToNativeAXField() async {
        let field = ax.focus(textField("Hello world", selected: " world"))
        #expect(await captureAndReplace(with: "") == .failure(.emptyResult))
        #expect(field.value == "Hello world", "Empty replacement must not delete the native AX selection")
        #expect(ax.writes.isEmpty)
        #expect(clipboard.left.isEmpty)

        // Copied selection with empty replacement must also refuse before checkUnchanged sends another Copy.
        ax.focused = nil
        clipboard.answer = .text("copied words")
        let svc = service()
        if let sel = try? await svc.capture(.standard) {
            let copiesBefore = clipboard.copies.count
            let outcome: Result<ReplaceMethod, SelectionError>
            do throws(SelectionError) { outcome = .success(try await svc.replace(sel, with: "")) } catch { outcome = .failure(error) }
            #expect(outcome == .failure(.emptyResult))
            #expect(clipboard.copies.count == copiesBefore)
        } else {
            Issue.record("Expected capture to succeed")
        }
    }

    @Test func replaceFallbackCancelsLateCopyWatchSoCopiedResultIsNotWipedOut() async throws {
        // Capture a copied selection.
        let sleeper = ManualSleeper()
        let clipboard = clipboard
        let service = LiveSelectionService(ax: ax, clipboard: clipboard, system: system,
                                           copyTiming: .init(poll: .milliseconds(20), attempts: 1, lateWatch: .seconds(1)),
                                           sleep: { try await sleeper.sleep($0) })
        clipboard.answer = .text("hidden words")
        let selection = try await service.capture(.standard)

        // During replace(), checkUnchanged sends Copy which gets no answer (spawning lateCopyWatch) and throws .selectionChanged.
        // replace() cancels lateCopyWatch and leaves "the result" on the clipboard.
        clipboard.answer = .nothing
        let replaceTask = Task { () -> Result<ReplaceMethod, SelectionError> in
            do throws(SelectionError) { return .success(try await service.replace(selection, with: "the result")) } catch {
                return .failure(error)
            }
        }
        await sleeper.waitFor(1)
        sleeper.advance()
        #expect(await replaceTask.value == .failure(.selectionChanged))
        #expect(clipboard.left == ["the result"])
        #expect(clipboard.text() == "the result")

        // Advance any sleeper waiters and verify nothing wipes out "the result".
        sleeper.advance()
        try await Task.sleep(for: .milliseconds(20))
        #expect(clipboard.text() == "the result")
        #expect(clipboard.historyPaused == clipboard.historyResumed)
    }
}

@Suite struct ReplacePlanTests {
    @Test func onlyNativeTextFieldsOutsideWebContentAreWritten() {
        func route(_ method: SelectionMethod = .accessibility, family: AppFamily = .native, bundleID: String? = "com.x",
                   range: Bool = true, role: String? = "AXTextArea", web: Bool = false, settable: Bool = true) -> ReplacePlan.Route {
            ReplacePlan.route(method: method, family: family, bundleID: bundleID, hasRange: range, role: role,
                              insideWebArea: web, selectedTextSettable: settable)
        }
        #expect(route() == .accessibility)
        #expect(route(role: "AXTextField") == .accessibility)
        #expect(route(role: "AXComboBox") == .accessibility)
        #expect(route(.textMarkers) == .paste)
        #expect(route(.copy) == .paste)
        #expect(route(family: .chromium) == .paste)
        #expect(route(family: .electron) == .paste)
        #expect(route(family: .java) == .paste)
        #expect(route(family: .terminal) == .paste)
        #expect(route(bundleID: "com.microsoft.Word") == .paste)
        #expect(route(bundleID: "com.apple.iWork.Keynote") == .paste)
        #expect(route(range: false) == .paste)
        #expect(route(role: "AXWebArea") == .paste)
        #expect(route(role: nil) == .paste)
        #expect(route(web: true) == .paste)
        #expect(route(settable: false) == .paste)
    }

    @Test func verdicts() {
        let range = SelectionRange(location: 6, length: 5)   // "world" in "Hello world"
        func verdict(_ replacement: String, before: Int? = 11, after: Int?, new: String?, old: String?,
                     selection: SelectionRange?) -> ReplaceVerification.Verdict {
            ReplaceVerification.verdict(original: "world", replacement: replacement, range: range, countBefore: before,
                                        countAfter: after, textAtNew: new, textAtOld: old, selectionAfter: selection)
        }
        // "Hello there!" written.
        #expect(verdict("there!", after: 12, new: "there!", old: "there", selection: SelectionRange(location: 12, length: 0)) == .replaced)
        // Nothing changed.
        #expect(verdict("there!", after: 11, new: nil, old: "world", selection: range) == .unchanged)
        // Shorter replacement that the old text starts with: the count tells.
        #expect(verdict("wor", after: 11, new: "wor", old: "world", selection: range) == .unchanged)
        #expect(verdict("wor", after: 9, new: "wor", old: nil, selection: SelectionRange(location: 9, length: 0)) == .replaced)
        // Same length: only the text tells.
        #expect(verdict("earth", after: 11, new: "earth", old: "earth", selection: range) == .replaced)
        #expect(verdict("earth", after: 11, new: "world", old: "world", selection: range) == .unchanged)
        // Something else happened.
        #expect(verdict("there!", after: 13, new: "THERE!", old: "THERE", selection: nil) == .unclear)
        // Without a count, the selection moving says it was written.
        #expect(verdict("there!", before: nil, after: nil, new: "there!", old: "there", selection: SelectionRange(location: 12, length: 0)) == .replaced)
        #expect(verdict("there!", before: nil, after: nil, new: "world", old: "world", selection: range) == .unchanged)
        // Line endings do not matter.
        #expect(verdict("a\nb", after: 9, new: "a\r\nb", old: nil, selection: nil) == .replaced)
    }
}

extension Result {
    var isSuccess: Bool { if case .success = self { true } else { false } }
}

