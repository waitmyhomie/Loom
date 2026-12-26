import LoomCompiler
@testable import LoomCore
import XCTest

final class ShaderMachineTests: XCTestCase {
    func machine(_ source: String) throws -> LoomShaderMachine {
        try LoomShaderMachine(try LoomShaderLanguage.compile(source, name: "s"))
    }

    func testTheCostCountsEveryStatementAndCall() throws {
        func cost(_ body: String) throws -> Double { try machine("static float4 keep(float4 v) { return v; } LOOM_FILL(s) { float4 a = 1, b = 0; bool on = true; \(body) return half4(a); }").cost }
        let empty = try cost(""), line = "a = b; b = a; if (on) { a = b; } "
        XCTAssertGreaterThanOrEqual(try cost(line) - empty, 16)
        XCTAssertGreaterThanOrEqual(try cost("for (int i = 0; i < 1000; i++) { \(line) }") - empty, 16_000)
        XCTAssertGreaterThanOrEqual(try cost("for (int i = 0; i < 1000; i++) { a = keep(b); }") - empty, 10_000)
        let identity = "float4x4 m = float4x4(float4(1, 0, 0, 0), float4(0, 1, 0, 0), float4(0, 0, 1, 0), float4(0, 0, 0, 1)); ", made = try cost(identity)
        XCTAssertGreaterThanOrEqual(try cost(identity + "m = m * m;") - made, 64)
        XCTAssertGreaterThanOrEqual(try cost(identity + "a.x = determinant(m);") - made, 100)
    }

    func testWorkWithoutEndIsNeverCountedAsNone() throws {
        let loops = "for (int i = 0; i < 1024; i++) { for (int j = 0; j < 64; j++) {", call = "sum += wave51(1);"
        let waves = (0 ..< 52).map { "static float wave\($0)(float x) { float sum = 0; \(loops) \(String(repeating: $0 == 0 ? "sum = x; " : "sum = wave\($0 - 1)(x); ", count: 16)) } } return sum; }" }.joined(separator: "\n")
        for body in [call, "for (int i = 0; i < 0; i++) { \(call) } \(call)", "\(call) for (int i = 0; i < 2; i++) { sum += 1; }"] {
            let program = try LoomShaderLanguage.compile("\(waves)\nLOOM_FILL(s) { float sum = 0; \(body) return half4(sum); }", name: "s")
            XCTAssertEqual([program.work, try LoomShaderMachine(program).cost], [.infinity, .infinity], body)
        }
    }

    func testConstantVectorsStayTheSameWhileTheirCopiesChange() throws {
        let m = try machine("""
        static float4 mixed(float2 p) {
            float4 v = float4(1, 2, 3, 4);
            v.x = v.w;
            v.w = p.y;
            v.yz = v.zy * float2(2, 0.5);
            return v;
        }
        LOOM_FILL(s) {
            float4 sum = 0;
            for (int i = 0; i < 3; i++) {
                float3 step = float3(0.5);
                step.y += position.x;
                step.x = step.y;
                sum += float4(step, 1) + mixed(position.yx);
            }
            return half4(sum);
        }
        """)
        m.set(.position, lanes: SIMD4(0, 1, 2, 3), SIMD4(repeating: 9))
        for _ in 0 ..< 2 {
            let made = m.run(SIMDMask(repeating: true))
            XCTAssertEqual(made.x, SIMD4(13.5, 16.5, 19.5, 22.5))
            XCTAssertEqual(made.y, SIMD4(19.5, 22.5, 25.5, 28.5))
            XCTAssertEqual(made.z, SIMD4(repeating: 4.5))
            XCTAssertEqual(made.w, SIMD4(3, 6, 9, 12))
        }
    }

    func testTheDeterminantOfFourColumns() throws {
        let m = try machine("LOOM_FILL(s) { return half4(determinant(float4x4(u.args[0], u.args[1], u.args[2], u.args[3]))); }")
        for (columns, expected) in [([[1, 2, 3, 4], [5, 6, 7, 8], [2, 6, 4, 8], [3, 1, 1, 2]], 72), ([[2, 0, 0, 0], [0, 3, 0, 0], [0, 0, 4, 0], [0, 0, 0, 5]], 120), ([[0, 1, 0, 0], [1, 0, 0, 0], [0, 0, 1, 0], [0, 0, 0, 1]], -1)] as [([[Float]], Float)] {
            for (i, column) in columns.enumerated() { m.setArgument(i, SIMD4(column)) }
            XCTAssertEqual(m.run().x, expected, accuracy: 0.001)
        }
    }

    func testControlFlowCallsAndArrays() throws {
        let m = try machine("""
        constant float weights[4] = {1, 2, 3, 4};
        static float twice(float x) { return x * 2; }
        static float pick(int i) { const float local[3] = {10, 20, 30}; return local[i]; }
        LOOM_FILL(s) {
            float sum = 0;
            for (int i = 0; i < 10; i++) {
                if (i == 1) { continue; }
                if (i == 4) { break; }
                sum += weights[i];
            }
            float3 v = float3(1, 2, 3);
            v.zx = v.xz;
            float2x2 m = float2x2(float2(1, 2), float2(3, 4));
            float2 w = m * float2(1, 1);
            return half4(sum, twice(twice(v.x)) + pick(7), w.x + w.y, position.x + u.args[1].y);
        }
        """)
        m.set(.position, SIMD4(5, 6, 0, 0))
        m.setArgument(1, SIMD4(0, 0.5, 0, 0))
        XCTAssertEqual(m.run(), SIMD4(8, 42, 10, 5.5))
    }

    func testWorkCountsLoopsCallsAndTheCostlierBranch() throws {
        func work(_ source: String) throws -> Double { try LoomShaderLanguage.compile(source, name: "s").work }
        func loop(_ count: Int, _ body: String) -> String {
            "LOOM_FILL(s) { float sum = 0; for (int i = 0; i < \(count); i++) { \(body) } return half4(sum); }"
        }
        let one = try work(loop(1, "sum += 1;")), ten = try work(loop(10, "sum += 1;")), more = try work(loop(100, "sum += 1;"))
        XCTAssertGreaterThan(ten, one)
        XCTAssertEqual(more - ten, 10 * (ten - one), accuracy: 0.001)
        let inside = "if (sum > 1.0) { sum += sin(sum) * cos(sum); } else { sum += 1; }"
        XCTAssertEqual(try work(loop(8, inside)), try work(loop(8, inside.replacingOccurrences(of: "sum += 1;", with: "sum += 2 * sum;"))))
        let called = "static float wave(float x) { float sum = 0; for (int i = 0; i < 1000; i++) { sum += sin(x); } return sum; }\n"
        XCTAssertGreaterThan(try work(called + loop(1000, "sum += wave(sum);")), 1e6)
    }

    func testOpenLoopsStopAtTheirBoundOrTheLimit() throws {
        let cases: [(String, [(Float, Float)])] = [
            ("for (int i = 0; i < n; i++) { a += 1; }", [(0, 0), (-3, 0), (5, 5), (1024, 1024), (5000, 1024)]),
            ("for (int i = -n; i <= n; i++) { if (i == 0) { continue; } a += 1; }", [(0, 0), (4, 8), (-1, 0)]),
            ("for (int i = n; i > 0; i -= 3) { a += float(i); }", [(10, 22), (0, 0)]),
            ("for (int i = 0; i < 20 && a < float(n); i += 2) { a += float(i); }", [(5, 6), (1000, 90)]),
            ("for (uint i = 7u; i < uint(n); i++) { if (i == 9u) { break; } a += float(i); }", [(8, 7), (100, 15), (3, 0)]),
            ("for (int i = 0; i < min(n, 6); i++) { for (int k = i; k < min(n, 90); k++) { a += 1; } }", [(3, 6), (6, 21)]),
            ("int r = n > 4 ? -1 : 4; for (int y = -r; y <= r; y++) { for (int x = -r; x <= r; x++) { a += 1; } }", [(3, 81), (9, 0)]),
            ("for (int i = 0; i < 9; i++) { for (int k = 0; k < i + 1; k++) { a += 1; } }", [(0, 45)]),
            ("int i = 4; for (int i = 0; i < 5 - i; i++) { a += 1; }", [(0, 3)]),
        ]
        for (loop, values) in cases {
            let m = try machine("LOOM_FILL(s) { float a = 0; int n = int(u.args[0].x); \(loop) return half4(a); }")
            for (n, expected) in values {
                m.setArgument(0, SIMD4(n, 0, 0, 0))
                XCTAssertEqual(m.run().x, expected, "\(loop) \(n)")
            }
        }
    }

    func testVectorsAreComparedByComponent() throws {
        let cases: [(String, SIMD4<Float>)] = [
            ("float4(any(p < 0.0) ? 1 : 0, all(p < 9.0) ? 1 : 0, any(p.xy > p.yx) ? 1 : 0, all(p == p) ? 1 : 0)", SIMD4(1, 1, 1, 1)),
            ("float4(any(p > 9.0) ? 1 : 0, all(p >= 0.0) ? 1 : 0, all(p.xy != p.xy) ? 1 : 0, any(!(p < 9.0)) ? 1 : 0)", SIMD4(0, 0, 0, 0)),
            ("select(p, -p, p < 0.0)", SIMD4(3, 2, 7, 0.5)),
            ("select(p, 1.0, p > 2.5 || p < -1.0)", SIMD4(1, 2, 1, 0.5)),
            ("select(p, float4(8), p.x > p.y && true)", SIMD4(8, 8, 8, 8)),
            ("float4(p.xy * float2x2(p.xy, p.zw), float2x2(p.xy, p.zw) * p.xy)", SIMD4(13, -20, -5, 7)),
            ("float4(uint4(17, 18, 19, 20) % 5u)", SIMD4(2, 3, 4, 0)),
            ("float4(7 - int4(1, 2, 3, 4) * 2)", SIMD4(5, 3, 1, -1)),
            ("float4(int4(3) << 2)", SIMD4(12, 12, 12, 12)),
            ("float4(int4(-7, 7, -8, 5) % 5)", SIMD4(-2, 2, -3, 0)),
            ("float4(-17 % int4(5, -5, 3, 17))", SIMD4(-2, -2, -2, 0)),
            ("select(float4(1), float4(2), p / 0.0 * 0.0 == p / 0.0 * 0.0)", SIMD4(1, 1, 1, 1)),
            ("select(float4(1), float4(2), p / 0.0 * 0.0 != p)", SIMD4(2, 2, 2, 2)),
            ("float4(any(p / 0.0 * 0.0 < 1.0) ? 1 : 0, all(!(p / 0.0 * 0.0 >= 1.0)) ? 1 : 0, 0, 0)", SIMD4(0, 1, 0, 0)),
            ("float4(any(int2(position) % 2 == 1) ? 1 : 0, all(int2(position) % 2 == 1) ? 1 : 0, any(true) ? 1 : 0, all(false) ? 1 : 0)", SIMD4(1, 0, 1, 0)),
        ]
        for (value, expected) in cases {
            let m = try machine("LOOM_FILL(s) { float4 p = float4(3, 2, -7, 0.5); return half4(\(value)); }")
            m.set(.position, SIMD4(5, 6, 0, 0))
            XCTAssertEqual(m.run(), expected, value)
        }
    }

    func testIntegersWrapLikeTheGPU() throws {
        let m = try machine("""
        LOOM_FILL(s) {
            uint h = 4000000000u * 3u;
            int d = 7 / (int(position.x) - 5);
            int r = -7 % 3;
            uint shifted = 1u << 33;
            return half4(float(h % 1000u), float(d), float(r), float(shifted));
        }
        """)
        m.set(.position, SIMD4(5, 0, 0, 0))
        let out = m.run()
        XCTAssertEqual(out[0], Float((UInt32(4_000_000_000) &* 3) % 1000))
        XCTAssertEqual(out[1], 7)
        XCTAssertEqual(out[2], -1)
        XCTAssertEqual(out[3], 2)
    }

    private func four(_ m: LoomShaderMachine, _ p: [SIMD2<Float>], _ points: SIMDMask<SIMD4<Int32>> = SIMDMask(repeating: true)) -> [SIMD4<Float>] {
        m.set(.position, lanes: SIMD4(p[0].x, p[1].x, p[2].x, p[3].x), SIMD4(p[0].y, p[1].y, p[2].y, p[3].y))
        let c = m.run(points)
        return (0 ..< 4).map { SIMD4(c.x[$0], c.y[$0], c.z[$0], c.w[$0]) }
    }

    private func assertSame(_ a: Float, _ b: Float, _ message: String) {
        XCTAssertTrue(a.bitPattern == b.bitPattern || a.isNaN && b.isNaN, "\(message): \(a) is not \(b)")
    }

    func testFourPointsThatTakeDifferentWaysMatchThePlainAlgorithm() throws {
        let m = try machine("""
        static float climb(float x) {
            if (x > 5) { return 100; }
            for (int i = 0; i < 8; i++) { if (i == int(x)) { return float(i) * 10; } }
            return -1;
        }
        LOOM_FILL(s) {
            float sum = 0;
            int last = -1;
            for (int i = 0; i < 40; i++) {
                if (i % 3 == int(position.x) % 3) { continue; }
                if (float(i) > position.y) { break; }
                for (int k = 0; k < 4; k++) { if (k > i || sum > 60) { break; } sum += 1; }
                last = i;
            }
            float list[4] = {1, 2, 3, 4};
            list[int(position.x) - 1] = sum;
            float2 turned = position;
            turned.yx = turned;
            float4 v = float4(list[0], list[1], list[2], list[3]);
            if (position.y > 20 && position.x < 3) { v.zyx = v.xyz; } else if (last < 0) { return half4(-5); }
            return half4(sum, climb(position.x) + turned.x * 0.5, v[int(position.y) - 2], sum > 30 ? float(last) : v.x);
        }
        """)
        func plain(_ p: SIMD2<Float>) -> SIMD4<Float> {
            var sum: Float = 0, last = -1
            for i in 0 ..< 40 where i % 3 != Int(p.x) % 3 {
                if Float(i) > p.y { break }
                for k in 0 ..< 4 where k <= i && sum <= 60 { sum += 1 }
                last = i
            }
            var list: [Float] = [1, 2, 3, 4]
            list[max(0, min(Int(p.x) - 1, 3))] = sum
            var v = SIMD4<Float>(list[0], list[1], list[2], list[3])
            if p.y > 20, p.x < 3 { v = SIMD4(v.z, v.y, v.x, v.w) } else if last < 0 { return SIMD4(repeating: -5) }
            let climbed: Float = p.x > 5 ? 100 : Float(Int(p.x)) * 10, end: Float = sum > 30 ? Float(last) : v.x
            return SIMD4(sum, climbed + p.y * 0.5, v[max(0, min(Int(p.y) - 2, 3))], end)
        }
        var points: [SIMD2<Float>] = []
        for i in 0 ..< 400 { points.append(SIMD2(Float(i * 7 % 13) * 0.5, Float(i * 11 % 83) * 0.5)) }
        for at in stride(from: 0, to: points.count, by: 4) {
            let p = Array(points[at ..< at + 4]), used = at % 16 == 0 ? SIMD4(1, 2, 4, 8) & Int32(at / 16 % 16) .!= 0 : SIMDMask(repeating: true)
            let colors = four(m, p, used)
            for i in 0 ..< 4 where used[i] { XCTAssertEqual(colors[i], plain(p[i]), "\(p[i])") }
            m.set(.position, SIMD4(p[1].x, p[1].y, 0, 0))
            XCTAssertEqual(m.run(), plain(p[1]))
        }
    }

    func testPointsReturnFromNestedLoopsAtDifferentTimes() throws {
        let m = try machine("""
        LOOM_FILL(s) {
            for (int i = 0; i < 6; i++) {
                for (int k = 0; k < 5; k++) {
                    if (k > int(position.x)) { return half4(float(i), float(k), 0, 1); }
                    if (i * 5 + k > int(position.y)) { return half4(float(i), float(k), 1, 1); }
                }
            }
            return half4(-1);
        }
        """)
        let colors = four(m, [SIMD2(1, 90), SIMD2(9, 13), SIMD2(9, 90), SIMD2(3, 2)])
        XCTAssertEqual(colors, [SIMD4(0, 2, 0, 1), SIMD4(2, 4, 1, 1), SIMD4(repeating: -1), SIMD4(0, 3, 1, 1)])
    }

    func testCallsInConditionsRunForThePointsThatNeedThem() throws {
        let m = try machine("""
        static float half_of(float x) { if (x < 0) { return -1; } for (int i = 0; i < 9; i++) { if (float(i) * 2 >= x) { return float(i); } } return 9; }
        LOOM_FILL(s) {
            float x = position.x;
            bool both = x > 2 && half_of(x) > 2;
            bool one = x > 6 || half_of(x) == 1;
            return half4(both ? half_of(x) : half_of(-x), one ? 1.0 : 0.0, half_of(both ? 4.0 : x), 1);
        }
        """)
        let colors = four(m, [SIMD2(1, 0), SIMD2(3, 0), SIMD2(5, 0), SIMD2(30, 0)])
        XCTAssertEqual(colors, [SIMD4(-1, 1, 1, 1), SIMD4(-1, 0, 2, 1), SIMD4(3, 0, 2, 1), SIMD4(9, 1, 2, 1)])
    }

    func testAPointThatLeavesALoopKeepsItsCounter() throws {
        let x = LoomShaderExpr.convert(.int, .swizzle(.input(.position), [0]))
        let entry = LoomShaderFunction(parameters: 0, locals: [.int], returns: .float4, body: [
            .loop(0, start: 0, count: 10, step: 1, [.branch(.binary(.greaterEqual, .local(0), x), [.exit], [])]),
            .result(.construct(.float4, [.convert(.float, .local(0))])),
        ])
        let m = try LoomShaderMachine(LoomShaderProgram(kind: .fill, globals: [], globalValues: [], functions: [entry]))
        XCTAssertEqual(four(m, [SIMD2(3, 0), SIMD2(0, 0), SIMD2(40, 0), SIMD2(7, 0)]).map(\.x), [3, 0, 9, 7])
    }

    func testAPlacedSpriteCoversExactlyItsPixels() throws {
        let fragment = try LoomShaderMachine(LoomShaderLanguage.compile("LOOM_INSTANCE(dot) { return half4(instance.uv.x, instance.uv.y, position.x * 0.1, 1); }", name: "dot"))
        let placer = try LoomShaderMachine(LoomShaderLanguage.compile("LOOM_PLACE(spot) { return float4x4(float4(u.args[0].xy, u.args[0].z, 0), float4(0), float4(0), float4(1, 0, 0, 0)); }", name: "spot"))
        for (x, y, side) in [(8.3, 3, 7), (0.2, 5.6, 5), (5, 3, 1.2), (5, 3, 40), (5, 3, 3), (1e20, 3, 7), (-1e20, 3, 7), (3e38, 3, 3e38), (5, 3, 1e30)] as [(Float, Float, Float)] {
            var color = [SIMD4<Float>](repeating: .zero, count: 60)
            LoomPlacedSprites.draw(fragment: fragment, placer: placer, count: 1, size: SIMD2(10, 6), width: 10, height: 6, time: 0, arguments: [SIMD4(x, y, side, 0)], into: &color)
            for row in 0 ..< 6 {
                for column in 0 ..< 10 {
                    let px = Float(column) + 0.5, u = (px - x) / side + 0.5, v = (Float(row) + 0.5 - y) / side + 0.5
                    let isInside = u >= 0 && u < 1 && v >= 0 && v < 1
                    XCTAssertEqual(color[row * 10 + column], isInside ? SIMD4(u, v, px * 0.1, 1) : .zero, "\(column), \(row), side \(side)")
                }
            }
        }
    }

    private func whole(_ v: Float) -> Int32 { v.isNaN ? 0 : Int32(max(-2_147_483_648, min(2_147_483_520, v))) }
    private func positive(_ v: Float) -> UInt32 { v.isNaN ? 0 : UInt32(max(0, min(4_294_967_040, v))) }

    private func check(_ text: String, _ expected: (Float, Float) -> Float) throws {
        let values: [Float] = [.nan, .infinity, -.infinity, 0, -0.0, 0.5, -0.5, 1.5, -2.5, 3e9, -3e9, 1e-40, 4_294_967_296, 7, -7, 33]
        let m = try machine("LOOM_FILL(s) { float a = position.x, b = position.y; return half4(\(text), 0, 0, 1); }")
        for b in values {
            for at in stride(from: 0, to: values.count, by: 4) {
                let p = [SIMD2(values[at], b), SIMD2(values[at + 1], values[(at + 1) % 5]), SIMD2(values[at + 2], b), SIMD2(values[at + 3], values[(at + 3) % 5])]
                let colors = four(m, p)
                for i in 0 ..< 4 { assertSame(colors[i].x, expected(p[i].x, p[i].y), "\(text) for \(p[i])") }
                m.set(.position, SIMD4(p[2].x, p[2].y, 0, 0))
                assertSame(m.run().x, expected(p[2].x, p[2].y), "\(text) alone for \(p[2])")
            }
        }
    }

    func testEveryPointKeepsSpecialValues() throws {
        try check("-a") { a, _ in -a }
        try check("a - b") { $0 - $1 }
        try check("a / b") { $0 / $1 }
        try check("abs(a)") { a, _ in abs(a) }
        try check("min(a, b)") { Swift.min($0, $1) }
        try check("max(a, b)") { Swift.max($0, $1) }
        try check("clamp(a, b, 2.0)") { Swift.min(Swift.max($0, $1), 2) }
        try check("saturate(a)") { a, _ in Swift.min(Swift.max(a, 0), 1) }
        try check("sign(a)") { a, _ in a > 0 ? 1 : a < 0 ? -1 : 0 }
        try check("floor(a)") { a, _ in a.rounded(.down) }
        try check("ceil(a)") { a, _ in a.rounded(.up) }
        try check("trunc(a)") { a, _ in a.rounded(.towardZero) }
        try check("round(a)") { a, _ in a.rounded(.toNearestOrAwayFromZero) }
        try check("fract(a)") { a, _ in a - a.rounded(.down) }
        try check("sqrt(a)") { a, _ in a.squareRoot() }
        try check("step(a, b)") { $1 < $0 ? 0 : 1 }
        try check("mix(a, b, 0.25)") { $0 + ($1 - $0) * 0.25 }
        try check("fmod(a, b)") { $0 - $1 * ($0 / $1).rounded(.towardZero) }
        try check("sin(a)") { a, _ in sin(a) }
        try check("pow(a, b)") { pow($0, $1) }
        try check("atan2(a, b)") { atan2($0, $1) }
        try check("smoothstep(a, b, 1.0)") { a, b in
            let t = Swift.min(Swift.max((1 - a) / (b - a), 0), 1)
            return t * t * (3 - 2 * t)
        }
        try check("a < b ? a : b") { $0 < $1 ? $0 : $1 }
        try check("a >= b ? 1.0 : 0.0") { $0 >= $1 ? 1 : 0 }
        try check("a != b ? 1.0 : 0.0") { $0 != $1 ? 1 : 0 }
        try check("a > 0 && b > 0 ? 1.0 : 0.0") { $0 > 0 && $1 > 0 ? 1 : 0 }
        try check("a > 0 || b > 0 ? 1.0 : 0.0") { $0 > 0 || $1 > 0 ? 1 : 0 }
    }

    func testEveryPointKeepsSpecialIntegers() throws {
        try check("float(int(a))") { a, _ in Float(self.whole(a)) }
        try check("float(uint(a))") { a, _ in Float(self.positive(a)) }
        try check("float(int(a) / int(b))") { a, b in
            let x = self.whole(a), y = self.whole(b)
            return Float(y == 0 || y == -1 && x == .min ? x : x / y)
        }
        try check("float(int(a) % int(b))") { a, b in
            let x = self.whole(a), y = self.whole(b)
            return Float(y == 0 || y == -1 ? 0 : x % y)
        }
        try check("float(uint(a) / uint(b))") { a, b in
            let x = self.positive(a), y = self.positive(b)
            return Float(y == 0 ? x : x / y)
        }
        try check("float(int(a) * int(b))") { a, b in Float(self.whole(a) &* self.whole(b)) }
        try check("float(int(a) + int(b))") { a, b in Float(self.whole(a) &+ self.whole(b)) }
        try check("float(int(a) >> int(b))") { a, b in Float(self.whole(a) >> (self.whole(b) & 31)) }
        try check("float(uint(a) << uint(b))") { a, b in Float(self.positive(a) << (self.positive(b) & 31)) }
        try check("float(abs(int(a)))") { a, _ in
            let x = self.whole(a)
            return Float(x == .min ? x : abs(x))
        }
        try check("float(max(uint(a), uint(b)))") { a, b in Float(max(self.positive(a), self.positive(b))) }
    }

    func testPicturesAreReadOnlyForPointsThatNeedThem() throws {
        let m = try machine("""
        LOOM_FILL(s) {
            half4 c = half4(0);
            if (position.x > 1) { c = inputs.sample0(position); }
            return c;
        }
        """)
        var read: [SIMD2<Float>] = []
        m.sampler = { _, uv, _ in
            read.append(uv)
            return SIMD4(uv.x, uv.y, 3, 4)
        }
        let p: [SIMD2<Float>] = [SIMD2(0, 9), SIMD2(5, 1), SIMD2(6, 2), SIMD2(7, 3)]
        let colors = four(m, p, SIMD4<Int32>(1, 1, 0, 1) .== 1)
        XCTAssertEqual(read, [p[1], p[3]])
        XCTAssertEqual(colors[0], .zero)
        XCTAssertEqual([colors[1], colors[3]], [SIMD4(5, 1, 3, 4), SIMD4(7, 3, 3, 4)])
    }

    private func chain(_ branches: [Int]) -> LoomShaderProgram {
        let functions = branches.enumerated().map { i, count in
            let one = LoomShaderExpr.construct(.float4, [.float(1)])
            let inner: [LoomShaderStmt] = [.result(i == 0 ? one : .call(i - 1, []))]
            let body = (0 ..< count).reduce(inner) { body, _ in [.branch(.bool(true), body, []), .result(one)] }
            return LoomShaderFunction(parameters: 0, locals: [], returns: .float4, body: body)
        }
        return LoomShaderProgram(kind: .fill, globals: [], globalValues: [], functions: functions)
    }

    func testAChainOfCallsInsideBranchesIsRefused() throws {
        let long = chain(Array(repeating: 40, count: 128))
        XCTAssertNoThrow(try long.validate())
        XCTAssertThrowsError(try LoomShaderMachine(long))
    }

    func testTheDeepestProgramRunsInTheStackOfAWorker() throws {
        var branches = [40]
        while (try? LoomShaderMachine(chain(branches + [0]))) != nil { branches.append(0) }
        XCTAssertGreaterThan(branches.count, 80)
        let machine = try LoomShaderMachine(chain(branches)), done = expectation(description: "drawn")
        let thread = Thread {
            XCTAssertEqual(machine.run(), SIMD4(1, 1, 1, 1))
            done.fulfill()
        }
        thread.stackSize = 1 << 20
        thread.start()
        wait(for: [done], timeout: 10)
    }

    func testBuiltInCorpusRunsOnTheCPU() throws {
        for (name, source) in try ShaderLanguageTests.builtInCorpus() {
            guard let program = try? LoomShaderLanguage.compile(source, name: name) else { continue }
            let m = try LoomShaderMachine(program)
            m.sampler = { _, uv, _ in SIMD4(uv.x, uv.y, 0, 1) }
            m.set(.size, SIMD4(64, 32, 0, 0))
            m.set(.scale, SIMD4(2, 0, 0, 0))
            m.set(.time, SIMD4(0.5, 0, 0, 0))
            for i in 0 ..< 8 { m.setArgument(i, SIMD4(0.3, 0.6, 0.9, 1)) }
            for y in stride(from: 0, to: 32, by: 7) {
                for x in stride(from: 0, to: 64, by: 9) {
                    m.set(.position, SIMD4(Float(x), Float(y), 0, 0))
                    m.set(.color, SIMD4(0.2, 0.4, 0.6, 1))
                    let v = m.run()
                    XCTAssertFalse(v.x.isNaN || v.w.isNaN, "\(name) \(x),\(y)")
                }
            }
        }
    }
}
