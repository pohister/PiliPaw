import SwiftUI

struct StreamPicker: View {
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
        }.fixedSize().help("清晰度、视频编码与音轨")
    }
}
