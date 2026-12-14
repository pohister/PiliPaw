import Foundation

struct WeeklyIssue: Identifiable {
    let id: Int
    let name: String
    let subject: String
    var number: String { "第\(id)期" }
    var period: String {
        guard let end = name.firstIndex(of: "期") else { return name }
        return name[name.index(after: end)...].trimmingCharacters(in: .whitespaces)
    }
    func matches(_ keyword: String) -> Bool {
        keyword.isEmpty || name.localizedCaseInsensitiveContains(keyword)
            || number.contains(keyword) || subject.localizedCaseInsensitiveContains(keyword)
    }
}

// The grid's season index (type 1) offers different orders for each section.
// The advanced filter window (type 0) reads its own options from the service.
struct SeasonCategory: Identifiable {
    let id: Int
    let section: SectionID
    let orders: [String]
    var rankingID: String { "pgc:\(id)" }
    static let all: [Self] = [
        .init(id: 1, section: .series, orders: ["2", "0", "4", "3", "5"]),
        .init(id: 4, section: .cartoon, orders: ["2", "0", "4", "3", "5"]),
        .init(id: 2, section: .film, orders: ["2", "0", "4", "6"]),
        .init(id: 3, section: .documentary, orders: ["2", "0", "4", "6", "1"]),
        .init(id: 5, section: .tv, orders: ["2", "0", "4", "3", "1"]),
        .init(id: 7, section: .variety, orders: ["2", "0", "4", "6", "1"]),
    ]
    func order(_ value: String) -> String { orders.contains(value) ? value : orders[0] }
    func label(_ value: String) -> String {
        switch value {
        case "0": "更新时间"
        case "1": "弹幕数"
        case "3": section == .tv ? "追剧人数" : "追番人数"
        case "4": "最高评分"
        case "5": "开播时间"
        case "6": "上映时间"
        default: "播放量"
        }
    }
}

extension SectionID {
    var seasonCategory: SeasonCategory? { SeasonCategory.all.first { $0.section == self } }
}
