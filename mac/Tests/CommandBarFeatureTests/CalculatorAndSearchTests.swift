import XCTest
@testable import CommandBarFeature

/// The old app's search and calculator tests, kept as they were, plus the conversions the rebuild added.
final class CalculatorAndSearchTests: XCTestCase {
    func testSearchRanksTitlesAndPreservesStableTies() {
        let source = [SearchRecord(id: "1", title: "My notes", keywords: "café"), SearchRecord(id: "2", title: "Café"), SearchRecord(id: "3", title: "Cafe menu")]
        XCTAssertEqual(CommandSearch.results(source, query: "cafe").map(\.id), ["2", "3", "1"])
        XCTAssertEqual(CommandSearch.results(source, query: "menu cafe").map(\.id), ["3"])
        XCTAssertEqual(CommandSearch.results(source, query: "", limit: 1).map(\.id), ["1"])
    }
    func testApplicationsLeadOtherResultsThatMatchAsWellOrOneStepBetter() {
        let source = [
            SearchRecord(id: "clip", title: "code review notes", subtitle: "Clipboard"),
            SearchRecord(id: "command", title: "Code", subtitle: "Frog"),
            SearchRecord(id: "app", title: "Visual Studio Code", subtitle: "App", prominent: true),
            SearchRecord(id: "xcode", title: "Xcode", subtitle: "App", prominent: true),
            SearchRecord(id: "keyword", title: "Notes", subtitle: "App", keywords: "code", prominent: true)
        ]
        // An app whose name contains the query leads everything but an exact title; a keyword-only app gains nothing.
        XCTAssertEqual(CommandSearch.results(source, query: "code").map(\.id), ["command", "app", "xcode", "clip", "keyword"])
        XCTAssertEqual(CommandSearch.results(source, query: "xc").map(\.id), ["xcode"])
        let recent = [source[0]]
        XCTAssertEqual(CommandSearch.results(source, query: "co", preferred: recent).map(\.id), ["clip", "app", "xcode", "command", "keyword"])
    }
    func testCalculatorBoundsAndUnitDimensions() {
        XCTAssertEqual(QuickCalculation.result("(2 + 3) * 4"), "20")
        XCTAssertEqual(QuickCalculation.result("2^3^2"), "512")
        XCTAssertEqual(QuickCalculation.result("-2^2"), "-4")
        XCTAssertEqual(QuickCalculation.result("2^-2"), "0.25")
        XCTAssertEqual(QuickCalculation.result("25% * 200"), "50")
        XCTAssertEqual(QuickCalculation.result("1 mi to km"), "1.609344 km")
        XCTAssertEqual(QuickCalculation.result("0 c to f"), "32 f")
        for invalid in ["1/0", "1 +", "1 kg to km", "system('whoami')", String(repeating: "(", count: 1000)] { XCTAssertNil(QuickCalculation.result(invalid)) }
    }
    func testLargeSearchKeepsLateExactMatchesAheadOfBoundedStablePrefixes() {
        var source = (0..<2000).map { SearchRecord(id: "\($0)", title: "Café \($0)") }
        source.append(SearchRecord(id: "exact", title: "Café"))
        XCTAssertEqual(CommandSearch.results(source, query: "cafe", limit: 3).map(\.id), ["exact", "0", "1"])
        XCTAssertEqual(CommandSearch.results(source, query: "   ", limit: 2).map(\.id), ["0", "1"])
        XCTAssertTrue(CommandSearch.results(source, query: "cafe", limit: 0).isEmpty)
        XCTAssertTrue(CommandSearch.results(source, query: "cafe", limit: -1).isEmpty)
    }

    func testConversionsByNameGluedOrWithDegreeSigns() {
        XCTAssertEqual(QuickCalculation.result("12 miles to km"), "19.312128 km")
        XCTAssertEqual(QuickCalculation.result("12 miles in kilometres"), "19.312128 kilometres")
        XCTAssertEqual(QuickCalculation.result("12mi to km"), "19.312128 km")
        XCTAssertEqual(QuickCalculation.result("100 °F to °C"), "37.7777777778 °c")
        XCTAssertEqual(QuickCalculation.result("1 GB to MB"), "1000 mb")
        XCTAssertEqual(QuickCalculation.result("1 gib to mib"), "1024 mib")
        XCTAssertEqual(QuickCalculation.result("90 min to h"), "1.5 h")
        XCTAssertEqual(QuickCalculation.result("100 kmh to mph"), "62.1371192237 mph")
        XCTAssertEqual(QuickCalculation.result("100 km/h to m/s"), "27.7777777778 m/s")
        XCTAssertEqual(QuickCalculation.result("36 kmh = mps"), "10 mps")
        XCTAssertEqual(QuickCalculation.result("-40 °F to °C"), "-40 °c")
        XCTAssertEqual(QuickCalculation.result("100 m2 to ft2"), "1076.391041671 ft2")
        XCTAssertEqual(QuickCalculation.result("1,500 g to kg"), "1.5 kg")
        XCTAssertEqual(QuickCalculation.result("12 in to cm"), "30.48 cm")
        // Units of different kinds, unknown units and missing parts are no answer.
        for invalid in ["12 miles to kg", "12 kmh to kg", "12 parsecs to km", "miles to km", "12 miles", "12 to km", "to km", "nan m to km", "inf m to km"] {
            XCTAssertNil(QuickCalculation.result(invalid), invalid)
        }
    }

    func testArithmeticSignsAndPlainNumbers() {
        XCTAssertEqual(QuickCalculation.result("6 × 7"), "42")
        XCTAssertEqual(QuickCalculation.result("84 ÷ 2"), "42")
        XCTAssertEqual(QuickCalculation.result("1000 * 1000"), "1000000")
        XCTAssertEqual(QuickCalculation.result("1 - 1"), "0")
        XCTAssertEqual(QuickCalculation.result("-0 * 5"), "0")
        XCTAssertEqual(QuickCalculation.result("(-2)^2"), "4")
        XCTAssertEqual(QuickCalculation.result("20%"), "0.2")
        // Overflow, NaN, a number alone, a word or a version is no calculation.
        for text in ["42", "safari", "1.2.3", "", "   ", "١+١", "(-1)^0.5", "10^400"] { XCTAssertNil(QuickCalculation.result(text), text) }
        XCTAssertNil(QuickCalculation.result(String(repeating: "1+", count: 200) + "1"))
    }
}
