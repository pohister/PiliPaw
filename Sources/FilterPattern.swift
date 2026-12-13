import SwiftUI

/// The four Flutter filters are independent, case-insensitive expressions.
/// Native keyword lists continue to use literal matching unless selected.
struct FilterPattern: Equatable {
    private let raw: String
    private let expression: NSRegularExpression?
    let issue: String?
    static let fields = ["recommendationTitles", "recommendationZones", "banWordForDyn", "banWordForReply"]
    static func key(_ field: String) -> String { "regex." + field }
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.raw == rhs.raw && lhs.issue == rhs.issue }
    init(_ raw: String) {
        self.raw = raw
        if raw.isEmpty {
            expression = nil
            issue = nil
            return
        }
        do {
            expression = try NSRegularExpression(pattern: raw, options: [.caseInsensitive])
            issue = nil
        } catch {
            expression = nil
            issue = "正则表达式无效，请检查括号及转义符"
        }
    }
    func matches(_ text: String) -> Bool {
        guard let expression else { return false }
        var hit = false
        let limit = ProcessInfo.processInfo.systemUptime + 0.01
        expression.enumerateMatches(in: text, options: .reportProgress, range: NSRange(text.startIndex..., in: text))
        { match, flags, stop in
            if match != nil {
                hit = true
                stop.pointee = true
            }
            if flags.contains(.progress) && ProcessInfo.processInfo.systemUptime > limit { stop.pointee = true }
        }
        return hit
    }
}
struct PatternControl: View {
    let title: String
    let value: String
    @Binding var enabled: Bool
    var body: some View {
        Toggle(title + "使用正则表达式", isOn: $enabled)
        if enabled, let problem = FilterPattern(value).issue { Text(problem).foregroundStyle(.red).font(.caption) }
    }
}
