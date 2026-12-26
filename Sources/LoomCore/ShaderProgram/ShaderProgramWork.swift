extension LoomShaderProgram {
    public var work: Double {
        var functions: [Double] = []
        for function in self.functions { functions.append(Self.work(function.body, functions)) }
        return max(1, functions.last ?? 1)
    }

    private static func work(_ body: [LoomShaderStmt], _ functions: [Double]) -> Double {
        body.reduce(0) { total, statement in
            switch statement {
            case let .assign(_, path, value):
                return total + 1 + work(value, functions) + path.reduce(0) { if case let .index(at) = $1 { $0 + work(at, functions) } else { $0 } }
            case let .branch(condition, yes, no): return total + 1 + work(condition, functions) + max(work(yes, functions), work(no, functions))
            case let .loop(_, _, count, _, body): return total + 1 + (count == 0 ? 0 : Double(count) * (1 + work(body, functions)))
            case let .result(value): return total + 1 + (value.map { work($0, functions) } ?? 0)
            case .exit, .skip: return total + 1
            }
        }
    }

    private static func work(_ value: LoomShaderExpr, _ functions: [Double]) -> Double {
        func all(_ values: [LoomShaderExpr]) -> Double { values.reduce(1) { $0 + work($1, functions) } }
        switch value {
        case .float, .int, .uint, .bool, .local, .global, .input: return 1
        case let .argument(a), let .unary(_, a), let .convert(_, a), let .swizzle(a, _): return all([a])
        case let .binary(_, a, b), let .index(a, b): return all([a, b])
        case let .select(a, b, c): return all([a, b, c])
        case let .intrinsic(_, values), let .construct(_, values): return all(values)
        case let .call(function, values): return all(values) + (functions.indices.contains(function) ? functions[function] : 0)
        case let .sample(_, at, level): return 16 + all([at] + (level.map { [$0] } ?? []))
        }
    }
}
