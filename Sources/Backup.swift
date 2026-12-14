import SwiftUI
import UniformTypeIdentifiers

struct SettingsArchive: Codable {
    let version: Int
    let toggles: [String: Bool]
    let numbers: [String: Double]
    let strings: [String: String]
    static let addedFlags = [
        "preferAV1", "autoSwitchRoute", "decodeAhead", "releasePausedVideo", "autoDualCaptions", "dynamicUnread", "laterUnfinished", "laterAscending",
        "mediaKeys", "miniOnTop", "offlineResume", "temporarySpeed", "socialRefresh", "noteScreenshots",
        "checkReplyVisibility", "autoOutline", "searchSuggestions",
    ]
    static let addedNumbers: [String: ClosedRange<Double>] = [
        "holdSpeed": 0.5...4, "sleepMinutes": 1...240, "liveQuality": 1...100000, "dynamicCheckMinutes": 0...60,
        "secondaryDelay": (-5)...5, "captionOpacity": 0...1, "refreshDisplacement": RefreshMetrics.heightRange,
    ]
    static let addedText = ["preferredMediaHost", "pinnedEmoji", "recommendationSource", "historyKind", "offlineSort",
                            "speedSteps"] + BrowseKey.allCases.map(\.preference)
    static let flags = addedFlags + [
        "preferHEVC", "bullets", "hideTop", "hideRolling", "hideBottom", "mergeBullets", "incognito", "skipIntros",
        "hideReverse", "hideAdvanced", "hideBAS", "bulletWhite", "hideSuperChat", "liveHideEmoji", "liveHideColor",
        "liveHideMedal", "showEnergy", "seekPreview", "saveReply", "socialHidePreview", "socialHideImages",
        "antiGoodsDyn", "showDynDispute", "showDynInteraction", "showVideoReply", "showBangumiReply",
        "defaultShowComment", "antiGoodsReply", "blockAtOnlyReply", "filterIntro", "autoPlayEnable",
        "alwaysExpandIntroPanel", "showRelatedVideo", "keyboardControl", "enableLongShowControl", "autoFullScreen",
        "autoExitFullScreen", "cacheDanmaku", "cacheSubtitles", "pauseOnMinimize", "wheelVolume", "doubleTapSeek",
        "showSidebarNames", "showMenuBarIcon", "trackpadActions", "pullToRefresh", "showCommandHints",
        "regex.recommendationTitles", "regex.recommendationZones", "regex.banWordForDyn", "regex.banWordForReply",
        "recommendationExempt", "recommendationRelated", "recommendationRetain", "savedRcmdTip", "bulletClick", "bulletHover",
    ]
    static let limits: [String: ClosedRange<Double>] = addedNumbers.merging([
        "trackpadSensitivity": 0.5...2, "quality": 0...127, "cardSize": 0...2, "speed": 0.5...4, "volume": 0...100, "bulletOpacity": 0.2...1,
        "bulletSize": 14...30, "bulletDuration": 4...12, "bulletCoverage": 0.25...1, "captionDelay": (-5)...5,
        "captionBottom": 0...150, "captionSize": 14...40, "bulletWeight": 0...10, "animeShader": 0...2,
        "articleFontSize": 13...30,
        "coverResolution": 0...2, "subtitlePreferenceV2": 0...3, "jumpInterval": 1...120, "cacheLimit": 32...512,
        "liveCacheLimit": 32...512, "cacheDuration": 1...15, "liveCacheDuration": 1...15,
        "recommendationSeconds": 0...86400, "recommendationViews": 0...1_000_000_000, "recommendationLikes": 0...100,
        "audioFormat": 0...30280, "replyLengthLimit": 0...100, "blockReplyAtCount": 0...100,
    ]) { old, _ in old }
    static let text = addedText + [
        "bulletBlock", "endMode", "liveBlockWords", "liveBlockUsers", "bulletOwnerBlock", "sponsorCategories",
        "socialKeywords", "banWordForDyn", "banWordForReply", "defaultDynamicType", "nativeTheme", "startSection",
        "recommendationTitles", "recommendationZones",
    ]
    static func encode(from d: UserDefaults = .standard) throws -> Data {
        let flags = Dictionary(
            uniqueKeysWithValues: Self.flags.compactMap { key in (d.object(forKey: key) as? Bool).map { (key, $0) } })
        let values = Dictionary(
            uniqueKeysWithValues: Self.limits.keys.compactMap { key in
                (d.object(forKey: key) as? NSNumber).map { (key, $0.doubleValue) }
            })
        let strings = Dictionary(
            uniqueKeysWithValues: Self.text.compactMap { key in d.string(forKey: key).map { (key, $0) } })
        return try JSONEncoder().encode(
            SettingsArchive(version: 2, toggles: flags, numbers: values, strings: strings))
    }
    // Flutter exports two Hive maps. Import only explicitly compatible preferences.
    static func legacy(_ root: Object, into d: UserDefaults) throws -> Int {
        guard let settings = root["setting"] as? Object, let video = root["video"] as? Object else {
            throw ClientError("旧版设置包格式不完整")
        }
        var entries = Object()
        var flags = [
            "enableAutoEnter": "autoFullScreen", "enableAutoExit": "autoExitFullScreen",
            "enableQuickDouble": "doubleTapSeek", "enableScrollVolume": "wheelVolume", "enableTapDm": "bulletClick",
            "pauseOnMinimize": "pauseOnMinimize",
            "exemptFilterForFollowed": "recommendationExempt", "enableSaveLastData": "recommendationRetain",
            "applyFilterToRelatedVideos": "recommendationRelated",
            "enableShowDanmaku": "bullets", "mergeDanmaku": "mergeBullets", "showSeekPreview": "seekPreview",
            "showDmChart": "showEnergy", "saveReply": "saveReply",
        ]
        for key in [
            "savedRcmdTip", "antiGoodsDyn", "showDynDispute", "showDynInteraction", "showVideoReply", "showBangumiReply",
            "defaultShowComment", "antiGoodsReply", "blockAtOnlyReply", "filterIntro", "autoPlayEnable",
            "keyboardControl", "enableLongShowControl", "alwaysExpandIntroPanel", "showRelatedVideo",
        ] { flags[key] = key }
        for (key, dest) in [
            "banWordForRecommend": "recommendationTitles", "banWordForZone": "recommendationZones",
            "banWordForReply": "banWordForReply", "banWordForDyn": "banWordForDyn",
        ] {
            if let text = settings[key] as? String {
                if let issue = FilterPattern(text).issue { throw ClientError(key + " · " + issue) }
                entries[dest] = text
                entries[FilterPattern.key(dest)] = !text.isEmpty
            }
        }
        for (key, dest) in flags {
            guard let raw = settings[key] as? NSNumber, CFGetTypeID(raw) == CFBooleanGetTypeID() else { continue }
            entries[dest] = raw.boolValue
        }
        if let hidden = settings["hideSideBarLabel"] as? Bool { entries["showSidebarNames"] = !hidden }
        if let mode = settings["themeMode"] as? Int, (0...2).contains(mode) {
            entries["nativeTheme"] = ["light", "dark", "system"][mode]
        }
        if let qa = settings["defaultVideoQa"] as? Int,
            [16, 32, 64, 74, 80, 112, 116, 120, 125, 126, 127].contains(qa)
        {
            entries["quality"] = qa
        }
        if let qa = settings["defaultAudioQa"] as? Int, [0, 30216, 30232, 30280, 30250, 30251].contains(qa) {
            entries["audioFormat"] = qa
        }
        if let codecs = settings["preferCodecs"] as? [String], let codec = codecs.first {
            entries["preferHEVC"] = codec == "HEVC"
            entries["preferAV1"] = codec == "AV1"
        }
        if let mode = video["playRepeat"] as? Int, (0...4).contains(mode) {
            entries["endMode"] = ["stop", "next", "repeat", "loop", "related"][mode]
        }
        if let mode = settings["rcmdSource"] as? Int, (0...2).contains(mode) {
            entries["recommendationSource"] = ["app", "web", "desktop"][mode]
        }
        if let live = settings["liveQuality"] as? Int, (1...100000).contains(live) { entries["liveQuality"] = live }
        if let speeds = video["speedsList"] as? [Double] {
            let text = speeds.map { String($0) }.joined(separator: " ")
            if SpeedSteps.parse(text) != nil { entries["speedSteps"] = text }
        }
        if let blocked = settings["danmakuBlockType"] as? [Int] {
            for (index, name) in [2: "hideRolling", 4: "hideBottom", 5: "hideTop", 7: "hideAdvanced"] {
                entries[name] = blocked.contains(index)
            }
        }
        let values = [
            "fastForBackwardDuration": "jumpInterval", "subtitlePreferenceV2": "subtitlePreferenceV2",
            "refreshDisplacement": "refreshDisplacement",
            "playerVolume": "volume", "minLikeRatioForRecommend": "recommendationLikes",
            "minDurationForRcmd": "recommendationSeconds", "minPlayForRcmd": "recommendationViews",
            "replyLengthLimit": "replyLengthLimit", "blockReplyAtCount": "blockReplyAtCount",
            "danmakuWeight": "bulletWeight", "danmakuShowArea": "bulletCoverage", "danmakuOpacity": "bulletOpacity",
            "danmakuDuration": "bulletDuration", "superResolutionType": "animeShader",
            "danmakuFontScale": "bulletSize", "playSpeedDefault": "speed", "longPressSpeedDefault": "holdSpeed",
        ]
        for (key, dest) in values {
            let dict = ["playSpeedDefault", "longPressSpeedDefault"].contains(key) ? video : settings
            guard let raw = dict[key] as? NSNumber, CFGetTypeID(raw) != CFBooleanGetTypeID() else { continue }
            let value = raw.doubleValue * (key == "danmakuFontScale" ? 15 : 1)
            guard limits[dest]?.contains(value) == true else { continue }
            if dest.hasPrefix("recommendation")
                || [
                    "jumpInterval", "subtitlePreferenceV2", "animeShader", "bulletWeight", "replyLengthLimit",
                    "blockReplyAtCount",
                ].contains(dest)
            {
                guard value.rounded() == value else { continue }
                entries[dest] = Int(value)
            } else {
                entries[dest] = value
            }
        }
        guard !entries.isEmpty else { throw ClientError("旧版备份中没有可迁移的设置") }
        for (key, value) in entries { d.set(value, forKey: key) }
        return entries.count
    }
    @discardableResult
    static func restore(_ data: Data, into d: UserDefaults = .standard) throws -> String {
        guard data.count < 2_000_000 else { throw ClientError("文件过大，无法作为偏好设置恢复") }
        if let root = try JSONSerialization.jsonObject(with: data) as? Object, root["setting"] != nil {
            let count = try legacy(root, into: d)
            return "从旧版迁移了 \(count) 项兼容设置，保留其他本机偏好"
        }
        let saved = try JSONDecoder().decode(Self.self, from: data)
        let continuous: Set<String> = ["refreshDisplacement", "trackpadSensitivity", "speed", "volume", "bulletOpacity", "bulletDuration",
                                       "bulletCoverage", "captionDelay", "secondaryDelay", "holdSpeed", "captionOpacity",
                                       "bulletSize", "captionSize", "captionBottom", "articleFontSize", "bulletWeight"]
        guard [1, 2].contains(saved.version), saved.toggles.keys.allSatisfy(Self.flags.contains),
            saved.numbers.allSatisfy({ Self.limits[$0.key]?.contains($0.value) == true }),
            saved.strings.keys.allSatisfy(Self.text.contains),
            ["system", "light", "dark"].contains(saved.strings["nativeTheme"] ?? "system"),
            ["all", "video", "pgc", "article"].contains(saved.strings["defaultDynamicType"] ?? "all"),
            [0, 30216, 30232, 30280, 30250, 30251].contains(saved.numbers["audioFormat"] ?? 0),
            [0,16,32,64,74,80,112,116,120,125,126,127].contains(saved.numbers["quality"] ?? 0),
            [0,1,2,5,10,15,30,60].contains(saved.numbers["dynamicCheckMinutes"] ?? 0),
            saved.numbers.allSatisfy({ continuous.contains($0.key) || $0.value.rounded() == $0.value }),
            ["next", "repeat", "stop", "loop", "related"].contains(saved.strings["endMode"] ?? "stop"),
            ["web", "desktop", "app"].contains(saved.strings["recommendationSource"] ?? "web"),
            ["recent", "size", "title"].contains(saved.strings["offlineSort"] ?? "recent"),
            HistoryKind(rawValue: saved.strings["historyKind"] ?? "all") != nil,
            SectionID(rawValue: saved.strings["startSection"] ?? SectionID.home.rawValue) != nil
        else { throw ClientError("不兼容的备份格式或数值") }
        if let host = saved.strings["preferredMediaHost"], !host.isEmpty {
            guard host.count <= 253, host.range(of: #"^[a-zA-Z0-9.-]+$"#, options: .regularExpression) != nil,
                  host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({
                      (1...63).contains($0.count) && $0.first != "-" && $0.last != "-"
                  }) else { throw ClientError("无效的优先线路域名") }
        }
        if let speeds = saved.strings["speedSteps"], !speeds.isEmpty, SpeedSteps.parse(speeds) == nil {
            throw ClientError("不兼容的倍速档位")
        }
        var used = Set<String>()
        for shortcut in BrowseKey.allCases {
            let chord = saved.strings[shortcut.preference] ?? shortcut.spec.1
            guard BrowseKey.available(chord, for: shortcut), used.insert(chord).inserted else {
                throw ClientError("快捷键无效或重复 · " + shortcut.spec.0)
            }
        }
        for field in FilterPattern.fields where saved.toggles[FilterPattern.key(field)] == true {
            if let error = FilterPattern(saved.strings[field] ?? "").issue {
                throw ClientError(field + " · " + error)
            }
        }
        // Version 1 never captured these keys. Preserve their current local values.
        for key in Self.flags where saved.version == 2 || !addedFlags.contains(key) { d.set(saved.toggles[key], forKey: key) }
        for key in Self.limits.keys where saved.version == 2 || addedNumbers[key] == nil { d.set(saved.numbers[key], forKey: key) }
        for key in Self.text where saved.version == 2 || !addedText.contains(key) { d.set(saved.strings[key], forKey: key) }
        return "已恢复原生版设置"
    }
}

final class BackupTransport: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) { completionHandler(nil) }
}

struct BackupView: View {
    @ObservedObject var library: Library
    @StateObject var state = SheetState()
    @StateObject private var dav = DAVForm()
    func restore(_ data: Data) throws {
        let feedback = try SettingsArchive.restore(data)
        let d = UserDefaults.standard
        library.columns = d.integer(forKey: "cardSize")
        library.player.volume = (d.object(forKey: "volume") as? Double) ?? 65
        library.player.transientRate = d.bool(forKey: "temporarySpeed")
        library.player.rate = d.double(forKey: "speed").clampedSpeed
        BrowseKey.reload()
        library.applyLibraryDefaults(.later)
        library.applyLibraryDefaults(.history)
        library.player.showBullets = d.bool(forKey: "bullets")
        state.feedback = feedback
    }
    func transfer(_ action: WebDAVTarget.Action) {
        state.run {
            let target = try dav.target()
            let session = URLSession(configuration: .ephemeral, delegate: BackupTransport(), delegateQueue: nil)
            defer { session.invalidateAndCancel() }
            let data = try await target.perform(action, session: session, username: dav.user, password: dav.password)
            switch action {
            case .check: state.feedback = "WebDAV 连接成功"
            case .upload: state.feedback = "已上传 " + target.file.lastPathComponent
            case .download: try restore(data)
            }
        }
    }
    var body: some View {
        Form {
            if let error = state.error { Text(error).foregroundStyle(.red) }
            if let feedback = state.feedback { Text(feedback) }
            Section("偏好设置") {
                Text("包含播放、显示、弹幕、过滤、搜索联想、快捷键与线路偏好。账号凭据、云端同步、系统索引、会话恢复、资料隔离、下载目录、第三方查询开关和更新地址留在本机。").foregroundStyle(.secondary)
                HStack {
                    Button("导出到文件") {
                        let panel = NSSavePanel()
                        panel.nameFieldStringValue = "PiliPaw.json"
                        panel.allowedContentTypes = [.json]
                        if panel.runModal() == .OK, let url = panel.url {
                            state.run {
                                try SettingsArchive.encode().write(to: url, options: .atomic)
                                state.feedback = "已完成导出"
                            }
                        }
                    }
                    Button("恢复或导入旧版 JSON…") {
                        let panel = NSOpenPanel()
                        panel.allowedContentTypes = [.json]
                        if panel.runModal() == .OK, let url = panel.url {
                            state.run { try restore(Data(contentsOf: url)) }
                        }
                    }
                }
            }
            PersonalBackup(library: library, state: state)
            Section("WebDAV · 仅同步偏好") {
                Picker("目标", selection: $dav.location) {
                    ForEach(BackupLocation.allCases) { Text($0.rawValue).tag($0) }
                }.id("webdav").pointerHighlight()
                TextField(dav.location == .file ? "文件地址" : "服务器地址", text: $dav.address, prompt: Text("https://…")).pointerHighlight()
                if dav.location != .file {
                    TextField("备份目录", text: $dav.directory, prompt: Text("相对于 WebDAV 根目录")).pointerHighlight()
                    Text("PiliPlus/" + dav.location.filename).font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                TextField("用户名", text: $dav.user).pointerHighlight()
                SecureField("密码", text: $dav.password).pointerHighlight()
                HStack {
                    Button("测试连接") { transfer(.check) }
                    Button("存入钥匙串") {
                        state.run {
                            try dav.store()
                            state.feedback = "WebDAV 配置已保存至本机钥匙串"
                        }
                    }
                    Button("读取配置") {
                        state.run {
                            try dav.retrieve()
                            state.feedback = "已读取 WebDAV 配置"
                        }
                    }
                    Button("移除配置…") { state.detailOpen = true }.confirmationDialog(
                        "从钥匙串移除这份 WebDAV 配置？", isPresented: $state.detailOpen
                    ) {
                        Button("移除", role: .destructive) {
                            state.run {
                                try dav.erase()
                                state.feedback = "已移除保存的配置"
                            }
                        }
                    }
                }
                Text("默认仅本次使用。原版的桌面、手机与平板备份只能下载，上传到原生版目录时会按需创建文件夹。").font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("上传备份…") { state.confirmDelete = true }.confirmationDialog(
                        "上传本机设置并覆盖目标文件？", isPresented: $state.confirmDelete
                    ) {
                        Button("上传") {
                            do { transfer(.upload(try SettingsArchive.encode())) } catch {
                                state.error = error.localizedDescription
                            }
                        }
                    } message: {
                        Text((try? dav.target().file.absoluteString) ?? "地址未通过校验")
                    }.disabled(!dav.location.writable)
                    Button("下载并恢复…") { state.confirmRemove = true }.confirmationDialog(
                        "使用目标文件恢复本机偏好设置？", isPresented: $state.confirmRemove
                    ) {
                        Button("恢复") { transfer(.download) }
                    }
                }.disabled(dav.address.isEmpty)
            }
        }.formStyle(.grouped).disabled(state.busy)
    }
}
