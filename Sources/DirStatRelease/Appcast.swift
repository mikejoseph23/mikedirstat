import Foundation

/// Release notes for one version, as Sparkle's window shows them.
public struct ReleaseNotes: Equatable, Sendable {
    public enum Format: String, Sendable { case markdown, html }
    public var format: Format
    public var text: String

    public init(format: Format, text: String) {
        self.format = format
        self.text = text
    }

    /// `release-notes/<version>.md` or `.html`, by extension.
    public static func load(from url: URL) throws -> ReleaseNotes {
        let text = try String(contentsOf: url, encoding: .utf8)
        switch url.pathExtension.lowercased() {
        case "md", "markdown": return ReleaseNotes(format: .markdown, text: text)
        case "html", "htm": return ReleaseNotes(format: .html, text: text)
        default: throw AppcastError.invalid("release notes must be .md or .html: \(url.lastPathComponent)")
        }
    }
}

public enum AppcastError: Error, Equatable, CustomStringConvertible {
    case invalid(String)
    public var description: String {
        switch self { case .invalid(let m): return m }
    }
}

/// The one-item appcast this app publishes (the latest release only).
public struct AppcastItem: Equatable, Sendable {
    public var productName: String
    /// `CFBundleShortVersionString`.
    public var shortVersion: String
    /// `CFBundleVersion`; what Sparkle compares.
    public var build: String
    public var minimumSystemVersion: String
    public var enclosureURL: String
    public var length: Int
    public var edSignature: String
    public var releaseNotes: ReleaseNotes
    public var pubDate: Date

    public init(productName: String, shortVersion: String, build: String, minimumSystemVersion: String,
                enclosureURL: String, length: Int, edSignature: String, releaseNotes: ReleaseNotes, pubDate: Date) {
        self.productName = productName
        self.shortVersion = shortVersion
        self.build = build
        self.minimumSystemVersion = minimumSystemVersion
        self.enclosureURL = enclosureURL
        self.length = length
        self.edSignature = edSignature
        self.releaseNotes = releaseNotes
        self.pubDate = pubDate
    }
}

public enum Appcast {
    public static let sparkleNamespace = "http://www.andymatuschak.org/xml-namespaces/sparkle"
    public static let feedFileName = "appcast.xml"

    /// `PUBLIC_BASE_URL` plus a file name, with exactly one slash between.
    public static func url(base: String, file: String) -> String {
        var b = base
        while b.hasSuffix("/") { b.removeLast() }
        return b + "/" + file
    }

    public static func feedURL(base: String) -> String { url(base: base, file: feedFileName) }

    public static func render(_ item: AppcastItem, base: String) -> String {
        let feed = feedURL(base: base)
        let formatAttr = item.releaseNotes.format == .markdown ? " sparkle:format=\"markdown\"" : ""
        return """
        <?xml version="1.0" encoding="utf-8"?>
        <rss version="2.0" xmlns:sparkle="\(sparkleNamespace)">
          <channel>
            <title>\(escape(item.productName))</title>
            <link>\(escape(feed))</link>
            <description>\(escape(item.productName)) updates</description>
            <language>en</language>
            <item>
              <title>\(escape(item.productName)) \(escape(item.shortVersion))</title>
              <pubDate>\(rfc822(item.pubDate))</pubDate>
              <sparkle:version>\(escape(item.build))</sparkle:version>
              <sparkle:shortVersionString>\(escape(item.shortVersion))</sparkle:shortVersionString>
              <sparkle:minimumSystemVersion>\(escape(item.minimumSystemVersion))</sparkle:minimumSystemVersion>
              <description\(formatAttr)>\(cdata(item.releaseNotes.text))</description>
              <enclosure url="\(escape(item.enclosureURL))" length="\(item.length)" type="application/octet-stream" sparkle:edSignature="\(escape(item.edSignature))" />
            </item>
          </channel>
        </rss>

        """
    }

    /// XML text and attribute escaping.
    public static func escape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for c in s {
            switch c {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&apos;"
            default: out.append(c)
            }
        }
        return out
    }

    /// A CDATA section that survives a literal `]]>` in the text.
    public static func cdata(_ s: String) -> String {
        "<![CDATA[" + s.replacingOccurrences(of: "]]>", with: "]]]]><![CDATA[>") + "]]>"
    }

    static func rfc822(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        return f.string(from: date)
    }

    // MARK: Parsing

    public struct Parsed: Equatable, Sendable {
        public var itemCount: Int
        public var shortVersion: String?
        public var build: String?
        public var minimumSystemVersion: String?
        public var releaseNotes: String?
        public var releaseNotesFormat: String?
        public var enclosureURL: String?
        public var length: String?
        public var edSignature: String?
        public var enclosureType: String?
    }

    public static func parse(_ data: Data) throws -> Parsed {
        let delegate = ParserDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse(), delegate.sawRSS else {
            let why = parser.parserError.map { "\($0)" } ?? "not an RSS feed"
            throw AppcastError.invalid("appcast is not well-formed XML: \(why)")
        }
        return delegate.result
    }
}

private final class ParserDelegate: NSObject, XMLParserDelegate {
    var result = Appcast.Parsed(itemCount: 0)
    var sawRSS = false
    private var inItem = false
    private var current: String?
    private var text = ""

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String] = [:]) {
        if name == "rss" { sawRSS = true }
        if name == "item" {
            result.itemCount += 1
            inItem = true
        }
        guard inItem, result.itemCount == 1 else { return }
        current = name
        text = ""
        if name == "enclosure" {
            result.enclosureURL = attributes["url"]
            result.length = attributes["length"]
            result.edSignature = attributes["sparkle:edSignature"]
            result.enclosureType = attributes["type"]
        }
        if name == "description" { result.releaseNotesFormat = attributes["sparkle:format"] ?? "html" }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, foundCDATA block: Data) {
        text += String(decoding: block, as: UTF8.self)
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if name == "item" { inItem = false }
        guard inItem, result.itemCount == 1, current == name else { return }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch name {
        case "sparkle:version": result.build = value
        case "sparkle:shortVersionString": result.shortVersion = value
        case "sparkle:minimumSystemVersion": result.minimumSystemVersion = value
        case "description": result.releaseNotes = text
        default: break
        }
        current = nil
    }
}
