import AppKit
import NapoleonCore
import QuartzCore
import SwiftUI

/// Shared visual constants for the switcher grid — kept in one place so `SwitcherView`'s
/// column-count/content-size math and `WindowCardLayer`'s internal sublayer geometry can never
/// drift apart from each other.
enum SwitcherMetrics {
    static let cardPadding: CGFloat = 8
    static let captionGap: CGFloat = 6
    static let primaryHeight: CGFloat = 16
    static let labelLineGap: CGFloat = 2
    static let secondaryHeight: CGFloat = 14
    static let cardSpacing: CGFloat = 12
    static let containerPadding: CGFloat = 14
    static let containerCornerRadius: CGFloat = 26
    static let cardCornerRadius: CGFloat = 16
    static let thumbnailCornerRadius: CGFloat = 10
    static let badgeSize: CGFloat = 26
    static let fadeInDuration: CFTimeInterval = 0.15

    // Display only. Typing is handled by the event tap without taking focus.
    static let searchBarHeight: CGFloat = 32
    static let headerGridSpacing: CGFloat = 12
    static let searchTextHeight: CGFloat = 18
    static let searchBarHorizontalInset: CGFloat = 12
    static let searchBarFontSize: CGFloat = 13
    static let groupingButtonSize: CGFloat = 32
    static let groupingButtonGap: CGFloat = 10
    static let minPanelContentWidth: CGFloat = 320
}

enum SwitcherApplicationKey: Hashable {
    case bundleID(String)
    case pid(ProcessID)

    init(_ window: WindowInfo) {
        if let bundleID = window.appBundleID, !bundleID.isEmpty {
            self = .bundleID(bundleID)
        } else {
            self = .pid(window.pid)
        }
    }
}

/// An explicit window identity. A menu captures these before tracking starts so windows
/// opened later can never become part of the action.
struct WindowCloseTarget: Hashable {
    let id: WindowID
    let pid: ProcessID

    init(_ window: WindowInfo) {
        id = window.id
        pid = window.pid
    }

    static func snapshot(for application: SwitcherApplicationKey, in windows: [WindowInfo]) -> Set<Self> {
        Set(windows.lazy.filter { SwitcherApplicationKey($0) == application }.map(Self.init))
    }
}

/// Switcher 的展示单位：逐窗口模式下每项只有一扇窗口；按 App 聚合时同一 App 的窗口按原 MRU
/// 顺序放在同一项，第一扇是聚焦目标和正面缩略图，其余窗口用于堆叠预览。
struct SwitcherItem: Equatable {
    let windows: [WindowInfo]
    let primaryIndex: Int

    var primary: WindowInfo { windows[primaryIndex] }
    /// 卡片身份始终取组内 MRU 第一扇窗口，组内切换正面截图时仍能复用同一张 CALayer 卡片。
    var id: WindowID { windows[0].id }

    init(_ windows: [WindowInfo], primaryIndex: Int = 0) {
        precondition(!windows.isEmpty)
        self.windows = windows
        self.primaryIndex = min(max(primaryIndex, 0), windows.count - 1)
    }

    func selectingWindow(id: WindowID) -> SwitcherItem {
        guard let index = windows.firstIndex(where: { $0.id == id }) else { return self }
        return SwitcherItem(windows, primaryIndex: index)
    }

    func steppingPrimary(backward: Bool) -> SwitcherItem {
        guard windows.count > 1 else { return self }
        let delta = backward ? -1 : 1
        let next = (primaryIndex + delta + windows.count) % windows.count
        return SwitcherItem(windows, primaryIndex: next)
    }

    nonisolated static func make(from windows: [WindowInfo], groupByApplication: Bool) -> [SwitcherItem] {
        guard groupByApplication else { return windows.map { SwitcherItem([$0]) } }

        var groups: [[WindowInfo]] = []
        var indices: [SwitcherApplicationKey: Int] = [:]
        for window in windows {
            let key = SwitcherApplicationKey(window)

            if let index = indices[key] {
                groups[index].append(window)
            } else {
                indices[key] = groups.count
                groups.append([window])
            }
        }
        return groups.map { SwitcherItem($0) }
    }

}

/// 每次呼出时确定一套尺寸与配色，设置页使用同一套卡片样式。
struct SwitcherStyle: Equatable, Sendable {
    let thumbnailSize: CGSize
    let showsWindowTitle: Bool
    let isDark: Bool

    init(cardSize: CardSizeOption = .medium, showsWindowTitle: Bool = true, isDark: Bool = true) {
        thumbnailSize = cardSize.thumbnailSize
        self.showsWindowTitle = showsWindowTitle
        self.isDark = isDark
    }

    static let `default` = SwitcherStyle()

    var labelStripHeight: CGFloat {
        SwitcherMetrics.primaryHeight + (showsWindowTitle
            ? SwitcherMetrics.labelLineGap + SwitcherMetrics.secondaryHeight : 0)
    }

    /// 无标题、标题重复或关闭标题时，只显示一次应用名。
    func caption(title: String, appName: String) -> (primary: String, secondary: String?) {
        guard showsWindowTitle, !title.isEmpty, title != appName else { return (appName, nil) }
        return (title, appName)
    }

    /// 卡片外框尺寸 = 缩略图 + 四周留白 + 标签条。
    var cardSize: CGSize {
        CGSize(
            width: thumbnailSize.width + SwitcherMetrics.cardPadding * 2,
            height: SwitcherMetrics.cardPadding + thumbnailSize.height + SwitcherMetrics.captionGap
                + labelStripHeight + SwitcherMetrics.cardPadding
        )
    }

    /// 网格步距：卡片尺寸 + 卡片间距——`SwitcherView.computeLayout` 用宽度除它算列数。
    var cardStride: CGSize {
        CGSize(width: cardSize.width + SwitcherMetrics.cardSpacing, height: cardSize.height + SwitcherMetrics.cardSpacing)
    }

    // MARK: - 配色

    private func ink(_ alpha: CGFloat) -> CGColor {
        (isDark ? NSColor.white : NSColor.black).withAlphaComponent(alpha).cgColor
    }

    // 在系统材质上压一层明暗渐变，桌面内容变化时仍能读清标题。
    var panelColors: [CGColor] {
        let levels: [CGFloat] = isDark ? [0.215, 0.10] : [0.975, 0.885]
        return levels.map { NSColor(srgbRed: $0, green: $0, blue: $0, alpha: 0.94).cgColor }
    }

    var containerBorderColor: CGColor { ink(isDark ? 0.14 : 0.10) }
    var thumbnailBorderColor: CGColor { ink(isDark ? 0.19 : 0.12) }
    var thumbnailShadowOpacity: Float { isDark ? 0.29 : 0.17 }
    var primaryTextColor: CGColor { ink(isDark ? 0.96 : 0.90) }
    var secondaryTextColor: CGColor { ink(isDark ? 0.69 : 0.63) }
    var searchFill: CGColor { ink(isDark ? 0.105 : 0.065) }

    func cardFill(selected: Bool) -> CGColor {
        guard selected else { return NSColor.white.withAlphaComponent(isDark ? 0.05 : 0.43).cgColor }
        return isDark
            ? NSColor(srgbRed: 1, green: 0.81, blue: 0.49, alpha: 0.255).cgColor
            : NSColor(srgbRed: 1, green: 0.735, blue: 0.26, alpha: 0.36).cgColor
    }
}

/// Grid and header geometry both use a top-left origin.
private final class SwitcherCardHostView: NSView {
    override var isFlipped: Bool { true }
}

/// Wheel events stay in AppKit’s scroller; card clicks retain the overlay’s selection semantics.
private final class SwitcherGridScrollView: NSScrollView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { superview?.mouseDown(with: event) }
    override func mouseUp(with event: NSEvent) { superview?.mouseUp(with: event) }
    override func rightMouseDown(with event: NSEvent) { superview?.rightMouseDown(with: event) }
}

/// 真正的 NSButton（而不是只画一层图标），保留 tooltip / 可访问性；允许非激活 panel 的第一次
/// 点击直接触发，行为与卡片的 `acceptsFirstMouse` 一致。
private final class SwitcherButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    enum InteractionState {
        case idle
        case hovered
        case pressed
    }

    var onPress: (() -> Void)?
    var onInteractionStateChange: ((InteractionState) -> Void)?
    private var hoverTrackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        refusesFirstResponder = true
        focusRingType = .none
        imagePosition = .imageOnly
        target = self
        action = #selector(pressed)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        onInteractionStateChange?(.hovered)
    }

    override func mouseExited(with event: NSEvent) {
        onInteractionStateChange?(.idle)
    }

    override func mouseDown(with event: NSEvent) {
        onInteractionStateChange?(.pressed)
        super.mouseDown(with: event)
        let location = convert(window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil)
        onInteractionStateChange?(bounds.contains(location) ? .hovered : .idle)
    }

    @objc private func pressed() {
        onPress?()
    }
}

/// OverlayPanel 保持非激活状态。AppKit 处理交互，卡片图层在一次切换中按窗口复用。
@MainActor
final class SwitcherView: NSView {
    var onHover: ((Int) -> Void)?
    var canTile: ((WindowInfo) -> Bool)?
    var onClick: ((Int, TileSide?) -> Void)?
    var onClose: ((WindowCloseTarget) -> Void)?
    var onGroupMenu: ((SwitcherApplicationKey, String, NSPoint) -> Void)?
    /// Fires when the top-right quick toggle is clicked.
    var onToggleGrouping: (() -> Void)?

    private let panelGradient = CAGradientLayer()
    private weak var selectedCard: WindowCardLayer?
    private let cardHostView = SwitcherCardHostView()
    private let gridScrollView = SwitcherGridScrollView()
    private let gridDocument = SwitcherCardHostView()
    private let headerView = SwitcherCardHostView()
    private let emptyLabel = NSTextField(labelWithString: "")
    /// Center the unfiltered grid on screen, keeping the header at that origin while searching.
    private(set) var placementSize: CGSize = .zero
    private let searchField = CALayer()
    private let searchIcon = NSImageView()
    private let searchTextLayer = CATextLayer()
    private let groupingButton = SwitcherButton(frame: .zero)
    private let groupingKey = CALayer()
    private var groupingEnabled = false
    private var cardLayers: [WindowID: WindowCardLayer] = [:]
    /// Index-aligned with the `items` array from the most recent `render(...)` call. Hit
    /// testing (`cardIndex(at:)`) is a linear scan over this — fine at switcher-grid scale
    /// (single-digit to low-double-digit window counts).
    private struct CardHitRegion {
        let frame: CGRect
        let closeTarget: WindowCloseTarget
        let canTile: Bool
        let name: String
        let group: (application: SwitcherApplicationKey, name: String)?
    }
    private var cardRegions: [CardHitRegion] = []
    private struct CardPress: Equatable {
        let target: WindowCloseTarget
        let side: TileSide?
    }
    private var pressedCard: CardPress?
    private var tileCue: NSHostingView<EdgeTilingCue>?
    // Only the two visible back previews need routing; front previews are keyed by cardLayers.
    private var stackedPreviewTargets: [WindowID: (card: WindowCardLayer, index: Int)] = [:]
    private var closeButton: SwitcherButton?
    private var closeTarget: WindowCloseTarget?
    private var trackingArea: NSTrackingArea?
    private var lastHoverIndex: Int?
    private var groupingButtonInteractionState = SwitcherButton.InteractionState.idle
    /// 「忽略静止光标」用：本会话是否已经因鼠标真实移动而 arm；以及记录首次 hover 时的全局鼠标基准位置。
    private var hoverArmed = false
    private var hoverBaseLocation: NSPoint?

    private let style: SwitcherStyle

    /// Top-left origin so row 0 of the grid reads top-to-bottom, matching the intuitive reading
    /// order used throughout `computeLayout`'s row/column math and `WindowCardLayer`'s own
    /// `isGeometryFlipped = true` sublayer geometry.
    override var isFlipped: Bool { true }

    init(frame frameRect: NSRect, style: SwitcherStyle = .default) {
        self.style = style
        super.init(frame: frameRect)
        setUp()
    }

    override convenience init(frame frameRect: NSRect) {
        self.init(frame: frameRect, style: .default)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setUp() {
        wantsLayer = true
        layer?.cornerRadius = SwitcherMetrics.containerCornerRadius
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
        layer?.borderColor = style.containerBorderColor

        layer?.cornerCurve = .continuous
        installBackdrop()

        gridScrollView.drawsBackground = false
        gridScrollView.borderType = .noBorder
        gridScrollView.hasVerticalScroller = true
        gridScrollView.scrollerStyle = .overlay
        gridScrollView.autohidesScrollers = true
        gridScrollView.verticalScrollElasticity = .none
        gridScrollView.documentView = gridDocument
        addSubview(gridScrollView)
        cardHostView.wantsLayer = true
        cardHostView.layer?.backgroundColor = NSColor.clear.cgColor
        gridDocument.addSubview(cardHostView)

        gridScrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(gridDidScroll), name: NSView.boundsDidChangeNotification,
            object: gridScrollView.contentView
        )

        headerView.wantsLayer = true
        addSubview(headerView)
        emptyLabel.font = .systemFont(ofSize: SwitcherMetrics.searchBarFontSize)
        emptyLabel.textColor = NSColor(cgColor: style.secondaryTextColor)
        emptyLabel.alignment = .center
        addSubview(emptyLabel)

        searchField.cornerRadius = SwitcherMetrics.searchBarHeight / 2
        searchField.backgroundColor = style.searchFill
        headerView.layer?.addSublayer(searchField)
        searchIcon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
        searchIcon.symbolConfiguration = .init(pointSize: 13, weight: .medium)
        searchIcon.setAccessibilityElement(false)
        headerView.addSubview(searchIcon)
        searchTextLayer.fontSize = SwitcherMetrics.searchBarFontSize
        searchTextLayer.font = NSFont.systemFont(ofSize: SwitcherMetrics.searchBarFontSize, weight: .regular)
        searchTextLayer.alignmentMode = .left
        searchTextLayer.truncationMode = .end
        searchTextLayer.isWrapped = false
        headerView.layer?.addSublayer(searchTextLayer)

        groupingKey.cornerRadius = 10
        groupingKey.cornerCurve = .continuous
        groupingKey.shadowColor = NSColor.black.cgColor
        groupingKey.shadowRadius = 0
        groupingKey.shadowOffset = CGSize(width: 0, height: 2)
        headerView.layer?.addSublayer(groupingKey)

        groupingButton.imageScaling = .scaleProportionallyDown
        groupingButton.wantsLayer = true
        groupingButton.layer?.backgroundColor = NSColor.clear.cgColor
        groupingButton.isHidden = true
        groupingButton.onPress = { [weak self] in self?.onToggleGrouping?() }
        groupingButton.onInteractionStateChange = { [weak self] state in
            self?.groupingButtonInteractionState = state
            self?.updateGroupingButtonInteraction(state)
        }
        addSubview(groupingButton)
    }

    private func installBackdrop() {
        let backdrop: NSView
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: bounds)
            glass.cornerRadius = SwitcherMetrics.containerCornerRadius
            backdrop = glass
        } else {
            let effect = NSVisualEffectView(frame: bounds)
            effect.material = style.isDark ? .hudWindow : .menu
            effect.blendingMode = .behindWindow
            effect.state = .active
            backdrop = effect
        }
        backdrop.appearance = NSAppearance(named: style.isDark ? .darkAqua : .aqua)
        backdrop.autoresizingMask = [.width, .height]
        addSubview(backdrop)

        panelGradient.colors = style.panelColors
        panelGradient.startPoint = .zero
        panelGradient.endPoint = CGPoint(x: 1, y: 1)
        layer?.addSublayer(panelGradient)
    }

    /// `OverlayPanel` is a `.nonactivatingPanel` that never becomes key (Task 17) — without this
    /// override, the very first click on any card would be consumed by AppKit to bring the
    /// (inert, never-key) window forward instead of reaching `mouseUp`/`onClick`.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: - Render

    /// Renders `windows` as an adaptive row/grid of cards, `selected` highlighted. Rebuilds/
    /// updates all card layers and repositions them every call — cheap at this scale (brief:
    /// "render 每次全量重建卡片 layer；数量通常 <50，CALayer 便宜"), while still reusing the
    /// underlying `WindowCardLayer` per `WindowID` (see `cardLayers`) so unchanged cards don't
    /// lose fade-in state.
    ///
    /// The panel uses the same screen as the grid for placement and backing scale.
    @discardableResult
    func render(
        items: [SwitcherItem],
        unfilteredCount: Int? = nil,
        selected: Int,
        query: String,
        groupingByApplication: Bool,
        showsGroupingToggle: Bool,
        iconProvider: (WindowInfo) -> NSImage?,
        thumbnailProvider: (WindowID) -> CGImage?
    ) -> (columns: Int, contentSize: CGSize, screen: NSScreen) {
        let screen = Self.screenUnderMouse()
        let visible = screen.visibleFrame
        func layoutForCount(_ count: Int) -> LayoutResult {
            Self.computeLayout(count: count, maxOverlayWidth: visible.width * 0.9,
                               maxOverlayHeight: visible.height * 0.9, style: style)
        }
        let layout = layoutForCount(items.count)
        if let unfilteredCount, unfilteredCount != items.count {
            placementSize = layoutForCount(unfilteredCount).contentSize
        } else {
            placementSize = layout.contentSize
        }
        let size = CGSize(width: placementSize.width, height: layout.contentSize.height)
        setFrameSize(size)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        panelGradient.frame = bounds
        CATransaction.commit()
        let gridTop = SwitcherMetrics.containerPadding + SwitcherMetrics.searchBarHeight
            + SwitcherMetrics.headerGridSpacing
        headerView.frame = CGRect(x: 0, y: 0, width: size.width, height: gridTop)
        gridScrollView.frame = CGRect(x: 0, y: gridTop, width: size.width, height: max(0, size.height - gridTop))
        gridDocument.setFrameSize(CGSize(width: size.width, height: max(0, layout.fullHeight - gridTop)))
        cardHostView.frame = gridDocument.bounds
        gridScrollView.isHidden = items.isEmpty
        emptyLabel.isHidden = !items.isEmpty
        if items.isEmpty {
            emptyLabel.stringValue = query.isEmpty
                ? String(localized: "No windows in this scope")
                : String(localized: "No matching windows")
            emptyLabel.frame = CGRect(
                x: 0, y: gridTop,
                width: size.width, height: SwitcherMetrics.searchTextHeight
            )
        }
        updateHeader(
            query: query,
            contentWidth: size.width,
            contentsScale: screen.backingScaleFactor,
            groupingByApplication: groupingByApplication,
            showsGroupingToggle: showsGroupingToggle
        )

        cardRegions.removeAll(keepingCapacity: true)
        stackedPreviewTargets.removeAll(keepingCapacity: true)
        var usedIDs = Set<WindowID>()
        let columns = max(layout.columns, 1) // guard divide-by-zero; unreachable when items is non-empty (see computeLayout)

        for (i, item) in items.enumerated() {
            let window = item.primary
            let row = i / columns
            let col = i % columns
            let origin = CGPoint(
                x: SwitcherMetrics.containerPadding + CGFloat(col) * style.cardStride.width,
                y: CGFloat(row) * style.cardStride.height
            )
            let cardFrame = CGRect(origin: origin, size: style.cardSize)
            usedIDs.insert(window.id)

            let card = cardLayers[window.id] ?? {
                let created = WindowCardLayer(cardStyle: style)
                cardLayers[window.id] = created
                cardHostView.layer?.addSublayer(created)
                return created
            }()
            card.bounds = CGRect(origin: .zero, size: cardFrame.size)
            card.position = CGPoint(x: cardFrame.midX, y: cardFrame.midY)
            let secondaryIndices = item.windows.indices.lazy.filter { $0 != item.primaryIndex }.prefix(2)
            let stackedThumbnails = secondaryIndices.enumerated().map { slot, windowIndex in
                let id = item.windows[windowIndex].id
                stackedPreviewTargets[id] = (card, slot)
                return thumbnailProvider(id)
            }
            card.update(
                appName: window.appName,
                title: window.title,
                icon: iconProvider(window),
                thumbnail: thumbnailProvider(window.id),
                stackedThumbnails: stackedThumbnails,
                groupCount: item.windows.count,
                contentsScale: screen.backingScaleFactor
            )
            cardRegions.append(CardHitRegion(
                frame: cardFrame,
                closeTarget: WindowCloseTarget(window),
                canTile: canTile?(window) == true,
                name: window.title.isEmpty ? window.appName : window.title,
                group: groupingByApplication ? (SwitcherApplicationKey(window), window.appName) : nil
            ))
        }

        updateSelection(selected)

        // Drop cards for windows that fell out of the list (closed, or simply not part of this
        // render) — collect ids first, since mutating `cardLayers` while iterating its own `keys`
        // view is not safe.
        let staleIDs = cardLayers.keys.filter { !usedIDs.contains($0) }
        for id in staleIDs {
            cardLayers[id]?.removeFromSuperlayer()
            cardLayers.removeValue(forKey: id)
        }

        lastHoverIndex = nil // card identities under the cursor may have shifted; re-establish on next mouse event
        return (columns: layout.columns, contentSize: size, screen: screen)
    }

    /// Positions and re-strings the display-only search bar for this render pass. `contentWidth`
    /// is the same `layout.contentSize.width` `render(...)` just resized `self` to, so the bar's
    /// width tracks the grid's width (brief: "搜索栏宽度 = 网格宽度（跟随列数）") without this
    /// method needing to recompute the column count itself. Runs on every `render(...)` call, so
    /// typing (routed through `SwitcherController.query` → this `query` param) updates the bar
    /// immediately, same as it updates card selection/content.
    private func updateHeader(
        query: String,
        contentWidth: CGFloat,
        contentsScale: CGFloat,
        groupingByApplication: Bool,
        showsGroupingToggle: Bool
    ) {
        let padding = SwitcherMetrics.containerPadding
        let buttonSize = SwitcherMetrics.groupingButtonSize
        let reserved = showsGroupingToggle ? buttonSize + SwitcherMetrics.groupingButtonGap : 0
        let field = CGRect(x: padding, y: padding,
                           width: max(0, contentWidth - 2 * padding - reserved),
                           height: SwitcherMetrics.searchBarHeight)
        let inset = SwitcherMetrics.searchBarHorizontalInset
        let icon = CGRect(x: field.minX + inset, y: field.midY - 8, width: 16, height: 16)
        let textX = icon.maxX + 6
        let textWidth = max(0, field.maxX - inset - textX)
        let color = query.isEmpty ? style.secondaryTextColor : style.primaryTextColor

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        searchField.frame = field
        searchIcon.frame = icon
        searchIcon.contentTintColor = NSColor(cgColor: color)
        searchTextLayer.contentsScale = contentsScale
        searchTextLayer.frame = CGRect(x: textX, y: field.midY - SwitcherMetrics.searchTextHeight / 2,
                                       width: textWidth, height: SwitcherMetrics.searchTextHeight)
        let hint = textWidth < 115 ? String(localized: "Search") : String(localized: "Type to search…")
        searchTextLayer.string = query.isEmpty ? hint : query
        searchTextLayer.foregroundColor = color
        searchTextLayer.truncationMode = query.isEmpty ? .end : .start

        groupingEnabled = groupingByApplication
        groupingKey.isHidden = !showsGroupingToggle
        groupingButton.isHidden = !showsGroupingToggle
        guard showsGroupingToggle else {
            groupingButtonInteractionState = .idle
            return
        }
        // 点击会在按下状态重排面板，先还原键程再计算新位置。
        groupingKey.transform = CATransform3DIdentity
        groupingButton.layer?.transform = CATransform3DIdentity
        groupingButton.frame = CGRect(x: field.maxX + SwitcherMetrics.groupingButtonGap,
                                      y: padding, width: buttonSize, height: buttonSize)
        groupingKey.frame = groupingButton.frame.insetBy(dx: 0, dy: 1).offsetBy(dx: 0, dy: -1)
        let symbolName = groupingEnabled ? "macwindow.on.rectangle" : "macwindow"
        groupingButton.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
        groupingButton.symbolConfiguration = .init(pointSize: 14, weight: .medium)
        groupingButton.toolTip = groupingEnabled
            ? String(localized: "Show individual windows")
            : String(localized: "Group windows by application")
        groupingButton.setAccessibilityLabel(groupingButton.toolTip)
        updateGroupingButtonInteraction(groupingButtonInteractionState)
    }

    private func updateGroupingButtonInteraction(_ state: SwitcherButton.InteractionState) {
        let pressed = state == .pressed
        let active = groupingEnabled || state != .idle
        let accent = style.isDark
            ? NSColor(srgbRed: 1, green: 0.74, blue: 0.37, alpha: 1)
            : NSColor(srgbRed: 0.6, green: 0.31, blue: 0.04, alpha: 1)
        groupingButton.contentTintColor = active ? accent : NSColor(cgColor: style.secondaryTextColor)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        groupingKey.backgroundColor = active
            ? accent.withAlphaComponent(pressed ? 0.25 : 0.16).cgColor : style.searchFill
        groupingKey.shadowOpacity = pressed ? 0 : (style.isDark ? 0.50 : 0.23)
        groupingKey.transform = CATransform3DMakeTranslation(0, pressed ? 2 : 0, 0)
        groupingButton.layer?.transform = CATransform3DMakeTranslation(0, pressed ? 1 : -1, 0)
        CATransaction.commit()
    }

    func updateThumbnail(_ image: CGImage, for id: WindowID) {
        if let card = cardLayers[id] {
            card.applyThumbnail(image)
        } else if let target = stackedPreviewTargets[id] {
            target.card.updateStackedThumbnail(image, at: target.index)
        }
    }

    func updateSelection(_ selected: Int, reveal: Bool = true) {
        if reveal { hideTileCue() }
        if lastHoverIndex != selected { lastHoverIndex = nil }
        let region = cardRegions.indices.contains(selected) ? cardRegions[selected] : nil
        let card = region.flatMap { cardLayers[$0.closeTarget.id] }
        if selectedCard !== card {
            selectedCard?.setSelected(false)
            card?.setSelected(true)
            selectedCard = card
        }
        if reveal, let region, !gridDocument.visibleRect.contains(region.frame) {
            gridDocument.scrollToVisible(region.frame)
        }
    }

    // MARK: - Adaptive layout math (pure, testable)

    struct LayoutResult: Equatable {
        let columns: Int
        let rows: Int
        let contentSize: CGSize
        let fullHeight: CGFloat
    }

    /// `maxCols = max(1, floor(maxOverlayWidth / cardStride.width))`, `columns = min(n, maxCols)`,
    /// `rows = ceil(n / columns)`.
    ///
    /// Few windows → single centered row: when `n <= maxCols`, `columns == n`, so `contentSize`
    /// already wraps exactly that one row of `n` cards — centering then falls out of
    /// `OverlayPanel.present` centering the whole panel on screen, no separate step needed here.
    /// More windows than fit on one row → wraps into a grid; `render(...)`'s row-major placement
    /// (`col = i % columns`) naturally left-aligns a short last row instead of centering it,
    /// per spec.
    ///
    /// Task UI-Tweak: non-empty layouts include `SwitcherMetrics.searchBarHeight` and
    /// `SwitcherMetrics.headerGridSpacing` above the card grid. The empty case still reserves the
    /// fixed search-bar band plus one line for the empty state.
    /// `nonisolated`: pure function, touches no `@MainActor` state — lets it (and its unit tests)
    /// be called from a plain synchronous, non-main-actor context without needing `await`.
    nonisolated static func computeLayout(
        count: Int,
        maxOverlayWidth: CGFloat,
        maxOverlayHeight: CGFloat = .greatestFiniteMagnitude,
        style: SwitcherStyle = .default
    ) -> LayoutResult {
        guard count > 0 else {
            let width = max(SwitcherMetrics.containerPadding * 2, SwitcherMetrics.minPanelContentWidth)
            let height = SwitcherMetrics.containerPadding * 2 + SwitcherMetrics.searchBarHeight
                + SwitcherMetrics.headerGridSpacing + SwitcherMetrics.searchTextHeight
            return LayoutResult(columns: 0, rows: 0, contentSize: CGSize(width: min(width, maxOverlayWidth), height: min(height, maxOverlayHeight)), fullHeight: height)
        }

        let maxCols = max(1, Int((maxOverlayWidth / style.cardStride.width).rounded(.down)))
        let columns = min(count, maxCols)
        let rows = Int((Double(count) / Double(columns)).rounded(.up))

        // Exact fit around the cards actually placed: `columns` cards across / `rows` cards down,
        // minus the one trailing inter-card gap neither axis needs (nothing follows the last
        // card), plus the container's own padding on both sides, the search bar band, and the
        // deliberate breathing room between the header and the first row.
        let width = CGFloat(columns) * style.cardStride.width - SwitcherMetrics.cardSpacing + SwitcherMetrics.containerPadding * 2
        let height = CGFloat(rows) * style.cardStride.height - SwitcherMetrics.cardSpacing
            + SwitcherMetrics.containerPadding * 2 + SwitcherMetrics.searchBarHeight
            + SwitcherMetrics.headerGridSpacing
        return LayoutResult(columns: columns, rows: rows, contentSize: CGSize(width: width, height: min(height, maxOverlayHeight)), fullHeight: height)
    }

    // MARK: - Mouse hit testing

    /// `.activeAlways` per the brief: the panel never becomes key, but a tracking area with this
    /// option still delivers enter/exit/moved events regardless of key/active app status.
    /// `.inVisibleRect` keeps the area's rect in sync with `bounds` automatically across the
    /// resizes `render(...)` does via `setFrameSize`, so this doesn't need to be redone per render.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { handleHover(event) }
    override func mouseMoved(with event: NSEvent) { handleHover(event) }
    override func mouseExited(with event: NSEvent) {
        lastHoverIndex = nil
        hideTileCue()
        updateCloseButton(for: nil)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        pressedCard = cardPress(at: point, index: cardIndex(at: point))
    }

    override func mouseUp(with event: NSEvent) {
        defer { pressedCard = nil }
        let point = convert(event.locationInWindow, from: nil)
        guard let index = cardIndex(at: point), let hit = cardPress(at: point, index: index) else { return }
        // 按下与松开之间可能有搜索、关窗、组内切换或拖动。不得误排另一扇窗口。
        guard canTile == nil || pressedCard == hit else { return }
        onClick?(index, hit.side)
    }

    private func cardPress(at point: CGPoint, index: Int?) -> CardPress? {
        guard let index else { return nil }
        let region = cardRegions[index]
        let local = gridDocument.convert(point, from: self)
        if let closeButton, closeButton.frame.contains(local) { return nil }
        let side = region.canTile ? TileSide.hit(x: local.x, in: region.frame) : nil
        return CardPress(target: region.closeTarget, side: side)
    }

    private func hideTileCue() {
        tileCue?.isHidden = true
    }

    private func updateTileCue(at point: CGPoint, index: Int?) {
        guard canTile != nil, let index, let side = cardPress(at: point, index: index)?.side else {
            hideTileCue()
            return
        }
        let frame = cardRegions[index].frame
        let cue: NSHostingView<EdgeTilingCue>
        if let existing = tileCue {
            if !existing.isHidden, existing.frame == frame, existing.rootView.side == side { return }
            cue = existing
            if cue.rootView.side != side { cue.rootView = EdgeTilingCue(side: side, isDark: style.isDark) }
        } else {
            cue = NSHostingView(rootView: EdgeTilingCue(side: side, isDark: style.isDark))
            cue.sizingOptions = []
            cue.wantsLayer = true
            cardHostView.addSubview(cue, positioned: .below, relativeTo: closeButton)
            tileCue = cue
        }
        cue.frame = frame
        cue.isHidden = false
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.08
            cue.layer?.add(fade, forKey: "tileCue")
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let index = cardIndex(at: point), let group = cardRegions[index].group,
              let window else { return }
        onGroupMenu?(group.application, group.name, window.convertPoint(toScreen: event.locationInWindow))
    }

    private func handleHover(_ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let index = cardIndex(at: point)
        updateCloseButton(for: index)
        // 忽略「静止光标」：浮层弹出时如果光标恰好停在某张卡上，mouseEntered 会立刻触发一次
        // hover 把那张卡高亮，盖掉键盘的默认选中（上一个窗口）。记录本会话首次收到 hover 时的
        // 全局鼠标位置为基准，在鼠标真正移动（超过阈值）之前一律不响应 hover；一旦移动过就
        // 永久 arm、正常响应。SwitcherView 每次呼出都是新实例，所以这个基准天然每会话重置。
        if !hoverArmed {
            let now = window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
            if let base = hoverBaseLocation {
                if abs(now.x - base.x) < 2 && abs(now.y - base.y) < 2 { return } // 还没移动，忽略
                hoverArmed = true // 移动了，从此响应
            } else {
                hoverBaseLocation = now // 记录基准，这次先不响应
                return
            }
        }
        updateTileCue(at: point, index: index)
        guard let index else {
            lastHoverIndex = nil
            return
        }
        guard index != lastHoverIndex else { return } // don't spam onHover for every pixel of movement within the same card
        lastHoverIndex = index
        onHover?(index)
    }

    private func cardIndex(at point: CGPoint) -> Int? {
        guard gridScrollView.frame.contains(point) else { return nil }
        let documentPoint = gridDocument.convert(point, from: self)
        return cardRegions.firstIndex { $0.frame.contains(documentPoint) }
    }

    /// Card gestures belong to the panel. Native buttons and the scroller retain their own events.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if hit is NSButton || hit is NSScroller { return hit }
        if hit.isDescendant(of: gridScrollView) { return gridScrollView }
        return self
    }

    @objc private func gridDidScroll() {
        lastHoverIndex = nil
        updateCloseButtonUnderPointer()
    }

    /// Searching or regrouping can move the panel beneath a stationary pointer.
    func updateCloseButtonUnderPointer() {
        hideTileCue()
        guard let window else { return }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        updateCloseButton(for: cardIndex(at: point))
    }

    private func updateCloseButton(for index: Int?) {
        let region = index.map { cardRegions[$0] }
        if closeTarget != region?.closeTarget {
            closeButton?.removeFromSuperview()
            closeButton = nil
            closeTarget = region?.closeTarget
        }
        guard let region else { return }
        if closeButton == nil {
            let label = String(format: String(localized: "Close window “%@”"), region.name)
            let button = SwitcherButton(frame: .zero)
            button.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: nil)
            button.onInteractionStateChange = { [weak button] state in
                let fill = state == .idle ? NSColor(white: 0.28, alpha: 0.91) : .systemRed
                button?.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 16, weight: .medium)
                    .applying(.init(paletteColors: [.white, fill]))
            }
            button.onInteractionStateChange?(.idle)
            button.toolTip = label
            button.setAccessibilityLabel(label)
            button.onPress = { [weak self, weak button] in
                // Searching or regrouping can replace the button during a press.
                guard let self, let button, button === self.closeButton, let target = self.closeTarget else { return }
                self.onClose?(target)
            }
            cardHostView.addSubview(button)
            closeButton = button
        }
        closeButton?.frame = CGRect(origin: region.frame.origin, size: CGSize(width: 24, height: 24))
    }

    // MARK: - Mouse-screen detection

    /// Pick once per render, including when the pointer moves between displays.
    private static func screenUnderMouse() -> NSScreen {
        let location = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(location) }) {
            return screen
        }
        return NSScreen.main ?? NSScreen.screens[0]
    }
}
