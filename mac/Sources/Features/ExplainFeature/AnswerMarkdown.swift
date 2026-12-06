import Foundation
import FrogKit
import SwiftUI

/// One block of an answer's Markdown rendering: paragraphs, headings, lists, quotes, code blocks and tables.
struct AnswerMarkdownBlock: Equatable, Identifiable, Sendable {
    enum Kind: Equatable, Sendable {
        case paragraph
        case heading(level: Int)
        case code
        case rule
        /// Rows of cells. The first row is the table's header.
        case table([[AttributedString]])
    }

    let id: Int
    var kind: Kind
    var text = AttributedString()
    /// The bullet or number of a list item, on the first block of the item only.
    var marker: String?
    /// The number of lists the block is nested in.
    var listDepth = 0
    var quoted = false
}

enum AnswerMarkdownParser {
    static func blocks(_ markdown: String) -> [AnswerMarkdownBlock] {
        guard !markdown.isEmpty else { return [] }
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .full,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        guard let read = try? AttributedString(markdown: markdown, options: options) else {
            return [AnswerMarkdownBlock(id: 0, kind: .paragraph, text: AttributedString(markdown))]
        }
        let parsed = keepingLineBreaks(read)
        var blocks: [AnswerMarkdownBlock] = []
        var markedItems = Set<Int>()
        var openTable: (table: Int, row: Int)?
        for (intent, range) in parsed.runs[\.presentationIntent] {
            var text = AttributedString(parsed[range])
            while text.characters.last?.isNewline == true { text.characters.removeLast() }
            var block = AnswerMarkdownBlock(id: blocks.count, kind: .paragraph, text: text)
            var item: (identity: Int, ordinal: Int)?
            var ordered: Bool?
            var cell: (table: Int?, row: Int?, column: Int) = (nil, nil, 0)
            for component in intent?.components ?? [] {
                switch component.kind {
                case .header(let level): block.kind = .heading(level: level)
                case .codeBlock: block.kind = .code
                case .thematicBreak: block.kind = .rule
                case .blockQuote: block.quoted = true
                case .listItem(let ordinal): if item == nil { item = (component.identity, ordinal) }
                case .orderedList, .unorderedList:
                    block.listDepth += 1
                    if item != nil, ordered == nil { ordered = component.kind == .orderedList }
                case .tableCell(let column): cell.column = column
                case .tableHeaderRow, .tableRow: cell.row = component.identity
                case .table: cell.table = component.identity
                default: break
                }
            }
            if let item, markedItems.insert(item.identity).inserted {
                block.marker = ordered == true ? "\(item.ordinal)." : "•"
            }
            guard let table = cell.table, let row = cell.row else {
                blocks.append(block)
                openTable = nil
                continue
            }
            if let last = blocks.indices.last, openTable?.table == table, case .table(var rows) = blocks[last].kind {
                if openTable?.row != row { rows.append([]) }
                rows[rows.count - 1] += Array(repeating: AttributedString(), count: max(0, cell.column - rows[rows.count - 1].count)) + [text]
                blocks[last].kind = .table(rows)
            } else {
                block.kind = .table([Array(repeating: AttributedString(), count: cell.column) + [text]])
                block.text = AttributedString()
                blocks.append(block)
            }
            openTable = (table, row)
        }
        return blocks
    }

    private static func keepingLineBreaks(_ text: AttributedString) -> AttributedString {
        var kept = AttributedString(), copied = text.startIndex
        for (intent, range) in text.runs[\.inlinePresentationIntent] {
            guard var intent, intent.contains(.softBreak) else { continue }
            intent.remove(.softBreak)
            intent.insert(.lineBreak)
            var lineBreak = AttributedString(text[range])
            lineBreak.characters.replaceSubrange(lineBreak.startIndex..<lineBreak.endIndex, with: "\n")
            lineBreak.inlinePresentationIntent = intent
            kept += text[copied..<range.lowerBound]
            kept += lineBreak
            copied = range.upperBound
        }
        kept += text[copied...]
        return kept
    }
}

/// Renders an answer as structured Markdown blocks: compact list spacing and clear separation between paragraphs.
struct AnswerMarkdownView: View {
    let text: String

    var body: some View {
        let blocks = AnswerMarkdownParser.blocks(text)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(blocks.enumerated()), id: \.element.id) { index, block in
                AnswerMarkdownBlockView(block: block)
                    .padding(.top, index == 0 ? 0 : Self.space(after: blocks[index - 1], before: block))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    static func space(after previous: AnswerMarkdownBlock, before block: AnswerMarkdownBlock) -> CGFloat {
        switch (previous.listDepth > 0, block.listDepth > 0) {
        case (true, true): FrogStyle.space4
        case (true, false): FrogStyle.space12
        default: FrogStyle.space6
        }
    }
}

private struct AnswerMarkdownBlockView: View {
    let block: AnswerMarkdownBlock

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if block.listDepth > 0 {
                Text(block.marker ?? "").monospacedDigit().foregroundStyle(FrogStyle.muted)
                    .frame(minWidth: 20, alignment: .trailing)
                    .padding(.leading, CGFloat(block.listDepth - 1) * 20)
            }
            content
        }
        .padding(.leading, block.quoted ? 10 : 0)
        .overlay(alignment: .leading) {
            if block.quoted { Rectangle().fill(FrogStyle.border).frame(width: 2) }
        }
    }

    @ViewBuilder private var content: some View {
        switch block.kind {
        case .paragraph:
            Text(block.text).foregroundStyle(block.quoted ? FrogStyle.muted : FrogStyle.ink)
        case .heading(let level):
            Text(block.text).font(level <= 2 ? FrogType.title : FrogType.section)
                .accessibilityAddTraits(.isHeader)
        case .code:
            Text(block.text).font(FrogType.mono).padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(FrogStyle.inset, in: RoundedRectangle(cornerRadius: FrogStyle.controlRadius))
        case .rule:
            Rectangle().fill(FrogStyle.border).frame(height: 1).frame(maxWidth: .infinity)
        case .table(let rows):
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 6) {
                ForEach(rows.indices, id: \.self) { row in
                    GridRow {
                        ForEach(rows[row].indices, id: \.self) { column in
                            Text(rows[row][column]).fontWeight(row == 0 ? .semibold : nil)
                        }
                    }
                }
            }
        }
    }
}
