import CoreGraphics
import Foundation
@testable import FrogSelection
import Testing

/// The Accessibility read against fake elements: no real Accessibility call is made.
@Suite struct ReaderTests {
    let app = SelectionApp(pid: 4242, bundleID: "com.example.notes", name: "Notes")
    let screens = ScreenLayout(frames: [CGRect(x: 0, y: 0, width: 1440, height: 900)], primaryHeight: 900)
    /// Reads that fetch text; none may happen for a password field.
    let textReads: Set<String> = ["selectedText", "value", "substring", "markerString"]

    func read(_ ax: FakeAX, _ options: SelectionReader.Options = .init()) async -> SelectionRead {
        await SelectionReader(ax: ax).read(app: app, screens: screens, options: options)
    }

    @Test func aTextFieldSelectionHasItsTextPlaceAndFingerprint() async throws {
        let ax = FakeAX()
        let field = ax.focus(textField("The river bank is muddy.", selected: "river bank"))
        field.bounds = [SelectionRange(location: 4, length: 10): CGRect(x: 100, y: 200, width: 80, height: 18),
                        SelectionRange(location: 13, length: 1): CGRect(x: 172, y: 200, width: 8, height: 18)]
        let selection = try #require(await read(ax).selection)
        #expect(selection.text == "river bank")
        #expect(selection.method == .accessibility)
        #expect(selection.range == SelectionRange(location: 4, length: 10))
        #expect(selection.bounds == CGRect(x: 100, y: 682, width: 80, height: 18))
        #expect(selection.endBounds == CGRect(x: 172, y: 682, width: 8, height: 18))
        #expect(selection.bubbleAnchor == CGRect(x: 180, y: 682, width: 0, height: 18))
        #expect(selection.editable == .editable)
        #expect(selection.fingerprint == SelectionFingerprint(pid: 4242, element: ax.wrap(field)!.hashValue, location: 4,
                                                              length: 10, textHash: "river bank".hashValue))
        #expect(selection.context == nil, "Context only when asked for")
    }

    @Test func aPasswordFieldIsRefusedWithoutReadingItsText() async {
        let ax = FakeAX()
        let field = ax.focus(textField("hunter22", selected: "hunter22"))
        field.subrole = "AXSecureTextField"
        guard case .secure = await read(ax) else { Issue.record("not refused"); return }
        #expect(textReads.isDisjoint(with: ax.calls), "\(ax.calls)")
    }

    @Test func aCaretIsEmptyInATextAreaAndUnavailableInAWebArea() async {
        let ax = FakeAX()
        let area = ax.focus(Node(role: "AXTextArea"))
        area.value = "Some text"
        area.range = SelectionRange(location: 5, length: 0)
        guard case .empty = await read(ax) else { Issue.record("caret should be empty"); return }

        let web = FakeAX()
        let page = web.focus(Node(role: "AXWebArea"))
        page.range = SelectionRange(location: 5, length: 0)
        page.markerText = ""
        guard case .unavailable = await read(web) else { Issue.record("a caret in a web area is not empty to Frog"); return }
    }

    @Test func aWebAreaWithinEightParentsHoldsTheMarkers() async throws {
        let ax = FakeAX()
        let page = Node(role: "AXWebArea")
        page.markerText = "selected words"
        page.markerIndex = 120
        page.markerBounds = CGRect(x: 10, y: 100, width: 200, height: 20)
        page.markerLast = CGRect(x: 200, y: 100, width: 10, height: 20)
        var node = page
        for _ in 0..<7 { let child = Node(role: "AXGroup"); child.parent = node; node = child }
        let text = Node(role: "AXStaticText")
        text.parent = node
        ax.focus(text)
        let selection = try #require(await read(ax).selection)
        #expect(selection.text == "selected words")
        #expect(selection.method == .textMarkers)
        #expect(selection.element == ax.wrap(page))
        #expect(selection.fingerprint.location == 120)
        #expect(selection.bounds == CGRect(x: 10, y: 780, width: 200, height: 20))
        #expect(selection.editable == .readOnly)

        // Nine levels up is too far.
        let far = FakeAX()
        let top = Node(role: "AXWebArea")
        top.markerText = "x"
        var deep = top
        for _ in 0..<9 { let child = Node(role: "AXGroup"); child.parent = deep; deep = child }
        far.focus(deep)
        guard case .unavailable = await read(far) else { Issue.record("found too far up"); return }
    }

    @Test func aLongPageSelectionIsRefusedBeforeItsTextIsFetched() async {
        let ax = FakeAX()
        let page = ax.focus(Node(role: "AXWebArea"))
        page.markerText = String(repeating: "a", count: 50)
        page.markerLength = 50_000
        guard case .tooLong(50_000) = await read(ax, .init(maxCharacters: 4_000)) else { Issue.record("not refused"); return }
        #expect(!ax.calls.contains("markerString"))

        let field = FakeAX()
        field.focus(textField(String(repeating: "b", count: 5_000), selected: String(repeating: "b", count: 5_000)))
        guard case .tooLong(5_000) = await read(field, .init(maxCharacters: 4_000)) else { Issue.record("not refused"); return }
        #expect(textReads.isDisjoint(with: field.calls))
    }

    @Test func anAppThatContradictsItselfIsUnavailableWhenStrict() async throws {
        // Notes reports attachments in its value but not in its selected text: copying is safer.
        let ax = FakeAX()
        let field = ax.focus(textField("A \u{FFFC} picture", selected: "\u{FFFC} picture", role: "AXTextArea"))
        field.selectedTextOverride = " picture"
        guard case .unavailable = await read(ax) else { Issue.record("should fall back"); return }
        let loose = try #require(await read(ax, .init(strict: false)).selection)
        #expect(loose.text == " picture")
    }

    @Test func lineEndingsDoNotCountAsADisagreement() async throws {
        let ax = FakeAX()
        let field = ax.focus(textField("one\ntwo", selected: "one\ntwo", role: "AXTextArea"))
        field.selectedTextOverride = "one\r\ntwo"
        let selection = try #require(await read(ax).selection)
        #expect(selection.text == "one\r\ntwo")
    }

    @Test func textComesFromTheRangeOrASmallValueWhenSelectedTextIsMissing() async throws {
        let ax = FakeAX()
        let field = ax.focus(textField("Hello world", selected: "world"))
        field.answersSelectedText = false
        #expect(try #require(await read(ax).selection).text == "world")

        field.answersStringForRange = false
        #expect(try #require(await read(ax).selection).text == "world")

        field.answersCount = false
        // Without a count the whole value is never read: it could be a whole document.
        guard case .unavailable = await read(ax) else { Issue.record("read a value of unknown size"); return }
    }

    @Test func contextIsReadOnlyWhenAsked() async throws {
        let ax = FakeAX()
        let value = "First paragraph.\n\nThe river bank is muddy. It rained.\n\nLast one."
        ax.focus(textField(value, selected: "river bank", role: "AXTextArea"))
        let selection = try #require(await read(ax, .init(includeContext: true)).selection)
        #expect(selection.context == "The river bank is muddy. It rained.")
    }

    @Test func aTallSelectionIsPlacedByItsLastCharacter() async throws {
        let ax = FakeAX()
        let field = ax.focus(textField("abcdef", selected: "abcdef", role: "AXTextArea"))
        field.bounds = [SelectionRange(location: 0, length: 6): CGRect(x: 0, y: 0, width: 600, height: 800),
                        SelectionRange(location: 5, length: 1): CGRect(x: 50, y: 780, width: 8, height: 18)]
        let selection = try #require(await read(ax).selection)
        #expect(selection.bounds == CGRect(x: 50, y: 102, width: 8, height: 18))
    }

    @Test func noFocusedElementOrAnotherAppsElementIsUnavailable() async {
        let ax = FakeAX()
        guard case .unavailable = await read(ax) else { Issue.record("no focus"); return }
        let other = FakeAX(pid: 99)
        other.focus(textField("abc", selected: "b"))
        guard case .unavailable = await SelectionReader(ax: other).read(app: app, screens: screens) else {
            Issue.record("element of another app"); return
        }
    }

    @Test func editabilityFollowsRoleFlagsAndSettability() async {
        let ax = FakeAX()
        let field = textField("x", selected: "x")
        #expect(await SelectionReader.isEditable(ax.wrap(field)!, ax: ax))
        field.enabled = false
        #expect(!(await SelectionReader.isEditable(ax.wrap(field)!, ax: ax)))
        field.enabled = true
        field.subrole = "AXSecureTextField"
        #expect(!(await SelectionReader.isEditable(ax.wrap(field)!, ax: ax)))
        let terminal = Node(role: "AXTextArea")
        #expect(!(await SelectionReader.isEditable(ax.wrap(terminal)!, ax: ax)), "Terminal's scrollback is not settable")
        let label = Node(role: "AXStaticText")
        label.editable = true
        #expect(!(await SelectionReader.isEditable(ax.wrap(label)!, ax: ax)))
        let page = Node(role: "AXWebArea")
        page.editable = true
        #expect(await SelectionReader.isEditable(ax.wrap(page)!, ax: ax), "contenteditable")
    }

    @Test func theAddressComesFromTheDocumentOrTheWebAreaWithoutSecrets() async {
        let ax = FakeAX()
        let reader = SelectionReader(ax: ax)
        ax.window = Node(role: "AXWindow")
        ax.window?.document = URL(string: "file:///tmp/river.txt")
        #expect(await reader.address(of: nil, pid: 4242) == "file:///tmp/river.txt")
        ax.window?.document = nil
        let page = Node(role: "AXWebArea")
        page.url = URL(string: "https://user:pw@example.com/a?token=1#x")
        let text = Node(role: "AXStaticText")
        text.parent = page
        #expect(await reader.address(of: ax.wrap(text), pid: 4242) == "https://example.com/a")
    }
}

@Suite struct GeometryTests {
    let screens = ScreenLayout(frames: [CGRect(x: 0, y: 0, width: 1440, height: 900),
                                        CGRect(x: 0, y: 900, width: 1920, height: 1080)], primaryHeight: 900)

    @Test func accessibilityRectanglesFlipToCocoa() {
        #expect(AXGeometry.cocoaRect(CGRect(x: 100, y: 200, width: 80, height: 18), screens: screens)
                == CGRect(x: 100, y: 682, width: 80, height: 18))
        // A display above the primary one has negative Accessibility y.
        #expect(AXGeometry.cocoaRect(CGRect(x: 10, y: -500, width: 50, height: 20), screens: screens)
                == CGRect(x: 10, y: 1380, width: 50, height: 20))
        // A caret's zero width is kept.
        #expect(AXGeometry.cocoaRect(CGRect(x: 10, y: 10, width: 0, height: 16), screens: screens)?.width == 0)
    }

    @Test func nonsenseRectanglesAreDropped() {
        #expect(AXGeometry.cocoaRect(CGRect(x: 10, y: 10, width: 10, height: 0), screens: screens) == nil)
        #expect(AXGeometry.cocoaRect(CGRect(x: CGFloat.nan, y: 10, width: 10, height: 10), screens: screens) == nil)
        #expect(AXGeometry.cocoaRect(CGRect(x: 0, y: 0, width: 1e9, height: 10), screens: screens) == nil)
        #expect(AXGeometry.cocoaRect(CGRect(x: 5_000, y: 5_000, width: 10, height: 10), screens: screens) == nil)
        #expect(AXGeometry.cocoaRect(CGRect(origin: CGPoint(x: 10, y: 10), size: CGSize(width: -5, height: 10)),
                                     screens: screens) == nil)
    }

    @Test func anchorsPreferTheSelectionUnlessItIsTall() {
        let small = CGRect(x: 0, y: 0, width: 100, height: 40)
        let last = CGRect(x: 90, y: 0, width: 8, height: 18)
        #expect(SelectionAnchor.choose(union: small, last: last, screenHeight: 900) == small)
        #expect(SelectionAnchor.choose(union: CGRect(x: 0, y: 0, width: 100, height: 500), last: last, screenHeight: 900) == last)
        #expect(SelectionAnchor.choose(union: nil, last: last, screenHeight: 900) == last)
        #expect(SelectionAnchor.end(last, selection: small) == CGRect(x: 98, y: 0, width: 0, height: 40))
        #expect(SelectionAnchor.end(nil, selection: small) == nil)
    }

    @Test func theScreenShowingMostOfASelectionGivesItsHeight() {
        #expect(screens.height(showing: CGRect(x: 0, y: 1000, width: 10, height: 10)) == 1080)
        #expect(screens.height(showing: CGRect(x: 0, y: 100, width: 10, height: 10)) == 900)
        #expect(screens.height(showing: nil) == 900)
    }

    @Test func contextWindowsAreClamped() {
        #expect(ContextWindow.range(selection: SelectionRange(location: 10, length: 5), count: 100, margin: 20)
                == SelectionRange(location: 0, length: 35))
        #expect(ContextWindow.range(selection: SelectionRange(location: 90, length: 50), count: 100, margin: 20)
                == SelectionRange(location: 70, length: 30))
    }
}
