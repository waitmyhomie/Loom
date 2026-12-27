import LoomCore
import LoomSIMD

struct RasterDetail3D: Equatable {
    var step = 1
    var isPlain = false
}

struct RasterMaterial3D {
    let node: ObjectIdentifier
    let slot: Int
    let arguments: [SIMD4<Float>]
    var inputs: RasterMaterialInputs3D?
    let model: (F3, F3, F3)
    let eye: F3
    let localEye: F3
    let light: F4
    let viewport: SIMD2<Float>
    let time: Float
    let scale: Float
    let cost: Double
    let plain: RasterSurface3D
    var triangles = 0..<0
    var vertices = 0..<0
    var blocks = SIMD8<Double>.zero
    var shared = 8
    var detail = RasterDetail3D()

    var step: Int {
        get { detail.step }
        set { detail.step = newValue }
    }
    var isPlain: Bool {
        get { detail.isPlain }
        set { detail.isPlain = newValue }
    }
    var work: Double { work(step: step) }

    func work(detail: RasterDetail3D) -> Double { detail.isPlain ? 0 : work(step: detail.step) }

    func work(step: Int) -> Double { cost * blocks[step.trailingZeroBitCount] }

    static func reset(_ machine: LoomShaderMachine) { machine.sampler = { _, _, _ in .zero } }

    func bind(_ machine: LoomShaderMachine) {
        if let inputs { machine.sampler = inputs.forOneLane.sample } else { Self.reset(machine) }
        let (x, y, z) = model
        machine.set(.camera, SIMD4(eye, 1))
        machine.set(.light, light)
        machine.set(.viewport, SIMD4(viewport.x, viewport.y, 0, 0))
        machine.set(.time, SIMD4(time, 0, 0, 0))
        machine.set(.scale, SIMD4(scale, 0, 0, 0))
        machine.set(.surfaceModel, [x.x, x.y, x.z, y.x, y.y, y.z, z.x, z.y, z.z])
        for i in 0..<8 { machine.setArgument(i, i < arguments.count ? arguments[i] : .zero) }
    }

    func color(_ machine: LoomShaderMachine, world: F3, normal: F3, base: F4, screen: SIMD2<Float>, local: F3, localNormal: F3) -> F4 {
        machine.set(.surfaceWorld, SIMD4(world, 0))
        machine.set(.surfaceNormal, RasterMath3D.unit(F4(normal, 0)))
        machine.set(.surfaceColor, base)
        machine.set(.surfaceView, RasterMath3D.unit(F4(eye - world, 0)))
        machine.set(.surfaceScreen, SIMD4(screen.x, screen.y, 0, 0))
        machine.set(.surfaceLocal, SIMD4(local, 0))
        machine.set(.surfaceLocalNormal, RasterMath3D.unit(F4(localNormal, 0)))
        machine.set(.surfaceLocalView, RasterMath3D.unit(F4(localEye - local, 0)))
        return machine.run()
    }

    func colors(_ machine: LoomShaderMachine, world: RasterQuad3D, normal: RasterQuad3D, base: (F4, F4, F4, F4), screen: (F4, F4),
                local: RasterQuad3D, localNormal: RasterQuad3D, _ points: SIMDMask<SIMD4<Int32>>) -> RasterQuad3D {
        func set(_ input: LoomShaderInput, _ v: RasterQuad3D) { machine.set(input, lanes: v.x, v.y, v.z) }
        set(.surfaceWorld, world)
        set(.surfaceNormal, normal.unit)
        machine.set(.surfaceColor, lanes: base.0, base.1, base.2, base.3)
        set(.surfaceView, (RasterQuad3D(F4(eye, 0)) - world).unit)
        machine.set(.surfaceScreen, lanes: screen.0, screen.1)
        set(.surfaceLocal, local)
        set(.surfaceLocalNormal, localNormal.unit)
        set(.surfaceLocalView, (RasterQuad3D(F4(localEye, 0)) - local).unit)
        let color = machine.run(points)
        return RasterQuad3D(color.x, color.y, color.z)
    }
}

struct RasterBlocks3D {
    private struct Block {
        var stamp = 0
        var owner: UInt32 = 0
        var color = F4.zero
    }

    private var table: [Block] = []
    private var rest: [UInt64: F4] = [:]
    private var columns = 0
    private var stamp = 0
    private var band = -1
    var clashed = false

    var bytes: Int { table.capacity * MemoryLayout<Block>.stride + rest.capacity * (MemoryLayout<UInt64>.stride + MemoryLayout<F4>.stride) }

    mutating func begin(width: Int, isCoarse: Bool) {
        band = -1
        columns = width / 2 + 1
        let count = isCoarse ? columns * RasterShaderBand3D.bandHeight / 2 : 0
        if table.count != count { table = Array(repeating: Block(), count: count) }
    }

    mutating func enter(_ band: Int) {
        guard band != self.band else { return }
        (self.band, stamp, clashed) = (band, stamp + 1, false)
        if !rest.isEmpty { rest.removeAll(keepingCapacity: true) }
    }

    private static func key(_ owner: UInt32, _ column: Int, _ line: Int) -> UInt64 { UInt64(owner) << 32 | UInt64(column) << 8 | UInt64(line) }

    func color(_ owner: UInt32, column: Int, line: Int) -> F4? {
        let block = table[line * columns + column]
        if block.stamp == stamp, block.owner == owner { return block.color }
        return rest.isEmpty ? nil : rest[Self.key(owner, column, line)]
    }

    mutating func keep(_ color: F4, _ owner: UInt32, column: Int, line: Int) {
        let at = line * columns + column, old = table[at]
        if old.stamp == stamp { rest[Self.key(old.owner, column, line)] = old.color }
        table[at] = Block(stamp: stamp, owner: owner, color: color)
    }

    func pixel(_ owner: UInt32, column: Int, line: Int) -> F4? { rest[Self.key(owner, column, line)] }

    mutating func keepPixel(_ color: F4, _ owner: UInt32, column: Int, line: Int) { rest[Self.key(owner, column, line)] = color }
}

final class RasterMaterialLane3D {
    private struct Point {
        var world = F3.zero, normal = F3.zero, local = F3.zero, localNormal = F3.zero
        var base = F4.zero
        var screen = SIMD2<Float>.zero
    }

    private let programs: [LoomShaderProgram]
    private var machines: [LoomShaderMachine?]
    private var bound: [Int]
    private var blocks = RasterBlocks3D()
    private var ids: [SIMD4<UInt32>] = []
    private var top = 0
    private var last = (triangle: UInt32.max, owner: UInt32.max)
    private(set) var runs = 0

    var bytes: Int { machines.reduce(0) { $0 + ($1?.bytes ?? 0) } + blocks.bytes }

    init(_ programs: [LoomShaderProgram]) {
        self.programs = programs
        machines = Array(repeating: nil, count: programs.count)
        bound = Array(repeating: -1, count: programs.count)
    }

    func begin(width: Int, isCoarse: Bool) {
        for i in bound.indices { bound[i] = -1 }
        blocks.begin(width: width, isCoarse: isCoarse)
        (runs, last) = (0, (.max, .max))
    }

    func dropInputs() {
        for case let machine? in machines { RasterMaterial3D.reset(machine) }
    }

    func hold(_ ids: [SIMD4<UInt32>], top: Int) { (self.ids, self.top) = (ids, top) }

    private func machine(_ index: Int, _ material: RasterMaterial3D) -> LoomShaderMachine? {
        let slot = material.slot
        if machines[slot] == nil { machines[slot] = try? LoomShaderMachine(programs[slot]) }
        guard let machine = machines[slot] else { return nil }
        if bound[slot] != index {
            bound[slot] = index
            material.bind(machine)
        }
        return machine
    }

    func colors(_ frame: RasterMaterialFrame3D, _ triangle: UInt32, _ index: Int, _ shares: RasterQuad3D, x: Int, y: Int, _ seen: SIMDMask<SIMD4<Int32>>, clashes: Bool) -> RasterQuad3D {
        var held = RasterBlocks3D()
        swap(&held, &blocks)
        defer { swap(&held, &blocks) }
        held.enter(y / RasterShaderBand3D.bandHeight)
        let step = frame.materials[index].step
        if step > 1 { return coarse(frame, triangle, index, step, x: x, y: y, seen, &held) }
        if clashes { held.clashed = true }
        guard held.clashed else { return shaded(frame, triangle, index, shares, x: x, y: y, seen) }
        let line = y % RasterShaderBand3D.bandHeight
        var colors = RasterQuad3D(F4.zero), points = seen
        for i in 0..<4 where seen[i] {
            guard let color = held.pixel(triangle, column: x + i, line: line) else { continue }
            (colors.x[i], colors.y[i], colors.z[i], points[i]) = (color.x, color.y, color.z, false)
        }
        guard any(points) else { return colors }
        let made = shaded(frame, triangle, index, shares, x: x, y: y, points)
        for i in 0..<4 where points[i] {
            (colors.x[i], colors.y[i], colors.z[i]) = (made.x[i], made.y[i], made.z[i])
            if clashes { held.keepPixel(F4(made[i], 0), triangle, column: x + i, line: line) }
        }
        return colors
    }

    private func coarse(_ frame: RasterMaterialFrame3D, _ triangle: UInt32, _ index: Int, _ step: Int, x: Int, y: Int, _ seen: SIMDMask<SIMD4<Int32>>,
                        _ held: inout RasterBlocks3D) -> RasterQuad3D {
        if last.triangle != triangle { last = (triangle, owner(frame, triangle, index)) }
        let owner = last.owner, line = (y - top) / step
        var colors = RasterQuad3D(F4.zero)
        for i in 0..<4 where seen[i] {
            let column = (x + i) / step
            var color = held.color(owner, column: column, line: line)
            if color == nil {
                var points = (Point(), Point(), Point(), Point()), columns = SIMD4(repeating: column), count = 1
                points.0 = middle(frame, owner, index, column, line, step) ?? point(frame, triangle, x: x + i, y: y)
                for next in column + 1..<column + 4 where next * step < frame.width && held.color(owner, column: next, line: line) == nil {
                    guard let made = middle(frame, owner, index, next, line, step) else { continue }
                    if count == 1 { points.1 = made } else if count == 2 { points.2 = made } else { points.3 = made }
                    columns[count] = next
                    count += 1
                }
                let made = shaded(points, count, frame.materials[index], index)
                for k in 0..<count { held.keep(F4(made[k], 0), owner, column: columns[k], line: line) }
                color = F4(made[0], 0)
            }
            if let color { (colors.x[i], colors.y[i], colors.z[i]) = (color.x, color.y, color.z) }
        }
        return colors
    }

    private func owner(_ frame: RasterMaterialFrame3D, _ triangle: UInt32, _ index: Int) -> UInt32 {
        let material = frame.materials[index]
        if material.step.trailingZeroBitCount >= material.shared { return .max - UInt32(index) }
        guard triangle > 0 else { return triangle }
        let a = frame.triangles[Int(triangle)], b = frame.triangles[Int(triangle) - 1]
        guard a.surface == b.surface else { return triangle }
        func meets(_ corner: Int32) -> Int { corner == b.a || corner == b.b || corner == b.c ? 1 : 0 }
        guard meets(a.a) + meets(a.b) + meets(a.c) == 2 else { return triangle }
        let normal = frame.vertices[Int(a.a)].normal
        func agrees(_ corner: Int32) -> Bool { frame.vertices[Int(corner)].normal == normal }
        return agrees(a.b) && agrees(a.c) && agrees(b.a) && agrees(b.b) && agrees(b.c) ? triangle - 1 : triangle
    }

    private func middle(_ frame: RasterMaterialFrame3D, _ owner: UInt32, _ index: Int, _ column: Int, _ line: Int, _ step: Int) -> Point? {
        let half = step / 2, x: Int = min(column * step + half, frame.width - 1), y: Int = min(line * step + half, frame.height - 1 - top)
        let found = ids[y * frame.width + x]
        for i in 0..<4 where found[i] > 0 && (i == 0 || found[i] != found[i - 1]) {
            let triangle = found[i] - 1
            if frame.surfaces[Int(frame.triangles[Int(triangle)].surface)].shader == index, self.owner(frame, triangle, index) == owner {
                return point(frame, triangle, x: x, y: y + top)
            }
        }
        return nil
    }

    private func point(_ frame: RasterMaterialFrame3D, _ triangle: UInt32, x: Int, y: Int) -> Point {
        let t = frame.triangles[Int(triangle)], weight = t.weight + t.weightX * Float(x - Int(t.minX)) + t.weightY * Float(y - Int(t.minY)), sum = weight.sum()
        let s = sum > 0 ? weight / sum : F3(repeating: 1 / 3)
        let a = frame.vertices[Int(t.a)], b = frame.vertices[Int(t.b)], c = frame.vertices[Int(t.c)]
        let p = frame.locals[a.glyph], q = frame.locals[b.glyph], r = frame.locals[c.glyph]
        func mixed(_ a: F3, _ b: F3, _ c: F3) -> F3 { a + (b - a) * s.y + (c - a) * s.z }
        return Point(world: mixed(a.world, b.world, c.world), normal: mixed(a.normal, b.normal, c.normal), local: mixed(p.point, q.point, r.point),
                     localNormal: mixed(p.normal, q.normal, r.normal), base: a.color + (b.color - a.color) * s.y + (c.color - a.color) * s.z,
                     screen: SIMD2(Float(x) + 0.5, Float(y) + 0.5) / SIMD2(Float(frame.width), Float(frame.height)))
    }

    private func shaded(_ points: (Point, Point, Point, Point), _ count: Int, _ material: RasterMaterial3D, _ index: Int) -> RasterQuad3D {
        guard let machine = machine(index, material) else { return RasterQuad3D(F4.zero) }
        runs += count
        let (a, b, c, d) = points
        if count == 1 {
            return RasterQuad3D(material.color(machine, world: a.world, normal: a.normal, base: a.base, screen: a.screen, local: a.local, localNormal: a.localNormal))
        }
        func quad(_ a: F3, _ b: F3, _ c: F3, _ d: F3) -> RasterQuad3D { RasterQuad3D(F4(a.x, b.x, c.x, d.x), F4(a.y, b.y, c.y, d.y), F4(a.z, b.z, c.z, d.z)) }
        return material.colors(machine, world: quad(a.world, b.world, c.world, d.world), normal: quad(a.normal, b.normal, c.normal, d.normal),
                               base: (F4(a.base.x, b.base.x, c.base.x, d.base.x), F4(a.base.y, b.base.y, c.base.y, d.base.y),
                                      F4(a.base.z, b.base.z, c.base.z, d.base.z), F4(a.base.w, b.base.w, c.base.w, d.base.w)),
                               screen: (F4(a.screen.x, b.screen.x, c.screen.x, d.screen.x), F4(a.screen.y, b.screen.y, c.screen.y, d.screen.y)),
                               local: quad(a.local, b.local, c.local, d.local), localNormal: quad(a.localNormal, b.localNormal, c.localNormal, d.localNormal),
                               SIMD4(0, 1, 2, 3) .< Int32(count))
    }

    private func shaded(_ frame: RasterMaterialFrame3D, _ triangle: UInt32, _ index: Int, _ shares: RasterQuad3D, x: Int, y: Int, _ seen: SIMDMask<SIMD4<Int32>>) -> RasterQuad3D {
        let material = frame.materials[index]
        guard let machine = machine(index, material) else { return RasterQuad3D(F4.zero) }
        let t = frame.triangles[Int(triangle)], a = frame.vertices[Int(t.a)], b = frame.vertices[Int(t.b)], c = frame.vertices[Int(t.c)]
        let p = frame.locals[a.glyph], q = frame.locals[b.glyph], r = frame.locals[c.glyph]
        for i in 0..<4 where seen[i] { runs += 1 }
        func part(_ a: Float, _ b: Float, _ c: Float) -> F4 { F4(repeating: a) + shares.y * (b - a) + shares.z * (c - a) }
        func mixed(_ a: F3, _ b: F3, _ c: F3) -> RasterQuad3D { RasterQuad3D(part(a.x, b.x, c.x), part(a.y, b.y, c.y), part(a.z, b.z, c.z)) }
        return material.colors(machine, world: mixed(a.world, b.world, c.world), normal: mixed(a.normal, b.normal, c.normal),
                               base: (part(a.color.x, b.color.x, c.color.x), part(a.color.y, b.color.y, c.color.y),
                                      part(a.color.z, b.color.z, c.color.z), part(a.color.w, b.color.w, c.color.w)),
                               screen: ((SIMD4(0, 1, 2, 3) + Float(x) + 0.5) / material.viewport.x, F4(repeating: (Float(y) + 0.5) / material.viewport.y)),
                               local: mixed(p.point, q.point, r.point), localNormal: mixed(p.normal, q.normal, r.normal), seen)
    }
}

final class RasterMaterials3D {
    static let laneWork = 2.5e7
    static let work = laneWork * 4
    static let stillWork = work * 60
    static let perRun = 30.0
    static let margin = 0.75

    private var slots: [String: Int?] = [:]
    private var programs: [LoomShaderProgram] = []
    private var lanes: [RasterMaterialLane3D] = []
    private(set) var machines: [LoomShaderMachine] = []
    private var steps: [ObjectIdentifier: Int] = [:]
    private var plain: Set<ObjectIdentifier> = []
    private var share = work

    var bytes: Int { machines.reduce(0) { $0 + $1.bytes } + lanes.reduce(0) { $0 + $1.bytes } }
    var runs: Int { lanes.reduce(0) { $0 + $1.runs } }

    func machine(_ name: String, kind: LoomShaderKind, in scene: Scene3DModel) -> LoomShaderMachine? {
        slot(name, kind: kind, in: scene).map { machines[$0] }
    }

    func slot(_ name: String, kind: LoomShaderKind = .material, in scene: Scene3DModel) -> Int? {
        if let known = slots[name] { return known }
        guard let program = scene.portableMaterials[name], program.kind == kind, let machine = try? LoomShaderMachine(program), machine.cost.isFinite else {
            slots[name] = .some(nil)
            return nil
        }
        slots[name] = programs.count
        programs.append(program)
        machines.append(machine)
        lanes = []
        return programs.count - 1
    }

    func dropInputs() {
        machines.forEach(RasterMaterial3D.reset)
        lanes.forEach { $0.dropInputs() }
    }

    func settle(_ materials: inout [RasterMaterial3D]) {
        dropInputs()
        let before = share, order = materials.indices.map { (at: $0, least: materials[$0].work(step: RasterShaderBand3D.bandHeight)) }.sorted { $0.least > $1.least }
        for (at, least) in order { materials[at].isPlain = !(least <= Self.work) || plain.contains(materials[at].node) }
        var sum = order.reduce(0) { materials[$1.at].isPlain ? $0 : $0 + $1.least }
        for (at, least) in order where sum > Self.work && !materials[at].isPlain {
            materials[at].isPlain = true
            sum -= least
        }
        for (at, least) in order.reversed() where materials[at].isPlain && sum + least <= Self.work * Self.margin {
            materials[at].isPlain = false
            sum += least
        }
        share = Self.work
        while share > 1, share > before && fit(&materials, remembering: false) > Self.work * Self.margin || fit(&materials, remembering: true) > Self.work { share /= 2 }
        plain = Set(materials.lazy.filter(\.isPlain).map(\.node))
        steps = Dictionary(materials.lazy.filter { $0.step > 1 }.map { ($0.node, $0.step) }, uniquingKeysWith: max)
    }

    static func sharpened(_ materials: [RasterMaterial3D]) -> [RasterDetail3D]? {
        var detail = materials.map(\.detail), left = stillWork - materials.reduce(0) { $0 + $1.work(detail: $1.detail) }
        for i in materials.indices.sorted(by: { materials[$0].work(step: 1) < materials[$1].work(step: 1) }) {
            let held = materials[i].work(detail: detail[i])
            var finer = RasterDetail3D(step: 1, isPlain: false)
            while finer.step <= RasterShaderBand3D.bandHeight, !(materials[i].work(step: finer.step) - held <= left) { finer.step *= 2 }
            guard finer.step < (detail[i].isPlain ? RasterShaderBand3D.bandHeight + 1 : detail[i].step) else { continue }
            left -= materials[i].work(step: finer.step) - held
            detail[i] = finer
        }
        return zip(detail, materials).contains { $0 != $1.detail } ? detail : nil
    }

    private func fit(_ materials: inout [RasterMaterial3D], remembering: Bool) -> Double {
        let largest = RasterShaderBand3D.bandHeight
        var sum = 0.0
        for i in materials.indices where !materials[i].isPlain {
            let known = remembering ? steps[materials[i].node] ?? 1 : 1
            materials[i].step = 1
            while materials[i].step < largest, materials[i].work > share * (materials[i].step < known ? Self.margin : 1) { materials[i].step *= 2 }
            sum += materials[i].work
        }
        return sum
    }

    static func isFlat(_ machine: LoomShaderMachine) -> Bool {
        ![LoomShaderInput.surfaceWorld, .surfaceView, .surfaceScreen, .surfaceLocal, .surfaceLocalView].contains { machine.uses($0) }
    }

    func lanes(_ count: Int, width: Int, isCoarse: Bool) -> [RasterMaterialLane3D] {
        while lanes.count < count { lanes.append(RasterMaterialLane3D(programs)) }
        for lane in lanes { lane.begin(width: width, isCoarse: isCoarse) }
        return lanes
    }

    static func arguments(_ values: [Value]) -> [SIMD4<Float>] {
        func number(_ v: Value) -> Float { Float(max(-1e6, min(1e6, v.asDouble ?? 0))) }
        return values.prefix(8).map { value in
            switch value {
            case .int, .double, .bool: return SIMD4(number(value), 0, 0, 0)
            case let .list(items):
                var out = SIMD4<Float>(0, 0, 0, 0)
                for (i, item) in items.prefix(4).enumerated() { out[i] = number(item) }
                return out
            case .string:
                let c = SceneColor3D.packed(value, 0)
                return SIMD4(Float(c & 255), Float((c >> 8) & 255), Float((c >> 16) & 255), Float(c >> 24)) / 255
            default: return SIMD4(0, 0, 0, 0)
            }
        }
    }

    static func inverse(_ m: (F3, F3, F3)) -> (F3, F3, F3) {
        let (a, b, c) = m
        let r0 = simd_cross(b, c), r1 = simd_cross(c, a), r2 = simd_cross(a, b)
        let d = (a * r0).sum()
        let k: Float = abs(d) > 1e-12 ? 1 / d : 0
        let x = r0 * k, y = r1 * k, z = r2 * k
        return (F3(x.x, y.x, z.x), F3(x.y, y.y, z.y), F3(x.z, y.z, z.z))
    }
}
