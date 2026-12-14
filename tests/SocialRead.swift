import Foundation

// Read-only smoke checks. Never print responses, server errors, identities, IDs or counts.
// Chat history, notification feeds, cursor updates and session acknowledgements are excluded.
enum SocialRead {
    // Inspect the production wire format without printing post contents or updating the feed cursor.
    static func dynamicFormat(_ api: BiliService) async throws {
        let feed = try await api.socialFeed()
        var sample: String?
        var formats = Set<String>()
        for row in feed.items("items") {
            for item in [row, row.object("orig")] where !item.isEmpty {
                guard let post = Post(item) else { throw ClientError("动态解析失败") }
                let modules = item.object("modules")
                let author = modules.object("module_author")
                let content = modules.object("module_dynamic")
                let byline = post.segment.author.byline
                if CatalogProduct.url(author.object("pendant").text("image")) != nil, byline.pendant.isEmpty {
                    throw ClientError("动态丢失头像挂件")
                }
                let art = author.object("decorate")
                if CatalogProduct.url(art.text("card_url")) != nil {
                    guard !byline.card.isEmpty else { throw ClientError("动态丢失装扮") }
                    formats.insert("card_url")
                    if !byline.number.isEmpty { formats.insert("fan_number") }
                }
                for key in ["pendant","decorate","official_verify","vip","level","avatar"] where author[key] != nil {
                    formats.insert(key)
                }
                let blocks = [content.object("desc"), content.object("major").object("opus").object("summary")]
                let nodes = blocks.flatMap { $0.items("rich_text_nodes") }
                for node in nodes {
                    let type = node.text("type")
                    if type.hasPrefix("RICH_TEXT_NODE_TYPE_") { formats.insert(String(type.dropFirst(20))) }
                    if type == "RICH_TEXT_NODE_TYPE_EMOJI", !node.object("emoji").isEmpty {
                        guard let emote = InlineEmote(node.object("emoji")),
                              post.segment.captionLine?.runs.contains(where: { $0.media == .emoji(emote.url) }) == true
                        else { throw ClientError("动态丢失表情") }
                        if !node.object("emoji").text("icon_url").isEmpty { formats.insert("icon_url") }
                        sample = emote.url
                    }
                }
            }
        }
        guard !formats.isEmpty else { throw ClientError("没有动态样本") }
        print("dynamic formats", formats.sorted())
        if let sample {
            _ = try await ImageStore.shared.loadAsset(sample, width: 96, use: .sticker)
            print("PASS site emoji decoded")
        }
        print("PASS read-only dynamic parsing")
    }

    static func run(_ api: BiliService, mid: Int) async {
        func sample(_ category: String, _ operation: () async throws -> Bool) async {
            guard !Task.isCancelled else { return }
            do { print(category, try await operation() ? "OK" : "FAILED") } catch { print(category, "FAILED") }
        }
        await sample("emoji") {
            let packages = try await api.socialCharacters(business: "reply")
            return packages.contains { $0.items("emote").contains { !$0.text("text").isEmpty } }
        }
        await sample("notification-counts") {
            let data = try await api.socialUnread(privateMessages: false)
            return ["reply", "sys_msg", "at", "like"].contains { data[$0] != nil }
        }
        await sample("chat-fan-count") { try await api.socialFansCount(mid) >= 0 }
        await sample("chat-counts") {
            let data = try await api.socialUnread(privateMessages: true)
            return ["follow_unread", "unfollow_unread", "dustbin_unread"].contains { data[$0] != nil }
        }
        for part in SocialPreferenceSource.allCases {
            await sample("chat-setting-" + part.rawValue) {
                let data = try await api.socialPreferences(part)
                switch part {
                case .general: return data["msg_notify"] != nil && data["set_like"] != nil
                case .words: return data["words"] != nil || data["max_words_size"] != nil
                case .limits: return !data.isEmpty
                case .protection: return data["is_open"] != nil || data["options"] != nil
                }
            }
        }
        for box in [SocialInbox.dustbin, .others, .groups] {
            await sample("chat-folder-" + box.name) {
                let data = try await api.socialSessions(inbox: box)
                return data["session_list"] is [Object] || data["has_more"] != nil
            }
        }
        await sample("chat-member-cards") {
            let card = try await api.chatMemberCards([String(mid)]).object(String(mid))
            return !card.text("name").isEmpty
        }
        var target: Int?
        await sample("chat-list") {
            let data = try await api.socialSessions()
            target = data.items("session_list").first { $0.int("session_type") == 1 && $0.int("talker_id") > 0 }?.int(
                "talker_id")
            return data["session_list"] is [Object] || data.int("has_more") == 0 && data["has_more"] != nil
        }
        if let target {
            await sample("chat-push") {
                let info = try await api.socialPush(target, user: mid)
                return info["follow_status"] != nil || info["show_push_setting"] != nil
            }
            await sample("chat-mute") {
                let dnd = try await api.socialMute(target, user: mid)
                return dnd.items("uid_settings").first?["setting"] != nil
            }
        }
        await sample("post-mentions") { try await api.socialMentions()["groups"] is [Object] }
        await sample("post-topics") { try await api.socialTopics()["topic_items"] is [Object] }
        var dynamic: String?
        await sample("post-feed") {
            let data = try await api.socialFeed()
            dynamic = data.items("items").compactMap(Post.init).first?.id
            return dynamic != nil || (data.items("items").isEmpty && data["has_more"] != nil)
        }
        if let dynamic {
            await sample("post-detail") {
                let response = try await api.socialDetail(dynamic)
                return Post(response.object("item"))?.id == dynamic
            }
        }
        await sample("post-space") {
            let data = try await api.socialFeed(mid: mid)
            return data["items"] is [Object] || data["has_more"] != nil
        }
    }
}
