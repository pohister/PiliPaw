import Foundation

/// The only output of a BAS target is a typed navigation request. No arbitrary
/// URL, event handler, or executable text is carried into the UI.
enum BASDestination: Hashable {
    case seek(Double)
    case video(String, Int, Double)
    case archive(Int, Int, Double)
    case series(Int?, Int?, Double)

    init?(kind: String, arguments fields: [String: String]) {
        func id(_ key: String) -> Int? {
            guard let text = fields[key], text.utf8.count <= 16,
                text.utf8.allSatisfy({ (48...57).contains($0) }), let n = Int(text), n > 0, n < 1 << 51
            else { return nil }
            return n
        }
        func accepts(_ keys: Set<String>) -> Bool { Set(fields.keys).isSubset(of: keys) }
        guard let time = BASScript.time(fields["time"] ?? "0s") else { return nil }
        switch kind {
        case "seek":
            guard fields["time"] != nil, accepts(["time"]) else { return nil }
            self = .seek(time)
        case "av":
            guard accepts(["bvid", "av", "time", "page"]) else { return nil }
            let page = fields["page"] == nil ? 1 : id("page") ?? 0
            guard (1...10000).contains(page) else { return nil }
            if let code = fields["bvid"] {
                guard fields["av"] == nil, code.hasPrefix("BV1"), code.utf8.count == 12,
                    code.utf8.allSatisfy({
                        (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0)
                    })
                else { return nil }
                self = .video(code, page, time)
            } else if let aid = id("av") {
                self = .archive(aid, page, time)
            } else {
                return nil
            }
        case "bangumi":
            let season = id("seasonId")
            let episode = id("episodeId")
            guard accepts(["seasonId", "episodeId", "time"]), season != nil || episode != nil,
                fields["seasonId"] == nil || season != nil, fields["episodeId"] == nil || episode != nil
            else { return nil }
            self = .series(season, episode, time)
        default: return nil
        }
    }

    var label: String {
        switch self {
        case .seek(let time): return "定位到当前视频 \(clockText(time))"
        case .video(let code, let page, let time): return "打开 \(code) · P\(page) · \(clockText(time))"
        case .archive(let aid, let page, let time): return "打开 av\(aid) · P\(page) · \(clockText(time))"
        case .series(let season, let episode, let time):
            let numbers = [season.map { "ss\($0)" }, episode.map { "ep\($0)" }].compactMap { $0 }
            return "打开番剧 " + numbers.joined(separator: " / ") + " · " + clockText(time)
        }
    }
}

/// Declarative subset of https://bilibili.github.io/bas/ . Bounded, single-pass
/// parsing with literal substitution, never evaluation. Bindings can only refer
/// to already declared values. Templates cannot call other templates.
struct BASScript {
    static let maxDuration: Double = 86400
    typealias Fields = [String: String]
    enum SyntaxError: Error { case invalid }
    struct Definition {
        let kind: String
        let name: String
        let fields: Fields
        let target: BASDestination?
        let start: Double
    }
    /// A missing target keeps the prior action. A supplied but invalid target
    /// explicitly clears it so a new label cannot inherit a stale destination.
    struct TargetChange {
        let destination: BASDestination?
    }
    struct Move {
        let name: String
        let fields: Fields
        let start: Double
        let end: Double
        let easing: String
        let target: TargetChange?
    }
    private struct Properties {
        var pairs = Fields()
        var targetKind: String?
        var targetFields = Fields()
    }
    private struct Template {
        let kind: String
        let parameters: [(name: String, value: String?)]
        let properties: Properties
    }

    static func time(_ raw: String) -> Double? {
        // Compound times permit fractional terms, e.g. minutes plus decimal
        // seconds and milliseconds. A navigation point is not an animation end.
        guard !raw.isEmpty, raw.utf8.count <= 64 else { return nil }
        var remaining = raw[...]
        var seconds = 0.0
        var terms = 0
        var last = Double.infinity
        while !remaining.isEmpty {
            let text = remaining.prefix { $0.isASCII && ($0.isNumber || $0 == ".") }
            guard let n = Double(text), n.isFinite, n >= 0 else { return nil }
            remaining = remaining.dropFirst(text.count)
            let multiplier: Double
            if remaining.hasPrefix("ms") {
                multiplier = 0.001
                remaining = remaining.dropFirst(2)
            } else if remaining.hasPrefix("h") {
                multiplier = 3600
                remaining = remaining.dropFirst()
            } else if remaining.hasPrefix("m") {
                multiplier = 60
                remaining = remaining.dropFirst()
            } else if remaining.hasPrefix("s") {
                multiplier = 1
                remaining = remaining.dropFirst()
            } else if terms == 0 && remaining.isEmpty {
                multiplier = 1
            } else {
                return nil
            }
            guard multiplier < last else { return nil }
            seconds += n * multiplier
            if seconds > 31 * 86400 { return nil }
            terms += 1
            last = multiplier
        }
        return seconds
    }

    private static let kinds: Set<String> = ["text", "path", "button", "group"]
    private static let punctuation: Set<UInt8> = [123, 125, 40, 41, 44, 59, 61]
    private static let invalid = SyntaxError.invalid
    private var tokens = [String]()
    private var index = 0
    private var budget = 256 * 1024
    private var constants = Fields()
    private var templates = [String: Template]()
    private var instances = [String: Definition]()
    private(set) var definitions = [Definition]()
    private(set) var moves = [Move]()

    init(_ source: String) throws {
        guard source.utf8.count <= 65536 else { throw Self.invalid }
        let bytes = Array(source.utf8)
        var cursor = 0
        while cursor < bytes.count {
            let c = bytes[cursor]
            if c == 32 || c == 9 || c == 10 || c == 13 {
                cursor += 1
                continue
            }
            if c == 47, cursor + 1 < bytes.count {
                if bytes[cursor + 1] == 47 {
                    cursor += 2
                    while cursor < bytes.count && bytes[cursor] != 10 { cursor += 1 }
                    continue
                }
                if bytes[cursor + 1] == 42 {
                    cursor += 2
                    while cursor + 1 < bytes.count && !(bytes[cursor] == 42 && bytes[cursor + 1] == 47) {
                        cursor += 1
                    }
                    guard cursor + 1 < bytes.count else { throw Self.invalid }
                    cursor += 2
                    continue
                }
            }
            let start = cursor
            if Self.punctuation.contains(c) {
                cursor += 1
            } else if c == 34 || c == 39 {
                cursor += 1
                while cursor < bytes.count && bytes[cursor] != c {
                    if bytes[cursor] == 92 { cursor += 1 }
                    cursor += 1
                }
                guard cursor < bytes.count else { throw Self.invalid }
                cursor += 1
            } else {
                while cursor < bytes.count {
                    let current = bytes[cursor]
                    if current <= 32 || current == 34 || current == 39 || current == 47
                        || Self.punctuation.contains(current)
                    {
                        break
                    }
                    cursor += 1
                }
                guard cursor > start else { throw Self.invalid }
            }
            guard tokens.count < 10000 else { throw Self.invalid }
            tokens.append(String(decoding: bytes[start..<cursor], as: UTF8.self))
        }
        _ = try block(at: 0, depth: 0)
        guard index == tokens.count else { throw Self.invalid }
    }

    private var next: String { index < tokens.count ? tokens[index] : "" }
    private var following: String { index + 1 < tokens.count ? tokens[index + 1] : "" }
    @discardableResult private mutating func eat(_ token: String) -> Bool {
        if next != token { return false }
        index += 1
        return true
    }
    private mutating func expect(_ token: String) throws {
        guard eat(token) else { throw Self.invalid }
    }
    private mutating func name() throws -> String {
        let text = next
        guard !text.isEmpty, text.utf8.count <= 96, text.first?.isNumber != true,
            text.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" })
        else { throw Self.invalid }
        index += 1
        return text
    }
    private mutating func value() throws -> String {
        let raw = next
        guard let first = raw.utf8.first, !Self.punctuation.contains(first) else { throw Self.invalid }
        index += 1
        return raw
    }
    private mutating func literal(_ word: String, _ substitutions: Fields = [:]) throws -> String {
        let raw = substitutions[word] ?? constants[word] ?? word
        budget -= raw.utf8.count
        guard budget >= 0 else { throw Self.invalid }
        if raw.first == "\"" { return try JSONDecoder().decode(String.self, from: Data(raw.utf8)) }
        if raw.first == "'" {
            let unquoted = raw.dropFirst().dropLast().replacingOccurrences(of: "\\'", with: "'")
                .replacingOccurrences(of: "\"", with: "\\\"")
            return try JSONDecoder().decode(String.self, from: Data(("\"" + unquoted + "\"").utf8))
        }
        return raw
    }

    private mutating func properties(nested: Bool = false) throws -> Properties {
        try expect("{")
        var result = Properties()
        while !eat("}") {
            if eat(",") || eat(";") { continue }
            let key = try name()
            try expect("=")
            if key == "target" && !nested {
                guard result.targetKind == nil else { throw Self.invalid }
                if next == "{" || following == "{" {
                    result.targetKind = next == "{" ? "" : try name()
                    result.targetFields = try properties(nested: true).pairs
                } else {
                    // Plain strings/URLs intentionally have no target.
                    _ = try value()
                    result.targetKind = ""
                }
            } else {
                result.pairs[key] = try value()
            }
            guard result.pairs.count <= 64 else { throw Self.invalid }
        }
        return result
    }
    private mutating func parameters() throws -> [(String, String?)] {
        var result = [(String, String?)]()
        try expect("(")
        while !eat(")") {
            let key = try name()
            guard result.count < 24, !result.contains(where: { $0.0 == key }) else { throw Self.invalid }
            let defaultValue = eat("=") ? try value() : nil
            result.append((key, defaultValue))
            if !eat(",") && next != ")" { throw Self.invalid }
        }
        return result
    }
    private mutating func arguments(_ template: Template) throws -> Fields {
        try expect("(")
        var values = Fields()
        while !eat(")") {
            let key: String
            if following == "=" {
                key = try name()
                try expect("=")
                guard values[key] == nil, template.parameters.contains(where: { $0.name == key }) else {
                    throw Self.invalid
                }
            } else {
                guard let param = template.parameters.first(where: { values[$0.name] == nil }) else {
                    throw Self.invalid
                }
                key = param.name
            }
            let arg = try value()
            values[key] = constants[arg] ?? arg
            if !eat(",") && next != ")" { throw Self.invalid }
        }
        for param in template.parameters where values[param.name] == nil {
            guard let raw = param.value else { throw Self.invalid }
            values[param.name] = constants[raw] ?? raw
        }
        return values
    }
    private mutating func resolve(_ pairs: Fields, using args: Fields = [:]) throws -> Fields {
        var output = Fields()
        for (key, value) in pairs { output[key] = try literal(value, args) }
        return output
    }

    private mutating func define(_ id: String, base: String, start: Double) throws {
        guard definitions.count < 64, instances[id] == nil, templates[id] == nil, constants[id] == nil else {
            throw Self.invalid
        }
        let kind: String
        let props: Properties
        var inherited: Definition?
        var args = Fields()
        if Self.kinds.contains(base) {
            kind = base
            props = try properties()
        } else if let template = templates[base] {
            kind = template.kind
            args = try arguments(template)
            props = template.properties
        } else if let prior = instances[base] {
            kind = prior.kind
            props = try properties()
            inherited = prior
        } else {
            throw Self.invalid
        }
        var fields = inherited?.fields ?? [:]
        let updates = try resolve(props.pairs, using: args)
        fields.merge(updates) { $1 }
        guard fields.count <= 64 else { throw Self.invalid }
        var target = inherited?.target
        if let targetKind = props.targetKind, kind == "button" {
            target = BASDestination(kind: targetKind, arguments: try resolve(props.targetFields, using: args))
        }
        let node = Definition(kind: kind, name: id, fields: fields, target: target, start: start)
        instances[id] = node
        definitions.append(node)
    }

    private mutating func block(at start: Double, depth: Int) throws -> Double {
        guard depth <= 8 else { throw Self.invalid }
        var end = start
        var last = start
        while !next.isEmpty && next != "}" {
            if eat(",") || eat(";") { continue }
            let begin = eat("then") ? last : start
            if eat("{") {
                last = try block(at: begin, depth: depth + 1)
                try expect("}")
            } else if eat("def") {
                let kind = try name()
                let id = try name()
                guard Self.kinds.contains(kind) else { throw Self.invalid }
                if next == "(" {
                    guard templates.count < 32, templates[id] == nil, instances[id] == nil, constants[id] == nil
                    else { throw Self.invalid }
                    let params = try parameters()
                    let fields = try properties()
                    templates[id] = Template(kind: kind, parameters: params, properties: fields)
                } else {
                    try define(id, base: kind, start: begin)
                }
                last = begin
            } else if eat("let") {
                let id = try name()
                try expect("=")
                if following == "(" || following == "{" {
                    let base = try name()
                    try define(id, base: base, start: begin)
                } else {
                    guard constants.count < 128, constants[id] == nil, templates[id] == nil, instances[id] == nil
                    else { throw Self.invalid }
                    let raw = try value()
                    constants[id] = constants[raw] ?? raw
                }
                last = begin
            } else if eat("set") {
                guard moves.count < 192 else { throw Self.invalid }
                let id: String
                if eat("(") {
                    id = "@\(definitions.count)"
                    let base = try name()
                    try define(id, base: base, start: begin)
                    try expect(")")
                } else {
                    id = try name()
                }
                let props = try properties()
                let values = try resolve(props.pairs)
                let length = try value()
                guard let seconds = Self.time(try literal(length)) else { throw Self.invalid }
                last = min(Self.maxDuration, begin + seconds)
                var easing = ""
                if next == "," && (following.first == "\"" || following.first == "'") { index += 1 }
                if next.first == "\"" || next.first == "'" {
                    let curve = try value()
                    easing = try literal(curve)
                }
                let target = try props.targetKind.map { name in
                    TargetChange(destination: BASDestination(kind: name, arguments: try resolve(props.targetFields)))
                }
                moves.append(Move(name: id, fields: values, start: begin, end: last, easing: easing, target: target))
            } else {
                throw Self.invalid
            }
            end = max(last, end)
        }
        return end
    }
}
