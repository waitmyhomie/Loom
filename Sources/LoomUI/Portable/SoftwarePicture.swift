import Foundation
import LoomCore
import LoomGeometry

extension [UInt8] {
    package subscript(pixel start: Int) -> SIMD4<UInt8> {
        @inline(__always) get {
            precondition(start >= 0 && start < count - 3)
            return SIMD4(self[start], self[start &+ 1], self[start &+ 2], self[start &+ 3])
        }
        @inline(__always) set {
            precondition(start >= 0 && start < count - 3)
            self[start] = newValue.x
            self[start &+ 1] = newValue.y
            self[start &+ 2] = newValue.z
            self[start &+ 3] = newValue.w
        }
    }
}

struct LoomPixelGrid {
    let width: Int
    let height: Int
    let bytesPerRow: Int
    let pixels: [UInt8]

    init(width: Int, height: Int, bytesPerRow: Int, pixels: [UInt8]) {
        (self.width, self.height, self.bytesPerRow, self.pixels) = (width, height, bytesPerRow, pixels)
    }

    var colorsFitAlpha: Bool {
        for y in 0 ..< height {
            var start = y * bytesPerRow
            for _ in 0 ..< width {
                let color = pixels[pixel: start]
                if color.w < 255, color.x > color.w || color.y > color.w || color.z > color.w { return false }
                start &+= 4
            }
        }
        return true
    }

    static func isOpaque(_ row: ArraySlice<UInt8>) -> Bool {
        stride(from: row.startIndex + 3, to: row.endIndex, by: 4).allSatisfy { row[$0] == 255 }
    }

    @inline(__always)
    func bytes(_ x: Int, _ y: Int) -> SIMD4<UInt8> {
        pixels[pixel: max(0, min(height - 1, y)) * bytesPerRow + max(0, min(width - 1, x)) * 4]
    }

    func pixel(_ x: Int, _ y: Int) -> SIMD4<Float> { Self.color(bytes(x, y)) }

    @inline(__always)
    static func color(_ bytes: SIMD4<UInt8>) -> SIMD4<Float> { SIMD4<Float>(SIMD4<Int32>(truncatingIfNeeded: bytes)) / 255 }

    func smooth(_ x: Double, _ y: Double) -> SIMD4<Float> { mixed(LoomPixelSpot(x), LoomPixelSpot(y)) }

    @inline(__always)
    func mixed(_ x: LoomPixelSpot, _ y: LoomPixelSpot) -> SIMD4<Float> {
        func line(_ row: Int) -> SIMD4<Float> { x.blend == 0 ? pixel(x.first, row) : pixel(x.first, row) * (1 - x.blend) + pixel(x.first + 1, row) * x.blend }
        return y.blend == 0 ? line(y.first) : line(y.first) * (1 - y.blend) + line(y.first + 1) * y.blend
    }

    @inline(__always)
    static func levels(_ color: SIMD4<Float>) -> SIMD4<UInt8> {
        let below = SIMD4(repeating: 255).replacing(with: color, where: color .< 255), inside = SIMD4<Float>.zero.replacing(with: below, where: below .>= 0)
        let whole: Float = 12_582_912, near = inside + whole
        let level = near + SIMD4<Float>.zero.replacing(with: SIMD4(repeating: 1), where: inside - (near - whole) .>= 0.5)
        return SIMD4<UInt8>(truncatingIfNeeded: SIMD4(level.x.bitPattern, level.y.bitPattern, level.z.bitPattern, level.w.bitPattern))
    }

    func resampled(columns: [LoomPixelTaps], rows: [LoomPixelTaps]) -> LoomPixelGrid {
        let left = columns.map(\.first).min() ?? 0, right = columns.map { $0.first + $0.weights.count }.max() ?? 0, row = columns.count * 4
        let places = columns.map { $0.first - left }, reach = columns.map(\.weights.count).max() ?? 0
        let weights = (0 ..< reach).map { tap in columns.map { tap < $0.weights.count ? $0.weights[tap] : 0 } }
        let copiesColumns = columns.allSatisfy { $0.weights == [1] }
        var line = [SIMD4<Double>](repeating: .zero, count: right - left + reach), sums = [SIMD4<Double>](repeating: .zero, count: columns.count)
        var result = [UInt8](repeating: 0, count: row * rows.count)
        for (y, down) in rows.enumerated() {
            let start = down.first * bytesPerRow + left * 4
            if copiesColumns, down.weights == [1] {
                Self.copy(pixels, from: start, places, to: &result, at: y * row)
                continue
            }
            for (index, weight) in down.weights.enumerated() {
                Self.add(pixels, from: start + index * bytesPerRow, count: right - left, weight, to: &line, isFirst: index == 0)
            }
            for (tap, weights) in weights.enumerated() { Self.gather(line, places, tap, weights, in: &sums) }
            Self.write(sums, to: &result, at: y * row)
        }
        return LoomPixelGrid(width: columns.count, height: rows.count, bytesPerRow: row, pixels: result)
    }

    private static func copy(_ pixels: [UInt8], from start: Int, _ places: [Int], to result: inout [UInt8], at target: Int) {
        var to = target
        for place in places {
            let color = pixels[pixel: start &+ place &* 4]
            result[pixel: to] = SIMD4(min(color.x, color.w), min(color.y, color.w), min(color.z, color.w), color.w)
            to &+= 4
        }
    }

    private static func add(_ pixels: [UInt8], from start: Int, count: Int, _ weight: Double, to line: inout [SIMD4<Double>], isFirst: Bool) {
        var from = start
        if isFirst {
            for index in 0 ..< count {
                line[index] = SIMD4<Double>(SIMD4<Int32>(truncatingIfNeeded: pixels[pixel: from])) * weight
                from &+= 4
            }
        } else {
            for index in 0 ..< count {
                line[index] += SIMD4<Double>(SIMD4<Int32>(truncatingIfNeeded: pixels[pixel: from])) * weight
                from &+= 4
            }
        }
    }

    private static func gather(_ line: [SIMD4<Double>], _ places: [Int], _ tap: Int, _ weights: [Double], in sums: inout [SIMD4<Double>]) {
        if tap == 0 {
            for index in sums.indices { sums[index] = line[places[index]] * weights[index] }
        } else {
            for index in sums.indices { sums[index] += line[places[index] &+ tap] * weights[index] }
        }
    }

    private static func write(_ sums: [SIMD4<Double>], to result: inout [UInt8], at start: Int) {
        var to = start
        for sum in sums {
            result[pixel: to] = levels(sum)
            to &+= 4
        }
    }

    @inline(__always)
    static func levels(_ sum: SIMD4<Double>) -> SIMD4<UInt8> {
        let whole = 6_755_399_441_055_744.0, near = sum + whole
        let level = near + SIMD4<Double>.zero.replacing(with: SIMD4(repeating: 1), where: sum - (near - whole) .>= 0.5)
        let color = SIMD4<Int32>(Int32(truncatingIfNeeded: level.x.bitPattern), Int32(truncatingIfNeeded: level.y.bitPattern),
                                 Int32(truncatingIfNeeded: level.z.bitPattern), Int32(truncatingIfNeeded: level.w.bitPattern))
        let alpha = SIMD4<Int32>(repeating: max(0, min(255, color.w))), under = color.replacing(with: alpha, where: color .> alpha)
        return SIMD4<UInt8>(truncatingIfNeeded: under.replacing(with: SIMD4<Int32>.zero, where: under .< 0))
    }
}

struct LoomPixelSpot {
    let first: Int
    let blend: Float

    init(_ at: Double) {
        let at = max(-1e9, min(1e9, at)) - 0.5
        first = LoomPixelTaps.floor(at)
        blend = Float(LoomPixelTaps.blend(at - Double(first)))
    }

    init(whole: Int) { (first, blend) = (whole, 0) }
}

struct LoomPixelTaps {
    private static let blends = [0, 0.0625, 0.125, 0.25, 0.5, 0.75, 0.875, 0.9375, 1]

    let first: Int
    let weights: [Double]

    init(at center: Double, step: Double, count: Int, quality: LoomPictureDrawing.Quality) {
        let center = max(0, min(Double(count), center)), step = min(step, Double(count))
        let reach = quality == .medium ? step / 2 : step * 2
        guard step > 1.0001, quality != .low else {
            let left = (center - 0.5).rounded(.down), blend = Self.blend(center - 0.5 - left), low = Int(left)
            if blend == 0 || low + 1 >= count || low < 0 {
                (first, weights) = (max(0, min(count - 1, low)), [1])
            } else {
                (first, weights) = (low, [1 - blend, blend])
            }
            return
        }
        let from = max(0, center - reach), to = min(Double(count), center + reach), start = min(count - 1, Int(from))
        let pixels = start ..< max(start + 1, Int(to.rounded(.up)))
        let shares = pixels.map { pixel in
            quality == .medium ? min(to, Double(pixel + 1)) - max(from, Double(pixel)) : Self.lanczos((Double(pixel) + 0.5 - center) / step)
        }
        let total = shares.reduce(0, +)
        (first, weights) = (start, shares.map { $0 / total })
    }

    static func pixel(at position: Double) -> Int? {
        guard abs(position) < 1e9 else { return nil }
        let left = floor(position - 0.5), blend = blend(position - 0.5 - Double(left))
        return blend == 0 ? left : blend == 1 ? left + 1 : nil
    }

    static func floor(_ value: Double) -> Int {
        let whole = Int(value)
        return Double(whole) > value ? whole - 1 : whole
    }

    static func blend(_ part: Double) -> Double {
        let place = max(0, min(1, part)) * 8, whole = Int(place)
        return blends[place - Double(whole) < 0.5 ? whole : whole + 1]
    }

    private static func lanczos(_ distance: Double) -> Double {
        let angle = abs(distance) * .pi
        if angle < 1e-6 { return 1 }
        return angle < 2 * .pi ? sin(angle) / angle * sin(angle / 2) / (angle / 2) : 0
    }
}

struct LoomPixelSampler {
    private let grid: LoomPixelGrid
    private let nearest: Bool
    private let place: LoomPixelPlace
    private let base: SIMD2<Double>
    private let extent: SIMD2<Double>
    private let size: SIMD2<Double>
    private let origin: SIMD2<Double>
    private var corner: (x: Int, y: Int)?

    init?(_ grid: LoomPixelGrid, in rect: CGRect, quality: LoomPictureDrawing.Quality, place: CGAffineTransform, visible: CGRect) {
        guard rect.width > 0, rect.height > 0, grid.width > 0, grid.height > 0 else { return nil }
        (self.place, nearest) = (LoomPixelPlace(place), quality == .none)
        (base, extent) = (SIMD2(Double(rect.minX), Double(rect.maxY)), SIMD2(Double(rect.width), -Double(rect.height)))
        let across = CGFloat(grid.width) / rect.width, down = CGFloat(grid.height) / rect.height
        let stepX = hypot(place.a, place.c) * across, stepY = hypot(place.b, place.d) * down
        guard stepX.isFinite, stepY.isFinite, across.isFinite, down.isFinite, place.tx.isFinite, place.ty.isFinite else { return nil }
        let isSmaller = max(stepX, stepY) > 1.0001, reduces = isSmaller && !nearest && quality != .low
        if !nearest, !isSmaller, place.b == 0, place.c == 0 {
            let left = (place.a * (visible.minX + 0.5) + place.tx - rect.minX) * across, top = (rect.maxY - place.d * (visible.minY + 0.5) - place.ty) * down
            let columns = (0 ..< Int(visible.width)).map { LoomPixelTaps(at: Double(left + CGFloat($0) * place.a * across), step: Double(stepX), count: grid.width, quality: quality) }
            let rows = (0 ..< Int(visible.height)).map { LoomPixelTaps(at: Double(top - CGFloat($0) * place.d * down), step: Double(stepY), count: grid.height, quality: quality) }
            func unchanged(_ taps: [LoomPixelTaps], count: Int) -> Bool {
                taps.count == count && taps.indices.allSatisfy { taps[$0].first == $0 && taps[$0].weights == [1] }
            }
            let direct = unchanged(columns, count: grid.width) && unchanged(rows, count: grid.height) && grid.colorsFitAlpha
            self.grid = direct ? grid : grid.resampled(columns: columns, rows: rows)
            (size, origin, corner) = (.zero, .zero, (Int(visible.minX), Int(visible.minY)))
            return
        }
        corner = nil
        func side(_ count: Int, _ step: CGFloat) -> Int { reduces && step > 1.0001 ? max(1, Int((CGFloat(count) / step - 0.001).rounded(.up))) : count }
        let width = side(grid.width, stepX), height = side(grid.height, stepY)
        size = SIMD2(Double(width), Double(height))
        guard width < grid.width || height < grid.height else {
            (self.grid, origin) = (grid, .zero)
            return
        }
        func span(_ low: CGFloat, _ high: CGFloat, _ count: Int) -> Range<Int> {
            let limit = CGFloat(count), start = max(0, min(limit - 1, (low * limit).rounded(.down) - 1))
            return Int(start) ..< Int(max(start + 1, min(limit, (high * limit).rounded(.up) + 1)))
        }
        func taps(_ range: Range<Int>, _ count: Int, from length: Int) -> [LoomPixelTaps] {
            let step = Double(length) / Double(count), stride = quality == .medium || count == 1 ? step : Double(length - 1) / Double(count - 1)
            let start = quality == .medium || count == 1 ? step / 2 : 0.5
            return range.map { LoomPixelTaps(at: start + Double($0) * stride, step: step, count: length, quality: quality) }
        }
        let shown = visible.applying(place)
        let columns = span((shown.minX - rect.minX) / rect.width, (shown.maxX - rect.minX) / rect.width, width)
        let rows = span((rect.maxY - shown.maxY) / rect.height, (rect.maxY - shown.minY) / rect.height, height)
        self.grid = grid.resampled(columns: taps(columns, width, from: grid.width), rows: taps(rows, height, from: grid.height))
        origin = SIMD2(Double(columns.lowerBound), Double(rows.lowerBound))
        guard place.b == 0, place.c == 0 else { return }
        func shift(_ range: Range<Int>, _ position: (Int) -> Double) -> Int? {
            guard let first = LoomPixelTaps.pixel(at: position(range.lowerBound)) else { return nil }
            let shift = range.lowerBound - first
            return range.allSatisfy { LoomPixelTaps.pixel(at: position($0)) == $0 - shift } ? shift : nil
        }
        let left = Int(visible.minX), top = Int(visible.minY)
        if let x = shift(left ..< Int(visible.maxX), { point(x: $0, y: top).x }), let y = shift(top ..< Int(visible.maxY), { point(x: left, y: $0).y }) { corner = (x, y) }
    }

    var isCopied: Bool { corner != nil }

    func row(_ columns: Range<Int>, y: Int) -> ArraySlice<UInt8>? {
        guard let corner, columns.lowerBound >= corner.x, columns.upperBound - corner.x <= grid.width, y >= corner.y, y - corner.y < grid.height else { return nil }
        let start = (y - corner.y) * grid.bytesPerRow + (columns.lowerBound - corner.x) * 4
        return grid.pixels[start ..< start + columns.count * 4]
    }

    func fill(_ colors: inout [SIMD4<Float>], columns: Range<Int>, y: Int, opacity: Float, where coverage: [Float]) {
        guard let row = row(columns, y: y) else {
            for (index, x) in columns.enumerated() where coverage[index] > 0 { colors[index] = color(x: x, y: y) * opacity }
            return
        }
        var from = row.startIndex
        for index in colors.indices {
            colors[index] = LoomPixelGrid.color(grid.pixels[pixel: from]) * opacity
            from &+= 4
        }
    }

    func color(x: Int, y: Int) -> SIMD4<Float> {
        if let corner { return grid.pixel(x - corner.x, y - corner.y) }
        let place = point(x: x, y: y)
        guard abs(place.x) < 1e9, abs(place.y) < 1e9 else { return .zero }
        return nearest ? grid.pixel(LoomPixelTaps.floor(place.x), LoomPixelTaps.floor(place.y)) : grid.smooth(place.x, place.y)
    }

    private func point(x: Int, y: Int) -> SIMD2<Double> {
        (place.point(Double(x) + 0.5, Double(y) + 0.5) - base) / extent * size - origin
    }
}

final class LoomPathArea: LoomPathSink {
    private var edges: [(from: CGPoint, to: CGPoint)] = []
    private var start = CGPoint.zero
    private var last = CGPoint.zero
    private let place: CGAffineTransform
    private(set) var bounds = CGRect.null
    var evenOdd = false

    #if LOOM_PORTABLE
    init(_ path: LoomShapePath) {
        place = .identity
        for element in path.elements {
            switch element {
            case let .move(point): pathMove(point)
            case let .line(point): pathLine(point)
            case let .curve(first, second, end): pathCurve(end, control1: first, control2: second)
            case .close: pathClose()
            }
        }
        pathClose()
    }
    #endif

    init?(_ data: String, box: CGSize, in rect: CGRect) {
        guard box.width > 0, box.height > 0 else { return nil }
        place = CGAffineTransform(a: rect.width / box.width, b: 0, c: 0, d: -(rect.height / box.height), tx: rect.minX, ty: rect.maxY)
        guard LoomPathData.parse(data, into: self) else { return nil }
        pathClose()
    }

    private func isInside(_ turns: Int) -> Bool { evenOdd ? turns % 2 != 0 : turns != 0 }

    func contains(_ point: CGPoint) -> Bool {
        var turns = 0
        for edge in edges where (edge.from.y <= point.y) != (edge.to.y <= point.y) {
            let x = edge.from.x + (point.y - edge.from.y) / (edge.to.y - edge.from.y) * (edge.to.x - edge.from.x)
            if x > point.x { turns += edge.to.y > edge.from.y ? 1 : -1 }
        }
        return isInside(turns)
    }

    func spans(from low: Double, to high: Double) -> (_ y: Double) -> [(from: Double, to: Double)] {
        let near = edges.filter { min($0.from.y, $0.to.y) <= max(low, high) && max($0.from.y, $0.to.y) >= min(low, high) }
        return { [self] y in
            let crossings = near.compactMap { edge -> (x: Double, way: Int)? in
                guard (edge.from.y <= y) != (edge.to.y <= y) else { return nil }
                return (Double(edge.from.x + (CGFloat(y) - edge.from.y) / (edge.to.y - edge.from.y) * (edge.to.x - edge.from.x)), edge.to.y > edge.from.y ? 1 : -1)
            }.sorted { $0.x < $1.x }
            var turns = 0
            return zip(crossings, crossings.dropFirst()).compactMap { from, to in
                turns += from.way
                return isInside(turns) ? (from.x, to.x) : nil
            }
        }
    }

    func hasEdge(in box: CGRect) -> Bool {
        edges.contains { min($0.from.x, $0.to.x) <= box.maxX && max($0.from.x, $0.to.x) >= box.minX && min($0.from.y, $0.to.y) <= box.maxY && max($0.from.y, $0.to.y) >= box.minY }
    }

    func pathMove(_ point: CGPoint) {
        pathClose()
        (start, last) = (point.applying(place), point.applying(place))
    }

    func pathLine(_ point: CGPoint) { line(to: point.applying(place)) }

    func pathCurve(_ point: CGPoint, control1: CGPoint, control2: CGPoint) {
        let from = last, first = control1.applying(place), second = control2.applying(place), to = point.applying(place)
        let length = hypot(first.x - from.x, first.y - from.y) + hypot(second.x - first.x, second.y - first.y) + hypot(to.x - second.x, to.y - second.y)
        let count = length.isFinite ? max(4, min(64, Int(length.squareRoot() * 2))) : 4
        for step in 1 ... count {
            let t = CGFloat(step) / CGFloat(count), u = 1 - t
            let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
            line(to: CGPoint(x: a * from.x + b * first.x + c * second.x + d * to.x, y: a * from.y + b * first.y + c * second.y + d * to.y))
        }
    }

    func pathQuad(_ point: CGPoint, control: CGPoint) {
        let from = last.applying(place.inverted())
        pathCurve(point, control1: CGPoint(x: (from.x + control.x * 2) / 3, y: (from.y + control.y * 2) / 3), control2: CGPoint(x: (point.x + control.x * 2) / 3, y: (point.y + control.y * 2) / 3))
    }

    func pathClose() { if last != start { line(to: start) } }

    private func line(to point: CGPoint) {
        bounds = bounds.union(CGRect(x: min(last.x, point.x), y: min(last.y, point.y), width: abs(point.x - last.x), height: abs(point.y - last.y)))
        edges.append((last, point))
        last = point
    }
}

struct LoomShapeCoverage {
    enum Shape {
        case rect(CGRect)
        case ellipse(CGRect)
        case roundedRect(CGRect, CGFloat)
        case path(LoomPathArea)

        var bounds: CGRect {
            switch self {
            case let .rect(rect), let .ellipse(rect), let .roundedRect(rect, _): return rect
            case let .path(area): return area.bounds
            }
        }
    }

    private static let samples = SIMD8<Double>(0.0625, 0.1875, 0.3125, 0.4375, 0.5625, 0.6875, 0.8125, 0.9375)

    private let shape: Shape
    private let place: LoomPixelPlace
    private let frame: CGRect
    private let isUpright: Bool
    private let low: SIMD2<Double>
    private let high: SIMD2<Double>
    private let center: SIMD2<Double>
    private let half: SIMD2<Double>
    private let radius: Double
    private let limit: Double
    private var hole: [LoomShapeCoverage] = []

    init?(_ shape: Shape, transform: CGAffineTransform) {
        let bounds = shape.bounds, determinant = transform.a * transform.d - transform.b * transform.c
        guard bounds.width > 0, bounds.height > 0, determinant != 0, determinant.isFinite else { return nil }
        self.shape = shape
        place = LoomPixelPlace(transform.inverted())
        frame = bounds.applying(transform)
        guard LoomRuntimeLimits.isSane(frame) else { return nil }
        (low, high) = (SIMD2(Double(bounds.minX), Double(bounds.minY)), SIMD2(Double(bounds.maxX), Double(bounds.maxY)))
        (center, half) = (SIMD2(Double(bounds.midX), Double(bounds.midY)), SIMD2(Double(bounds.width / 2), Double(bounds.height / 2)))
        let isStraight = transform.b == 0 && transform.c == 0
        switch shape {
        case .rect: (isUpright, radius, limit) = (isStraight || transform.a == 0 && transform.d == 0, 0, 0)
        case .ellipse: (isUpright, radius, limit) = (isStraight, 0, 1)
        case let .roundedRect(_, corner):
            radius = min(max(0, Double(corner)), half.min())
            (isUpright, limit) = (isStraight, radius * radius)
        case .path: (isUpright, radius, limit) = (isStraight, 0, 0)
        }
    }

    static func ring(_ rect: CGRect, width: CGFloat, transform: CGAffineTransform) -> LoomShapeCoverage? {
        guard width > 0 else { return nil }
        var ring = LoomShapeCoverage(.ellipse(rect.insetBy(dx: width / -2, dy: width / -2)), transform: transform)
        if min(rect.width, rect.height) > width { ring?.hole = LoomShapeCoverage(.ellipse(rect.insetBy(dx: width / 2, dy: width / 2)), transform: transform).map { [$0] } ?? [] }
        return ring
    }

    func visible(in width: Int, _ height: Int) -> CGRect? {
        let columns = columns(in: width), rows = rows(in: height)
        guard !columns.isEmpty, !rows.isEmpty else { return nil }
        return CGRect(x: CGFloat(columns.lowerBound), y: CGFloat(rows.lowerBound), width: CGFloat(columns.count), height: CGFloat(rows.count))
    }

    func columns(in width: Int) -> Range<Int> { Self.span(frame.minX, frame.maxX, limit: width) }
    func rows(in height: Int) -> Range<Int> { Self.span(frame.minY, frame.maxY, limit: height) }

    private static func span(_ low: CGFloat, _ high: CGFloat, limit: Int) -> Range<Int> {
        let start = max(0, min(CGFloat(limit), low.rounded(.down))), end = max(start, min(CGFloat(limit), high.rounded(.up)))
        return Int(start) ..< Int(end)
    }

    fileprivate struct Corner {
        let point: SIMD2<Double>
        let isInside: Bool
    }

    fileprivate struct Reach {
        let near: Double
        let far: Double
        let samples: SIMD8<Double>
    }

    struct Row {
        fileprivate(set) var values: [Float]
        fileprivate var widths: [CGFloat] = []
        fileprivate var height: CGFloat = -1
        fileprivate var reaches: [Reach] = []
        fileprivate var corners: [Corner] = []
        fileprivate var edges: [Bool] = []
        fileprivate var line = Int.min
        fileprivate var hole: [Row] = []
    }

    func row(over columns: Range<Int>) -> Row {
        var row = Row(values: [Float](repeating: 0, count: columns.count))
        if isUpright {
            switch shape {
            case .rect: row.widths = columns.map { max(0, min(CGFloat($0) + 1, frame.maxX) - max(CGFloat($0), frame.minX)) }
            case .ellipse, .roundedRect: row.reaches = columns.map { reach(Double($0), scale: place.across.x, axis: 0) }
            case .path: break
            }
        }
        row.hole = hole.map { $0.row(over: columns) }
        return row
    }

    func fill(_ row: inout Row, columns: Range<Int>, y: Int) {
        if isUpright, case .rect = shape {
            let height = max(0, min(CGFloat(y) + 1, frame.maxY) - max(CGFloat(y), frame.minY))
            guard height != row.height else { return }
            row.height = height
            for index in row.values.indices { row.values[index] = Float(row.widths[index] * height) }
            return
        }
        if isUpright, case let .path(area) = shape { return fill(&row, with: area, columns: columns, y: y) }
        if isUpright {
            let down = reach(Double(y), scale: place.down.y, axis: 1)
            for (index, across) in row.reaches.enumerated() {
                row.values[index] = across.far + down.far <= limit ? 1 : across.near + down.near > limit ? 0 : part(across, down)
            }
        } else {
            let above = row.line == y ? row.corners : corners(columns, y), below = corners(columns, y + 1)
            for index in row.values.indices {
                let a = above[index], b = above[index + 1], c = below[index], d = below[index + 1]
                if a.isInside && b.isInside && c.isInside && d.isInside {
                    row.values[index] = 1
                } else {
                    let low = pointwiseMin(pointwiseMin(a.point, b.point), pointwiseMin(c.point, d.point)), high = pointwiseMax(pointwiseMax(a.point, b.point), pointwiseMax(c.point, d.point))
                    row.values[index] = part(x: columns.lowerBound + index, y: y, from: low, to: high)
                }
            }
            (row.corners, row.line) = (below, y + 1)
        }
        for (place, hole) in hole.enumerated() {
            hole.fill(&row.hole[place], columns: columns, y: y)
            for index in row.values.indices { row.values[index] -= row.hole[place].values[index] }
        }
    }

    private func fill(_ row: inout Row, with area: LoomPathArea, columns: Range<Int>, y: Int) {
        func down(_ y: Double) -> Double { place.point(0, y).y }
        let spans = area.spans(from: down(Double(y)), to: down(Double(y + 1)))
        func mark(_ y: Double, _ count: Int, _ position: (Int) -> Double, _ draw: (Range<Int>) -> Void) {
            func first(where isPast: (Double) -> Bool) -> Int {
                var low = 0, high = count
                while low < high {
                    let middle = (low + high) / 2
                    if isPast(place.point(position(middle), 0).x) { high = middle } else { low = middle + 1 }
                }
                return low
            }
            for span in spans(down(y)) {
                draw(place.across.x > 0 ? first { $0 >= span.from } ..< first { $0 >= span.to } : first { $0 < span.to } ..< first { $0 < span.from })
            }
        }
        func edge(_ y: Int) -> [Bool] {
            var edge = [Bool](repeating: false, count: columns.count + 1)
            mark(Double(y), edge.count, { Double(columns.lowerBound + $0) }) { for index in $0 { edge[index] = true } }
            return edge
        }
        let above = row.line == y ? row.edges : edge(y), below = edge(y + 1)
        var hits = [Int](repeating: 0, count: columns.count)
        for step in 0 ..< 8 {
            mark(Double(y) + Self.samples[step], columns.count * 8, { Double(columns.lowerBound + $0 / 8) + Self.samples[$0 % 8] }) { range in
                guard !range.isEmpty else { return }
                let from = range.lowerBound / 8, to = range.upperBound / 8
                for index in from ..< to { hits[index] += 8 }
                hits[from] -= range.lowerBound % 8
                if to < hits.count { hits[to] += range.upperBound % 8 }
            }
        }
        for index in hits.indices { row.values[index] = above[index] && above[index + 1] && below[index] && below[index + 1] ? 1 : Float(hits[index]) / 64 }
        (row.edges, row.line) = (below, y + 1)
    }

    private func reach(_ start: Double, scale: Double, axis: Int) -> Reach {
        let origin = place.origin[axis], from = scale * start + origin, to = scale * (start + 1) + origin
        func distances(_ positions: SIMD8<Double>) -> SIMD8<Double> {
            self.distances(positions, low: SIMD8(repeating: low[axis]), high: SIMD8(repeating: high[axis]), center: SIMD8(repeating: center[axis]), half: SIMD8(repeating: half[axis]))
        }
        let ends = distances(SIMD8(from, to, from, to, from, to, from, to)), isAcross = min(from, to) <= center[axis] && max(from, to) >= center[axis]
        return Reach(near: isAcross ? 0 : min(ends[0], ends[1]), far: max(ends[0], ends[1]), samples: distances(scale * (start + Self.samples) + origin))
    }

    private func part(_ across: Reach, _ down: Reach) -> Float {
        var hits = 0
        for row in 0 ..< 8 {
            for column in 0 ..< 8 where across.samples[column] + down.samples[row] <= limit { hits += 1 }
        }
        return Float(hits) / 64
    }

    private func corners(_ columns: Range<Int>, _ y: Int) -> [Corner] {
        (columns.lowerBound ... columns.upperBound).map {
            let point = place.point(Double($0), Double(y))
            return Corner(point: point, isInside: contains(point))
        }
    }

    @inline(__always)
    private func contains(_ point: SIMD2<Double>) -> Bool {
        if case let .path(area) = shape { return area.contains(CGPoint(x: point.x, y: point.y)) }
        let distances = distances(point, low: low, high: high, center: center, half: half)
        return distances.x + distances.y <= limit
    }

    @inline(__always)
    private func distances<Positions: SIMD>(_ positions: Positions, low: Positions, high: Positions, center: Positions, half: Positions) -> Positions where Positions.Scalar == Double {
        switch shape {
        case .ellipse:
            let parts = (positions - center) / half
            return parts * parts
        case .roundedRect:
            let sides = positions - center, over = pointwiseMax(sides, -sides) - half + radius, parts = pointwiseMax(over, .zero)
            return (parts * parts).replacing(with: .infinity, where: positions .< low .| positions .> high)
        case .rect, .path:
            return Positions.zero.replacing(with: .infinity, where: positions .< low .| positions .>= high)
        }
    }

    private func part(x: Int, y: Int, from low: SIMD2<Double>, to high: SIMD2<Double>) -> Float {
        if case let .path(area) = shape {
            let box = CGRect(x: low.x, y: low.y, width: high.x - low.x, height: high.y - low.y)
            if !area.hasEdge(in: box) { return contains(place.point(Double(x) + 0.5, Double(y) + 0.5)) ? 1 : 0 }
        } else if !contains(pointwiseMin(high, pointwiseMax(low, center))) {
            return 0
        }
        return Self.share(x: x, y: y) { contains(place.point($0, $1)) }
    }

    @inline(__always)
    private static func share(x: Int, y: Int, _ holds: (Double, Double) -> Bool) -> Float {
        var hits = 0
        for row in 0 ..< 8 {
            for column in 0 ..< 8 where holds(Double(x) + samples[column], Double(y) + samples[row]) { hits += 1 }
        }
        return Float(hits) / 64
    }

    static func joined(_ areas: [LoomShapeCoverage], evenOdd: Bool, width: Int, height: Int) -> [Float] {
        let areas = areas.filter { $0.visible(in: width, height) != nil }
        var whole = [Int32](repeating: 0, count: width * height), parts = whole, values = [Float](repeating: 0, count: whole.count)
        for area in areas {
            let columns = area.columns(in: width)
            var row = area.row(over: columns)
            for y in area.rows(in: height) {
                area.fill(&row, columns: columns, y: y)
                for (index, x) in columns.enumerated() where row.values[index] > 0 {
                    if row.values[index] == 1 { whole[y * width + x] += 1 } else { (parts[y * width + x], values[y * width + x]) = (parts[y * width + x] + 1, row.values[index]) }
                }
            }
        }
        for index in values.indices {
            let covers = evenOdd ? whole[index] % 2 == 1 : whole[index] > 0
            if parts[index] == 0 || covers && !evenOdd {
                values[index] = covers ? 1 : 0
            } else if parts[index] > 1 {
                let corner = CGPoint(x: CGFloat(index % width), y: CGFloat(index / width)), pixel = CGRect(origin: corner, size: CGSize(width: 1, height: 1))
                let near = areas.filter { $0.frame.intersects(pixel) }
                values[index] = share(x: index % width, y: index / width) { x, y in
                    let count = near.filter { $0.contains($0.place.point(x, y)) }.count
                    return evenOdd ? count % 2 == 1 : count > 0
                }
            } else if covers {
                values[index] = 1 - values[index]
            }
        }
        return values
    }
}

struct LoomPixelPlace {
    let across: SIMD2<Double>
    let down: SIMD2<Double>
    let origin: SIMD2<Double>

    init(_ place: CGAffineTransform) {
        across = SIMD2(Double(place.a), Double(place.b))
        down = SIMD2(Double(place.c), Double(place.d))
        origin = SIMD2(Double(place.tx), Double(place.ty))
    }

    @inline(__always)
    func point(_ x: Double, _ y: Double) -> SIMD2<Double> { across * x + down * y + origin }
}

struct LoomLinearRamp {
    private let colors: [SIMD4<Float>]
    private let stops: [Float]?
    private let start: CGPoint
    private let axis: CGPoint
    private let place: CGAffineTransform

    init?(_ colors: [SIMD4<Float>], locations: [CGFloat]? = nil, from start: CGPoint, to end: CGPoint, place: CGAffineTransform) {
        let dx = end.x - start.x, dy = end.y - start.y, length = dx * dx + dy * dy
        guard !colors.isEmpty, length > 0, length.isFinite else { return nil }
        (self.start, self.place, axis) = (start, place, CGPoint(x: dx / length, y: dy / length))
        let stops = locations.map { places in places.indices.sorted { places[$0] < places[$1] }.map { (color: colors[$0], place: Float(places[$0])) } }
        (self.colors, self.stops) = (stops?.map(\.color) ?? colors, stops?.map(\.place))
    }

    func fill(_ colors: inout [SIMD4<Float>], columns: Range<Int>, y: Int, opacity: Float) {
        let isLevel = axis.x == 0 && place.b == 0
        for (index, x) in columns.enumerated() { colors[index] = isLevel && index > 0 ? colors[0] : color(x: x, y: y) * opacity }
    }

    func color(x: Int, y: Int) -> SIMD4<Float> {
        let point = CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5).applying(place)
        let part = (point.x - start.x) * axis.x + (point.y - start.y) * axis.y
        let position = position(Float(max(0, min(1, part)))), index = min(Int(position), colors.count - 1)
        let next = min(index + 1, colors.count - 1), fraction = position - Float(index)
        return LoomSoftwarePicture.premultiplied(colors[index] * (1 - fraction) + colors[next] * fraction)
    }

    private func position(_ part: Float) -> Float {
        guard let stops else { return part * Float(colors.count - 1) }
        guard let next = stops.firstIndex(where: { $0 > part }) else { return Float(colors.count - 1) }
        return next == 0 ? 0 : Float(next - 1) + (part - stops[next - 1]) / (stops[next] - stops[next - 1])
    }
}

struct LoomSoftwarePicture {
    private enum Source {
        case color(SIMD4<Float>)
        case ramp(LoomLinearRamp)
        case picture(LoomPixelSampler)
    }

    private struct Cut {
        let area: LoomShapeCoverage
        let sampler: LoomPixelSampler?
    }

    struct Clip {
        let columns: Range<Int>
        let rows: Range<Int>
        let mask: [Float]?
        let isCrisp: Bool

        static func crisp(_ value: Float) -> Float { value > 1 / 512 ? 1 : 0 }
    }

    let width: Int
    let height: Int
    let bytesPerRow: Int
    private(set) var pixels: [UInt8]
    private let isOpaque: Bool

    init?(_ drawing: LoomPictureDrawing, packedRows: Bool = false, grid: (LoomPixelImage) -> LoomPixelGrid?) {
        guard let (width, height) = LoomRuntimeLimits.bitmap(width: CGFloat(drawing.pixelWidth), height: CGFloat(drawing.pixelHeight), scale: 1) else { return nil }
        (self.width, self.height, isOpaque) = (width, height, drawing.isOpaque)
        bytesPerRow = packedRows ? width * 4 : LoomBitmapPlan.rowBytes(width)
        pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        if isOpaque { for index in stride(from: 3, to: pixels.count, by: 4) { pixels[index] = 255 } }
        let base = CGAffineTransform(a: drawing.scale, b: 0, c: 0, d: -drawing.scale, tx: 0, ty: CGFloat(height))
        var masks: [LoomPictureDrawing.Mask] = [], cuts: [Cut] = []
        for step in drawing.steps {
            if step.masks != masks {
                masks = step.masks
                cuts = masks.compactMap { Self.cut($0, base: base, width: width, height: height, grid: grid) }
            }
            if cuts.count == masks.count { draw(step, transform: step.transform.concatenating(base), cuts: cuts, grid: grid) }
        }
    }

    mutating func paint(_ content: LoomPictureDrawing.Content, blend: LoomPictureDrawing.Blend, transform: CGAffineTransform, clip: Clip, grid: (LoomPixelImage) -> LoomPixelGrid?) {
        draw(.init(content: content, blend: blend, opacity: 1, transform: transform, masks: []), transform: transform, cuts: [], clip: clip, grid: grid)
    }

    var grid: LoomPixelGrid {
        LoomPixelGrid(width: width, height: height, bytesPerRow: bytesPerRow, pixels: pixels)
    }

    consuming func adjusted(_ adjust: (inout [UInt8], Int, Int, Int) -> Void) -> LoomPixelGrid {
        adjust(&pixels, width, height, bytesPerRow)
        return grid
    }

    static func premultiplied(_ color: SIMD4<Float>) -> SIMD4<Float> {
        SIMD4(color.x * color.w, color.y * color.w, color.z * color.w, color.w)
    }

    private static func parts(_ color: LoomColor?) -> SIMD4<Float> {
        guard let parts = color?.components, let first = parts.first, let alpha = parts.last, parts.count > 1 else { return SIMD4(0, 0, 0, 1) }
        return parts.count == 4 ? SIMD4(Float(parts[2]), Float(parts[1]), Float(first), Float(alpha)) : SIMD4(Float(first), Float(first), Float(first), Float(alpha))
    }

    private static func cut(_ mask: LoomPictureDrawing.Mask, base: CGAffineTransform, width: Int, height: Int, grid: (LoomPixelImage) -> LoomPixelGrid?) -> Cut? {
        let transform = mask.transform.concatenating(base)
        switch mask.shape {
        case let .roundedRect(radius):
            return LoomShapeCoverage(.roundedRect(mask.rect, radius), transform: transform).map { Cut(area: $0, sampler: nil) }
        case let .path(data, box):
            return LoomPathArea(data, box: box, in: mask.rect).flatMap { LoomShapeCoverage(.path($0), transform: transform) }.map { Cut(area: $0, sampler: nil) }
        case let .image(image, quality):
            guard let area = LoomShapeCoverage(.rect(mask.rect), transform: transform), let visible = area.visible(in: width, height), let grid = grid(image),
                  let sampler = LoomPixelSampler(grid, in: mask.rect, quality: quality, place: transform.inverted(), visible: visible) else { return nil }
            return Cut(area: area, sampler: sampler)
        }
    }

    private mutating func draw(_ step: LoomPictureDrawing.Step, transform: CGAffineTransform, cuts: [Cut], clip: Clip? = nil, grid: (LoomPixelImage) -> LoomPixelGrid?) {
        let shape: LoomShapeCoverage.Shape?, source: Source?
        var stroke: CGFloat?
        switch step.content {
        case let .clear(rect):
            (shape, source) = (.rect(rect), nil)
        case let .fill(color, rect):
            (shape, source) = (.rect(rect), .color(Self.premultiplied(Self.parts(color))))
        case let .ellipse(color, rect):
            (shape, source) = (.ellipse(rect), .color(Self.premultiplied(Self.parts(color))))
        case let .ellipseStroke(color, rect, width):
            (shape, source, stroke) = (.ellipse(rect), .color(Self.premultiplied(Self.parts(color))), width)
        case let .line(label, rect):
            guard let image = label.centeredPicture(size: rect.size, scale: hypot(transform.a, transform.b)) else { return }
            return draw(.init(content: .image(image, rect, .automatic), blend: step.blend, opacity: step.opacity, transform: step.transform, masks: step.masks), transform: transform, cuts: cuts, clip: clip, grid: grid)
        case let .image(image, rect, quality):
            guard let visible = LoomShapeCoverage(.rect(rect), transform: transform)?.visible(in: width, height), let grid = grid(image),
                  let sampler = LoomPixelSampler(grid, in: rect, quality: quality, place: transform.inverted(), visible: visible) else { return }
            (shape, source) = (.rect(rect), .picture(sampler))
        case let .gradient(colors, locations, start, end):
            guard transform.a * transform.d - transform.b * transform.c != 0,
                  let ramp = LoomLinearRamp(colors.map(Self.parts), locations: locations, from: start, to: end, place: transform.inverted()) else { return }
            (shape, source) = (nil, .ramp(ramp))
        }
        let area = shape.flatMap { shape in stroke.map { LoomShapeCoverage.ring(shape.bounds, width: $0, transform: transform) } ?? LoomShapeCoverage(shape, transform: transform) }
        guard shape == nil || area != nil else { return }
        let columns = (area?.columns(in: width) ?? 0 ..< width).clamped(to: clip?.columns ?? 0 ..< width), opacity = Float(max(0, min(1, step.opacity)))
        guard !columns.isEmpty else { return }
        var row = area?.row(over: columns), cutRows = cuts.map { $0.area.row(over: columns) }
        var coverage = [Float](repeating: 1, count: columns.count), colors = [SIMD4<Float>](repeating: .zero, count: columns.count), shades = colors
        let replaces = step.blend == .copy && !isOpaque, filled = SIMD4<UInt8>(0, 0, 0, isOpaque ? 255 : 0)
        var plain: SIMD4<UInt8>?, copied: LoomPixelSampler?
        switch source {
        case nil: plain = filled
        case let .color(color)?:
            let color = color * opacity
            for index in colors.indices { colors[index] = color }
            if step.blend == .copy || step.blend == .normal && color.w == 1 { plain = LoomPixelGrid.levels(color * 255) | filled }
        case let .picture(sampler)? where sampler.isCopied && opacity == 1 && (step.blend == .normal || replaces): copied = sampler
        default: break
        }
        for y in (area?.rows(in: height) ?? 0 ..< height).clamped(to: clip?.rows ?? 0 ..< height) {
            if let area, row != nil { area.fill(&row!, columns: columns, y: y) }
            if let row {
                coverage = row.values
            } else {
                for index in coverage.indices { coverage[index] = 1 }
            }
            for (place, cut) in cuts.enumerated() {
                cut.area.fill(&cutRows[place], columns: columns, y: y)
                cut.sampler?.fill(&shades, columns: columns, y: y, opacity: 1, where: cutRows[place].values)
                for index in coverage.indices { coverage[index] *= cutRows[place].values[index] * (cut.sampler == nil ? 1 : shades[index].w) }
            }
            if let clip {
                if clip.isCrisp { for index in coverage.indices { coverage[index] = Clip.crisp(coverage[index]) } }
                if let mask = clip.mask { for (index, x) in columns.enumerated() { coverage[index] *= mask[y * width + x] } }
            }
            let start = y * bytesPerRow + columns.lowerBound * 4
            if let bytes = copied?.row(columns, y: y), coverage.allSatisfy({ $0 == 1 }), replaces || LoomPixelGrid.isOpaque(bytes) {
                pixels.replaceSubrange(start ..< start + bytes.count, with: bytes)
                continue
            }
            switch source {
            case let .ramp(ramp)?: ramp.fill(&colors, columns: columns, y: y, opacity: opacity)
            case let .picture(sampler)?: sampler.fill(&colors, columns: columns, y: y, opacity: opacity, where: coverage)
            default: break
            }
            let mix = Mix(colors: colors, coverage: coverage, plain: plain, filled: filled)
            guard source != nil else {
                mix.draw(on: &pixels, at: start) { _, _ in .zero }
                continue
            }
            switch step.blend {
            case .normal: mix.draw(on: &pixels, at: start) { $0 + $1 * (1 - $0.w) }
            case .copy: mix.draw(on: &pixels, at: start) { color, _ in color }
            case .softLight: mix.draw(on: &pixels, at: start, Self.softLight)
            case .sourceIn: mix.draw(on: &pixels, at: start) { $0 * $1.w }
            case .destinationIn: mix.draw(on: &pixels, at: start) { $1 * $0.w }
            case .destinationOut: mix.draw(on: &pixels, at: start) { $1 * (1 - $0.w) }
            case .difference: mix.draw(on: &pixels, at: start, Self.difference)
            }
        }
    }

    private struct Mix {
        let colors: [SIMD4<Float>]
        let coverage: [Float]
        let plain: SIMD4<UInt8>?
        let filled: SIMD4<UInt8>

        func draw(on pixels: inout [UInt8], at start: Int, _ blend: (_ color: SIMD4<Float>, _ under: SIMD4<Float>) -> SIMD4<Float>) {
            var at = start
            for index in coverage.indices {
                let part = coverage[index]
                if part == 1, let plain {
                    pixels[pixel: at] = plain
                } else if part > 0 {
                    let under = LoomPixelGrid.color(pixels[pixel: at]), color = blend(colors[index], under)
                    let mixed = part < 1 ? under * (1 - part) + color * part : color
                    pixels[pixel: at] = LoomPixelGrid.levels(mixed * 255) | filled
                }
                at &+= 4
            }
        }
    }

    private static func difference(_ source: SIMD4<Float>, over under: SIMD4<Float>) -> SIMD4<Float> {
        var result = source + under - 2 * pointwiseMin(source * under.w, under * source.w)
        result.w = source.w + under.w * (1 - source.w)
        return result
    }

    private static func softLight(_ source: SIMD4<Float>, over under: SIMD4<Float>) -> SIMD4<Float> {
        guard source.w > 0, under.w > 0 else { return source + under * (1 - source.w) }
        var result = source * (1 - under.w) + under * (1 - source.w)
        for channel in 0 ..< 3 {
            let top = source[channel] / source.w, below = under[channel] / under.w
            let value = below + (2 * top - 1) * below * (1 - below)
            result[channel] += value * source.w * under.w
        }
        result.w = source.w + under.w * (1 - source.w)
        return result
    }
}
