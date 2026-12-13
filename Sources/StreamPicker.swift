import SwiftUI

struct StreamPicker: View {
    let library: Library
    @ObservedObject var player: Playback
    let current: Source

    var body: some View {
        Menu(current.label) {
            Section("清晰度") {
                ForEach(player.sources) { stream in
                    Button(stream.label, systemImage: stream.id == current.id ? "checkmark" : "tv") {
                        player.switchQuality(stream.selecting(videoID: current.selectedVideo?.id, audioID: current.selectedAudio?.id))
                    }.disabled(current.id == stream.id)
                }
            }
            if !current.videoTracks.isEmpty {
                Section("视频编码") {
                    ForEach(current.videoTracks) { track in
                        Button(track.title, systemImage: track.id == current.selectedVideo?.id ? "checkmark" : "film") {
                            player.switchQuality(current.selecting(videoID: track.id))
                        }.disabled(track.id == current.selectedVideo?.id)
                    }
                }
            }
            if !current.audioTracks.isEmpty {
                Section("音轨") {
                    ForEach(current.audioTracks) { track in
                        Button(track.title, systemImage: track.id == current.selectedAudio?.id ? "checkmark" : "waveform") {
                            player.switchQuality(current.selecting(audioID: track.id))
                        }.disabled(track.id == current.selectedAudio?.id)
                    }
                }
            }
            if !current.dubs.isEmpty {
                Menu("音轨与配音") {
                    ForEach(current.dubs) { item in
                        Button {
                            player.selectDubbing(item.id)
                        } label: {
                            if current.language == item.id { Label(item.name, systemImage: "checkmark") }
                            else { Text(item.name) }
                        }
                    }
                }
            }
            if current.routes.count > 1 {
                Menu("播放线路") {
                    ForEach(current.routes.indices, id: \.self) { i in
                        let title = i == 0 ? "主线路" : "备用线路 \(i)"
                        let url = current.routes[i]
                        Button {
                            if url != current.video { player.switchQuality(current.usingRoute(url)) }
                        } label: {
                            if url == current.video { Label(title, systemImage: "checkmark") }
                            else { Text(title) }
                        }
                    }
                    Divider()
                    Button("测速与优先线路…") { library.show(.playbackRoutes) }
                }
            }
        }.buttonStyle(.automatic).fixedSize().help("清晰度、视频编码、音轨与线路")
    }
}
