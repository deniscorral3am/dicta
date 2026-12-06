import Cocoa

// MARK: - La burbuja

final class PillView: NSView {
    enum Mode: Equatable { case idle, hold, handsFree, working, message(String) }
    var mode: Mode = .idle
    var levels = [Float](repeating: 0, count: 16)
    var phase: CGFloat = 0
    var expand: CGFloat = 0, target: CGFloat = 0
    var appear: CGFloat = 0, appearTarget: CGFloat = 1
    var hover: CGFloat = 0, hoverTarget: CGFloat = 0
    var scale: CGFloat = 1
    private(set) var pillRect = NSRect.zero

    var onClick: (() -> Void)?
    var onDragEnd: (() -> Void)?
    var draggable = true

    func push(_ l: Float) { levels.removeFirst(); levels.append(l) }

    var animating: Bool {
        abs(expand - target) > 0.005 || abs(appear - appearTarget) > 0.005 || abs(hover - hoverTarget) > 0.005
            || mode == .hold || mode == .handsFree || mode == .working
            || levels.contains { $0 > 0.001 }
    }

    func tick(_ dt: CGFloat) {
        phase += dt * 3.2
        let k = min(1, dt * 14)
        expand += (target - expand) * k
        appear += (appearTarget - appear) * min(1, dt * 10)
        hover += (hoverTarget - hover) * k
        switch mode { case .hold, .handsFree: break; default: levels = levels.map { $0 * 0.85 < 0.001 ? 0 : $0 * 0.85 } }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard appear > 0.01 else { pillRect = .zero; return }
        let s = scale
        var maxW: CGFloat = 150
        if case .message(let m) = mode {
            let w = (m as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13 * s, weight: .semibold)]).width
            maxW = w / s + 36
        }
        let idleW: CGFloat = 44 + 14 * hover, idleH: CGFloat = 10 + 4 * hover
        let w = (idleW + (maxW - idleW) * expand) * s
        let h = (idleH + (36 - idleH) * expand) * s * (0.7 + 0.3 * appear)
        let r = NSRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
        pillRect = r
        let ctx = NSGraphicsContext.current?.cgContext

        // sombra suave
        ctx?.saveGState()
        ctx?.setShadow(offset: CGSize(width: 0, height: -2 * s), blur: 10 * s, color: NSColor.black.withAlphaComponent(0.35 * appear * max(expand, 0.4)).cgColor)
        let path = NSBezierPath(roundedRect: r, xRadius: h / 2, yRadius: h / 2)
        NSColor(white: 0.07, alpha: (0.62 + 0.32 * max(expand, hover)) * appear).setFill()
        path.fill()
        ctx?.restoreGState()
        // borde fino
        let border = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: h / 2, yRadius: h / 2)
        border.lineWidth = 1
        NSColor(white: 1, alpha: (0.30 - 0.14 * expand) * appear).setStroke()
        border.stroke()

        let midY = r.midY
        if expand < 0.55 {
            // reposo: 3 puntitos que respiran = Dicta activado
            let a0 = appear * (1 - expand / 0.55)
            for i in 0..<3 {
                let a = 0.75 * a0
                NSColor(white: 1, alpha: a).setFill()
                let d = (3 + hover) * s
                let x = r.midX - 8 * s + CGFloat(i) * 8 * s
                NSBezierPath(ovalIn: NSRect(x: x - d / 2, y: midY - d / 2, width: d, height: d)).fill()
            }
            return
        }
        let alpha = (expand - 0.55) / 0.45
        switch mode {
        case .message(let m):
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13 * s, weight: .semibold),
                                                        .foregroundColor: NSColor(white: 1, alpha: alpha)]
            let sz = (m as NSString).size(withAttributes: attrs)
            (m as NSString).draw(at: NSPoint(x: r.midX - sz.width / 2, y: midY - sz.height / 2), withAttributes: attrs)
        case .working:
            for i in 0..<3 {
                let a = (0.3 + 0.7 * (0.5 + 0.5 * sin(phase * 2.2 - CGFloat(i) * 0.9))) * alpha
                NSColor(white: 1, alpha: a).setFill()
                let x = r.midX - 14 * s + CGFloat(i) * 14 * s
                let d = 6 * s
                NSBezierPath(ovalIn: NSRect(x: x - d / 2, y: midY - d / 2, width: d, height: d)).fill()
            }
        case .hold, .handsFree, .idle:
            var startX = r.minX + 18 * s
            if mode == .handsFree {
                let pulse = 0.7 + 0.3 * sin(phase * 1.5)
                NSColor.systemRed.withAlphaComponent(alpha * pulse).setFill()
                let d = 8 * s
                NSBezierPath(ovalIn: NSRect(x: r.minX + 13 * s, y: midY - d / 2, width: d, height: d)).fill()
                startX += 13 * s
            }
            let n = levels.count
            let step = (r.maxX - 16 * s - startX) / CGFloat(n)
            NSColor(white: 1, alpha: alpha).setFill()
            for i in 0..<n {
                // las barras del centro un poco más altas: forma de onda
                let center = 1 - abs(CGFloat(i) - CGFloat(n - 1) / 2) / CGFloat(n) * 0.9
                let v = CGFloat(min(1, sqrt(levels[i]) * 3.4)) * center
                let bh = max(3 * s, v * (r.height - 12 * s))
                let bw = 3 * s
                let x = startX + CGFloat(i) * step + (step - bw) / 2
                NSBezierPath(roundedRect: NSRect(x: x, y: midY - bh / 2, width: bw, height: bh), xRadius: bw / 2, yRadius: bw / 2).fill()
            }
        }
    }

    // Ratón: solo dentro de la píldora (el resto deja pasar los clics)
    override func hitTest(_ point: NSPoint) -> NSView? {
        let p = convert(point, from: superview)
        return pillRect.insetBy(dx: -6, dy: -6).contains(p) ? self : nil
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var dragStart: NSPoint?
    private var winStart: NSPoint?
    private var dragged = false

    override func mouseDown(with e: NSEvent) {
        dragStart = NSEvent.mouseLocation
        winStart = window?.frame.origin
        dragged = false
    }
    override func mouseDragged(with e: NSEvent) {
        guard draggable, let a = dragStart, let o = winStart else { return }
        let m = NSEvent.mouseLocation
        let dx = m.x - a.x, dy = m.y - a.y
        if hypot(dx, dy) > 3 { dragged = true; NSCursor.closedHand.set() }
        if dragged { window?.setFrameOrigin(NSPoint(x: o.x + dx, y: o.y + dy)) }
    }
    override func mouseUp(with e: NSEvent) {
        if dragged { NSCursor.arrow.set(); onDragEnd?() } else { onClick?() }
        dragStart = nil
        onRelease?()
    }
    var onRelease: (() -> Void)?

    var pressed: Bool { dragStart != nil }
}

/// Panel que nunca se convierte en ventana activa: no roba el foco ni el cursor de texto.
final class BubblePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class Overlay {
    let panel: BubblePanel
    let view = PillView(frame: NSRect(x: 0, y: 0, width: 260, height: 56))
    private var timer: Timer?
    private var fps: Double = 0
    private var lastTick = CACurrentMediaTime()
    private var msgWork: DispatchWorkItem?
    var enabled = true

    init() {
        panel = BubblePanel(contentRect: view.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isFloatingPanel = true
        panel.animationBehavior = .none
        panel.isExcludedFromWindowsMenu = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = view
        view.onDragEnd = { [weak self] in self?.saveCustomPosition() }
        view.onRelease = { [weak self] in self?.updateMouse() }
        panel.ignoresMouseEvents = true
        // La ventana es más grande que la píldora: por defecto deja pasar TODOS los clics
        // y solo los captura cuando el ratón está encima de la píldora.
        let handler: (NSEvent) -> Void = { [weak self] _ in self?.updateMouse() }
        NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: handler)
        NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { e in handler(e); return e }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in self?.place() }
        // la burbuja en reposo sigue a la pantalla donde trabajas (solo eventos, nada de sondeo)
        let wc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification] {
            wc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.followScreen() }
        }
        applySettings()
    }

    func applySettings() {
        let sc = CGFloat(max(0.7, min(1.6, D.double(forKey: K.bubbleScale))))
        view.scale = sc
        let size = NSSize(width: 300 * sc, height: 56 * sc)
        if panel.frame.size != size { panel.setContentSize(size); view.frame = NSRect(origin: .zero, size: size) }
        view.draggable = true
        place()
        if view.mode == .idle { show(.idle) }
    }

    /// Pantalla donde está el ratón (= donde estás trabajando). NSScreen.main es la de la ventana activa.
    private func screenForBubble() -> NSScreen {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens.first!
    }

    private func followScreen() {
        guard view.mode == .idle, panel.isVisible, view.expand < 0.05 else { return }
        let s = screenForBubble()
        if panel.screen != s { place() }
    }

    func place() {
        guard !NSScreen.screens.isEmpty else { return }
        let vf = screenForBubble().visibleFrame
        let sz = panel.frame.size
        let sc = view.scale
        let margin = 26 * sc
        var c: NSPoint
        switch D.string(forKey: K.bubblePos) ?? "bottom" {
        case "top": c = NSPoint(x: vf.midX, y: vf.maxY - margin)
        case "bottomLeft": c = NSPoint(x: vf.minX + 110 * sc, y: vf.minY + margin)
        case "bottomRight": c = NSPoint(x: vf.maxX - 110 * sc, y: vf.minY + margin)
        case "topLeft": c = NSPoint(x: vf.minX + 110 * sc, y: vf.maxY - margin)
        case "topRight": c = NSPoint(x: vf.maxX - 110 * sc, y: vf.maxY - margin)
        case "custom": c = NSPoint(x: vf.minX + vf.width * D.double(forKey: K.bubbleFX), y: vf.minY + vf.height * D.double(forKey: K.bubbleFY))
        default: c = NSPoint(x: vf.midX, y: vf.minY + margin)
        }
        c.x = min(max(c.x, vf.minX + 40), vf.maxX - 40)
        c.y = min(max(c.y, vf.minY + 12), vf.maxY - 12)
        panel.setFrameOrigin(NSPoint(x: c.x - sz.width / 2, y: c.y - sz.height / 2))
        updateMouse()
    }

    /// ¿El ratón está encima de la píldora? Solo entonces la ventana acepta clics; fuera, pasan a lo de detrás.
    private func updateMouse() {
        if view.pressed { return }   // arrastrando: no tocar
        var inside = false
        let clickable: Bool
        switch view.mode { case .working, .message: clickable = false; default: clickable = true }
        if clickable, panel.isVisible, view.appear > 0.3, view.pillRect != .zero {
            let r = panel.convertToScreen(view.convert(view.pillRect.insetBy(dx: -4, dy: -4), to: nil))
            inside = r.contains(NSEvent.mouseLocation)
        }
        if panel.ignoresMouseEvents == inside { panel.ignoresMouseEvents = !inside }
        let h: CGFloat = (inside && view.mode == .idle) ? 1 : 0
        if view.hoverTarget != h { view.hoverTarget = h; ensureTimer() }
    }

    private func saveCustomPosition() {
        let vf = (panel.screen ?? screenForBubble()).visibleFrame
        let f = panel.frame
        D.set(max(0, min(1, (f.midX - vf.minX) / vf.width)), forKey: K.bubbleFX)
        D.set(max(0, min(1, (f.midY - vf.minY) / vf.height)), forKey: K.bubbleFY)
        D.set("custom", forKey: K.bubblePos)
    }

    private func ensureTimer() {
        let visible = view.appear > 0.01 || view.appearTarget > 0.01
        let want: Double = (visible && view.animating) ? 60 : 0
        if !visible {
            timer?.invalidate(); timer = nil; fps = 0
            if panel.isVisible { panel.orderOut(nil) }
            return
        }
        if !panel.isVisible { panel.orderFrontRegardless() }
        if want == 0 {
            // quieta: último fotograma pintado y ningún timer (CPU 0 %)
            timer?.invalidate(); timer = nil; fps = 0
            view.needsDisplay = true
            return
        }
        if timer != nil && fps == want { return }
        timer?.invalidate()
        fps = want
        lastTick = CACurrentMediaTime()
        let t = Timer(timeInterval: 1 / want, repeats: true) { [weak self] _ in
            guard let s = self else { return }
            let now = CACurrentMediaTime()
            s.view.tick(CGFloat(min(0.1, now - s.lastTick)))
            s.lastTick = now
            s.ensureTimer()
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func show(_ mode: PillView.Mode) {
        msgWork?.cancel()
        if mode != .idle && view.mode == .idle && view.expand < 0.05 && D.string(forKey: K.bubblePos) != "custom" { place() }
        if mode == .hold || mode == .handsFree, view.mode != .hold, view.mode != .handsFree { view.levels = view.levels.map { _ in 0 } }
        view.mode = mode
        view.target = mode == .idle ? 0 : 1
        if mode != .idle { view.hoverTarget = 0 }
        view.appearTarget = mode == .idle ? ((enabled && D.bool(forKey: K.bubbleIdle)) ? 1 : 0) : 1
        ensureTimer()
        updateMouse()
    }

    func hide() { show(.idle) }

    func flash(_ text: String, seconds: Double = 1.4) {
        show(.message(text))
        let w = DispatchWorkItem { [weak self] in self?.show(.idle) }
        msgWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
    }

    /// Demostración para los ajustes
    func demo() {
        show(.hold)
        var t = 0.0
        Timer.scheduledTimer(withTimeInterval: 1 / 30, repeats: true) { [weak self] tm in
            guard let s = self else { tm.invalidate(); return }
            t += 1 / 30
            s.view.push(Float(0.02 + 0.05 * abs(sin(t * 7)) * Double.random(in: 0.4...1)))
            if t > 1.6 { tm.invalidate(); s.show(.working)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { s.flash("¡Así se ve Dicta!") } }
        }
    }
}
