import AVKit

/// The small window (picture in picture). iOS gives it only to its own player, so the film goes over to that one at the same
/// second; it can play the lists of pieces the server makes, not a raw MKV. After the window it stays in the page's place,
/// until another size or sound track is picked: then VLC takes the film back.
final class Small: NSObject, AVPictureInPictureControllerDelegate {
    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var film: AVPlayerLayer { layer as! AVPlayerLayer }
    }
    let surface = Surface()
    let av: AVPlayer
    private let item: AVPlayerItem
    private let address: URL
    private var pip: AVPictureInPictureController?
    private var obs: NSKeyValueObservation?
    private var ends: [NSObjectProtocol] = []
    private var restored = false, gone = false
    private(set) var on = false          // it plays the film (VLC waits silently)
    private(set) var ready = false       // it stands at the asked second
    private(set) var target = 0.0
    var speed: Float = 1
    let began = Date()

    var onReady: () -> Void = {}
    var onFail: (String) -> Void = { _ in }
    var onEnd: () -> Void = {}
    var onWindow: (Bool, Bool) -> Void = { _, _ in } // open?, brought back by its button (not closed by its cross)

    init(_ url: URL) {
        address = url
        item = AVPlayerItem(url: url)
        av = AVPlayer(playerItem: item)
        super.init()
        av.allowsExternalPlayback = false
        surface.backgroundColor = .black
        surface.film.player = av
        surface.film.videoGravity = .resizeAspect
        if AVPictureInPictureController.isPictureInPictureSupported() {
            pip = AVPictureInPictureController(playerLayer: surface.film)
            pip?.delegate = self
            pip?.canStartPictureInPictureAutomaticallyFromInline = true
        }
        let c = NotificationCenter.default
        ends.append(c.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in if self?.on == true { self?.onEnd() } })
        ends.append(c.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { [weak self] _ in self?.fail("stopped") })
    }

    var possible: Bool { pip?.isPictureInPicturePossible ?? false }
    var open: Bool { pip?.isPictureInPictureActive ?? false }
    var pos: Double { let t = av.currentTime().seconds; return t.isFinite ? max(0, t) : target }

    /// Loads and stands at this second.
    func wait(at t: Double) {
        target = t
        if pip == nil { fail("not on this device"); return }
        obs = item.observe(\.status, options: [.initial, .new]) { [weak self] i, _ in
            DispatchQueue.main.async {
                guard let self = self, !self.gone else { return }
                if i.status == .failed { self.fail(i.error?.localizedDescription ?? "cannot play") }
                if i.status == .readyToPlay && !self.ready {
                    self.obs = nil
                    self.av.seek(to: CMTime(seconds: t, preferredTimescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero) { ok in
                        DispatchQueue.main.async { if ok && !self.gone { self.ready = true; self.onReady() } }
                    }
                }
            }
        }
    }

    func take(play: Bool) { on = true; if play { go() } }
    func window(_ show: Bool) { if show { pip?.startPictureInPicture() } else { restored = true; pip?.stopPictureInPicture() } }
    func go() { av.play(); if speed != 1 { av.rate = speed } }
    func stand() { av.pause() }
    func seek(_ t: Double, _ done: @escaping () -> Void) {
        target = t
        av.seek(to: CMTime(seconds: t, preferredTimescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero) { _ in DispatchQueue.main.async(execute: done) }
    }

    private func fail(_ why: String) { if gone { return }; onFail(why) }

    func drop() {
        gone = true; on = false; obs = nil
        ends.forEach { NotificationCenter.default.removeObserver($0) }; ends = []
        pip?.delegate = nil
        if open { pip?.stopPictureInPicture() }
        av.pause(); av.replaceCurrentItem(with: nil)
        AuthProxy.shared.forget(address)
        surface.removeFromSuperview()
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ c: AVPictureInPictureController) { restored = false; onWindow(true, false) }
    func pictureInPictureController(_ c: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) { fail(error.localizedDescription) }
    func pictureInPictureController(_ c: AVPictureInPictureController, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler done: @escaping (Bool) -> Void) { restored = true; done(true) }
    func pictureInPictureControllerDidStopPictureInPicture(_ c: AVPictureInPictureController) { if !gone { onWindow(false, restored) }; restored = false }
}
