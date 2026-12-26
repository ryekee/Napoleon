import Testing
import AppKit
import NapoleonCore
@testable import Napoleon

@Suite struct SwitcherViewLayoutTests {
    @Test func captionsPrioritizeDistinctWindowTitlesAndRespectTheTitleSetting() {
        let style = SwitcherStyle.default
        let document = style.caption(title: "Shopping List", appName: "Notes")
        #expect(document.primary == "Shopping List")
        #expect(document.secondary == "Notes")
        for title in ["", "Notes"] {
            let fallback = style.caption(title: title, appName: "Notes")
            #expect(fallback.primary == "Notes")
            #expect(fallback.secondary == nil)
        }
        let hidden = SwitcherStyle(showsWindowTitle: false).caption(title: "Private", appName: "Notes")
        #expect(hidden.primary == "Notes")
        #expect(hidden.secondary == nil)
    }

    @MainActor @Test func selectionFollowsTheWindowAcrossReorderingWithoutAnOutline() throws {
        for dark in [false, true] {
            let style = SwitcherStyle(isDark: dark)
            let view = SwitcherView(frame: .zero, style: style)
            let items = (1...2).map {
                SwitcherItem([WindowInfo(id: UInt32($0), pid: 1, appName: "Editor", appBundleID: nil, title: "File \($0)")])
            }
            func render(_ items: [SwitcherItem], selected: Int) {
                view.render(items: items, selected: selected, query: "", groupingByApplication: false,
                            showsGroupingToggle: true, iconProvider: { _ in nil }, thumbnailProvider: { _ in nil })
            }
            render(items, selected: 0)
            let scroll = try #require(view.subviews.compactMap { $0 as? NSScrollView }.first)
            let document = try #require(scroll.documentView)
            let cards = document.subviews.flatMap { $0.layer?.sublayers ?? [] }
                .compactMap { $0 as? WindowCardLayer }.sorted { $0.frame.minX < $1.frame.minX }
            try #require(cards.count == 2)
            let selected = style.cardFill(selected: true)
            let idle = style.cardFill(selected: false)
            let tint = try #require(NSColor(cgColor: selected)?.usingColorSpace(.sRGB))
            #expect(tint.redComponent > tint.greenComponent && tint.greenComponent > tint.blueComponent)
            #expect(selected != idle)
            #expect(cards.map(\.backgroundColor) == [selected, idle])
            view.updateSelection(1)
            #expect(cards.map(\.backgroundColor) == [idle, selected])
            render(items.reversed(), selected: 1)
            #expect(cards.map(\.backgroundColor) == [selected, idle])
            #expect(cards.allSatisfy { $0.borderWidth == 0 })
            render([], selected: 0)
            #expect(cards.allSatisfy { $0.superlayer == nil })
        }
    }

    @MainActor @Test func latePreviewReusesThePlaceholderIconAndKeepsCaptionsInPlace() throws {
        let style = SwitcherStyle.default
        let card = WindowCardLayer(cardStyle: style)
        card.bounds = CGRect(origin: .zero, size: style.cardSize)
        let icon = NSImage(size: NSSize(width: 64, height: 64))
        card.update(appName: "Preview", title: "Sonoma.heic", icon: icon, thumbnail: nil,
                    stackedThumbnails: [], groupCount: 1, contentsScale: 2)
        let layers = try #require(card.sublayers)
        let icons = layers.filter { ($0.contents as AnyObject?) === icon }
        try #require(icons.count == 1)
        let imageLayer = icons[0]
        let captions = layers.compactMap { $0 as? CATextLayer }
        let frames = captions.map(\.frame)
        #expect(imageLayer.frame.width > SwitcherMetrics.badgeSize)
        let context = try #require(CGContext(data: nil, width: 50, height: 100, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        card.applyThumbnail(try #require(context.makeImage()), animate: false)
        #expect(imageLayer.frame.width == SwitcherMetrics.badgeSize)
        #expect(captions.map(\.frame) == frames)
        #expect(captions.allSatisfy { $0.frame.maxY < imageLayer.frame.minY })
    }

    @MainActor @Test func lateCapturesFollowTheVisibleGroupAfterFiltering() throws {
        let view = SwitcherView(frame: .zero, style: .default)
        let windows = (1...4).map {
            WindowInfo(id: UInt32($0), pid: 1, appName: "Editor", appBundleID: nil, title: "Document")
        }
        func render(_ item: SwitcherItem) {
            view.render(items: [item], selected: 0, query: "", groupingByApplication: true,
                        showsGroupingToggle: true, iconProvider: { _ in nil }, thumbnailProvider: { _ in nil })
        }
        let context = try #require(CGContext(data: nil, width: 16, height: 8, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(context.makeImage())
        func countImages(in layer: CALayer) -> Int {
            let own = (layer.contents as AnyObject?) === image ? 1 : 0
            return own + (layer.sublayers ?? []).reduce(0) { $0 + countImages(in: $1) }
        }
        func card() throws -> WindowCardLayer {
            let scrollView = try #require(view.subviews.compactMap { $0 as? NSScrollView }.first)
            let document = try #require(scrollView.documentView)
            let sublayers: [CALayer] = document.subviews.flatMap { $0.layer?.sublayers ?? [] }
            let firstCard = sublayers.compactMap { $0 as? WindowCardLayer }.first
            return try #require(firstCard)
        }

        render(SwitcherItem(windows, primaryIndex: 1))
        let grouped = try card()
        view.updateThumbnail(image, for: 4) // Beyond the two visible back previews.
        #expect(countImages(in: grouped) == 0)
        for (i, id) in [2, 1, 3].enumerated() {
            view.updateThumbnail(image, for: UInt32(id))
            #expect(countImages(in: grouped) == i + 1)
        }

        render(SwitcherItem([windows[3]]))
        let filtered = try card()
        view.updateThumbnail(image, for: 1) // Late completion from the previous grouping.
        #expect(countImages(in: filtered) == 0)
        view.updateThumbnail(image, for: 4)
        #expect(countImages(in: filtered) == 1)
    }

    @Test func fanFitsThePreviewAndKeepsTheFrontUpright() {
        let area = CGRect(x: 8, y: 46, width: 160, height: 100)
        for image in [CGSize(width: 100, height: 350), CGSize(width: 400, height: 90), area.size] {
            for count in 1...3 {
                let fan = ThumbnailFan(image: image, in: area, count: count)
                #expect(fan.cards.count == count)
                #expect(fan.cards[0].angle == 0)
                let rect = CGRect(x: -fan.size.width / 2, y: -fan.size.height / 2,
                                  width: fan.size.width, height: fan.size.height)
                for card in fan.cards {
                    let rotated = rect.applying(CGAffineTransform(rotationAngle: card.angle))
                    #expect(area.insetBy(dx: -0.001, dy: -0.001).contains(
                        rotated.offsetBy(dx: card.center.x, dy: card.center.y)))
                }
                if count > 1 {
                    #expect(fan.cards[1].angle < 0)
                    #expect(fan.cards[1].center.x > fan.cards[0].center.x)
                }
                if count == 3 {
                    #expect(fan.cards[2].angle == -fan.cards[1].angle)
                    #expect(fan.cards[2].center.x < fan.cards[0].center.x)
                }
            }
        }
    }

    @MainActor @Test func fanRespondsToLateCapturesAndReusingTheSameFrontImage() throws {
        let card = WindowCardLayer()
        let context = try #require(CGContext(data: nil, width: 160, height: 100, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(context.makeImage())
        func render(_ backs: [CGImage?]) {
            card.update(appName: "Preview", title: "", icon: nil, thumbnail: image,
                        stackedThumbnails: backs, groupCount: 1 + backs.count, contentsScale: 2)
        }
        render([nil, nil])
        let layers = try #require(card.sublayers)
        let front = try #require(layers.first { $0.shadowPath != nil })
        let original = front.frame
        card.updateStackedThumbnail(image, at: 1)
        #expect(front.frame.width < original.width)
        card.updateStackedThumbnail(image, at: 0)
        let tilts = layers.filter { !$0.isHidden && $0.contents != nil }.map { $0.affineTransform().b }
        #expect(tilts.contains { $0 < 0 } && tilts.contains { $0 > 0 })
        render([])
        #expect(front.frame == original)
        #expect(!layers.contains { !$0.isHidden && $0.contents != nil })
    }

    @Test func fewWindowsFitOnOneRow() {
        // 3 windows, plenty of width for far more than 3 columns → single row of exactly 3,
        // not padded out to `maxCols`.
        let result = SwitcherView.computeLayout(count: 3, maxOverlayWidth: 2000)
        #expect(result.columns == 3)
        #expect(result.rows == 1)

        let expectedWidth = 3 * SwitcherStyle.default.cardStride.width - SwitcherMetrics.cardSpacing + SwitcherMetrics.containerPadding * 2
        let expectedHeight = SwitcherStyle.default.cardStride.height - SwitcherMetrics.cardSpacing
            + SwitcherMetrics.containerPadding * 2 + SwitcherMetrics.searchBarHeight
            + SwitcherMetrics.headerGridSpacing
        #expect(result.contentSize.width == expectedWidth)
        #expect(result.contentSize.height == expectedHeight)
    }

    @Test func moreWindowsThanFitWrapIntoAGrid() {
        // Width sized for exactly 3 columns; 7 windows → 3 columns × ceil(7/3) = 3 rows, with the
        // last row left with only 1 card (left-aligned in `render(...)`, not centered — that part
        // isn't covered by this pure function, just documented here).
        let threeColumnsWidth = 3 * SwitcherStyle.default.cardStride.width
        let result = SwitcherView.computeLayout(count: 7, maxOverlayWidth: threeColumnsWidth)
        #expect(result.columns == 3)
        #expect(result.rows == 3)
    }

    @Test func maxColsNeverDropsBelowOneEvenWhenOverlayIsNarrowerThanOneCard() {
        let result = SwitcherView.computeLayout(count: 5, maxOverlayWidth: 10)
        #expect(result.columns == 1)
        #expect(result.rows == 5)
    }

    @Test func zeroWindowsReturnsEmptyLayoutWithNoDivideByZero() {
        // Even the empty case reserves the search bar band — it's fixed overlay chrome, not part
        // of the (empty) grid (task UI-Tweak §2). The width respects `minPanelContentWidth` so
        // the search bar text remains visible when the user types with no results.
        let result = SwitcherView.computeLayout(count: 0, maxOverlayWidth: 2000)
        #expect(result.columns == 0)
        #expect(result.rows == 0)
        #expect(result.contentSize == CGSize(
            width: SwitcherMetrics.minPanelContentWidth,
            height: SwitcherMetrics.containerPadding * 2 + SwitcherMetrics.searchBarHeight
                + SwitcherMetrics.headerGridSpacing + SwitcherMetrics.searchTextHeight
        ))
    }

    @Test func capsViewportWhileRetainingAllRows() {
        let grid = SwitcherView.computeLayout(count: 25, maxOverlayWidth: 1152, maxOverlayHeight: 720)
        #expect(grid.rows == 5)
        #expect(grid.contentSize.height == 720)
        let lastRow = 4 * SwitcherStyle.default.cardStride.height + SwitcherStyle.default.cardSize.height
        #expect(grid.fullHeight == lastRow + 2 * SwitcherMetrics.containerPadding
                + SwitcherMetrics.searchBarHeight + SwitcherMetrics.headerGridSpacing)
    }

    @MainActor @Test func searchKeepsPlacementAndRevealsTheSelectedRow() throws {
        let view = SwitcherView(frame: .zero)
        let windows = (1...200).map {
            SwitcherItem([WindowInfo(id: UInt32($0), pid: 1, appName: "App", appBundleID: nil, title: "Window")])
        }
        func render(_ items: [SwitcherItem], query: String) -> CGSize {
            view.render(items: items, unfilteredCount: windows.count, selected: 0, query: query,
                        groupingByApplication: false, showsGroupingToggle: true,
                        iconProvider: { _ in nil }, thumbnailProvider: { _ in nil }).contentSize
        }
        let initial = render(windows, query: "")
        let scroll = try #require(view.subviews.compactMap { $0 as? NSScrollView }.first)
        view.updateSelection(windows.count - 1)
        #expect(scroll.contentView.bounds.minY > 0)
        view.updateSelection(0)
        #expect(scroll.contentView.bounds.minY == 0)
        let filtered = render([windows[0]], query: "App")
        let empty = render([], query: "Missing")
        #expect(initial.width == filtered.width)
        #expect(empty.width == filtered.width)
        #expect(empty.height < filtered.height)
        #expect(view.placementSize == initial)
        let label = try #require(view.subviews.compactMap { $0 as? NSTextField }.first)
        #expect(!label.isHidden)
        #expect(label.stringValue == String(localized: "No matching windows"))
        _ = render(windows, query: "")
        #expect(label.isHidden)
        #expect(view.placementSize == initial)
    }

    @Test func exactMultipleOfCardStrideRoundsToThatManyColumns() {
        // maxOverlayWidth exactly equal to N cards' worth of stride must not round up to N+1
        // (off-by-one in the floor/`.rounded(.down)` boundary).
        let fourColumnsWidth = 4 * SwitcherStyle.default.cardStride.width
        let result = SwitcherView.computeLayout(count: 10, maxOverlayWidth: fourColumnsWidth)
        #expect(result.columns == 4)
        #expect(result.rows == 3) // ceil(10/4)
    }

    @Test func defaultCardKeepsTheMediumPreviewAndTwoCaptions() {
        let style = SwitcherStyle.default
        #expect(style.thumbnailSize == CGSize(width: 160, height: 100))
        #expect(style.cardSize == CGSize(width: 176, height: 154))
        #expect(style.isDark)
    }

    @Test func hidingWindowTitleShrinksCardByExactlyThatLine() {
        let withTitle = SwitcherStyle(showsWindowTitle: true)
        let without = SwitcherStyle(showsWindowTitle: false)
        // 关掉标题行的卡片矮了「行距 + 标题行高」，宽度不变——是真的少一行，不是留白。
        #expect(withTitle.cardSize.width == without.cardSize.width)
        #expect(withTitle.cardSize.height - without.cardSize.height
            == SwitcherMetrics.labelLineGap + SwitcherMetrics.secondaryHeight)
    }

    @Test func cardSizeOptionScalesThumbnailAndCard() {
        let small = SwitcherStyle(cardSize: .small)
        let medium = SwitcherStyle(cardSize: .medium)
        let large = SwitcherStyle(cardSize: .large)
        #expect(small.thumbnailSize.width < medium.thumbnailSize.width)
        #expect(medium.thumbnailSize.width < large.thumbnailSize.width)
        // 卡片宽度 = 缩略图宽 + 两侧留白，档位之间的差完全来自缩略图。
        #expect(large.cardSize.width - medium.cardSize.width
            == large.thumbnailSize.width - medium.thumbnailSize.width)
    }

    @Test func biggerCardsYieldFewerColumnsForTheSameWidth() {
        let width: CGFloat = 1200
        let smallCols = SwitcherView.computeLayout(count: 20, maxOverlayWidth: width, style: .init(cardSize: .small)).columns
        let largeCols = SwitcherView.computeLayout(count: 20, maxOverlayWidth: width, style: .init(cardSize: .large)).columns
        #expect(smallCols > largeCols)
    }

    @Test func lightStyleDiffersFromDarkInColorsOnly() {
        let dark = SwitcherStyle(isDark: true)
        let light = SwitcherStyle(isDark: false)
        // 明暗只影响配色，不影响任何几何量——否则切换外观会让浮层尺寸跳变。
        #expect(dark.cardSize == light.cardSize)
        #expect(dark.cardStride == light.cardStride)
        #expect(dark.primaryTextColor != light.primaryTextColor)
    }
}
