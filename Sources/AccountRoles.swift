import SwiftUI
import WebKit

enum AccountRole: String, CaseIterable, Identifiable {
    case recommendation = "推荐"
    case playback = "播放取流"
    case history = "云端历史与进度"
    var id: String { rawValue }
}
struct RoleBinding {
    let identity: String
    let profile: Profile
    let api: BiliService
    let follows: CreatorFollows
}

struct AccountRoleSettings: View {
    @ObservedObject var library: Library
    var body: some View {
        Section("分配账号") {
            if let profile = library.account {
                LabeledContent("主账号", value: profile.name + " · " + String(profile.mid))
                ForEach(AccountRole.allCases) { role in
                    Picker(role.rawValue, selection: Binding(
                        get: { library.roles[role]?.identity ?? library.identity },
                        set: { identity in Task { await library.assignRole(role, to: identity) } }
                    )) {
                        Text("跟随主账号").tag(library.identity)
                        ForEach(library.profiles.keys.sorted().filter { $0 != library.identity }, id: \.self) { id in
                            Text(library.profiles[id] ?? id).tag(id)
                        }
                    }.disabled(library.changingRole || library.switching)
                }
                if let error = library.roleError { Text(error).foregroundStyle(.red) }
                Text("分配仅用于本次登录会话。切换主账号后恢复默认。推荐与推荐反馈使用推荐账号，播放取流从下次打开视频生效。点赞、评论、收藏和下载仍使用主账号。")
                    .font(.caption).foregroundStyle(.secondary)
            } else { Text("登录后可为推荐、播放与历史分别选择已登录账号。").foregroundStyle(.secondary) }
        }
    }
}
