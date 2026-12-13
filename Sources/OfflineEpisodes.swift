import Foundation

enum OfflineEpisode {
    static func check(_ season: Object, episode: Int, item: CachedItem) throws {
        let rights = season.object("rights")
        guard episode > 0, rights.int("allow_download") == 1, rights.int("can_watch") == 1,
            rights.int("only_vip_download") == 0,
            let row = season.items("episodes").first(where: { $0.int("id") == episode }),
            row.int("cid") == item.video.cid, row.text("bvid") == item.video.id,
            row.int("is_preview") == 0, row.int("is_drm") == 0,
            row.object("rights").int("allow_download") == 1,
            row.object("rights").int("area_limit") == 0
        else { throw ClientError("站点未明确允许当前账号缓存该分集") }
    }

    static func checkStream(_ stream: Object) throws {
        guard stream.text("is_drm") == "0", stream.int("is_preview") == 0,
            stream.text("drm_tech_type").isEmpty || stream.text("drm_tech_type") == "0",
            stream["allow_download"] == nil || stream.int("allow_download") == 1,
            stream.items("durl").count <= 1
        else { throw ClientError("该分集未提供可缓存的普通完整音视频") }
        let tracks = stream.object("dash").items("video") + BiliService.audioRows(stream.object("dash"))
        guard
            tracks.allSatisfy({ $0.int("drm_type") == 0 && $0.int("dash_drm_type") == 0 && $0.text("pssh").isEmpty })
        else { throw ClientError("该分集含受保护的音视频轨道") }
    }
}

extension BiliService {
    func offlineSources(_ item: CachedItem) async throws -> [Source] {
        guard let episode = item.episode else {
            return try await sources(
                item.video.id, cid: item.video.cid, preferHEVC: item.hevc == true,
                language: item.language?.isEmpty == false ? item.language : nil)
        }
        guard try await account() != nil else { throw ClientError("缓存番剧前请先登录") }
        try Task.checkCancellation()
        let root = try await request("/pgc/view/web/season", ["ep_id": String(episode)])
        let season = root.object("result").isEmpty ? root.object("data") : root.object("result")
        try OfflineEpisode.check(season, episode: episode, item: item)
        let play = try await request(
            "/pgc/player/web/v2/playurl",
            [
                "ep_id": String(episode), "cid": String(item.video.cid), "qn": String(item.qualityID ?? 0),
                "fnval": "4048", "fourk": "1", "fnver": "0",
            ])
        let data = play.object("result").isEmpty ? play.object("data") : play.object("result")
        let stream = data.object("video_info")
        try OfflineEpisode.checkStream(stream)
        return try parseStreams(stream, preferHEVC: item.hevc == true)
    }
}
