import Foundation
import LoomCore

private struct LoomBudgetKey: CodingKey {
    let stringValue: String
    let intValue: Int?
    init?(stringValue: String) { self.stringValue = stringValue; intValue = nil }
    init?(intValue: Int) { stringValue = String(intValue); self.intValue = intValue }
}

private enum LoomBudgetValue: Decodable {
    case number(Double)
    case cost([String: Double])

    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(), let number = try? single.decode(Double.self) {
            self = .number(number)
            return
        }
        let object = try decoder.container(keyedBy: LoomBudgetKey.self)
        var values: [String: Double] = [:]
        for key in object.allKeys { values[key.stringValue] = try object.decode(Double.self, forKey: key) }
        self = .cost(values)
    }
}

public struct LoomScreenBudget {
    public let kind: String
    public var limits: [String: Double]
    public var costLimits: [String: Double]
    public let costSource: String?

    public init(_ document: Document, file: URL?) throws {
        kind = document.meta["presentation"]?.asString ?? "screen"
        let compact = ["modal", "popover", "sheet"].contains(kind)
        limits = ["memoryMB": compact ? 12 : 32, "cpuMs": compact ? 80 : 200,
                  "firstFrameMs": compact ? 50 : 100, "prepareMs": compact ? 25 : 50, "frameMs": 33.34, "hitches": 1]
        costLimits = [:]
        var source: String?
        if let url = file?.deletingPathExtension().appendingPathExtension("budget.json"), FileManager.default.fileExists(atPath: url.path) {
            let maxBytes = 4096
            guard let bytes = try? LoomPortableJSON.readBytes(url, limit: maxBytes),
                  LoomJSON.decodeUTF8(bytes, maxBytes: maxBytes, maxNodes: 512, maxDepth: 8, uniqueKeys: true) != nil,
                  let object = try? JSONDecoder().decode([String: LoomBudgetValue].self, from: bytes) else {
                throw LoomToolError("Expected a numeric budget object in " + url.lastPathComponent)
            }
            for (name, raw) in object {
                if name == "cost" {
                    guard case let .cost(values) = raw else { throw LoomToolError("Unknown or invalid screen budget: cost") }
                    for (costName, value) in values {
                        guard ["views", "layers", "blurs", "workPerRow", "workPerFrame"].contains(costName), value.isFinite, value >= 0 else {
                            throw LoomToolError("Unknown or invalid screen cost budget: " + costName)
                        }
                        costLimits[costName] = value
                    }
                    source = url.lastPathComponent
                    continue
                }
                guard case let .number(value) = raw, limits[name] != nil, value.isFinite, value >= 0,
                      name != "hitches" || value.rounded() == value else {
                    throw LoomToolError("Unknown or invalid screen budget: " + name)
                }
                limits[name] = value
            }
        }
        costSource = source
    }

    public func report(_ samples: [[String: Double]]) -> [String: Any] {
        var values = [String: Double](), over = [String]()
        for key in limits.keys.sorted() {
            let numbers = samples.compactMap { $0[key] }.sorted()
            guard let limit = limits[key], !numbers.isEmpty else { over.append(key + " unavailable"); continue }
            let value = numbers[numbers.count / 2]
            values[key] = value
            if value > limit { over.append(String(format: "%@ %.3f > %.3f", key, value, limit)) }
        }
        return ["kind": kind, "limits": limits, "measured": values, "samples": samples.count, "regressions": over, "passed": over.isEmpty]
    }
}
