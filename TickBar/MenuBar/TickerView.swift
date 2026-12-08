import AppKit

/// 自绘的滚动 ticker 视图。绘制一个 P 图标 + 不停向左滚动的 NSAttributedString。
final class TickerView: NSView {
    /// ticker 内容(纯文本部分,不含图标)。
    private var attributed: NSAttributedString = NSAttributedString()
    /// 当前滚动偏移量(像素,>=0)。
    private var offset: CGFloat = 0
    /// 滚动速度(像素 / 秒)。
    var pixelsPerSecond: CGFloat = 30
    /// 是否在 hover 时暂停。
    var pauseOnHover: Bool = true {
        didSet {
            if oldValue != pauseOnHover { updateAnimationRunning() }
        }
    }
    /// 由 controller 同步过来的 hover 状态(view 不在 window 里,自己监听不到)
    var hovered: Bool = false {
        didSet {
            if oldValue != hovered { updateAnimationRunning() }
        }
    }
    private var paused: Bool = false
    /// 动画帧或数据更新后,通知 controller 重新捕图。
    var onContentChanged: (() -> Void)?
    private var displayLink: CVDisplayLink?
    private var displayLinkRunning: Bool = false
    private var lastTimestamp: CFTimeInterval = 0
    private var screensAsleep: Bool = false
    private var workspaceObservers: [NSObjectProtocol] = []
    private let callbackLock = NSLock()
    private var stepPending: Bool = false
    /// 文字与图标之间的间距。
    let iconWidth: CGFloat = 18
    var preferredTotalWidth: CGFloat?
    var showsIcon: Bool = true
    /// 滚动文字可视区宽度(超出会被裁剪)。
    var visibleTextWidth: CGFloat = 280
    /// 隐私模式:屏幕共享或用户手动开启时,只显示图标和 "•••",不绘制具体行情。
    var privacyHidden: Bool = false {
        didSet {
            if oldValue != privacyHidden { updateAnimationRunning() }
        }
    }
    /// 没有任何可见内容时仍保留一点点击区域,但不显示占位文字。
    private let emptyHitTargetWidth: CGFloat = 24

    /// 文字宽度(单条 attributed 的渲染宽度)。
    private var attributedWidth: CGFloat = 0
    private var attributedSize: NSSize = .zero
    /// 在滚动循环中,接缝间隔(单条结尾与下一次开头之间的空白)。
    private let loopGap: CGFloat = 24

    // MARK: Pre-rasterized bitmaps & reusable compositing context
    private var stripImage: CGImage?
    private var stripScale: CGFloat = 0
    private var iconImage: CGImage?
    private var iconScale: CGFloat = 0
    private var privacyDotsImage: CGImage?
    private var privacyDotsSize: NSSize = .zero
    private var privacyDotsScale: CGFloat = 0
    private var canvasContext: CGContext?
    private var canvasPixelSize: (width: Int, height: Int) = (0, 0)
    private var lastRenderedQuantizedOffset: CGFloat = -1

    override var isFlipped: Bool { false }

    /// 关键:关掉 vibrancy。
    /// NSStatusBarButton 默认会把其子 view 的绘制结果套上 vibrancy 滤镜,
    /// 导致红色文字在滚动到不同壁纸区域时被混色成橙色 / 粉色。
    /// 这里强制返回 false,确保我们设定的 NSColor 1:1 渲染。
    override var allowsVibrancy: Bool { false }

    var totalWidth: CGFloat {
        if attributed.length == 0 {
            return emptyHitTargetWidth
        }
        if let preferredTotalWidth {
            return max(40, preferredTotalWidth)
        }
        return leadingTextX + visibleTextWidth + 4
    }

    private var leadingTextX: CGFloat {
        showsIcon ? iconWidth + 6 : 2
    }

    private var currentBackingScale: CGFloat {
        window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
    }

    // MARK: lifecycle

    override init(frame: NSRect) {
        super.init(frame: frame)
        commonInit()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        wantsLayer = true
        layer?.backgroundColor = .clear
        appearance = NSAppearance(named: .darkAqua)
        setupDisplayLink()
        observeScreenSleep()
        updateAnimationRunning()
    }

    deinit {
        for observer in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        stopAnimation()
    }

    private func observeScreenSleep() {
        let nc = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(nc.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            self?.screensAsleep = true
            self?.updateAnimationRunning()
        })
        workspaceObservers.append(nc.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            self?.screensAsleep = false
            self?.updateAnimationRunning()
        })
    }

    // MARK: data

    func update(attributed: NSAttributedString) {
        self.attributed = attributed
        let size = attributed.size()
        self.attributedSize = size
        self.attributedWidth = size.width
        if attributedWidth > 0 {
            visibleTextWidth = min(520, max(20, attributedWidth + 8))
        } else {
            visibleTextWidth = 0
        }
        if attributedWidth + loopGap > 0 {
            offset = offset.truncatingRemainder(dividingBy: attributedWidth + loopGap)
            if offset < 0 { offset += attributedWidth + loopGap }
        }
        rebuildStripImage()
        lastRenderedQuantizedOffset = -1
        needsDisplay = true
        updateAnimationRunning()
        onContentChanged?()
    }

    func setPaused(_ value: Bool) {
        guard paused != value else { return }
        paused = value
        updateAnimationRunning()
    }

    // MARK: pre-rasterization

    private func makeBitmapContext(pixelWidth: Int, pixelHeight: Int, scale: CGFloat) -> CGContext? {
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        return ctx
    }

    private func rebuildStripImage() {
        guard attributed.length > 0, attributedSize.width > 0, attributedSize.height > 0 else {
            stripImage = nil
            return
        }
        let scale = currentBackingScale
        let pw = max(1, Int((ceil(attributedSize.width) * scale).rounded(.up)))
        let ph = max(1, Int((ceil(attributedSize.height) * scale).rounded(.up)))
        guard let ctx = makeBitmapContext(pixelWidth: pw, pixelHeight: ph, scale: scale) else {
            stripImage = nil
            return
        }
        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
        let prev = NSGraphicsContext.current
        NSGraphicsContext.current = nsCtx
        (appearance ?? NSAppearance(named: .darkAqua))?.performAsCurrentDrawingAppearance {
            attributed.draw(at: .zero)
        }
        NSGraphicsContext.current = prev
        stripImage = ctx.makeImage()
        stripScale = scale
    }

    private func ensureIconImage(scale: CGFloat) -> CGImage? {
        if let iconImage, iconScale == scale { return iconImage }
        let pw = max(1, Int((iconWidth * scale).rounded(.up)))
        let ph = max(1, Int((iconWidth * scale).rounded(.up)))
        guard let ctx = makeBitmapContext(pixelWidth: pw, pixelHeight: ph, scale: scale) else { return nil }
        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
        let prev = NSGraphicsContext.current
        NSGraphicsContext.current = nsCtx
        MenuBarIcon.draw(in: NSRect(x: 0, y: 0, width: iconWidth, height: iconWidth))
        NSGraphicsContext.current = prev
        iconImage = ctx.makeImage()
        iconScale = scale
        return iconImage
    }

    private func ensurePrivacyDotsImage(scale: CGFloat) -> (image: CGImage?, size: NSSize) {
        if let privacyDotsImage, privacyDotsScale == scale {
            return (privacyDotsImage, privacyDotsSize)
        }
        let dots = NSAttributedString(string: "•••", attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .semibold),
            .foregroundColor: NSColor.secondaryLabelColor
        ])
        let size = dots.size()
        let pw = max(1, Int((ceil(size.width) * scale).rounded(.up)))
        let ph = max(1, Int((ceil(size.height) * scale).rounded(.up)))
        guard let ctx = makeBitmapContext(pixelWidth: pw, pixelHeight: ph, scale: scale) else {
            return (nil, size)
        }
        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
        let prev = NSGraphicsContext.current
        NSGraphicsContext.current = nsCtx
        (appearance ?? NSAppearance(named: .darkAqua))?.performAsCurrentDrawingAppearance {
            dots.draw(at: .zero)
        }
        NSGraphicsContext.current = prev
        privacyDotsImage = ctx.makeImage()
        privacyDotsSize = size
        privacyDotsScale = scale
        return (privacyDotsImage, size)
    }

    private func ensureCanvasContext(width: CGFloat, height: CGFloat, scale: CGFloat) -> CGContext? {
        let pw = max(1, Int((width * scale).rounded(.up)))
        let ph = max(1, Int((height * scale).rounded(.up)))
        if let ctx = canvasContext, canvasPixelSize.width == pw, canvasPixelSize.height == ph {
            return ctx
        }
        guard let ctx = makeBitmapContext(pixelWidth: pw, pixelHeight: ph, scale: scale) else { return nil }
        canvasContext = ctx
        canvasPixelSize = (pw, ph)
        return ctx
    }

    func renderImage() -> NSImage {
        let width = totalWidth
        let height: CGFloat = 22
        let size = NSSize(width: width, height: height)
        let scale = currentBackingScale

        if stripScale != scale && attributed.length > 0 {
            rebuildStripImage()
        }

        guard let ctx = ensureCanvasContext(width: width, height: height, scale: scale) else {
            return NSImage(size: size)
        }

        ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))

        if showsIcon, let icon = ensureIconImage(scale: scale) {
            ctx.draw(icon, in: CGRect(x: 2, y: (height - iconWidth) / 2, width: iconWidth, height: iconWidth))
        }

        let textRect = CGRect(
            x: leadingTextX,
            y: 0,
            width: max(20, width - leadingTextX - 4),
            height: height
        )

        if privacyHidden {
            let (dotsImg, dotsSz) = ensurePrivacyDotsImage(scale: scale)
            if let dotsImg {
                ctx.draw(dotsImg, in: CGRect(
                    x: textRect.minX + 4,
                    y: textRect.midY - dotsSz.height / 2,
                    width: ceil(dotsSz.width),
                    height: ceil(dotsSz.height)
                ))
            }
        } else if let stripImage, attributedWidth > 0 {
            ctx.saveGState()
            ctx.clip(to: textRect)
            let textY = (height - attributedSize.height) / 2
            let stripW = ceil(attributedSize.width)
            let stripH = ceil(attributedSize.height)
            let snappedOffset = (offset * scale).rounded() / scale
            let drawX = textRect.minX - snappedOffset
            ctx.draw(stripImage, in: CGRect(x: drawX, y: textY, width: stripW, height: stripH))
            let next = drawX + attributedWidth + loopGap
            if next < textRect.maxX {
                ctx.draw(stripImage, in: CGRect(x: next, y: textY, width: stripW, height: stripH))
            }
            ctx.restoreGState()
        }

        let image = NSImage(size: size)
        if let cgImage = ctx.makeImage() {
            let rep = NSBitmapImageRep(cgImage: cgImage)
            rep.size = size
            image.addRepresentation(rep)
        }
        image.isTemplate = false
        return image
    }

    // MARK: animation

    private func setupDisplayLink() {
        var dl: CVDisplayLink?
        CVDisplayLinkCreateWithActiveCGDisplays(&dl)
        guard let dl = dl else { return }
        displayLink = dl
        let opaqueSelf = Unmanaged.passUnretained(self).toOpaque()
        CVDisplayLinkSetOutputCallback(dl, { _, inNow, _, _, _, displayLinkContext in
            guard let context = displayLinkContext else { return kCVReturnSuccess }
            let view = Unmanaged<TickerView>.fromOpaque(context).takeUnretainedValue()
            view.callbackLock.lock()
            let alreadyPending = view.stepPending
            if !alreadyPending { view.stepPending = true }
            view.callbackLock.unlock()
            if alreadyPending { return kCVReturnSuccess }

            let now = inNow.pointee
            let timestamp = CFTimeInterval(now.hostTime) / CFTimeInterval(CVGetHostClockFrequency())
            DispatchQueue.main.async {
                view.callbackLock.lock()
                view.stepPending = false
                view.callbackLock.unlock()
                view.step(timestamp: timestamp)
            }
            return kCVReturnSuccess
        }, opaqueSelf)
    }

    private func updateAnimationRunning() {
        let shouldRun = !paused && !(pauseOnHover && hovered) && !privacyHidden && !screensAsleep && attributedWidth > 0
        guard let dl = displayLink else { return }
        if shouldRun && !displayLinkRunning {
            lastTimestamp = 0
            CVDisplayLinkStart(dl)
            displayLinkRunning = true
        } else if !shouldRun && displayLinkRunning {
            CVDisplayLinkStop(dl)
            displayLinkRunning = false
            lastTimestamp = 0
        }
    }

    private func stopAnimation() {
        if let dl = displayLink {
            if displayLinkRunning { CVDisplayLinkStop(dl) }
        }
        displayLinkRunning = false
        displayLink = nil
        lastTimestamp = 0
    }

    func invalidateAnimation() {
        stopAnimation()
    }

    private func step(timestamp: CFTimeInterval) {
        guard displayLinkRunning else { return }
        defer { lastTimestamp = timestamp }
        if lastTimestamp == 0 { return }
        let dt = timestamp - lastTimestamp
        if dt <= 0 || dt > 0.2 { return }
        if paused || (pauseOnHover && hovered) || privacyHidden || screensAsleep { return }
        if attributedWidth <= 0 { return }

        offset += CGFloat(dt) * pixelsPerSecond
        let cycle = attributedWidth + loopGap
        if offset > cycle { offset -= cycle }

        let scale = currentBackingScale
        let quantized = (offset * scale).rounded() / scale
        if quantized != lastRenderedQuantizedOffset {
            lastRenderedQuantizedOffset = quantized
            needsDisplay = true
            onContentChanged?()
        }
    }

    // MARK: draw

    override func draw(_ dirtyRect: NSRect) {
        let ctx = NSGraphicsContext.current?.cgContext

        // P 图标(左侧)
        if showsIcon {
            drawIcon(in: NSRect(x: 2, y: (bounds.height - iconWidth) / 2, width: iconWidth, height: iconWidth))
        }

        let textRect = NSRect(
            x: leadingTextX,
            y: 0,
            width: max(20, totalWidth - leadingTextX - 4),
            height: bounds.height
        )

        // 隐私模式:不渲染数字,只展示一串占位符
        if privacyHidden {
            let dots = NSAttributedString(string: "•••", attributes: [
                .font: NSFont.systemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .semibold),
                .foregroundColor: NSColor.secondaryLabelColor
            ])
            let size = dots.size()
            let p = NSPoint(
                x: textRect.minX + 4,
                y: textRect.midY - size.height / 2
            )
            dots.draw(at: p)
            return
        }

        ctx?.saveGState()
        NSBezierPath(rect: textRect).addClip()
        let textY = (bounds.height - attributedSize.height) / 2

        // 主串
        let drawX = textRect.minX - offset
        attributed.draw(at: NSPoint(x: drawX, y: textY))
        // 接缝:再绘一份在右边
        let next = drawX + attributedWidth + loopGap
        attributed.draw(at: NSPoint(x: next, y: textY))
        ctx?.restoreGState()
    }

    private func drawIcon(in rect: NSRect) {
        MenuBarIcon.draw(in: rect)
    }
}
