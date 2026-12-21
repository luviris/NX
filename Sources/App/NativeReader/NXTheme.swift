import SwiftUI
import UIKit

/// NX 4.0 calibrated visual surfaces designed for long-form editorial reading.
enum NXSurfaceTheme: String, CaseIterable, Codable, Equatable, Sendable {
    case auto = "跟随系统"
    case light = "日光白"
    case paper = "暖纸白"
    case dim = "深灰夜览"
    case oled = "纯黑省电"

    var preferredColorScheme: ColorScheme? {
        switch self {
        case .auto: return nil
        case .light, .paper: return .light
        case .dim, .oled: return .dark
        }
    }

    func resolvedScheme(system: ColorScheme) -> ColorScheme {
        preferredColorScheme ?? system
    }

    var canvasBackground: Color {
        switch self {
        case .auto: return Color(uiColor: .systemBackground)
        case .light: return Color(red: 1.0, green: 1.0, blue: 1.0)
        case .paper: return Color(red: 0.980, green: 0.965, blue: 0.933) // #FAF6EE warm archival paper
        case .dim: return Color(red: 0.082, green: 0.125, blue: 0.169)   // #15202B deep slate
        case .oled: return Color.black                                   // #000000 pure OLED black
        }
    }

    var canvasUIColor: UIColor {
        switch self {
        case .auto: return .systemBackground
        case .light: return .white
        case .paper: return UIColor(red: 0.980, green: 0.965, blue: 0.933, alpha: 1)
        case .dim: return UIColor(red: 0.082, green: 0.125, blue: 0.169, alpha: 1)
        case .oled: return .black
        }
    }

    var elevatedSurface: Color {
        switch self {
        case .auto: return Color(uiColor: .secondarySystemBackground)
        case .light: return Color(red: 0.957, green: 0.961, blue: 0.969)
        case .paper: return Color(red: 0.949, green: 0.925, blue: 0.878) // subtle parchment wash
        case .dim: return Color(red: 0.110, green: 0.161, blue: 0.220)   // #1C2938
        case .oled: return Color(red: 0.067, green: 0.075, blue: 0.086)  // #111316
        }
    }

    var hairlineBorder: Color {
        switch self {
        case .auto: return Color.primary.opacity(0.10)
        case .light: return Color.black.opacity(0.08)
        case .paper: return Color(red: 0.17, green: 0.13, blue: 0.09).opacity(0.11)
        case .dim: return Color.white.opacity(0.10)
        case .oled: return Color.white.opacity(0.13)
        }
    }

    var primaryInk: Color {
        switch self {
        case .paper: return Color(red: 0.137, green: 0.122, blue: 0.102) // #231F1A warm charcoal ink
        case .dim: return Color(red: 0.941, green: 0.957, blue: 0.973)   // #F0F4F8
        case .oled: return Color(red: 0.961, green: 0.961, blue: 0.969)  // #F5F5F7
        default: return Color.primary
        }
    }

    var secondaryInk: Color {
        switch self {
        case .paper: return Color(red: 0.431, green: 0.396, blue: 0.353) // #6E655A warm muted ink
        case .dim: return Color(red: 0.545, green: 0.596, blue: 0.647)   // #8B98A5
        case .oled: return Color(red: 0.557, green: 0.576, blue: 0.600)  // #8E9399
        default: return Color(uiColor: .secondaryLabel)
        }
    }

    var icon: String {
        switch self {
        case .auto: return "circle.lefthalf.filled"
        case .light: return "sun.max.fill"
        case .paper: return "book.pages.fill"
        case .dim: return "moon.stars.fill"
        case .oled: return "moon.fill"
        }
    }
}

enum NXReadingDensity: String, CaseIterable, Codable, Equatable, Sendable {
    case compact = "紧凑"
    case standard = "标准"
    case magazine = "杂志"

    var verticalPadding: CGFloat {
        switch self {
        case .compact: return 9
        case .standard: return 14
        case .magazine: return 18
        }
    }

    var itemSpacing: CGFloat {
        switch self {
        case .compact: return 6
        case .standard: return 8
        case .magazine: return 11
        }
    }

    var avatarAdjustment: Int {
        switch self {
        case .compact: return -4
        case .standard: return 0
        case .magazine: return 4
        }
    }
}

enum NXFontDesign: String, CaseIterable, Codable, Equatable, Sendable {
    case sans = "无衬线"
    case rounded = "圆体"
    case serif = "衬线"

    var swiftUIDesign: Font.Design {
        switch self {
        case .sans: return .default
        case .rounded: return .rounded
        case .serif: return .serif
        }
    }
}

enum NXCardSwipeAction: String, CaseIterable, Codable, Equatable, Sendable {
    case none = "关闭"
    case like = "点赞"
    case bookmark = "X 书签"
    case reply = "回复"
    case watchLater = "稍后看"
    case translate = "翻译"

    var symbol: String {
        switch self {
        case .none: return "slash.circle"
        case .like: return "heart.fill"
        case .bookmark: return "bookmark.fill"
        case .reply: return "arrowshape.turn.up.left.fill"
        case .watchLater: return "clock.fill"
        case .translate: return "globe"
        }
    }

    var uiColor: UIColor {
        switch self {
        case .none: return .systemGray
        case .like: return .systemPink
        case .bookmark: return .systemBlue
        case .reply: return .systemIndigo
        case .watchLater: return .systemOrange
        case .translate: return .systemTeal
        }
    }
}

/// Exportable / importable JSON configuration for NX 4.0 appearance & gesture preferences.
struct NXAppearanceExport: Codable, Equatable {
    var version: Int = 1
    var surface: NXSurfaceTheme
    var density: NXReadingDensity
    var fontDesign: NXFontDesign
    var fontSize: Int
    var lineSpacing: Int
    var avatarSize: Int
    var mediaRadius: Int
    var accent: String
    var zenMode: Bool
    var leadingSwipe: NXCardSwipeAction
    var trailingSwipe: NXCardSwipeAction
    var tabOrder: [String]? = nil
}

// MARK: - App Icon Infinity Mark

/// Vector infinity ribbon matching the app icon mark for crisp rendering across surfaces and scales.
struct NXBrandMarkView: View {
    static let intrinsicSize = CGSize(width: 1080, height: 502)

    private static let colorSpace: CGColorSpace =
        CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    private static let turnPath: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 87, y: 642))
        p.addCurve(to: CGPoint(x: 309, y: 519), control1: CGPoint(x: 87, y: 539), control2: CGPoint(x: 188, y: 469))
        p.addCurve(to: CGPoint(x: 181, y: 642), control1: CGPoint(x: 238, y: 513), control2: CGPoint(x: 181, y: 573))
        p.addCurve(to: CGPoint(x: 309, y: 765), control1: CGPoint(x: 181, y: 711), control2: CGPoint(x: 238, y: 771))
        p.addCurve(to: CGPoint(x: 87, y: 642), control1: CGPoint(x: 188, y: 815), control2: CGPoint(x: 87, y: 745))
        p.closeSubpath()
        return p.copy() ?? p
    }()

    private static let ribbonPath: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 87, y: 642))
        p.addCurve(to: CGPoint(x: 345, y: 391), control1: CGPoint(x: 87, y: 505), control2: CGPoint(x: 206, y: 391))
        p.addCurve(to: CGPoint(x: 735, y: 642), control1: CGPoint(x: 491, y: 391), control2: CGPoint(x: 594, y: 520))
        p.addCurve(to: CGPoint(x: 945, y: 765), control1: CGPoint(x: 796, y: 695), control2: CGPoint(x: 875, y: 752))
        p.addCurve(to: CGPoint(x: 1167, y: 642), control1: CGPoint(x: 1062, y: 787), control2: CGPoint(x: 1167, y: 732))
        p.addCurve(to: CGPoint(x: 909, y: 893), control1: CGPoint(x: 1167, y: 779), control2: CGPoint(x: 1048, y: 893))
        p.addCurve(to: CGPoint(x: 519, y: 642), control1: CGPoint(x: 763, y: 893), control2: CGPoint(x: 660, y: 764))
        p.addCurve(to: CGPoint(x: 309, y: 519), control1: CGPoint(x: 458, y: 589), control2: CGPoint(x: 379, y: 532))
        p.addCurve(to: CGPoint(x: 87, y: 642), control1: CGPoint(x: 192, y: 497), control2: CGPoint(x: 87, y: 552))
        p.closeSubpath()
        return p.copy() ?? p
    }()

    private static func cgColor(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
        let r = CGFloat((hex >> 16) & 0xFF) / 255.0
        let g = CGFloat((hex >> 8) & 0xFF) / 255.0
        let b = CGFloat(hex & 0xFF) / 255.0
        return CGColor(colorSpace: colorSpace, components: [r, g, b, alpha]) ?? UIColor(red: r, green: g, blue: b, alpha: alpha).cgColor
    }

    private static func makeLinearGradient(_ stops: [(CGFloat, UInt32)]) -> CGGradient? {
        let colors = stops.map { cgColor($0.1) } as CFArray
        let locations = stops.map { $0.0 }
        return CGGradient(colorsSpace: colorSpace, colors: colors, locations: locations)
    }

    private static func makeGlowGradient(hex: UInt32, maxAlpha: CGFloat) -> CGGradient? {
        let falloff: [(CGFloat, CGFloat)] = [
            (0.00, 1.00), (0.12, 0.96), (0.25, 0.84), (0.40, 0.64),
            (0.55, 0.40), (0.70, 0.19), (0.85, 0.05), (1.00, 0.00),
        ]
        let colors = falloff.map { cgColor(hex, alpha: maxAlpha * $0.1) } as CFArray
        let locations = falloff.map { $0.0 }
        return CGGradient(colorsSpace: colorSpace, colors: colors, locations: locations)
    }

    private static let turnGradient = makeLinearGradient([
        (0.00, 0x195ECE), (0.39, 0x2884F8), (0.71, 0x35ABFF), (0.89, 0x4BD6FF), (1.00, 0x70F9F0),
    ])
    private static let reverseGradient = makeLinearGradient([
        (0.00, 0x34A8FF), (0.16, 0x49C6FF), (0.28, 0x339DFF), (0.42, 0x236CE0),
        (0.50, 0x1759CF), (0.59, 0x206ADE), (0.74, 0x2A90FD), (0.86, 0x2DA6FF), (1.00, 0x35A8FF),
    ])
    private static let faceGradient = makeLinearGradient([
        (0.00, 0x2685F8), (0.16, 0x2F99FF), (0.31, 0x40B2FF), (0.49, 0x51CEFD),
        (0.63, 0x49E4F3), (0.77, 0x2DE9D9), (0.87, 0x2BE9DB), (1.00, 0x16B9FF),
    ])
    private static let leftLightGradient = makeGlowGradient(hex: 0x9DFFF5, maxAlpha: 0.98)
    private static let rightLightGradient = makeGlowGradient(hex: 0x40CDFF, maxAlpha: 0.82)
    private static let skyGradient = makeGlowGradient(hex: 0x9EFFE5, maxAlpha: 0.93)
    private static let edgeGradient = makeGlowGradient(hex: 0x50D7FF, maxAlpha: 0.59)
    private static let glintGradient = makeGlowGradient(hex: 0x7EFAFF, maxAlpha: 0.39)

    private static func fillLinear(
        _ cg: CGContext, path: CGPath, gradient: CGGradient?, start: CGPoint, end: CGPoint
    ) {
        guard let gradient else { return }
        cg.saveGState()
        cg.addPath(path)
        cg.clip()
        cg.drawLinearGradient(
            gradient, start: start, end: end,
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
        cg.restoreGState()
    }

    private static func fillGlow(
        _ cg: CGContext, path: CGPath, gradient: CGGradient?,
        tx: CGFloat, ty: CGFloat, degrees: CGFloat, sx: CGFloat, sy: CGFloat
    ) {
        guard let gradient else { return }
        cg.saveGState()
        cg.addPath(path)
        cg.clip()
        cg.translateBy(x: tx, y: ty)
        cg.rotate(by: degrees * .pi / 180.0)
        cg.scaleBy(x: sx, y: sy)
        cg.drawRadialGradient(
            gradient, startCenter: .zero, startRadius: 0,
            endCenter: .zero, endRadius: 1, options: [.drawsAfterEndLocation]
        )
        cg.restoreGState()
    }

    static func draw(in cg: CGContext, rect: CGRect) {
        guard rect.width > 0, rect.height > 0 else { return }
        let scale = min(rect.width / intrinsicSize.width, rect.height / intrinsicSize.height)
        cg.saveGState()
        cg.translateBy(x: rect.midX, y: rect.midY)
        cg.scaleBy(x: scale, y: scale)
        cg.translateBy(x: -627, y: -642)

        // Left & right inner turns
        fillLinear(cg, path: turnPath, gradient: turnGradient, start: CGPoint(x: 151, y: 531), end: CGPoint(x: 253, y: 768))
        cg.saveGState()
        cg.translateBy(x: 1254, y: 0)
        cg.scaleBy(x: -1, y: 1)
        fillLinear(cg, path: turnPath, gradient: turnGradient, start: CGPoint(x: 151, y: 531), end: CGPoint(x: 253, y: 768))
        cg.restoreGState()

        // Back diagonal ribbon (top-left -> bottom-right)
        fillLinear(cg, path: ribbonPath, gradient: reverseGradient, start: CGPoint(x: 105, y: 535), end: CGPoint(x: 1149, y: 749))
        fillGlow(cg, path: ribbonPath, gradient: leftLightGradient, tx: 225, ty: 449, degrees: -39, sx: 253, sy: 165)
        fillGlow(cg, path: ribbonPath, gradient: rightLightGradient, tx: 1005, ty: 758, degrees: -22, sx: 245, sy: 145)

        // Front diagonal ribbon (bottom-left -> top-right, vertically mirrored)
        cg.saveGState()
        cg.translateBy(x: 0, y: 1284)
        cg.scaleBy(x: 1, y: -1)
        fillLinear(cg, path: ribbonPath, gradient: faceGradient, start: CGPoint(x: 110, y: 789), end: CGPoint(x: 1144, y: 495))
        fillGlow(cg, path: ribbonPath, gradient: skyGradient, tx: 766, ty: 841, degrees: 34, sx: 326, sy: 126)
        fillGlow(cg, path: ribbonPath, gradient: edgeGradient, tx: 521, ty: 463, degrees: 42, sx: 240, sy: 98)
        fillGlow(cg, path: ribbonPath, gradient: glintGradient, tx: 649, ty: 628, degrees: 36, sx: 282, sy: 126)
        cg.restoreGState()

        cg.restoreGState()
    }

    var body: some View {
        Canvas(opaque: false, colorMode: .nonLinear, rendersAsynchronously: false) { context, size in
            context.withCGContext { cg in
                Self.draw(in: cg, rect: CGRect(origin: .zero, size: size))
            }
        }
        .aspectRatio(Self.intrinsicSize, contentMode: .fit)
    }
}

// MARK: - Editorial Badges

struct NXVerifiedBadge: View {
    let badge: ReaderPost.Author.VerificationBadge
    var size: CGFloat = 14

    var body: some View {
        let icon: String
        let color: Color
        switch badge {
        case .blue:
            icon = "checkmark.seal.fill"
            color = Color(red: 0.114, green: 0.608, blue: 0.941)
        case .gold:
            icon = "checkmark.seal.fill"
            color = Color(red: 0.878, green: 0.651, blue: 0.118)
        case .gray:
            icon = "checkmark.seal.fill"
            color = Color(red: 0.51, green: 0.56, blue: 0.62)
        }
        return Image(systemName: icon)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(color)
            .accessibilityLabel(badge == .gold ? "企业认证" : (badge == .gray ? "机构认证" : "已认证账号"))
    }
}

// MARK: - Subtle Shimmer Skeleton Screens

struct NXShimmerModifier: ViewModifier {
    @State private var phase: CGFloat = -0.8
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if reduceMotion {
            content.opacity(0.65)
        } else {
            content
                .overlay {
                    GeometryReader { geo in
                        LinearGradient(
                            colors: [.clear, Color.primary.opacity(0.08), .clear],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        .frame(width: geo.size.width * 0.7)
                        .offset(x: geo.size.width * phase)
                        .onAppear {
                            withAnimation(.linear(duration: 1.35).repeatForever(autoreverses: false)) {
                                phase = 1.4
                            }
                        }
                    }
                    .clipped()
                }
                .mask(content)
        }
    }
}

struct NXSkeletonCard: View {
    var showMedia: Bool = false
    var surface: NXSurfaceTheme = .auto

    var body: some View {
        HStack(alignment: .top, spacing: ReaderStyle.gutter) {
            Circle()
                .fill(surface.elevatedSurface)
                .frame(width: 42, height: 42)
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(surface.elevatedSurface)
                        .frame(width: 96, height: 13)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(surface.elevatedSurface)
                        .frame(width: 64, height: 11)
                    Spacer()
                }
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(surface.elevatedSurface)
                    .frame(height: 13)
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(surface.elevatedSurface)
                    .frame(maxWidth: 260, minHeight: 13, maxHeight: 13)
                if showMedia {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(surface.elevatedSurface)
                        .aspectRatio(1.72, contentMode: .fit)
                        .padding(.top, 2)
                }
                HStack(spacing: 28) {
                    ForEach(0..<4, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(surface.elevatedSurface)
                            .frame(width: 24, height: 10)
                    }
                    Spacer()
                }
                .padding(.top, 4)
            }
        }
        .padding(.horizontal, ReaderStyle.margin)
        .padding(.vertical, 14)
        .modifier(NXShimmerModifier())
        .accessibilityHidden(true)
    }
}

struct NXSkeletonFeed: View {
    var surface: NXSurfaceTheme = .auto

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                NXSkeletonCard(showMedia: false, surface: surface)
                Divider().padding(.leading, ReaderStyle.margin + 53)
                NXSkeletonCard(showMedia: true, surface: surface)
                Divider().padding(.leading, ReaderStyle.margin + 53)
                NXSkeletonCard(showMedia: false, surface: surface)
                Divider().padding(.leading, ReaderStyle.margin + 53)
                NXSkeletonCard(showMedia: false, surface: surface)
            }
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .background(surface.canvasBackground)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("正在加载时间线")
    }
}

// MARK: - Persistent Floating New Posts Pill with Micro-Avatar Stack

struct NXNewPostsPill: View {
    let count: Int
    let authors: [ReaderPost.Author]
    let tint: Color
    let onTint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if !authors.isEmpty {
                    HStack(spacing: -7) {
                        ForEach(Array(authors.prefix(3).enumerated()), id: \.offset) { idx, author in
                            ReaderAvatar(handle: author.handle, size: 22, url: author.avatarURL)
                                .overlay(Circle().stroke(tint, lineWidth: 1.5))
                                .zIndex(Double(3 - idx))
                        }
                    }
                }
                Image(systemName: "arrow.up")
                    .font(.caption.weight(.bold))
                Text("\(count) 条新动态")
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
            }
            .foregroundStyle(onTint)
            .padding(.leading, authors.isEmpty ? 14 : 9)
            .padding(.trailing, 15)
            .frame(minHeight: 38)
            .background(tint, in: Capsule())
            .shadow(color: tint.opacity(0.32), radius: 10, y: 4)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(count) 条新动态，轻点跳转到最旧一条未读帖")
        .accessibilityIdentifier("reader.newPostsPill")
    }
}

// MARK: - Gap Fill Separator Card

struct NXGapFillBanner: View {
    let loading: Bool
    let tint: Color
    let surface: NXSurfaceTheme
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if loading {
                    ProgressView().controlSize(.small).tint(tint)
                    Text("正在加载中间遗漏帖子…")
                } else {
                    Image(systemName: "ellipsis.circle.fill")
                        .foregroundStyle(tint)
                    Text("加载中间遗漏帖子")
                        .foregroundStyle(tint)
                }
            }
            .font(.subheadline.weight(.medium))
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(surface.elevatedSurface.opacity(0.75))
            .overlay(alignment: .top) { Divider() }
            .overlay(alignment: .bottom) { Divider() }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(loading)
        .accessibilityIdentifier("reader.gapFill")
    }
}

// MARK: - Editorial Post Share Image Card Renderer

struct NXShareablePostCardView: View {
    let post: ReaderPost
    let quoted: ReaderPost?
    let surface: NXSurfaceTheme
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ReaderAvatar(handle: post.author.handle, size: 46, url: post.author.avatarURL)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(post.author.name)
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(surface.primaryInk)
                        if let badge = post.author.verified {
                            NXVerifiedBadge(badge: badge, size: 14)
                        }
                    }
                    Text("@\(post.author.handle)")
                        .font(.system(size: 13))
                        .foregroundStyle(surface.secondaryInk)
                }
                Spacer()
                Text("NX")
                    .font(.system(size: 12, weight: .black, design: .rounded))
                    .foregroundStyle(tint)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(tint.opacity(0.14), in: Capsule())
            }

            let rawBody = post.readingText.isEmpty ? post.text : post.readingText
            let truncated = rawBody.count > 1200
            let displayBody = truncated ? (String(rawBody.prefix(1200)) + "…") : rawBody
            Text(displayBody)
                .font(.system(size: 16))
                .lineSpacing(5)
                .lineLimit(28)
                .foregroundStyle(surface.primaryInk)
                .fixedSize(horizontal: false, vertical: true)

            if let quoted {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 5) {
                        Text(quoted.author.name).font(.system(size: 13, weight: .semibold))
                        Text("@\(quoted.author.handle)").font(.system(size: 12)).foregroundStyle(surface.secondaryInk)
                    }
                    Text(quoted.readingText.isEmpty ? quoted.text : quoted.readingText)
                        .font(.system(size: 13))
                        .foregroundStyle(surface.secondaryInk)
                        .lineLimit(4)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(surface.elevatedSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            HStack {
                if let date = post.displayDate {
                    Text(date.formatted(date: .abbreviated, time: .shortened))
                        .font(.system(size: 12))
                        .foregroundStyle(surface.secondaryInk)
                }
                Spacer()
                if let likes = post.likeCount, likes > 0 {
                    Label(ReaderPost.shortCount(likes), systemImage: "heart")
                        .font(.system(size: 12))
                        .foregroundStyle(surface.secondaryInk)
                }
            }
            .padding(.top, 4)
        }
        .padding(22)
        .frame(width: 390, alignment: .leading)
        .background(surface.canvasBackground)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(surface.hairlineBorder, lineWidth: 1)
        )
        .padding(16)
        .background(surface.elevatedSurface)
    }

    @MainActor
    static func renderImage(post: ReaderPost, quoted: ReaderPost?, surface: NXSurfaceTheme, tint: Color) -> UIImage? {
        let view = NXShareablePostCardView(post: post, quoted: quoted, surface: surface, tint: tint)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2.0
        return renderer.uiImage
    }
}

// MARK: - Author Quick Peek Sheet (Long-Press Avatar)

struct NXAuthorQuickPeekSheet: View {
    let author: ReaderPost.Author
    @ObservedObject var store: ReaderStore
    let actions: ReaderActions
    let openProfile: () -> Void
    @Environment(\.dismiss) private var dismiss

    private var sectionKey: ReaderSection { .profile(author.handle, tab: .posts) }
    private var state: ReaderSectionState? { store.sections[sectionKey] }
    private var details: ReaderProfileDetails? { state?.profileDetails }
    private var resolvedAuthor: ReaderPost.Author { state?.profile ?? author }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    ReaderAvatar(handle: resolvedAuthor.handle, size: 60, url: resolvedAuthor.avatarURL)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            Text(resolvedAuthor.name)
                                .font(.title3.bold())
                                .lineLimit(1)
                            if let badge = resolvedAuthor.verified {
                                NXVerifiedBadge(badge: badge, size: 15)
                            }
                            if resolvedAuthor.isProtected {
                                Image(systemName: "lock.fill")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        HStack(spacing: 6) {
                            Text("@\(resolvedAuthor.handle)")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            if details?.followedBy == true {
                                Text("关注了你")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                            }
                        }
                    }
                    Spacer()
                }

                if let bio = details?.biography {
                    Text(bio)
                        .font(.subheadline)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                } else if state?.loading == true {
                    ProgressView().controlSize(.small)
                }

                if let details, details.following != nil || details.followers != nil {
                    HStack(spacing: 18) {
                        if let following = details.following {
                            HStack(spacing: 4) {
                                Text(ReaderPost.shortCount(following).isEmpty ? "0" : ReaderPost.shortCount(following))
                                    .fontWeight(.semibold).monospacedDigit()
                                Text("正在关注").foregroundStyle(.secondary)
                            }
                        }
                        if let followers = details.followers {
                            HStack(spacing: 4) {
                                Text(ReaderPost.shortCount(followers).isEmpty ? "0" : ReaderPost.shortCount(followers))
                                    .fontWeight(.semibold).monospacedDigit()
                                Text("关注者").foregroundStyle(.secondary)
                            }
                        }
                    }
                    .font(.subheadline)
                }

                HStack(spacing: 10) {
                    if let uid = resolvedAuthor.userID, ReaderMutation.validID(uid),
                       let isFollowing = details?.isFollowing {
                        Button {
                            Task {
                                _ = await store.toggleFollowOptimistic(
                                    userID: uid,
                                    handle: resolvedAuthor.handle,
                                    currentlyFollowing: isFollowing
                                )
                            }
                        } label: {
                            Text(isFollowing ? "正在关注" : "关注")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 40)
                        }
                        .buttonStyle(.bordered)
                        .tint(isFollowing ? .secondary : actions.style.tint)
                    }
                    Button {
                        dismiss()
                        openProfile()
                    } label: {
                        Text("查看完整主页")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 40)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(actions.style.tint)
                }
                .padding(.top, 4)

                Spacer(minLength: 0)
            }
            .padding(20)
            .navigationTitle("作者速览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .presentationDetents([.height(310), .medium])
        .presentationDragIndicator(.visible)
        .task {
            if store.canBrowse, store.sections[sectionKey] == nil {
                await store.browse(sectionKey, initial: true)
            }
        }
    }
}

// MARK: - Free Text Selection Sheet

struct NXTextSelectionSheet: View {
    let text: String
    let authorHandle: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(text)
                    .font(.body)
                    .lineSpacing(6)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
            }
            .navigationTitle("划选文字 · @\(authorHandle)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("复制全文") {
                        UIPasteboard.general.string = text
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
