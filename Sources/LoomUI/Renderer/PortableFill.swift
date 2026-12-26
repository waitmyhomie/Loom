import Foundation
import LoomCore
@_spi(LoomDesktop) import LoomUI

final class PortableFills {
    static let movingSide = 1024.0
    static let stillSide = 1024.0
    private static let placedMovingSide = 128.0
    private static let placedStillSide = 384.0
    private static let movingWork = 2e6
    private static let stillWork = 2e7
    private static let leastWork = movingWork / 32
    private static let chainWork = 4e6
    private static let sharpeningWork = 6e6
    private static let mostChainWork = 6e8
    private static let runs = 0.1
    private static let settles = 2.0
    static let keptTurns = 300
    private static let mostKeptBytes = 32 << 20

    private struct Key: Equatable {
        let width: Int
        let height: Int
        let size: CGSize
        let arguments: [SIMD4<Float>]
        let time: Float
        var place = ""
        var count = 0
        var name = ""
        var inputs: [BoundInput] = []
        var passes: [LoomShaderPass] = []
        var records: UInt32?
        var shader = ""
        var image: InstanceImage?
        var atlas: GlyphAtlas?
    }

    private final class Shown {
        var key: Key?
        var bgra: [UInt8] = []
        var width = 0
        var chain: ShaderChain?
        var passWork: (pixel: Double, fit: Double)?
        var changed = -Double.infinity
        var sharpens = 0.0
        var isKept: Bool { key?.passes.isEmpty == false }
        var rows = 1
        var turn = 0
        var order = 0
        var moves = false
        var cost = 0.0
        var drawn = 0
        var drawRank = 0
        var mayDraw = true
        var wanted: InstanceImage?
        var loaded = 0
        var loadRank = 0
        var mayLoad = true
    }

    private let programs: [String: LoomShaderProgram]
    private var machines: [String: LoomShaderMachine] = [:]
    private var works: [String: Double] = [:]
    private var shown: [ObjectIdentifier: Shown] = [:]
    private var spent = 0.0
    private var movers = 0
    private var lastMovers = 0
    private var sharpened = PortableFills.sharpeningWork
    var drawsOneFrame = false
    private(set) var computed = 0
    let shaders: DocumentShaders
    let textures = ShaderTextures()
    let atlases = GlyphAtlases()
    private var recorded = 0.0
    private var movingLists = 0
    private var painted = 0
    private static let recordSide = 512.0
    private static let glyphSide = 1024.0
    private static let leastRecordSide = 96.0
    private static let recordBudget = 4e6
    private static let movingBudget = 3e6
    private static let boxWork = 4.0
    private static let recordWork = 8.0
    private static let pixelWork = 12.0
    private static let texturePixels = 4 * 1_048_576
    private var remainingPixels = texturePixels
    private var instancePixels: [InstanceImage: (pixels: InstancePixels, turn: Int)] = [:]

    init(_ document: Document) {
        shaders = DocumentShaders(document)
        programs = shaders.infos.compactMapValues { LoomShaderCode.program($0).flatMap { [.fill, .instance, .place].contains($0.kind) ? $0 : nil } }
    }

    func draws(_ name: String) -> Bool { programs[name]?.kind == .fill }

    func instances(_ name: String) -> Bool { programs[name]?.kind == .instance }

    func places(_ name: String, with place: String) -> Bool { programs[name]?.kind == .instance && programs[place]?.kind == .place }

    private func machine(_ name: String) -> LoomShaderMachine? {
        if let known = machines[name] { return known }
        guard let program = programs[name], let made = try? LoomShaderMachine(program) else { return nil }
        machines[name] = made
        return made
    }

    private func hold(_ e: Element, turn: Int) -> Shown {
        let id = ObjectIdentifier(e), held = shown[id] ?? Shown()
        shown[id] = held
        held.turn = turn
        return held
    }

    func picture(_ name: String, for e: Element, size: CGSize, magnitude: Double, arguments: ShaderArguments, inputs: [BoundInput] = [], time: Float, moving: Bool, turn: Int) -> (bgra: [UInt8], width: Int)? {
        guard let shader = shaders[name], shader.kind == .fill, size.width > 0, size.height > 0 else { return nil }
        let work = moving ? max(Self.movingWork - spent, Self.leastWork) : Self.stillWork
        let (width, height) = Self.sides(size, magnitude, moving, cost: shader.cost, work: work)
        let held = hold(e, turn: turn)
        held.chain = nil
        let key = Key(width: width, height: height, size: size, arguments: arguments.values, time: time, inputs: inputs)
        if held.key == key { return (held.bgra, width) }
        guard let made = shader.picture(width: width, height: height, size: size, arguments: arguments.values, time: time, inputs: inputs) else { return nil }
        if moving { spent += shader.cost * Double(width * height) }
        held.key = key
        held.bgra = made.bgra
        computed += 1
        return (made.bgra, width)
    }

    private static func sides(_ size: CGSize, _ magnitude: Double, _ moving: Bool, cost: Double = 0, work: Double = .infinity, limit: Double? = nil) -> (Int, Int) {
        let wanted = max(Double(size.width), Double(size.height)) * magnitude, area = Double(size.width) * Double(size.height) * magnitude * magnitude
        let cap = limit ?? (moving ? movingSide : stillSide)
        let fit = min(1, cap / max(1, wanted), (work / max(1, cost * area)).squareRoot())
        func side(_ length: CGFloat) -> Int { max(1, Int((Double(length) * magnitude * fit).rounded())) }
        return (side(size.width), side(size.height))
    }

    func chain(_ name: String, _ passes: [LoomShaderPass], for e: Element, size: CGSize, magnitude: Double, arguments: ShaderArguments, inputs: [BoundInput] = [], time: Float, moving: Bool,
               loading: Bool = false, now: Double = 0, turn: Int) -> (bgra: [UInt8], width: Int, wait: Double?)? {
        guard let shader = shaders[name], shader.kind == .fill, size.width > 0, size.height > 0 else { return nil }
        let steps = [ShaderStep(shader: shader, arguments: arguments.values)] + passes.map { ShaderStep($0, shaders) }
        let cost = steps.reduce(0) { $0 + $1.cost }
        func sides(_ work: Double) -> (Int, Int) { Self.sides(size, magnitude, moving, cost: cost, work: work) }
        func chain(_ sides: (Int, Int)) -> ShaderChain { ShaderChain(steps: steps, width: sides.0, height: sides.1, size: size, time: time, inputs: inputs) }
        func share() -> Double {
            movers += 1
            return min(Self.movingWork, Self.chainWork / Double(max(movers, lastMovers)))
        }
        let whole = sides(moving ? share() : Self.mostChainWork), held = hold(e, turn: turn)
        let key = Key(width: whole.0, height: whole.1, size: size, arguments: arguments.values, time: time, name: name, inputs: inputs, passes: passes)
        if held.key != key {
            let since = moving ? .infinity : now - held.changed
            let quick = moving || drawsOneFrame ? whole : sides(since < Self.runs ? share() : since < Self.settles ? Self.stillWork : Self.sharpeningWork)
            var work = Double.infinity
            guard let made = chain(quick).advance(&work) else { return nil }
            held.key = key
            held.bgra = made.bgra
            held.width = made.width
            held.chain = quick == whole ? nil : chain(whole)
            if !moving, !loading { held.changed = now }
            held.sharpens = since < Self.runs ? now + 2 * Self.runs : since < Self.settles ? now + Self.settles : now
            computed += 1
        } else if let chain = held.chain, sharpened > 0, now >= held.sharpens {
            if let made = chain.advance(&sharpened) {
                held.bgra = made.bgra
                held.width = made.width
                held.chain = nil
            } else if chain.failed {
                held.chain = nil
            }
        }
        return (held.bgra, held.width, held.chain == nil ? nil : max(1.0 / 60, held.sharpens - now))
    }

    func placed(_ name: String, place: String, count: Int, for e: Element, size: CGSize, magnitude: Double, arguments: ShaderArguments, time: Float, moving: Bool, turn: Int) -> (bgra: [UInt8], width: Int)? {
        guard let fragment = machine(name), let placer = machine(place), size.width > 0, size.height > 0 else { return nil }
        let (width, height) = Self.sides(size, magnitude, moving, limit: moving ? Self.placedMovingSide : Self.placedStillSide)
        let held = hold(e, turn: turn)
        let key = Key(width: width, height: height, size: size, arguments: arguments.values, time: time, place: place, count: count)
        if held.key == key { return (held.bgra, width) }
        var color = [SIMD4<Float>](repeating: .zero, count: width * height)
        LoomPlacedSprites.draw(fragment: fragment, placer: placer, count: count, size: SIMD2(Float(size.width), Float(size.height)), width: width, height: height,
                               time: time, arguments: arguments.values, into: &color)
        let bgra = InstanceRaster.bgra(color)
        held.key = key
        held.bgra = bgra
        computed += 1
        return (bgra, width)
    }

    private func pixels(_ image: InstanceImage, for held: Shown, turn: Int) -> (pixels: InstancePixels?, waits: Bool) {
        if let known = instancePixels[image] {
            instancePixels[image]?.turn = turn
            return (known.pixels, false)
        }
        guard let area = image.area else { return (nil, false) }
        held.wanted = image
        guard held.mayLoad, area <= remainingPixels else { return (nil, true) }
        remainingPixels -= area
        held.loaded = turn
        let made = image.pixels()
        if let made, image.stamp > 0 { instancePixels[image] = (made, turn) }
        return (made, false)
    }

    private func work(_ name: String) -> Double {
        if let known = works[name] { return known }
        let made = programs[name]?.work ?? 1
        works[name] = made
        return made
    }

    func records(_ name: String, targets: [LoomShaderInstanceSpec], positions: [[Float]], asset: LoomShaderTextureSpec?, image: InstanceImage?, atlas: GlyphAtlas? = nil, inputs: [BoundInput] = [], passes: [LoomShaderPass] = [],
                 for e: Element, size: CGSize, magnitude: Double, arguments: ShaderArguments, time: Float, moving: Bool, turn: Int) -> (picture: (bgra: [UInt8], width: Int)?, waits: Bool) {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0,
              magnitude.isFinite, magnitude > 0, targets.count == positions.count else { return (nil, false) }
        var fit = min(magnitude, (atlas == nil ? Self.recordSide : Self.glyphSide) / max(Double(size.width), Double(size.height)))
        func side(_ length: CGFloat) -> Int { max(1, Int((Double(length) * fit).rounded())) }
        var width = side(size.width), height = side(size.height)
        let held = hold(e, turn: turn)
        var key = Key(width: width, height: height, size: size, arguments: arguments.values, time: time, records: e.styleStamp, shader: name, image: image, atlas: atlas)
        (key.inputs, key.passes) = (inputs, passes)
        if !moving, held.key == key { return (held.bgra.isEmpty ? nil : (held.bgra, held.bgra.count / 4 / held.rows), false) }
        let holds = !held.bgra.isEmpty && held.key?.shader == name
        painted += 1
        held.order = painted
        held.moves = moving
        let last = holds ? (held.bgra, held.bgra.count / 4 / held.rows) : nil
        if moving, holds, !held.mayDraw { return (last, true) }
        let fragment = instances(name) ? machine(name) : nil
        var texture = atlas?.texture
        if let asset, let image, fragment != nil || name == "atlas" {
            let found = pixels(image, for: held, turn: turn)
            if found.waits { return (last, true) }
            texture = found.pixels.flatMap { InstanceTexture($0, columns: asset.columns, rows: asset.rows, linear: asset.linear) }
        }
        if !holds || held.key?.passes.map(\.name) != passes.map(\.name) { held.passWork = nil }
        held.key = nil
        guard fragment != nil || texture != nil else { return (nil, false) }
        let keeps = !moving && (asset == nil || texture != nil && image?.stamp != 0)
        let share = Self.movingBudget / Double(max(1, movingLists)), left = max(Self.movingBudget - recorded, Self.movingBudget / 16)
        let limit = keeps ? Self.recordBudget : holds ? share : min(share, left)
        let steps = passes.map { ShaderStep($0, shaders) }, chain = steps.reduce(0) { $0 + $1.cost }
        let weight = Self.pixelWork + (fragment == nil ? 0 : work(name))
        let cells = atlas?.cells ?? texture.map { LoomShaderAtlas($0.grid) }
        let packed = LoomShaderInstanceSpec.pack(targets, shown: positions, atlas: cells)
        let quads = targets.indices.compactMap { at -> LoomShaderQuad? in
            if atlas != nil, cells?.cell(index: targets[at].cell, glyph: targets[at].glyph) == nil { return nil }
            return LoomShaderQuad(packed, at: at)
        }
        func cost() -> Double {
            let pixels = InstanceRaster.pixels(quads, width: width, height: height, size: size)
            let known = held.passWork.map { $0.pixel * max(1, fit / $0.fit) } ?? chain
            return Double(width * height) * (1 + max(min(known, chain), chain * Self.recordBudget / Self.mostChainWork)) + Double(quads.count) * Self.recordWork + pixels.boxes * Self.boxWork + pixels.covered * weight
        }
        let whole = fit, least = Self.leastRecordSide / max(Double(size.width), Double(size.height))
        var spending = 0.0
        func settle() {
            fit = whole
            (width, height) = (side(size.width), side(size.height))
            spending = cost()
            while spending > (fit > least ? limit : Self.recordBudget), width > 1 || height > 1 {
                let next = fit * min(0.85, (limit / spending).squareRoot())
                fit = fit > least ? max(least, next) : next
                (width, height) = (side(size.width), side(size.height))
                spending = cost()
            }
        }
        func paint() -> [UInt8] {
            let raster = InstanceRaster(width: width, height: height, size: size, fragment: fragment, texture: texture, inputs: inputs, arguments: arguments.values, time: time)
            quads.forEach(raster.draw)
            let bgra = InstanceRaster.bgra(raster.color, covers: steps.isEmpty)
            if steps.isEmpty { return bgra }
            var work = Double.infinity
            let run = ShaderChain(steps: steps, width: width, height: height, size: size, time: time, inputs: inputs, over: ShaderPicture(bgra: bgra, width: width))
            let made = run.advance(&work)
            held.passWork = (run.workDone / Double(width * height), fit)
            return made?.bgra ?? []
        }
        settle()
        var bgra: [UInt8] = []
        if spending <= Self.recordBudget {
            let probes = !steps.isEmpty && held.passWork == nil, probe = (width, height)
            bgra = paint()
            if probes, !bgra.isEmpty {
                settle()
                if (width, height) != probe { bgra = paint() }
            }
            computed += 1
            if !keeps { recorded += spending }
        }
        held.key = key
        held.bgra = bgra
        held.rows = height
        held.cost = spending <= Self.recordBudget ? spending : 0
        held.drawn = turn
        if !keeps { held.key?.records = nil }
        return (bgra.isEmpty ? nil : (bgra, width), false)
    }

    private func forget(before turn: Int) {
        shown = shown.filter { $0.value.turn >= turn || $0.value.isKept && turn - $0.value.turn <= Self.keptTurns }
        var bytes = 0
        for (id, held) in shown.filter({ $0.value.turn < turn }).sorted(by: { $0.value.turn > $1.value.turn }) {
            bytes += held.bgra.count
            if bytes > Self.mostKeptBytes { shown[id] = nil }
        }
    }

    @discardableResult
    func finish(turn: Int) -> Bool {
        spent = 0
        (movers, lastMovers) = (0, movers)
        sharpened = Self.sharpeningWork
        if shown.values.contains(where: { $0.turn < turn }) { forget(before: turn) }
        recorded = 0
        painted = 0
        remainingPixels = Self.texturePixels
        instancePixels = instancePixels.filter { $0.value.turn >= turn }
        let moving = shown.values.filter { $0.moves && $0.order > 0 }.sorted { ($0.drawn, $0.drawRank, $0.order) < ($1.drawn, $1.drawRank, $1.order) }
        movingLists = moving.count
        var planned = 0.0
        for (rank, list) in moving.enumerated() {
            list.drawRank = rank
            list.mayDraw = planned == 0 || planned + list.cost <= Self.movingBudget
            if list.mayDraw { planned += list.cost }
        }
        var images = Set<InstanceImage>(), area = 0
        let loading = shown.values.filter { $0.wanted != nil }.sorted { ($0.loaded, $0.loadRank, $0.order) < ($1.loaded, $1.loadRank, $1.order) }
        for (rank, list) in loading.enumerated() {
            list.loadRank = rank
            if let image = list.wanted, images.insert(image).inserted { area += image.area ?? 0 }
            list.mayLoad = area <= Self.texturePixels
        }
        for held in shown.values {
            if held.wanted == nil { held.mayLoad = true }
            held.wanted = nil
            held.order = 0
        }
        return textures.finish(turn: turn)
    }
}
