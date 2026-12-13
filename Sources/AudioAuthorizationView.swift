import CoreImage.CIFilterBuiltins
import SwiftUI

@MainActor private final class MobileAuthorizationFlow: ObservableObject {
    @Published var image: NSImage?
    @Published var notice: String?
    @Published var busy = false
    var job: Task<Void, Never>?
    func stop() {
        job?.cancel()
        job = nil
        image = nil
        busy = false
    }
}

struct MobileAuthorization: View {
    @ObservedObject var library: Library
    let user: Int
    let scope: MobileScope
    @Binding var grant: MobileGrant?
    @StateObject private var flow = MobileAuthorizationFlow()
    private var owner: Int? {
        if case .recommendation = scope { return library.recommendationProfile?.mid }
        return library.account?.mid
    }
    private var service: BiliService {
        if case .recommendation = scope, let role = library.roles[.recommendation] { return role.api }
        return .shared
    }
    private let registration = MobileRegistration(info: Bundle.main.infoDictionary ?? [:])

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("移动接口授权", systemImage: "person.badge.key").font(.headline)
            if let registration {
                Text("请使用当前账号（UID \(String(user))）扫码确认移动登录。应用只会用于\(scope.purpose)。")
                Text("只在此面板内使用，最长 10 分钟。不会保存登录信息或自动执行操作。").foregroundStyle(.secondary)
                if let image = flow.image {
                    Image(nsImage: image).interpolation(.none).resizable().frame(width: 184, height: 184)
                        .padding(10).background(.white, in: .rect(cornerRadius: 10)).frame(maxWidth: .infinity)
                    Text("请核对手机上显示的应用身份后确认。").font(.caption)
                }
                if let notice = flow.notice { Text(notice).foregroundStyle(.red) }
                if flow.busy {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(flow.image == nil ? "正在申请授权…" : "等待手机确认…")
                        Spacer()
                        Button("取消授权") { flow.stop() }
                    }
                } else {
                    Button("获取授权二维码") { start(registration) }
                }
            } else {
                Text("此版本尚未配置哔哩哔哩核准的移动应用身份，无法\(scope.purpose)。")
                Text("网页登录不提供这项授权。当前未发起移动登录，请勿粘贴令牌或密钥。").foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .onDisappear { flow.stop() }
        .onChange(of: owner) { _, mid in
            if mid != user {
                flow.stop()
                flow.notice = "账号已切换，请关闭面板后重试"
            }
        }
    }
    private func start(_ registration: MobileRegistration) {
        guard !flow.busy, owner == user else { return }
        flow.busy = true
        flow.notice = nil
        flow.job = Task {
            defer { if !Task.isCancelled { flow.stop() } }
            do {
                let result = try await registration.authorize(mid: user, scope: scope) { url in
                    guard !Task.isCancelled else { return }
                    let qr = CIFilter.qrCodeGenerator()
                    qr.message = Data(url.utf8)
                    if let output = qr.outputImage?.transformed(by: CGAffineTransform(scaleX: 5, y: 5)),
                        let bitmap = CIContext().createCGImage(output, from: output.extent)
                    {
                        flow.image = NSImage(cgImage: bitmap, size: .zero)
                    } else {
                        flow.notice = "未能生成授权二维码"
                        flow.stop()
                    }
                }
                try Task.checkCancellation()
                flow.image = nil
                let web = try await service.account()
                try Task.checkCancellation()
                guard owner == user, web?.mid == user else { throw ClientError("网页登录已失效或登录账号已切换") }
                grant = result
            } catch {
                if !Task.isCancelled { flow.notice = error.localizedDescription }
            }
        }
    }
}
