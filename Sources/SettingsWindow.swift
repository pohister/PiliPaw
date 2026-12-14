import SwiftUI

struct PanelSidebarRow: View {
    let title: String
    let symbol: String
    let tint: Color
    let selected: Bool
    var count = 0
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(.white)
                    .frame(width: 23, height: 23).background(tint.gradient, in: RoundedRectangle(cornerRadius: 6))
                Text(title).fontWeight(selected ? .medium : .regular)
                Spacer(minLength: 0)
                if count > 0 {
                    Text(count.formatted()).font(.caption.weight(.medium)).monospacedDigit()
                        .padding(.horizontal, 6).frame(minWidth: 19, minHeight: 18)
                        .background(.quaternary, in: Capsule())
                }
            }.padding(.horizontal, 9).frame(height: 34).contentShape(Rectangle())
                .background(selected ? Color.accentColor.opacity(0.17) : .clear, in: RoundedRectangle(cornerRadius: 8))
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct Preferences: View {
    @ObservedObject var library: Library
    @StateObject var search = SheetState()
    @FocusState private var finding: Bool

    var body: some View {
        let terms = SettingsPage.terms(search.keyword)
        let matches = terms.isEmpty ? SettingsPage.allCases : SettingsPage.allCases.filter { $0.matches(terms: terms) }
        let selected = matches.contains(library.settingsPage) ? library.settingsPage : matches.first
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                searchBar(selected)
                ScrollViewReader { proxy in
                    let filtered = Set(matches)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(SettingsPage.groups.indices, id: \.self) { i in
                                let group = SettingsPage.groups[i]
                                let pages = group.1.filter { filtered.contains($0) }
                                if !pages.isEmpty {
                                    Text(group.0).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                                        .padding(.top, 10).padding(.bottom, 3).padding(.leading, 9)
                                    ForEach(pages) { page in row(page, selected: selected).id(page) }
                                }
                            }
                        }.padding(.horizontal, 9).padding(.bottom, 12)
                    }
                    .onChange(of: selected, initial: true) { _, page in if let page { proxy.scrollTo(page) } }
                }
            }.frame(width: 210).background(.bar)
            Divider()
            if let selected {
                VStack(spacing: 0) {
                    HStack {
                        Text(selected.rawValue).font(.title3.weight(.semibold))
                        Spacer()
                        if !search.keyword.isEmpty {
                            Text("匹配 \(matches.count) 项分类").foregroundStyle(.secondary).font(.callout)
                            Button("显示全部") { library.settingsPage = selected; search.keyword = "" }
                        }
                    }.padding(.horizontal, 20).frame(height: 54)
                    Divider()
                    ScrollViewReader { proxy in
                        let target = selected.anchor(search.keyword)
                        detail(selected).id(selected).formStyle(.grouped)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .task(id: target) {
                                guard let target else { return }
                                await Task.yield()
                                if !Task.isCancelled { proxy.scrollTo(target, anchor: .top) }
                            }
                    }
                }
            } else {
                ContentUnavailableView {
                    Label("没有匹配的设置", systemImage: "magnifyingglass")
                } description: { Text("试试“倍速”“字幕”或“下载”。") }
                actions: { Button("清除搜索") { search.keyword = ""; finding = true } }
            }
        }
        .frame(minWidth: 790, idealWidth: 894, maxWidth: 1160, minHeight: 500, idealHeight: 678, maxHeight: 1050)
        .onReceive(library.$settingsPage) { page in
            if !search.keyword.isEmpty && !page.matches(search.keyword) { search.keyword = "" }
        }
    }

    private func searchBar(_ selected: SettingsPage?) -> some View {
        HStack(spacing: 6) {
            Button {
                let event = NSApp.currentEvent
                if event?.type == .keyDown && event?.isARepeat == true { return }
                if finding && event?.type != .leftMouseUp && event?.type != .leftMouseDown {
                    search.keyword = ""
                    finding = false
                } else {
                    finding = true
                }
            } label: { Image(systemName: "magnifyingglass") }
                .buttonStyle(.plain).keyboardShortcut("f", modifiers: .command).help("搜索或退出搜索 ⌘F")
            TextField("搜索设置", text: $search.keyword).textFieldStyle(.plain).focused($finding)
                .onSubmit { if let selected { library.settingsPage = selected; finding = false } }
            if !search.keyword.isEmpty {
                Button { search.keyword = ""; finding = true } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).help("清除搜索")
            }
        }.padding(.horizontal, 9).frame(height: 29).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            .padding(.horizontal, 12).frame(height: 54)
            .onExitCommand { search.keyword = ""; finding = false }
    }
    private func row(_ page: SettingsPage, selected: SettingsPage?) -> some View {
        PanelSidebarRow(title: page.rawValue, symbol: page.details.0, tint: page.details.1, selected: selected == page) {
            library.settingsPage = page
            finding = false
        }
    }
    @ViewBuilder private func detail(_ page: SettingsPage) -> some View {
        switch page {
        case .general: Form { GeneralSettings(library: library) }
        case .input: Form { PlayerInputSettings(); InputPreferences() }
        case .accounts: Form { ProfileSettings(library: library); AccountRoleSettings(library: library).id("roles") }
        case .privacy: Form { PrivacySettings(library: library, cache: library.cache, index: library.localIndex) }
        case .recommendations: Form { DiscoverySettings(library: library); RecommendationPreferences() }
        case .posts: Form { DynamicSettings(); Section("动态显示与过滤") { SocialFeedPreferences() } }
        case .replies: Form { PostingSettings(); ReplyPreferences() }
        case .messages: Form { LocalMessageSettings(library: library); SocialNotificationSettings(library: library).id("notices") }
        case .playback: Form { PlaybackSettings(library: library); SpeedSettings(library: library) }
        case .streams: Form { StreamSettings(library: library) }
        case .network: Form { NetworkSettings() }
        case .subtitles: Form { SubtitleSettings() }
        case .barrage: Form { BulletSettings(library: library) }
        case .live: Form { LiveQualitySettings(); LiveFilterSettings() }
        case .skipping: Form { SkipSettings() }
        case .bookmarks: Form {
            LaterSettings(library: library)
            SmartFolderSettings(library: library).id(library.localSuffix)
        }
        case .downloads: Form { DownloadSettings(cache: library.cache).id(library.localSuffix) }
        case .backups: BackupView(library: library)
        case .about: Form { VersionSettings() }
        }
    }
}
