import Foundation

enum MeetingMinutesWordDocument {
    private static let wordNamespace = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
    private static let relationshipNamespace = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    private static let packageRelationships = "http://schemas.openxmlformats.org/package/2006/relationships"
    static let pageTextWidth = 9026 // A4 width in twips, with one-inch side margins.

    static func data(for report: MeetingMinutesReport) throws -> Data {
        let parts = [
            ("[Content_Types].xml", contentTypes),
            ("_rels/.rels", relationships(type: "officeDocument", target: "word/document.xml")),
            ("word/_rels/document.xml.rels", relationships(type: "styles", target: "styles.xml")),
            ("word/styles.xml", styles),
            ("word/document.xml", document(for: report))
        ]
        return try DocxZipArchiveWriter.buildArchive(entries: parts.map { .init(path: $0.0, data: Data($0.1.utf8)) })
    }

    private static func document(for report: MeetingMinutesReport) -> String {
        func heading(_ section: MeetingMinutesReport.Section) -> String {
            paragraph(run(report.exportHeading(section)), style: "Heading1")
        }
        var body = [paragraph(run(report.title), style: "Title")]
        if let summary = report.summary {
            body += [heading(.summary), summaryBlocks(summary)]
        }
        body.append(heading(.minutes))
        for turn in report.turns {
            body.append(paragraph(run(turn.speaker), style: "Speaker"))
            body.append(paragraph(run(turn.text)))
        }
        body.append(heading(.transcript))
        for utterance in report.utterances {
            let time = run("[\(utterance.timeRange)]  ", properties: #"<w:color w:val="525963"/>"#)
            let speaker = run(utterance.speaker + "  ", properties: "<w:b/>")
            body.append(paragraph(time + speaker + run(utterance.original)))
        }
        return """
        <w:document xmlns:w="\(wordNamespace)"><w:body>
        \(body.joined(separator: "\n"))
        <w:sectPr><w:pgSz w:w="11906" w:h="16838"/><w:pgMar w:top="1200" w:right="1440" w:bottom="1200" w:left="1440"/></w:sectPr>
        </w:body></w:document>
        """
    }

    static func paragraph(_ runs: String, style: String? = nil) -> String {
        let format = style.map { #"<w:pPr><w:pStyle w:val="\#($0)"/></w:pPr>"# } ?? ""
        return "<w:p>\(format)\(runs)</w:p>"
    }

    static func run(_ text: String, properties: String = "") -> String {
        let format = properties.isEmpty ? "" : "<w:rPr>\(properties)</w:rPr>"
        let open = #"<w:t xml:space="preserve">"#
        var value = ""
        value.reserveCapacity(text.utf8.count)
        for scalar in text.replacingOccurrences(of: "\r\n", with: "\n").unicodeScalars {
            switch scalar {
            case "&": value += "&amp;"
            case "<": value += "&lt;"
            case ">": value += "&gt;"
            case "\n", "\r": value += "</w:t><w:br/>\(open)"
            case "\t": value += "</w:t><w:tab/>\(open)"
            default:
                if scalar.value >= 0x20 && scalar.value != 0xFFFE && scalar.value != 0xFFFF {
                    value.unicodeScalars.append(scalar)
                }
            }
        }
        return "<w:r>\(format)\(open)\(value)</w:t></w:r>"
    }

    private static func relationships(type: String, target: String) -> String {
        """
        <Relationships xmlns="\(packageRelationships)">
          <Relationship Id="rId1" Type="\(relationshipNamespace)/\(type)" Target="\(target)"/>
        </Relationships>
        """
    }

    private static let contentTypes = """
    <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
      <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
      <Default Extension="xml" ContentType="application/xml"/>
      <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
      <Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>
    </Types>
    """

    private static let styles: String = {
        func style(_ id: String, _ name: String, size: Int, before: Int, after: Int, outline: Int? = nil) -> String {
            let level = outline.map { #"<w:outlineLvl w:val="\#($0)"/>"# } ?? ""
            return """
            <w:style w:type="paragraph" w:styleId="\(id)"><w:name w:val="\(name)"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:qFormat/>
              <w:pPr><w:keepNext/><w:keepLines/><w:spacing w:before="\(before)" w:after="\(after)"/>\(level)</w:pPr>
              <w:rPr><w:b/><w:bCs/><w:sz w:val="\(size)"/><w:szCs w:val="\(size)"/></w:rPr>
            </w:style>
            """
        }
        return """
        <w:styles xmlns:w="\(wordNamespace)">
          <w:docDefaults><w:rPrDefault><w:rPr>
            <w:rFonts w:ascii="Arial" w:hAnsi="Arial" w:eastAsia="PingFang SC"/><w:sz w:val="22"/><w:szCs w:val="22"/>
          </w:rPr></w:rPrDefault><w:pPrDefault><w:pPr><w:widowControl/><w:spacing w:after="100" w:line="288" w:lineRule="auto"/></w:pPr></w:pPrDefault></w:docDefaults>
          <w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/><w:qFormat/></w:style>
          \(style("Title", "Title", size: 40, before: 0, after: 180))
          \(style("Heading1", "heading 1", size: 30, before: 240, after: 100, outline: 0))
          \(style("Heading2", "heading 2", size: 26, before: 140, after: 80, outline: 1))
          \(style("Heading3", "heading 3", size: 24, before: 100, after: 60, outline: 2))
          \(style("Speaker", "Speaker", size: 22, before: 70, after: 30))
        </w:styles>
        """
    }()
}
