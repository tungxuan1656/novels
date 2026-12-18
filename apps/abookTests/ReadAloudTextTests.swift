@testable import abook
import Foundation
import Testing

struct ReadAloudTextTests {
    @Test func blockBoundariesDoNotChangeFlatProjection() throws {
        let heading = "<h1>Chapter 1</h1> <p>Hello <em>there</em><br>Next line</p>"
        let list = "<ul><li>First</li><li>Second</li></ul>"
        let raw = Data((heading + list).utf8)
        let flat = EPUBTextProjection.projectPreparedHTML(raw)
        let blocks = EPUBTextProjection.projectPreparedHTML(raw, preserveBlocks: true)
        #expect(flat == "Chapter 1 Hello there Next line First Second")
        #expect(blocks == "Chapter 1\nHello there\nNext line\nFirst\nSecond")
        #expect(try ReadAloudText.rows(from: blocks) == ["Chapter 1", "Hello there", "Next line", "First", "Second"])
    }

    @Test func oversizedSentenceKeepsEveryWordInOrder() throws {
        let word = "Ti\u{1EBF}ng"
        let text = Array(repeating: word, count: 300).joined(separator: " ")
        let rows = try ReadAloudText.rows(from: text)
        #expect(rows.count > 1)
        #expect(rows.allSatisfy { $0.utf8.count <= ReadAloudText.maxClipBytes })
        #expect(rows.joined(separator: " ") == text)
        #expect(try ReadAloudText.rows(from: "!\n\n...\n") == [])
    }

    @Test func oversizedChapterIsRejected() {
        let text = String(repeating: "a", count: ReadAloudText.maxTextBytes + 1)
        #expect(throws: ReadAloudText.PreparationError.tooLarge) {
            try ReadAloudText.rows(from: text)
        }
    }
}
