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
        guard !data.isEmpty else {
            throw EPUBError.drmProtected
        }
        let delegate = EPUBEncryptionXMLParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = true
        parser.shouldReportNamespacePrefixes = false
        parser.shouldResolveExternalEntities = false

        let ok = parser.parse()
        guard ok, !delegate.failed, delegate.sawRoot, delegate.stack.isEmpty else {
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

// swiftlint:enable trailing_comma
