import SwiftUI

extension Video {
    static func appRecommendation(_ row: Object) -> Video? {
        guard row.text("goto") == "av", row["ad_info"] == nil || row["ad_info"] is NSNull,
              !row.text("card_goto").hasPrefix("ad"), row["can_play"] == nil || row.int("can_play") == 1,
              var video = Video.space(row) else { return nil }
        let player = row.object("player_args")
        if player.int("duration") > 0 { video.duration = player.int("duration") }
        else if video.duration == 0 { video.duration = spaceDuration(row.text("cover_right_text")) }
        if player.int("cid") > 0 { video.cid = player.int("cid") }
        if player.int("aid") > 0 { video.aid = player.int("aid") }
        let args = row.object("args")
        video.author = args.text("up_name")
        if args.int("up_id") > 0 { video.mid = args.int("up_id") }
        video.recommendationZone = args.text("tname")
        video.followedCreator = ["已关注", "新关注"].contains(row.object("rcmd_reason").text("content"))
        let count = row.text("cover_left_text_1")
        let scale = count.hasSuffix("亿") ? 1e8 : count.hasSuffix("万") ? 1e4 : 1
        if let n = Double(count.trimmingCharacters(in: CharacterSet(charactersIn: "万亿 "))), n >= 0 && n < 1e10 {
            video.views = Int(n * scale)
            video.recommendationViews = video.views
        }
        video.reasons = row.items("three_point_v2").filter { ["dislike","feedback"].contains($0.text("type")) }.flatMap { group in
            group.items("reasons").compactMap { reason -> FeedbackReason? in
                guard reason.int("id") > 0, !reason.text("name").isEmpty else { return nil }
                return FeedbackReason(id: reason.int("id"), name: reason.text("name"), feedback: group.text("type") == "feedback")
            }
        }
        return video
    }
}

struct RecommendationFeedback: View {
    @ObservedObject var library: Library
    let video: Video
    @StateObject private var model = StateModel()
    private final class StateModel: ObservableObject {
        @Published var grant: MobileGrant?
        @Published var submitted: FeedbackReason?
        @Published var error: String?
        @Published var busy = false
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(video.title).font(.headline)
            if let uid = library.recommendationProfile?.mid, let aid = video.aid {
                if let grant = model.grant {
                    if let reason = model.submitted {
                        Text("已反馈 · " + reason.name)
                        Button("撤回这次反馈") { send(reason, grant: grant, undo: true) }
                    } else {
                        Text("点击原因会发送到站点")
                        ForEach(video.reasons ?? [], id: \.self) { reason in
                            Button(reason.name) { send(reason, grant: grant, undo: false) }
                        }
                    }
                } else {
                    MobileAuthorization(library: library, user: uid, scope: .recommendation(aid), grant: $model.grant)
                }
            }
            if let error = model.error { Text(error).foregroundStyle(.red) }
            if model.busy { ProgressView() }
        }.padding().disabled(model.busy)
    }
    private func send(_ reason: FeedbackReason, grant: MobileGrant, undo: Bool) {
        model.busy = true
        model.error = nil
        Task {
            defer { model.busy = false }
            do {
                try await grant.feedback(reason, undo: undo, current: library.recommendationProfile?.mid)
                if grant.mid == library.recommendationProfile?.mid { model.submitted = undo ? nil : reason }
            } catch { model.error = error.localizedDescription }
        }
    }
}
