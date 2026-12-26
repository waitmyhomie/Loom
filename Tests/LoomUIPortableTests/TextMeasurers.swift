import Foundation
import LoomCore

final class ZeroTextMeasurer: TextMeasurer {
    func measureText(_ element: Element, maxWidth: CGFloat) -> CGSize { .zero }
    func imageSize(_ element: Element) -> CGSize { .zero }
}

final class FixedTextMeasurer: TextMeasurer {
    let text: CGSize, image: CGSize
    init(text: CGSize = CGSize(width: 40, height: 10), image: CGSize = .zero) { (self.text, self.image) = (text, image) }
    func measureText(_ element: Element, maxWidth: CGFloat) -> CGSize { text }
    func imageSize(_ element: Element) -> CGSize { image }
}
