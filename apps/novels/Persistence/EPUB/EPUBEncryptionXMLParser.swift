// swiftlint:disable trailing_comma
import Foundation

nonisolated struct EPUBEncryptionEntry: Sendable, Equatable {
    let algorithm: String
    let rawURI: String
}

/// Strict fail-closed XML parser for `META-INF/encryption.xml`.
/// Rejects empty/malformed XML, DTD/entity declarations, unexpected roots/elements,
/// missing or duplicate `EncryptionMethod`/`CipherReference`, and unknown algorithms.
final nonisolated class EPUBEncryptionXMLParser: NSObject, XMLParserDelegate {
    private static let containerNS = "urn:oasis:names:tc:opendocument:xmlns:container"
    private static let xmlencNS = "http://www.w3.org/2001/04/xmlenc#"
    private static let compressionNS = "http://www.idpf.org/2016/compression"

    private static let allowedFontObfuscationAlgorithms: Set<String> = [
        "http://www.idpf.org/2008/embedding",
        "http://ns.adobe.com/pdf/enc#RC",
    ]

    private enum ElementKind {
        case encryptionRoot
        case encryptedData
        case encryptionMethod
        case cipherData
        case cipherReference
        case encryptionProperties
        case encryptionProperty
        case compression
    }

    private var stack: [ElementKind] = []
    private var sawRoot = false
    private var failed = false

    private var currentAlgorithm: String?
    private var currentURI: String?
    private var sawCipherData = false
    private var sawEncryptionProperties = false
    private var entries: [EPUBEncryptionEntry] = []

    static func parse(_ data: Data) throws -> [EPUBEncryptionEntry] {
        let decoded = try decodeStrictOCFXML(data)
        guard decoded.range(of: "<!doctype", options: .caseInsensitive) == nil,
              decoded.range(of: "<!entity", options: .caseInsensitive) == nil
        else {
            throw EPUBError.drmProtected
        }
        let delegate = EPUBEncryptionXMLParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = true
        parser.shouldReportNamespacePrefixes = false
        parser.shouldResolveExternalEntities = false

        let ok = parser.parse()
        guard ok, !delegate.failed, delegate.sawRoot, delegate.stack.isEmpty, !delegate.entries.isEmpty else {
            throw EPUBError.drmProtected
        }
        return delegate.entries
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        guard !failed else {
            parser.abortParsing()
            return
        }
        let ns = namespaceURI ?? ""
        guard let parent = stack.last else {
            guard !sawRoot, ns == Self.containerNS, elementName == "encryption" else {
                fail(parser)
                return
            }
            sawRoot = true
            stack.append(.encryptionRoot)
            return
        }

        // swiftlint:disable switch_case_alignment
        switch parent {
            case .encryptionRoot:
                guard ns == Self.xmlencNS, elementName == "EncryptedData" else {
                    fail(parser)
                    return
                }
                currentAlgorithm = nil
                currentURI = nil
                sawCipherData = false
                sawEncryptionProperties = false
                stack.append(.encryptedData)

            case .encryptedData:
                handleEncryptedDataChild(
                    parser: parser,
                    elementName: elementName,
                    namespaceURI: ns,
                    attributes: attributeDict
                )

            case .cipherData:
                guard ns == Self.xmlencNS,
                      elementName == "CipherReference",
                      currentURI == nil,
                      let uri = attributeDict["URI"],
                      !uri.isEmpty
                else {
                    fail(parser)
                    return
                }
                currentURI = uri
                stack.append(.cipherReference)

            case .encryptionProperties:
                guard ns == Self.xmlencNS, elementName == "EncryptionProperty" else {
                    fail(parser)
                    return
                }
                stack.append(.encryptionProperty)

            case .encryptionProperty:
                guard ns == Self.compressionNS, elementName == "Compression" else {
                    fail(parser)
                    return
                }
                stack.append(.compression)

            case .encryptionMethod, .cipherReference, .compression:
                // Reject nested transforms, key material, or unexpected elements.
                fail(parser)
        }
        // swiftlint:enable switch_case_alignment
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        guard !failed, let ended = stack.popLast() else {
            fail(parser)
            return
        }
        if ended == .encryptedData {
            guard let algorithm = currentAlgorithm,
                  let rawURI = currentURI,
                  sawCipherData,
                  Self.allowedFontObfuscationAlgorithms.contains(algorithm)
            else {
                fail(parser)
                return
            }
            entries.append(EPUBEncryptionEntry(algorithm: algorithm, rawURI: rawURI))
            currentAlgorithm = nil
            currentURI = nil
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if string.contains(where: { !$0.isWhitespace }) {
            fail(parser)
        }
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        fail(parser)
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        failed = true
    }

    func parser(_ parser: XMLParser, validationErrorOccurred validationError: Error) {
        failed = true
    }

    func parser(
        _ parser: XMLParser,
        foundElementDeclarationWithName elementName: String,
        model: String
    ) {
        fail(parser)
    }

    func parser(
        _ parser: XMLParser,
        foundInternalEntityDeclarationWithName name: String,
        value: String?
    ) {
        fail(parser)
    }

    func parser(
        _ parser: XMLParser,
        foundExternalEntityDeclarationWithName name: String,
        publicID: String?,
        systemID: String?
    ) {
        fail(parser)
    }

    func parser(
        _ parser: XMLParser,
        foundUnparsedEntityDeclarationWithName name: String,
        publicID: String?,
        systemID: String?,
        notationName: String?
    ) {
        fail(parser)
    }

    func parser(
        _ parser: XMLParser,
        resolveExternalEntityName name: String,
        systemID: String?
    ) -> Data? {
        fail(parser)
        return nil
    }

    private func handleEncryptedDataChild(
        parser: XMLParser,
        elementName: String,
        namespaceURI: String,
        attributes: [String: String]
    ) {
        if namespaceURI == Self.xmlencNS, elementName == "EncryptionMethod" {
            guard currentAlgorithm == nil,
                  let algorithm = attributes["Algorithm"],
                  Self.allowedFontObfuscationAlgorithms.contains(algorithm)
            else {
                fail(parser)
                return
            }
            currentAlgorithm = algorithm
            stack.append(.encryptionMethod)
        } else if namespaceURI == Self.xmlencNS, elementName == "CipherData" {
            guard !sawCipherData else {
                fail(parser)
                return
            }
            sawCipherData = true
            stack.append(.cipherData)
        } else if namespaceURI == Self.xmlencNS, elementName == "EncryptionProperties" {
            guard !sawEncryptionProperties else {
                fail(parser)
                return
            }
            sawEncryptionProperties = true
            stack.append(.encryptionProperties)
        } else {
            fail(parser)
        }
    }

    private func fail(_ parser: XMLParser) {
        failed = true
        parser.abortParsing()
    }
}

private nonisolated extension EPUBEncryptionXMLParser {
    enum StrictEncoding {
        case utf8
        case utf16
    }

    /// Enforces EPUB OCF's UTF-8 / UTF-16-with-BOM encoding boundary and rejects mismatched XML prolog
    /// encodings or NUL bytes so the DTD preflight and Foundation `XMLParser` interpret identical text.
    static func decodeStrictOCFXML(_ data: Data) throws -> String {
        guard !data.isEmpty else {
            throw EPUBError.drmProtected
        }
        // Reject UTF-32 BOMs explicitly (FF FE 00 00 would otherwise look like a UTF-16LE BOM).
        if data.count >= 4 {
            let b0 = data[data.startIndex]
            let b1 = data[data.index(data.startIndex, offsetBy: 1)]
            let b2 = data[data.index(data.startIndex, offsetBy: 2)]
            let b3 = data[data.index(data.startIndex, offsetBy: 3)]
            if (b0 == 0x00 && b1 == 0x00 && b2 == 0xFE && b3 == 0xFF)
                || (b0 == 0xFF && b1 == 0xFE && b2 == 0x00 && b3 == 0x00)
            { // swiftlint:disable:this opening_brace
                throw EPUBError.drmProtected
            }
        }

        let decoded: String
        let detectedEncoding: StrictEncoding
        if data.count >= 2,
           (data[data.startIndex] == 0xFE && data[data.index(after: data.startIndex)] == 0xFF)
           || (data[data.startIndex] == 0xFF && data[data.index(after: data.startIndex)] == 0xFE)
        { // swiftlint:disable:this opening_brace
            guard data.count % 2 == 0,
                  let text = String(data: data, encoding: .utf16),
                  !text.unicodeScalars.contains(where: { $0.value == 0 })
            else {
                throw EPUBError.drmProtected
            }
            decoded = text
            detectedEncoding = .utf16
        } else {
            // Reject any NUL byte (blocks BOM-less UTF-16/UTF-32 and NUL-padded UTF-8).
            guard !data.contains(0),
                  let text = String(data: stripUTF8BOM(data), encoding: .utf8)
            else {
                throw EPUBError.drmProtected
            }
            decoded = text
            detectedEncoding = .utf8
        }

        try validateDeclaredEncodingIfPresent(in: decoded, expected: detectedEncoding)
        return decoded
    }

    static func validateDeclaredEncodingIfPresent(in xml: String, expected: StrictEncoding) throws {
        var trimmed = xml
        if trimmed.unicodeScalars.first == "\u{FEFF}" {
            trimmed.removeFirst()
        }
        guard trimmed.lowercased().hasPrefix("<?xml") else {
            return
        }
        guard let closeRange = trimmed.range(of: "?>") else {
            throw EPUBError.drmProtected
        }
        let prolog = String(trimmed[trimmed.startIndex ..< closeRange.lowerBound])
        guard prolog.range(of: "encoding", options: .caseInsensitive) != nil else {
            return
        }
        guard let regex = try? NSRegularExpression(
            pattern: "encoding\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)')",
            options: [.caseInsensitive]
        ),
            let match = regex.firstMatch(in: prolog, range: NSRange(prolog.startIndex..., in: prolog))
        else {
            throw EPUBError.drmProtected
        }
        let valueRange = match.range(at: 1).location != NSNotFound ? match.range(at: 1) : match.range(at: 2)
        guard let swiftRange = Range(valueRange, in: prolog) else {
            throw EPUBError.drmProtected
        }
        let declared = prolog[swiftRange].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let allowed: Set<String> = expected == .utf8 ? ["utf-8"] : ["utf-16", "utf-16be", "utf-16le"]
        guard allowed.contains(declared) else {
            throw EPUBError.drmProtected
        }
    }
}

// swiftlint:enable trailing_comma
