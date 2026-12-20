import XCTest
@testable import GitRanger

final class ReviewBlockTests: XCTestCase {
    func testProposalSeparatesFilesAndKeepsExplanationsAndTests() {
        let first = "diff --git a/a.rb b/a.rb\n--- a/a.rb\n+++ b/a.rb\n@@ -1 +1 @@\n-old\n+  new"
        let second = "diff --git a/test.rb b/test.rb\n+assert true"
        let text = "## Changes\n```diff\n\(first)\n\(second)\n```\n## Verification\n- Run tests"
        let blocks = ReviewBlock.parse(text)
        XCTAssertEqual(blocks.count, 5)
        guard blocks.count == 5, case .line("## Changes") = blocks[0],
              case .patch(let a) = blocks[1], case .patch(let b) = blocks[2],
              case .line("## Verification") = blocks[3], case .line("- Run tests") = blocks[4]
        else { return XCTFail("Expected prose around two patches") }
        XCTAssertEqual(a.path, "a.rb")
        XCTAssertEqual(a.text, first)
        XCTAssertEqual(b.path, "test.rb")
        XCTAssertEqual(b.text, second)
    }

    func testPlainCodeAndIncompleteFencePreserveWhitespace() {
        let blocks = ReviewBlock.parse("~~~ruby\r\n  def example\r\n~~~\r\n```patch\r\n+  last")
        guard blocks.count == 2, case .code("  def example") = blocks[0],
              case .patch(let file) = blocks[1] else { return XCTFail("Missing code") }
        XCTAssertEqual(file.text, "+  last")
    }
}
