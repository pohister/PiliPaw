import SwiftUI

enum PostControl {
    case visibility(Bool)
    case pin(Bool)
    case replies(Int)
    var title: String {
        switch self {
        case .visibility(let restricted): restricted ? "仅自己可见" : "改为公开可见"
        case .pin(let yes): yes ? "置顶动态" : "取消置顶"
        case .replies(let id): [1: "开启评论精选", 2: "关闭评论精选", 3: "关闭评论", 4: "恢复评论"][id] ?? "修改评论设置"
        }
    }
}

extension BiliService {
    func editPost(_ id: String, body: Data, user: Int) async throws {
        let path = "/x/dynamic/feed/edit/dyn"
        guard var root = try JSONSerialization.jsonObject(with: body) as? Object else {
            throw ClientError("编辑动态数据无效")
        }
        let dyn = root.object("dyn_req")
        root["dyn_id_str"] = id
        let updated = try JSONSerialization.data(withJSONObject: root)
        let transport = session
        let verified = try await prepared(path, user: user, json: updated)
        guard let url = verified.url,
            let token = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: {
                $0.name == "csrf"
            })?.value
        else { throw ClientError("编辑请求登录验证失败") }
        var params = [
            "platform": "web", "csrf": token,
            "w_dyn_req.upload_id": dyn.text("upload_id"),
            "w_dyn_req.meta": "{\"app_meta\":{\"from\":\"create.dynamic.web\",\"mobi_app\":\"web\"}}",
            "x-bili-device-req-json": "{\"platform\":\"web\",\"device\":\"pc\",\"spmid\":\"333.1368\"}",
        ]
        let signed = try await prepared(path, params, signed: true)
        guard transport === session, let url = signed.url,
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        else { throw CancellationError() }
        params.removeValue(forKey: "csrf")
        for item in query where item.name == "wts" || item.name == "w_rid" { params[item.name] = item.value }
        _ = try await request(path, params, referer: "https://t.bilibili.com/" + id, user: user, json: updated)
    }
    func controlPost(_ change: PostControl, post: Post, user: Int) async throws {
        guard post.mid == user else { throw ClientError("仅可管理自己发布的动态") }
        switch change {
        case .pin(let yes):
            _ = try await request(
                "/x/dynamic/feed/space/" + (yes ? "set_top" : "rm_top"), user: user,
                json: JSONEncoder().encode(["dyn_str": post.id]))
        case .visibility(let restricted):
            let object = String(decoding: try JSONEncoder().encode(["dyn_id": post.id]), as: UTF8.self)
            let body = ["object_id": object, "action": restricted ? "private_pub" : "public_pub"]
            _ = try await request(
                "/x/dynamic/feed/dyn/private_pub_setting", ["platform": "web"], user: user,
                json: JSONEncoder().encode(body))
        case .replies(let action):
            _ = try await request(
                "/x/v2/reply/subject/modify",
                form: ["oid": "\(post.commentID)", "type": "\(post.commentType)", "action": "\(action)"], user: user)
        }
    }
}
extension PostModel {
    func apply(_ operation: PostControl, post: Post, library: Library) {
        guard let user = library.account?.mid, !busy else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                try await BiliService.shared.controlPost(operation, post: post, user: user)
                guard let index = items.firstIndex(where: { $0.id == post.id }), user == library.account?.mid else {
                    return
                }
                switch operation {
                case .visibility(let value): items[index].isPrivate = value
                case .pin(let yes):
                    if yes { for i in items.indices where items[i].mid == user { items[i].pinned = false } }
                    items[index].pinned = yes
                case .replies: break
                }
                library.flash(operation.title + "已保存")
            } catch { self.error = error.localizedDescription }
        }
    }
}
extension DynamicView {
    func management(_ post: Post) -> some View {
        Menu("管理") {
            if post.editable || post.hasOpus || post.articleID > 0 {
                Button("编辑原文") { model.openRevision(post, library: library) }
            }
            Button("编辑本地副本") { model.openRevision(post, library: library, asCopy: true) }
            control(.visibility(!post.isPrivate), post)
            control(.pin(!post.pinned), post)
            if post.commentID > 0 && post.commentType > 0 {
                Menu("评论设置") {
                    ForEach(1...4, id: \.self) { id in control(.replies(id), post) }
                }
            }
            Divider()
            Button("删除", role: .destructive) {
                model.removal = post
                model.confirm = true
            }
        }.fixedSize()
    }
    func control(_ action: PostControl, _ post: Post) -> some View {
        Button(action.title) {
            model.removal = post
            model.change = action
            model.confirmChange = true
        }
    }
}
