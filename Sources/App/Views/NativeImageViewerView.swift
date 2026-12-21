import SwiftUI
import UIKit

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
