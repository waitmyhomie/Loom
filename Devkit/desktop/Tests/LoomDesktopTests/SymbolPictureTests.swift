#if os(Linux) || os(Windows)
@testable import LoomDesktop
@testable import LoomRenderer
import LoomCore
import LoomUI
import XCTest

final class SymbolPictureTests: DesktopStageTestCase {
    private func symbol(_ name: String, _ size: CGFloat = 20, _ weight: LoomFontWeight = .regular) throws -> LoomImage {
        guard let image = LoomImage(symbol: name, size: size, weight: weight) else { throw XCTSkip("this host has no picture of \(name)") }
        return image
    }

    private func ink(_ image: LoomPixelImage) -> Int { stride(from: 3, to: image.pixels.count, by: 4).reduce(0) { $0 + Int(image.pixels[$1]) } }

    func testANameWithoutAPictureHasNoImage() {
        for name in ["", "no.such.symbol", "Lock.fill", "lock/fill", String(repeating: "a", count: 200)] { XCTAssertNil(LoomImage(symbol: name, size: 20, weight: .regular), name) }
    }

    func testAnImageExistsExactlyWhereADocumentCanDrawTheSymbol() throws {
        let images = try Images(icons: nil, media: nil)
        for name in ["lock.fill", "sparkles", "doc.on.clipboard", "exclamationmark.triangle.fill", "no.such.symbol"] {
            XCTAssertEqual(LoomImage(symbol: name, size: 20, weight: .bold)?.size, images.systemSymbol(name, points: 20, weight: 700)?.size, name)
        }
    }

    func testASymbolIsSharpAtItsScaleAndHeavierWithItsWeight() throws {
        let image = try symbol("lock.fill"), plain = try XCTUnwrap(image.cgImage), sharp = try XCTUnwrap(image.cgImage(scale: 2))
        XCTAssertEqual([plain.width, plain.height], [Int(image.size.width.rounded(.up)), Int(image.size.height.rounded(.up))])
        XCTAssertEqual([sharp.width, sharp.height], [Int((image.size.width * 2).rounded(.up)), Int((image.size.height * 2).rounded(.up))])
        XCTAssertGreaterThan(ink(sharp), 3 * ink(plain))
        XCTAssertNotEqual(try symbol("lock.fill", 20, .black).cgImage?.pixels, plain.pixels)
        XCTAssertNotNil(image.cgImage(scale: 2, size: CGSize(width: image.size.width * 10, height: image.size.height * 10)))
    }

    func testASymbolIsBlackUntilItIsColored() throws {
        let image = try symbol("lock.fill"), black = try XCTUnwrap(image.cgImage(scale: 2)), red = image.precomposed(LoomColor(red: 1, green: 0, blue: 0), scale: 2)
        XCTAssertTrue(stride(from: 0, to: black.pixels.count, by: 4).allSatisfy { black.pixels[$0 ..< $0 + 3].allSatisfy { $0 == 0 } })
        XCTAssertGreaterThan(ink(red), 0)
        XCTAssertTrue(stride(from: 0, to: red.pixels.count, by: 4).allSatisfy { red.pixels[$0] == 0 && red.pixels[$0 + 1] == 0 && red.pixels[$0 + 2] == red.pixels[$0 + 3] })
    }

    func testASymbolIsTheSameOnAnotherThread() throws {
        let image = try symbol("lock.fill"), here = try XCTUnwrap(image.cgImage(scale: 2)), done = expectation(description: "drawn")
        var there: LoomPixelImage?
        DispatchQueue.global().async {
            there = LoomImage(symbol: "lock.fill", size: 20, weight: .regular)?.cgImage(scale: 2)
            done.fulfill()
        }
        wait(for: [done], timeout: 60)
        XCTAssertEqual(there?.pixels, here.pixels)
    }
}
#endif
