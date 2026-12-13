import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct SocialPhoto {
    // ImageIO copies encoded image data without redrawing the pixels. For formats
    // it cannot redact, reject known locations rather than uploading the original.
    static func uploadBytes(_ input: Data, type: UTType) throws -> Data {
        guard let source = CGImageSourceCreateWithData(input as CFData, nil),
            let format = CGImageSourceGetType(source), format as String == type.identifier,
            CGImageSourceGetCount(source) > 0
        else { throw ClientError("图片格式与文件扩展名不符") }
        func hasLocation(_ source: CGImageSource) -> Bool {
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
            return properties?[kCGImagePropertyGPSDictionary as String] != nil
        }
        let failure = ClientError("无法安全移除图片定位信息，请先移除照片位置再上传")
        if type != .jpeg {
            guard !hasLocation(source) else { throw failure }
            return input
        }
        let result = NSMutableData()
        let metadata = CGImageMetadataCreateMutable()
        let original = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [String:Any]
        if let orientation = original?[kCGImagePropertyOrientation as String] as? NSNumber {
            guard CGImageMetadataSetValueMatchingImageProperty(metadata,kCGImagePropertyTIFFDictionary,kCGImagePropertyTIFFOrientation,orientation) else { throw failure }
        }
        let settings: [CFString: Any] = [kCGImageDestinationMetadata:metadata]
        guard let destination = CGImageDestinationCreateWithData(result, format, 1, nil),
            CGImageDestinationCopyImageSource(destination, source, settings as CFDictionary, nil),
            let clean = CGImageSourceCreateWithData(result, nil), !hasLocation(clean)
        else { throw failure }
        return result as Data
    }

    let url: String
    let width: Int
    let height: Int
    let size: Double
    let type: String
    var picture: Object { ["img_src": url, "img_width": width, "img_height": height, "img_size": size] }
    var chat: Object {
        ["url": url, "height": height, "width": width, "imageType": type, "original": 1, "size": size]
    }
}

@MainActor func pickSocialPhoto(multiple: Bool = false) -> [URL] {
    let dialog = NSOpenPanel()
    dialog.allowedContentTypes = [.jpeg, .png, .gif, .webP]
    dialog.allowsMultipleSelection = multiple
    return dialog.runModal() == .OK ? dialog.urls : []
}
extension BiliService {
    func uploadSocialPhoto(_ file: URL, business: String, user: Int) async throws -> SocialPhoto {
        guard file.isFileURL, let kind = UTType(filenameExtension: file.pathExtension),
            [UTType.jpeg, .png, .gif, .webP].contains(kind),
            let mime = kind.preferredMIMEType, let length = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
            length > 0, length <= 20_971_520
        else { throw ClientError("请选择不超过 20 MB 的 JPEG、PNG、GIF 或 WebP 图片") }
        let bytes = try SocialPhoto.uploadBytes(Data(contentsOf: file), type: kind)
        let transport = session
        var req = try await prepared(
            "/x/dynamic/feed/draw/upload_bfs",
            referer: business == "im" ? "https://message.bilibili.com/" : "https://t.bilibili.com/", form: [:],
            user: user)
        guard transport === session, let url = req.url,
            let token = transport.configuration.httpCookieStorage?.cookies(for: url)?.first(where: {
                $0.name == "bili_jct"
            })?.value
        else { throw ClientError("账号已切换，请重试") }
        let boundary = "PiliPlus-" + UUID().uuidString
        var data = Data()
        func add(_ value: String) { data.append(Data(value.utf8)) }
        var fields = ["biz": business, "csrf": token]
        if business != "im" { fields["category"] = "daily" }
        for (key, value) in fields {
            add("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(key)\"\r\n\r\n\(value)\r\n")
        }
        add(
            "--\(boundary)\r\nContent-Disposition: form-data; name=\"file_up\"; filename=\"image.\(file.pathExtension.lowercased())\"\r\nContent-Type: \(mime)\r\n\r\n"
        )
        data.append(bytes)
        add("\r\n--\(boundary)--\r\n")
        req.httpBody = data
        req.setValue("multipart/form-data; boundary=" + boundary, forHTTPHeaderField: "Content-Type")
        try Task.checkCancellation()
        let (response, status) = try await transport.data(for: req)
        guard (status as? HTTPURLResponse)?.statusCode == 200,
            let root = try JSONSerialization.jsonObject(with: response) as? Object, root["code"] != nil
        else { throw ClientError("图片上传服务响应异常") }
        let image = root.object("data")
        guard root.int("code") == 0, !image.text("image_url").isEmpty, image.int("image_width") > 0,
            image.int("image_height") > 0
        else { throw ClientError("上传图片失败 · " + root.text("message")) }
        return SocialPhoto(
            url: image.text("image_url"), width: image.int("image_width"), height: image.int("image_height"),
            size: Double(image.text("img_size")) ?? Double(bytes.count) / 1024, type: String(mime.dropFirst(6)))
    }
}

@MainActor private final class EmojiStore: ObservableObject {
    @Published var packs = [Object]()
    @Published var selected = 0
    @Published var shown = false
    @Published var filter = ""
    @Published var error: String?
    func load(_ business: String) async {
        do {
            error = nil
            let result = try await BiliService.shared.socialCharacters(business: business)
            try Task.checkCancellation()
            packs = result
            selected = 0
            if packs.isEmpty { error = "此账号没有可选表情包" }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}
private struct EmojiPanel: View {
    @ObservedObject var state: EmojiStore
    let business: String
    let insert: (String) -> Void
    @AppStorage("pinnedEmoji") var favorites = ""
    var pinned: [String] { favorites.split(separator: "\n").map(String.init) }
    var list: [Object] {
        if !state.filter.isEmpty {
            return state.packs.flatMap { $0.items("emote") }.filter {
                $0.text("text").localizedCaseInsensitiveContains(state.filter)
            }
        }
        if state.selected == -1 {
            let all = state.packs.flatMap { $0.items("emote") }
            return pinned.compactMap { name in all.first { $0.text("text") == name } }
        }
        return state.packs.indices.contains(state.selected) ? state.packs[state.selected].items("emote") : []
    }
    var body: some View {
        VStack {
            HStack {
                TextField("搜索包内表情", text: $state.filter).localSearchTarget().pointerHighlight()
                Picker("表情包", selection: $state.selected) {
                    Text("常用").tag(-1)
                    ForEach(state.packs.indices, id: \.self) { index in
                        let name = state.packs[index].text("text")
                        Text(name.isEmpty ? "表情包 \(index+1)" : name).tag(index)
                    }
                }.pointerHighlight().labelsHidden().frame(width: 145)
            }
            if let error = state.error {
                Text(error).foregroundStyle(.secondary)
                Button("重试") { Task { await state.load(business) } }
            } else if state.packs.isEmpty {
                ProgressView()
            }
            let icons = list
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 48))], spacing: 10) {
                    ForEach(icons.indices, id: \.self) { i in
                        let item = icons[i]
                        let name = item.text("text")
                        Button {
                            insert(name)
                        } label: {
                            if item.text("url").hasPrefix("http") || item.text("url").hasPrefix("//") {
                                Cover(url: https(item.text("url")), width: 108).frame(width: 42, height: 42)
                                    .clipShape(.rect(cornerRadius: 7))
                            } else {
                                Text(name)
                            }
                        }.hoverButtons(.plain).help(name).accessibilityLabel(name).contextMenu {
                            Button(pinned.contains(name) ? "移出常用" : "加入常用") {
                                favorites = (pinned.contains(name) ? pinned.filter { $0 != name } : [name] + pinned)
                                    .joined(separator: "\n")
                            }
                        }
                    }
                }
            }
            Text("右键添加或移除本机常用表情").font(.caption).foregroundStyle(.secondary)
        }.padding().task(id: business) { await state.load(business) }
    }
}
struct SocialEmojiButton: View {
    @Binding var text: String
    let business: String
    @StateObject private var state = EmojiStore()
    var body: some View {
        Button("表情", systemImage: "face.smiling") { state.shown = true }.labelStyle(.iconOnly).help("插入表情")
            .popover(isPresented: $state.shown) {
                EmojiPanel(state: state, business: business) {
                    text += $0
                    state.shown = false
                }.frame(width: 382, height: 325)
            }
    }
}

struct SocialCenter: View {
    @ObservedObject var library: Library
    @StateObject private var state = EmojiStore()
    @StateObject private var tools = SocialToolState()
    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Button("关注动态") {
                    library.select(.subscriptions)
                }
                Button("关注分组") { library.show(.community(.following), login: true) }
                Button("私信与通知") { library.show(.community(.sessions), login: true) }
                Button("消息设置") { tools.settings = true }
            }
            Picker("工具", selection: $tools.tool) {
                Text("表情包").tag(0)
                Text("小站").tag(1)
                Text("话题").tag(2)
            }.pointerHighlight().labelsHidden().pickerStyle(.segmented)
            switch tools.tool {
            case 0:
                Text(tools.copied.isEmpty ? "点选表情复制文本" : "已复制 " + tools.copied).font(.caption)
                EmojiPanel(state: state, business: "reply") { value in
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(value, forType: .string)
                    tools.copied = value
                }
            case 1: SocialTribe(library: library)
            default: SocialLookup(mentions: false) { topic in tools.topic = topic }
            }
        }.padding()
            .childWindow("消息设置", isPresented: $tools.settings) { MessagePreferences(library: library) }
            .childWindow("话题动态", item: $tools.topic) { topic in
                SocialChild(title: topic.name) { DynamicView(library: library, mid: nil, initialTopic: topic) }
            }
    }
}
@MainActor final class SocialToolState: ObservableObject {
    @Published var settings = false
    @Published var tool = 0
    @Published var copied = ""
    @Published var topic: SocialTarget?
    @Published var detail: SocialTarget?
    @Published var photo: SocialTarget?
}
struct SocialTarget: Identifiable, Equatable {
    let id: String
    let name: String
}
struct SocialChild<Content: View>: View {
    @Environment(\.requestPanelClose) private var requestClose
    let title: String
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).font(.headline).lineLimit(1)
                Spacer()
                Button("关闭", action: requestClose)
            }.padding()
            Divider()
            content()
        }.frame(idealWidth: 735, maxWidth: .infinity, idealHeight: 562, maxHeight: .infinity)
    }
}
struct SocialPhotoViewer: View {
    let source: String
    @StateObject private var loader = CoverLoader()
    var body: some View {
        SocialChild(title: "查看图片") {
            Group {
                if let image = loader.image {
                    Image(decorative: image, scale: 1).resizable().scaledToFit()
                } else if loader.unavailable {
                    Text("无法加载图片")
                } else {
                    ProgressView()
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }.task { await loader.set(source, width: 2200) }
    }
}
