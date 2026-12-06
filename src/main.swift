// Dicta — dictado por voz con la tecla Fn, 100 % local (whisper.cpp + Metal).
import Cocoa
import SwiftUI
import AVFoundation
import ApplicationServices

/// Lo que comparte el hilo del tap con el principal. `port` se fija ANTES de arrancar el hilo y no cambia;
/// `handler` es inmutable. Así el hilo del tap nunca lee estado de App (sin carreras).
final class KeyTap {
    var port: CFMachPort?
    let handler: (CGEventType, Int64, CGEventFlags, TimeInterval) -> Void
    init(_ h: @escaping (CGEventType, Int64, CGEventFlags, TimeInterval) -> Void) { handler = h }
}

final class App: NSObject, NSApplicationDelegate, NSWindowDelegate {
    enum St { case idle, holding, tapWait, handsFree }
    var st: St = .idle
    var downAt: TimeInterval = 0
    var upAt: TimeInterval = 0
    static let maxTap = 0.40     // pulsación corta (s)
    static let maxGap = 0.50     // hueco entre los dos toques (s)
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
    var tapBox: KeyTap?
    var tap: CFMachPort? { tapBox?.port }
    var tapRetry: Timer?
    var tapRetries = 0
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
        // El micro arranca en segundo plano: si falla, llega aquí (hilo principal) y se vuelve a reposo.
        rec.onError = { [weak self] msg in
            guard let s = self else { return }
            keyLog("error micro: \(msg)")
            if s.st != .idle { s.cancel(silent: true) }
            s.overlay.flash(msg, seconds: 2.5)
        }
        // Límite de duración alcanzado: se transcribe lo grabado como si hubieras soltado la tecla.
        rec.onLimit = { [weak self] in
            guard let s = self, s.st != .idle else { return }
            s.finish()
        }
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
            self?.checkTap()
        }
        DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.accessibility.api"), object: nil, queue: .main) { [weak self] _ in
            self?.accessibilityChanged()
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

    /// Instala el tap del teclado. Idempotente: si ya hay uno vivo no crea otro (ni otro hilo).
    func installTap() {
        dispatchPrecondition(condition: .onQueue(.main))
        guard tapBox == nil else { return }
        let box = KeyTap { [weak self] type, kc, flags, t in self?.handle(type, kc, flags, t) }
        let mask = (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.keyDown.rawValue)
        // El callback NO toca nada de App: solo lee el evento y lo manda al hilo principal.
        let cb: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon = refcon else { return Unmanaged.passUnretained(event) }
            let box = Unmanaged<KeyTap>.fromOpaque(refcon).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                // se re-habilita desde su propio hilo; `port` es inmutable una vez arrancado el hilo
                if let t = box.port { CGEvent.tapEnable(tap: t, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            // nuestro propio ⌘V sintético: no es el usuario
            if event.getIntegerValueField(.eventSourceUserData) == dictaSyntheticMark { return Unmanaged.passUnretained(event) }
            // Solo ESCUCHA (listenOnly) y todo el trabajo va al hilo principal en diferido:
            // el teclado del Mac nunca espera a Dicta, aunque Dicta se quede pillada.
            let kc = event.getIntegerValueField(.keyboardEventKeycode)
            let f = event.flags
            let handler = box.handler
            let t = ProcessInfo.processInfo.systemUptime   // hora REAL de la tecla, no la de proceso
            DispatchQueue.main.async { handler(type, kc, f, t) }
            return Unmanaged.passUnretained(event)
        }
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                                        eventsOfInterest: CGEventMask(mask), callback: cb,
                                        userInfo: Unmanaged.passUnretained(box).toOpaque()) else {
            refreshLive(); buildMenu()
            scheduleTapRetry()
            return
        }
        box.port = t           // antes de arrancar el hilo: Thread.start publica el valor al otro hilo
        tapBox = box
        tapRetry?.invalidate(); tapRetry = nil
        // El tap vive en su propio hilo: si el principal se atasca, el teclado sigue fluyendo.
        // El hilo retiene `box` hasta que el run loop termina (al invalidar el puerto se queda sin fuentes y sale),
        // así el callback nunca usa memoria liberada.
        let th = Thread {
            let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, t, 0)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), src, .commonModes)
            CGEvent.tapEnable(tap: t, enable: true)
            CFRunLoopRun()
            withExtendedLifetime(box) {}
        }
        th.name = "dicta.keytap"; th.qualityOfService = .userInteractive
        th.start()
        refreshLive(); buildMenu()
    }

    /// Quita el tap (p. ej. si se revoca Accesibilidad en caliente). El hilo del tap termina solo.
    func removeTap() {
        guard let box = tapBox else { return }
        tapBox = nil
        if let t = box.port {
            CGEvent.tapEnable(tap: t, enable: false)
            CFMachPortInvalidate(t)
        }
        if st != .idle { cancel(silent: true) }
        keyIsDown = false
        refreshLive(); buildMenu()
    }

    /// Un único reintento pendiente a la vez (nunca taps ni hilos duplicados). Cada vez más espaciado:
    /// el aviso de Accesibilidad (abajo) lo instala al momento cuando concedes el permiso.
    private func scheduleTapRetry() {
        guard tapRetry == nil else { return }
        let delay = min(30, 1.5 * pow(2, Double(min(tapRetries, 5))))
        tapRetries += 1
        tapRetry = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            self?.tapRetry = nil
            self?.installTap()
        }
    }

    /// Cambios en la lista de Accesibilidad (sin sondear): reinstala o quita el tap.
    private func accessibilityChanged() {
        // AXIsProcessTrusted tarda un instante en reflejar el cambio
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let s = self else { return }
            if AXIsProcessTrusted() {
                s.tapRetries = 0
                if s.tapBox == nil { s.tapRetry?.invalidate(); s.tapRetry = nil; s.installTap() }
            } else {
                s.removeTap()
                s.scheduleTapRetry()
            }
        }
    }

    /// Comprueba que el tap sigue vivo (al despertar el Mac, etc.).
    private func checkTap() {
        guard let box = tapBox, let t = box.port else { installTap(); return }
        if !CFMachPortIsValid(t) { removeTap(); installTap(); return }
        if !CGEvent.tapIsEnabled(tap: t) { CGEvent.tapEnable(tap: t, enable: true) }
    }

    private func handle(_ type: CGEventType, _ kc: Int64, _ f: CGEventFlags, _ t: TimeInterval) {
        if type == .flagsChanged {
            switch (hotkey, kc) {
            case ("fn", 63): key(f.contains(.maskSecondaryFn), at: t)
            case ("ropt", 61): key(f.contains(.maskAlternate), at: t)
            case ("rcmd", 54): key(f.contains(.maskCommand), at: t)
            case ("rctrl", 62): key(f.contains(.maskControl), at: t)
            default:
                // otra modificadora mientras mantienes = es un atajo, no un dictado
                if st == .holding && hotkey != "fn" { cancel(silent: true) }
            }
        } else if type == .keyDown {
            if kc == 53, st != .idle { cancel(); return }                     // Esc
            if kc == 179 || kc == 63 { return }   // la propia tecla 🌐/Fn (el Mac la manda al soltar Fn): no es un atajo
            if st == .holding || st == .tapWait { cancel(silent: true) }      // Fn+tecla = atajo
        }
    }

    func key(_ down: Bool, at t: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        // Dos "pulsada" seguidas = se perdió la suelta (p. ej. con entrada segura activa el sistema
        // no nos la manda). Se trata como pulsación nueva para que la tecla no se quede "muerta".
        if down && keyIsDown && st == .idle { keyIsDown = false }
        if down == keyIsDown { return }
        keyIsDown = down
        guard enabled else { return }
        keyLog("\(down ? "baja" : "sube") st=\(st)")
        down ? keyDown(at: t) : keyUp(at: t)
    }

    func keyDown(at t: TimeInterval) {
        switch st {
        case .idle:
            guard startRecording() else { return }
            st = .holding; downAt = t
        case .tapWait:
            tapTimer?.invalidate(); tapTimer = nil
            st = .handsFree; ignoreNextUp = true
            overlay.show(.handsFree)
            keyLog("manos libres ON (hueco \(String(format: "%.2f", t - upAt)) s)")
        case .handsFree:
            ignoreNextUp = true
            finish()
        case .holding: break
        }
    }

    func keyUp(at t: TimeInterval) {
        if ignoreNextUp { ignoreNextUp = false; return }
        guard st == .holding else { return }
        let held = t - downAt
        if held < App.maxTap {
            st = .tapWait; upAt = t
            keyLog("toque corto \(String(format: "%.2f", held)) s, espero el 2.º")
            // el plazo cuenta desde la suelta REAL (aunque el hilo principal vaya con retraso)
            let wait = max(0.05, App.maxGap - (ProcessInfo.processInfo.systemUptime - t))
            tapTimer = Timer.scheduledTimer(withTimeInterval: wait, repeats: false) { [weak self] _ in
                guard let s = self, s.st == .tapWait else { return }
                keyLog("no llegó el 2.º toque, cancelo")
                s.cancel(silent: true)
            }
            RunLoop.main.add(tapTimer!, forMode: .common)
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
        // No bloquea: comprueba permiso y micro al momento y abre el micro en segundo plano
        // (los fallos de arranque llegan después por rec.onError).
        do { try rec.start() } catch {
            overlay.flash(error.localizedDescription, seconds: 2.5)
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
        // Qué hay antes del cursor (para espacios y mayúsculas). Son llamadas de Accesibilidad a otra app,
        // que puede estar colgada: van fuera del hilo principal, en paralelo a la transcripción.
        var before: String?
        let beforeGroup = DispatchGroup()
        beforeGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            let b = textBeforeCursor()
            DispatchQueue.main.async { before = b; beforeGroup.leave() }
        }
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
                beforeGroup.notify(queue: .main) {
                    switch res {
                    case .success(let txt):
                        let ms = Int(Date().timeIntervalSince(t0) * 1000)
                        let text = smartJoin(clean(txt), before: before)
                        s.live.lastMs = ms
                        var warned = false
                        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            s.lastText = text
                            if paste(text) == .secureField {
                                s.overlay.flash("Campo de contraseña: no pego. Lo tienes copiado", seconds: 2.5)
                                warned = true
                            }
                            s.history.add(Entry(date: Date(), text: text.trimmingCharacters(in: .whitespaces), secs: secs, ms: ms))
                            D.set(D.integer(forKey: K.words) + text.split(whereSeparator: { $0.isWhitespace }).count, forKey: K.words)
                            D.set(D.integer(forKey: K.count) + 1, forKey: K.count)
                            D.set(D.double(forKey: K.secs) + secs, forKey: K.secs)
                        }
                        s.done(error: false, keepMessage: warned)
                    case .failure:
                        s.done(error: true)
                    }
                }
            }
        }
    }

    private func done(error: Bool, keepMessage: Bool = false) {
        busy -= 1
        if error { overlay.flash("No se pudo transcribir", seconds: 2) }
        else if busy == 0 && st == .idle && !keepMessage { overlay.hide() }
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
        updateLiveTimer()
    }

    /// El refresco de estado (permisos, RAM del motor) solo corre mientras los ajustes se ven en pantalla.
    private func updateLiveTimer() {
        let visible = settingsWindow.map { $0.isVisible && $0.occlusionState.contains(.visible) } ?? false
        if visible {
            guard liveTimer == nil else { return }
            refreshLive()
            let t = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in self?.refreshLive() }
            t.tolerance = 0.5
            RunLoop.main.add(t, forMode: .common)
            liveTimer = t
        } else {
            liveTimer?.invalidate(); liveTimer = nil
        }
    }

    func windowDidChangeOcclusionState(_ notification: Notification) { updateLiveTimer() }
    func windowDidMiniaturize(_ notification: Notification) { updateLiveTimer() }
    func windowDidDeminiaturize(_ notification: Notification) { updateLiveTimer() }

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

/// Registro de la tecla (para depurar el manos libres). Se queda en las últimas ~300 líneas.
func keyLog(_ msg: String) {
    let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Dicta/teclas.log")
    let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"
    var lines = ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    lines.append("\(f.string(from: Date())) \(msg)")
    if lines.count > 300 { lines.removeFirst(lines.count - 300) }
    try? (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
}
