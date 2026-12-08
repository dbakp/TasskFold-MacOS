import XCTest
@testable import ProfileInitialsModel

/// The avatar fallback: initials from the display name, else the email, never emoji or punctuation.
final class ProfileInitialsTests: XCTestCase {
    func testTwoWordNameUsesBothInitials() { XCTAssertEqual(ProfileInitials.make(name: "Ada Lovelace"), "AL") }
    func testSingleNameUsesOneLetter() { XCTAssertEqual(ProfileInitials.make(name: "Ada"), "A") }
    func testLongNameUsesFirstAndLastWord() { XCTAssertEqual(ProfileInitials.make(name: "Augusta Ada King-Noel Lovelace"), "AL") }
    func testLowercaseIsUppercasedAndWhitespaceTrimmed() { XCTAssertEqual(ProfileInitials.make(name: "  ada   lovelace  "), "AL") }
    func testEmojiIsSkipped() {
        XCTAssertEqual(ProfileInitials.make(name: "🚀 Ada Lovelace 🎉"), "AL")
        XCTAssertEqual(ProfileInitials.make(name: "🚀", email: "grace.hopper@example.com"), "GH")
    }
    func testEmptyNameFallsBackToEmailLocalPart() {
        XCTAssertEqual(ProfileInitials.make(name: "", email: "ada.lovelace@example.com"), "AL")
        XCTAssertEqual(ProfileInitials.make(name: "   ", email: "ada_lovelace+tasks@example.com"), "AL")
        XCTAssertEqual(ProfileInitials.make(name: "", email: "ada@example.com"), "A")
    }
    func testNameThatIsAnEmailUsesTheLocalPart() {
        XCTAssertEqual(ProfileInitials.make(name: "grace.hopper@example.com", email: "grace.hopper@example.com"), "GH")
        XCTAssertEqual(ProfileInitials.make(name: "grace.hopper@example.com"), "GH")
    }
    func testNothingUsableReturnsEmptySoTheGlyphShows() {
        XCTAssertEqual(ProfileInitials.make(name: "", email: ""), "")
        XCTAssertEqual(ProfileInitials.make(name: "🙂", email: "@example.com"), "")
    }
    func testAccentedAndNonLatinNames() {
        XCTAssertEqual(ProfileInitials.make(name: "Émile Zola"), "ÉZ")
        XCTAssertEqual(ProfileInitials.make(name: "山田 太郎"), "山太")
    }
    func testTintBucketIsStableAndInRange() {
        let a = ProfileInitials.bucket(for: "Ada Lovelace", count: 6)
        XCTAssertEqual(a, ProfileInitials.bucket(for: "ada lovelace", count: 6))
        XCTAssertTrue((0..<6).contains(a))
        XCTAssertEqual(ProfileInitials.bucket(for: "", count: 0), 0)
    }
}
