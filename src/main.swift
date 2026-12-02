// Dicta — dictado por voz con la tecla Fn, 100 % local (whisper.cpp + Metal).
import Cocoa
import SwiftUI
import AVFoundation
import ApplicationServices

final class App: NSObject, NSApplicationDelegate, NSWindowDelegate {
    enum St { case idle, holding, tapWait, handsFree }
    var st: St = .idle
    var downAt = Date()
    var ignoreNextUp = false
    var tapTimer: Timer?
    var busy = 0
    var keyIsDown = false
    var lastText = ""

    let rec = Recorder()
    let server = WhisperServer()
    let overlay: Overlay
    let live = Live()
    let history = History()
    let dl = Downloader()
    var statusItem: NSStatusItem!
    var tap: CFMachPort?
    var settingsWindow: NSWindow?
    var liveTimer: Timer?

    var enabled: Bool { D.bool(forKey: K.enabled) }
    var hotkey: String { D.string(forKey: K.hotkey) ?? "fn" }

    override init() {
        registerDefaults()
        ensureFiles()
        overlay = Overlay()
        super.init()
    }

    // MARK: Arranque

    func applicationDidFinishLaunching(_ n: Notification) {
        // una sola instancia
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
        if !others.isEmpty {
            DistributedNotificationCenter.default().postNotificationName(.init("com.nix.dicta.show"), object: nil, deliverImmediately: true)
            exit(0)
        }
        DistributedNotificationCenter.default().addObserver(forName: .init("com.nix.dicta.show"), object: nil, queue: .main) { [weak self] _ in
            self?.showSettings()
        }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.imagePosition = .imageOnly
        setIcon()
        buildMenu()

        rec.onLevel = { [weak self] l in DispatchQueue.main.async { self?.overlay.view.push(l) } }
        rec.prewarm()
        server.onChange = { [weak self] _ in self?.refreshLive(); self?.buildMenu() }
        dl.onFinished = { [weak self] f in
            guard let s = self else { return }
            D.set(f, forKey: K.model)
            s.server.restartIfModelChanged()
            if !s.server.ready { s.server.start() }
        }
        overlay.view.onClick = { [weak self] in self?.bubbleClicked() }
        overlay.enabled = enabled
        overlay.show(.idle)

        if enabled { server.start() }
        setAutostart(D.bool(forKey: K.autostart))

        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { _ in DispatchQueue.main.async { self.refreshLive() } }
        }
        if !AXIsProcessTrusted() {
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opts)
        }
        installTap()

        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: UserDefaults.didChangeNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.keyIsDown = false
            if let t = self?.tap { CGEvent.tapEnable(tap: t, enable: true) }
        }
        settingsChanged()
        refreshLive()

        // Al encender el Mac arranca en silencio; si lo abres tú, enseña los ajustes.
        let fromLogin = CommandLine.arguments.contains("--login")
        if !fromLogin || !D.bool(forKey: K.firstRun) || !AXIsProcessTrusted() {
            D.set(true, forKey: K.firstRun)
            showSettings()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { showSettings(); return true }
    func applicationWillTerminate(_ n: Notification) { server.stop() }

    private var lastApplied: [String: String] = [:]
    @objc func settingsChanged() {
        DispatchQueue.main.async {
            let snap: [String: String] = [
                "pos": D.string(forKey: K.bubblePos) ?? "", "fx": "\(D.double(forKey: K.bubbleFX))", "fy": "\(D.double(forKey: K.bubbleFY))",
                "scale": "\(D.double(forKey: K.bubbleScale))", "idle": "\(D.bool(forKey: K.bubbleIdle))",
                "auto": "\(D.bool(forKey: K.autostart))", "hk": self.hotkey, "model": D.string(forKey: K.model) ?? "",
                "unload": "\(D.integer(forKey: K.unload))", "mic": D.string(forKey: K.mic) ?? "",
            ]
            guard snap != self.lastApplied else { return }
            let old = self.lastApplied
            self.lastApplied = snap
            if old.isEmpty { return }
            if old["scale"] != snap["scale"] || old["idle"] != snap["idle"] { self.overlay.applySettings() }
            if old["pos"] != snap["pos"], snap["pos"] != "custom" { self.overlay.place() }
            if old["auto"] != snap["auto"] { setAutostart(D.bool(forKey: K.autostart)) }
            if old["hk"] != snap["hk"] { self.keyIsDown = false; self.buildMenu() }
            if old["model"] != snap["model"] { self.server.restartIfModelChanged() }
            if old["unload"] != snap["unload"], self.server.ready { self.server.touch() }
            if old["mic"] != snap["mic"] { self.rec.prewarm() }
        }
    }

    // MARK: Tecla

    func installTap() {
        let mask = (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.keyDown.rawValue)
        let cb: CGEventTapCallBack = { _, type, event, refcon in
            let me = Unmanaged<App>.fromOpaque(refcon!).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let t = me.tap { CGEvent.tapEnable(tap: t, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            // Solo ESCUCHA (listenOnly) y todo el trabajo va al hilo principal en diferido:
            // el teclado del Mac nunca espera a Dicta, aunque Dicta se quede pillada.
            let kc = event.getIntegerValueField(.keyboardEventKeycode)
            let f = event.flags
            DispatchQueue.main.async {
                if type == .flagsChanged {
                    switch (me.hotkey, kc) {
                    case ("fn", 63): me.key(f.contains(.maskSecondaryFn))
                    case ("ropt", 61): me.key(f.contains(.maskAlternate))
                    case ("rcmd", 54): me.key(f.contains(.maskCommand))
                    case ("rctrl", 62): me.key(f.contains(.maskControl))
                    default:
                        // otra modificadora mientras mantienes = es un atajo, no un dictado
                        if me.st == .holding && me.hotkey != "fn" { me.cancel(silent: true) }
                    }
                } else if type == .keyDown {
                    if kc == 53, me.st != .idle { me.cancel(); return }                     // Esc
                    if me.st == .holding || me.st == .tapWait { me.cancel(silent: true) }   // Fn+tecla = atajo
                }
            }
            return Unmanaged.passUnretained(event)
        }
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                                        eventsOfInterest: CGEventMask(mask), callback: cb,
                                        userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            refreshLive(); buildMenu()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.installTap() }
            return
        }
        tap = t
        // El tap vive en su propio hilo: si el principal se atasca, el teclado sigue fluyendo.
        let th = Thread {
            let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, t, 0)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), src, .commonModes)
            CGEvent.tapEnable(tap: t, enable: true)
            CFRunLoopRun()
        }
        th.name = "dicta.keytap"; th.qualityOfService = .userInteractive
        th.start()
        refreshLive(); buildMenu()
    }

    func key(_ down: Bool) {
        if down == keyIsDown { return }
        keyIsDown = down
        guard enabled else { return }
        down ? keyDown() : keyUp()
    }

    func keyDown() {
        switch st {
        case .idle:
            guard startRecording() else { return }
            st = .holding; downAt = Date()
        case .tapWait:
            tapTimer?.invalidate(); tapTimer = nil
            st = .handsFree; ignoreNextUp = true
            overlay.show(.handsFree)
        case .handsFree:
            ignoreNextUp = true
            finish()
        case .holding: break
        }
    }

    func keyUp() {
        if ignoreNextUp { ignoreNextUp = false; return }
        guard st == .holding else { return }
        if Date().timeIntervalSince(downAt) < 0.28 {
            st = .tapWait
            tapTimer = Timer.scheduledTimer(withTimeInterval: 0.32, repeats: false) { [weak self] _ in
                guard let s = self, s.st == .tapWait else { return }
                s.cancel(silent: true)
            }
        } else {
            finish()
        }
    }

    func bubbleClicked() {
        guard D.bool(forKey: K.clickBubble) else { showSettings(); return }
        guard enabled else { toggleEnabled(); return }
        switch st {
        case .idle:
            if startRecording() { st = .handsFree; overlay.show(.handsFree) }
        case .handsFree, .holding, .tapWait:
            finish()
        }
    }

    // MARK: Grabar y transcribir

    func startRecording() -> Bool {
        if !server.ready { server.start() }       // carga el modelo mientras hablas
        do { try rec.start() } catch {
            overlay.flash("Sin micrófono", seconds: 2)
            return false
        }
        playSound("Tink")
        overlay.show(.hold)
        live.recording = true
        setIcon()
        return true
    }

    func cancel(silent: Bool = false) {
        tapTimer?.invalidate(); tapTimer = nil
        _ = rec.stop()
        st = .idle
        live.recording = false
        if busy == 0 { overlay.hide() } else { overlay.show(.working) }
        if !silent { playSound("Bottle") }
        setIcon()
    }

    func finish() {
        tapTimer?.invalidate(); tapTimer = nil
        let (raw, peak) = rec.stop()
        st = .idle
        live.recording = false
        playSound("Pop")
        let secs = Double(raw.count) / 16000
        guard secs >= 0.35, peak > 0.005 else {
            if busy == 0 { overlay.hide() }
            setIcon(); return
        }
        let audio = trimAndNormalize(raw, peak: peak)
        let before = textBeforeCursor()              // qué hay antes del cursor, para espacios y mayúsculas
        busy += 1
        overlay.show(.working); setIcon()
        let lang = D.string(forKey: K.language) ?? "es"
        let prompt = ((try? String(contentsOf: vocabFile, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let wav = wavData(audio)
        let t0 = Date()

        server.whenReady { [weak self] ok in
            guard let s = self else { return }
            guard ok else { s.done(error: true); return }
            s.server.transcribe(wav, language: lang, prompt: prompt) { res in
                DispatchQueue.main.async {
                    switch res {
                    case .success(let txt):
                        let ms = Int(Date().timeIntervalSince(t0) * 1000)
                        let text = smartJoin(clean(txt), before: before)
                        s.live.lastMs = ms
                        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            s.lastText = text
                            paste(text)
                            s.history.add(Entry(date: Date(), text: text.trimmingCharacters(in: .whitespaces), secs: secs, ms: ms))
                            D.set(D.integer(forKey: K.words) + text.split(whereSeparator: { $0.isWhitespace }).count, forKey: K.words)
                            D.set(D.integer(forKey: K.count) + 1, forKey: K.count)
                            D.set(D.double(forKey: K.secs) + secs, forKey: K.secs)
                        }
                        s.done(error: false)
                    case .failure:
                        s.done(error: true)
                    }
                }
            }
        }
    }

    private func done(error: Bool) {
        busy -= 1
        if error { overlay.flash("No se pudo transcribir", seconds: 2) }
        else if busy == 0 && st == .idle { overlay.hide() }
        setIcon(); buildMenu()
    }

    // MARK: Activar / desactivar

    @objc func toggleEnabled() {
        if st != .idle { cancel(silent: true) }
        D.set(!enabled, forKey: K.enabled)
        overlay.enabled = enabled
        overlay.flash(enabled ? "Dicta activado" : "Dicta desactivado")
        playSound(enabled ? "Tink" : "Bottle")
        if enabled { server.start() }
        setIcon(); buildMenu(); refreshLive()
    }

    // MARK: Barra de menús

    func setIcon() {
        let name: String
        if !enabled { name = "mic.slash" }
        else if live.recording { name = "mic.fill" }
        else if busy > 0 { name = "waveform" }
        else { name = "mic" }
        let img = NSImage(systemSymbolName: name, accessibilityDescription: "Dicta")
        img?.isTemplate = true
        statusItem?.button?.image = img
    }

    func buildMenu() {
        guard statusItem != nil else { return }
        let m = NSMenu()
        let en = NSMenuItem(title: enabled ? "Dicta activado" : "Dicta desactivado", action: #selector(toggleEnabled), keyEquivalent: "")
        en.target = self; en.state = enabled ? .on : .off; m.addItem(en)

        let status: String
        if tap == nil { status = "⚠️ Falta permiso de Accesibilidad" }
        else {
            switch server.state {
            case .ready: status = "Listo · mantén \(hotkeyName(hotkey)) para hablar"
            case .loading: status = "Cargando el modelo…"
            case .off: status = "En reposo · se carga al dictar"
            case .failed(let e): status = "⚠️ \(e)"
            }
        }
        let si = NSMenuItem(title: status, action: nil, keyEquivalent: ""); si.isEnabled = false; m.addItem(si)
        m.addItem(.separator())

        if !history.items.isEmpty {
            let sub = NSMenu()
            for e in history.items.prefix(8) {
                let t = e.text.count > 60 ? String(e.text.prefix(60)) + "…" : e.text
                let i = NSMenuItem(title: t, action: #selector(copyEntry(_:)), keyEquivalent: "")
                i.target = self; i.representedObject = e.text; sub.addItem(i)
            }
            let hi = NSMenuItem(title: "Últimos dictados (clic = copiar)", action: nil, keyEquivalent: ""); hi.submenu = sub; m.addItem(hi)
            let p = NSMenuItem(title: "Pegar otra vez el último", action: #selector(pasteLast), keyEquivalent: ""); p.target = self; m.addItem(p)
            m.addItem(.separator())
        }
        let s = NSMenuItem(title: "Ajustes…", action: #selector(showSettings), keyEquivalent: ","); s.target = self; m.addItem(s)
        m.addItem(.separator())
        let q = NSMenuItem(title: "Salir de Dicta", action: #selector(quit), keyEquivalent: "q"); q.target = self; m.addItem(q)
        statusItem.menu = m
    }

    @objc func copyEntry(_ i: NSMenuItem) {
        guard let t = i.representedObject as? String else { return }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(t, forType: .string)
    }
    @objc func pasteLast() {
        let t = history.items.first?.text ?? lastText
        guard !t.isEmpty else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { paste(t) }
    }
    @objc func quit() { NSApp.terminate(nil) }

    // MARK: Ajustes

    @objc func showSettings() {
        if settingsWindow == nil {
            let host = NSHostingController(rootView: SettingsView(app: self, live: live, history: history, dl: dl))
            let w = NSWindow(contentViewController: host)
            w.title = "Dicta"
            w.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.center()
            settingsWindow = w
        }
        NSApp.setActivationPolicy(.regular)        // sale en el Dock mientras los ajustes están abiertos
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
        refreshLive()
        liveTimer?.invalidate()
        liveTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in self?.refreshLive() }
    }

    func windowWillClose(_ notification: Notification) {
        liveTimer?.invalidate(); liveTimer = nil
        NSApp.setActivationPolicy(.accessory)
    }

    func refreshLive() {
        live.ax = AXIsProcessTrusted() && tap != nil
        live.mic = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        live.fnOK = fnUsageOK()
        live.ready = server.ready
        switch server.state {
        case .ready: live.server = "Listo"
        case .loading: live.server = "Cargando el modelo…"
        case .off: live.server = "En reposo (se carga al dictar)"
        case .failed(let e): live.server = e
        }
        live.ramMB = server.pid.map { processRSSMB($0) } ?? 0
    }

    func openAX() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
    func openMic() {
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { _ in DispatchQueue.main.async { self.refreshLive() } }
        } else {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
        }
    }
}

let nsapp = NSApplication.shared
let delegate = App()
nsapp.delegate = delegate
nsapp.setActivationPolicy(.accessory)
nsapp.run()
