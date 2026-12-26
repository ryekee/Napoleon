import AppKit
import QuartzCore

/// 以正面窗口的比例计算整副预览的外接框，再一起缩放。坐标从左下角起算。
struct ThumbnailFan {
    struct Card {
        let center: CGPoint
        let angle: CGFloat
    }

    let size: CGSize
    let cards: [Card]

    init(image: CGSize, in area: CGRect, count: Int) {
        guard count > 1 else {
            let scale = min(area.width / image.width, area.height / image.height)
            size = CGSize(width: image.width * scale, height: image.height * scale)
            cards = [Card(center: CGPoint(x: area.midX, y: area.midY), angle: 0)]
            return
        }
        let angle = CGFloat.pi / 15
        let dx = image.width * 0.17
        let dy = image.height * 0.055
        let turns: [CGFloat] = count == 2 ? [0, -1] : [0, -1, 1]
        let rect = CGRect(x: -image.width / 2, y: -image.height / 2, width: image.width, height: image.height)
        let poses = turns.map { turn in
            Card(center: CGPoint(x: -turn * dx, y: turn == 0 ? 0 : dy), angle: turn * angle)
        }
        let bounds = poses.reduce(rect) { result, card in
            let rotated = rect.applying(CGAffineTransform(rotationAngle: card.angle))
            return result.union(rotated.offsetBy(dx: card.center.x, dy: card.center.y))
        }
        let scale = min(area.width / bounds.width, area.height / bounds.height)
        size = CGSize(width: image.width * scale, height: image.height * scale)
        cards = poses.map {
            Card(center: CGPoint(x: area.midX + ($0.center.x - bounds.midX) * scale,
                                 y: area.midY + ($0.center.y - bounds.midY) * scale), angle: $0.angle)
        }
    }
}

/// 按窗口复用的卡片。宿主视图向下排布卡片，卡片内部的图层从底边向上布局。
/// 预览和大图标共用上方区域，异步收到截图时文字和点击区域都不移动。
final class WindowCardLayer: CALayer {
    private let cardStyle: SwitcherStyle
    private let stackedThumbnails = [CALayer(), CALayer()]
    private let previewShadow = CALayer()
    private let preview = CALayer()
    private var icons: [CALayer] = []
    private let primaryLabel = CATextLayer()
    private let secondaryLabel = CATextLayer()
    private var currentThumbnail: CGImage?

    private var previewArea: CGRect {
        CGRect(x: SwitcherMetrics.cardPadding,
               y: SwitcherMetrics.cardPadding + cardStyle.labelStripHeight + SwitcherMetrics.captionGap,
               width: cardStyle.thumbnailSize.width, height: cardStyle.thumbnailSize.height)
    }

    init(cardStyle: SwitcherStyle) {
        self.cardStyle = cardStyle
        super.init()
        setUp()
    }

    override convenience init() {
        self.init(cardStyle: .default)
    }

    override init(layer: Any) {
        cardStyle = (layer as? WindowCardLayer)?.cardStyle ?? .default
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setUp() {
        isGeometryFlipped = true
        actions = ["position": NSNull(), "bounds": NSNull(), "backgroundColor": NSNull()]
        cornerRadius = SwitcherMetrics.cardCornerRadius
        cornerCurve = .continuous
        setSelected(false)

        for layer in stackedThumbnails + [preview] {
            layer.cornerRadius = SwitcherMetrics.thumbnailCornerRadius
            layer.cornerCurve = .continuous
            layer.masksToBounds = true
            layer.borderWidth = 0.5
            layer.borderColor = cardStyle.thumbnailBorderColor
            layer.contentsGravity = .resizeAspectFill
        }
        for layer in stackedThumbnails.reversed() {
            layer.isHidden = true
            addSublayer(layer)
        }
        previewShadow.shadowColor = NSColor.black.cgColor
        previewShadow.shadowOpacity = cardStyle.thumbnailShadowOpacity
        previewShadow.shadowRadius = 3
        previewShadow.shadowOffset = CGSize(width: 0, height: -1)
        previewShadow.isHidden = true
        addSublayer(previewShadow)
        previewShadow.addSublayer(preview)

        configure(primaryLabel, size: 13, weight: .semibold, color: cardStyle.primaryTextColor)
        if cardStyle.showsWindowTitle {
            configure(secondaryLabel, size: 11, weight: .regular, color: cardStyle.secondaryTextColor)
        }
    }

    private func configure(_ label: CATextLayer, size: CGFloat, weight: NSFont.Weight, color: CGColor) {
        label.fontSize = size
        label.font = NSFont.systemFont(ofSize: size, weight: weight)
        label.foregroundColor = color
        label.alignmentMode = .center
        label.truncationMode = .end
        addSublayer(label)
    }

    func setSelected(_ selected: Bool) {
        backgroundColor = cardStyle.cardFill(selected: selected)
    }

    func update(
        appName: String,
        title: String,
        icon: NSImage?,
        thumbnail: CGImage?,
        stackedThumbnails: [CGImage?],
        groupCount: Int,
        contentsScale: CGFloat
    ) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        for layer in [self, previewShadow, preview, primaryLabel, secondaryLabel] + self.stackedThumbnails {
            layer.contentsScale = contentsScale
        }
        let caption = cardStyle.caption(title: title, appName: appName)
        primaryLabel.string = caption.primary
        secondaryLabel.string = caption.secondary
        secondaryLabel.isHidden = caption.secondary == nil
        let inset = SwitcherMetrics.cardPadding
        let available = cardStyle.labelStripHeight - SwitcherMetrics.primaryHeight
        primaryLabel.frame = CGRect(x: inset, y: inset + (caption.secondary == nil ? available / 2 : available),
                                    width: previewArea.width, height: SwitcherMetrics.primaryHeight)
        secondaryLabel.frame = CGRect(x: inset, y: inset, width: previewArea.width, height: SwitcherMetrics.secondaryHeight)

        while icons.count < groupCount {
            let layer = CALayer()
            layer.contentsGravity = .resizeAspect
            layer.shadowOpacity = 0.24
            layer.shadowRadius = 2
            layer.shadowOffset = CGSize(width: 0, height: -1)
            icons.append(layer)
            addSublayer(layer)
        }
        while icons.count > groupCount {
            icons.removeLast().removeFromSuperlayer()
        }
        for layer in icons {
            layer.contentsScale = contentsScale
            layer.contents = icon
        }
        for (index, layer) in self.stackedThumbnails.enumerated() {
            layer.contents = index < stackedThumbnails.count ? stackedThumbnails[index] : nil
        }
        if let thumbnail { currentThumbnail = thumbnail }
        layoutThumbnails()
    }

    /// 有截图时图标贴在截图下沿，否则同一组图标居中放大，不再重复显示角标。
    private func layoutIcons() {
        let hasPreview = currentThumbnail != nil
        let area = previewArea
        let size = hasPreview ? SwitcherMetrics.badgeSize : min(88, area.height * 0.8)
        let gaps = CGFloat(max(0, icons.count - 1))
        let step = min(size * 0.56, (area.width - size) / max(1, gaps))
        let x = area.midX - (size + step * gaps) / 2
        let y = hasPreview ? previewShadow.frame.minY - 5 : area.midY - size / 2
        for (index, icon) in icons.enumerated() {
            icon.frame = CGRect(x: (x + CGFloat(index) * step).rounded(), y: y.rounded(),
                                width: size, height: size)
        }
    }

    private func layoutThumbnails() {
        defer { layoutIcons() }
        let backs = stackedThumbnails.filter { $0.contents != nil }
        for layer in stackedThumbnails { layer.isHidden = currentThumbnail == nil || layer.contents == nil }
        guard let image = currentThumbnail else { return }

        let fan = ThumbnailFan(image: CGSize(width: image.width, height: image.height),
                               in: previewArea, count: 1 + backs.count)
        for (layer, card) in zip([previewShadow] + backs, fan.cards) {
            layer.bounds = CGRect(origin: .zero, size: fan.size)
            layer.position = card.center
            layer.setAffineTransform(CGAffineTransform(rotationAngle: card.angle))
        }
        preview.frame = previewShadow.bounds
        let radius = SwitcherMetrics.thumbnailCornerRadius
        previewShadow.shadowPath = CGPath(roundedRect: preview.bounds, cornerWidth: radius,
                                          cornerHeight: radius, transform: nil)
        preview.contents = image
        previewShadow.isHidden = false
    }

    func updateStackedThumbnail(_ image: CGImage?, at index: Int) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stackedThumbnails[index].contents = image
        layoutThumbnails()
        CATransaction.commit()
    }

    func applyThumbnail(_ image: CGImage, animate: Bool = true) {
        guard currentThumbnail !== image else { return }
        let first = currentThumbnail == nil
        currentThumbnail = image
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        layoutThumbnails()
        if animate && first && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = SwitcherMetrics.fadeInDuration
            previewShadow.add(fade, forKey: "preview")
        }
    }
}
