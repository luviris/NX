import SwiftUI
import UIKit

/// Shared iOS 16.0+ compatibility shims that preserve native iOS 16.4+ / 17.0+ APIs on newer systems.
/// Intentionally keeps zero WebKit dependency so NativeReader targets can compile independently.

extension View {
    @ViewBuilder
    func nxOnChange<V: Equatable>(
        of value: V,
        initial: Bool = false,
        _ action: @escaping (_ oldValue: V, _ newValue: V) -> Void
    ) -> some View {
        if #available(iOS 17.0, *) {
            self.onChange(of: value, initial: initial, action)
        } else {
            self.modifier(NXLegacyOnChangeModifier(value: value, initial: initial, action: action))
        }
    }

    @ViewBuilder
    func nxPresentationCornerRadius(_ radius: CGFloat?) -> some View {
        if #available(iOS 16.4, *) {
            self.presentationCornerRadius(radius)
        } else {
            self
        }
    }

    @ViewBuilder
    func nxPresentationBackgroundClear() -> some View {
        if #available(iOS 16.4, *) {
            self.presentationBackground(.clear)
        } else {
            self.background(NXLegacyClearBackground())
        }
    }

    @ViewBuilder
    func nxScrollBounceBehaviorAlways() -> some View {
        if #available(iOS 16.4, *) {
            self.scrollBounceBehavior(.always)
        } else {
            self
        }
    }

    @ViewBuilder
    func nxSelectionFeedback<T: Equatable>(trigger: T) -> some View {
        if #available(iOS 17.0, *) {
            self.sensoryFeedback(.selection, trigger: trigger)
        } else {
            self.nxOnChange(of: trigger) { _, _ in
                let generator = UISelectionFeedbackGenerator()
                generator.selectionChanged()
            }
        }
    }

    @ViewBuilder
    func nxSymbolBounce<T: Equatable>(value: T) -> some View {
        if #available(iOS 17.0, *) {
            self.symbolEffect(.bounce, value: value)
        } else {
            self
        }
    }
}

private struct NXLegacyOnChangeModifier<V: Equatable>: ViewModifier {
    let value: V
    let initial: Bool
    let action: (V, V) -> Void
    @State private var previous: V
    @State private var didFireInitial = false

    init(value: V, initial: Bool, action: @escaping (V, V) -> Void) {
        self.value = value
        self.initial = initial
        self.action = action
        _previous = State(initialValue: value)
    }

    func body(content: Content) -> some View {
        content
            .onAppear {
                if initial && !didFireInitial {
                    didFireInitial = true
                    previous = value
                    action(value, value)
                }
            }
            .onChange(of: value) { newValue in
                didFireInitial = true
                let oldValue = previous
                previous = newValue
                action(oldValue, newValue)
            }
    }
}

private struct NXLegacyClearBackground: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let view = ClearBackgroundHostView()
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        (uiView as? ClearBackgroundHostView)?.clearHostBackground()
    }

    private final class ClearBackgroundHostView: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            clearHostBackground()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            clearHostBackground()
        }

        func clearHostBackground() {
            if let parent = superview, !(parent is UIWindow) {
                parent.backgroundColor = .clear
            }
            if let host = superview?.superview, !(host is UIWindow) {
                host.backgroundColor = .clear
            }
        }
    }
}

private struct NXUnavailableLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: 10) {
            configuration.icon
                .font(.system(size: 40, weight: .regular))
                .foregroundStyle(.secondary)
            configuration.title
                .font(.title3.weight(.semibold))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
        }
    }
}

struct NXUnavailableView<LabelContent: View, DescriptionContent: View, ActionsContent: View>: View {
    private let label: () -> LabelContent
    private let description: () -> DescriptionContent
    private let actions: () -> ActionsContent

    init(
        @ViewBuilder label: @escaping () -> LabelContent,
        @ViewBuilder description: @escaping () -> DescriptionContent = { EmptyView() },
        @ViewBuilder actions: @escaping () -> ActionsContent = { EmptyView() }
    ) {
        self.label = label
        self.description = description
        self.actions = actions
    }

    var body: some View {
        if #available(iOS 17.0, *) {
            ContentUnavailableView(label: label, description: description, actions: actions)
        } else {
            VStack(spacing: 10) {
                label()
                    .labelStyle(NXUnavailableLabelStyle())
                description()
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                actions()
                    .padding(.top, 4)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

extension NXUnavailableView where LabelContent == Label<Text, Image>, DescriptionContent == Text?, ActionsContent == EmptyView {
    init(_ titleKey: LocalizedStringKey, systemImage: String, description: Text? = nil) {
        self.init(
            label: { Label(titleKey, systemImage: systemImage) },
            description: { description },
            actions: { EmptyView() }
        )
    }

    init<S: StringProtocol>(_ title: S, systemImage: String, description: Text? = nil) {
        let titleString = String(title)
        self.init(
            label: { Label(titleString, systemImage: systemImage) },
            description: { description },
            actions: { EmptyView() }
        )
    }
}

struct NXSearchUnavailableView: View {
    let text: String

    var body: some View {
        if #available(iOS 17.0, *) {
            ContentUnavailableView.search(text: text)
        } else {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                NXUnavailableView(
                    "没有结果",
                    systemImage: "magnifyingglass",
                    description: Text("请检查拼写或尝试其他关键词。")
                )
            } else {
                NXUnavailableView(
                    "没有找到“\(trimmed)”的结果",
                    systemImage: "magnifyingglass",
                    description: Text("请检查拼写或尝试其他关键词。")
                )
            }
        }
    }
}
