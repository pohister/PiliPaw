import AVKit
import SwiftUI

@MainActor
final class PictureInPicture: NSObject, @MainActor AVPictureInPictureSampleBufferPlaybackDelegate,
    @MainActor AVPictureInPictureControllerDelegate
{
    private weak var playback: Playback?
    private var controller: AVPictureInPictureController?
    private var layer: AVSampleBufferDisplayLayer?

    init?(playback: Playback, engine: VideoEngine) {
        guard AVPictureInPictureController.isPictureInPictureSupported(),
            let surface = engine.view.layer as? AVSampleBufferDisplayLayer
        else { return nil }
        super.init()
        self.playback = playback
        layer = surface
        let source = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: surface, playbackDelegate: self)
        controller = AVPictureInPictureController(contentSource: source)
        controller?.delegate = self
    }

    var active: Bool { controller?.isPictureInPictureActive == true }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        playback?.controlsLocked = false
    }

    func toggle() {
        guard let controller else { return }
        if controller.isPictureInPictureActive {
            controller.stopPictureInPicture()
        } else if controller.isPictureInPicturePossible {
            controller.startPictureInPicture()
        } else {
            playback?.pipError = "当前画面暂不支持画中画"
        }
    }

    func invalidate() { controller?.invalidatePlaybackState() }

    func close() {
        if controller?.isPictureInPictureActive == true { controller?.stopPictureInPicture() }
        controller?.delegate = nil
        controller?.contentSource = nil
        controller = nil
        layer = nil
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {
        playback?.engine?.setPaused(!playing)
    }
    func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool {
        playback?.clock.paused ?? true
    }
    func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        guard let playback, let layer else { return .invalid }
        if playback.video.live { return CMTimeRange(start: .zero, duration: .positiveInfinity) }
        let now = layer.controlTimebase?.time ?? CMClockGetTime(CMClockGetHostTimeClock())
        let offset = CMTime(seconds: playback.clock.time, preferredTimescale: 600)
        return CMTimeRange(
            start: now - offset, duration: CMTime(seconds: playback.clock.duration, preferredTimescale: 600))
    }
    func pictureInPictureController(
        _ controller: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions
    ) {}
    func pictureInPictureController(
        _ controller: AVPictureInPictureController, skipByInterval interval: CMTime,
        completion completionHandler: @escaping () -> Void
    ) {
        if let playback, !playback.video.live { playback.seek(playback.clock.time + interval.seconds) }
        completionHandler()
    }
    func pictureInPictureController(
        _ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error
    ) {
        playback?.pipError = error.localizedDescription
    }
    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        NSApp.activate()
        let window = playback?.engine?.view.window
        window?.makeKeyAndOrderFront(nil)
        completionHandler(window != nil)
    }
}
