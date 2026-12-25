import SwiftUI
import UIKit

/// UIKit owns scrolling, reuse and the refresh gesture. A cell hosts a native SwiftUI card.
struct ReaderList: UIViewControllerRepresentable {
    @ObservedObject var store: ReaderStore
    let actions: ReaderActions
    let column: ReaderLane
    let scrollRequest: Int
    var scrollTargetID: String? = nil
    var keyboardFocusedEntryID: String? = nil
    var onUserScrollBegan: (() -> Void)? = nil
    var onScrollCollapse: ((Bool) -> Void)? = nil

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller(style: .plain)
        controller.column = column
        controller.lastScrollRequest = scrollRequest
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.onScrollCollapse = onScrollCollapse
        controller.onUserScrollBegan = onUserScrollBegan
        controller.keyboardFocusedEntryID = keyboardFocusedEntryID
        controller.scheduleUpdateFromSwiftUI(store, actions: actions, scrollRequest: scrollRequest, scrollTargetID: scrollTargetID)
    }

    @MainActor
    final class Controller: UITableViewController, UITableViewDataSourcePrefetching {
        enum DiffOperation: Equatable {
            case sameOrder
            case appended(Range<Int>)
            case prepended(Int)
            case reload
        }

        static func diffOperation(previousIDs: [String], nextIDs: [String]) -> DiffOperation {
            if previousIDs.count == nextIDs.count && previousIDs == nextIDs {
                return .sameOrder
            }
            if !previousIDs.isEmpty && nextIDs.count > previousIDs.count {
                if nextIDs.starts(with: previousIDs) {
                    return .appended(previousIDs.count..<nextIDs.count)
                }
                let delta = nextIDs.count - previousIDs.count
                if nextIDs.dropFirst(delta).elementsEqual(previousIDs) {
                    return .prepended(delta)
                }
            }
            return .reload
        }

        static func separatorInsets(forWidth width: CGFloat, textInset: CGFloat, trailingMargin: CGFloat,
                                    maxColumnWidth: CGFloat = 720) -> UIEdgeInsets {
            let gutter = max(0, (width - maxColumnWidth) / 2)
            return UIEdgeInsets(top: 0, left: gutter + textInset, bottom: 0, right: gutter + trailingMargin)
        }

        private struct Row: Equatable {
            let entry: ReaderEntry
            let post: ReaderPost
            let quoted: ReaderPost?
            let saved: Bool
            let translation: ReaderTranslationState?
            let translationHidden: Bool
            let collapsedReason: String?
            let hasGap: Bool
            let loadingGap: Bool
            let keyboardFocused: Bool
        }
        private static let maxCachedHeights = 400
        private static let readableColumnMaxWidth: CGFloat = 720

        fileprivate var column = ReaderLane.following
        fileprivate var onScrollCollapse: ((Bool) -> Void)?
        fileprivate var onUserScrollBegan: (() -> Void)?
        fileprivate var keyboardFocusedEntryID: String?
        private var appliedFocusedEntryID: String?
        private var rows = [Row]()
        private var heights = [String: CGFloat]()
        private var lastWidth: CGFloat = 0
        private var lastDragOffsetY: CGFloat = 0
        private var isHeaderCollapsed = false
        private var returnAnchor: ReaderPosition?
        private var appliedStorePosition: ReaderPosition?
        fileprivate var lastScrollRequest = 0
        private var appeared = false
        private var isAppearing = false
        private var saveTask: Task<Void, Never>?
        private var saveDeadline: CFAbsoluteTime = 0
        private var isProgrammaticScrolling = false
        private weak var store: ReaderStore?
        private var actions: ReaderActions?
        private var appliedStyle: ReaderStyle?
        private let footer = UIButton(type: .system)
        private let footerFallbackButton = UIButton(type: .system)
        private let footerContainer = UIStackView()
        private var displayingNewRows = false
        private var displayedSession: UUID?
        private var appliedRevision: UInt64?
        private var moving = false
        private var isSwipeEditing = false
        private var deferredUpdate: (ReaderActions, Int, String?)?
        private var pendingSwiftUIUpdate: (ReaderStore, ReaderActions, Int, String?)?
        private var scheduledSwiftUIFlush = false
        private var queuedCursor: String?
        private var lastPrefetchAt: CFAbsoluteTime = 0

        deinit {
            saveTask?.cancel()
        }

        private var isNetworkLane: Bool {
            column == .following || column == .recommended
        }

        override func viewDidLoad() {
            super.viewDidLoad()
            tableView.accessibilityIdentifier = column == .following ? "reader.timeline" : "reader." + column.rawValue
            tableView.register(UITableViewCell.self, forCellReuseIdentifier: "post")
            tableView.prefetchDataSource = self
            tableView.allowsSelection = false
            tableView.rowHeight = UITableView.automaticDimension
            tableView.estimatedRowHeight = 220
            tableView.separatorColor = .label.withAlphaComponent(0.1)
            tableView.backgroundColor = actions?.style.surface.canvasUIColor ?? .systemBackground
            tableView.scrollsToTop = false
            NotificationCenter.default.addObserver(self, selector: #selector(savePosition),
                                                   name: UIApplication.willResignActiveNotification, object: nil)
            NotificationCenter.default.addObserver(self, selector: #selector(handleMemoryWarning),
                                                   name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
            guard isNetworkLane else { return }
            refreshControl = UIRefreshControl()
            refreshControl?.addTarget(self, action: #selector(refresh), for: .valueChanged)
            footer.accessibilityIdentifier = "reader.footer"
            footer.titleLabel?.font = .preferredFont(forTextStyle: .subheadline)
            footer.titleLabel?.adjustsFontForContentSizeCategory = true
            footer.addTarget(self, action: #selector(loadMore), for: .touchUpInside)

            footerFallbackButton.accessibilityIdentifier = "reader.footer.webFallback"
            footerFallbackButton.titleLabel?.font = .preferredFont(forTextStyle: .footnote)
            footerFallbackButton.titleLabel?.adjustsFontForContentSizeCategory = true
            footerFallbackButton.setTitle(nxL("临时用网页版打开"), for: .normal)
            footerFallbackButton.addTarget(self, action: #selector(openFooterWebFallback), for: .touchUpInside)
            footerFallbackButton.isHidden = true

            footerContainer.axis = .vertical
            footerContainer.alignment = .center
            footerContainer.distribution = .fillEqually
            footerContainer.frame = CGRect(x: 0, y: 0, width: tableView.bounds.width, height: 62)
            footerContainer.addArrangedSubview(footer)
            footerContainer.addArrangedSubview(footerFallbackButton)
            tableView.tableFooterView = footerContainer
        }

        @objc private func handleMemoryWarning() {
            let visibleIDs = Set((tableView.indexPathsForVisibleRows ?? []).compactMap {
                rows.indices.contains($0.row) ? rows[$0.row].entry.id : nil
            })
            heights = heights.filter { visibleIDs.contains($0.key) }
        }

        private func syncScrollsToTop() {
            let active = appeared && (!isNetworkLane || store?.lane == column)
            if tableView.scrollsToTop != active {
                tableView.scrollsToTop = active
            }
        }

        private func updateSeparatorInsets() {
            guard let style = actions?.style else { return }
            let inset = Self.separatorInsets(
                forWidth: tableView.bounds.width,
                textInset: style.textInset,
                trailingMargin: ReaderStyle.margin,
                maxColumnWidth: Self.readableColumnMaxWidth
            )
            if tableView.separatorInset != inset {
                tableView.separatorInset = inset
            }
        }

        private func rescueVoiceOverFocus(for entryID: String?) {
            guard UIAccessibility.isVoiceOverRunning else { return }
            let targetRow: Int?
            if let entryID, let idx = rows.firstIndex(where: { $0.entry.id == entryID }) {
                targetRow = idx
            } else {
                targetRow = tableView.indexPathsForVisibleRows?.sorted().first?.row
            }
            guard let row = targetRow,
                  let cell = tableView.cellForRow(at: IndexPath(row: row, section: 0)) else { return }
            UIAccessibility.post(notification: .layoutChanged, argument: cell)
        }

        private var anchor: ReaderPosition? {
            let top = tableView.contentOffset.y + tableView.adjustedContentInset.top
            // Ignore a trailing separator or subpixel rounding at a row boundary.
            let edge = top + 1 / max(1, tableView.traitCollection.displayScale)
            guard let index = tableView.indexPathsForVisibleRows?.sorted().first(where: {
                rows.indices.contains($0.row) && tableView.rectForRow(at: $0).maxY > edge
            }) else { return nil }
            let entry = rows[index.row].entry
            let live = isNetworkLane && store?.isLive == true
            let depth = live ? store?.state(for: column).depth(at: index.row) : nil
            return ReaderPosition(id: entry.id, y: max(0, top - tableView.rectForRow(at: index).minY),
                                  page: depth, postID: live ? entry.postID : nil)
        }

        @discardableResult
        private func restore(_ anchor: ReaderPosition) -> Bool {
            guard isViewLoaded, tableView.window != nil, tableView.bounds.height > 0,
                  let row = rows.firstIndex(where: { $0.entry.id == anchor.id }),
                  tableView.numberOfRows(inSection: 0) == rows.count,
                  row < tableView.numberOfRows(inSection: 0) else { return false }
            let index = IndexPath(row: row, section: 0)
            let inset = tableView.adjustedContentInset
            // Resolve new self-sizing rows before computing the final offset.
            if tableView.cellForRow(at: index) == nil {
                tableView.scrollToRow(at: index, at: .top, animated: false)
                tableView.layoutIfNeeded()
            }
            let rect = tableView.rectForRow(at: index)
            let target = rect.minY + min(anchor.y, max(0, rect.height - 1)) - inset.top
            let end = tableView.contentSize.height - tableView.bounds.height + inset.bottom
            tableView.setContentOffset(CGPoint(x: 0, y: max(-inset.top, min(target, end))), animated: false)
            return true
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            if parent != nil, let style = appliedStyle {
                applyLegacyTraitOverrides(for: style, previous: nil)
            }
        }

        private func applyLegacyTraitOverrides(for style: ReaderStyle, previous: ReaderStyle?) {
            if #available(iOS 17.0, *) { return }
            if previous?.scheme != style.scheme {
                overrideUserInterfaceStyle = UIUserInterfaceStyle(style.scheme)
            }
            if let parent,
               previous == nil
                || previous?.scheme != style.scheme
                || previous?.contrast != style.contrast
                || previous?.typeSize != style.typeSize {
                let traits = UITraitCollection(traitsFrom: [
                    UITraitCollection(userInterfaceStyle: UIUserInterfaceStyle(style.scheme)),
                    UITraitCollection(accessibilityContrast: UIAccessibilityContrast(style.contrast)),
                    UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(style.typeSize))
                ])
                parent.setOverrideTraitCollection(traits, forChild: self)
            }
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            isAppearing = true
            flushPendingSwiftUIUpdateIfVisible()
        }

        override func viewWillDisappear(_ animated: Bool) {
            stopHiddenMovie(leaving: true)
            if moving {
                moving = false
                isProgrammaticScrolling = false
                store?.setScrolling(false, in: column)
            }
            isSwipeEditing = false
            savePosition()
            appeared = false
            isAppearing = false
            syncScrollsToTop()
            super.viewWillDisappear(animated)
            returnAnchor = anchor
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            isAppearing = false
            appeared = true
            flushPendingSwiftUIUpdateIfVisible()
            if let saved = returnAnchor ?? store?.position(in: column), !tableView.isDragging,
               tableView.window != nil, !rows.isEmpty {
                tableView.layoutIfNeeded()
                if restore(saved) { appliedStorePosition = saved }
            }
            returnAnchor = nil
            syncScrollsToTop()
            autoPlayBestVisibleVideoIfNeeded()
            autoTranslateVisibleRowsIfSettled()
        }

        func scheduleUpdateFromSwiftUI(_ store: ReaderStore, actions: ReaderActions, scrollRequest: Int, scrollTargetID: String? = nil) {
            self.store = store
            if self.actions == nil {
                self.actions = actions
            }
            pendingSwiftUIUpdate = (store, actions, scrollRequest, scrollTargetID)
            guard appeared || isAppearing, isViewLoaded, tableView.window != nil else { return }
            guard !scheduledSwiftUIFlush else { return }
            scheduledSwiftUIFlush = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.scheduledSwiftUIFlush = false
                self.flushPendingSwiftUIUpdateIfVisible()
            }
        }

        private func flushPendingSwiftUIUpdateIfVisible() {
            guard appeared || isAppearing, isViewLoaded, tableView.window != nil,
                  let (store, actions, scrollRequest, scrollTargetID) = pendingSwiftUIUpdate else { return }
            pendingSwiftUIUpdate = nil
            update(store, actions: actions, scrollRequest: scrollRequest, scrollTargetID: scrollTargetID)
        }

        @objc private func savePosition() { rememberPosition(manual: false) }

        private func scheduleDebouncedPositionSave() {
            saveDeadline = CFAbsoluteTimeGetCurrent() + 0.25
            guard saveTask == nil else { return }
            saveTask = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }
                    let remaining = self.saveDeadline - CFAbsoluteTimeGetCurrent()
                    if remaining <= 0 { break }
                    let nanos = UInt64(max(10_000_000, remaining * 1_000_000_000))
                    do { try await Task.sleep(nanoseconds: nanos) } catch { return }
                }
                guard let self, !Task.isCancelled else { return }
                self.saveTask = nil
                self.savePosition()
            }
        }

        private func rememberPosition(manual: Bool) {
            saveTask?.cancel()
            saveTask = nil
            guard appeared, let store, store.generation == displayedSession, let anchor else { return }
            // Layout callbacks and a background transition must not replace a deep
            // cold-start target with the first row while its page is still missing.
            if !manual, let target = store.position(in: column), target != appliedStorePosition,
               !rows.contains(where: { $0.entry.id == target.id }) { return }
            store.remember(anchor, in: column)
            appliedStorePosition = anchor
        }

        private func finishScrolling() {
            moving = false
            isProgrammaticScrolling = false
            store?.setScrolling(false, in: column)
            rememberPosition(manual: true)
            if let (actions, request, targetID) = deferredUpdate, let store {
                deferredUpdate = nil
                update(store, actions: actions, scrollRequest: request, scrollTargetID: targetID)
            }
            if let row = tableView.indexPathsForVisibleRows?.map(\.row).max() { prefetch(near: row) }
            autoPlayBestVisibleVideoIfNeeded()
            autoTranslateVisibleRowsIfSettled()
        }

        private func autoTranslateVisibleRowsIfSettled() {
            guard appeared, !moving, !displayingNewRows,
                  UIApplication.shared.applicationState == .active,
                  let autoTranslate = actions?.autoTranslateOnDwell else { return }
            for indexPath in (tableView.indexPathsForVisibleRows ?? []).sorted()
            where rows.indices.contains(indexPath.row) {
                let row = rows[indexPath.row]
                if row.collapsedReason == nil {
                    autoTranslate(row.post)
                }
            }
        }

        private func autoPlayBestVisibleVideoIfNeeded() {
            guard appeared, !moving, UIApplication.shared.applicationState == .active,
                  let playback = actions?.playback, playback.options.autoPlayInline,
                  !UIAccessibility.isReduceMotionEnabled,
                  (!isNetworkLane || store?.lane == column) else { return }
            let viewport = tableView.bounds.inset(by: tableView.adjustedContentInset)
            guard viewport.height > 100 else { return }
            let centerY = viewport.midY
            var bestCandidate: (item: ReaderPost.Media, distance: CGFloat)? = nil
            for indexPath in tableView.indexPathsForVisibleRows ?? [] where rows.indices.contains(indexPath.row) {
                let row = rows[indexPath.row]
                guard row.collapsedReason == nil,
                      row.post.media.count == 1,
                      let item = row.post.media.first,
                      item.sensitiveWarning == nil,
                      item.movieURL != nil,
                      !playback.isManuallyPaused(item) else { continue }
                let rect = tableView.rectForRow(at: indexPath)
                let visible = rect.intersection(viewport)
                guard !visible.isNull, visible.height >= min(rect.height * 0.55, viewport.height * 0.45) else { continue }
                let distance = abs(rect.midY - centerY)
                if bestCandidate == nil || distance < bestCandidate!.distance {
                    bestCandidate = (item, distance)
                }
            }
            guard let chosen = bestCandidate?.item else { return }
            let targetID = ReaderInlineMovie.stableID(for: chosen)
            guard playback.inlineID != targetID,
                  let url = chosen.preferredPlaybackURL(preferMP4: playback.qualityPreference.prefersMP4) else { return }
            playback.select(url, active: true, media: chosen, inlineID: targetID)
        }

        override func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { finishScrolling() }
        override func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
            isProgrammaticScrolling = false
            savePosition()
        }
        override func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate { finishScrolling() }
        }
        override func scrollViewDidScrollToTop(_ scrollView: UIScrollView) {
            isProgrammaticScrolling = false
            if isNetworkLane { store?.clearNewCount(column) }
            rememberPosition(manual: true)
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            if lastWidth != tableView.bounds.width {
                lastWidth = tableView.bounds.width
                heights.removeAll()
                updateSeparatorInsets()
            }
        }

        override func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            returnAnchor = nil
            isProgrammaticScrolling = false
            moving = true
            lastDragOffsetY = scrollView.contentOffset.y
            store?.setScrolling(true, in: column)
            if let onUserScrollBegan {
                DispatchQueue.main.async { onUserScrollBegan() }
            }
            // A manual scroll supersedes a cold-start restore that is still paging.
            if store?.position(in: column) != appliedStorePosition { rememberPosition(manual: true) }
        }

        override func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard appeared, !displayingNewRows else { return }
            stopHiddenMovie()
            if scrollView.isDragging {
                let y = scrollView.contentOffset.y
                let delta = y - lastDragOffsetY
                if y <= -scrollView.adjustedContentInset.top + 16 {
                    if isHeaderCollapsed {
                        isHeaderCollapsed = false
                        let collapse = onScrollCollapse
                        DispatchQueue.main.async { collapse?(false) }
                    }
                    lastDragOffsetY = y
                } else if delta > 34 && !isHeaderCollapsed {
                    isHeaderCollapsed = true
                    let collapse = onScrollCollapse
                    DispatchQueue.main.async { collapse?(true) }
                    lastDragOffsetY = y
                } else if delta < -28 && isHeaderCollapsed {
                    isHeaderCollapsed = false
                    let collapse = onScrollCollapse
                    DispatchQueue.main.async { collapse?(false) }
                    lastDragOffsetY = y
                }
            }
            if !isProgrammaticScrolling && !scrollView.isDragging && !scrollView.isDecelerating && !scrollView.isTracking {
                // UIKit accessibility scrolling can finish without a deceleration callback.
                // Coalesce into a single pending task instead of spawning 120 tasks/sec.
                scheduleDebouncedPositionSave()
            }
            if isNetworkLane && scrollView.isDragging && !scrollView.isDecelerating &&
                scrollView.contentOffset.y <= -scrollView.adjustedContentInset.top,
               let store, store.state(for: column).newCount > 0 {
                let column = self.column
                DispatchQueue.main.async { [weak store] in
                    store?.clearNewCount(column)
                }
            }
        }

        private func stopHiddenMovie(leaving: Bool = false) {
            guard let playback = actions?.playback, playback.inlineID != nil,
                  let surface = playback.inlineSurface,
                  surface.isDescendant(of: tableView) else { return }
            let visible = tableView.bounds.inset(by: tableView.adjustedContentInset)
            if leaving {
                playback.stopInline()
            } else if !visible.intersects(surface.convert(surface.bounds, to: tableView)) {
                let targetID = playback.inlineID
                DispatchQueue.main.async { [weak playback] in
                    playback?.stopInline(targetID)
                }
            }
        }

        func update(_ store: ReaderStore, actions: ReaderActions, scrollRequest: Int, scrollTargetID: String? = nil) {
            loadViewIfNeeded()
            self.store = store
            syncScrollsToTop()
            if isNetworkLane { updateFooter(store.state(for: column), live: store.isLive) }
            if displayedSession != store.generation {
                displayedSession = store.generation
                appliedRevision = nil
                appliedStyle = nil
                returnAnchor = nil
                appliedStorePosition = nil
                deferredUpdate = nil
                heights.removeAll()
            } else if (moving && isNetworkLane) || isSwipeEditing || tableView.isEditing {
                // A request or swipe-action mutation may arrive during a fling or active swipe animation.
                // Defer table updates until dragging/swipe editing finishes to avoid UIKit reconfigureRows crashes.
                deferredUpdate = (actions, scrollRequest, scrollTargetID)
                return
            }
            let previousStyle = appliedStyle
            let styleChanged = previousStyle != actions.style
            self.actions = actions
            // Busy indicators, timers, read counts and navigation do not change card content.
            let next: [Row]
            let timelineState = isNetworkLane ? store.state(for: column) : nil
            let focusChanged = appliedFocusedEntryID != keyboardFocusedEntryID
            if isNetworkLane, !focusChanged, appliedRevision == store.listRevision { next = rows }
            else {
                let focusedID = keyboardFocusedEntryID
                next = store.filteredEntries(in: column).compactMap { item -> Row? in
                    let entry = item.entry
                    guard let post = store.post(entry.postID) else { return nil }
                    return Row(entry: entry, post: post, quoted: post.quotedID.flatMap(store.post),
                               saved: store.isSaved(post.id),
                               translation: store.translations[post.id],
                               translationHidden: store.hiddenTranslations.contains(post.id),
                               collapsedReason: item.collapsedReason,
                               hasGap: timelineState?.gaps[entry.id] != nil,
                               loadingGap: timelineState?.loadingGaps.contains(entry.id) == true,
                               keyboardFocused: focusedID != nil && focusedID == entry.id)
                }
                appliedRevision = store.listRevision
                appliedFocusedEntryID = focusedID
            }
            if styleChanged || rows != next {
                let previous = rows
                let saved = returnAnchor ?? anchor
                let diff = Self.diffOperation(
                    previousIDs: previous.map(\.entry.id),
                    nextIDs: next.map(\.entry.id)
                )
                let isAppendOnly: Bool = {
                    if case .appended = diff { return true }
                    return false
                }()
                var restoredForAccessibility = false
                let canApplyIncrementalDiff = !styleChanged
                    && !tableView.isEditing
                    && !isSwipeEditing
                    && tableView.window != nil
                    && tableView.numberOfRows(inSection: 0) == previous.count
                rows = next
                displayingNewRows = true
                UIView.performWithoutAnimation {
                    if styleChanged {
                        heights.removeAll()
                        let style = actions.style
                        appliedStyle = style
                        tableView.backgroundColor = style.surface.canvasUIColor
                        tableView.separatorColor = .label.withAlphaComponent(style.contrast == .increased ? 0.24 : 0.1)
                        updateSeparatorInsets()
                        refreshControl?.tintColor = UIColor(style.tint)
                        footer.tintColor = UIColor(style.tint)
                        footerFallbackButton.tintColor = UIColor(style.tint)
                        // Sync UIKit row count before trait updates so data-source queries never see stale indices.
                        tableView.reloadData()
                        // Page-style tabs can retain the traits from when this table was first hosted.
                        // Never read traitOverrides getters directly (UIKit throws if no override is set yet).
                        if #available(iOS 17.0, *) {
                            if previousStyle?.scheme != style.scheme {
                                traitOverrides.userInterfaceStyle = UIUserInterfaceStyle(style.scheme)
                            }
                            if previousStyle?.contrast != style.contrast {
                                traitOverrides.accessibilityContrast = UIAccessibilityContrast(style.contrast)
                            }
                            if previousStyle?.typeSize != style.typeSize {
                                traitOverrides.preferredContentSizeCategory = UIContentSizeCategory(style.typeSize)
                            }
                        } else {
                            applyLegacyTraitOverrides(for: style, previous: previousStyle)
                        }
                    } else if canApplyIncrementalDiff {
                        switch diff {
                        case .sameOrder:
                            let changed = next.indices.filter { previous[$0] != next[$0] }
                            if !changed.isEmpty {
                                tableView.reconfigureRows(at: changed.map { IndexPath(row: $0, section: 0) })
                            }
                        case .appended(let range):
                            tableView.insertRows(at: range.map { IndexPath(row: $0, section: 0) }, with: .none)
                        case .prepended(let count):
                            tableView.insertRows(at: (0..<count).map { IndexPath(row: $0, section: 0) }, with: .none)
                            let changedShifted = previous.indices.compactMap { idx -> IndexPath? in
                                previous[idx] != next[idx + count] ? IndexPath(row: idx + count, section: 0) : nil
                            }
                            if !changedShifted.isEmpty {
                                tableView.reconfigureRows(at: changedShifted)
                            }
                        case .reload:
                            tableView.reloadData()
                        }
                    } else {
                        tableView.reloadData()
                    }
                    if tableView.window != nil {
                        tableView.layoutIfNeeded()
                        if (styleChanged || !isAppendOnly), let saved, !tableView.isDragging {
                            restoredForAccessibility = restore(saved)
                        }
                    }
                }
                displayingNewRows = false
                if restoredForAccessibility, let saved {
                    rescueVoiceOverFocus(for: saved.id)
                }
            }
            if appeared, tableView.window != nil, let saved = store.position(in: column), appliedStorePosition != saved,
               !tableView.isDragging, !tableView.isDecelerating, !rows.isEmpty {
                tableView.layoutIfNeeded()
                if restore(saved) {
                    appliedStorePosition = saved
                    rescueVoiceOverFocus(for: saved.id)
                }
            }
            if scrollRequest != lastScrollRequest, !rows.isEmpty,
               tableView.window != nil, tableView.numberOfRows(inSection: 0) == rows.count {
                lastScrollRequest = scrollRequest
                if store.position(in: column) != appliedStorePosition { rememberPosition(manual: true) }
                let animated = !UIAccessibility.isReduceMotionEnabled
                isProgrammaticScrolling = animated
                let targetRow: Int
                if let scrollTargetID, let idx = rows.firstIndex(where: { $0.entry.id == scrollTargetID || $0.post.id == scrollTargetID }) {
                    targetRow = idx
                } else {
                    targetRow = 0
                }
                tableView.scrollToRow(at: IndexPath(row: targetRow, section: 0), at: .top, animated: animated)
                if !animated {
                    rescueVoiceOverFocus(for: rows[targetRow].entry.id)
                }
            }
        }

        private func updateFooter(_ state: ReaderTimeline, live: Bool) {
            let label: String
            if state.pending != nil { label = nxL("正在加载…") }
            else if let failure = state.failure { label = failure.message + nxL(" · 重试") }
            else { label = state.next == nil ? (live ? nxL("已经读完") : nxL("已读完本组样本")) : nxL("加载更多") }
            footer.setTitle(label, for: .normal)
            footer.isEnabled = state.pending == nil && (state.next != nil || state.failure != nil)

            let showFallback = live
                && state.pending == nil
                && state.failure?.supportsWebFallback == true
                && actions?.openWebFallback != nil
            if footerFallbackButton.isHidden == showFallback {
                footerFallbackButton.isHidden = !showFallback
                let targetHeight: CGFloat = showFallback ? 98 : 62
                if abs(footerContainer.frame.height - targetHeight) > 0.5 {
                    footerContainer.frame.size.height = targetHeight
                    tableView.tableFooterView = footerContainer
                }
            }
        }

        @objc private func openFooterWebFallback() {
            guard let store, let failure = store.state(for: column).failure, failure.supportsWebFallback else { return }
            actions?.openWebFallback?(ReaderWebFallback.url(for: column), failure.message)
        }

        @objc private func refresh() {
            Task { [weak self] in
                guard let self, let store = self.store else { return }
                await store.refresh(column)
                refreshControl?.endRefreshing()
            }
        }

        @objc private func loadMore() {
            Task { [weak self] in
                guard let self, let store = self.store else { return }
                if store.state(for: column).failure != nil { await store.retry(column) }
                else { await store.more(column) }
            }
        }

        override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
            rows.count
        }

        override func tableView(_ tableView: UITableView, estimatedHeightForRowAt indexPath: IndexPath) -> CGFloat {
            guard rows.indices.contains(indexPath.row) else { return tableView.estimatedRowHeight }
            return heights[rows[indexPath.row].entry.id] ?? tableView.estimatedRowHeight
        }

        override func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell,
                                forRowAt indexPath: IndexPath) {
            guard rows.indices.contains(indexPath.row) else { return }
            heights[rows[indexPath.row].entry.id] = cell.bounds.height
            if heights.count > Self.maxCachedHeights {
                let activeIDs = Set(rows.map(\.entry.id))
                heights = heights.filter { activeIDs.contains($0.key) }
                if heights.count > Self.maxCachedHeights {
                    let keepWindow = Set(rows[max(0, indexPath.row - 120)..<min(rows.count, indexPath.row + 120)].map(\.entry.id))
                    heights = heights.filter { keepWindow.contains($0.key) }
                }
            }
            if moving { prefetch(near: indexPath.row) }
            let row = rows[indexPath.row]
            if appeared && !moving && !displayingNewRows && row.collapsedReason == nil,
               let autoTranslate = actions?.autoTranslateOnDwell {
                let post = row.post
                DispatchQueue.main.async {
                    autoTranslate(post)
                }
            }
        }

        // MARK: - UITableViewDataSourcePrefetching

        private func prefetchTargets(for row: Row) -> [(URL, Int)] {
            var targets: [(URL, Int)] = []
            if let avatar = row.post.author.avatarURL {
                targets.append((avatar, 144))
            }
            if let quotedAvatar = row.quoted?.author.avatarURL {
                targets.append((quotedAvatar, 144))
            }
            for item in row.post.media.prefix(4) {
                if let url = ReaderPost.Media.secureURL(item.artwork) {
                    targets.append((url, 840))
                }
            }
            if let quoted = row.quoted {
                for item in quoted.media.prefix(2) {
                    if let url = ReaderPost.Media.secureURL(item.artwork) {
                        targets.append((url, 840))
                    }
                }
            }
            if let card = row.post.linkCard, let cardImage = card.imageURL {
                targets.append((cardImage, card.largeImage ? 840 : 288))
            }
            if let cover = row.post.article?.coverURL {
                targets.append((cover, 840))
            }
            return targets
        }

        func tableView(_ tableView: UITableView, prefetchRowsAt indexPaths: [IndexPath]) {
            let cache = ImageMemoryCache.shared
            for indexPath in indexPaths where rows.indices.contains(indexPath.row) {
                let row = rows[indexPath.row]
                for (url, pixels) in prefetchTargets(for: row) {
                    cache.prefetch(url: url, maxPixelSize: pixels)
                }
                if row.post.media.count == 1, let media = row.post.media.first, media.movieURL != nil {
                    actions?.playback?.prewarm(media)
                }
            }
        }

        func tableView(_ tableView: UITableView, cancelPrefetchingForRowsAt indexPaths: [IndexPath]) {
            let cache = ImageMemoryCache.shared
            for indexPath in indexPaths where rows.indices.contains(indexPath.row) {
                for (url, pixels) in prefetchTargets(for: rows[indexPath.row]) {
                    cache.cancelPrefetch(url: url, maxPixelSize: pixels)
                }
            }
        }

        private func prefetch(near row: Int) {
            guard isNetworkLane, appeared, !displayingNewRows, let store, store.lane == column,
                  store.generation == displayedSession, rows.indices.contains(row) else { return }
            let now = CFAbsoluteTimeGetCurrent()
            guard now - lastPrefetchAt >= 1.5 else { return }
            let state = store.state(for: column)
            let rawRow = state.entries.firstIndex(where: { $0.id == rows[row].entry.id }) ?? row
            let nearFilteredEnd = store.contentFilter.isActive && state.pending == nil &&
                state.failure == nil && state.next != nil && row >= max(0, rows.count - 3)
            guard (state.shouldPrefetch(visibleRow: rawRow) || nearFilteredEnd),
                  let cursor = state.next, queuedCursor != cursor else { return }
            queuedCursor = cursor
            lastPrefetchAt = now
            let session = store.generation
            Task { [weak self, weak store] in
                guard let self else { return }
                defer { if queuedCursor == cursor { queuedCursor = nil } }
                guard appeared, UIApplication.shared.applicationState == .active,
                      let store, store.lane == column, session == store.generation,
                      store.state(for: column).next == cursor else { return }
                if await store.shouldDeferBackgroundRequest(for: column) { return }
                await store.more(column)
            }
        }

        override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
            let cell = tableView.dequeueReusableCell(withIdentifier: "post", for: indexPath)
            guard rows.indices.contains(indexPath.row) else {
                cell.contentConfiguration = nil
                return cell
            }
            let row = rows[indexPath.row]
            let column = self.column
            if let actions {
                var background = UIBackgroundConfiguration.clear()
                background.backgroundColor = actions.style.surface.canvasUIColor
                cell.backgroundConfiguration = background
                cell.contentConfiguration = UIHostingConfiguration {
                    VStack(spacing: 0) {
                        if let reason = row.collapsedReason {
                            ReaderCollapsedCard(author: row.post.author, reason: reason, accent: actions.style.tint) { [weak store] in
                                store?.toggleExpandedFilteredEntry(row.entry.id)
                            }
                            .tint(actions.style.tint)
                        } else {
                            ReaderCard(post: row.post, quoted: row.quoted, saved: row.saved,
                                       actions: actions, sharedBy: row.entry.sharedBy, inlinePlayback: actions.playback,
                                       translation: row.translation, translationHidden: row.translationHidden)
                                .tint(actions.style.tint)
                        }
                        if row.hasGap {
                            NXGapFillBanner(
                                loading: row.loadingGap,
                                tint: actions.style.tint,
                                surface: actions.style.surface
                            ) { [weak store] in
                                guard let store else { return }
                                Task { await store.fillGap(after: row.entry.id, in: column) }
                            }
                        }
                    }
                    .background(actions.style.surface.canvasBackground)
                    .overlay(alignment: .leading) {
                        if row.keyboardFocused {
                            Rectangle()
                                .fill(actions.style.tint)
                                .frame(width: 3)
                        }
                    }
                    .background(row.keyboardFocused ? actions.style.tint.opacity(0.06) : Color.clear)
                }.margins(.all, 0)
            }
            return cell
        }

        override func tableView(_ tableView: UITableView, willBeginEditingRowAt indexPath: IndexPath) {
            isSwipeEditing = true
        }

        override func tableView(_ tableView: UITableView, didEndEditingRowAt indexPath: IndexPath?) {
            isSwipeEditing = false
            guard appeared, !moving, deferredUpdate != nil else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.appeared, !self.moving, !self.isSwipeEditing,
                      !self.tableView.isEditing, let store = self.store,
                      let (actions, request, targetID) = self.deferredUpdate else { return }
                self.deferredUpdate = nil
                self.update(store, actions: actions, scrollRequest: request, scrollTargetID: targetID)
            }
        }

        private func makeSwipeAction(_ kind: NXCardSwipeAction, for row: Row) -> UIContextualAction? {
            guard kind != .none, let actions, row.collapsedReason == nil else { return nil }
            let post = row.post
            let action = UIContextualAction(style: .normal, title: nxL(kind.rawValue)) { _, _, completion in
                let haptic = UIImpactFeedbackGenerator(style: .light)
                haptic.impactOccurred()
                switch kind {
                case .like:
                    actions.interact?(post, .like)
                case .bookmark:
                    actions.interact?(post, .bookmark)
                case .reply:
                    actions.interact?(post, .reply)
                case .watchLater:
                    actions.toggleWatchLater?(post)
                case .translate:
                    actions.translate?(post)
                case .none:
                    break
                }
                completion(true)
            }
            action.image = UIImage(systemName: kind.symbol)
            action.backgroundColor = kind.uiColor
            return action
        }

        override func tableView(_ tableView: UITableView, leadingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
            guard rows.indices.contains(indexPath.row), let style = actions?.style,
                  let action = makeSwipeAction(style.leadingSwipe, for: rows[indexPath.row]) else { return nil }
            let config = UISwipeActionsConfiguration(actions: [action])
            config.performsFirstActionWithFullSwipe = true
            return config
        }

        override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
            guard rows.indices.contains(indexPath.row), let style = actions?.style,
                  let action = makeSwipeAction(style.trailingSwipe, for: rows[indexPath.row]) else { return nil }
            let config = UISwipeActionsConfiguration(actions: [action])
            config.performsFirstActionWithFullSwipe = true
            return config
        }
    }
}
