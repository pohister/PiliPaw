import Foundation

struct Bullet: Hashable {
    let start: Double
    var text: String
    var color: Int
    var lane: Int
    let mode: Int
    var id: String = ""
    var owner = ""
    var weight = 0
    var motion: BarrageMotion?
    var isEmoji = false
    var fontSize = 25
    var rolling: Bool { mode == 1 || mode == 6 }

    // Animated nodes may carry hundreds of keyframes. Equality still checks the
    // full payload, but per-frame lookup only needs these stable identifiers.
    func hash(into hasher: inout Hasher) {
        hasher.combine(start)
        hasher.combine(id)
        hasher.combine(mode)
        hasher.combine(lane)
        hasher.combine(text)
        hasher.combine(motion?.node)
    }

    static func placed(_ entries: [Bullet]) -> [Bullet] {
        var available = [Double](repeating: -1, count: 12)
        return entries.sorted { $0.start < $1.start }.map { row in
            if row.motion != nil { return row }
            let lanes = row.mode == 4 ? 11...11 : row.mode == 5 ? 0...0 : 1...10
            var result = row
            if let lane = lanes.first(where: { available[$0] <= row.start }) {
                available[lane] = row.start + (row.rolling ? min(5, 1.4 + Double(row.text.count) * 0.11) : 4)
                result.lane = lane
            } else {
                result.lane = -1
            }  // Retain in searchable list when every lane is busy.
            return result
        }
    }
}

final class DanmakuParser: NSObject, XMLParserDelegate {
    private var fields = [Substring]()
    private var text = ""
    private var items = [Bullet]()

    static func parse(_ data: Data) throws -> [Bullet] {
        let reader = DanmakuParser()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        guard parser.parse() else { throw parser.parserError ?? ClientError("无法读取弹幕") }
        return Bullet.placed(reader.items)
    }

    func parser(
        _ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
        qualifiedName: String?, attributes: [String: String]
    ) {
        if name == "d" {
            fields = attributes["p"]?.split(separator: ",", omittingEmptySubsequences: false) ?? []
            text = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if !fields.isEmpty { text.append(string) }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        guard name == "d" else { return }
        defer { fields = [] }
        guard fields.count >= 4, let time = Double(fields[0]), time.isFinite, time >= 0,
            let mode = Int(fields[1]), (1...7).contains(mode) || mode == 9, !text.isEmpty
        else { return }
        let entry = Bullet(
            start: time, text: text, color: Int(fields[3]) ?? 0xffffff, lane: 0, mode: mode < 4 ? 1 : mode,
            id: fields.count > 7 ? String(fields[7]) : "", owner: fields.count > 6 ? String(fields[6]) : "",
            weight: fields.count > 8 ? Int(fields[8]) ?? 0 : 0)
        items += BarrageMotion.points(for: entry, font: Double(Int(fields[2]) ?? 25))
    }
}

extension Array where Element == Bullet {
    func active(at time: Double, travel: Double = 7, ahead: Double = 0) -> ArraySlice<Bullet> {
        var low = 0
        var high = count
        while low < high {
            let mid = (low + high) / 2
            if self[mid].start < time - Swift.max(4, travel) { low = mid + 1 } else { high = mid }
        }
        return self[low...].prefix { $0.start <= time + ahead }
    }
}

// Use the host timestamp captured alongside the mpv position. Rate adjustment
// preserves the current on-screen position even when samples arrive late.
struct MediaTimeline {
    private(set) var host = 0.0
    private(set) var position = 0.0
    private(set) var rate = 0.0
    private var initialized = false
    private var lastSample = 0.0
    private(set) var generation = 0

    func value(at now: Double) -> Double {
        position + (now - host) * rate
    }

    mutating func sample(position measured: Double, at now: Double, speed: Double, seek: Bool = false) {
        let predicted = value(at: now)
        let delta = measured - predicted
        // A cache stall can leave the predicted cursor ahead of the video.
        // Only a real seek may rewind a scrolling layer.
        let discontinuity =
            !initialized || seek || measured < lastSample - 0.4 || delta > max(0.40, 0.22 * max(rate, speed))
        if discontinuity {
            generation += 1
            position = measured
            rate = speed
        } else {
            position = predicted
            let correction = min(0.04 * speed, max(-0.10 * speed, delta * 0.8))
            rate = delta < -0.5 ? 0 : speed + correction
        }
        lastSample = measured
        initialized = true
        host = now
    }
}

struct BulletStyle: Equatable {
    let size: Double
    let duration: Double
    let coverage: Double
    let hiddenModes: Set<Int>
    let merge: Bool
    let blocked: [String]
    var blockedUsers: Set<String> = []
    var weight = 0
    var white = false
    var hideEmoji = false
    var patterns = [FilterPattern]()

    func allows(_ bullet: Bullet) -> Bool {
        bullet.lane >= 0 && bullet.weight >= weight && (!hideEmoji || !bullet.isEmoji)
            && !hiddenModes.contains(bullet.mode) && !blockedUsers.contains(bullet.owner)
            && !blocked.contains { bullet.text.localizedCaseInsensitiveContains($0) }
    }
}
