import UIKit
import SwiftUI
import AVFoundation
import Network

/// Exercises native playback, inline surface switching, slow timeout, and photo zoom with bundled fixtures.
@MainActor
enum ReadingChecks {
    static func run(in host: UIViewController) async -> [String: Bool] {
        guard let clip = Bundle.main.url(forResource: "crossing", withExtension: "mp4", subdirectory: "Fixture")
        else { return ["fixture": false] }
        var result = [String: Bool]()
        let cache = ImageMemoryCache.shared
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString + ".jpg")
        let image = UIImage(systemName: "photo")!
        cache.store(image, for: url, maxPixelSize: 192)
        result["thumbnailHit"] = await cache.readerThumbnail(url: url, pixels: 192) === image
        let skipped = Task { await cache.readerThumbnail(url: url, pixels: 840) }
        skipped.cancel()
        result["thumbnailCancelled"] = await skipped.value == nil && cache.image(for: url, maxPixelSize: 840) == nil
        cache.clearMemory()
        result["thumbnailReleased"] = cache.image(for: url, maxPixelSize: 192) == nil
        let progress = ReaderProgress()
        let playback = ReaderPlayback(progress: progress)
        defer { playback.stop() }
        playback.select(clip, active: false)
        result["mutedAtStart"] = playback.player?.isMuted == true
        result["inactive"] = await wait { playback.phase == .ready && playback.player?.rate == 0 }
        playback.setActive(true)
        result["plays"] = await wait { (playback.player?.currentTime().seconds ?? 0) > 1.2 }
        playback.setActive(false)
        let atPause = playback.player?.currentTime().seconds ?? 0
        result["suspends"] = playback.player?.rate == 0 && atPause > 1
        playback.setActive(true)
        result["continues"] = await wait { (playback.player?.currentTime().seconds ?? 0) > atPause + 0.1 }
        playback.player?.pause()
        playback.setActive(false)
        playback.setActive(true)
        result["manualPause"] = playback.player?.rate == 0
        let old = playback.player
        let seconds = old?.currentTime().seconds ?? 0
        playback.select(nil, active: true)
        result["leavesMovie"] = playback.player == nil && old?.currentItem == nil
        playback.select(clip, active: true)
        result["revisit"] = await wait {
            playback.phase == .ready && playback.player?.rate == 0 &&
                abs((playback.player?.currentTime().seconds ?? 0) - seconds) < 0.15
        }
        let retryFile = URL.temporaryDirectory.appending(path: UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: retryFile) }
        playback.select(retryFile, active: true)
        result["failure"] = await wait { playback.phase == .failed && playback.player == nil }
        do {
            try FileManager.default.copyItem(at: clip, to: retryFile)
            playback.retry()
            result["mutedOnRetry"] = playback.player?.isMuted == true
            result["retry"] = await wait { (playback.player?.currentTime().seconds ?? 0) > 0.1 }
        } catch { result["retry"] = false }
        playback.select(clip, active: true)
        playback.select(nil, active: true)
        try? await Task.sleep(for: .milliseconds(120))
        result["noLatePlayer"] = playback.player == nil && playback.url == nil
        let high = ReaderPost.Media.Variant(url: clip, bitrate: 900000, adaptive: false)
        let low = ReaderPost.Media.Variant(url: retryFile, bitrate: 200000, adaptive: false)
        let missing = URL.temporaryDirectory.appending(path: UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: missing) }
        let bad = ReaderPost.Media.Variant(url: missing, bitrate: 400000, adaptive: false)
        let media = ReaderPost.Media(artwork: "", description: "", movie: clip.absoluteString,
                                     mediaID: "fixture", variants: [high, bad, low])
        let first = UUID(), second = UUID()
        playback.select(clip, active: true, media: media, inlineID: first)
        result["inlineMuted"] = await wait {
            playback.player?.isMuted == true && (playback.player?.currentTime().seconds ?? 0) > 1
        }
        let inline = playback.player
        playback.present(media, active: true)
        playback.stopInline(first)
        result["samePlayerInGallery"] = playback.inlineID == nil && playback.player === inline && inline?.currentItem != nil
        playback.togglePlay()
        let paused = inline?.currentTime().seconds ?? 0
        playback.changeQuality(low)
        result["qualityPaused"] = await wait {
            playback.phase == .ready && playback.player?.rate == 0 && playback.player?.isMuted == true &&
                playback.url == low.url && inline?.currentItem == nil &&
                abs((playback.player?.currentTime().seconds ?? 0) - paused) < 0.15
        }
        playback.changeQuality(bad)
        result["noSilentFallback"] = await wait {
            playback.phase == .failed && playback.url == missing && playback.player == nil
        }
        do {
            try FileManager.default.copyItem(at: clip, to: missing)
            playback.retry()
            result["qualityRetry"] = await wait {
                playback.phase == .ready && playback.url == missing && playback.player?.rate == 0 &&
                    abs((playback.player?.currentTime().seconds ?? 0) - paused) < 0.15
            }
        } catch { result["qualityRetry"] = false }
        playback.togglePlay()
        playback.changeQuality(high)
        playback.changeQuality(low)
        result["latestWins"] = await wait {
            playback.url == low.url && playback.player?.rate == 1 &&
                (playback.player?.currentTime().seconds ?? 0) > paused + 0.1
        }
        let previous = playback.player
        playback.select(clip, active: true, media: media, inlineID: second)
        playback.stopInline(first)
        result["singleOwner"] = previous?.currentItem == nil && playback.inlineID == second && playback.player != nil
        result["resumeDifferentQuality"] = await wait {
            playback.phase == .ready && (playback.player?.currentTime().seconds ?? 0) >= paused
        }
        playback.stopInline(second)
        result["offscreen"] = playback.player == nil && playback.inlineID == nil

        let inlineMedia = ReaderPost.Media(artwork: "Fixture/lake0", description: "测试视频",
                                           movie: clip.absoluteString, mediaID: "surface-fixture",
                                           variants: [high, low])
        let surfaceChecks = await runInlineSurfaceCheck(in: host, media: inlineMedia, high: high, low: low)
        for (k, v) in surfaceChecks { result[k] = v }

        let galleryChecks = await runGalleryAutoHideCheck(in: host, media: inlineMedia)
        for (k, v) in galleryChecks { result[k] = v }

        let timeoutChecks = await runWeakNetworkTimeoutCheck()
        for (k, v) in timeoutChecks { result[k] = v }

        let photoChecks = await runPhotoZoomCheck(in: host)
        for (k, v) in photoChecks { result[k] = v }

        let brandChecks = await runBrandMarkMenuCheck(in: host)
        for (k, v) in brandChecks { result[k] = v }

        return result
    }

    private static func runInlineSurfaceCheck(in host: UIViewController, media: ReaderPost.Media,
                                              high: ReaderPost.Media.Variant,
                                              low: ReaderPost.Media.Variant) async -> [String: Bool] {
        var out = [String: Bool]()
        let playback = ReaderPlayback(progress: ReaderProgress())
        defer { playback.stop() }
        let cardID = UUID()
        struct ProbeInline: View {
            let item: ReaderPost.Media
            let cardID: UUID
            @ObservedObject var playback: ReaderPlayback
            var body: some View {
                ReaderInlineMovie(item: item, playback: playback, id: cardID, expand: {})
                    .frame(width: 320, height: 180)
            }
        }
        let vc = UIHostingController(rootView: ProbeInline(item: media, cardID: cardID, playback: playback))
        host.addChild(vc)
        vc.view.frame = CGRect(x: 0, y: 0, width: 320, height: 180)
        host.view.addSubview(vc.view)
        vc.didMove(toParent: host)
        vc.view.layoutIfNeeded()
        defer {
            vc.willMove(toParent: nil)
            vc.view.removeFromSuperview()
            vc.removeFromParent()
        }
        playback.select(media.movieURL, active: true, media: media, inlineID: cardID)
        out["inlineSurfaceReady"] = await wait {
            guard playback.phase == .ready,
                  let player = playback.player,
                  let layer = playback.inlineSurface?.layer as? AVPlayerLayer else { return false }
            return layer.player === player && layer.isReadyForDisplay && !layer.videoRect.isEmpty
        }
        vc.view.layoutIfNeeded()
        let hasInlineExpand = hasAccessibilityElement(in: vc.view, identifier: nil, label: "全屏播放")
        let hasInlineQuality = hasAccessibilityElement(in: vc.view, identifier: "reader.quality", label: "视频画质")
        out["inlineHidesQualityMenu"] = hasInlineExpand && !hasInlineQuality
        playback.togglePlay()
        let pausedAt = playback.player?.currentTime().seconds ?? 0
        let beforeLayer = playback.inlineSurface?.layer
        playback.changeQuality(low)
        out["inlineQualitySurfaceReady"] = await wait {
            guard playback.phase == .ready,
                  playback.url == low.url,
                  let player = playback.player,
                  let layer = playback.inlineSurface?.layer as? AVPlayerLayer else { return false }
            return layer !== beforeLayer && layer.player === player &&
                layer.isReadyForDisplay && !layer.videoRect.isEmpty &&
                abs(player.currentTime().seconds - pausedAt) < 0.2
        }
        playback.togglePlay()
        out["inlineQualityPlaysSurface"] = await wait {
            guard playback.phase == .ready,
                  let player = playback.player,
                  let layer = playback.inlineSurface?.layer as? AVPlayerLayer else { return false }
            return layer.player === player && layer.isReadyForDisplay &&
                player.timeControlStatus == .playing &&
                player.currentTime().seconds > pausedAt + 0.1
        }
        return out
    }

    private static func runGalleryAutoHideCheck(in host: UIViewController, media: ReaderPost.Media) async -> [String: Bool] {
        var out = [
            "galleryShowsQualityMenu": false,
            "galleryChromeAutoHides": false,
            "galleryChromeRevealsOnPause": false,
            "galleryChromeRehidesOnResume": false,
            "galleryChromeRespectsDisabled": false,
            "galleryChromeStaysOnPhoto": false,
        ]
        var chromeVisible = true
        let playback = ReaderPlayback(progress: ReaderProgress())
        defer { playback.stop() }
        let selection = GallerySelection(media: [media], index: 0)
        playback.present(media, active: true)
        let vc = UIHostingController(rootView: ReaderGallery(
            selection: selection,
            playback: playback,
            chromeAutoHideDelay: .milliseconds(350),
            onChromeChanged: { chromeVisible = $0 }
        ))
        host.addChild(vc)
        vc.view.frame = CGRect(x: 0, y: 0, width: 320, height: 560)
        host.view.addSubview(vc.view)
        vc.didMove(toParent: host)
        vc.view.layoutIfNeeded()
        let playing = await wait { playback.isActivelyPlaying }
        if playing {
            out["galleryChromeAutoHides"] = await wait { !chromeVisible }
            playback.togglePlay()
            let revealed = await wait { !playback.playing && chromeVisible }
            try? await Task.sleep(for: .milliseconds(500))
            out["galleryChromeRevealsOnPause"] = revealed && chromeVisible
            playback.togglePlay()
            out["galleryChromeRehidesOnResume"] = await wait { playback.isActivelyPlaying && !chromeVisible }
        }
        vc.willMove(toParent: nil)
        vc.view.removeFromSuperview()
        vc.removeFromParent()
        playback.stop()

        var disabledChromeVisible = true
        var disabledOptions = ReaderPlaybackOptions()
        disabledOptions.autoHideControls = false
        let disabledPlayback = ReaderPlayback(progress: ReaderProgress(), options: disabledOptions)
        defer { disabledPlayback.stop() }
        disabledPlayback.present(media, active: true)
        let disabledVC = UIHostingController(rootView: ReaderGallery(
            selection: selection,
            playback: disabledPlayback,
            chromeAutoHideDelay: .milliseconds(250),
            onChromeChanged: { disabledChromeVisible = $0 }
        ))
        host.addChild(disabledVC)
        disabledVC.view.frame = CGRect(x: 0, y: 0, width: 320, height: 560)
        host.view.addSubview(disabledVC.view)
        disabledVC.didMove(toParent: host)
        disabledVC.view.layoutIfNeeded()
        if await wait({ disabledPlayback.isActivelyPlaying }) {
            try? await Task.sleep(for: .milliseconds(450))
            disabledVC.view.layoutIfNeeded()
            out["galleryShowsQualityMenu"] = hasAccessibilityElement(
                in: disabledVC.view,
                identifier: "reader.quality",
                label: "视频画质"
            )
            out["galleryChromeRespectsDisabled"] = disabledChromeVisible
        }
        disabledVC.willMove(toParent: nil)
        disabledVC.view.removeFromSuperview()
        disabledVC.removeFromParent()
        disabledPlayback.stop()

        var photoChromeVisible = true
        let photo = ReaderPost.Media(artwork: "Fixture/lake0", description: "测试图片")
        let photoVC = UIHostingController(rootView: ReaderGallery(
            selection: GallerySelection(media: [photo], index: 0),
            chromeAutoHideDelay: .milliseconds(250),
            onChromeChanged: { photoChromeVisible = $0 }
        ))
        host.addChild(photoVC)
        photoVC.view.frame = CGRect(x: 0, y: 0, width: 320, height: 560)
        host.view.addSubview(photoVC.view)
        photoVC.didMove(toParent: host)
        photoVC.view.layoutIfNeeded()
        try? await Task.sleep(for: .milliseconds(450))
        out["galleryChromeStaysOnPhoto"] = photoChromeVisible
        photoVC.willMove(toParent: nil)
        photoVC.view.removeFromSuperview()
        photoVC.removeFromParent()

        return out
    }

    private final class StallServer: @unchecked Sendable {
        let listener: NWListener
        private let queue = DispatchQueue(label: "org.nx.readerlab.stall")
        private var held = [NWConnection]()
        private var resumed = false

        init?() {
            guard let listener = try? NWListener(using: .tcp, on: .any) else { return nil }
            self.listener = listener
        }

        func start() async -> UInt16? {
            listener.newConnectionHandler = { [weak self] conn in
                guard let self else { return }
                self.held.append(conn)
                conn.start(queue: self.queue)
            }
            return await withCheckedContinuation { cont in
                listener.stateUpdateHandler = { [weak self] state in
                    guard let self, !self.resumed else { return }
                    switch state {
                    case .ready:
                        self.resumed = true
                        cont.resume(returning: self.listener.port?.rawValue)
                    case .failed, .cancelled:
                        self.resumed = true
                        cont.resume(returning: nil)
                    default: break
                    }
                }
                listener.start(queue: queue)
            }
        }

        func stop() {
            queue.sync {
                for conn in held { conn.cancel() }
                held.removeAll()
                listener.cancel()
            }
        }
    }

    private static func runWeakNetworkTimeoutCheck() async -> [String: Bool] {
        var out = ["slowHint": false, "timeoutFails": false]
        guard let server = StallServer() else { return out }
        defer { server.stop() }
        guard let port = await server.start(),
              let stallURL = URL(string: "http://127.0.0.1:\(port)/stall.mp4") else { return out }
        let playback = ReaderPlayback(progress: ReaderProgress(),
                                      slowAfter: .milliseconds(250), failAfter: .milliseconds(700))
        defer { playback.stop() }
        playback.select(stallURL, active: true)
        out["slowHint"] = await wait { playback.phase == .loading && playback.slow }
        out["timeoutFails"] = await wait { playback.phase == .failed && playback.player == nil && !playback.slow }
        return out
    }

    private static func runPhotoZoomCheck(in host: UIViewController) async -> [String: Bool] {
        var out = ["imageFitLayout": false, "imageDoubleTapZoom": false, "imageDoubleTapReset": false]
        guard let path = Bundle.main.path(forResource: "lake0", ofType: "jpg", inDirectory: "Fixture"),
              let image = UIImage(contentsOfFile: path) else { return out }
        var isZoomed = false
        let vc = UIHostingController(rootView: ZoomableImageScrollView(
            image: image,
            onZoomChanged: { isZoomed = $0 },
            onSingleTap: {},
            onPullDown: { _, _ in }
        ))
        host.addChild(vc)
        vc.view.frame = CGRect(x: 0, y: 0, width: 320, height: 560)
        host.view.addSubview(vc.view)
        vc.didMove(toParent: host)
        defer {
            vc.willMove(toParent: nil)
            vc.view.removeFromSuperview()
            vc.removeFromParent()
        }
        func findPhotoScroll(in view: UIView) -> ZoomableImageScrollView.PhotoScrollView? {
            if let sv = view as? ZoomableImageScrollView.PhotoScrollView { return sv }
            for sub in view.subviews {
                if let found = findPhotoScroll(in: sub) { return found }
            }
            return nil
        }
        var scrollView: ZoomableImageScrollView.PhotoScrollView?
        _ = await wait {
            vc.view.setNeedsLayout()
            vc.view.layoutIfNeeded()
            scrollView = findPhotoScroll(in: vc.view)
            return scrollView?.photo != nil && (scrollView?.contentSize.width ?? 0) > 0
        }
        guard let scrollView, let photo = scrollView.photo,
              let coordinator = scrollView.delegate as? ZoomableImageScrollView.Coordinator else { return out }
        let ratioDiff = abs((photo.frame.width / photo.frame.height) - (image.size.width / image.size.height))
        let centeredY = abs(scrollView.contentInset.top - max(0, (scrollView.bounds.height - photo.frame.height) / 2))
        out["imageFitLayout"] = ratioDiff < 0.02 &&
            abs(scrollView.contentSize.width - photo.frame.width) < 1 &&
            abs(scrollView.contentSize.height - photo.frame.height) < 1 &&
            centeredY < 1
        guard let doubleTap = scrollView.gestureRecognizers?
            .compactMap({ $0 as? UITapGestureRecognizer })
            .first(where: { $0.numberOfTapsRequired == 2 }) else { return out }
        coordinator.handleDoubleTap(doubleTap)
        out["imageDoubleTapZoom"] = await wait { scrollView.zoomScale > 1.05 && isZoomed }
        coordinator.handleDoubleTap(doubleTap)
        out["imageDoubleTapReset"] = await wait { abs(scrollView.zoomScale - 1.0) < 0.02 && !isZoomed }
        return out
    }

    private static func runBrandMarkMenuCheck(in host: UIViewController) async -> [String: Bool] {
        var out = [String: Bool]()
        struct ProbeBrandMenu: View {
            var body: some View {
                ZStack {
                    Color.white
                    Menu {
                        Button("应用设置") {}
                    } label: {
                        HStack(spacing: 3) {
                            NXBrandMarkView()
                                .frame(width: 34, height: 16)
                                .accessibilityHidden(true)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(Color.secondary)
                        }
                        .frame(minWidth: 46, minHeight: 46)
                    }
                    .accessibilityLabel("NX 菜单")
                    .accessibilityIdentifier("reader.options")
                }
                .frame(width: 80, height: 60)
            }
        }
        let vc = UIHostingController(rootView: ProbeBrandMenu())
        host.addChild(vc)
        vc.view.frame = CGRect(x: 0, y: 0, width: 80, height: 60)
        vc.view.backgroundColor = .white
        host.view.addSubview(vc.view)
        vc.didMove(toParent: host)
        defer {
            vc.willMove(toParent: nil)
            vc.view.removeFromSuperview()
            vc.removeFromParent()
        }
        _ = await wait {
            vc.view.setNeedsLayout()
            vc.view.layoutIfNeeded()
            return hasAccessibilityElement(in: vc.view, identifier: "reader.options", label: "NX 菜单")
        }
        let renderer = ImageRenderer(content: NXBrandMarkView().frame(width: 68, height: 32))
        renderer.scale = 2
        var hasTopRightAqua = false
        var hasDeepBlue = false
        if let cgImage = renderer.cgImage,
           let cs = CGColorSpace(name: CGColorSpace.sRGB) {
            let width = cgImage.width
            let height = cgImage.height
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            if let ctx = CGContext(
                data: &bytes, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4, space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) {
                ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
                for y in 0..<height {
                    for x in 0..<width {
                        let idx = (y * width + x) * 4
                        let r = Int(bytes[idx]), g = Int(bytes[idx + 1]), b = Int(bytes[idx + 2]), a = Int(bytes[idx + 3])
                        guard a >= 200 else { continue }
                        if x > width / 2 && y < height / 2 && g >= 200 && b >= 200 && r <= 170 {
                            hasTopRightAqua = true
                        }
                        if b >= 170 && g <= 150 && r <= 95 {
                            hasDeepBlue = true
                        }
                    }
                }
            }
        }
        out["brandMarkRendersAquaRibbon"] = hasTopRightAqua && hasDeepBlue
        out["brandMenuAccessibility"] = hasAccessibilityElement(in: vc.view, identifier: "reader.options", label: "NX 菜单")
        let normalEdge = ImageMemoryCache.adaptiveThumbnailMaxPixelSize(
            sourceWidth: 4000, sourceHeight: 3000, requestedMaxPixelSize: 2560
        )
        let longScreenshotEdge = ImageMemoryCache.adaptiveThumbnailMaxPixelSize(
            sourceWidth: 1080, sourceHeight: 7500, requestedMaxPixelSize: 2560
        )
        let extremeLongEdge = ImageMemoryCache.adaptiveThumbnailMaxPixelSize(
            sourceWidth: 1080, sourceHeight: 24000, requestedMaxPixelSize: 2560
        )
        out["adaptiveLongImageSizing"] = (normalEdge == 2560)
            && (longScreenshotEdge == 7500)
            && (extremeLongEdge > 2560 && extremeLongEdge < 24000)
        return out
    }

    private static func hasAccessibilityElement(in root: AnyObject, identifier: String?, label: String?) -> Bool {
        var visited = Set<ObjectIdentifier>()
        var stack: [AnyObject] = [root]
        while let current = stack.popLast() {
            let key = ObjectIdentifier(current)
            guard visited.insert(key).inserted else { continue }
            if let identifier,
               let identified = current as? UIAccessibilityIdentification,
               identified.accessibilityIdentifier == identifier {
                return true
            }
            if let label,
               let object = current as? NSObject,
               object.accessibilityLabel == label {
                return true
            }
            if let view = current as? UIView {
                stack.append(contentsOf: view.subviews)
            }
            if let object = current as? NSObject {
                if let elements = object.accessibilityElements {
                    for element in elements {
                        stack.append(element as AnyObject)
                    }
                }
                let count = object.accessibilityElementCount()
                if count != NSNotFound && count > 0 {
                    for index in 0..<count {
                        if let element = object.accessibilityElement(at: index) {
                            stack.append(element as AnyObject)
                        }
                    }
                }
            }
        }
        return false
    }

    private static func wait(_ condition: () -> Bool) async -> Bool {
        let until = ContinuousClock.now + .seconds(3)
        while !condition() {
            guard ContinuousClock.now < until else { return false }
            try? await Task.sleep(for: .milliseconds(30))
        }
        return true
    }
}
