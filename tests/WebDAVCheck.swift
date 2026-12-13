import Foundation

private final class DAVMock: URLProtocol {
    static var calls = [String]()
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "dav.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let method = request.httpMethod!
        let expected = "Basic " + Data("test:fixture".utf8).base64EncodedString()
        let valid = request.value(forHTTPHeaderField: "Authorization") == expected
        let status: Int
        if !valid {
            status = 401
        } else if method == "PROPFIND" {
            status =
                request.value(forHTTPHeaderField: "Depth") == "0"
                ? (url.path.hasSuffix("/PiliPlus") ? 404 : 207) : 400
        } else if method == "MKCOL" {
            status = 201
        } else if method == "PUT" {
            status = 204
        } else {
            status = 200
        }
        Self.calls.append(method + " " + url.lastPathComponent)
        client?.urlProtocol(
            self,
            didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!,
            cacheStoragePolicy: .notAllowed)
        if method == "GET" {
            client?.urlProtocol(
                self,
                didLoad: Data(
                    #"{"setting":{"banWordForReply":"^(游戏|影评)$","minPlayForRcmd":700,"defaultVideoQa":120,"themeMode":1,"hideSideBarLabel":true,"fastForBackwardDuration":15,"enableQuickDouble":true,"enableAutoEnter":true,"enableAutoExit":false,"enableScrollVolume":true,"subtitlePreferenceV2":2,"danmakuBlockType":[4,7]},"video":{"playSpeedDefault":2}}"#
                        .utf8))
        }
        client?.urlProtocolDidFinishLoading(self)
    }
}
enum WebDAVCheck {
    static func run() async throws {
        func require(_ condition: Bool) throws { if !condition { throw ClientError("WebDAV 或正则设置测试失败") } }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DAVMock.self]
        let session = URLSession(configuration: config, delegate: BackupTransport(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let address = "https://dav.invalid/base/"
        let remote = try WebDAVTarget(address: address, directory: "/backups/", location: .native)
        _ = try await remote.perform(.check, session: session, username: "test", password: "fixture")
        _ = try await remote.perform(
            .upload(Data("{}".utf8)), session: session, username: "test", password: "fixture")
        try require(
            DAVMock.calls == [
                "PROPFIND base", "PROPFIND backups", "PROPFIND PiliPlus", "MKCOL PiliPlus",
                "PUT piliplus_settings_native_macos.json",
            ])
        let old = try WebDAVTarget(address: address, directory: "backups", location: .desktop)
        let data = try await old.perform(.download, session: session, username: "test", password: "fixture")
        let suite = "native.dav." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        try SettingsArchive.restore(data, into: defaults)
        let regex = FilterPattern(defaults.string(forKey: "banWordForReply") ?? "")
        try require(regex.matches("游戏") && !regex.matches("新游戏") && defaults.bool(forKey: "regex.banWordForReply"))
        try require(
            defaults.bool(forKey: "hideBottom") && defaults.bool(forKey: "hideAdvanced")
                && !defaults.bool(forKey: "hideRolling"))
        try require(
            defaults.integer(forKey: "quality") == 120 && defaults.integer(forKey: "recommendationViews") == 700
                && defaults.string(forKey: "nativeTheme") == "dark")
        try require(
            defaults.bool(forKey: "autoFullScreen") && !defaults.bool(forKey: "autoExitFullScreen")
                && defaults.integer(forKey: "jumpInterval") == 15 && defaults.bool(forKey: "doubleTapSeek")
                && defaults.bool(forKey: "wheelVolume") && !defaults.bool(forKey: "showSidebarNames")
                && defaults.integer(forKey: "subtitlePreferenceV2") == 2)
        let denied = try? await old.perform(.upload(data), session: session, username: "test", password: "fixture")
        try require(denied == nil && DAVMock.calls.last == "GET piliplus_settings_desktop.json")
        try require((try? WebDAVTarget(address: address, directory: "../old", location: .native)) == nil)
        let invalid = Data(#"{"setting":{"banWordForDyn":"[","defaultVideoQa":64},"video":{}}"#.utf8)
        try require(
            (try? SettingsArchive.restore(invalid, into: defaults)) == nil
                && defaults.integer(forKey: "quality") == 120)
        print("PASS WebDAV depth/collection/upload/legacy read, regex, invalid settings rejected")
    }
}
