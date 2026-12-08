import AppKit

/// 「上下滚动」/「轮播」模式:每 N 秒切换显示下一条 item,带 300ms 垂直滑入 + 淡入。
/// 比真正的连续滚动眼花少很多,菜单栏空间合适。
final class CarouselTickerView: NSView {
    private struct SlotBitmap {
        let image: CGImage?
        let size: NSSize
    }

    /// 单条 item 的渲染结果。
    private var items: [NSAttributedString] = []
    private var slotBitmaps: [SlotBitmap] = []
    private var slotScale: CGFloat = 0
    private var currentIndex: Int = 0
    /// 当前 transition 进度,0..1,1 表示完全到达 currentIndex,0 表示从上一条刚开始切。
    private var transition: CGFloat = 1
    private var transitionStart: CFTimeInterval = 0
    private let transitionDuration: CFTimeInterval = 0.35
    /// 每条停留秒数,通过 controller 注入(配置里调)
    var dwell: CFTimeInterval = 4 {
        didSet {
            if oldValue != dwell { updateSchedule() }
        }
    }
    private var lastSwitch: CFTimeInterval = 0
    private var dwellTimer: Timer?
    private var pausedDwellElapsed: CFTimeInterval = 0
    private var displayLink: CVDisplayLink?
    private var displayLinkRunning: Bool = false
    private var screensAsleep: Bool = false
    private var workspaceObservers: [NSObjectProtocol] = []
    private let callbackLock = NSLock()
    private var stepPending: Bool = false
    private var paused: Bool = false

    /// 由 controller 同步过来的 hover 状态
    var hovered: Bool = false {
        didSet {
            if oldValue != hovered { handlePauseStateChange() }
        }
    }
    var pauseOnHover: Bool = true {
        didSet {
            if oldValue != pauseOnHover { handlePauseStateChange() }
        }
    }
    /// 动画帧或数据更新后通知 controller 重新捕图
    var onContentChanged: (() -> Void)?

    let iconWidth: CGFloat = 18
    var preferredTotalWidth: CGFloat?
    var showsIcon: Bool = true
    var visibleTextWidth: CGFloat = 200
    var privacyHidden: Bool = false {
        didSet {
            if oldValue != privacyHidden { handlePauseStateChange() }
        }
    }
    /// 没有任何可见内容时仍保留一点点击区域,但不显示占位文字。
    private let emptyHitTargetWidth: CGFloat = 24

    // Pre-rasterized shared elements & reusable context
    private var iconImage: CGImage?
    private var iconScale: CGFloat = 0
    private var privacyDotsImage: CGImage?
    private var privacyDotsSize: NSSize = .zero
    private var privacyDotsScale: CGFloat = 0
    private var canvasContext: CGContext?
    private var canvasPixelSize: (width: Int, height: Int) = (0, 0)

    var totalWidth: CGFloat {
        if items.isEmpty {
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

    private var isEffectivelyPaused: Bool {
        paused || (pauseOnHover && hovered) || privacyHidden || screensAsleep || items.count <= 1
    }

    override var isFlipped: Bool { false }
    override var allowsVibrancy: Bool { false }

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
            self?.handlePauseStateChange()
        })
        workspaceObservers.append(nc.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            self?.screensAsleep = false
            self?.handlePauseStateChange()
        })
    }

    func setPaused(_ value: Bool) {
        guard paused != value else { return }
        paused = value
        handlePauseStateChange()
    }

    func update(items: [NSAttributedString]) {
        self.items = items
        if currentIndex >= items.count { currentIndex = 0 }
        let sizes = items.map { $0.size() }
        let maxW = sizes.map(\.width).max() ?? 0
        if maxW > 0 {
            visibleTextWidth = min(360, max(100, maxW + 8))
        } else {
            visibleTextWidth = 0
        }
        rebuildSlotBitmaps(sizes: sizes)
        needsDisplay = true
        // Do NOT reset dwell deadline on periodic quote updates; only ensure schedule exists.
        updateSchedule()
        onContentChanged?()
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

    private func rebuildSlotBitmaps(sizes: [NSSize]) {
        let scale = currentBackingScale
        var out: [SlotBitmap] = []
        out.reserveCapacity(items.count)
        let activeAppearance = appearance ?? NSAppearance(named: .darkAqua)
        for (item, sz) in zip(items, sizes) {
            guard item.length > 0, sz.width > 0, sz.height > 0 else {
                out.append(SlotBitmap(image: nil, size: sz))
                continue
            }
            let pw = max(1, Int((ceil(sz.width) * scale).rounded(.up)))
            let ph = max(1, Int((ceil(sz.height) * scale).rounded(.up)))
            guard let ctx = makeBitmapContext(pixelWidth: pw, pixelHeight: ph, scale: scale) else {
                out.append(SlotBitmap(image: nil, size: sz))
                continue
            }
            let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
            let prev = NSGraphicsContext.current
            NSGraphicsContext.current = nsCtx
            activeAppearance?.performAsCurrentDrawingAppearance {
                item.draw(at: .zero)
            }
            NSGraphicsContext.current = prev
            out.append(SlotBitmap(image: ctx.makeImage(), size: sz))
        }
        slotBitmaps = out
        slotScale = scale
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

        if slotScale != scale && !items.isEmpty {
            rebuildSlotBitmaps(sizes: items.map { $0.size() })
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
        } else if !slotBitmaps.isEmpty {
            let safeIdx = min(currentIndex, slotBitmaps.count - 1)
            let slot = slotBitmaps[safeIdx]
            if let slotImg = slot.image {
                let slideY: CGFloat = (1 - transition) * -6
                ctx.saveGState()
                ctx.clip(to: textRect)
                ctx.setAlpha(transition)
                let textY = (height - slot.size.height) / 2 + slideY
                ctx.draw(slotImg, in: CGRect(
                    x: textRect.minX,
                    y: textY,
                    width: ceil(slot.size.width),
                    height: ceil(slot.size.height)
                ))
                ctx.restoreGState()
            }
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

    // MARK: scheduling & display link (zero-wakeup dwell, on-demand transition)

    private func setupDisplayLink() {
        var dl: CVDisplayLink?
        CVDisplayLinkCreateWithActiveCGDisplays(&dl)
        guard let dl = dl else { return }
        displayLink = dl
        let opaqueSelf = Unmanaged.passUnretained(self).toOpaque()
        CVDisplayLinkSetOutputCallback(dl, { _, inNow, _, _, _, ctx in
            guard let ctx = ctx else { return kCVReturnSuccess }
            let view = Unmanaged<CarouselTickerView>.fromOpaque(ctx).takeUnretainedValue()
            view.callbackLock.lock()
            let alreadyPending = view.stepPending
            if !alreadyPending { view.stepPending = true }
            view.callbackLock.unlock()
            if alreadyPending { return kCVReturnSuccess }

            let now = inNow.pointee
            let t = CFTimeInterval(now.hostTime) / CFTimeInterval(CVGetHostClockFrequency())
            DispatchQueue.main.async {
                view.callbackLock.lock()
                view.stepPending = false
                view.callbackLock.unlock()
                view.step(now: t)
            }
            return kCVReturnSuccess
        }, opaqueSelf)
    }

    private func startDisplayLinkIfNeeded() {
        guard let dl = displayLink, !displayLinkRunning else { return }
        CVDisplayLinkStart(dl)
        displayLinkRunning = true
    }

    private func stopDisplayLinkIfNeeded() {
        guard let dl = displayLink, displayLinkRunning else { return }
        CVDisplayLinkStop(dl)
        displayLinkRunning = false
    }

    private func handlePauseStateChange() {
        if isEffectivelyPaused {
            if transition >= 1 && lastSwitch > 0 {
                pausedDwellElapsed = min(dwell, max(0, CACurrentMediaTime() - lastSwitch))
            }
            dwellTimer?.invalidate()
            dwellTimer = nil
            stopDisplayLinkIfNeeded()
        } else {
            if transition >= 1 && pausedDwellElapsed > 0 {
                lastSwitch = CACurrentMediaTime() - pausedDwellElapsed
            }
            pausedDwellElapsed = 0
            updateSchedule()
        }
    }

    private func updateSchedule() {
        guard !isEffectivelyPaused else {
            dwellTimer?.invalidate()
            dwellTimer = nil
            stopDisplayLinkIfNeeded()
            return
        }

        if transition < 1 {
            dwellTimer?.invalidate()
            dwellTimer = nil
            startDisplayLinkIfNeeded()
            return
        }

        stopDisplayLinkIfNeeded()
        let now = CACurrentMediaTime()
        if lastSwitch == 0 {
            lastSwitch = now
        }
        let elapsed = max(0, now - lastSwitch)
        let remaining = max(0.05, dwell - elapsed)

        dwellTimer?.invalidate()
        let timer = Timer(timeInterval: remaining, repeats: false) { [weak self] _ in
            self?.beginTransition()
        }
        timer.tolerance = min(0.05, remaining * 0.1)
        RunLoop.main.add(timer, forMode: .common)
        dwellTimer = timer
    }

    private func beginTransition() {
        dwellTimer = nil
        guard !isEffectivelyPaused, items.count > 1 else { return }
        currentIndex = (currentIndex + 1) % items.count
        let now = CACurrentMediaTime()
        transitionStart = now
        transition = 0
        lastSwitch = now
        pausedDwellElapsed = 0
        needsDisplay = true
        onContentChanged?()
        startDisplayLinkIfNeeded()
    }

    private func stopAnimation() {
        dwellTimer?.invalidate()
        dwellTimer = nil
        stopDisplayLinkIfNeeded()
        displayLink = nil
    }

    func invalidateAnimation() {
        stopAnimation()
    }

    private func step(now: CFTimeInterval) {
        guard displayLinkRunning, !isEffectivelyPaused else {
            stopDisplayLinkIfNeeded()
            return
        }

        if transition < 1 {
            let hostNow = CACurrentMediaTime()
            let p = min(1, (hostNow - transitionStart) / transitionDuration)
            transition = CGFloat(easeOut(p))
            needsDisplay = true
            onContentChanged?()
            if transition >= 1 {
                lastSwitch = hostNow
                updateSchedule()
            }
        } else {
            updateSchedule()
        }
    }

    private func easeOut(_ t: CFTimeInterval) -> CFTimeInterval {
        // 三次缓出,过渡末段更平
        let u = 1 - t
        return 1 - u * u * u
    }

    override func draw(_ dirtyRect: NSRect) {
        if showsIcon {
            drawIcon(in: NSRect(x: 2, y: (bounds.height - iconWidth) / 2, width: iconWidth, height: iconWidth))
        }

        let textRect = NSRect(
            x: leadingTextX,
            y: 0,
            width: max(20, totalWidth - leadingTextX - 4),
            height: bounds.height
        )

        if privacyHidden {
            let dots = NSAttributedString(string: "•••", attributes: [
                .font: NSFont.systemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .semibold),
                .foregroundColor: NSColor.secondaryLabelColor
            ])
            let p = NSPoint(x: textRect.minX + 4, y: textRect.midY - dots.size().height / 2)
            dots.draw(at: p)
            return
        }

        guard !items.isEmpty else { return }

        let safeIdx = min(currentIndex, items.count - 1)
        let current = items[safeIdx]
        // transition: 0 → 1.从上往下滑入(从 y=-6 到 y=0),配 alpha 0..1
        let slideY: CGFloat = (1 - transition) * -6
        let alpha = transition

        let ctx = NSGraphicsContext.current?.cgContext
        ctx?.saveGState()
        NSBezierPath(rect: textRect).addClip()

        // 重绘 alpha
        ctx?.setAlpha(alpha)
        let textY = (bounds.height - current.size().height) / 2 + slideY
        current.draw(at: NSPoint(x: textRect.minX, y: textY))
        ctx?.restoreGState()
    }

    private func drawIcon(in rect: NSRect) {
        MenuBarIcon.draw(in: rect)
    }
}
