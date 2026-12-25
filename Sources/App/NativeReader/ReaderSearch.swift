import SwiftUI

private enum ReaderSearchTab: String, CaseIterable {
    case accounts = "账号", latest = "最新", top = "热门"

    func section(for term: String) -> ReaderSection {
        switch self {
        case .accounts: return .accounts(term)
        case .latest: return .search(term)
        case .top: return .search(term, order: .top)
        }
    }
}

struct ReaderAccountRow: View {
    let author: ReaderPost.Author
    let open: () -> Void
    var search: (() -> Void)?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 0) {
            Button(action: open) {
                HStack(spacing: ReaderStyle.gutter) {
                    ReaderAvatar(handle: author.handle, size: 44, url: author.avatarURL)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 4) {
                            Text(author.name).font(.body.weight(.semibold)).lineLimit(2)
                            if let badge = author.verified {
                                NXVerifiedBadge(badge: badge, size: 13)
                            }
                            if author.isProtected {
                                Image(systemName: "lock.fill").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        Text("@" + author.handle).font(.subheadline).foregroundStyle(.secondary)
                            .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                    }
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 4)
                    if search == nil {
                        Image(systemName: "chevron.right").font(.footnote.weight(.medium)).foregroundStyle(.tertiary)
                    }
                }
                .padding(.vertical, 12).contentShape(Rectangle())
            }
            .accessibilityHint("查看个人主页")
            if let search {
                Button(action: search) {
                    Image(systemName: "magnifyingglass").font(.body.weight(.medium)).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .foregroundStyle(.tint).frame(width: 44, height: 44).contentShape(Rectangle())
                }.accessibilityLabel("搜索 @" + author.handle)
            }
        }
        .padding(.horizontal, ReaderStyle.margin).buttonStyle(.plain)
    }
}

struct ReaderSearch: View {
    @ObservedObject var store: ReaderStore
    let actions: ReaderActions
    var initialQuery: String? = nil
    var active: Bool = true
    @State private var query = ""
    @State private var submitted = ""
    @State private var tab = ReaderSearchTab.accounts
    @State private var initializedQuery = false
    @State private var confirmClear = false
    @State private var scrollRequest = 0
    @FocusState private var focused: Bool

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// Keep displaying current results while the user modifies the input text (no flicker!)
    /// until they explicitly clear the query or submit a new search.
    private var showingResults: Bool { !submitted.isEmpty }
    private var exploreState: ReaderSectionState? { store.sections[.explore] }

    private func submit(_ text: String) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        if let parsedURL = URL(string: value),
           let scheme = parsedURL.scheme?.lowercased(),
           (scheme == "http" || scheme == "https"),
           parsedURL.host?.isEmpty == false {
            focused = false
            if let route = ReaderXRoute.parse(parsedURL) {
                switch route {
                case .post(let id):
                    query = ""
                    submitted = ""
                    actions.open(id)
                    return
                case .author(let handle):
                    if let openAuthor = actions.openAuthor {
                        query = ""
                        submitted = ""
                        openAuthor(handle)
                        return
                    }
                case .search(let extracted):
                    query = extracted
                    submitted = extracted
                    store.rememberSearch(extracted)
                    if store.canBrowse { run(tab.section(for: extracted)) }
                    return
                }
            }
            if let openExternalURL = actions.openExternalURL {
                query = ""
                submitted = ""
                openExternalURL(parsedURL)
                return
            }
        }
        focused = false
        query = value
        submitted = value
        store.rememberSearch(value)
        if store.canBrowse { run(tab.section(for: value)) }
    }

    private func run(_ section: ReaderSection, initial: Bool = false) {
        scrollRequest += 1
        Task { await store.browse(section, initial: initial) }
    }

    var body: some View {
        VStack(spacing: 0) {
            searchField
            if store.canBrowse {
                if showingResults {
                    ReaderFilterBar(items: ReaderSearchTab.allCases.map { ($0, nxL($0.rawValue)) }, selection: $tab)
                        .nxOnChange(of: tab) { _, new in
                            if showingResults { run(new.section(for: submitted), initial: true) }
                        }
                    let section = tab.section(for: submitted)
                    ReaderLivePage(store: store, actions: actions, section: section,
                                   active: false, scrollRequest: scrollRequest)
                        .id(section)
                } else {
                    landing
                }
            } else if term.isEmpty {
                landing
            } else {
                localResults
            }
        }
        .frame(maxWidth: 720).frame(maxWidth: .infinity)
        .background(actions.style.surface.canvasBackground)
        .navigationTitle("探索与搜索")
        .scrollDismissesKeyboard(.immediately)
        .confirmationDialog("清空搜索历史？", isPresented: $confirmClear) {
            Button("清空历史", role: .destructive) { store.clearSearches() }
            Button("取消", role: .cancel) {}
        }
        .task(id: initialQuery) {
            guard !initializedQuery, let initial = initialQuery?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !initial.isEmpty else { return }
            initializedQuery = true
            tab = .latest
            submit(initial)
        }
        .task(id: active) {
            guard active, store.canBrowse, store.sections[.explore] == nil else { return }
            await store.browse(.explore, initial: true)
        }
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                TextField(store.canBrowse ? "搜索账号、话题或帖子" : "搜索离线内容", text: $query)
                    .focused($focused).autocorrectionDisabled().textInputAutocapitalization(.never)
                    .submitLabel(.search).onSubmit { submit(term) }
                    .nxOnChange(of: query) { _, next in
                        if next.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            submitted = ""
                        }
                    }
                    .accessibilityIdentifier("reader.searchField")
                if !query.isEmpty {
                    Button {
                        query = ""
                        submitted = ""
                        focused = true
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }.accessibilityLabel("清空搜索")
                }
            }
            .padding(.leading, 14).frame(minHeight: 42)
            .background(actions.style.surface.elevatedSurface, in: Capsule())
            Button {
                if term.isEmpty { focused = false; submitted = "" } else { submit(term) }
            } label: {
                Text(term.isEmpty && focused ? "取消" : "搜索")
                    .font(.callout.weight(.semibold)).fixedSize().frame(minWidth: 44, minHeight: 42)
            }
            .disabled(term.isEmpty && !focused)
            .accessibilityIdentifier("reader.searchSubmit")
        }
        .padding(.horizontal, ReaderStyle.margin).padding(.vertical, 8)
    }

    private var landing: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if !term.isEmpty {
                    Button { submit(term) } label: {
                        Label("搜索「\(term)」", systemImage: "magnifyingglass")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(actions.style.tint)
                            .lineLimit(2).frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
                            .multilineTextAlignment(.leading).contentShape(Rectangle())
                    }.padding(.horizontal, ReaderStyle.margin)
                    Divider().padding(.leading, ReaderStyle.margin)
                }

                let recent = store.recentSearches.filter { term.isEmpty || $0.localizedStandardContains(term) }
                if !recent.isEmpty { history(recent) }

                if store.canBrowse, term.isEmpty {
                    trendsSection
                }

                if store.canBrowse {
                    let authors = store.suggestedAuthors.filter {
                        term.isEmpty || $0.name.localizedStandardContains(term)
                            || ("@" + $0.handle).localizedStandardContains(term)
                    }
                    if !authors.isEmpty {
                        Text("时间线作者").font(.headline).accessibilityAddTraits(.isHeader)
                            .padding(.horizontal, ReaderStyle.margin).padding(.top, 20).padding(.bottom, 4)
                        ForEach(authors, id: \.handle) { author in
                            ReaderAccountRow(author: author, open: {
                                focused = false
                                actions.openAuthor?(author.handle)
                            }, search: { submit(author.handle) })
                            Divider().padding(.leading, ReaderStyle.margin + 44 + ReaderStyle.gutter)
                        }
                    } else if recent.isEmpty && (exploreState?.trends.isEmpty ?? true) && term.isEmpty {
                        NXUnavailableView("搜索 X", systemImage: "magnifyingglass",
                            description: Text("输入用户名或关键词，查看账号、最新帖子和热门帖子。"))
                    }
                } else {
                    Text("探索离线帖子").font(.headline).padding(.horizontal).padding(.top, 20)
                    ForEach(["帆船", "阅览室", "电影", "手记", "@suhe"], id: \.self) { word in
                        Button { submit(word) } label: {
                            Label(word, systemImage: "magnifyingglass")
                                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading).contentShape(Rectangle())
                        }.padding(.horizontal)
                    }
                }
            }
        }
        .refreshable {
            if store.canBrowse {
                await Task { await store.browse(.explore) }.value
            }
        }
    }

    @ViewBuilder private var trendsSection: some View {
        let trends = exploreState?.trends ?? []
        if exploreState?.loading == true && trends.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("正在流行 · 探索趋势").font(.headline)
                    .padding(.horizontal, ReaderStyle.margin).padding(.top, 16)
                ForEach(0..<4, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: 8)
                        .fill(actions.style.surface.elevatedSurface)
                        .frame(height: 40)
                        .padding(.horizontal, ReaderStyle.margin)
                        .modifier(NXShimmerModifier())
                }
            }
        } else if !trends.isEmpty {
            HStack {
                Label("正在流行 · 趋势", systemImage: "flame.fill")
                    .font(.headline)
                    .foregroundStyle(actions.style.surface.primaryInk)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    Task { await store.browse(.explore) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 36, height: 36)
                }
                .accessibilityLabel("刷新趋势")
            }
            .padding(.horizontal, ReaderStyle.margin).padding(.top, 14).padding(.bottom, 4)

            ForEach(Array(trends.prefix(12).enumerated()), id: \.element.id) { idx, trend in
                Button {
                    tab = .top
                    submit(trend.query)
                } label: {
                    HStack(spacing: 12) {
                        Text("\(idx + 1)")
                            .font(.footnote.weight(.bold)).monospacedDigit()
                            .foregroundStyle(idx < 3 ? actions.style.tint : .secondary)
                            .frame(width: 22, alignment: .center)
                        VStack(alignment: .leading, spacing: 2) {
                            if let cat = trend.category, !cat.isEmpty {
                                Text(cat).font(.caption2).foregroundStyle(.secondary)
                            }
                            Text(trend.name)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(actions.style.surface.primaryInk)
                                .lineLimit(2)
                            if let count = trend.tweetCountText, !count.isEmpty {
                                Text(count).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "arrow.up.right")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, ReaderStyle.margin)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Divider().padding(.leading, ReaderStyle.margin + 34)
            }
        }
    }

    @ViewBuilder private func history(_ recent: [String]) -> some View {
        HStack {
            Text("最近搜索").font(.headline).accessibilityAddTraits(.isHeader)
            Spacer()
            if term.isEmpty {
                Button("清空") { confirmClear = true }.font(.subheadline).frame(minWidth: 44, minHeight: 44)
            }
        }
        .padding(.horizontal, ReaderStyle.margin).padding(.top, 8)
        ForEach(recent, id: \.self) { value in
            HStack(spacing: 0) {
                Button { submit(value) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "clock").foregroundStyle(.secondary)
                        Text(value).lineLimit(1)
                        Spacer()
                    }
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                Button { store.removeSearch(value) } label: {
                    Image(systemName: "xmark").font(.footnote).foregroundStyle(.secondary)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }.accessibilityLabel("删除搜索记录 " + value)
            }
            .buttonStyle(.plain).padding(.horizontal, ReaderStyle.margin)
        }
        Divider().padding(.leading, ReaderStyle.margin)
    }

    private var localResults: some View {
        let results = store.search(term)
        return ScrollView {
            if results.isEmpty {
                NXSearchUnavailableView(text: term)
            } else {
                Text("本地找到 \(results.count) 条帖子").font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal).padding(.top, 10)
                ReaderResults(store: store, actions: actions, posts: results).id(term)
            }
        }
    }
}
