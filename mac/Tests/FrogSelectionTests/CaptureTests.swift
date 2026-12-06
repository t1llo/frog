import CoreGraphics
import Foundation
import FrogPasteboard
@testable import FrogSelection
import Testing

/// Capture: Accessibility first, then Copy with the clipboard put back.
@Suite struct CaptureTests {
    let ax = FakeAX()
    let system = FakeSystem()
    let clipboard = FakeClipboard()

    func service() -> LiveSelectionService {
        let clipboard = clipboard
        return LiveSelectionService(ax: ax, clipboard: clipboard, system: system,
                                    sleep: { _ in clipboard.tick() })
    }

    func capture(_ options: CaptureOptions = .standard) async -> Result<Selection, SelectionError> {
        do throws(SelectionError) {
            return .success(try await service().capture(options))
        } catch {
            return .failure(error)
        }
    }

    func error(_ options: CaptureOptions = .standard) async -> SelectionError? {
        if case .failure(let error) = await capture(options) { return error }
        return nil
    }

    @Test func refusesWithoutAccessibilityOrAnotherApp() async {
        ax.trusted = false
        #expect(await error() == .notTrusted)
        ax.trusted = true
        system.front = SelectionApp(pid: 1, bundleID: "xyz.beffa.frog")
        #expect(await error() == .noApp)
        system.front = nil
        #expect(await error() == .noApp)
    }

    @Test func waitsForTheShortcutKeysToBeLetGo() async throws {
        ax.focus(textField("Hello world", selected: "world"))
        system.heldAnswers = [true, true, true]
        let selection = try await capture().get()
        #expect(selection.text == "world")
        #expect(system.heldAnswers.isEmpty)

        system.heldAnswers = Array(repeating: true, count: 200)
        #expect(await error() == .modifiersHeld)
        #expect(clipboard.copies.isEmpty)
    }

    @Test func accessibilityFirstLeavesTheClipboardAlone() async throws {
        ax.focus(textField("Hello world", selected: "world"))
        clipboard.answer = .text("copied")
        let before = clipboard.changeCount
        let selection = try await capture().get()
        #expect(selection.method == .accessibility)
        #expect(selection.target.windowID == 7)
        #expect(clipboard.copies.isEmpty)
        #expect(clipboard.changeCount == before)
    }

    @Test func aPasswordFieldIsNeverCopiedEither() async {
        let field = ax.focus(textField("hunter22", selected: "hunter22"))
        field.subrole = "AXSecureTextField"
        clipboard.answer = .text("hunter22")
        #expect(await error() == .secureField)
        #expect(clipboard.copies.isEmpty)
    }

    @Test func aCaretIsNoSelectionAndIsNotCopied() async {
        let field = ax.focus(textField("Hello", selected: "Hello"))
        field.range = SelectionRange(location: 2, length: 0)
        clipboard.answer = .text("whole line")
        #expect(await error() == .noSelection)
        #expect(clipboard.copies.isEmpty)
    }

    @Test func tooLongIsRefusedBeforeReading() async {
        ax.focus(textField("Hello world", selected: "Hello world"))
        #expect(await error(CaptureOptions(maxCharacters: 5)) == .tooLong(11))
    }

    @Test func anAppThatHidesItsSelectionIsCopiedAndTheClipboardPutBack() async throws {
        // Chrome: no focused element Accessibility shows.
        let original = clipboard.current
        clipboard.answer = .text("hidden text", after: 3)
        let selection = try await capture().get()
        #expect(selection.text == "hidden text")
        #expect(selection.method == .copy)
        #expect(selection.editable == .unknown)
        #expect(selection.bounds == nil)
        #expect(clipboard.copies.count == 1)
        #expect(clipboard.current == original, "the person's clipboard is back")
        #expect(clipboard.restores.count == 1 && clipboard.restores[0].done)
        #expect(clipboard.historyPaused == 1 && clipboard.historyResumed == 1)
    }

    @Test func copyingIsOnlyAFallbackWhenAllowed() async {
        clipboard.answer = .text("hidden text")
        #expect(await error(CaptureOptions(allowCopy: false)) == .unreadable)
        #expect(clipboard.copies.isEmpty)
    }

    @Test func aContradictingAppIsCopied() async throws {
        let field = ax.focus(textField("A \u{FFFC} picture", selected: "\u{FFFC} picture", role: "AXTextArea"))
        field.selectedTextOverride = " picture"
        clipboard.answer = .text("\u{FFFC} picture")
        let selection = try await capture().get()
        #expect(selection.method == .copy)
        #expect(selection.editable == .editable, "the focused text area takes typing")
        #expect(selection.element == ax.wrap(field))
    }

    @Test func aTerminalsCopiedSelectionIsReadOnly() async throws {
        system.front = SelectionApp(pid: 4242, bundleID: "com.apple.Terminal", family: .terminal)
        clipboard.answer = .text("ls -la")
        let selection = try await capture().get()
        #expect(selection.editable == .readOnly)
    }

    @Test func theAppChangingDuringTheCopyFails() async {
        clipboard.answer = .text("text")
        let system = system
        clipboard.onCopy = { system.front = SelectionApp(pid: 77, bundleID: "com.other") }
        #expect(await error() == .appChanged)
    }
}

/// The Copy fallback itself.
@Suite struct CopierTests {
    let system = FakeSystem()
    let clipboard = FakeClipboard()
    let target = PasteTarget(pid: 4242, bundleID: "com.google.Chrome")

    func copier(lateWatch: Duration = .seconds(5)) -> SelectionCopier {
        let clipboard = clipboard
        return SelectionCopier(clipboard: clipboard, system: system,
                               timing: .init(poll: .milliseconds(20), attempts: 60, lateWatch: lateWatch),
                               sleep: { _ in clipboard.tick() })
    }

    func copy(_ copier: SelectionCopier) async -> Result<String, SelectionError> {
        do throws(SelectionError) { return .success(try await copier.copy(from: target)) } catch { return .failure(error) }
    }

    @Test func anAppThatClearsFirstAndWritesLaterIsWaitedFor() async throws {
        let original = clipboard.current
        clipboard.answer = .clearsThenText("late text", after: 10)
        #expect(try await copy(copier()).get() == "late text")
        #expect(clipboard.current == original)
    }

    @Test func secretCopiesAreNeverReturned() async {
        let original = clipboard.current
        clipboard.answer = .text("hunter22", extra: [(PasteboardType.concealed, Data())])
        #expect(await copy(copier()) == .failure(.secureField))
        #expect(clipboard.current == original)
    }

    @Test func aCopyWithoutTextIsRefusedAndPutBack() async {
        let original = clipboard.current
        clipboard.answer = .noText
        #expect(await copy(copier()) == .failure(.copiedNoText))
        #expect(clipboard.current == original)
    }

    @Test func vsCodesWholeLineCopyIsNoSelection() async {
        let original = clipboard.current
        let marker = Data(#"{"version":1,"isFromEmptySelection":true,"multicursorText":null,"mode":"swift"}"#
            .data(using: .utf16LittleEndian)!)
        clipboard.answer = .text("let x = 1\n", extra: [(CopyMarkers.chromiumCustomData, marker)])
        #expect(await copy(copier()) == .failure(.noSelection))
        #expect(clipboard.current == original)

        let selected = Data(#"{"version":1,"isFromEmptySelection":false}"#.utf8)
        clipboard.answer = .text("x", extra: [(CopyMarkers.vsCodeEditorData, selected)])
        #expect(await copy(copier()) == .success("x"))
    }

    @Test func aRestoreWaitingFromAPasteIsTakenOverSoThePersonsClipboardComesBack() async throws {
        let persons = PasteboardContents(items: [PasteboardItem([(PasteboardType.string, Data("mine".utf8))])])
        clipboard.copy("Frog's last result")
        clipboard.pendingOriginal = persons
        clipboard.answer = .text("selection")
        #expect(try await copy(copier()).get() == "selection")
        #expect(clipboard.current == persons)
    }

    @Test func somethingCopiedMeanwhileWins() async throws {
        clipboard.answer = .text("selection")
        let clipboard = clipboard
        // The person copies right after the app answered, before the restore.
        clipboard.onTextRead = { clipboard.copy("the person's new copy") }
        #expect(await copy(copier()) == .success("selection"))
        #expect(clipboard.restores.last?.done == false)
        #expect(clipboard.text() == "the person's new copy")
    }

    @Test func aFailedCopyStillPutsBackARestoreItTookOver() async {
        let persons = PasteboardContents(items: [PasteboardItem([(PasteboardType.string, Data("mine".utf8))])])
        clipboard.pendingOriginal = persons
        clipboard.answer = .fails(.passwordField)
        #expect(await copy(copier()) == .failure(.secureField))
        #expect(clipboard.current == persons)
        clipboard.answer = .fails(.secureInput)
        #expect(await copy(copier()) == .failure(.copyFailed(.secureInput)))
    }

    @Test func aLateAnswerIsUndone() async throws {
        let original = clipboard.current
        clipboard.answer = .text("late", after: 80)   // after the 60 polls
        let copier = copier()
        #expect(await copy(copier) == .failure(.nothingCopied))
        #expect(clipboard.text() == "person's clipboard")
        let watch = try #require(await copier.pendingLateCopyWatch)
        #expect(await watch.value)
        #expect(clipboard.current == original)
    }

    @Test func aLateChangeAfterThePersonTypedIsTheirs() async throws {
        clipboard.answer = .text("late", after: 80)
        let copier = copier()
        #expect(await copy(copier) == .failure(.nothingCopied))
        system.typeSomething()
        let watch = try #require(await copier.pendingLateCopyWatch)
        #expect(await watch.value == false)
        #expect(clipboard.text() == "late")
    }

    @Test func aNewCopyCancelsTheLastLateWatch() async throws {
        clipboard.answer = .nothing
        let copier = copier(lateWatch: .seconds(60))
        #expect(await copy(copier) == .failure(.nothingCopied))
        let first = try #require(await copier.pendingLateCopyWatch)
        clipboard.answer = .text("now")
        #expect(await copy(copier) == .success("now"))
        #expect(first.isCancelled)
    }
}
