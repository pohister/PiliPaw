import Foundation
import ImageIO
import UniformTypeIdentifiers

enum SocialCheck {
    static func run() throws {
        try community()
        try sendPrivacy()
        try nativeMigration()
        try editing()
        func check(_ ok: Bool, _ error: String) throws { if !ok { throw ClientError(error) } }
        var draft = SocialDraft()
        draft.text = "你好 "
        try draft.mention(SocialTarget(id: "789", name: "彩虹"))
        draft.text += "[微笑]"
        draft.topic = SocialTarget(id: "678", name: "今天的天气")
        draft.isPrivate = true
        draft.scheduled = true
        var invalidPrivacy = false
        do { try draft.validate() } catch { invalidPrivacy = true }
        try check(invalidPrivacy, "拒绝同时定时发布与仅自己可见")
        draft.scheduled = false
        draft.replyMode = 2
        draft.attach = 1
        draft.cardTitle = "出门吗"
        var rejected = false
        do { try draft.validate() } catch { rejected = true }
        try check(rejected, "投票缺少选项")
        draft.voteOptions[0].title = "出门"
        draft.voteOptions[1].title = "在家"
        try draft.validate()
        let photo = SocialPhoto(url: "https://i0.hdslb.com/photo.jpg", width: 125, height: 90, size: 58, type: "jpeg")
        let body = try draft.payload(user: 42, original: nil, pictures: [photo.picture], card: 78)
        let post = (try JSONSerialization.jsonObject(with: body) as? Object)?.object("dyn_req") ?? [:]
        try check(post.int("scene") == 2 && post.items("pics").first?.int("img_height") == 90, "图文动态")
        try check(
            post.object("topic").int("id") == 678 && post.object("option").int("private_pub") == 1
                && post.object("option")["timer_pub_time"] == nil, "仅自己可见的动态")
        var scheduled = draft
        scheduled.isPrivate = false
        scheduled.scheduled = true
        try scheduled.validate()
        let scheduledBody = try scheduled.payload(user: 42, original: nil, pictures: [], card: 78)
        let scheduledPost =
            (try JSONSerialization.jsonObject(with: scheduledBody) as? Object)?.object("dyn_req") ?? [:]
        try check(
            scheduledPost.object("option").int("timer_pub_time") > 0
                && scheduledPost.object("option")["private_pub"] == nil, "公开定时动态")
        let parts = post.object("content").items("contents")
        try check(
            parts.contains { $0.int("type") == 2 && $0.text("biz_id") == "789" }
                && parts.contains { $0.int("type") == 4 && $0.int("biz_id") == 78 }, "投票与提及")
        draft.attach = 2
        let reserve = try draft.payload(user: 42, original: nil, pictures: [], card: 48)
        let reserveCard = (try JSONSerialization.jsonObject(with: reserve) as? Object)?.object("dyn_req").object(
            "attach_card"
        ).object("common_card")
        try check(reserveCard?.int("biz_id") == 48 && reserveCard?.int("type") == 14, "直播预约")
        try check(
            FollowEdit.assign(67, [88, 12]).payload.1["tagids"] == "12,88"
                && FollowEdit.assign(67, []).payload.1["tagids"] == "0", "关注分组")
        try check(FollowEdit.order([5, 2, 8]).payload.1["tagids"] == "5,2,8", "关注排序")
        let (_, fields) = try ChatPayload.image(photo).fields(to: 123, user: 42)
        try check(fields["msg[msg_type]"] == "2" && fields["msg[receiver_id]"] == "123", "图片私信")
        let key = "11234567890123456789"
        let line: Object = ["msg_seqno": "3", "msg_key": key, "msg_type": 2, "content": fields["msg[content]"] ?? ""]
        let (_, withdraw) = try ChatPayload.withdraw(key).fields(to: 123, user: 42)
        try check(withdraw["msg[msg_type]"] == "5" && withdraw["msg[content]"] == key, "撤回消息编号")
        let lines = ChatLine.merge(
            [ChatLine(line)], [["msg_seqno": "4", "msg_key": "44", "msg_type": 5, "content": key], line])
        try check(lines.count == 2 && lines.first?.picture == photo.url && lines.first?.withdrawn == true, "历史去重及撤回")
        try check(
            ChatCommand.mute(true).fields(to: 123, user: 42).1["dnd_uid"] == "123"
                && ChatCommand.push(false).fields(to: 123, user: 42).1["setting"] == "1", "会话设置")
        try check(socialFiltered("B站", words: "\n \n b站\n") && !socialFiltered("正常消息", words: " \n"), "本机屏蔽词")
        let metadata = SocialPostMetadata(
            modules: [
                "module_dispute": ["title": "警告"], "module_interaction": ["items": [["desc": ["text": "已点赞"]]]],
            ],
            original: [
                "module_dynamic": [
                    "major": ["archive": ["title": "Video News"]], "additional": ["type": "ADDITIONAL_TYPE_GOODS"],
                ]
            ])
        try check(
            metadata.hidden(words: "", hideGoods: true) && metadata.hidden(words: "test\nnews", hideGoods: false)
                && !metadata.hidden(words: "天气", hideGoods: false), "转发带货及标题过滤")
        try check(metadata.dispute == "警告" && metadata.interactions.map(\.text) == ["已点赞"], "争议与互动")
        try check(
            SocialLink("bilibili://video/170001?comment_root_id=1") == .video("BV17x411w7KC")
                && SocialLink("bilibili://opus/123") == .post("123"), "客户端跳转")
        try check(
            SocialLink("https://www.bilibili.com/opus/4578") == .post("4578")
                && SocialLink("https://www.bilibili.com/read/cv123") == .article(123), "站内消息链接")
    }
}

extension SocialCheck {
    static func community() throws {
        func expect(_ test: Bool, _ label: String) throws { if !test { throw ClientError(label) } }
        let fragments: [Object] = [
            ["type": "RICH_TEXT_NODE_TYPE_TEXT", "orig_text": "今天 "],
            ["type": "RICH_TEXT_NODE_TYPE_AT", "orig_text": "@相同", "rid": "7"],
            ["type": "RICH_TEXT_NODE_TYPE_EMOJI", "orig_text": "[微笑]"],
            ["type": "RICH_TEXT_NODE_TYPE_AT", "orig_text": "@相同", "rid": "8"],
            ["type": "RICH_TEXT_NODE_TYPE_VOTE", "orig_text": "明天去哪", "rid": "9"],
        ]
        let original: Object = [
            "type": "DYNAMIC_TYPE_FORWARD", "orig": ["id_str": "56789"],
            "modules": [
                "module_author": ["icon_badge": ["text": "仅自己可见"]],
                "module_dynamic": [
                    "desc": ["rich_text_nodes": fragments], "additional": ["vote": ["vote_id": 9]],
                    "topic": ["id": 33, "name": "同名"],
                ],
            ],
        ]
        var draft = try SocialDraft.restore(original)
        let snapshot = try draft.revisionSnapshot()
        try expect(draft.sourceID == "56789" && draft.isPrivate && draft.topic?.id == "33", "复杂动态恢复")
        try expect(
            draft.fragments.map(\.kind) == [1, 2, 9, 2, 4]
                && draft.fragments.map(\.target) == ["", "7", "", "8", "9"], "有序保留同名提及及投票")
        draft.fragments[0].text = "明天 "
        try expect(try draft.revisionSnapshot() != snapshot, "编辑后内容校验")
        let body = try draft.payload(user: 42, original: nil, pictures: [], card: nil)
        let root = try JSONSerialization.jsonObject(with: body) as? Object ?? [:]
        let row = root.object("dyn_req")
        try expect(row.int("scene") == 4 && root.object("web_repost_src").text("dyn_id_str") == "56789", "修改转发动态")
        try expect(
            row.object("content").items("contents").map { $0.text("biz_id") } == ["", "7", "", "8", "9"],
            "编辑保留提及和投票编号")
        var full = SocialDraft()
        full.text = "首段…"
        let paragraphs: [Object] = [
            ["text": ["nodes": [["word": ["words": "首段"]]]]], ["text": ["nodes": [["word": ["words": "完整正文"]]]]],
        ]
        try full.mergeOpus(
            ["item": ["id_str": "3456", "modules": [["module_content": ["paragraphs": paragraphs]]]]], id: "3456")
        try expect(full.text == "首段\n完整正文", "从完整图文恢复被截断的正文")
        let names: Object = [
            "item": [
                "id_str": "3456",
                "modules": [["module_content": ["paragraphs": [["text": ["nodes": [["rich": fragments[1]]]]]]]]],
            ]
        ]
        var same = SocialDraft()
        same.text = "@相同"
        try same.mergeOpus(names, id: "3456")
        try expect(same.fragments.first?.target == "7", "纯文本摘要恢复提及标识")
        same.fragments = [try SocialFragment(node: fragments[3])]
        try same.mergeOpus(names, id: "3456")
        var conflict = false
        do { try same.validate() } catch { conflict = true }
        try expect(conflict && same.fragments[0].candidates == ["8", "7"], "同名不同 UID 须确认")
        same.fragments[0].target = "8"
        try same.validate()
        try expect(same.segments(card: nil).first?.text("biz_id") == "8", "明确选择提及对象")
        var refused = false
        do { try full.mergeOpus(["fallback": ["id": "123"]], id: "3456") } catch { refused = true }
        try expect(refused, "拒绝专栏摘要覆盖正文")
        let reserve = try SocialDraft.restore([
            "type": "DYNAMIC_TYPE_DRAW",
            "modules": [
                "module_dynamic": [
                    "additional": ["reserve": ["rid": 779, "title": "直播"]],
                    "major": [
                        "opus": [
                            "pics": [
                                ["url": "https://i0.hdslb.com/photo.jpg", "width": 300, "height": 190, "size": 214]
                            ]
                        ]
                    ],
                ]
            ],
        ])
        try expect(
            reserve.publishedImages.first?.int("img_size") == 214
                && reserve.originalCard?.object("common_card").int("biz_id") == 779, "保留原图与预约")
        let album = SocialMessageCard(7, info: ["source": 2, "id": "149", "title": "相簿"])
        try expect(album?.actions.first?.albumID == "149", "私信相簿编号")
        let notice = SocialMessageCard(
            10,
            info: [
                "title": "测试", "text": "提醒", "modules": [["title": "项目", "detail": "内容"]],
                "jump_uri": "bilibili://video/170001", "jump_uri_2": "bilibili://opus/1234",
            ])
        try expect(
            notice?.actions.count == 2 && notice?.actions.last?.link == .post("1234")
                && notice?.fields.first?.1 == "内容", "通知卡片详情与多个跳转")
        let video = SocialMessageCard(
            11, info: ["title": "视频", "bvid": "BV17x411w7KC", "attach_msg": ["content": "附言"]])
        try expect(
            video?.actions.first?.link == .video("BV17x411w7KC") && video?.detail.contains("附言") == true, "私信视频卡")
        let reading = SocialMessageCard(
            12,
            info: [
                "rid": 57, "title": "专栏",
                "image_urls": ["https://i0.hdslb.com/test.jpg", "https://example.org/tracker"],
            ])
        try expect(reading?.actions.first?.link == .article(57) && reading?.images.count == 1, "专栏与外站图片隔离")
        try expect(
            SocialMessageCard(13, info: ["pic_url": "https://i0.hdslb.com/test.jpg"])?.images.count == 1, "图片卡")
        try expect(
            SocialMessageCard(14, info: ["source": "直播", "sourceID": 456])?.actions.first?.link == .video("live:456"),
            "直播分享")
        try expect(
            SocialMessageCard(
                16, info: ["main_title": "摘要", "sub_cards": [["field1": "前往直播", "jump_url": "bilibili://live/33"]]])?
                .actions.first?.link == .video("live:33"), "聚合消息卡")
        try expect(SocialMessageCard(18, info: ["content": "[{\"text\":\"提示\"}]"])?.detail == "提示", "系统提示解析")
        var shared = Video(id: "BV17x411w7KC", title: "示例视频", cover: "https://i0.hdslb.com/test.jpg", author: "测试账号")
        shared.aid = 170001
        let (_, fields) = try ChatPayload.share(shared).fields(to: 234, user: 42)
        let card = SocialMessageCard.decode(fields["msg[content]"] ?? "")
        try expect(
            fields["msg[msg_type]"] == "7" && card?.text("id") == "170001" && card?.int("source") == 5, "多选分享视频卡片")
        let person = CommunityRow(id: "92", title: "Example", detail: "测试", mid: 92)
        try expect(
            person.matchesContact("92") && person.matchesContact("example") && !person.matchesContact("Other"),
            "通讯录检索")
        try expect(
            SocialInbox.dustbin.query(cursor: "777")["session_type"] == "5"
                && SocialInbox.groups.query(cursor: "")["session_type"] == "3"
                && SocialInbox.others.query(cursor: "")["session_type"] == "2", "服务端会话分类")
        try expect(
            ChatCommand.pin(true).fields(to: 2, user: 1).1["op_type"] == "0"
                && ChatCommand.pin(false).fields(to: 2, user: 1).1["op_type"] == "1", "服务器会话置顶枚举")
        let messageReport = try SocialReport(mid: 222, message: "17592099457001922034", reason: 4).fields(user: 1)
        try expect(
            messageReport["module"] == "604"
                && SocialMessageCard.decode(messageReport["comment"] ?? "")?.text("msg_key")
                    == "17592099457001922034",
            "私信举报保留无符号键")
        let profile = try SocialReport(mid: 222, message: nil, profile: [3, 1], reason: 0).fields(user: 1)
        try expect(profile["reason"] == "1,3" && profile["reason_v2"] == "1", "资料举报")
        let patch = SocialPreferenceEdit.fields(["set_like": 5]).request
        try expect(patch.1["msg_notify"] == nil && patch.1["set_like"] == "5", "只修改选中设置")
        try expect(SocialPreferenceEdit.word("屏蔽词", false).request.0.hasSuffix("del_block_word"), "账号屏蔽词")
    }
}

extension SocialCheck {
    static func sendPrivacy() throws {
        var draft = SocialDraft()
        draft.text = "普通文字 @同名 "
        try draft.mention(SocialTarget(id: "111", name: "同名"))
        try draft.mention(SocialTarget(id: "222", name: "同名"))
        let parts = draft.segments(card: nil)
        guard parts.filter({ $0.int("type") == 2 }).map({ $0.text("biz_id") }) == ["111", "222"],
            parts.first?.text("raw_text") == "普通文字 @同名 "
        else { throw ClientError("新增同名提及不能覆盖原 UID") }
        let video = Video(id: "BV17x411w7KC", title: "公开标题")
        let recipient = CommunityRow(id: "52", title: "同名", detail: "", mid: 52)
        var contacts = [recipient, CommunityRow(id: "53", title: "同名", detail: "", mid: 53)]
        let plan = try VideoSharePlan(
            owner: 200, recipients: contacts, card: video, note: "  仅供测试  ", link: video.link)
        contacts.removeFirst()
        guard plan.recipients.map(\.mid) == [52, 53],
            plan.message == "https://www.bilibili.com/video/BV17x411w7KC/\n仅供测试"
        else { throw ClientError("确认内容应固定") }
        try plan.check(200)
        var switched = false
        do { try plan.check(201) } catch { switched = true }
        guard switched else { throw ClientError("切换账号后终止分享") }
        var duplicate = false
        do {
            _ = try VideoSharePlan(owner: 200, recipients: [recipient, recipient], card: video, note: "", link: nil)
        } catch { duplicate = true }
        guard duplicate else { throw ClientError("阻止重复发送给同一 UID") }

        let data = NSMutableData()
        let jpeg = UTType.jpeg.identifier as CFString
        let location: [CFString: Any] = [
            kCGImagePropertyGPSLatitude: 0.5, kCGImagePropertyGPSLatitudeRef: "N", kCGImagePropertyGPSLongitude: 0.5,
            kCGImagePropertyGPSLongitudeRef: "E",
        ]
        guard
            let bitmap = CGContext(
                data: nil, width: 6, height: 5, bitsPerComponent: 8, bytesPerRow: 24,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
            let image = bitmap.makeImage(), let writer = CGImageDestinationCreateWithData(data, jpeg, 1, nil)
        else { throw ClientError("构造测试图片") }
        CGImageDestinationAddImage(
            writer, image, [kCGImagePropertyGPSDictionary: location, kCGImagePropertyOrientation: 6] as CFDictionary)
        guard CGImageDestinationFinalize(writer), let before = CGImageSourceCreateWithData(data, nil),
            let initial = CGImageSourceCopyPropertiesAtIndex(before, 0, nil) as? [String: Any],
            initial[kCGImagePropertyGPSDictionary as String] != nil
        else { throw ClientError("测试图片缺少 GPS") }
        let clean = try SocialPhoto.uploadBytes(data as Data, type: .jpeg)
        guard let after = CGImageSourceCreateWithData(clean as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(after, 0, nil) as? [String: Any],
            properties[kCGImagePropertyGPSDictionary as String] == nil,
            properties[kCGImagePropertyOrientation as String] as? Int == 6,
            properties[kCGImagePropertyPixelWidth as String] as? Int == 6
        else { throw ClientError("移除 GPS 并保留原图朝向及尺寸") }
    }
}

extension SocialCheck {
    static func nativeMigration() throws {
        func expect(_ flag: Bool, _ message: String) throws { if !flag { throw ClientError(message) } }
        let card: Object = [
            "common_card": [
                "type": 14, "biz_id": 111, "reserve_source": 4, "reserve_lottery": 1, "extra": ["scope": "preserve"],
            ]
        ]
        let source: Object = [
            "type": "DYNAMIC_TYPE_WORD",
            "modules": [
                "module_dynamic": [
                    "desc": ["text": "标题 …"], "additional": ["common": ["title": "原卡片"], "attach_card": card],
                ]
            ],
        ]
        let link: Object = ["link_card": ["card": ["attach_card": card]]]
        let paragraphs: [Object] = [["text": ["nodes": [["word": ["words": "标题 完整正文"]]]]], link]
        let opus: Object = [
            "item": [
                "id_str": "902",
                "modules": [["module_content": ["paragraphs": paragraphs]], ["module_title": ["text": "完整标题"]]],
            ]
        ]
        var draft = try SocialDraft.restore(source, opusData: opus)
        try draft.mergeOpus(opus, id: "902")
        try expect(draft.text == "标题 完整正文" && draft.title == "完整标题", "从 Opus 载入完整标题和正文")
        let sent = try draft.payload(user: 1, original: nil, pictures: [], card: nil)
        let body = try JSONSerialization.jsonObject(with: sent) as? Object ?? [:]
        try expect(
            NSDictionary(dictionary: body.object("dyn_req").object("attach_card")).isEqual(to: card), "复杂动态的卡片应逐字段保留")
        var prevented = false
        do { try draft.preserveLinkCard(["card": ["common": ["biz_id": 222]]]) } catch { prevented = true }
        try expect(prevented, "拒绝无关卡片在调整正文时被忽略")
        var repeated = SocialDraft()
        repeated.fragments = [
            try SocialFragment(node: ["type": "RICH_TEXT_NODE_TYPE_AT", "orig_text": "@测试", "rid": "120"]),
            try SocialFragment(node: ["type": "RICH_TEXT_NODE_TYPE_TEXT", "orig_text": "，"]),
            try SocialFragment(node: ["type": "RICH_TEXT_NODE_TYPE_AT", "orig_text": "@测试", "rid": "121"]),
        ]
        try repeated.mergeBody([
            try SocialFragment(node: ["type": "RICH_TEXT_NODE_TYPE_TEXT", "orig_text": "@测试，@测试，正文"])
        ])
        try expect(
            repeated.fragments.filter { $0.kind == 2 }.map(\.target) == ["120", "121"]
                && repeated.fragments.last?.text == "，正文", "普通文字段中的同名提及按位置回填")
        var baseline = SocialNoticeBaseline()
        try expect(baseline.changes([.fans: 5, .following: 4]).isEmpty, "首次通知采样不重播旧消息")
        try expect(baseline.changes([.fans: 5, .following: 2]).isEmpty, "不重复通知")
        try expect(baseline.changes([.fans: 6, .following: 3]) == [.following, .fans], "分类型增加")
        try expect(
            SocialNoticeKind.kinds(0).isEmpty && SocialNoticeKind.key(5) != SocialNoticeKind.key(6), "分账号默认关闭通知")
        let group = ChatCommand.groupMute(true).fields(to: 6, user: 5).1
        try expect(group["dnd_group_id"] == "6" && group["dnd_uid"] == nil, "应援团免打扰不可影响同 UID 私信")
        let type10 = SocialMessageCard(
            10,
            info: [
                "title": "预约", "biz_content": ["biz_type": 1, "biz_id1": "170001"],
                "cosmo": ["business": 22, "card_send_mid": 888],
            ], sender: 99)
        try expect(type10?.actions.first?.link == .video("BV17x411w7KC"), "预约卡片跳转视频")
        guard let sub = type10?.subscription else { throw ClientError("消息订阅缺失") }
        let current = try SocialSubscriptionState(["cosmo_state": 1, "op_type": 3])
        let raw = try JSONSerialization.jsonObject(with: sub.payload(current)) as? Object ?? [:]
        try expect(
            raw.int("card_send_mid") == 99 && raw.int("business") == 22 && raw.int("cosmo_state") == 1, "订阅绑定原发送者")
        let tip = SocialMessageCard(
            53,
            info: [
                "paragraph": [
                    "text": [
                        "nodes": [
                            ["word": ["words": "订阅"]],
                            ["link": ["link": "bilibili://space/65", "show_text": ["words": "空间"]]],
                        ]
                    ]
                ]
            ])
        try expect(tip?.detail == "订阅空间" && tip?.actions.first?.link == .author(65), "订阅提示富文本")
        let history = ChatLine.merge(
            [],
            [
                ["msg_key": "8", "msg_seqno": 4, "msg_type": 8, "content": ["msg_key": "6"]],
                ["msg_key": "6", "msg_seqno": 3, "msg_type": 1, "content": ["content": "撤回前"]],
            ])
        let merged = ChatLine.merge(
            history, [["msg_key": "7", "msg_seqno": 1, "msg_type": 15, "content": ["content": "分享"]]])
        try expect(merged.map(\.key) == ["7", "6", "8"] && merged[1].withdrawn, "旧页插入保留系统撤回")
        let denied = SocialMessageCard(3, info: ["url": "https://example.org/track.wav"])
        let audio = SocialMessageCard(3, info: ["url": "https://i0.hdslb.com/test.wav"])
        try expect(denied?.audioURL == nil && audio?.audioURL != nil, "语音只接受站内附件")
        try expect(SocialMessageCard(19, info: ["answer": "普通文字"])?.detail == "普通文字", "智能助手纯文本")
        try expect(SocialMessageCard(301, info: ["content": "加入"])?.detail == "加入", "应援团事件")
        try expect(SocialMessageCard(16, info: ["reply_content": "自动回复"])?.detail == "自动回复", "自动回复文本")
        let query = SocialMatcher(SocialProjectionKey(version: 1, words: "广告\n  测试  ", search: "甲", unread: true))
        try expect(
            CommunityRow(id: "1", title: "甲", detail: "正文", unread: 1).passes(query)
                && !CommunityRow(id: "2", title: "甲", detail: "测试", unread: 1).passes(query), "通知过滤优先级")
    }

    static func socialPerformance() async throws {
        let rows = (0..<3000).map { i in
            CommunityRow(id: String(i), title: "资料 \(i)", detail: i % 3 == 0 ? "屏蔽词" : "正常消息", unread: i % 2)
        }
        let clock = ContinuousClock()
        let start = clock.now
        let projected = try await SocialProjection<CommunityRow>.project(
            rows, SocialProjectionKey(version: 1, words: "屏蔽词", unread: true))
        guard projected.count == 1000 else { throw ClientError("异步筛选结果不符") }
        print("inbox_3000_filter", start.duration(to: clock.now))
        let data: [Object] = (1...2000).map { i in
            ["msg_key": String(i), "msg_seqno": i, "msg_type": 1, "content": ["content": "普通消息"]]
        }
        let prior = try await SocialDecode.messages([], Array(data.dropFirst(30)))
        let begin = clock.now
        let merged = try await SocialDecode.messages(prior, Array(data.prefix(30)))
        guard merged.count == 2000, merged.first?.order == 1, merged.last?.order == 2000 else {
            throw ClientError("会话滚动消息合并")
        }
        print("history_2000_prepend30", begin.duration(to: clock.now))
    }
}

extension SocialCheck {
    static func editing() throws {
        func check(_ ok: Bool, _ reason: String) throws { if !ok { throw ClientError(reason) } }
        func refuses(_ operation: () throws -> Void) -> Bool {
            do {
                try operation()
                return false
            } catch { return true }
        }
        let vote: Object = ["type": "RICH_TEXT_NODE_TYPE_VOTE", "orig_text": "春游", "rid": 0]
        let source: Object = [
            "id_str": "321", "type": "DYNAMIC_TYPE_WORD",
            "modules": [
                "module_author": ["mid": 80],
                "module_dynamic": [
                    "desc": ["rich_text_nodes": [vote]],
                    "additional": ["vote": ["title": "春游"]],
                ],
            ],
        ]
        let post = try SocialEdit.author(source, id: "321", owner: 80)
        let eva: Object = ["link_card": ["card": ["eva3_vote": ["info": ["title": "春游", "vote_id": "749"]]]]]
        let recovered = try SocialEdit.recover(source, full: [eva])
        var draft = try SocialDraft.restore(recovered)
        try draft.preserveLinkCard(eva.object("link_card"))
        try check(draft.fragments.count == 1 && draft.fragments.first?.target == "749", "从完整投票卡找回缺失的编号，不创建第二份投票")
        var alt = source
        alt["modules"] =
            ["module_author": ["mid": 80], "module_dynamic": ["additional": ["vote": ["vote_id": 33]]]] as Object
        let classic = try SocialDraft.restore(SocialEdit.recover(source, full: [], alternate: alt))
        try check(classic.fragments.first?.target == "33", "普通详情补齐投票编号")
        try check(refuses { _ = try SocialEdit.recover(source, full: [eva], alternate: alt) }, "投票编号冲突时禁止覆盖")
        alt["id_str"] = "998"
        try check(refuses { _ = try SocialEdit.recover(source, full: [], alternate: alt) }, "不同动态不能用于恢复")
        let heading: Object = ["heading": ["nodes": [["word": ["words": "标题", "style": ["bold": true]] as Object]]]]
        let image: Object = [
            "pic": [
                "pics": [
                    ["url": "https://fixture.invalid/test.jpg?private=token", "width": 120, "height": 90] as Object
                ]
            ]
        ]
        let body: Object = ["text": ["nodes": [["word": ["words": "正文"]], ["rich": vote]] as [Object]]]
        let rows = [heading, image, body, eva]
        let article: Object = ["item": ["id_str": post.id, "modules": [["module_content": ["paragraphs": rows]]]]]
        try check(SocialLayoutDraft.requiresLayout(rows), "混合排版应走本地修订")
        try check(refuses { try draft.mergeOpus(article, id: post.id) }, "禁止扁平化覆盖混排")
        var local = try SocialLayoutDraft(source: source, post: post, expanded: article, paragraphs: rows, reason: "")
        try check(local.fields == ["标题", "正文", ""], "修改范围仅限标题、正文和追加段落")
        let clean = local
        local.update("新的正文", index: 1)
        local.update("副标题", index: 0)
        try check(
            local.row(0).object("heading").items("nodes").first?.object("word").object("style").int("bold") == 1,
            "保留文字样式")
        try check(
            NSDictionary(dictionary: local.row(1)).isEqual(to: image)
                && NSDictionary(dictionary: local.row(3)).isEqual(to: eva), "图片卡片顺序及未知字段无损")
        let serialized = try local.save()
        try check(local.changes.map(\.new) == ["副标题", "新的正文"], "按段落顺序提供站内原文修改对照")
        try check(clean.route == .dynamic("321"), "普通动态编辑定位错误")
        var changedRows = rows
        changedRows[0] = local.row(0)
        changedRows[2] = local.row(2)
        let fresh = try SocialLayoutDraft(
            source: source, post: post, expanded: article, paragraphs: changedRows, reason: "")
        try check(try local.readback(fresh).contains("文字和修改稿一致"), "回读应核对修改稿文字")
        try check(try local.readback(clean).contains("暂未读到"), "原文未变时不能声称修改成功")
        let opusSource: Object = [
            "type": "DYNAMIC_TYPE_ARTICLE", "id_str": post.id,
            "modules": ["module_author": ["mid": 80],
                        "module_dynamic": ["major": ["opus": ["title": "图文"]]]] as Object,
        ]
        let opusPost = try SocialEdit.author(opusSource, id: post.id, owner: 80)
        let cv = try DynamicOriginalRoute.columnID(
            post: opusPost, source: opusSource, expanded: ["fallback": ["type": 2, "id": 438]])
        let columnRoute = DynamicOriginalRoute(post: opusPost, source: opusSource, columnID: cv)
        try check(columnRoute?.url.absoluteString == "https://member.bilibili.com/platform/upload/text/new-edit?aid=438",
            "专栏编号应取自专栏详情")
        for unsupported in [["id": 438], ["type": 1, "id": 438]] {
            try check(refuses {
                _ = try DynamicOriginalRoute.columnID(
                    post: opusPost, source: opusSource, expanded: ["fallback": unsupported])
            }, "非专栏编号不能进入创作中心")
        }
        try check(!String(decoding: serialized, as: UTF8.self).contains("private=token"), "不保存媒体鉴权信息")
        var reopened = clean
        try reopened.restore(serialized)
        try check(reopened.edits == local.edits && reopened.plainCopy().isPrivate, "载入修改稿，新建副本默认私密")
        var different = try SocialLayoutDraft(
            source: source, post: post, expanded: article, paragraphs: [image, heading, body, eva], reason: "")
        try check(refuses { try different.restore(serialized) }, "拒绝向变动过的原文载入旧稿")
        let forged = try JSONEncoder().encode(
            SocialLayoutDraft.Patch(signature: local.signature, title: nil, changes: [-1: "x"]))
        try check(refuses { try reopened.restore(forged) }, "拒绝越界修改")

        let column = try CatalogArticle(
            [
                "author": ["mid": 80], "title": "带表格的旧专栏",
                "content": "<p>专栏<strong>粗体</strong></p><table><tr><td>数据</td></tr></table>",
            ] as Object)
        var articleDraft = try SocialLayoutDraft(
            source: source, post: post, expanded: nil, paragraphs: [], reason: "", column: column)
        guard let word = articleDraft.fields.firstIndex(of: "粗体"), let cell = articleDraft.fields.firstIndex(of: "数据")
        else {
            throw ClientError("专栏正文及表格必须可编辑")
        }
        articleDraft.update("修改后", index: word)
        articleDraft.update("二", index: cell)
        guard case .styled(let line) = articleDraft.articlePart(0), case .table(let table) = articleDraft.articlePart(1)
        else {
            throw ClientError("旧专栏编辑需保持表格和字重")
        }
        try check(
            line.runs.contains { $0.bold && $0.value == "修改后" } && table.first?.first == "二", "编辑旧专栏时保留粗体与表格"
        )
        let badAuthor = try CatalogArticle(["author": ["mid": 9999], "content": "<p>第三方专栏</p>"] as Object)
        try check(
            refuses {
                _ = try SocialLayoutDraft(
                    source: source, post: post, expanded: nil, paragraphs: [], reason: "", column: badAuthor)
            }, "禁止导入不同作者的专栏")
        let special: Object = [
            "type": "DYNAMIC_TYPE_COMMON_SQUARE",
            "modules": [
                "module_dynamic": [
                    "desc": ["text": "报名"],
                    "major": [
                        "common": [
                            "title": "活动", "attach_card": ["common_card": ["type": 14, "biz_id": "45"] as Object],
                        ] as Object
                    ],
                ] as Object
            ],
        ]
        let event = try SocialDraft.restore(special)
        try check(event.originalCard?.object("common_card").int("biz_id") == 45, "活动保留原始卡片")
        let partial: Object = ["attach_card": ["common_card": ["type": 14, "biz_id": 0]]]
        let completeCard: Object = ["common_card": ["type": 14, "biz_id": "45", "reserve_source": 6] as Object]
        let link: Object = ["card": ["eva3_video": ["info": ["attach_card": completeCard]]]]
        let paragraph: Object = ["link_card": link]
        let opusCard: Object = ["item": ["modules": [["module_content": ["paragraphs": [paragraph]]]]]]
        var recoveredCard = try SocialDraft.restore(partial, opusData: opusCard)
        try recoveredCard.preserveLinkCard(link)
        recoveredCard.text = "标题下的新文字"
        let saved = try recoveredCard.payload(user: 80, original: nil, pictures: [], card: nil)
        let submitted = try JSONSerialization.jsonObject(with: saved) as? Object
        try check(NSDictionary(dictionary: completeCard).isEqual(to: submitted?.object("dyn_req").object("attach_card") ?? [:]),
            "原始附卡的附加属性不能丢失")
        let conflict: Object = ["attach_card": ["common_card": ["type": 14, "biz_id": 77]]]
        try check(refuses { _ = try SocialDraft.restore(conflict, opusData: opusCard) }, "附卡编号冲突时不能覆盖")
        let otherHalf: Object = ["attach_card": ["common_card": ["type": 0, "biz_id": 45]]]
        try check(refuses { _ = try SocialCardsForEdit.attachment(data: partial, opus: nil, alternate: otherHalf) },
            "不能从两个不完整的附卡猜测出回写数据")
        let incomplete: Object = [
            "type": "DYNAMIC_TYPE_COMMON_SQUARE",
            "modules": [
                "module_dynamic": ["major": ["common": ["title": "活动"]]]
            ],
        ]
        try check(refuses { _ = try SocialDraft.restore(incomplete) }, "活动缺少卡片不可覆盖")
        let rich: Object = ["type": "RICH_TEXT_NODE_TYPE_AT", "orig_text": "@测试"]
        var plain = rich
        plain["rid"] = 55
        func details(_ node: Object) -> Object {
            [
                "id_str": "321", "type": "DYNAMIC_TYPE_WORD",
                "modules": [
                    "module_author": ["mid": 80], "module_dynamic": ["desc": ["rich_text_nodes": [node]]],
                ] as Object,
            ]
        }
        let named = try SocialDraft.restore(SocialEdit.recover(details(rich), full: [], alternate: details(plain)))
        try check(named.fragments.first?.target == "55", "提及缺失 UID 用同一条普通详情的同位置节点补全")
        var changed = plain
        changed["orig_text"] = "@另一个人"
        let untouched = try SocialDraft.restore(
            SocialEdit.recover(details(rich), full: [], alternate: details(changed)))
        try check(refuses { try untouched.validate() }, "不能按另一段文字的 UID 回填")

        var missing = details(plain)
        missing["type"] = "DYNAMIC_TYPE_DRAW"
        try check(refuses { _ = try SocialDraft.restore(missing) }, "没有原图不得把图文降为纯文本")
        var complete = missing
        let picture: Object = ["src": "https://fixture.invalid/source.jpg", "width": 10, "height": 20]
        complete["modules"] =
            [
                "module_author": ["mid": 80],
                "module_dynamic": [
                    "desc": ["rich_text_nodes": [plain]], "major": ["draw": ["items": [picture]]],
                ],
            ] as Object
        let restored = try SocialDraft.restore(SocialEdit.recover(missing, full: [], alternate: complete))
        try check(restored.publishedImages.first?.text("img_src") == picture.text("src"), "从相同图文详情补齐原图")
        var images = SocialDraft()
        images.publishedImages = Array(repeating: ["img_src": "https://fixture.invalid/p.jpg"], count: 18)
        try images.validate()
        images.publishedImages.append([:])
        try check(refuses { try images.validate() }, "对齐原版动态图片上限")
    }
}
