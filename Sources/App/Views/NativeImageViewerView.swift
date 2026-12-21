import SwiftUI
import UIKit
import ImageIO
import CryptoKit

/// Shared two-level (memory + bounded LRU disk) image cache with off-main-thread `ImageIO` downsampling,
/// in-flight request coalescing, and non-blocking prefetching.
/// Avatars & feed cards stay razor-sharp while consuming ~70% less RAM and loading offline after cold restart.
final class ImageMemoryCache: @unchecked Sendable {
    static let shared = ImageMemoryCache()

    private let fullCountLimit = 220
    private let fullTotalCostLimit = 80 * 1024 * 1024
    private let backgroundCountLimit = 64
    private let backgroundTotalCostLimit = 20 * 1024 * 1024

    private let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 220
        c.totalCostLimit = 80 * 1024 * 1024
        return c
    }()

    private struct InFlightFetch {
        let task: Task<Data?, Never>
        var subscribers: Int
    }

    private actor DecodeLimiter {
        private let limit: Int
        private var running = 0
        private var waiters: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []

        init(limit: Int) { self.limit = max(1, limit) }

        func acquire() async -> Bool {
            if Task.isCancelled { return false }
            if running < limit {
                running += 1
                return true
            }
            let id = UUID()
            return await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    if Task.isCancelled {
                        continuation.resume(returning: false)
                        return
                    }
                    waiters.append((id, continuation))
                }
            } onCancel: {
                Task { await self.cancelWaiter(id) }
            }
        }

        private func cancelWaiter(_ id: UUID) {
            if let idx = waiters.firstIndex(where: { $0.id == id }) {
                let waiter = waiters.remove(at: idx)
                waiter.continuation.resume(returning: false)
            }
        }

        func release() {
            if !waiters.isEmpty {
                let next = waiters.removeFirst()
                next.continuation.resume(returning: true)
                return
            }
            running = max(0, running - 1)
        }
    }

    private let decodeLimiter = DecodeLimiter(limit: 3)
    private let diskQueue = DispatchQueue(label: "org.nx.imageDiskCache", qos: .utility)
    private let sessionLock = NSLock()
    private let inFlightLock = NSLock()
    private var inFlightNetwork: [String: InFlightFetch] = [:]
    private var prefetchTasks: [String: Task<Void, Never>] = [:]
    private var sessionProvider: (@Sendable () -> URLSession)?
    private let maxDiskBytes: Int = 64 * 1024 * 1024
    private let maxDiskFiles: Int = 600
    private var writesSincePrune: Int = 0
    private let cacheDirectory: URL?

    private init() {
        let fm = FileManager.default
        if let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first {
            let dir = caches.appendingPathComponent("NXThumbnails", isDirectory: true)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            self.cacheDirectory = dir
        } else {
            self.cacheDirectory = nil
        }

        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.clearMemory()
        }

        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.trimMemoryForBackground()
        }

        NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.restoreForegroundMemoryLimits()
        }
    }

    func clearMemory() {
        cache.removeAllObjects()
    }

    /// Shrinks L1 limits on backgrounding without wiping hot visible images so returning from
    /// another app does not flash blank placeholders across the whole timeline.
    func trimMemoryForBackground() {
        cache.countLimit = backgroundCountLimit
        cache.totalCostLimit = backgroundTotalCostLimit
    }

    func restoreForegroundMemoryLimits() {
        cache.countLimit = fullCountLimit
        cache.totalCostLimit = fullTotalCostLimit
    }

    func diskCacheSummary() -> (files: Int, bytes: Int64) {
        guard let dir = cacheDirectory else { return (0, 0) }
        return diskQueue.sync {
            Self.computeDiskSummary(at: dir)
        }
    }

    func diskCacheSummaryAsync() async -> (files: Int, bytes: Int64) {
        guard let dir = cacheDirectory else { return (0, 0) }
        return await withCheckedContinuation { continuation in
            diskQueue.async {
                continuation.resume(returning: Self.computeDiskSummary(at: dir))
            }
        }
    }

    private static func computeDiskSummary(at dir: URL) -> (files: Int, bytes: Int64) {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey],
            options: .skipsHiddenFiles
        ) else { return (0, 0) }
        var total: Int64 = 0
        for u in urls {
            if let size = (try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize {
                total += Int64(size)
            }
        }
        return (urls.count, total)
    }

    func clearDiskCache() {
        clearMemory()
        guard let dir = cacheDirectory else { return }
        diskQueue.sync {
            Self.removeAllDiskFiles(at: dir)
            writesSincePrune = 0
        }
    }

    func clearDiskCacheAsync() async {
        clearMemory()
        guard let dir = cacheDirectory else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            diskQueue.async { [weak self] in
                Self.removeAllDiskFiles(at: dir)
                self?.writesSincePrune = 0
                continuation.resume()
            }
        }
    }

    private static func removeAllDiskFiles(at dir: URL) {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        for u in urls { try? fm.removeItem(at: u) }
    }

    var activeSession: URLSession {
        sessionLock.lock()
        let provider = sessionProvider
        sessionLock.unlock()
        return provider?() ?? .shared
    }

    func setSessionProvider(_ provider: (@Sendable () -> URLSession)?) {
        sessionLock.lock()
        sessionProvider = provider
        sessionLock.unlock()
    }

    func image(for url: URL, maxPixelSize: Int? = nil) -> UIImage? {
        cache.object(forKey: cacheKey(for: url, maxPixelSize: maxPixelSize))
    }

    func store(_ image: UIImage, for url: URL, maxPixelSize: Int? = nil) {
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ??
            Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        // Large originals are retained by visible pages only, never by the thumbnail cache.
        guard cost <= 28 * 1024 * 1024 else { return }
        cache.setObject(image, forKey: cacheKey(for: url, maxPixelSize: maxPixelSize), cost: max(1, cost))
    }

    /// Attempts an instant L1 memory or off-main-thread L2 disk decode without touching the network.
    func loadFromDiskIfCached(url: URL, maxPixelSize: Int) async -> UIImage? {
        guard !Task.isCancelled else { return nil }
        if let mem = image(for: url, maxPixelSize: maxPixelSize) {
            return mem
        }
        guard let diskFile = diskFileURL(for: url) else { return nil }
        guard FileManager.default.fileExists(atPath: diskFile.path) else { return nil }
        guard await decodeLimiter.acquire() else { return nil }
        let decoded: UIImage?
        if Task.isCancelled {
            decoded = nil
        } else {
            decoded = await Task.detached(priority: .userInitiated) {
                autoreleasepool {
                    Self.downsampleImage(at: diskFile, maxPixelSize: maxPixelSize)
                }
            }.value
        }
        await decodeLimiter.release()
        guard !Task.isCancelled else { return nil }
        if let decoded {
            touchDiskFile(diskFile)
            store(decoded, for: url, maxPixelSize: maxPixelSize)
            return decoded
        }
        return nil
    }

    /// Fast-path loader for timeline cells: L1 and L2 disk hits return immediately with 0ms artificial sleep;
    /// only genuine network misses apply a short fling debounce before fetching.
    func loadThumbnailWithDebounce(
        url: URL,
        maxPixelSize: Int,
        networkDebounceNanoseconds: UInt64 = 85_000_000,
        session: URLSession? = nil,
        reload: Bool = false
    ) async -> UIImage? {
        guard !Task.isCancelled else { return nil }
        if !reload, let local = await loadFromDiskIfCached(url: url, maxPixelSize: maxPixelSize) {
            return local
        }
        if !reload && networkDebounceNanoseconds > 0 {
            do { try await Task.sleep(nanoseconds: networkDebounceNanoseconds) } catch { return nil }
        }
        return await loadThumbnail(url: url, maxPixelSize: maxPixelSize, session: session ?? activeSession, reload: reload)
    }

    /// Pre-decodes upcoming avatars/thumbnails off the main thread for `UITableViewDataSourcePrefetching`
    /// and adjacent gallery pages.
    func prefetch(url: URL, maxPixelSize: Int, session: URLSession? = nil) {
        if image(for: url, maxPixelSize: maxPixelSize) != nil { return }
        let key = cacheKey(for: url, maxPixelSize: maxPixelSize) as String
        inFlightLock.lock()
        if prefetchTasks[key] != nil {
            inFlightLock.unlock()
            return
        }
        let task = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            let currentSession = session ?? self.activeSession
            _ = await self.loadThumbnail(url: url, maxPixelSize: maxPixelSize, session: currentSession, reload: false)
            self.finishPrefetchTask(key: key)
        }
        prefetchTasks[key] = task
        inFlightLock.unlock()
    }

    private func finishPrefetchTask(key: String) {
        inFlightLock.withLock {
            _ = prefetchTasks.removeValue(forKey: key)
        }
    }

    private func finishInFlightFetch(key: String) {
        inFlightLock.withLock {
            _ = inFlightNetwork.removeValue(forKey: key)
        }
    }

    func cancelPrefetch(url: URL, maxPixelSize: Int) {
        let key = cacheKey(for: url, maxPixelSize: maxPixelSize) as String
        inFlightLock.lock()
        let task = prefetchTasks.removeValue(forKey: key)
        inFlightLock.unlock()
        task?.cancel()
    }

    /// Loads a downsampled thumbnail from memory -> disk -> coalesced network (proxy-aware), decoding off the main thread.
    func loadThumbnail(url: URL, maxPixelSize: Int, session: URLSession, reload: Bool = false) async -> UIImage? {
        guard !Task.isCancelled else { return nil }
        if !reload, let local = await loadFromDiskIfCached(url: url, maxPixelSize: maxPixelSize) {
            return local
        }

        guard let data = await fetchCoalescedData(url: url, session: session, reload: reload) else {
            return nil
        }
        guard !Task.isCancelled else { return nil }
        guard await decodeLimiter.acquire() else { return nil }
        let decoded: UIImage?
        if Task.isCancelled {
            decoded = nil
        } else {
            decoded = await Task.detached(priority: .userInitiated) {
                autoreleasepool {
                    Self.downsampleImage(data: data, maxPixelSize: maxPixelSize)
                }
            }.value
        }
        await decodeLimiter.release()
        guard !Task.isCancelled else { return nil }
        if let decoded {
            store(decoded, for: url, maxPixelSize: maxPixelSize)
        }
        return decoded
    }

    /// Coalesces concurrent network fetches for the same URL into a single in-flight transfer while
    /// keeping per-caller cancellation safe (underlying task cancels only when all subscribers cancel).
    private func fetchCoalescedData(url: URL, session: URLSession, reload: Bool) async -> Data? {
        guard !Task.isCancelled else { return nil }
        let fetchKey = reload ? "reload:\(url.absoluteString)" : url.absoluteString

        let sharedTask: Task<Data?, Never> = {
            inFlightLock.lock()
            defer { inFlightLock.unlock() }
            if var existing = inFlightNetwork[fetchKey] {
                existing.subscribers += 1
                inFlightNetwork[fetchKey] = existing
                return existing.task
            }
            let created = Task<Data?, Never>(priority: .userInitiated) { [weak self] in
                var req = URLRequest(
                    url: url,
                    cachePolicy: reload ? .reloadIgnoringLocalCacheData : .returnCacheDataElseLoad,
                    timeoutInterval: 20
                )
                req.setValue("https://x.com/", forHTTPHeaderField: "Referer")
                let payload: Data?
                do {
                    let (data, response) = try await session.data(for: req)
                    if Task.isCancelled {
                        payload = nil
                    } else if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                        payload = nil
                    } else if data.isEmpty {
                        payload = nil
                    } else {
                        payload = data
                    }
                } catch {
                    payload = nil
                }
                if let self {
                    if let payload {
                        self.persistToDisk(data: payload, for: url)
                    }
                    self.finishInFlightFetch(key: fetchKey)
                }
                return payload
            }
            inFlightNetwork[fetchKey] = InFlightFetch(task: created, subscribers: 1)
            return created
        }()

        let releaseOnce = OSAllocatedLockFlag()
        let decrement: @Sendable () -> Void = { [weak self] in
            guard releaseOnce.markIfUnset(), let self else { return }
            self.inFlightLock.lock()
            if var entry = self.inFlightNetwork[fetchKey] {
                entry.subscribers -= 1
                if entry.subscribers <= 0 {
                    self.inFlightNetwork.removeValue(forKey: fetchKey)
                    let toCancel = entry.task
                    self.inFlightLock.unlock()
                    toCancel.cancel()
                    return
                }
                self.inFlightNetwork[fetchKey] = entry
            }
            self.inFlightLock.unlock()
        }

        let result = await withTaskCancellationHandler {
            await sharedTask.value
        } onCancel: {
            decrement()
        }
        decrement()
        return Task.isCancelled ? nil : result
    }

    private final class OSAllocatedLockFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func markIfUnset() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if done { return false }
            done = true
            return true
        }
    }

    private func cacheKey(for url: URL, maxPixelSize: Int?) -> NSString {
        if let maxPixelSize {
            return "\(url.absoluteString)#px\(maxPixelSize)" as NSString
        }
        return url.absoluteString as NSString
    }

    private func diskFileURL(for url: URL) -> URL? {
        guard let dir = cacheDirectory else { return nil }
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return dir.appendingPathComponent(hex).appendingPathExtension("img")
    }

    private func touchDiskFile(_ fileURL: URL) {
        diskQueue.async {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: fileURL.path)
        }
    }

    private func persistToDisk(data: Data, for url: URL) {
        guard !data.isEmpty, data.count <= 8 * 1024 * 1024, let fileURL = diskFileURL(for: url) else { return }
        diskQueue.async { [weak self] in
            guard let self else { return }
            try? data.write(to: fileURL, options: .atomic)
            self.writesSincePrune += 1
            if self.writesSincePrune >= 25 {
                self.writesSincePrune = 0
                self.pruneDiskCacheIfNeeded()
            }
        }
    }

    private func pruneDiskCacheIfNeeded() {
        guard let dir = cacheDirectory else { return }
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: .skipsHiddenFiles) else {
            return
        }
        var totalBytes = 0
        var entries: [(url: URL, date: Date, size: Int)] = []
        entries.reserveCapacity(urls.count)
        for u in urls {
            let vals = try? u.resourceValues(forKeys: Set(keys))
            let size = vals?.fileSize ?? 0
            let date = vals?.contentModificationDate ?? .distantPast
            totalBytes += size
            entries.append((u, date, size))
        }
        guard totalBytes > maxDiskBytes || entries.count > maxDiskFiles else { return }
        entries.sort { $0.date < $1.date } // Evict least recently used first
        var remainingCount = entries.count
        for entry in entries {
            if totalBytes <= (maxDiskBytes * 3 / 4) && remainingCount <= (maxDiskFiles * 3 / 4) {
                break
            }
            try? fm.removeItem(at: entry.url)
            totalBytes -= entry.size
            remainingCount -= 1
        }
    }

    nonisolated private static func downsampleImage(at fileURL: URL, maxPixelSize: Int) -> UIImage? {
        let srcOpts = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, srcOpts) else { return nil }
        return createThumbnail(from: source, maxPixelSize: maxPixelSize)
    }

    nonisolated private static func downsampleImage(data: Data, maxPixelSize: Int) -> UIImage? {
        let srcOpts = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, srcOpts) else {
            return nil
        }
        if let thumb = createThumbnail(from: source, maxPixelSize: maxPixelSize) {
            return thumb
        }
        // Only fall back to UIImage(data:) if header metadata confirms dimensions fit safely in memory.
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = props[kCGImagePropertyPixelWidth] as? Int,
           let height = props[kCGImagePropertyPixelHeight] as? Int,
           width > 0, height > 0, width * height <= 6_000_000 {
            return UIImage(data: data)
        }
        return nil
    }

    nonisolated private static func createThumbnail(from source: CGImageSource, maxPixelSize: Int) -> UIImage? {
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixelSize)
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOpts as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}

struct NativeImageViewerView: View {
    let request: ImageViewerRequest
    @ObservedObject var settings: AppSettingsStore

    @Environment(\.dismiss) private var dismiss
    @State private var currentIndex: Int
    @State private var readingImage: NXReviewSource?
    @State private var loadedImages: [Int: UIImage] = [:]
    @State private var showChrome: Bool = true
    @State private var dragDismissOffset: CGFloat = 0
    @State private var isZoomed: Bool = false
    @State private var statusBanner: String?
    @State private var isSaving: Bool = false
    @State private var showPhotoPermissionAlert: Bool = false

    private static let galleryPixelLimit = 2560

    init(request: ImageViewerRequest, settings: AppSettingsStore) {
        self.request = request
        self.settings = settings
        let safeIndex = max(0, min(request.initialIndex, max(0, request.urls.count - 1)))
        _currentIndex = State(initialValue: safeIndex)
    }

    private var backgroundOpacity: Double {
        let progress = min(1.0, abs(Double(dragDismissOffset)) / 240.0)
        return max(0.2, 1.0 - progress * 0.75)
    }

    var body: some View {
        ZStack {
            Color.black.opacity(backgroundOpacity)
                .ignoresSafeArea()

            TabView(selection: $currentIndex) {
                ForEach(Array(request.urls.enumerated()), id: \.offset) { index, url in
                    Group {
                        if abs(index - currentIndex) <= 1 {
                            ZoomableProxiedImagePage(
                                url: url,
                                settings: settings,
                                onImageLoaded: { img in
                                    if abs(index - currentIndex) <= 1 { loadedImages[index] = img }
                                },
                                onZoomChanged: { zoomed in
                                    if index == currentIndex { isZoomed = zoomed }
                                },
                                onSingleTap: {
                                    withAnimation(.easeInOut(duration: 0.18)) { showChrome.toggle() }
                                }
                            )
                        } else {
                            Color.black
                        }
                    }
                    .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .offset(y: dragDismissOffset)
            .ignoresSafeArea()
            .simultaneousGesture(
                DragGesture(minimumDistance: 22)
                    .onChanged { value in
                        // Only trigger vertical pull-to-dismiss when NOT zoomed and drag is clearly vertical
                        guard !isZoomed,
                              abs(value.translation.height) > abs(value.translation.width) * 1.5 else {
                            return
                        }
                        dragDismissOffset = value.translation.height
                    }
                    .onEnded { value in
                        guard !isZoomed else { return }
                        if abs(dragDismissOffset) > 105 || (abs(value.predictedEndTranslation.height) > 280 && abs(value.translation.height) > abs(value.translation.width) * 1.4) {
                            dismiss()
                        } else {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                dragDismissOffset = 0
                            }
                        }
                    }
            )
            .nxOnChange(of: currentIndex) { _, _ in
                loadedImages = loadedImages.filter { abs($0.key - currentIndex) <= 1 }
                isZoomed = false
                dragDismissOffset = 0
                prefetchAdjacentPages()
            }
            .onAppear {
                prefetchAdjacentPages()
            }

            if showChrome {
                VStack {
                    HStack(spacing: 10) {
                        Button {
                            dismiss()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.subheadline.bold())
                                .foregroundStyle(.white)
                                .frame(width: 36, height: 36)
                                .background(.ultraThinMaterial, in: Circle())
                        }
                        .accessibilityLabel("关闭")

                        if request.urls.count > 1 {
                            Text("\(currentIndex + 1) / \(request.urls.count)")
                                .font(.caption.bold())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(.ultraThinMaterial, in: Capsule())
                        }

                        Spacer()

                        // Share actual loaded UIImage (not just raw URL string!)
                        if let img = loadedImages[currentIndex] {
                            Button { readingImage = NXReviewSource(image:img) } label: {
                                Image(systemName:"text.viewfinder").foregroundStyle(.white).frame(width:36,height:36)
                                    .background(.ultraThinMaterial,in:Circle())
                            }.accessibilityLabel("识别文字并选择翻译")
                            let shareImage = Image(uiImage: img)
                            ShareLink(item: shareImage, preview: SharePreview("原图", image: shareImage)) {
                                Image(systemName: "square.and.arrow.up")
                                    .font(.subheadline)
                                    .foregroundStyle(.white)
                                    .frame(width: 36, height: 36)
                                    .background(.ultraThinMaterial, in: Circle())
                            }
                            .accessibilityLabel("分享原图")
                        } else if currentIndex < request.urls.count {
                            ShareLink(item: request.urls[currentIndex]) {
                                Image(systemName: "square.and.arrow.up")
                                    .font(.subheadline)
                                    .foregroundStyle(.white)
                                    .frame(width: 36, height: 36)
                                    .background(.ultraThinMaterial, in: Circle())
                            }
                            .accessibilityLabel("分享链接")
                        }

                        Button {
                            saveCurrentImage()
                        } label: {
                            if isSaving {
                                ProgressView()
                                    .tint(.white)
                                    .scaleEffect(0.8)
                                    .frame(width: 36, height: 36)
                                    .background(.ultraThinMaterial, in: Circle())
                            } else {
                                Image(systemName: "arrow.down.to.line")
                                    .font(.subheadline.bold())
                                    .foregroundStyle(.white)
                                    .frame(width: 36, height: 36)
                                    .background(.ultraThinMaterial, in: Circle())
                            }
                        }
                        .disabled(isSaving)
                        .accessibilityLabel("保存原图")

                        if request.urls.count > 1 {
                            Button {
                                saveAllImages()
                            } label: {
                                Text("存全部")
                                    .font(.caption.bold())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 8)
                                    .background(.ultraThinMaterial, in: Capsule())
                            }
                            .disabled(isSaving)
                            .accessibilityLabel("保存全部 \(request.urls.count) 张原图")
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)

                    if let statusBanner {
                        Text(statusBanner)
                            .font(.caption.bold())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(Color.black.opacity(0.75), in: Capsule())
                            .padding(.top, 8)
                    }

                    Spacer()
                }
                .transition(.opacity)
            }
        }
        .sheet(item:$readingImage) { source in NXReviewView(source:source,settings:settings) }
        .alert("需要相册写入权限", isPresented: $showPhotoPermissionAlert) {
            Button("前往系统设置") { MediaSaver.openSystemSettings() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("请在系统设置中允许 NX 添加照片，即可保存原图到相册。")
        }
    }

    private func prefetchAdjacentPages() {
        let session = settings.makeURLSession(timeout: 30)
        for neighbor in [currentIndex - 1, currentIndex + 1] where neighbor >= 0 && neighbor < request.urls.count {
            ImageMemoryCache.shared.prefetch(
                url: request.urls[neighbor],
                maxPixelSize: Self.galleryPixelLimit,
                session: session
            )
        }
    }

    private func saveCurrentImage() {
        guard currentIndex < request.urls.count else { return }
        let urlStr = request.urls[currentIndex].absoluteString
        Task {
            isSaving = true
            let result = await MediaSaver.saveImages(urlStrings: [urlStr], settings: settings)
            isSaving = false
            if result.permissionDenied {
                showPhotoPermissionAlert = true
            } else {
                showBanner(result.message)
            }
        }
    }

    private func saveAllImages() {
        let allStrs = request.urls.map(\.absoluteString)
        Task {
            isSaving = true
            let result = await MediaSaver.saveImages(urlStrings: allStrs, settings: settings)
            isSaving = false
            if result.permissionDenied {
                showPhotoPermissionAlert = true
            } else {
                showBanner(result.message)
            }
        }
    }

    private func showBanner(_ text: String) {
        statusBanner = text
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            if statusBanner == text {
                statusBanner = nil
            }
        }
    }
}

private struct ZoomableProxiedImagePage: View {
    private static let maxDecodePixels = 2560

    let url: URL
    @ObservedObject var settings: AppSettingsStore
    let onImageLoaded: (UIImage) -> Void
    let onZoomChanged: (Bool) -> Void
    let onSingleTap: () -> Void

    @State private var loadedImage: UIImage?
    @State private var loadFailed: Bool = false
    @State private var retry = 0

    init(
        url: URL,
        settings: AppSettingsStore,
        onImageLoaded: @escaping (UIImage) -> Void,
        onZoomChanged: @escaping (Bool) -> Void,
        onSingleTap: @escaping () -> Void
    ) {
        self.url = url
        self.settings = settings
        self.onImageLoaded = onImageLoaded
        self.onZoomChanged = onZoomChanged
        self.onSingleTap = onSingleTap
        let initial = ImageMemoryCache.shared.image(for: url, maxPixelSize: Self.maxDecodePixels)
            ?? ImageMemoryCache.shared.image(for: url)
        _loadedImage = State(initialValue: initial)
    }

    var body: some View {
        ZStack {
            if let image = loadedImage {
                ZoomableImageScrollView(
                    image: image,
                    onZoomChanged: onZoomChanged,
                    onSingleTap: onSingleTap
                )
                .transition(.opacity)
            } else if loadFailed {
                VStack(spacing: 12) {
                    Image(systemName: "photo.badge.exclamationmark")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("原图加载失败")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.8))
                    Button("重试") { retry += 1 }
                    .buttonStyle(.borderedProminent)
                }
                .onTapGesture { onSingleTap() }
            } else {
                ProgressView()
                    .tint(.white)
                    .scaleEffect(1.15)
                    .onTapGesture { onSingleTap() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: retry) {
            await fetchImage()
        }
        .id(url)
    }

    private func fetchImage() async {
        if retry == 0,
           let cached = ImageMemoryCache.shared.image(for: url, maxPixelSize: Self.maxDecodePixels)
            ?? ImageMemoryCache.shared.image(for: url) {
            if loadedImage !== cached { loadedImage = cached }
            loadFailed = false
            onImageLoaded(cached)
            return
        }
        loadFailed = false
        let session = settings.makeURLSession(timeout: 30)
        if let decoded = await ImageMemoryCache.shared.loadThumbnail(
            url: url,
            maxPixelSize: Self.maxDecodePixels,
            session: session,
            reload: retry > 0
        ) {
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.16)) {
                loadedImage = decoded
            }
            onImageLoaded(decoded)
        } else if !Task.isCancelled {
            loadFailed = true
        }
    }
}

/// Native UIKit `UIScrollView` zoom container:
/// - Smooth pinch-to-zoom (1x..4.5x) with exact boundary clamping and native momentum.
/// - Double-tap zooms directly into the tapped point; single-tap toggles chrome cleanly.
/// - Hands off horizontal swipes to outer `TabView` automatically when zoomed out or at image edges.
struct ZoomableImageScrollView: UIViewRepresentable {
    let image: UIImage
    let onZoomChanged: (Bool) -> Void
    let onSingleTap: () -> Void
    var onPullDown: ((CGFloat, Bool) -> Void)? = nil

    // The native reader pans the photo itself. Letterboxing must not become scrollable content.
    final class PhotoScrollView: UIScrollView {
        weak var photo: UIImageView?
        private var viewport = CGSize.zero
        private var photoSize = CGSize.zero

        override func layoutSubviews() {
            super.layoutSubviews()
            let size = bounds.size
            guard let photo, let original = photo.image?.size,
                  min(size.width, size.height, original.width, original.height) > 0 else { return }
            if viewport != size || photoSize != original {
                viewport = size
                photoSize = original
                setZoomScale(minimumZoomScale, animated: false)
                let fit = min(size.width / original.width, size.height / original.height)
                let fitted = CGSize(width: original.width * fit, height: original.height * fit)
                photo.frame = CGRect(origin: .zero, size: fitted)
                contentSize = fitted
            }
            let dx = max(0, (size.width - photo.frame.width) / 2)
            let dy = max(0, (size.height - photo.frame.height) / 2)
            let inset = UIEdgeInsets(top: dy, left: dx, bottom: dy, right: dx)
            if contentInset != inset { contentInset = inset }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onZoomChanged: onZoomChanged, onSingleTap: onSingleTap)
    }

    func makeUIView(context: Context) -> UIScrollView {
        let scrollView = onPullDown == nil ? UIScrollView() : PhotoScrollView()
        scrollView.delegate = context.coordinator
        scrollView.minimumZoomScale = 1.0
        scrollView.maximumZoomScale = 4.5
        scrollView.bouncesZoom = true
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.backgroundColor = .clear
        scrollView.contentInsetAdjustmentBehavior = .never

        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleAspectFit
        if let reader = scrollView as? PhotoScrollView { reader.photo = imageView }
        else { imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight] }
        imageView.frame = scrollView.bounds
        scrollView.addSubview(imageView)
        context.coordinator.imageView = imageView
        context.coordinator.scrollView = scrollView

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSingleTap))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        scrollView.addGestureRecognizer(singleTap)
        if let onPullDown {
            context.coordinator.onPullDown = onPullDown
            let pull = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pull(_:)))
            pull.maximumNumberOfTouches = 1
            pull.delegate = context.coordinator
            context.coordinator.pullGesture = pull
            scrollView.addGestureRecognizer(pull)
        }

        return scrollView
    }

    func updateUIView(_ scrollView: UIScrollView, context: Context) {
        context.coordinator.onZoomChanged = onZoomChanged
        context.coordinator.onSingleTap = onSingleTap
        context.coordinator.onPullDown = onPullDown
        if context.coordinator.imageView?.image !== image {
            context.coordinator.imageView?.image = image
            context.coordinator.isResettingZoom = true
            scrollView.setZoomScale(1.0, animated: false)
            context.coordinator.isResettingZoom = false
            context.coordinator.reportZoomStateIfChanged(false)
        }
    }

    static func dismantleUIView(_ uiView: UIScrollView, coordinator: Coordinator) {
        uiView.delegate = nil
        coordinator.pullGesture?.delegate = nil
        coordinator.pullGesture = nil
    }

    final class Coordinator: NSObject, UIScrollViewDelegate, UIGestureRecognizerDelegate {
        weak var scrollView: UIScrollView?
        weak var imageView: UIImageView?
        weak var pullGesture: UIPanGestureRecognizer?
        var onZoomChanged: (Bool) -> Void
        var onSingleTap: () -> Void
        var onPullDown: ((CGFloat, Bool) -> Void)?
        var isResettingZoom = false
        private var lastReportedZoomed = false

        init(onZoomChanged: @escaping (Bool) -> Void, onSingleTap: @escaping () -> Void) {
            self.onZoomChanged = onZoomChanged
            self.onSingleTap = onSingleTap
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            imageView
        }

        func reportZoomStateIfChanged(_ zoomed: Bool) {
            guard zoomed != lastReportedZoomed else { return }
            lastReportedZoomed = zoomed
            let callback = onZoomChanged
            DispatchQueue.main.async {
                callback(zoomed)
            }
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            let zoomed = scrollView.zoomScale > 1.02
            if isResettingZoom {
                reportZoomStateIfChanged(zoomed)
                return
            }
            if zoomed != lastReportedZoomed {
                lastReportedZoomed = zoomed
                let callback = onZoomChanged
                DispatchQueue.main.async {
                    callback(zoomed)
                }
            }
        }

        private var canPull: Bool {
            guard let scrollView else { return false }
            return !scrollView.isZooming && !scrollView.isZoomBouncing &&
                scrollView.zoomScale <= scrollView.minimumZoomScale + 0.01
        }

        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard canPull, let pan = gesture as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: scrollView)
            return velocity.y > abs(velocity.x) * 1.6
        }

        @objc func pull(_ gesture: UIPanGestureRecognizer) {
            let delta = gesture.translation(in: scrollView?.window)
            let vertical = canPull && delta.y > abs(delta.x) * 1.5
            switch gesture.state {
            case .changed: onPullDown?(vertical ? delta.y : 0, false)
            case .ended:
                let fast = delta.y > 38 && gesture.velocity(in: scrollView).y > 750
                onPullDown?(0, vertical && (delta.y >= 105 || fast))
            case .failed, .cancelled: onPullDown?(0, false)
            default: break
            }
        }

        @objc func handleSingleTap() {
            onSingleTap()
        }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard let scrollView, let imageView else { return }
            if scrollView.zoomScale > 1.05 {
                scrollView.setZoomScale(1.0, animated: !UIAccessibility.isReduceMotionEnabled)
            } else {
                var targetScale: CGFloat = 2.5
                var center = gesture.location(in: imageView)
                if scrollView is PhotoScrollView {
                    let size = imageView.bounds.size
                    guard min(size.width, size.height) > 0 else { return }
                    let fill = max(scrollView.bounds.width / size.width, scrollView.bounds.height / size.height)
                    targetScale = min(scrollView.maximumZoomScale, max(targetScale, fill))
                    center.x = min(size.width, max(0, center.x))
                    center.y = min(size.height, max(0, center.y))
                }
                let width = scrollView.bounds.width / targetScale
                let height = scrollView.bounds.height / targetScale
                let rect = CGRect(
                    x: center.x - width / 2,
                    y: center.y - height / 2,
                    width: width,
                    height: height
                )
                scrollView.zoom(to: rect, animated: !UIAccessibility.isReduceMotionEnabled)
            }
        }
    }
}
