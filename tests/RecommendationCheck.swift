import Foundation

@main struct RecommendationCheck {
    static func check(_ expected: Bool, _ name: String) throws {
        guard expected else { throw ClientError(name) }
    }
    static func main() async throws {
        let suite = "PiliPlus.Test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        func candidate(_ id: Int, _ title: String, _ duration: Int = 60, _ views: Int = 100, _ likes: Int = 2)
            -> Video
        {
            Video.recommendation([
                "bvid": "BV\(id)", "title": title, "duration": duration, "stat": ["view": views, "like": likes],
            ])!
        }
        let web = Video.recommendation(["bvid": "BV1", "title": "推荐", "is_followed": 1,
                                        "rcmd_reason": ["content": "点赞飙升"]])!
        try check(web.recommendationReason == "点赞飙升" && web.followedCreator == true, "同时保留关注和推荐理由")
        func app(_ reason: Any) -> Video {
            Video.appRecommendation(["bvid": "BV2", "title": "推荐", "goto": "av", "rcmd_reason": reason])!
        }
        for reason: Any in ["已关注", "新关注", ["content": "已关注"]] {
            let video = app(reason)
            try check(video.followedCreator == true && video.recommendationReason == nil, "关注标记只显示一次")
        }
        try check(app("  热门  ").recommendationReason == "热门" && app("竖屏").recommendationReason == nil
                  && app(NSNull()).recommendationReason == nil, "App 推荐理由")
        print("PASS web, desktop and app recommendation labels")
        let video = Video(["bvid": "BV3", "title": "热门", "owner": ["name": "小明", "is_followed": true],
                           "rcmd_reason": ["content": "点赞飙升"]])!
        let favorite = Video(["bv_id": "BV4", "title": "收藏", "upper": ["name": "小林", "is_follow": 1],
                              "rcmd_reason": "已关注"])!
        let history = HistoryKind.all.video(["history": ["bvid": "BV5"], "title": "历史", "author_name": "小丽",
                                              "author_mid": 18, "rcmd_reason": "热门"])!
        try check(video.showsUploader && video.followedCreator == true && video.recommendationReason == "点赞飙升"
                  && favorite.showsUploader && favorite.followedCreator == true && favorite.recommendationReason == nil
                  && history.mid == 18 && history.showsUploader && history.recommendationReason == "热门",
                  "普通视频和历史没有保留作者提示")
        try check(!Video(id: "ss8", title: "番剧", author: "更新至第 8 集").showsUploader
                  && !Video(id: "BV6", title: "未知作者").showsUploader, "把分集进度或空名称标记为作者")
        try check(video.localCopy.followedCreator == nil && video.localCopy.recommendationReason == "点赞飙升",
                  "共享资料库不应保留此前账号的关注状态")
        print("PASS non-home uploader metadata, recommendation and watch history labels")
        let old = candidate(1, "旧推荐")
        var blocked = candidate(2, "TeST")
        let fresh = candidate(3, "新推荐")
        var zone = candidate(4, "分区规则")
        zone.recommendationZone = "单机游戏"
        let defaultsRule = RecommendationRules(defaults)
        try check(!defaultsRule.active && defaultsRule.retain && !defaultsRule.related, "默认保留上次推荐")
        let long = (0...200).map { candidate($0, "第 \($0) 条") }
        try check(defaultsRule.previous(Array(long.prefix(200))) == Array(long.prefix(200))
                  && defaultsRule.previous(long) == Array(long.prefix(50)), "旧列表超过 200 条只保留前 50 条")
        _ = try SettingsArchive.legacy(["setting": ["enableSaveLastData": false, "savedRcmdTip": false],
                                        "video": Object()], into: defaults)
        try check(RecommendationRules(defaults).previous(long).isEmpty
                  && defaults.object(forKey: "savedRcmdTip") as? Bool == false, "原版保留开关和位置提示")
        let backup = try SettingsArchive.encode(from: defaults)
        defaults.set(true, forKey: "savedRcmdTip")
        try SettingsArchive.restore(backup, into: defaults)
        try check(!defaults.bool(forKey: "savedRcmdTip"), "原生备份还原提示开关")
        defaults.set("预告 | test，剧透", forKey: "recommendationTitles")
        defaults.set("游戏", forKey: "recommendationZones")
        defaults.set(60, forKey: "recommendationSeconds")
        defaults.set(100, forKey: "recommendationViews")
        defaults.set(2, forKey: "recommendationLikes")
        defaults.set(true, forKey: "recommendationRetain")
        let rule = RecommendationRules(defaults)
        let pages = [
            old, blocked, zone, candidate(5, "短", 59), candidate(6, "低播放", 60, 99),
            candidate(7, "低点赞", 60, 101), fresh,
        ]
        try check(rule.apply(pages) == [old, fresh], "关键词、分区、时长、播放量及点赞率边界")
        try check(rule.apply(pages, toRelated: true) == pages, "默认不影响相关视频")
        defaults.set(true, forKey: "recommendationRelated")
        try check(RecommendationRules(defaults).apply(pages, toRelated: true) == [old, fresh], "可选相关过滤")
        blocked.followedCreator = true
        try check(rule.permits(blocked), "关注豁免")
        defaults.set(false, forKey: "recommendationExempt")
        try check(!RecommendationRules(defaults).permits(blocked), "关闭关注豁免")
        let unknown = Video.recommendation(["bvid": "BV8", "title": "未知播放量"])!
        try check(rule.permits(unknown), "未知数据不视为零")
        let named = Video.recommendation([
            "bvid": "BV9", "title": "分区解析", "args": ["tname": "手机游戏"], "is_followed": 0,
        ])!
        try check(!rule.permits(named), "分区解析")
        defaults.set("^剧透|^te(st)+$", forKey: "recommendationTitles")
        defaults.set(true, forKey: "regex.recommendationTitles")
        let pattern = RecommendationRules(defaults)
        try check(
            !pattern.permits(blocked) && pattern.permits(candidate(11, "a test"))
                && !pattern.permits(candidate(12, "剧透片段")), "正则标题过滤与关注豁免")
        let first = try await rule.fetch(after: 0, keeping: rule.previous(pages.prefix(2).map { $0 })) { index in
            Page(videos: index == 1 ? [] : [fresh, fresh, old], next: String(index + 1))
        }
        try check(first.page == 2 && first.result.videos == [fresh, old], "跳过全空推荐，刷新保留去重")
        let empty = try await rule.fetch(after: 2, keeping: []) { index in Page(videos: [], next: String(index + 1)) }
        try check(empty.page == 5 && empty.result.next == "6", "全空不无限翻页")
        let data = try JSONEncoder().encode(unknown)
        let saved = try JSONDecoder().decode(Video.self, from: data)
        try check(saved.recommendationViews == nil, "旧版可选字段兼容")
        print("PASS recommendation filters, related switch, retention, pagination, missing data")

        var row: Object = [
            "bvid": "BV10", "title": "测试", "owner": ["mid": 321, "face": "//example.org/avatar.jpg", "name": "用户"],
            "pubdate": 1700000000, "duration": 75, "stat": ["view": 12000, "danmaku": 0],
            "season_id": 123, "is_ogv": false, "videos": 3,
        ]
        let item = RelatedVideo(row)
        try check(item?.video.mid == 321 && item?.avatar == "https://example.org/avatar.jpg"
                  && item?.video.recommendationViews == 12000 && item?.danmaku == 0
                  && item?.date.isEmpty == false && item?.badge == "合集", "推荐视频作者、播放、弹幕和标识")
        row["is_ogv"] = true
        row["videos"] = 1
        row["stat"] = ["danmaku": -1]
        try check(RelatedVideo(row)?.badge == nil && RelatedVideo(row)?.danmaku == nil &&
                  RelatedVideo(row)?.video.recommendationViews == nil, "不得把番剧误标为合集或把缺失统计当零")
        row["pgc_label"] = "番剧"
        try check(RelatedVideo(row)?.badge == "番剧", "官方标签")
        row["rights"] = ["is_cooperation": 1]
        try check(RelatedVideo(row)?.badge == "合作", "合作标识")
        row["charging_pay"] = ["level": 1]
        try check(RelatedVideo(row)?.badge == "充电专属", "充电标识优先")
        print("PASS related metadata, true zero vs missing counts, creator, publication date and service badges")
    }
}
