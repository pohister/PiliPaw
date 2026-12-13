import SwiftUI

@MainActor final class CastSession: ObservableObject {
    static let shared = CastSession()
    @Published var devices = [Receiver]()
    @Published var active: Receiver?
    @Published var busy = false
    @Published var result: String?
    @Published var relayError: String?
    @Published var readError: String?
    @Published var status = "等待设备响应"
    @Published var seeking: Double?
    @Published var position: Double = 0
    @Published var duration: Double = 0
    @Published var mode: CastMode = .dash
    @Published var current: (video: Video, part: Part, quality: Int)?
    private var monitorTask: Task<Void, Never>?
    private var relay: DLNARelay?
    private var launch: Task<Void, Never>?
    private var version = 0

    private func exchange(_ request: URLRequest) async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        let session = URLSession(configuration: config, delegate: BackupTransport(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            if let fields = try? Receiver.fields(data, ["errorCode", "errorDescription"]),
                let reason = fields["errorDescription"]
            {
                throw ClientError("投屏设备 · \(reason)（\(fields["errorCode"] ?? String(code))）")
            }
            throw ClientError("投屏设备响应异常 · HTTP \(code)")
        }
        return data
    }
    func search() async {
        guard !busy, active == nil else { return }
        busy = true
        result = nil
        devices = []
        defer { busy = false }
        do {
            let urls = try await Task.detached(priority: .userInitiated) { try Receiver.discover() }.value
            var failures = [String]()
            for url in urls {
                do {
                    let data = try await exchange(URLRequest(url: url, timeoutInterval: 3))
                    let device = try Receiver.parse(data, at: url)
                    if !devices.contains(device) { devices.append(device) }
                } catch { failures.append(error.localizedDescription) }
            }
            if devices.isEmpty { result = failures.first ?? "未找到设备，请确认电视已开启 DLNA 并与 Mac 位于同一网络。" }
        } catch { result = error.localizedDescription }
    }

    func begin(
        _ receiver: Receiver, video: Video, part: Part, quality: Int, language: String,
        completion: @escaping () -> Void
    ) {
        guard !busy, active == nil, devices.contains(receiver) else { return }
        busy = true
        result = nil
        relayError = nil
        readError = nil
        version += 1
        launch = Task { [self] in
            defer {
                busy = false
                launch = nil
            }
            do {
                let source = try await BiliService.shared.castStream(
                    video: video, part: part, quality: quality, mode: mode, language: language)
                try Task.checkCancellation()
                let target: String
                if case .one(let location) = source, mode == .direct {
                    target = location.absoluteString
                } else {
                    let server: DLNARelay
                    switch source {
                    case .one(let file): server = try DLNARelay(receiver: receiver, media: file)
                    case .dash(let picture, let sound):
                        let mux = try await CastDASH(video: picture, audio: sound)
                        try Task.checkCancellation()
                        server = try DLNARelay(receiver: receiver, media: mux.video, dash: mux)
                    }
                    server.onFailure = { [weak self, weak server] message in
                        Task { @MainActor in
                            if let self, let server, self.relay === server { self.relayError = message }
                        }
                    }
                    relay = server
                    target = try await server.open()
                }
                try Task.checkCancellation()
                _ = try await exchange(
                    receiver.command(
                        "SetAVTransportURI",
                        values: [
                            "CurrentURI": target,
                            "CurrentURIMetaData": Receiver.metadata(title: video.title, url: target),
                        ]))
                _ = try await exchange(receiver.command("Play", values: ["Speed": "1"]))
                position = 0
                duration = Double(part.duration)
                status = "已请求播放"
                current = (video, part, quality)
                active = receiver
                monitorTask = Task { await monitor(receiver) }
                completion()
            } catch {
                relay?.stop()
                relay = nil
                if !Task.isCancelled { result = error.localizedDescription }
            }
        }
    }

    func close() {
        version += 1
        seeking = nil
        monitorTask?.cancel()
        monitorTask = nil
        current = nil
        launch?.cancel()
        relay?.stop()
        relay = nil
        active = nil
    }

    func control(_ action: String, seek: Double? = nil) async {
        guard !busy, let receiver = active else { return }
        busy = true
        version += 1
        result = nil
        defer { busy = false }
        do {
            let request =
                seek.map(receiver.seek) ?? receiver.command(action, values: action == "Play" ? ["Speed": "1"] : [:])
            _ = try await exchange(request)
            if action == "Stop" {
                close()
                relayError = nil
                readError = nil
                result = "投屏已停止"
            } else if let seek {
                position = seek
            }
        } catch { result = error.localizedDescription }
    }

    private func monitor(_ receiver: Receiver) async {
        var observed = false
        while !Task.isCancelled && active == receiver {
            let current = version
            if !busy {
                async let state = exchange(receiver.command("GetTransportInfo"))
                async let time = exchange(receiver.command("GetPositionInfo"))
                var issues = [String]()
                do {
                    let reply = try await Receiver.fields(state, ["CurrentTransportState"])
                    guard let code = reply["CurrentTransportState"] else { throw ClientError("设备未提供播放状态") }
                    if current == version {
                        if ["PLAYING", "PAUSED_PLAYBACK"].contains(code) { observed = true }
                        if observed && (code == "STOPPED" || code == "NO_MEDIA_PRESENT") {
                            close()
                            result = "接收设备已停止播放"
                            return
                        }
                        status =
                            [
                                "PLAYING": "播放中", "PAUSED_PLAYBACK": "已暂停", "STOPPED": "已停止",
                                "TRANSITIONING": "正在缓冲", "NO_MEDIA_PRESENT": "无媒体",
                            ][code] ?? code
                    }
                } catch { issues.append("状态 · " + error.localizedDescription) }
                do {
                    let reply = try await Receiver.fields(time, ["RelTime", "TrackDuration"])
                    guard let seconds = reply["RelTime"].flatMap(Receiver.playbackTime)
                    else { throw ClientError("设备未提供当前时间") }
                    if current == version {
                        position = seconds
                        if let total = reply["TrackDuration"].flatMap(Receiver.playbackTime), total > 0 {
                            duration = total
                        }
                    }
                } catch { issues.append("进度 · " + error.localizedDescription) }
                if current == version { readError = issues.isEmpty ? nil : issues.joined(separator: "，") }
            }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
        }
    }
}

struct CastView: View {
    let player: Playback
    let video: Video
    let part: Part
    let quality: Int
    @ObservedObject var model = CastSession.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(model.current?.video.title ?? video.title).font(.headline).lineLimit(2)
            Picker("投屏方式", selection: $model.mode) {
                ForEach(CastMode.allCases) { choice in Text(choice.rawValue).tag(choice) }
            }.pointerHighlight().pickerStyle(.segmented).disabled(model.busy || model.active != nil)
            Text(model.mode.help).font(.callout).foregroundStyle(.secondary)
            if model.mode != .direct {
                Text("仅允许选中的同网段设备。关闭面板后继续投屏，可用主窗口的投屏栏停止。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button("查找同一网络的设备") { Task { await model.search() } }
                    .disabled(model.busy || model.active != nil)
                if model.busy { ProgressView().controlSize(.small) }
            }
            if let message = model.result { Text(message).foregroundStyle(.secondary) }
            if let error = model.relayError { Text(error).foregroundStyle(.red) }
            List(model.devices) { receiver in
                HStack {
                    Label(receiver.name, systemImage: "tv")
                    Text(receiver.endpoint.host ?? "").foregroundStyle(.secondary)
                    Spacer()
                    Button("投屏") {
                        model.begin(
                            receiver, video: video, part: part, quality: quality,
                            language: player.source?.language ?? ""
                        ) {
                            if player.part?.id == part.id { player.engine?.setPaused(true) }
                        }
                    }.disabled(model.busy || model.active != nil)
                }
            }
            if let device = model.active {
                HStack {
                    Text(device.name).font(.headline)
                    Text(model.status).foregroundStyle(.secondary)
                    Spacer()
                    Button("播放") { Task { await model.control("Play") } }
                    Button("暂停") { Task { await model.control("Pause") } }
                    Button("停止投屏") { Task { await model.control("Stop") } }
                }.disabled(model.busy)
                HStack {
                    Text(clockText(model.seeking ?? model.position)).monospacedDigit()
                    Slider(
                        value: Binding(
                            get: { min(model.seeking ?? model.position, max(1, model.duration)) },
                            set: { model.seeking = $0 }), in: 0...max(1, model.duration)
                    ) { editing in
                        guard !editing, let target = model.seeking else { return }
                        Task {
                            await model.control("Seek", seek: target)
                            model.seeking = nil
                        }
                    }.pointerHighlight().disabled(model.duration <= 0 || model.busy)
                    Text(clockText(model.duration)).monospacedDigit()
                }
                if let error = model.readError { Text(error).font(.caption).foregroundStyle(.secondary) }
                if model.readError != nil || model.relayError != nil || model.result != nil {
                    Button("仅断开本机控制与中转") { model.close() }.disabled(model.busy)
                }
            }
        }.padding()
            .onDisappear { if model.active == nil { model.close() } }
    }
}

struct CastStatusBar: View {
    @ObservedObject var library: Library
    @ObservedObject private var session = CastSession.shared
    var body: some View {
        if let receiver = session.active, let current = session.current {
            HStack(spacing: 12) {
                Button {
                    library.show(.cast(current.video, current.part, current.quality))
                } label: {
                    Label(receiver.name, systemImage: "tv")
                        .lineLimit(1)
                }.help("打开投屏控制")
                Text(current.video.title).lineLimit(1)
                Text(session.status).foregroundStyle(.secondary)
                Text(clockText(session.position)).monospacedDigit()
                if session.readError != nil || session.result != nil || session.relayError != nil {
                    Image(systemName: "exclamationmark.triangle").help(
                        session.relayError ?? session.result ?? session.readError ?? "")
                }
                Button("停止投屏") { Task { await session.control("Stop") } }.disabled(session.busy)
            }.padding(.horizontal, 14).padding(.vertical, 8).glassEffect(.regular, in: .capsule)
        }
    }
}
