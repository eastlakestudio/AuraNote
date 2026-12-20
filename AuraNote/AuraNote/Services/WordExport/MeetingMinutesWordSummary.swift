import Foundation

extension MeetingMinutesWordDocument {
    /// Only the generated summary is Markdown. Speaker names and utterances are always literal text.
    static func summaryBlocks(_ source: String) -> String {
        guard let parsed = try? AttributedString(markdown: source), !parsed.characters.isEmpty else {
            return paragraph(run(source))
        }
        let topHeading = parsed.runs[\.presentationIntent].compactMap { intent, _ -> Int? in
            guard case .header(let level) = intent?.components.first?.kind else { return nil }
            return level
        }.min()
        var blocks: [String] = []
        var table: Table?
        for (intent, range) in parsed.runs[\.presentationIntent] {
            let context = intent?.components ?? []
            let content = parsed[range]
            if let cell = TableCell(context) {
                if table?.id != cell.tableID {
                    if let table { blocks.append(table.xml) }
                    table = Table(id: cell.tableID, columns: cell.columns)
                }
                table?.rows[cell.row, default: [:]][cell.column] = inlineRuns(content, bold: cell.row == 0)
            } else {
                if let finished = table {
                    blocks.append(finished.xml)
                    table = nil
                }
                var style: String?
                var prefix = ""
                var ordinal: Int?
                for component in context {
                    switch component.kind {
                    case .header(let level): style = level == topHeading ? "Heading2" : "Heading3"
                    case .listItem(let index): if ordinal == nil { ordinal = index }
                    case .orderedList where prefix.isEmpty: prefix = "\(ordinal ?? 1).  "
                    case .unorderedList where prefix.isEmpty: prefix = "•  "
                    default: break
                    }
                }
                blocks.append(paragraph((prefix.isEmpty ? "" : run(prefix)) + inlineRuns(content), style: style))
            }
        }
        if let table { blocks.append(table.xml) }
        return blocks.joined(separator: "\n")
    }

    private static func inlineRuns(_ text: AttributedSubstring, bold: Bool = false) -> String {
        var xml = ""
        for (link, range) in text.runs[\.link] {
            let linkedText = text[range]
            for span in linkedText.runs {
                let intent = span.inlinePresentationIntent ?? []
                var properties = ""
                if bold || intent.contains(.stronglyEmphasized) { properties += "<w:b/>" }
                if intent.contains(.emphasized) { properties += "<w:i/>" }
                if intent.contains(.strikethrough) { properties += "<w:strike/>" }
                let lineBreak = intent.contains(.lineBreak) || intent.contains(.softBreak)
                xml += run(lineBreak ? "\n" : String(text[span.range].characters), properties: properties)
            }
            if let link, link.absoluteString != String(linkedText.characters) {
                xml += run(" (\(link.absoluteString))")
            }
        }
        return xml
    }

    private struct TableCell {
        let tableID: Int
        let columns: Int
        let row: Int
        let column: Int

        init?(_ components: [PresentationIntent.IntentType]) {
            guard components.count >= 3,
                  case .tableCell(let column) = components[0].kind,
                  case .table(let columns) = components[2].kind else { return nil }
            switch components[1].kind {
            case .tableHeaderRow: row = 0
            case .tableRow(let index): row = index
            default: return nil
            }
            tableID = components[2].identity
            self.columns = columns.count
            self.column = column
        }
    }

    private struct Table {
        let id: Int
        let columns: Int
        var rows: [Int: [Int: String]] = [:]

        var xml: String {
            let width = pageTextWidth / max(columns, 1)
            let grid = String(repeating: #"<w:gridCol w:w="\#(width)"/>"#, count: columns)
            let borders = ["top", "left", "bottom", "right", "insideH", "insideV"].map {
                #"<w:\#($0) w:val="single" w:sz="4" w:color="D2D7DC"/>"#
            }.joined()
            let margins = ["top", "left", "bottom", "right"].map {
                #"<w:\#($0) w:w="90" w:type="dxa"/>"#
            }.joined()
            var xml = """
            <w:tbl><w:tblPr><w:tblW w:w="5000" w:type="pct"/><w:tblBorders>\(borders)</w:tblBorders>
            <w:tblCellMar>\(margins)</w:tblCellMar></w:tblPr><w:tblGrid>\(grid)</w:tblGrid>
            """
            for row in rows.keys.sorted() {
                xml += row == 0 ? "<w:tr><w:trPr><w:tblHeader/></w:trPr>" : "<w:tr>"
                let fill = row == 0 ? #"<w:shd w:val="clear" w:fill="EFF2F5"/>"# : ""
                for col in 0..<columns {
                    let cell = paragraph(rows[row]?[col] ?? "")
                    xml += #"<w:tc><w:tcPr><w:tcW w:w="\#(width)" w:type="dxa"/>\#(fill)</w:tcPr>\#(cell)</w:tc>"#
                }
                xml += "</w:tr>"
            }
            return xml + "</w:tbl>"
        }
    }
}
