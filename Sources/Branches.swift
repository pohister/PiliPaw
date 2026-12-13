import Foundation

// Parse only numbers, story variables and the operators used by stein.
// No expression from the server is passed to a script engine.
private struct StoryExpression {
    private let tokens: [String]
    private var index = 0
    private let values: [String: Double]
    private let invalid = ClientError("此互动剧情使用了暂不支持的条件")
    init(_ text: String, values: [String: Double]) throws {
        let scanner = Scanner(string: text)
        scanner.locale = Locale(identifier: "en_US_POSIX")
        let words = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_.$"))
        var parsed = [String]()
        while !scanner.isAtEnd {
            guard parsed.count < 256 else { throw ClientError("剧情条件过长") }
            if let name = scanner.scanCharacters(from: words) {
                parsed.append(name)
                continue
            }
            if let op = ["&&", "||", ">=", "<=", "==", "!="].first(where: { scanner.scanString($0) != nil }) {
                parsed.append(op)
                continue
            }
            guard let c = scanner.scanCharacter() else { break }
            parsed.append(String(c))
        }
        self.tokens = parsed
        self.values = values
    }
    private static let levels = [
        "||": 1, "&&": 2, "==": 3, "!=": 3, ">": 4, ">=": 4, "<": 4, "<=": 4, "+": 5, "-": 5, "*": 6, "/": 6, "%": 6,
    ]
    private mutating func evaluate(_ level: Int) throws -> Double {
        guard index < tokens.count else { throw invalid }
        let first = tokens[index]
        index += 1
        var value: Double
        switch first {
        case "(":
            value = try evaluate(1)
            guard index < tokens.count, tokens[index] == ")" else { throw invalid }
            index += 1
        case "+": value = try evaluate(7)
        case "-": value = -(try evaluate(7))
        case "!": value = try evaluate(7) == 0 ? 1 : 0
        case "true": value = 1
        case "false": value = 0
        default:
            guard let number = values[first] ?? Double(first), number.isFinite else { throw invalid }
            value = number
        }
        while index < tokens.count, let precedence = Self.levels[tokens[index]], precedence >= level {
            let op = tokens[index]
            index += 1
            let other = try evaluate(precedence + 1)
            switch op {
            case "||": value = value != 0 || other != 0 ? 1 : 0
            case "&&": value = value != 0 && other != 0 ? 1 : 0
            case "==": value = value == other ? 1 : 0
            case "!=": value = value != other ? 1 : 0
            case "<": value = value < other ? 1 : 0
            case "<=": value = value <= other ? 1 : 0
            case ">": value = value > other ? 1 : 0
            case ">=": value = value >= other ? 1 : 0
            case "+": value += other
            case "-": value -= other
            case "*": value *= other
            case "/": value /= other
            case "%": value = value.truncatingRemainder(dividingBy: other)
            default: throw invalid
            }
            guard value.isFinite else { throw invalid }
        }
        if level == 1, index < tokens.count, tokens[index] == "?" {
            index += 1
            let yes = try evaluate(1)
            guard index < tokens.count, tokens[index] == ":" else { throw invalid }
            index += 1
            let no = try evaluate(1)
            value = value != 0 ? yes : no
        }
        return value
    }
    static func apply(_ action: String, to values: inout [String: Double]) throws {
        let error = ClientError("此互动剧情使用了暂不支持的变量操作")
        guard action.utf8.count <= 8192 else { throw error }
        for raw in action.split(separator: ";") {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            let key: String
            let rhs: String
            if line.hasSuffix("++") || line.hasSuffix("--") {
                key = String(line.dropLast(2)).trimmingCharacters(in: .whitespaces)
                rhs = key + (line.hasSuffix("++") ? "+1" : "-1")
            } else {
                let pair = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard pair.count == 2 else { throw error }
                var lhs = pair[0].trimmingCharacters(in: .whitespaces)
                if let last = lhs.last, "+-*/%".contains(last) {
                    lhs.removeLast()
                    lhs = lhs.trimmingCharacters(in: .whitespaces)
                    rhs = lhs + String(last) + "(" + pair[1] + ")"
                } else {
                    rhs = String(pair[1])
                }
                key = lhs
            }
            guard values[key] != nil else { throw error }
            var expression = try StoryExpression(rhs, values: values)
            values[key] = try expression.result()
        }
    }
    mutating func result() throws -> Double {
        let n = try evaluate(1)
        guard index == tokens.count else { throw invalid }
        return n
    }
}

struct StoryChoice: Identifiable {
    let id: Int
    let part: Part
    let values: [String: Double]
    let preferred: Bool
    let point: CGPoint?

    static func point(_ item: Object, dimensions: Object) -> CGPoint? {
        guard let x = Double(item.text("x")), let y = Double(item.text("y")), x >= 0, y >= 0 else { return nil }
        let normalized = x <= 1 && y <= 1
        let w = dimensions.int("width")
        let h = dimensions.int("height")
        let u = normalized ? x : x / Double(w > 0 ? w : 667)
        let v = normalized ? y : y / Double(h > 0 ? h : 375)
        guard u <= 1, v <= 1 else { return nil }
        return CGPoint(x: u, y: v)
    }
    func location(in area: CGSize, video: CGSize) -> CGPoint? {
        guard let point, video.width > 0, video.height > 0 else { return nil }
        let scale = min(area.width / video.width, area.height / video.height)
        return CGPoint(
            x: area.width / 2 + (point.x - 0.5) * video.width * scale,
            y: area.height / 2 + (point.y - 0.5) * video.height * scale)
    }
}
struct StoryQuestion: Identifiable {
    let id: Int
    let title: String
    let startMS: Int
    let endMS: Int
    let seconds: Double
    let choices: [StoryChoice]
    var automatic: StoryChoice? { choices.first(where: \.preferred) ?? choices.first }
    func active(time: Double, duration: Double, ended: Bool) -> Bool {
        if startMS == 0 && endMS == 0 { return ended }
        let start = startMS < 0 ? duration + Double(startMS) / 1000 : Double(startMS) / 1000
        let end = endMS <= 0 ? duration + Double(endMS) / 1000 : Double(endMS) / 1000
        return !ended && time >= start && time < end
    }
    static func parse(_ data: Object, values: inout [String: Double]) throws -> [Self] {
        for entry in data.items("hidden_vars") {
            let key = entry.text("id_v2")
            if !key.isEmpty, values[key] == nil, let value = Double(entry.text("value")), value.isFinite {
                values[key] = value
            }
        }
        var result = [Self]()
        for (i, question) in data.object("edges").items("questions").enumerated() {
            var choices = [StoryChoice]()
            for item in question.items("choices") {
                let edge = item.int("id")
                guard item.int("cid") > 0, edge > 0 else { continue }
                let condition = item.text("condition").trimmingCharacters(in: .whitespacesAndNewlines)
                if !condition.isEmpty {
                    var expression = try StoryExpression(condition, values: values)
                    if try expression.result() == 0 { continue }
                }
                var next = values
                try StoryExpression.apply(item.text("native_action"), to: &next)
                let part = Part(id: item.int("cid"), name: item.text("option"), duration: 0, edge: edge)
                choices.append(
                    StoryChoice(
                        id: edge, part: part, values: next, preferred: item.int("is_default") == 1,
                        point: StoryChoice.point(item, dimensions: data.object("dimension"))))
            }
            if !choices.isEmpty {
                result.append(
                    Self(
                        id: i, title: question.text("title"),
                        startMS: question["start_time_r"] == nil
                            ? question.int("start_time") : question.int("start_time_r"),
                        endMS: question["end_time_r"] == nil ? question.int("end_time") : question.int("end_time_r"),
                        seconds: Double(min(3_600_000, max(0, question.int("duration")))) / 1000,
                        choices: choices))
            }
        }
        return result
    }
}
